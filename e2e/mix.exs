defmodule Sample.MixProject do
  use Mix.Project

  def project do
    [
      app: :sample,
      version: "0.1.0",
      deps: [
        {:ecto_sql, "~> 3.10"},
        {:postgrex, ">= 0.0.0"},
        {:ecto_sqlite3, ">= 0.0.0"},
        {:ecto_automigrate, path: ".."},
        {:excellent_migrations, "~> 0.1", runtime: false}
      ]
    ]
  end
end
