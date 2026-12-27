# Renames and edits by hand

Schemas say what a table looks like now, not how it got there. This guide covers
the changes where that matters.

## Renames

A renamed field looks like one that was removed and another that was added.
Treated that way, its data would be lost, so the task asks:

```console
Did you rename posts.body to posts.content? [Yn]
```

Answer yes and the migration keeps the data:

```elixir
rename table(:posts), :body, to: :content
```

Tables work the same way. A table is offered as renamed when more than half of
its columns match, not counting ids and timestamps.

A field renamed and changed in type at once is offered too, but there the default
answer is no:

```console
Did you rename reviews.stars to reviews.rating and change its type from :integer to :float? [yN]
```

If the task doesn't offer a rename you made, split the change in two migrations,
or write the `rename` yourself.

## Changes of type

The migration has a `modify` that can be rolled back:

```elixir
modify :age, :string, from: :integer
```

Postgres can't convert every type by itself. From `:string` to `:integer` it needs
to be told how, so replace the `modify` with:

```elixir
execute "ALTER TABLE posts ALTER COLUMN age TYPE integer USING age::integer",
        "ALTER TABLE posts ALTER COLUMN age TYPE varchar(255)"
```

## What to add yourself

| In the migration | Why it isn't generated |
| --- | --- |
| `null: false` | `validate_required/3` is in a changeset, not in the schema |
| `default:` | A schema default is set by Elixir, not by the database |
| Unique indexes | `unique_constraint/3` is in a changeset too |
| Check constraints | Schemas have no place for them |
| `CREATE SCHEMA` for a prefix | The prefix is assumed to exist |
| `on_delete:` | In a schema it is an option of `has_many`, handled by Ecto |

These edits don't come back as differences later, because the snapshot only
stores what schemas say.

## A reference to another database

A `belongs_to` to a schema whose table is in another database still becomes
`references(...)`. Change that line to a plain column:

```elixir
add :account_id, :bigint
```
