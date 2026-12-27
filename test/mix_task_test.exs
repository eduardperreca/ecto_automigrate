defmodule Mix.Tasks.Ecto.Gen.AutoMigrationTest do
  use ExUnit.Case

  @priv "tmp/repo"

  defmodule Repo do
    def config, do: [otp_app: :ecto_automigrate, priv: "tmp/repo"]
    def __adapter__, do: nil
  end

  setup do
    File.rm_rf!("tmp")
    Mix.shell(Mix.Shell.Process)

    on_exit(fn ->
      Mix.shell(Mix.Shell.IO)
      File.rm_rf!("tmp")
    end)
  end

  defp run(args), do: Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(Repo) | args])

  defp migrations, do: @priv |> Path.join("migrations/*.exs") |> Path.wildcard() |> Enum.sort()

  test "versions go after the newest one, even if it isn't a valid date" do
    for file <- ~w(00000000000001_init.exs 20240230120000_x.exs 29990101000000_future.exs),
        do: File.mkdir_p!("#{@priv}/migrations") && File.touch!("#{@priv}/migrations/#{file}")

    File.write!("#{@priv}/schema_snapshot.exs", "%{version: 1, tables: [{\"gone\", []}]}")
    run(["drop_gone"])

    assert List.last(migrations()) == "#{@priv}/migrations/29990101000001_drop_gone.exs"
  end
end
