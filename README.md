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

When a table or column disappears and a similar one shows up under
another name, the task asks before it throws the data away:

```console
Did you rename table tags to labels? [Yn]
Did you rename posts.body to posts.content? [Yn]
Did you rename reviews.stars to reviews.rating and change its type from :integer to :float? [yN]
```

A table counts as similar when more than half of its columns match, ids and
timestamps aside, so it can be renamed and altered in one go. A column can be
renamed and retyped at once: it is renamed, then modified under its new name.

## Install

```elixir
def deps do
  [{:ecto_automigrate, "~> 0.6", only: :dev, runtime: false}]
end
```

## Usage

```console
mix ecto.gen.auto_migration              # name derived from the changes
mix ecto.gen.auto_migration add_views    # or pick one
mix ecto.gen.auto_migration --dry-run    # print, don't write
mix ecto.gen.auto_migration --check      # fail if schemas changed without a migration (CI)
mix ecto.gen.auto_migration --safe       # split it up for a database in use
mix ecto.gen.auto_migration --migrations-path priv/repo/other   # another folder
```

**Database in use?** A plain migration builds foreign key indexes and checks
new foreign keys inside one transaction, which blocks writes to the tables
involved while it runs. With `--safe` the migration is split in up to four
files, run in this order:

```console
$ mix ecto.gen.auto_migration --safe
* creating priv/repo/migrations/20261227114149_alter_posts_and_more_drop_indexes.exs
* creating priv/repo/migrations/20261227114150_alter_posts_and_more.exs
* creating priv/repo/migrations/20261227114151_alter_posts_and_more_add_indexes.exs
* creating priv/repo/migrations/20261227114152_alter_posts_and_more_validate_foreign_keys.exs
```

1. `_drop_indexes`: indexes of removed foreign keys, dropped with
   `concurrently: true`
2. the changes, with new foreign keys added as `references(..., validate: false)`
   and foreign key indexes renamed instead of rebuilt
3. `_add_indexes`: indexes of new foreign keys, created with `concurrently: true`
4. `_validate_foreign_keys`: `VALIDATE CONSTRAINT` for each new foreign key,
   which doesn't block writes

The index migrations set `@disable_ddl_transaction` and
`@disable_migration_lock`, as concurrent index builds need. Files with
nothing to do are left out, and every file can be rolled back.

