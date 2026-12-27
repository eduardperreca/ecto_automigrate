# Getting started

This guide sets up `ecto_automigrate` and generates a first migration.

## Install

```elixir
def deps do
  [{:ecto_automigrate, "~> 0.5", only: :dev, runtime: false}]
end
```

If your project already has migrations, do the steps in
[Existing projects](existing_projects.md) first.

## Change a schema

Start from an ordinary Ecto schema:

```elixir
defmodule MyApp.Blog.Post do
  use Ecto.Schema

  schema "posts" do
    field :title, :string
    field :body, :string
    has_many :comments, MyApp.Blog.Comment
    timestamps()
  end
end
```

Add a field to it:

```elixir
field :views, :integer
```

## Generate the migration

```console
$ mix ecto.gen.auto_migration
* creating priv/repo/migrations/20261214224234_alter_posts.exs
* writing priv/repo/schema_snapshot.exs
```

To see the migration without writing it, add `--dry-run`. To choose the name, put
it after the task: `mix ecto.gen.auto_migration add_views`.

## Read it, then run it

The file is an ordinary migration, and it is yours to edit. Schemas don't say
everything about a table, so this is when you add what is missing: unique
indexes, `null: false`, defaults and check constraints.

```elixir
alter table(:posts) do
  add :views, :integer, null: false, default: 0
end
```

```console
$ mix ecto.migrate
```

Your edits are safe. The next migration is computed from the snapshot, not from
the file you changed or from the database.

## Commit both files

`priv/repo/schema_snapshot.exs` records the tables your schemas described when
the migration was generated. Commit it together with the migration: without it,
your colleagues' next migration would contain your changes again.

## Next

- [Renames and edits by hand](renames_and_edits.md)
- [Migrations for a database in use](safe_migrations.md)
- [Checking in CI](ci.md)
