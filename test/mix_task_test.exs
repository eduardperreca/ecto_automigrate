defmodule Mix.Tasks.Ecto.Gen.AutoMigrationTest do
  use ExUnit.Case

  # Glob characters in the path: it must be listed, not matched.
  @priv "tmp/[x]/repo"

  defmodule Note do
    use Ecto.Schema
    schema("notes", do: field(:body, :string))
  end

  defmodule Repo do
    def config, do: [otp_app: :fixture, priv: "tmp/[x]/repo"]
    def __adapter__, do: nil
  end

  defmodule NoAppRepo do
    def config, do: [otp_app: :no_such_app, priv: "tmp/[x]/repo"]
    def __adapter__, do: nil
  end

  defmodule SQLiteRepo do
    def config, do: [otp_app: :fixture, priv: "tmp/[x]/repo"]
    def __adapter__, do: Ecto.Adapters.SQLite3
  end

  defmodule NoSchemasRepo do
    def config, do: [otp_app: :ecto_automigrate, priv: "tmp/[x]/repo"]
    def __adapter__, do: nil
  end

  setup_all do
    :application.load({:application, :fixture, [modules: [Note], vsn: ~c"0.1.0"]})
    :ok
  end

  defmodule ChildRepo do
    def config, do: [otp_app: :child]
    def __adapter__, do: nil
  end

  defmodule SoloRepo do
    def config, do: [otp_app: :solo]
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
    assert_received {:mix_shell, :error, ["Dropping gone. If their schemas still exist" <> _]}
  end

  test "a lockfile elsewhere, without an umbrella, is fine" do
    File.mkdir_p!("tmp/shared/app")

    File.write!("tmp/shared/app/mix.exs", """
    defmodule SharedApp.MixProject do
      use Mix.Project
      def project, do: [app: :app, version: "0.1.0", lockfile: "../mix.lock"]
    end
    """)

    in_fixture("tmp/shared/app", fn -> assert dry_run(Repo) =~ "create table(:notes)" end)
  end

  test "a .formatter.exs next to the migrations isn't one" do
    File.mkdir_p!("#{@priv}/migrations")
    File.touch!("#{@priv}/migrations/.formatter.exs")
    run(["create_notes"])
    assert [_, "schema_snapshot.exs"] = Enum.sort(File.ls!(@priv))
    assert [".formatter.exs", _] = migrations()
  end

  test "an otp_app that is only a config key is skipped, the project's own app must load" do
    Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(NoAppRepo)])
    assert_received {:mix_shell, :info, ["No schema changes" <> _]}

    # No compilers, so no .app file.
    File.mkdir_p!("tmp/noapp")

    File.write!("tmp/noapp/mix.exs", """
    defmodule Noapp.MixProject do
      use Mix.Project
      def project, do: [app: :noapp, version: "0.1.0", compilers: []]
    end
    """)

    assert_raise Mix.Error, ~r/Could not load :noapp/, fn ->
      in_fixture("tmp/noapp", fn -> dry_run(Repo) end)
    end
  end

  test "no schemas at all for a snapshot with tables stops the task" do
    File.mkdir_p!(@priv)
    File.write!("#{@priv}/schema_snapshot.exs", "%{version: 1, tables: [{\"gone\", []}]}")

    for args <- [[], ["--baseline"]] do
      assert_raise Mix.Error, ~r/Found no schemas/, fn ->
        Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(NoSchemasRepo) | args])
      end
    end

    assert File.ls!(@priv) == ["schema_snapshot.exs"]
  end

  test "existing migrations are found under a path with glob characters" do
    File.mkdir_p!("#{@priv}/migrations")
    File.touch!("#{@priv}/migrations/29990101000000_drop_gone.exs")
    assert_raise Mix.Error, ~r/--baseline/, fn -> run([]) end

    File.write!("#{@priv}/schema_snapshot.exs", "%{version: 1, tables: [{\"gone\", []}]}")
    run(["drop_gone"])
    assert List.last(migrations()) == "29990101000001_drop_gone_2.exs"
  end

  test "a snapshot written by a newer version stops the task" do
    File.mkdir_p!(@priv)
    snapshot = "%{version: 2, tables: []}"
    File.write!("#{@priv}/schema_snapshot.exs", snapshot)

    assert_raise Mix.Error,
                 ~r/newer ecto_automigrate \(snapshot version 2\).*mix deps.update ecto_automigrate/s,
                 fn -> run([]) end

    assert File.read!("#{@priv}/schema_snapshot.exs") == snapshot
  end

  test "--migrations-path writes the migration and its snapshot there" do
    path = "#{@priv}/other"
    run(["--migrations-path", path, "create_notes"])

    assert [migration, "schema_snapshot.exs"] = Enum.sort(File.ls!(path))
    assert migration =~ ~r/^\d{14}_create_notes\.exs$/
    assert File.ls!(@priv) == ["other"]

    run(["--migrations-path", path, "--check"])
    assert_received {:mix_shell, :info, ["No schema changes" <> _]}
  end

  test "--migrations-path with the default folder keeps the usual snapshot" do
    run(["--migrations-path", "#{@priv}/migrations"])
    assert Enum.sort(File.ls!(@priv)) == ["migrations", "schema_snapshot.exs"]
  end

  test "on SQLite, a type change is a TODO with a warning, and --safe is refused" do
    File.mkdir_p!(@priv)

    File.write!("#{@priv}/schema_snapshot.exs", """
    %{version: 1, tables: [{"notes", [
      %{name: :id, type: ":bigserial", pk: true, ref: nil},
      %{name: :body, type: ":integer", pk: false, ref: nil}
    ]}]}
    """)

    assert dry_run(SQLiteRepo) =~ "# TODO: SQLite can't change :body from :integer to :string"
    assert_received {:mix_shell, :error, ["SQLite can't change notes.body" <> _]}

    assert_raise Mix.Error, ~r/--safe is for Postgres/, fn ->
      Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(SQLiteRepo), "--safe"])
    end
  end

  test "--migrations-path refuses several repos" do
    assert_raise Mix.Error, ~r/one repo at a time/, fn ->
      run(["-r", inspect(NoAppRepo), "--migrations-path", "tmp/other"])
    end

    refute File.exists?("tmp/other")
  end

  # ponytail: Mix.Project.deps_paths/0 is empty in a project entered with in_project, so the umbrella
  # priv path (apps/child/priv/...) is only checked by hand
  defp umbrella_app(app, schema, table) do
    dir = "tmp/umbrella/apps/#{app}"
    module = Macro.camelize("#{app}")
    File.mkdir_p!("#{dir}/lib")

    File.write!("#{dir}/mix.exs", """
    defmodule #{module}.MixProject do
      use Mix.Project
      def project, do: [app: :#{app}, version: "0.1.0", lockfile: "../../mix.lock"]
    end
    """)

    File.write!("#{dir}/lib/schema.ex", """
    defmodule #{module}.#{schema} do
      use Ecto.Schema
      schema "#{table}", do: field(:name, :string)
    end
    """)
  end

  defp in_fixture(dir \\ "tmp/umbrella", fun) do
    # Compiling the umbrella prunes the code path to its deps, which are none: load what the
    # task needs first, and put the path back after.
    for app <- [:ecto, :ecto_automigrate, :mix],
        do: app |> Application.spec(:modules) |> Code.ensure_all_loaded!()

    paths = :code.get_path()

    try do
      Mix.Project.in_project(String.to_atom(Path.basename(dir)), dir, fn _ -> fun.() end)
    after
      :code.set_path(paths)
    end
  end

  defp dry_run(repo) do
    Mix.Tasks.Ecto.Gen.AutoMigration.run(["-r", inspect(repo), "--dry-run"])
    assert_received {:mix_shell, :info, ["defmodule " <> _ = source]}
    source
  end

  test "in an umbrella, a repo gets the schemas of the apps that use it" do
    File.mkdir_p!("tmp/umbrella")

    File.write!("tmp/umbrella/mix.exs", """
    defmodule Umbrella.MixProject do
      use Mix.Project
      def project, do: [apps_path: "apps"]
    end
    """)

    umbrella_app(:child, Note, "notes")
    # other shares the child's repo, solo has a repo of its own.
    umbrella_app(:other, Label, "labels")
    umbrella_app(:solo, Item, "items")
    Application.put_env(:other, :ecto_repos, [ChildRepo])
    Application.put_env(:solo, :ecto_repos, [SoloRepo])
    on_exit(fn -> for app <- [:other, :solo], do: Application.delete_env(app, :ecto_repos) end)

    in_fixture(fn ->
      child = dry_run(ChildRepo)
      assert child =~ "create table(:notes)"
      assert child =~ "create table(:labels)"
      refute child =~ "create table(:items)"

      solo = dry_run(SoloRepo)
      assert solo =~ "create table(:items)"
      refute solo =~ "create table(:notes)"
    end)

    # Run in one app only, it would miss the tables of the others.
    assert_raise Mix.Error, ~r/umbrella root/, fn ->
      in_fixture("tmp/umbrella/apps/child", fn -> dry_run(ChildRepo) end)
    end
  end
end
