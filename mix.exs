defmodule EctoAutomigrate.MixProject do
  use Mix.Project

  @version "0.6.0"
  @source_url "https://github.com/eduardperreca/ecto_automigrate"

  def project do
    [
      app: :ecto_automigrate,
      version: @version,
      elixir: "~> 1.15",
      deps: deps(),
      description: "Generate Ecto migrations from changes to your Ecto schemas.",
      package: [licenses: ["MIT"], links: %{"GitHub" => @source_url}],
      docs: [
        main: "EctoAutomigrate",
        extras: [
          "README.md",
          "guides/getting_started.md",
          "guides/existing_projects.md",
          "guides/renames_and_edits.md",
          "guides/safe_migrations.md",
          "guides/ci.md",
          "CHANGELOG.md"
        ],
        groups_for_extras: [Guides: ~r"guides/"],
        groups_for_docs: [
          Snapshots: &(&1[:group] == :snapshots),
          Renames: &(&1[:group] == :renames),
          Rendering: &(&1[:group] == :rendering)
        ],
        source_url: @source_url,
        source_ref: "v#{@version}"
      ]
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp deps do
    [
      {:ecto, "~> 3.10"},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false}
    ]
  end
end
