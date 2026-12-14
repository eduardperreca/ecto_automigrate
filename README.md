# ecto_automigrate

Edit your Ecto schemas, run one command, get the migration.

```console
$ mix ecto.gen.auto_migration
* creating priv/repo/migrations/20261214224234_create_comments_and_more.exs
* writing priv/repo/schema_snapshot.exs
```

```elixir
defmodule MyApp.Repo.Migrations.CreateCommentsAndMore do
  use Ecto.Migration

  def change do
    create table(:comments) do
      add :body, :string
      add :post_id, references(:posts)
      timestamps()
    end

    create index(:comments, [:post_id])

    rename table(:posts), :body, to: :content

    alter table(:posts) do
      add :views, :integer
    end
  end
end
```

The generated file is an ordinary migration: read it, add the unique
indexes, `null: false` and defaults your schemas can't express, then run
`mix ecto.migrate` as usual.

When a column disappears and another one of the same type shows up in the
same table, the task asks before it throws the data away:

```console
Did you rename posts.body to posts.content? [Yn]
```

## Install

```elixir
def deps do
  [{:ecto_automigrate, "~> 0.2", only: :dev, runtime: false}]
end
```

## Usage

```console
mix ecto.gen.auto_migration              # name derived from the changes
mix ecto.gen.auto_migration add_views    # or pick one
mix ecto.gen.auto_migration --dry-run    # print, don't write
mix ecto.gen.auto_migration --check      # fail if schemas changed without a migration (CI)
```

**Existing project?** Bring the database up to date with your schemas, then
run this once:

```console
mix ecto.gen.auto_migration --baseline
```

It records the current schemas without generating anything, so the next
migration only holds what changes after it.

## How it works

Next to your migrations sits `priv/repo/schema_snapshot.exs`: the tables your
schemas described when the last migration was generated. The task compiles
your app, reads every Ecto schema in it, diffs them against the snapshot,
writes the migration and updates the snapshot. Commit both together. The
database is never touched.

If two branches both change schemas, the snapshot conflicts in git. Resolve
it, then run `--check` to confirm that the snapshot matches the schemas.

## What it handles

- Created and dropped tables, created in dependency order
- Added, removed and retyped columns (`modify ... from:`, so rollback works)
- Column renames, after asking
- `belongs_to` as `references/2` plus an index, including `:binary_id` and custom keys
- `many_to_many` join tables given as a table name
- `@primary_key` settings, `source:` column names, `timestamps/1`
- `Ecto.Enum`, custom `Ecto.Type`s, arrays and maps (stored as their underlying type)
- Embedded schemas become a `:map` column; virtual fields are skipped
- Several schemas over the same table are merged

Migrations use `change/0`, or `up/0` and `down/0` when a table is dropped,
so every generated migration can be rolled back. CI checks exactly that on
Postgres: it generates migrations for a sample app, runs them, rolls them
all back and runs them again ([e2e/run.sh](e2e/run.sh)).

## Limitations

- **Table renames look like a drop plus a create.** Turn them into
  `rename table(:old), to: table(:new)` by hand, or the data is lost.
- **No unique indexes, constraints, `null:` or defaults.** Schemas don't
  declare them, so add them to the generated file.
- **Type changes Postgres can't cast** (say `:string` to `:integer`) fail at
  migrate time. Replace the `modify` with an `execute` that adds a `USING`
  clause.
- One repo per app, and `@schema_prefix` is ignored.
- Every schema in your app is treated as a table, including those over views
  or tables managed elsewhere. Delete what you don't want from the generated
  file.

## License

MIT
