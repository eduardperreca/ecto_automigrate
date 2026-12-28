defmodule EctoAutomigrateTest do
  use ExUnit.Case, async: true

  defmodule User do
    use Ecto.Schema

    schema "users" do
      field :email, :string
      field :password, :string, virtual: true
      field :role, Ecto.Enum, values: [:admin, :member]
      field :tags, {:array, :string}
      timestamps(type: :utc_datetime)
    end
  end

  defmodule Post do
    use Ecto.Schema

    schema "posts" do
      field :title, :string, source: :headline
      belongs_to :user, EctoAutomigrateTest.User
      many_to_many :tags, EctoAutomigrateTest.Tag, join_through: "posts_tags"

      embeds_one :meta, Meta do
        field :draft, :boolean
      end
    end
  end

  defmodule Invoice do
    use Ecto.Schema

    @schema_prefix "billing"
    schema "invoices" do
      belongs_to :customer, EctoAutomigrateTest.Customer
    end
  end

  defmodule Customer do
    use Ecto.Schema

    @schema_prefix "billing"
    schema "customers" do
      field :name, :string
    end
  end

  defmodule Tag do
    use Ecto.Schema

    @primary_key {:id, :binary_id, autogenerate: true}
    schema "tags" do
      field :name, :string
      many_to_many :posts, EctoAutomigrateTest.Post, join_through: "posts_tags"
    end
  end

  # Ecto's polymorphic pattern: only the tables named in the associations exist.
  defmodule Comment do
    use Ecto.Schema

    schema "abstract table: comments" do
      field :assoc_id, :integer
      field :body, :string
    end
  end

  defmodule Reply do
    use Ecto.Schema

    schema "replies" do
      belongs_to :comment, EctoAutomigrateTest.Comment
    end
  end

  import EctoAutomigrate

  test "snapshot maps schemas to tables" do
    snap = snapshot([User, Post, Tag, Post.Meta])

    assert Map.keys(snap) == ["posts", "posts_tags", "tags", "users"]

    assert Enum.map(snap["users"], &{&1.name, &1.type}) ==
             [
               id: ":bigserial",
               email: ":string",
               role: ":string",
               tags: "{:array, :string}",
               inserted_at: ":utc_datetime",
               updated_at: ":utc_datetime"
             ]

    assert %{name: :user_id, type: "references(:users)", ref: "users"} =
             Enum.find(snap["posts"], &(&1.name == :user_id))

    assert Enum.any?(snap["posts"], &(&1.name == :headline))
    assert Enum.any?(snap["posts"], &(&1.name == :meta and &1.type == ":map"))

    assert Enum.map(snap["posts_tags"], & &1.type) == [
             "references(:posts)",
             "references(:tags, type: :binary_id)"
           ]
  end

  test "a belongs_to to an abstract table is a plain column" do
    assert [_, %{name: :comment_id, type: ":bigint", ref: nil}] =
             snapshot([Reply, Comment])["replies"]
  end

  test "abstract tables are skipped" do
    assert Map.keys(snapshot([Comment, User])) == ["users"]
  end

  test "creates referenced tables first and renders idiomatic create" do
    ops = order(diff(%{}, snapshot([Post, User, Tag])))
    assert Enum.map(ops, &elem(&1, 1)) == ["tags", "users", "posts", "posts_tags"]

    src = render(Repo.Migrations.Init, ops)
    assert src =~ "create table(:users) do\n      add :email, :string"
    assert src =~ "timestamps(type: :utc_datetime)"

    assert src =~
             "create table(:tags, primary_key: false) do\n      add :id, :binary_id, primary_key: true"

    assert src =~ "create table(:posts_tags, primary_key: false)"
    assert src =~ "create index(:posts, [:user_id])"
    assert src =~ "create index(:posts_tags, [:tag_id])"
    assert src =~ "def change do"
    assert {:ok, _} = Code.string_to_quoted(src)
  end

  test "a column a new table references is added before that table is created" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    uuid = %{name: :uuid, type: ":binary_id", pk: false, ref: nil}
    ref = fn table, type -> %{name: :"#{table}_id", type: type, pk: false, ref: table} end

    user_uuid = %{
      ref.("users", "references(:users, column: :uuid, type: :binary_id)")
      | name: :user_uuid
    }

    old = %{"users" => [id], "posts" => [id]}

    new = %{
      "users" => [id, uuid],
      "comments" => [id, user_uuid],
      # Referenced both ways: posts.id exists, posts.category_id needs categories first.
      "categories" => [id, ref.("posts", "references(:posts)")],
      "posts" => [id, ref.("categories", "references(:categories)")]
    }

    assert [
             {:create, "categories", _},
             {:alter, "users", _},
             {:create, "comments", _},
             {:alter, "posts", _}
           ] =
             order(diff(old, new))
  end

  test "spells out what the repo's migration defaults would change" do
    config = [
      migration_primary_key: [type: :binary_id],
      migration_foreign_key: [column: :uuid],
      migration_timestamps: [type: :utc_datetime_usec, inserted_at: false]
    ]

    snap = snapshot([Post, User, Tag])
    src = render(Repo.Migrations.Init, diff(%{}, snap), config)

    assert src =~
             "create table(:users, primary_key: false) do\n      add :id, :bigserial, primary_key: true"

    assert src =~ "timestamps(type: :utc_datetime, inserted_at: :inserted_at)"
    assert src =~ "add :user_id, references(:users, column: :id, type: :bigint)"
    assert src =~ "add :tag_id, references(:tags, type: :binary_id, column: :id)"

    [{"", safe} | _] = render_safe(Repo.Migrations.Init, diff(%{}, snap), config)
    assert safe =~ "references(:users, validate: false, column: :id, type: :bigint)"

    # Without them, Ecto's defaults are left out.
    src = render(Repo.Migrations.Init, diff(%{}, snap))
    assert src =~ "create table(:users) do"
    assert src =~ "add :user_id, references(:users)"
  end

  test "an alter that also references a new table is split around it" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    uuid = %{name: :uuid, type: ":binary_id", pk: false, ref: nil}
    to_uuid = "references(:users, column: :uuid, type: :binary_id)"
    user_uuid = %{name: :user_uuid, type: to_uuid, pk: false, ref: "users"}

    ref = fn table ->
      %{name: :"#{table}_id", type: "references(:#{table})", pk: false, ref: table}
    end

    old = %{"users" => [id]}

    # posts only needs users.id, which exists; comments needs users.uuid.
    new = %{
      "users" => [id, uuid, ref.("posts")],
      "posts" => [id, ref.("users")],
      "comments" => [id, user_uuid]
    }

    assert [
             {:alter, "users", [{:add, ^uuid}]},
             {:create, "comments", _},
             {:create, "posts", _},
             {:alter, "users", [{:add, %{name: :posts_id}}]}
           ] = order(diff(old, new))

    # A true cycle: users.comments_id needs comments, comments needs users.uuid.
    new = %{"users" => [id, uuid, ref.("comments")], "comments" => [id, user_uuid]}

    assert [
             {:alter, "users", [{:add, ^uuid}]},
             {:create, "comments", _},
             {:alter, "users", [{:add, %{name: :comments_id}}]}
           ] = order(diff(old, new))
  end

  test "a column renamed to one a new table references is still a rename" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    ext_id = %{name: :ext_id, type: ":binary_id", pk: false, ref: nil}
    uuid = %{ext_id | name: :uuid}
    to_uuid = "references(:users, column: :uuid, type: :binary_id)"
    user_uuid = %{name: :user_uuid, type: to_uuid, pk: false, ref: "users"}

    ops =
      diff(%{"users" => [id, ext_id]}, %{"users" => [id, uuid], "comments" => [id, user_uuid]})

    assert [{"users", ^ext_id, ^uuid}] = rename_candidates(ops)
    src = render(Repo.Migrations.Rename, rename(ops, "users", ext_id, uuid))
    [rename, create] = String.split(src, "create table(:comments)")
    assert rename =~ "rename table(:users), :ext_id, to: :uuid"
    refute create =~ "remove :ext_id"
  end

  test "a referenced column renamed and retyped, or only retyped, is ready before the new table" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    ext_id = %{name: :ext_id, type: ":string", pk: false, ref: nil}
    uuid = %{ext_id | name: :uuid, type: ":binary_id"}
    to_uuid = "references(:users, column: :uuid, type: :binary_id)"
    comments = [id, %{name: :user_uuid, type: to_uuid, pk: false, ref: "users"}]

    ops = diff(%{"users" => [id, ext_id]}, %{"users" => [id, uuid], "comments" => comments})
    src = render(Repo.Migrations.Rename, rename(ops, "users", ext_id, uuid))
    [before, _] = String.split(src, "create table(:comments)")
    assert before =~ "rename table(:users), :ext_id, to: :uuid"
    assert before =~ "modify :uuid, :binary_id, from: :string"

    old = %{"users" => [id, %{uuid | type: ":string"}]}

    src =
      render(Repo.Migrations.Retype, diff(old, %{"users" => [id, uuid], "comments" => comments}))

    [before, _] = String.split(src, "create table(:comments)")
    assert before =~ "modify :uuid, :binary_id, from: :string"
  end

  test "alters, and uses up/down when a table is dropped" do
    old = %{
      "users" => [
        %{name: :id, type: ":bigserial", pk: true, ref: nil},
        %{name: :email, type: ":text", pk: false, ref: nil},
        %{name: :nickname, type: ":string", pk: false, ref: nil}
      ],
      "legacy" => [%{name: :id, type: ":bigserial", pk: true, ref: nil}]
    }

    new = %{"users" => [hd(old["users"]), %{name: :email, type: ":string", pk: false, ref: nil}]}

    src = render(Repo.Migrations.Change, diff(old, new))
    assert src =~ "modify :email, :string, from: :text"
    assert src =~ "remove :nickname, :string"
    assert src =~ "def up do"

    assert src =~
             "def down do\n    create table(:legacy) do\n    end\n\n    alter table(:users) do\n      add :nickname, :string\n      modify :email, :text, from: :string"

    assert src =~ "drop table(:legacy)"
  end

  test "a confirmed rename replaces remove + add, and is undone last" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    user_id = %{name: :user_id, type: "references(:users)", pk: false, ref: "users"}
    old = %{"users" => [id], "posts" => [id, user_id]}

    new = %{
      "users" => [id],
      "posts" => [id, %{user_id | name: :author_id}, %{user_id | name: :editor_id}]
    }

    ops = diff(old, new)

    assert [{"posts", ^user_id, %{name: :author_id} = to}, {"posts", ^user_id, _}] =
             rename_candidates(ops)

    ops = rename(ops, "posts", user_id, to)
    assert rename_candidates(ops) == []

    src = render(Repo.Migrations.Rename, ops ++ [{:drop, "legacy", [id]}])
    [up, down] = String.split(src, "def down")

    assert up =~
             "rename table(:posts), :user_id, to: :author_id\n\n    drop_if_exists index(:posts, [:author_id], name: \"posts_user_id_index\")\n    create index(:posts, [:author_id])"

    assert up =~
             ~s(ALTER TABLE "posts" RENAME CONSTRAINT "posts_user_id_fkey" TO "posts_author_id_fkey")

    assert up =~ "alter table(:posts) do\n      add :editor_id"

    assert up =~ "create index(:posts, [:editor_id])"

    assert down =~
             "drop_if_exists index(:posts, [:editor_id])\n\n    alter table(:posts) do\n      remove :editor_id"

    assert down =~ "end\n\n    rename table(:posts), :author_id, to: :user_id"
    assert down =~ "create index(:posts, [:user_id])"

    assert down =~
             ~s(ALTER TABLE "posts" RENAME CONSTRAINT "posts_author_id_fkey" TO "posts_user_id_fkey")
  end

  test "on SQLite, foreign keys keep their constraint name and type changes are left to do" do
    id = %{name: :user_id, type: "references(:users)", pk: false, ref: "users"}
    score = %{name: :score, type: ":integer", pk: false, ref: nil}

    ops = [
      {:alter, "posts",
       [{:rename, id, %{id | name: :author_id}}, {:modify, %{score | type: ":float"}, score}]}
    ]

    src = render(Repo.Migrations.Rename, ops, adapter: Ecto.Adapters.SQLite3)
    assert src =~ "create index(:posts, [:author_id])"
    assert src =~ "# TODO: SQLite can't change :score from :integer to :float"
    refute src =~ "execute"
    refute src =~ "modify"
  end

  test "a confirmed table rename keeps the table and the references to it" do
    old = snapshot([Post, User, Tag])
    new = old |> Map.delete("tags") |> Map.put("labels", old["tags"])

    new =
      Map.update!(new, "posts_tags", fn cols ->
        Enum.map(cols, fn
          %{ref: "tags"} = c ->
            %{c | ref: "labels", type: "references(:labels, type: :binary_id)"}

          c ->
            c
        end)
      end)

    assert table_rename_candidates(old, new) == [{"tags", "labels"}]
    assert diff(rename_table(old, "tags", "labels"), new) == []

    src = render(Repo.Migrations.RenameTags, [{:rename_table, "tags", "labels", new["labels"]}])
    assert src =~ "def change do\n    rename table(:tags), to: table(:labels)"
  end

  test "a column renamed and retyped at once is renamed, then modified" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    stars = %{name: :stars, type: ":integer", pk: false, ref: nil}
    rating = %{stars | name: :rating, type: ":float"}
    title = %{name: :title, type: ":string", pk: false, ref: nil}
    ops = diff(%{"reviews" => [id, stars]}, %{"reviews" => [id, rating, title]})

    # Every retyped pair is offered (with no as the default answer), in column order.
    assert [{"reviews", ^stars, ^rating}, {"reviews", ^stars, ^title}] = rename_candidates(ops)

    src = render(Repo.Migrations.Rename, rename(ops, "reviews", stars, rating))

    assert src =~
             "rename table(:reviews), :stars, to: :rating\n\n    alter table(:reviews) do\n      modify :rating, :float, from: :integer\n      add :title, :string"

    {:ok, _} = Code.string_to_quoted(src)

    [{:alter, "reviews", changes}] = rename(ops, "reviews", stars, rating)

    assert [
             {:rename, ^stars, ^rating},
             {:modify, ^rating, %{name: :rating, type: ":integer"}} | _
           ] = changes
  end

  test "same-type renames are offered before retyped ones" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    body = %{name: :body, type: ":string", pk: false, ref: nil}
    content = %{body | name: :content}
    views = %{name: :views, type: ":integer", pk: false, ref: nil}
    ops = diff(%{"posts" => [id, body]}, %{"posts" => [id, views, content]})

    assert [{"posts", ^body, ^content}, {"posts", ^body, ^views}] = rename_candidates(ops)
    assert rename_candidates(rename(ops, "posts", body, content)) == []
  end

  test "a table renamed and altered at once is still offered as a rename" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    col = fn name, type -> %{name: name, type: type, pk: false, ref: nil} end
    stamps = [col.(:inserted_at, ":naive_datetime"), col.(:updated_at, ":naive_datetime")]
    old = %{"invoices" => [id, col.(:total, ":decimal"), col.(:number, ":string") | stamps]}

    new = %{
      "bills" => [
        id,
        col.(:total, ":decimal"),
        col.(:number, ":string"),
        col.(:paid_at, ":utc_datetime") | stamps
      ]
    }

    assert table_rename_candidates(old, new) == [{"invoices", "bills"}]

    assert [{:alter, "bills", [{:add, %{name: :paid_at}}]}] =
             diff(rename_table(old, "invoices", "bills"), new)

    # Ids and timestamps alone don't make two tables alike.
    unrelated = %{"notes" => [id, col.(:body, ":string") | stamps]}
    assert table_rename_candidates(old, unrelated) == []
  end

  test "a renamed column without a foreign key is only renamed" do
    from = %{name: :body, type: ":string", pk: false, ref: nil}
    ops = [{:alter, "posts", [{:rename, from, %{from | name: :content}}]}]

    assert render(Repo.Migrations.Rename, ops) =~
             "def change do\n    rename table(:posts), :body, to: :content\n  end"
  end

  test "foreign key indexes and constraints follow a table rename" do
    cols = [%{name: :user_id, type: "references(:users)", pk: false, ref: "users"}]
    src = render(Repo.Migrations.RenamePosts, [{:rename_table, "posts", "articles", cols}])

    # Only if it exists: it may have another name.
    assert src =~
             ~s(IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'posts_user_id_fkey' AND conrelid = '"articles"'::regclass\) THEN)

    assert src =~
             "drop_if_exists index(:articles, [:user_id], name: \"posts_user_id_index\")\n    create index(:articles, [:user_id])"

    assert src =~
             ~s(ALTER TABLE "articles" RENAME CONSTRAINT "posts_user_id_fkey" TO "articles_user_id_fkey")
  end

  test "a renamed constraint is looked up under the name Postgres cut to 63 bytes" do
    long = String.duplicate("a", 60)
    cols = [%{name: :user_id, type: "references(:users)", pk: false, ref: "users"}]
    src = render(Repo.Migrations.Rename, [{:rename_table, "posts", long, cols}])
    cut = binary_part("#{long}_user_id_fkey", 0, 63)

    assert src =~ ~s(WHERE conname = 'posts_user_id_fkey')
    assert src =~ ~s(WHERE conname = '#{cut}')
    assert src =~ ~s(RENAME CONSTRAINT "#{cut}" TO "posts_user_id_fkey")
    refute src =~ "#{long}_user_id_fkey"
  end

  test "@schema_prefix goes into table, index and references" do
    snap = snapshot([Invoice, Customer])
    assert Map.keys(snap) == ["billing.customers", "billing.invoices"]

    src = render(Repo.Migrations.Billing, diff(%{}, snap))
    assert src =~ "create table(:customers, prefix: \"billing\") do"
    assert src =~ "add :customer_id, references(:customers, prefix: \"billing\")"
    assert src =~ "create index(:invoices, [:customer_id], prefix: \"billing\")"
    assert {:ok, _} = Code.string_to_quoted(src)
  end

  test "--safe moves foreign key indexes and validation to migrations of their own" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    user_id = %{name: :user_id, type: "references(:users)", pk: false, ref: "users"}

    ops = [
      {:create, "comments", [id, user_id]},
      {:alter, "posts",
       [
         {:rename, user_id, %{user_id | name: :author_id}},
         {:remove, %{user_id | name: :editor_id}}
       ]},
      {:alter, "reviews", [{:modify, user_id, %{user_id | type: ":bigint", ref: nil}}]}
    ]

    assert [
             {"_drop_indexes", drops},
             {"", main},
             {"_add_indexes", adds},
             {"_validate_foreign_keys", validate}
           ] =
             render_safe(Repo.Migrations.Safe, ops)

    assert drops =~ "defmodule Repo.Migrations.SafeDropIndexes do"
    assert drops =~ "@disable_ddl_transaction true\n  @disable_migration_lock true"
    assert drops =~ "drop_if_exists index(:posts, [:editor_id], concurrently: true)"

    assert main =~ "add :user_id, references(:users, validate: false)"
    assert main =~ "remove :editor_id, references(:users)\n"

    assert main =~
             ~s(ALTER INDEX IF EXISTS "posts_user_id_index" RENAME TO "posts_author_id_index")

    refute main =~ "index("

    assert adds =~ "@disable_migration_lock true"
    assert adds =~ "create index(:comments, [:user_id], concurrently: true)"

    assert validate =~
             ~s(execute ~s|ALTER TABLE "comments" VALIDATE CONSTRAINT "comments_user_id_fkey"|, "")

    assert main =~ "modify :user_id, references(:users, validate: false), from: :bigint"
    assert validate =~ ~s(VALIDATE CONSTRAINT "reviews_user_id_fkey")

    # Nothing to index or validate: just the migration.
    assert [{"", _}] = render_safe(Repo.Migrations.Safe, [{:create, "tags", [id]}])
  end

  test "no changes, no ops" do
    snap = snapshot([User, Post, Tag])
    assert diff(snap, snap) == []
  end

  test "a new table referencing a quoted or non-ASCII column name comes after the alter that adds it" do
    id = %{name: :id, type: ":bigserial", pk: true, ref: nil}
    ext = %{name: :"ext-id", type: ":string", pk: false, ref: nil}

    ref = %{
      name: :user_ext,
      type: ~s|references(:users, column: :"ext-id", type: :string)|,
      pk: false,
      ref: "users"
    }

    old = %{"users" => [id]}
    new = %{"users" => [id, ext], "a" => [id, ref]}

    assert [{:alter, "users", _}, {:create, "a", _}] = order(diff(old, new))

    cafe = %{ext | name: :café}
    ref = %{ref | type: "references(:users, column: :café, type: :string)"}
    new = %{"users" => [id, cafe], "a" => [id, ref]}
    assert [{:alter, "users", _}, {:create, "a", _}] = order(diff(old, new))
  end
end
