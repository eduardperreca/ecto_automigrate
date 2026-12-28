#!/bin/sh
# Generates migrations for the sample app of run.sh, runs them on SQLite, rolls them all back.
# Shares lib/schemas.ex and priv with run.sh: don't run both at once.
set -eu
cd "$(dirname "$0")"
export MIX_BUILD_PATH="$PWD/_build/sqlite" E2E_SQLITE="$PWD/_build/sqlite/e2e.db"
sql() { mix run -e "Sample.Repo.start_link(); IO.inspect(Sample.Repo.query!(\"$1\").rows)"; }
# A prefix is an attached database on SQLite: leave them out.
schemas() { sed -e '/@schema_prefix/d' "$@" > lib/schemas.ex; }

mix deps.get

rm -rf priv
schemas schemas_v1.ex
mix ecto.drop --quiet
mix ecto.create --quiet
mix ecto.gen.auto_migration
mix ecto.migrate
sql "insert into users (id, email, score, inserted_at, updated_at) values (1, 'e', 3, 'now', 'now')"
sql "insert into posts (id, title, body, user_id, inserted_at, updated_at) values (1, 't', 'kept', 1, 'now', 'now')"
sql "insert into tags (id, name) values ('a', 'kept')"
sql "insert into posts_tags (post_id, tag_id) values (1, 'a')"
sql "insert into reviews (stars, user_id) values (4, 1)"

schemas schemas_v2.ex
yes | mix ecto.gen.auto_migration # yes: the renames listed in run.sh
grep -q "TODO: SQLite can't change :score" priv/repo/migrations/* || { echo "no TODO for a type change"; exit 1; }
mix ecto.migrate
sql "select content from posts" | grep -q kept || { echo "the column rename lost data"; exit 1; }
sql "select l.name from posts_tags pt join labels l on l.id = pt.tag_id" | grep -q kept || { echo "the table rename lost data"; exit 1; }
sql "select rating, author_id from reviews" | grep -q "4, 1" || { echo "the rename and retype lost data"; exit 1; }
sql "select score from users" | grep -q 3 || { echo "the column with a TODO lost data"; exit 1; }
sql "select name from sqlite_master" | grep -q bills_customer_id_index || { echo "the renamed table lost its index"; exit 1; }

# The name of a renamed foreign key is free again.
schemas -e 's/# v3: //' schemas_v2.ex
mix ecto.gen.auto_migration
mix ecto.migrate

mix ecto.rollback --all
mix ecto.migrate
mix ecto.gen.auto_migration --check
echo "e2e sqlite ok"
