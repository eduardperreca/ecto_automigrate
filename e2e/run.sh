#!/bin/sh
# Generates migrations for a sample app, runs them on Postgres, rolls them all back.
# Then does it again with --safe and other migration defaults, and checks both outputs with excellent_migrations.
# Needs Postgres on localhost (user and password "postgres"; PGPORT to override the port).
set -eu
cd "$(dirname "$0")"
sql() { mix run -e "Sample.Repo.start_link(); IO.inspect(Sample.Repo.query!(\"$1\").rows)"; }

mix deps.get

for safe in "" --safe; do
  echo "e2e: mix ecto.gen.auto_migration $safe"
  if [ -n "$safe" ]; then export E2E_MIGRATION_DEFAULTS=1; fi # see config/config.exs
  rm -rf priv
  cp schemas_v1.ex lib/schemas.ex
  mix ecto.drop --quiet
  mix ecto.create --quiet
  sql "create schema billing"
  mix ecto.gen.auto_migration $safe
  mix ecto.migrate
  sql "insert into posts (title, body, inserted_at, updated_at) values ('t', 'kept', now(), now())"
  sql "insert into tags (id, name) values (gen_random_uuid(), 'kept')"
  sql "insert into reviews (stars) values (4)"

  cp schemas_v2.ex lib/schemas.ex
  if mix ecto.gen.auto_migration --check; then echo "--check should fail on changed schemas"; exit 1; fi
  yes | mix ecto.gen.auto_migration $safe # yes: tags -> labels, billing.invoices -> billing.bills (and a new column), posts.body -> posts.content, reviews.user_id -> reviews.author_id, reviews.stars -> reviews.rating (and :integer -> :float)
  mix ecto.migrate
  sql "select content from posts" | grep -q kept || { echo "the column rename lost data"; exit 1; }
  sql "select name from labels" | grep -q kept || { echo "the table rename lost data"; exit 1; }
  sql "select rating from reviews" | grep -q 4 || { echo "the rename and retype lost data"; exit 1; }
  sql "select paid_at from billing.bills"
  sql "select indexname from pg_indexes where schemaname = 'billing'" | grep -q bills_customer_id_index || { echo "the renamed table lost its index"; exit 1; }
  sql "select conname from pg_constraint where conrelid = 'billing.bills'::regclass" | grep -q bills_customer_id_fkey || { echo "the renamed table kept its old constraint name"; exit 1; }
  if grep -q report_view priv/repo/migrations/*; then echo "an ignored schema got a table"; exit 1; fi

  # The name of a renamed foreign key is free again: its index and constraint were renamed too.
  sed 's/# v3: //' schemas_v2.ex > lib/schemas.ex
  mix ecto.gen.auto_migration $safe
  mix ecto.migrate

  mix ecto.rollback --all
  mix ecto.migrate
  if sql "select conname from pg_constraint where not convalidated" | grep -q fkey; then echo "a foreign key was left NOT VALID"; exit 1; fi
  mix ecto.gen.auto_migration --check

  if [ -z "$safe" ]; then
    mix excellent_migrations.check_safety || true # report only: plain output isn't meant to pass
  else
    mix excellent_migrations.check_safety
  fi
done
echo "e2e ok"
