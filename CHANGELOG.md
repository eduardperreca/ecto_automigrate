# Changelog

## Unreleased

- SQLite: the generated migrations run on `ecto_sqlite3`. Constraints aren't
  renamed there, a type change becomes a `TODO` comment with a warning, and
  `--safe` stops with an error. CI runs the e2e app on it (#8).
- `--migrations-path` writes to another folder, like `mix ecto.gen.migration`.
  The folder keeps a snapshot of its own (#4).

### Fixed

- A snapshot written by a newer version stops the task with a message that says
  to update, instead of a `MatchError` (#5).

## 0.5.1

- Guides for the common tasks, and a main page with the public API. `EctoAutomigrate`
  has types and specs.

## 0.5.0

- `EctoAutomigrate.diff/2` no longer orders its operations; the new
  `EctoAutomigrate.order/1` does, and `render/3` calls it. Only code that
  calls `diff/2` directly and runs the result without `render/3` is affected.
- Renames are offered when other things changed too: a column renamed and
  retyped at once (renamed, then modified; no is the default answer), and a
  table renamed and altered at once (when more than half of its columns,
  ids and timestamps aside, still match). Same-type column renames are asked
  first.
- `--safe` splits a migration for a database in use: foreign key indexes are
  dropped and created with `concurrently: true` in migrations of their own,
  new foreign keys are added `NOT VALID` and validated in a last migration,
  and foreign key indexes are renamed instead of rebuilt (#6).
- CI runs excellent_migrations on the generated migrations of the e2e app,
  with and without `--safe`. The `--safe` output must pass (#7).

### Fixed

- The task no longer crashes on migration versions that aren't valid
  dates, such as `00000000000001_init.exs`.
- Umbrella projects: the task works from the umbrella root, reading the
  schemas of every app that lists the repo in `:ecto_repos` and writing to
  the `priv` of the repo's `:otp_app`, as `mix ecto.gen.migration` does.
  Run from one of the apps, it stops with an error instead of missing the
  other apps' tables. The task warns when a migration drops tables, naming them.
- The task stops with an error when the project's app, or an umbrella app
  it reads, can't be loaded, or when it finds no schemas but the snapshot
  has tables, instead of generating a drop for every table. A repo
  `:otp_app` that is only a config key, not an application, is skipped.
- Migrations are found when the project path holds glob characters such
  as `[`, `{` or `?`.
- Abstract tables (`schema "abstract table: comments"`) are skipped instead
  of becoming a table, and a `belongs_to` to one is a plain column.
- A rename no longer aborts the migration when the foreign key constraint
  doesn't have Ecto's default name: it is renamed only if it exists. Names
  longer than 63 bytes are looked up as Postgres cut them.
- A new table that references a column added to an existing table in the
  same migration (`belongs_to ..., references: :uuid`) is created after that
  column is added, in an alter of its own before the rest of that table's
  changes. Postgres still needs a unique index on the column, which
  you add by hand.
- Repos with `migration_primary_key`, `migration_timestamps` or
  `migration_foreign_key` in their config: the generated migration left the
  primary key, timestamp and reference types to those settings, so the
  database could differ from the schemas. It now spells them out. The e2e
  `--safe` pass runs with such settings.

## 0.4.0

- Renaming a foreign key column or its table renames the index and the
  constraint too. Before, adding a column under the old name failed with
  `constraint "posts_user_id_fkey" for relation "posts" already exists`.
- The constraint is renamed with raw SQL, so generated renames now need
  Postgres and Ecto's default constraint names.

## 0.3.0

- Ask about table renames too; foreign key indexes are rebuilt under the new
  table name.
- `@schema_prefix` support.
- Generate for every repo in `:ecto_repos`, and pick schemas per repo with
  `config :ecto_automigrate, MyApp.Repo, only: [...], ignore: [...]`.
- Dropping a foreign key column drops its index with `drop_if_exists`, so
  tables from before 0.2 or from `--baseline` work too.

## 0.2.0

- Ask whether a removed and an added column of the same type are a rename, and
  generate `rename/3` when they are.
- Index every foreign key column, like the Phoenix generators.
- CI runs the generated migrations on Postgres, rolls them back and runs them
  again.

## 0.1.0

- `mix ecto.gen.auto_migration`, with `--baseline`, `--check` and `--dry-run`.
