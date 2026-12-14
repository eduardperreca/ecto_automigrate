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
mix ecto.gen.auto_migration
mix ecto.migrate
sql "insert into posts (title, body, inserted_at, updated_at) values ('t', 'kept', now(), now())"

cp schemas_v2.ex lib/schemas.ex
if mix ecto.gen.auto_migration --check; then echo "--check should fail on changed schemas"; exit 1; fi
yes | mix ecto.gen.auto_migration # yes: posts.body was renamed to posts.content
mix ecto.migrate
sql "select content from posts" | grep -q kept || { echo "the rename lost data"; exit 1; }

mix ecto.rollback --all
mix ecto.migrate
mix ecto.gen.auto_migration --check
echo "e2e ok"
