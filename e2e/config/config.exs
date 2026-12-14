import Config

config :sample, ecto_repos: [Sample.Repo]

config :sample, Sample.Repo,
  database: "ecto_automigrate_e2e",
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  port: String.to_integer(System.get_env("PGPORT", "5432"))

config :ecto_automigrate, Sample.Repo, ignore: [Sample.ReportView]
