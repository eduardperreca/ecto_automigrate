# Checking in CI

It is easy to change a schema and forget the migration. The tests may even pass,
if none of them touches the new field.

## Fail when a migration is missing

```console
$ mix ecto.gen.auto_migration --check
```

It writes nothing. It exits with an error, and lists the changes, when the schemas
differ from the snapshot. In GitHub Actions:

```yaml
- run: mix ecto.gen.auto_migration --check
  env:
    MIX_ENV: dev
```

The dependency is installed as `only: :dev`, so the step needs `MIX_ENV: dev` if
the rest of your workflow uses `test`. No database is needed.

## When two branches change schemas

Both write `schema_snapshot.exs`, so git reports a conflict. That is useful: it
tells you that two migrations were generated from the same starting point.

1. Resolve the conflict by keeping the changes of both sides.
2. Run `mix ecto.gen.auto_migration --check`. It passes when the snapshot matches
   the merged schemas.

If the file is hard to merge by hand and both branches already have their
migrations, record the merged schemas again with
`mix ecto.gen.auto_migration --baseline`. Check first that the two migrations
together hold every change, because `--baseline` doesn't generate anything that is
missing.