`--safe` doesn't make removals, renames or type changes safe, and doesn't
backfill or add `NOT NULL`: those need a deploy order or a data migration
only you can write. [Safe Ecto Migrations](https://github.com/fly-apps/safe-ecto-migrations)
explains how.

**Existing project?** Bring the database up to date with your schemas, then
run this once:

```console
mix ecto.gen.auto_migration --baseline
```

It records the current schemas without generating anything, so the next
migration only holds what changes after it.

**Several repos, or schemas that aren't tables?** Every schema in your app
belongs to every repo in its `:ecto_repos` until you narrow it down; in an
umbrella, a repo gets the schemas of every app that lists it. Modules match
with everything nested under them:

```elixir
config :ecto_automigrate, MyApp.Repo, ignore: [MyApp.Reports.DailyView]
config :ecto_automigrate, MyApp.BillingRepo, only: [MyApp.Billing]
```

In an umbrella, run the task from the umbrella root, not from one of its apps,
and list the repo in `:ecto_repos` of every app with schemas on it (Phoenix
umbrellas list it only in the repo's own app). The tables of an app that
doesn't would be dropped; the task warns when a migration drops tables.

## Guides

- [Getting started](guides/getting_started.md)
- [Existing projects](guides/existing_projects.md)
- [Renames and edits by hand](guides/renames_and_edits.md)
- [Migrations for a database in use](guides/safe_migrations.md)
- [Checking in CI](guides/ci.md)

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
- Table and column renames, after asking
- `belongs_to` as `references/2` plus an index, including `:binary_id` and custom keys
- `many_to_many` join tables given as a table name
- `@primary_key`, `@schema_prefix`, `source:` column names, `timestamps/1`
- `Ecto.Enum`, custom `Ecto.Type`s, arrays and maps (stored as their underlying type)
- Embedded schemas become a `:map` column; virtual fields are skipped
- Several schemas over the same table are merged
- Repos that set `migration_primary_key`, `migration_timestamps` or
  `migration_foreign_key`: the migration then spells out the primary key,
  timestamps and references, so the database still matches the schemas

Migrations use `change/0`, or `up/0` and `down/0` when a table is dropped,
so every generated migration can be rolled back. CI checks exactly that on
Postgres: it generates migrations for a sample app, runs them, rolls them
all back and runs them again ([e2e/run.sh](e2e/run.sh)). It does this with and
without `--safe`, and runs [excellent_migrations](https://github.com/Artur-Sulej/excellent_migrations)
on the result: the `--safe` migrations must pass, with the checks for
removals, renames, type changes and raw SQL turned off
([e2e/config/config.exs](e2e/config/config.exs)). The same app, without
`--safe`, runs on SQLite ([e2e/run_sqlite.sh](e2e/run_sqlite.sh)).

## Limitations

- **Rename guesses are guesses.** A column is offered as renamed only if it
  keeps its primary key flag and the table it references, and a table only
  if it keeps more than half of its columns. Anything else shows up as a drop
  plus a create: split the change in two migrations, or fix it by hand.
- **Renames follow Ecto's default constraint names.** Renaming a table or a
  foreign key column also renames its constraint, `table_column_fkey`, with
  Postgres' `RENAME CONSTRAINT`, if a constraint has that name. One with
  another name (say, from a table renamed with 0.3.0 or earlier) keeps it.
- **No unique indexes, constraints, `null:` or defaults.** Schemas don't
  declare them, so add them to the generated file.
- **Type changes Postgres can't cast** (say `:string` to `:integer`) fail at
  migrate time. Replace the `modify` with an `execute` that adds a `USING`
  clause.
- **SQLite can't change a column's type.** The migration gets a `TODO` comment in
  place of the change, and the task names the column. Often the old type will do,
  as SQLite doesn't enforce it; if not, rebuild the table by hand. `--safe` is
  for Postgres only.
- **MySQL isn't supported yet**: see [#8](https://github.com/eduardperreca/ecto_automigrate/issues/8).
- Postgres schemas used as prefixes must exist: create them with `execute`.
- **A `belongs_to` to a schema whose table is in another database** still
  becomes `references(...)`. Change that line of the generated migration to
  a plain column: the snapshot keeps the reference, so it isn't generated again.
- **`--safe` renames a foreign key index only if it exists.** A table created
  before 0.2 or recorded with `--baseline` may have none, and still won't
  after the rename. Without `--safe`, the index is created.

## Compared to other tools

- [Ash](https://ash-hq.org) generates migrations with
  `mix ash_postgres.generate_migrations`, from Ash resources. It is the most
  complete option if your app is built on Ash. ecto_automigrate works on plain
  `Ecto.Schema` modules.
- [yacto](https://github.com/gumi/yacto) also generates migrations, but
  schemas must `use Yacto.Schema` and declare nullability, sizes and indexes
  in its own `meta:` and `index` options. It also covers sharded databases and
  XA transactions. Its docs are in Japanese; the last release is 2.1.1, from
  August 2024.

## See also

Other Ecto libraries from the same author:

- [ecto_partition](https://github.com/eduardperreca/ecto_partition): create and drop time-range Postgres partitions from your app
- [ecto_api_keys](https://github.com/eduardperreca/ecto_api_keys): prefixed, hashed API keys with scopes, rotation and a Plug
- [nplusone](https://github.com/eduardperreca/nplusone): find N+1 queries per request, LiveView event, Oban job or test

## License

MIT
