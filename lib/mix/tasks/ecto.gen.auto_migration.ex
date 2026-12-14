defmodule Mix.Tasks.Ecto.Gen.AutoMigration do
  @shortdoc "Generates a migration from changes to your Ecto schemas"

  @moduledoc """
  Compares your Ecto schemas with the snapshot taken when the last migration
  was generated, writes a migration for the difference and updates the
  snapshot.

      mix ecto.gen.auto_migration [name]

  The name defaults to one derived from the changes, such as `create_posts`.
  When a column disappears and another of the same type appears in the same
  table, the task asks whether it was renamed, so that its data is kept.
  The snapshot lives next to the migrations, in
  `priv/repo/schema_snapshot.exs`. Commit it with the migration.

  ## Options

    * `--baseline` - only write the snapshot. Run this once in a project that
      already has migrations, so the first generated migration contains only
      what changes afterwards.
    * `--check` - write nothing and exit with an error if the schemas changed
      since the last migration. Meant for CI.
    * `--dry-run` - print the migration instead of writing it.
    * `-r`, `--repo` - the repo to generate for. Defaults to the first of
      `:ecto_repos`.
  """

  use Mix.Task

  @switches [baseline: :boolean, check: :boolean, dry_run: :boolean, repo: [:string, :keep]]

  @impl true
  def run(args) do
    {opts, names} = OptionParser.parse!(args, strict: @switches, aliases: [r: :repo])
    Mix.Task.run("compile")
    [repo | _] = Mix.Ecto.parse_repo(args)
    Mix.Ecto.ensure_repo(repo, args)

    priv =
      repo.config()[:priv] ||
        "priv/#{repo |> Module.split() |> List.last() |> Macro.underscore()}"

    migrations = Path.join(priv, "migrations")
    snapshot_path = Path.join(priv, "schema_snapshot.exs")

    new = EctoAutomigrate.snapshot(schemas())

    ops =
      if opts[:baseline], do: [], else: EctoAutomigrate.diff(load(snapshot_path, migrations), new)

    cond do
      opts[:baseline] ->
        save(snapshot_path, new)

      ops == [] ->
        Mix.shell().info("No schema changes since the last migration.")

      opts[:check] ->
        Mix.raise(
          "Schemas changed without a migration:\n\n#{summary(ops)}\n\nRun mix ecto.gen.auto_migration"
        )

      true ->
        ops = ask_renames(ops, [])
        name = Macro.underscore(List.first(names) || default_name(ops))
        name = unique(migrations, name)
        module = Module.concat([repo, Migrations, Macro.camelize(name)])
        source = EctoAutomigrate.render(module, ops)

        if opts[:dry_run] do
          Mix.shell().info(source)
        else
          stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d%H%M%S")
          Mix.Generator.create_file(Path.join(migrations, "#{stamp}_#{name}.exs"), source)
          save(snapshot_path, new)
        end
    end
  end

  defp schemas do
    app = Mix.Project.config()[:app]
    Application.load(app)
    {:ok, modules} = :application.get_key(app, :modules)
    Enum.filter(modules, &(Code.ensure_loaded?(&1) and function_exported?(&1, :__schema__, 1)))
  end

  defp load(path, migrations) do
    cond do
      File.exists?(path) ->
        {%{version: 1, tables: tables}, _} = Code.eval_file(path)
        Map.new(tables)

      Path.wildcard(Path.join(migrations, "*.exs")) != [] ->
        Mix.raise("""
        No snapshot at #{path}, but the repo already has migrations.
        Run mix ecto.gen.auto_migration --baseline once (with the database
        up to date with your schemas), then generate migrations as usual.
        """)

      true ->
        %{}
    end
  end

  defp save(path, tables) do
    term =
      inspect(%{version: 1, tables: Enum.sort(tables)},
        limit: :infinity,
        printable_limit: :infinity
      )

    contents = [
      "# Written by mix ecto.gen.auto_migration. Commit it, don't edit it.\n",
      Code.format_string!(term),
      "\n"
    ]

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    Mix.shell().info([:green, "* writing ", :reset, path])
  end

  defp ask_renames(ops, declined) do
    case EctoAutomigrate.rename_candidates(ops) -- declined do
      [] ->
        ops

      [{t, from, to} = candidate | _] ->
        if Mix.shell().yes?("Did you rename #{t}.#{from.name} to #{t}.#{to.name}?"),
          do: ask_renames(EctoAutomigrate.rename(ops, t, from, to), declined),
          else: ask_renames(ops, [candidate | declined])
    end
  end

  defp default_name([{kind, table, _} | rest]),
    do: "#{kind}_#{table}" <> if(rest == [], do: "", else: "_and_more")

  defp unique(dir, name, n \\ 1) do
    candidate = if n == 1, do: name, else: "#{name}_#{n}"

    if Path.wildcard(Path.join(dir, "*_#{candidate}.exs")) == [],
      do: candidate,
      else: unique(dir, name, n + 1)
  end

  defp summary(ops) do
    Enum.map_join(ops, "\n", fn
      {:alter, t, changes} ->
        "  alter #{t}: " <> Enum.map_join(changes, ", ", &"#{elem(&1, 0)} #{elem(&1, 1).name}")

      {kind, t, _} ->
        "  #{kind} #{t}"
    end)
  end
end
