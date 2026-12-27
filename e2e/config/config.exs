import Config

config :sample, ecto_repos: [Sample.Repo]

config :sample, Sample.Repo,
  database: "ecto_automigrate_e2e",
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  port: String.to_integer(System.get_env("PGPORT", "5432"))

config :ecto_automigrate, Sample.Repo, ignore: [Sample.ReportView]

# Operations only a person can make safe, with a deploy order or a backfill. What is
# left is what --safe has to handle: run.sh fails if its output has any of it.
config :excellent_migrations,
  skip_checks: [
    :column_removed,
    :column_renamed,
    :column_type_changed,
    :table_dropped,
    :table_renamed,
    # The generator's own SQL: renaming constraints and indexes, validating foreign keys.
    :raw_sql_executed
  ]
