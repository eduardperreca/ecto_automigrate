# Existing projects

`ecto_automigrate` compares your schemas with a snapshot. A project that already
has migrations needs a first snapshot, so that the tables it has aren't created
again.

## Record a baseline

1. Run your migrations, so that the database matches your schemas.
2. Record the schemas as they are:

   ```console
   $ mix ecto.gen.auto_migration --baseline
   * writing priv/repo/schema_snapshot.exs
   ```

3. Commit the snapshot.

No migration is generated. The next one holds only what changes from here on.

The task never looks at the database. If a schema and its table already differ,
the baseline hides the difference: fix it with a migration of your own.

## Schemas that aren't tables

Schemas over a database view, or over a table that another application owns,
shouldn't be migrated. Leave them out:

```elixir
config :ecto_automigrate, MyApp.Repo, ignore: [MyApp.Reports.DailyView]
```

A module matches with everything nested under it, so `MyApp.Reports` covers
`MyApp.Reports.DailyView` too.

## Several repos

Every schema belongs to every repo in `:ecto_repos` until you say which ones it
should have:

```elixir
config :ecto_automigrate, MyApp.Repo, ignore: [MyApp.Billing]
config :ecto_automigrate, MyApp.BillingRepo, only: [MyApp.Billing]
```

Each repo has its own snapshot, next to its migrations. Use `-r` to work on one:

```console
$ mix ecto.gen.auto_migration -r MyApp.BillingRepo
```

## Umbrellas

Run the task from the umbrella root. A repo gets the schemas of every app that
lists it in `:ecto_repos`, so list it in each app that has schemas on it:

```elixir
config :shop, ecto_repos: [MyApp.Repo]
config :accounts, ecto_repos: [MyApp.Repo]
```

Phoenix umbrellas list the repo only in its own app. The tables of an app that
doesn't list it look as if they had been removed, and the migration would drop
them. The task prints a warning whenever a migration drops tables: read it.
