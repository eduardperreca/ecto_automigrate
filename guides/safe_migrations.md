# Migrations for a database in use

On a small table every migration is quick. On a large one that your application is
using, some changes block writes for as long as they run. `--safe` avoids the ones
that `ecto_automigrate` itself would cause. It is for Postgres only.

## The problem

Suppose a schema gets a `belongs_to`. The plain migration does two slow things in
one transaction:

- it adds a foreign key, and Postgres checks every existing row;
- it creates an index, which blocks writes to the table while it is built.

## With `--safe`

```console
$ mix ecto.gen.auto_migration --safe
```

The same change is split in up to four files, which run in this order:

| File | What it does |
| --- | --- |
| `_drop_indexes` | Drops the indexes of removed foreign keys, concurrently |
| no suffix | The changes. New foreign keys are added with `validate: false` |
| `_add_indexes` | Creates the indexes of new foreign keys, concurrently |
| `_validate_foreign_keys` | Checks the existing rows, without blocking writes |

Files with nothing to do aren't written. Every file can be rolled back.

The ones that work on indexes set `@disable_ddl_transaction` and
`@disable_migration_lock`, because Postgres can't build an index concurrently
inside a transaction. If one of them is interrupted, Postgres leaves an invalid
index behind: drop it before you run the migration again.

## What it doesn't solve

`--safe` changes how foreign keys and their indexes are made. These still need a
plan of your own:

- **Removing a column.** Code that is still running selects it. First deploy the
  code that doesn't use the column, then remove it.
- **Renaming a column or a table.** The old code and the new code expect different
  names during a deploy.
- **Changing a type.** Postgres may rewrite the whole table.
- **`null: false` on an existing column.** Fill the rows first, in a migration of
  its own.

[Safe Ecto Migrations](https://github.com/fly-apps/safe-ecto-migrations) explains
each of these. [excellent_migrations](https://hex.pm/packages/excellent_migrations)
finds them in your migrations and works well next to `--safe`.
