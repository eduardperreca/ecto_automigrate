import Config

config :sample, ecto_repos: [Sample.Repo]

config :sample, Sample.Repo,
  database: "ecto_automigrate_e2e",
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  port: String.to_integer(System.get_env("PGPORT", "5432"))

# run_sqlite.sh sets this.
if database = System.get_env("E2E_SQLITE") do
  config :sample, :adapter, Ecto.Adapters.SQLite3
  config :sample, Sample.Repo, database: database
end

config :ecto_automigrate, Sample.Repo, ignore: [Sample.ReportView]

# run.sh sets this on the --safe pass: the migrations must not lean on Ecto's defaults.
if System.get_env("E2E_MIGRATION_DEFAULTS") do
  config :sample, Sample.Repo,
    migration_primary_key: [type: :binary_id],
    migration_foreign_key: [column: :uuid],
    migration_timestamps: [type: :utc_datetime_usec, inserted_at: :created_at]
end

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
