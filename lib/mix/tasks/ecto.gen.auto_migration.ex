defmodule Mix.Tasks.Ecto.Gen.AutoMigration do
  @shortdoc "Generates a migration from changes to your Ecto schemas"

  @moduledoc """
  Compares your Ecto schemas with the snapshot taken when the last migration
  was generated, writes a migration for the difference and updates the
  snapshot.

      mix ecto.gen.auto_migration [name]

  The name defaults to one derived from the changes, such as `create_posts`.
  The snapshot lives next to the migrations, in
  `priv/repo/schema_snapshot.exs`. Commit it with the migration.

  When a table or column disappears and a similar one shows up under
  another name, the task asks whether it was renamed, so that its data is
  kept. A column renamed and retyped at once is renamed, then modified.

  ## Options

    * `--baseline` - only write the snapshot. Run this once in a project that
      already has migrations, so the first generated migration contains only
      what changes afterwards.
    * `--check` - write nothing and exit with an error if the schemas changed
      since the last migration. Meant for CI.
    * `--dry-run` - print the migration instead of writing it.
    * `--safe` - split the migration so that it can run on a database in
      use: foreign key indexes are created and dropped concurrently in
      migrations of their own, and new foreign keys are added `NOT VALID`,
      then validated in a last migration. Up to four files, one second apart.
      Postgres only.
    * `--migrations-path` - the folder to write migrations to, instead of the
      repo's `priv/repo/migrations`. Its snapshot is kept inside it, as
      `schema_snapshot.exs`. Needs a single repo: add `-r` if you have several.
    * `-r`, `--repo` - the repo to generate for, can be repeated. Defaults to
      every repo in `:ecto_repos`.

  Each folder has a snapshot of its own, holding every schema of the repo. Before
  the first migration in a second folder, record the tables that already exist:

      mix ecto.gen.auto_migration --migrations-path priv/repo/other --baseline

  Pass the same `--migrations-path` to `mix ecto.migrate`.

  ## SQLite

  SQLite can't change the type of a column. The migration gets a `TODO` comment in
  place of the change, and the task names the column.

  ## Configuration

  Every Ecto schema in your app belongs to every repo in its `:ecto_repos`,
  unless you narrow it down. In an umbrella, a repo gets the schemas of
  every app that lists it. Modules are matched with everything nested under them:

      config :ecto_automigrate, MyApp.Repo, ignore: [MyApp.Reports.DailyView]
      config :ecto_automigrate, MyApp.BillingRepo, only: [MyApp.Billing]
  """

  use Mix.Task

  @switches [
    baseline: :boolean,
    check: :boolean,
    dry_run: :boolean,
    safe: :boolean,
    migrations_path: :string,
    repo: [:string, :keep]
  ]

  @impl true
  def run(args) do
    {opts, names} = OptionParser.parse!(args, strict: @switches, aliases: [r: :repo])

    # An umbrella app keeps its lockfile at the root (../../mix.lock). Run there, only some apps'
    # schemas would be read, and the tables of the others dropped.
    root = Path.dirname(Path.expand(Mix.Project.config()[:lockfile]))

    # ponytail: reads the root mix.exs as text; one that names apps_path only in a comment counts too
    with true <- root != File.cwd!(),
         {:ok, mix_exs} <- File.read(Path.join(root, "mix.exs")),
         true <- mix_exs =~ "apps_path" do
      Mix.raise(
        "Run mix ecto.gen.auto_migration from the umbrella root, not from one of its apps."
      )
    end

    Mix.Task.run("compile")

    repos = Mix.Ecto.parse_repo(args)

    # They would share a snapshot, and each would drop the tables of the others.
    if opts[:migrations_path] && length(repos) > 1 do
      Mix.raise("--migrations-path works on one repo at a time, choose it with -r.")
    end

    for repo <- repos do
      Mix.Ecto.ensure_repo(repo, args)
      generate(repo, opts, names)
    end
  end

  defp generate(repo, opts, names) do
    config = Keyword.put(repo.config(), :adapter, repo.__adapter__())
    app = config[:otp_app]
    sqlite? = config[:adapter] == Ecto.Adapters.SQLite3

    if opts[:safe] && sqlite? do
      Mix.raise(
        "--safe is for Postgres, and #{inspect(repo)} is on SQLite. Run it without --safe."
      )
    end

    # As Mix.EctoSQL.source_repo_priv/1 does: in an umbrella, priv is under the repo's own app.
    priv =
      Path.join(
        Mix.Project.deps_paths()[app] || File.cwd!(),
        config[:priv] || "priv/#{repo |> Module.split() |> List.last() |> Macro.underscore()}"
      )

    default = Path.join(priv, "migrations")
    migrations = opts[:migrations_path] || default

    # Inside a folder of its own: next to it, two folders under priv/repo would share one.
    snapshot_dir = if Path.expand(migrations) == Path.expand(default), do: priv, else: migrations
    snapshot_path = Path.join(snapshot_dir, "schema_snapshot.exs")
    new = EctoAutomigrate.snapshot(schemas(repo, app))

    # Most likely the schemas weren't found, rather than all deleted. Checked on --baseline too.
    if new == %{} and File.exists?(snapshot_path) and load(snapshot_path, migrations) != %{} do
      Mix.raise("""
      Found no schemas for #{inspect(repo)}, but #{snapshot_path} has tables.
      To drop every table, delete the snapshot and write that migration by hand.
      """)
    end

    old = if opts[:baseline], do: new, else: load(snapshot_path, migrations)
    ops = EctoAutomigrate.diff(old, new)

    cond do
      opts[:baseline] ->
        save(snapshot_path, new)

      ops == [] ->
        Mix.shell().info("No schema changes for #{inspect(repo)} since the last migration.")

      opts[:check] ->
        Mix.raise("""
        Schemas changed without a migration for #{inspect(repo)}:

        #{summary(ops)}

        Run mix ecto.gen.auto_migration
        """)

      true ->
        {old, table_renames} = ask_table_renames(old, new, [], [])
        ops = ask_renames(table_renames ++ EctoAutomigrate.diff(old, new), [])

        # Schemas don't name their repo: a table whose schemas weren't read looks dropped.
        dropped = for {:drop, t, _} <- ops, do: t

        if dropped != [] do
          Mix.shell().error("""
          Dropping #{Enum.join(dropped, ", ")}. If their schemas still exist, check only: and \
          ignore:, and in an umbrella that the app defining them lists #{inspect(repo)} in :ecto_repos.\
          """)
        end

        for {:alter, t, changes} <- ops, sqlite?, {:modify, c, prev} <- changes do
          Mix.shell().error("""
          SQLite can't change #{t}.#{c.name} from #{prev.type} to #{c.type}: the migration has a \
          TODO instead. If the old type won't do, rebuild the table there by hand.\
          """)
        end

        name = unique(migrations, Macro.underscore(List.first(names) || default_name(ops)))

        module = Module.concat([repo, Migrations, Macro.camelize(name)])

        sources =
          if opts[:safe],
            do: EctoAutomigrate.render_safe(module, ops, config),
            else: [{"", EctoAutomigrate.render(module, ops, config)}]

        if opts[:dry_run] do
          Enum.each(sources, fn {_, source} -> Mix.shell().info(source) end)
        else
          first = first_version(migrations)

          for {{suffix, source}, i} <- Enum.with_index(sources) do
            stamp = Calendar.strftime(NaiveDateTime.add(first, i), "%Y%m%d%H%M%S")

            Mix.Generator.create_file(
              Path.join(migrations, "#{stamp}_#{name}#{suffix}.exs"),
              source
            )
          end

          save(snapshot_path, new)
        end
    end
  end

  # The repo's app, the current one and, in an umbrella, the apps that list the repo in :ecto_repos.
  defp schemas(repo, app) do
    users =
      for {other, _} <- Mix.Project.apps_paths() || %{},
          repo in Application.get_env(other, :ecto_repos, []),
          do: other

    # The repo's :otp_app may only be where its config lives, not an application: skip it then.
    own = Enum.uniq([Mix.Project.config()[:app] | users]) -- [nil]
    modules = Enum.uniq(Enum.flat_map(own, &modules(&1, true)) ++ modules(app, false))

    config = Application.get_env(:ecto_automigrate, repo, [])
    only = config[:only]

    Enum.filter(modules, fn mod ->
      (only == nil or under?(mod, only)) and not under?(mod, config[:ignore] || []) and
        Code.ensure_loaded?(mod) and function_exported?(mod, :__schema__, 1)
    end)
  end

  defp modules(app, required?) do
    case Application.load(app) do
      :ok -> Application.spec(app, :modules)
      {:error, {:already_loaded, _}} -> Application.spec(app, :modules)
      _ when not required? -> []
      error -> Mix.raise("Could not load #{inspect(app)} to read its schemas: #{inspect(error)}")
    end
  end

  defp under?(mod, roots),
    do: Enum.any?(roots, &(mod == &1 or String.starts_with?("#{mod}", "#{&1}.")))

  defp load(path, migrations) do
    cond do
      File.exists?(path) ->
        case Code.eval_file(path) do
          {%{version: 1, tables: tables}, _} ->
            Map.new(tables)

          {%{version: version}, _} ->
            Mix.raise("""
            #{path} was written by a newer ecto_automigrate (snapshot version #{version}).
            Update the dependency: mix deps.update ecto_automigrate
            """)
        end

      migration_files(migrations) != [] ->
        Mix.raise("""
        No snapshot at #{path}, but the repo already has migrations.
        Run mix ecto.gen.auto_migration --baseline once (with the database
        up to date with your schemas), then generate migrations as usual.
        If you passed --migrations-path, pass it both times.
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

  defp ask_table_renames(old, new, declined, renames) do
    case EctoAutomigrate.table_rename_candidates(old, new) -- declined do
      [] ->
        {old, Enum.reverse(renames)}

      [{from, to} = candidate | _] ->
        if Mix.shell().yes?("Did you rename table #{from} to #{to}?") do
          renamed = EctoAutomigrate.rename_table(old, from, to)
          # The columns as they are when the rename runs: changes to them follow it.
          op = {:rename_table, from, to, renamed[to]}
          ask_table_renames(renamed, new, declined, [op | renames])
        else
          ask_table_renames(old, new, [candidate | declined], renames)
        end
    end
  end

  defp ask_renames(ops, declined) do
    case EctoAutomigrate.rename_candidates(ops) -- declined do
      [] ->
        ops

      [{t, from, to} = candidate | _] ->
        if rename?(t, from, to),
          do: ask_renames(EctoAutomigrate.rename(ops, t, from, to), declined),
          else: ask_renames(ops, [candidate | declined])
    end
  end

  defp rename?(t, %{type: type} = from, %{type: type} = to),
    do: Mix.shell().yes?("Did you rename #{t}.#{from.name} to #{t}.#{to.name}?")

  # A retyped column is a weaker guess, so no is the default.
  defp rename?(t, from, to) do
    Mix.shell().yes?(
      "Did you rename #{t}.#{from.name} to #{t}.#{to.name} and change its type from #{from.type} to #{to.type}?",
      default: :no
    )
  end

  defp default_name([op | rest]) do
    base =
      case op do
        {:rename_table, from, to, _} -> "rename_#{from}_to_#{to}"
        {kind, table, _} -> "#{kind}_#{table}"
      end

    String.replace(base, ".", "_") <> if(rest == [], do: "", else: "_and_more")
  end

  # Now, or one second after the newest migration if that is later: --safe
  # writes its files a second apart, and a run right after another one must
  # not reuse a version, or Ecto would take that migration as already run.
  defp first_version(dir) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    latest =
      dir
      |> migration_files()
      |> Enum.flat_map(fn file ->
        # ponytail: versions that aren't valid dates (00000000000001_init.exs) are skipped; an invalid one later than now could be reused
        with [y, mo, d, h, mi, s] <-
               Regex.run(~r/^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)_/, file,
                 capture: :all_but_first
               ),
             {:ok, version} <- NaiveDateTime.from_iso8601("#{y}-#{mo}-#{d}T#{h}:#{mi}:#{s}") do
          [version]
        else
          _ -> []
        end
      end)
      |> Enum.max(NaiveDateTime, fn -> now end)

    if NaiveDateTime.before?(latest, now), do: now, else: NaiveDateTime.add(latest, 1)
  end

  # Also checks the names --safe adds (see EctoAutomigrate.render_safe/2), so
  # no two migrations end up with the same module.
  defp unique(dir, name, n \\ 1) do
    candidate = if n == 1, do: name, else: "#{name}_#{n}"

    taken =
      for suffix <- ["", "_drop_indexes", "_add_indexes", "_validate_foreign_keys"],
          do: "_#{candidate}#{suffix}.exs"

    if Enum.any?(migration_files(dir), &String.ends_with?(&1, taken)),
      do: unique(dir, name, n + 1),
      else: candidate
  end

  # File names, listed rather than globbed: the project path may hold [, { or ?.
  defp migration_files(dir) do
    case File.ls(dir) do
      # Not .formatter.exs, which mix phx.new puts there.
      {:ok, files} -> Enum.filter(files, &(&1 =~ ~r/^\d+_.*\.exs$/))
      {:error, _} -> []
    end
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
