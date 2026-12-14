defmodule EctoAutomigrate.MixProject do
  use Mix.Project

  @version "0.3.0"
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
        main: "readme",
        extras: ["README.md", "CHANGELOG.md"],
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
