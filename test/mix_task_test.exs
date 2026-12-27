defmodule Mix.Tasks.Ecto.Gen.AutoMigrationTest do
  use ExUnit.Case

  # Glob characters in the path: it must be listed, not matched.
  @priv "tmp/[x]/repo"

  defmodule Repo do
    def config, do: [otp_app: :ecto_automigrate, priv: "tmp/[x]/repo"]
    def __adapter__, do: nil
  end

  defmodule ChildRepo do
    def config, do: [otp_app: :child]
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

  defp migrations, do: "#{@priv}/migrations" |> File.ls!() |> Enum.sort()

  test "versions go after the newest one, even if it isn't a valid date" do
    File.mkdir_p!("#{@priv}/migrations")

    for file <- ~w(00000000000001_init.exs 20240230120000_x.exs 29990101000000_future.exs),
        do: File.touch!("#{@priv}/migrations/#{file}")

    File.write!("#{@priv}/schema_snapshot.exs", "%{version: 1, tables: [{\"gone\", []}]}")
    run(["drop_gone"])

    assert List.last(migrations()) == "29990101000001_drop_gone.exs"
  end

  test "existing migrations are found under a path with glob characters" do
    File.mkdir_p!("#{@priv}/migrations")
    File.touch!("#{@priv}/migrations/29990101000000_drop_gone.exs")
    assert_raise Mix.Error, ~r/--baseline/, fn -> run([]) end

    File.write!("#{@priv}/schema_snapshot.exs", "%{version: 1, tables: [{\"gone\", []}]}")
    run(["drop_gone"])
    assert List.last(migrations()) == "29990101000001_drop_gone_2.exs"
  end

  # ponytail: Mix.Project.deps_paths/0 is empty in a project entered with in_project, so the umbrella
  # priv path (apps/child/priv/...) is only checked by hand
  test "in an umbrella, schemas come from every app" do
    File.mkdir_p!("tmp/umbrella/apps/child/lib")
    File.mkdir_p!("tmp/umbrella/apps/other/lib")

    File.write!("tmp/umbrella/mix.exs", """
    defmodule Umbrella.MixProject do
      use Mix.Project
      def project, do: [apps_path: "apps"]
    end
    """)

    File.write!("tmp/umbrella/apps/child/mix.exs", """
    defmodule Child.MixProject do
      use Mix.Project
      def project, do: [app: :child, version: "0.1.0", lockfile: "../../mix.lock"]
    end
    """)

    File.write!("tmp/umbrella/apps/child/lib/note.ex", """
    defmodule Child.Note do
      use Ecto.Schema
      schema "notes", do: field(:body, :string)
    end
    """)

    # Another app that uses the same repo.
    File.write!("tmp/umbrella/apps/other/mix.exs", """
    defmodule Other.MixProject do
      use Mix.Project
      def project, do: [app: :other, version: "0.1.0", lockfile: "../../mix.lock"]
    end
    """)

    File.write!("tmp/umbrella/apps/other/lib/label.ex", """
    defmodule Other.Label do
      use Ecto.Schema
      schema "labels", do: field(:name, :string)
    end
    """)

    # Compiling the umbrella prunes the code path to its deps, which are none: load what the
    # task needs first, and put the path back after.
    for app <- [:ecto, :ecto_automigrate, :mix],
        do: app |> Application.spec(:modules) |> Code.ensure_all_loaded!()

    paths = :code.get_path()

    Mix.Project.in_project(:umbrella, "tmp/umbrella", fn _ ->
      Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(ChildRepo), "--dry-run"])
    end)

    assert_received {:mix_shell, :info, ["defmodule " <> _ = source]}
    assert source =~ "create table(:notes)"
    assert source =~ "create table(:labels)"

    # Run in one app only, it would miss the tables of the others.
    assert_raise Mix.Error, ~r/umbrella root/, fn ->
      Mix.Project.in_project(:child, "tmp/umbrella/apps/child", fn _ ->
        Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(ChildRepo), "--dry-run"])
      end)
    end

    :code.set_path(paths)
  end
end
