#!/bin/sh
# Generates migrations for a sample app, runs them on Postgres, rolls them all back.
# Needs Postgres on localhost (user and password "postgres"; PGPORT to override the port).
set -eu
cd "$(dirname "$0")"
sql() { mix run -e "Sample.Repo.start_link(); IO.inspect(Sample.Repo.query!(\"$1\").rows)"; }

rm -rf priv
cp schemas_v1.ex lib/schemas.ex
mix deps.get
mix ecto.drop --quiet
mix ecto.create --quiet
sql "create schema billing"
mix ecto.gen.auto_migration
mix ecto.migrate
sql "insert into posts (title, body, inserted_at, updated_at) values ('t', 'kept', now(), now())"
sql "insert into tags (id, name) values (gen_random_uuid(), 'kept')"

cp schemas_v2.ex lib/schemas.ex
if mix ecto.gen.auto_migration --check; then echo "--check should fail on changed schemas"; exit 1; fi
yes | mix ecto.gen.auto_migration # yes: tags -> labels, billing.invoices -> billing.bills, posts.body -> posts.content
mix ecto.migrate
sql "select content from posts" | grep -q kept || { echo "the column rename lost data"; exit 1; }
sql "select name from labels" | grep -q kept || { echo "the table rename lost data"; exit 1; }
sql "select indexname from pg_indexes where schemaname = 'billing'" | grep -q bills_customer_id_index || { echo "the renamed table lost its index"; exit 1; }
if grep -q report_view priv/repo/migrations/*; then echo "an ignored schema got a table"; exit 1; fi

mix ecto.rollback --all
mix ecto.migrate
mix ecto.gen.auto_migration --check
echo "e2e ok"
