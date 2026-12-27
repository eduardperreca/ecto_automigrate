defmodule EctoAutomigrate do
  @moduledoc """
  Turns Ecto schemas into a snapshot of the tables they describe, diffs two
  snapshots and renders the difference as an Ecto migration.

  A snapshot is a map of table key to a list of columns. The key is the
  table name, or `"prefix.table"` for a schema with `@schema_prefix`. Each
  column is a map with `:name`, `:type` (the migration type as Elixir source,
  e.g. `":string"` or `"references(:users)"`), `:pk` and `:ref` (the key of
  the referenced table, if any).

  Most people only need `mix ecto.gen.auto_migration`.
  """

  @default_pk %{name: :id, type: ":bigserial", pk: true, ref: nil}
  @dsl [
    add: 2,
    add: 3,
    alter: 2,
    create: 1,
    create: 2,
    drop: 1,
    drop_if_exists: 1,
    execute: 2,
    modify: 3,
    remove: 2,
    remove: 3,
    rename: 2,
    rename: 3,
    timestamps: 1
  ]

  @doc """
  Builds the snapshot of every table described by `schemas`.

  A reference to a table that isn't in the snapshot but belongs to a schema
  in `left_out` (those the repo leaves out with `only:` or `ignore:`) is a
  plain column, unless `old`, the previous snapshot, already has it.
  """
  def snapshot(schemas, left_out \\ [], old \\ %{}) do
    snap =
      schemas
      |> Enum.filter(&(&1.__schema__(:source) && not abstract?(&1)))
      |> Enum.flat_map(&tables/1)
      |> Enum.reduce(%{}, fn {table, cols}, acc ->
        Map.update(acc, table, cols, &merge(table, &1, cols))
      end)

    # Left out, so maybe in another database.
    outside =
      for schema <- left_out,
          schema.__schema__(:source),
          key(schema) not in Map.keys(snap),
          do: key(schema)

    Map.new(snap, fn {t, cols} -> {t, Enum.map(cols, &unref(&1, outside, old[t] || []))} end)
  end

  defp unref(%{plain: plain} = col, outside, old) do
    col = Map.delete(col, :plain)
    kept? = Enum.any?(old, &(&1.name == col.name and &1.ref == col.ref))
    if col.ref in outside and not kept?, do: %{col | type: plain, ref: nil}, else: col
  end

  defp unref(col, _outside, _old), do: col

  # Abstract tables (`schema "abstract table: comments"`) only describe the tables that use them.
  defp abstract?(schema), do: String.starts_with?(schema.__schema__(:source), "abstract table:")

  defp tables(schema) do
    pk = schema.__schema__(:primary_key)
    autogen = schema.__schema__(:autogenerate_id)
    assocs = Enum.map(schema.__schema__(:associations), &schema.__schema__(:association, &1))
    belongs = for %Ecto.Association.BelongsTo{} = a <- assocs, into: %{}, do: {a.owner_key, a}

    cols =
      for field <- schema.__schema__(:fields) do
        type = schema.__schema__(:type, field)

        col =
          case {belongs[field], autogen} do
            {%{related: rel, related_key: key}, _} -> ref_code(rel, key, type)
            {nil, {^field, _, :id}} -> %{type: ":bigserial", ref: nil}
            _ -> %{type: inspect(migration_type(type)), ref: nil}
          end

        Map.merge(col, %{name: schema.__schema__(:field_source, field), pk: field in pk})
      end

    # many_to_many with a plain table name has no schema of its own: describe the join table here.
    joins =
      for %Ecto.Association.ManyToMany{join_through: jt} = a <- assocs, is_binary(jt) do
        [{owner_col, owner_key}, {related_col, related_key}] = a.join_keys

        owner = ref_code(a.owner, owner_key, a.owner.__schema__(:type, owner_key))
        related = ref_code(a.related, related_key, a.related.__schema__(:type, related_key))

        {key(schema.__schema__(:prefix), jt),
         [
           Map.merge(owner, %{name: owner_col, pk: false}),
           Map.merge(related, %{name: related_col, pk: false})
         ]}
      end

    [{key(schema), cols} | joins]
  end

  defp key(schema), do: key(schema.__schema__(:prefix), schema.__schema__(:source))
  defp key(nil, source), do: source
  defp key(prefix, source), do: "#{prefix}.#{source}"

  # plain: the type as a plain column, see snapshot/3. Abstract tables are polymorphic: no reference.
  # ponytail: a reference from a prefixed table to an unprefixed one gets the owner's prefix, as Ecto defaults to; add prefix: "public" by hand
  defp ref_code(related, key, key_type) do
    type = migration_type(key_type)
    column = related.__schema__(:field_source, key)

    opts =
      [column: column != :id && column, type: type not in [:bigint, :bigserial] && type]
      |> Enum.filter(&elem(&1, 1))
      |> Enum.map(fn {k, v} -> ", #{k}: #{inspect(v)}" end)

    if abstract?(related),
      do: %{type: inspect(type), ref: nil},
      else: %{
        type: "references(#{source(key(related))}#{opts})",
        ref: key(related),
        plain: inspect(type)
      }
  end

  defp migration_type(type) do
    case Ecto.Type.type(type) do
      :id -> :bigint
      {:map, _} -> :map
      {:array, inner} -> {:array, migration_type(inner)}
      prim -> prim
    end
  end

  defp merge(table, cols, more) do
    Enum.reduce(more, cols, fn col, acc ->
      case Enum.find(acc, &(&1.name == col.name)) do
        nil ->
          acc ++ [col]

        ^col ->
          acc

        other ->
          raise ArgumentError,
                "two schemas disagree on #{table}.#{col.name}: #{other.type} vs #{col.type}"
      end
    end)
  end

  @doc """
  Diffs two snapshots into a list of operations, ordered so that a table is
  created before the tables that reference it and dropped after them, and a
  column is added before a new table references it.
  """
  def diff(old, new) do
    creates = for {t, cols} <- new, not Map.has_key?(old, t), do: {:create, t, cols}
    drops = for {t, cols} <- old, not Map.has_key?(new, t), do: {:drop, t, cols}

    alters =
      for {t, cols} <- Enum.sort(new),
          Map.has_key?(old, t),
          changes = alter(old[t], cols),
          changes != [],
          do: {:alter, t, changes}

    # A new table can reference a column added to an existing one: that alter goes with the creates.
    referenced = for {:create, _, cols} <- creates, c <- cols, c.ref, do: {c.ref, ref_column(c)}

    {early, alters} =
      Enum.split_with(alters, fn {:alter, t, changes} ->
        Enum.any?(for {:add, c} <- changes, do: {t, c.name} in referenced)
      end)

    by_refs(creates ++ early) ++ alters ++ Enum.reverse(by_refs(drops))
  end

  defp ref_column(%{type: type}) do
    case Regex.run(~r/column: :(\w+)/, type) do
      [_, column] -> String.to_atom(column)
      nil -> :id
    end
  end

  defp alter(old, new) do
    before = Map.new(old, &{&1.name, &1})
    names = MapSet.new(new, & &1.name)

    changed =
      Enum.flat_map(new, fn col ->
        case before[col.name] do
          nil -> [{:add, col}]
          ^col -> []
          prev -> [{:modify, col, prev}]
        end
      end)

    changed ++ for(col <- old, col.name not in names, do: {:remove, col})
  end

  @doc """
  Table renames the diff can't tell apart from a drop plus a create:
  `{from, to}` for each dropped and created table, in the same prefix, whose
  columns match once references to `from` point to `to`, or share more than
  half of their columns (ids and timestamps aside). Exact matches come first.
  """
  def table_rename_candidates(old, new) do
    for {from, _} <- Enum.sort(old),
        not Map.has_key?(new, from),
        {to, cols} <- Enum.sort(new),
        not Map.has_key?(old, to),
        prefix(from) == prefix(to),
        renamed = rename_table(old, from, to)[to],
        renamed == cols or similar?(renamed, cols) do
      {{from, to}, renamed != cols}
    end
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  # Ids and timestamps are in almost every table, so only the other columns count.
  defp similar?(old, new) do
    old = Enum.reject(old, &generic?/1)
    new = Enum.reject(new, &generic?/1)
    Enum.count(new, &(&1 in old)) * 2 > max(length(old), length(new))
  end

  defp generic?(col), do: col.pk or col.name in [:inserted_at, :updated_at]

  @doc """
  Renames table `from` to `to` in `snapshot`, references to it included.
  Diff the result against the new snapshot and put
  `{:rename_table, from, to, columns}` in front of the operations.
  """
  def rename_table(snapshot, from, to) do
    {cols, rest} = Map.pop!(snapshot, from)

    rest
    |> Map.put(to, cols)
    |> Map.new(fn {t, cols} -> {t, Enum.map(cols, &retarget(&1, from, to))} end)
  end

  defp retarget(%{ref: from, type: type} = col, from, to) do
    rest = String.replace_prefix(type, "references(#{source(from)}", "")
    %{col | ref: to, type: "references(#{source(to)}#{rest}"}
  end

  defp retarget(col, _from, _to), do: col

  @doc """
  Column renames the diff can't tell apart from a removal plus an addition:
  `{table, removed, added}` for each pair of columns in one table with the same
  primary key flag and the same referenced table. Pairs that differ only in
  name come first; the others were renamed and retyped at once, if at all.
  """
  # ponytail: every removed/added pair with a matching reference is offered, so a table with many unrelated changes asks many questions; rank by name similarity if that gets in the way
  def rename_candidates(ops) do
    for {:alter, t, changes} <- ops,
        {:remove, removed} <- changes,
        {:add, added} <- changes,
        removed.pk == added.pk and removed.ref == added.ref do
      {t, removed, added}
    end
    |> Enum.sort_by(fn {_, removed, added} -> removed.type != added.type end)
  end

  @doc """
  Turns the removal of `from` and the addition of `to` in `table` into a
  rename, followed by a `modify` when the type changed too.
  """
  def rename(ops, table, from, to) do
    retype = if from.type == to.type, do: [], else: [{:modify, to, %{from | name: to.name}}]

    Enum.map(ops, fn
      {:alter, ^table, changes} ->
        {renames, rest} =
          changes
          |> Kernel.--([{:remove, from}, {:add, to}])
          |> Enum.split_with(&match?({:rename, _, _}, &1))

        {:alter, table, renames ++ [{:rename, from, to} | retype ++ rest]}

      op ->
        op
    end)
  end

  defp by_refs(ops) do
    ops = Enum.sort_by(ops, &elem(&1, 1))
    by_refs(ops, MapSet.new(ops, &elem(&1, 1)), [])
  end

  defp cols({:alter, _, changes}), do: Enum.map(changes, &elem(&1, 1))
  defp cols({_, _, cols}), do: cols

  defp by_refs([], _pending, acc), do: Enum.reverse(acc)

  defp by_refs(ops, pending, acc) do
    ready? = fn op -> Enum.all?(cols(op), &(&1.ref == elem(op, 1) or &1.ref not in pending)) end

    case Enum.split_with(ops, ready?) do
      # ponytail: a reference cycle is emitted as-is; one foreign key then has to move to a later alter by hand
      {[], rest} ->
        Enum.reverse(acc, rest)

      {ready, rest} ->
        by_refs(
          rest,
          MapSet.difference(pending, MapSet.new(ready, &elem(&1, 1))),
          Enum.reverse(ready, acc)
        )
    end
  end

  @doc """
  Renders `ops` as the source of migration `module`. Uses `change/0`, or
  `up/0` and `down/0` when a table is dropped, since Ecto cannot reverse that.

  `config` is the repo's config. When it sets `:migration_primary_key`,
  `:migration_timestamps` or `:migration_foreign_key`, the migration spells
  out the primary keys, timestamps and references it would otherwise leave
  to Ecto's defaults, which those settings change.
  """
  def render(module, ops, config \\ []),
    do: render_ops(module, ops, %{safe: false, config: config})

  defp render_ops(module, ops, opts) do
    body =
      if Enum.any?(ops, &match?({:drop, _, _}, &1)) do
        "def up do\n#{statements(ops, opts)}\nend\n\ndef down do\n#{statements(invert(ops), opts)}\nend"
      else
        "def change do\n#{statements(ops, opts)}\nend"
      end

    migration(module, explicit_references(body, opts.config))
  end

  # references/2 takes the column and type it isn't given from the repo config.
  defp explicit_references(body, config) do
    set? = fn key, opt -> Keyword.has_key?(List.wrap(config[key]), opt) end
    type? = set?.(:migration_foreign_key, :type) or set?.(:migration_primary_key, :type)

    defaults =
      Enum.filter(
        [column: set?.(:migration_foreign_key, :column) && :id, type: type? && :bigint],
        &elem(&1, 1)
      )

    Regex.replace(~r/references\(([^)]*)\)/, body, fn _, args ->
      missing =
        for {opt, value} <- defaults,
            not String.contains?(args, "#{opt}: "),
            do: ", #{opt}: #{inspect(value)}"

      "references(#{args}#{missing})"
    end)
  end

  @doc """
  Renders `ops` as migrations that don't lock tables in use, for
  `--safe`. Returns `[{suffix, source}]`, to be run in this order:

    * `"_drop_indexes"` - drops the indexes of removed foreign keys concurrently
    * `""` - the changes, with new foreign keys added `NOT VALID`
    * `"_add_indexes"` - creates the indexes of new foreign keys concurrently
    * `"_validate_foreign_keys"` - validates the new foreign keys

  Parts with nothing to do are left out. Each module is `module` followed by
  the camelized suffix. `config` is the repo's config, as in `render/3`.
  """
  def render_safe(module, ops, config \\ []) do
    # Indexes are dropped before the changes run, so under the table's old name.
    renamed = Map.new(for {:rename_table, from, to, _} <- ops, do: {to, from})

    dropped =
      for({:drop, t, cols} <- ops, c <- cols, c.ref, do: {t, c.name}) ++
        for {:alter, t, changes} <- ops,
            {:remove, c} <- changes,
            c.ref,
            do: {renamed[t] || t, c.name}

    added =
      for({:create, t, cols} <- ops, c <- cols, c.ref, do: {t, c.name}) ++
        for {:alter, t, changes} <- ops, {:add, c} <- changes, c.ref, do: {t, c.name}

    retyped =
      for {:alter, t, changes} <- ops,
          {:modify, c, prev} <- changes,
          c.ref != nil and c.pk == prev.pk,
          do: {t, c.name}

    no_lock = "@disable_ddl_transaction true\n@disable_migration_lock true\n\n"

    [
      {"_drop_indexes", no_lock,
       for({t, c} <- dropped, do: "drop_if_exists #{index(t, c, ", concurrently: true")}")},
      {"", nil, ops},
      {"_add_indexes", no_lock,
       for({t, c} <- added, do: "create #{index(t, c, ", concurrently: true")}")},
      {"_validate_foreign_keys", "",
       for {t, c} <- added ++ retyped do
         sql = "ALTER TABLE #{quoted(t, bare(t))} VALIDATE CONSTRAINT \"#{bare(t)}_#{c}_fkey\""
         "execute ~s|#{sql}|, \"\""
       end}
    ]
    |> Enum.reject(&(elem(&1, 2) == []))
    |> Enum.map(fn
      {"", _, ops} ->
        {"", render_ops(module, Enum.map(ops, &not_valid/1), %{safe: true, config: config})}

      {suffix, attrs, lines} ->
        body = "#{attrs}def change do\n#{Enum.join(lines, "\n")}\nend"
        {suffix, migration(:"#{module}#{Macro.camelize(suffix)}", body)}
    end)
  end

  # New foreign keys skip the check of existing rows, which blocks writes; the last part runs it.
  defp not_valid({:create, t, cols}), do: {:create, t, Enum.map(cols, &not_valid_ref/1)}

  defp not_valid({:alter, t, changes}) do
    {:alter, t,
     Enum.map(changes, fn
       {:add, c} -> {:add, not_valid_ref(c)}
       {:modify, c, prev} -> {:modify, not_valid_ref(c), prev}
       change -> change
     end)}
  end

  defp not_valid(op), do: op

  defp not_valid_ref(%{ref: nil} = c), do: c
  defp not_valid_ref(c), do: %{c | type: String.replace_suffix(c.type, ")", ", validate: false)")}

  defp migration(module, body) do
    "defmodule #{inspect(module)} do\nuse Ecto.Migration\n\n#{body}\nend"
    |> Code.format_string!(locals_without_parens: @dsl)
    |> IO.iodata_to_binary()
    |> Kernel.<>("\n")
  end

  defp invert(ops) do
    ops
    |> Enum.reverse()
    |> Enum.map(fn
      {:create, t, cols} -> {:drop, t, cols}
      {:drop, t, cols} -> {:create, t, cols}
      {:rename_table, from, to, cols} -> {:rename_table, to, from, cols}
      {:alter, t, changes} -> {:alter, t, changes |> Enum.reverse() |> Enum.map(&invert_change/1)}
    end)
  end

  defp invert_change({:add, col}), do: {:remove, col}
  defp invert_change({:remove, col}), do: {:add, col}
  defp invert_change({:modify, col, prev}), do: {:modify, prev, col}
  defp invert_change({:rename, from, to}), do: {:rename, to, from}

  # opts.safe: indexes go to migrations of their own, see render_safe/2.
  defp statements(ops, opts), do: Enum.map_join(ops, "\n\n", &statement(&1, opts))

  defp statement({:create, t, cols}, opts) do
    {table_opts, cols} =
      if Enum.filter(cols, & &1.pk) == [@default_pk] and
           not Keyword.has_key?(opts.config, :migration_primary_key),
         do: {"", cols -- [@default_pk]},
         else: {", primary_key: false", cols}

    {stamps, rest} = timestamps(cols, opts.config[:migration_timestamps])
    lines = Enum.map(rest, &"add #{inspect(&1.name)}, #{&1.type}#{pk(&1)}") ++ stamps

    Enum.join(
      [
        "create #{table(t, table_opts)} do\n#{Enum.join(lines, "\n")}\nend\n"
        | indexes(t, cols, "create", opts)
      ],
      "\n"
    )
  end

  defp statement({:drop, t, _cols}, _opts), do: "drop #{table(t)}"

  defp statement({:rename_table, from, to, cols}, opts) do
    follow =
      for %{ref: ref, name: name} <- cols, ref, do: rename_fk(to, name, {from, name}, opts)

    Enum.join(["rename #{table(from)}, to: #{table(to)}" | follow], "\n\n")
  end

  # Renames are statements of their own: render runs of them between alter blocks, in order.
  defp statement({:alter, t, changes}, opts) do
    changes
    |> Enum.chunk_by(&match?({:rename, _, _}, &1))
    |> Enum.map_join("\n\n", fn
      [{:rename, _, _} | _] = renames ->
        lines =
          Enum.map_join(renames, "\n", fn {:rename, from, to} ->
            "rename #{table(t)}, #{inspect(from.name)}, to: #{inspect(to.name)}"
          end)

        follow =
          for {:rename, from, %{ref: ref} = to} <- renames,
              ref,
              do: rename_fk(t, to.name, {t, from.name}, opts)

        Enum.join([lines | follow], "\n\n")

      changes ->
        # drop_if_exists: the table may predate the indexes, or come from --baseline.
        drops = indexes(t, for({:remove, c} <- changes, do: c), "drop_if_exists", opts)
        creates = indexes(t, for({:add, c} <- changes, do: c), "create", opts)
        alter = "alter #{table(t)} do\n#{Enum.map_join(changes, "\n", &change/1)}\nend"
        Enum.join(drops ++ [alter | creates], "\n\n")
    end)
  end

  # Postgres keeps the names of indexes and constraints when a table or column is renamed. Ecto derives
  # them from the current names, so a later migration would miss the old ones or collide with them.
  defp rename_fk(t, column, {old_t, old_column}, opts) do
    old = "#{bare(old_t)}_#{old_column}"
    new = "#{bare(t)}_#{column}"

    index =
      if opts.safe do
        # ponytail: renames the index only if it exists; a table from before 0.2 or --baseline stays without one
        "execute #{rename_index(t, "#{old}_index", "#{new}_index")}, #{rename_index(t, "#{new}_index", "#{old}_index")}"
      else
        "drop_if_exists #{index(t, column, ", name: #{inspect("#{old}_index")}")}\ncreate #{index(t, column)}"
      end

    "#{index}\nexecute #{rename_constraint(t, "#{old}_fkey", "#{new}_fkey")}, #{rename_constraint(t, "#{new}_fkey", "#{old}_fkey")}"
  end

  # Ecto has no function for these. Renaming an index doesn't rebuild it, unlike drop and create.
  # Postgres has no RENAME CONSTRAINT IF EXISTS: a constraint with another name is left alone.
  defp rename_constraint(t, from, to) do
    {table, from, to} = {quoted(t, bare(t)), pg_name(from), pg_name(to)}

    "~s|DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '#{from}' AND conrelid = '#{table}'::regclass) " <>
      "THEN ALTER TABLE #{table} RENAME CONSTRAINT \"#{from}\" TO \"#{to}\"; END IF; END $$|"
  end

  # Postgres cuts identifiers to 63 bytes, whole characters, but not the string the guard compares.
  defp pg_name(name) do
    name
    |> String.codepoints()
    |> Enum.reduce_while("", fn c, acc ->
      if byte_size(acc <> c) > 63, do: {:halt, acc}, else: {:cont, acc <> c}
    end)
  end

  defp rename_index(t, from, to),
    do: "~s|ALTER INDEX IF EXISTS #{quoted(t, from)} RENAME TO \"#{to}\"|"

  # name, quoted, in the Postgres schema of table key t.
  defp quoted(t, name), do: Enum.map_join(prefix(t) ++ [name], ".", &~s("#{&1}"))

  # ponytail: only foreign keys get an index; a column changed to or from a reference keeps what it had
  defp indexes(_t, _cols, _verb, %{safe: true}), do: []

  defp indexes(t, cols, verb, _opts),
    do: for(%{ref: ref} = c <- cols, ref, do: "#{verb} #{index(t, c.name)}")

  defp change({:add, c}), do: "add #{inspect(c.name)}, #{c.type}#{pk(c)}"
  defp change({:remove, c}), do: "remove #{inspect(c.name)}, #{c.type}#{pk(c)}"

  defp change({:modify, c, prev}) when c.pk != prev.pk,
    do: "# TODO: the primary key changed on #{inspect(c.name)}, write this change by hand"

  defp change({:modify, c, prev}), do: "modify #{inspect(c.name)}, #{c.type}, from: #{prev.type}"

  # config: the repo's :migration_timestamps, which timestamps/1 merges its options into.
  defp timestamps(cols, config) do
    with %{type: type, pk: false} = ins <- Enum.find(cols, &(&1.name == :inserted_at)),
         %{type: ^type, pk: false} = upd <- Enum.find(cols, &(&1.name == :updated_at)) do
      names =
        for name <- [:inserted_at, :updated_at],
            Keyword.has_key?(config || [], name),
            do: "#{name}: #{inspect(name)}"

      opts =
        if type == ":naive_datetime" and config == nil, do: names, else: ["type: #{type}" | names]

      {["timestamps(#{Enum.join(opts, ", ")})"], cols -- [ins, upd]}
    else
      _ -> {[], cols}
    end
  end

  defp pk(%{pk: true}), do: ", primary_key: true"
  defp pk(_), do: ""

  defp table(key, opts \\ ""), do: "table(#{source(key)}#{opts})"

  defp index(key, column, opts \\ ""),
    do:
      "index(#{inspect(String.to_atom(bare(key)))}, [#{inspect(column)}]#{prefix_opt(key)}#{opts})"

  # The arguments that name a table in table/2 and references/2.
  defp source(key), do: inspect(String.to_atom(bare(key))) <> prefix_opt(key)

  defp prefix_opt(key) do
    case prefix(key) do
      [prefix] -> ", prefix: #{inspect(prefix)}"
      [] -> ""
    end
  end

  defp prefix(key), do: key |> String.split(".", parts: 2) |> Enum.drop(-1)
  defp bare(key), do: key |> String.split(".", parts: 2) |> List.last()
end
