# Changelog

## 0.2.0

- Ask whether a removed and an added column of the same type are a rename, and
  generate `rename/3` when they are.
- Index every foreign key column, like the Phoenix generators.
- CI runs the generated migrations on Postgres, rolls them back and runs them
  again.

## 0.1.0

- `mix ecto.gen.auto_migration`, with `--baseline`, `--check` and `--dry-run`.
