defmodule EctoAutomigrate do
  @moduledoc """
  Turns Ecto schemas into a snapshot of the tables they describe, diffs two
  snapshots and renders the difference as an Ecto migration.

  A snapshot is a map of table name to a list of columns. Each column is a map
  with `:name`, `:type` (the migration type as Elixir source, e.g. `":string"`
  or `"references(:users)"`), `:pk` and `:ref` (the referenced table, if any).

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
    modify: 3,
    remove: 2,
    remove: 3,
    rename: 3,
    timestamps: 1
  ]

  @doc "Builds the snapshot of every table described by `schemas`."
  def snapshot(schemas) do
    schemas
    |> Enum.filter(& &1.__schema__(:source))
    |> Enum.flat_map(&tables/1)
    |> Enum.reduce(%{}, fn {table, cols}, acc ->
      Map.update(acc, table, cols, &merge(table, &1, cols))
    end)
  end

  defp tables(schema) do
    pk = schema.__schema__(:primary_key)
    autogen = schema.__schema__(:autogenerate_id)
    assocs = Enum.map(schema.__schema__(:associations), &schema.__schema__(:association, &1))
    belongs = for %Ecto.Association.BelongsTo{} = a <- assocs, into: %{}, do: {a.owner_key, a}

    cols =
      for field <- schema.__schema__(:fields) do
        type = schema.__schema__(:type, field)

        {code, ref} =
          case {belongs[field], autogen} do
            {%{related: rel, related_key: key}, _} -> ref_code(rel, key, type)
            {nil, {^field, _, :id}} -> {":bigserial", nil}
            _ -> {inspect(migration_type(type)), nil}
          end

        %{name: schema.__schema__(:field_source, field), type: code, pk: field in pk, ref: ref}
      end

    # many_to_many with a plain table name has no schema of its own: describe the join table here.
    joins =
      for %Ecto.Association.ManyToMany{join_through: jt} = a <- assocs, is_binary(jt) do
        [{owner_col, owner_key}, {related_col, related_key}] = a.join_keys
        {owner, _} = ref_code(a.owner, owner_key, a.owner.__schema__(:type, owner_key))
        {related, _} = ref_code(a.related, related_key, a.related.__schema__(:type, related_key))

        {jt,
         [
           %{name: owner_col, type: owner, pk: false, ref: a.owner.__schema__(:source)},
           %{name: related_col, type: related, pk: false, ref: a.related.__schema__(:source)}
         ]}
      end

    [{schema.__schema__(:source), cols} | joins]
  end

  defp ref_code(related, key, key_type) do
    table = related.__schema__(:source)
    column = related.__schema__(:field_source, key)
    type = migration_type(key_type)

    opts =
      [column: column != :id && column, type: type not in [:bigint, :bigserial] && type]
      |> Enum.filter(&elem(&1, 1))
      |> Enum.map(fn {k, v} -> ", #{k}: #{inspect(v)}" end)

    {"references(#{inspect(String.to_atom(table))}#{opts})", table}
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
  created before the tables that reference it and dropped after them.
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

    by_refs(creates) ++ alters ++ Enum.reverse(by_refs(drops))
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
  Column renames the diff can't tell apart from a removal plus an addition:
  `{table, removed, added}` for each pair of columns in one table that differ
  only in name.
  """
  def rename_candidates(ops) do
    for {:alter, t, changes} <- ops,
        {:remove, removed} <- changes,
        {:add, added} <- changes,
        %{removed | name: added.name} == added,
        do: {t, removed, added}
  end

  @doc "Turns the removal of `from` and the addition of `to` in `table` into a rename."
  def rename(ops, table, from, to) do
    Enum.map(ops, fn
      {:alter, ^table, changes} ->
        {:alter, table, [{:rename, from, to} | changes -- [{:remove, from}, {:add, to}]]}

      op ->
        op
    end)
  end

  defp by_refs(ops) do
    ops = Enum.sort_by(ops, &elem(&1, 1))
    by_refs(ops, MapSet.new(ops, &elem(&1, 1)), [])
  end

  defp by_refs([], _pending, acc), do: Enum.reverse(acc)

  defp by_refs(ops, pending, acc) do
    ready? = fn {_, t, cols} -> Enum.all?(cols, &(&1.ref == t or &1.ref not in pending)) end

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
  """
  def render(module, ops) do
    body =
      if Enum.any?(ops, &match?({:drop, _, _}, &1)) do
        "def up do\n#{statements(ops)}\nend\n\ndef down do\n#{statements(invert(ops))}\nend"
      else
        "def change do\n#{statements(ops)}\nend"
      end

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
      {:alter, t, changes} -> {:alter, t, changes |> Enum.reverse() |> Enum.map(&invert_change/1)}
    end)
  end

  defp invert_change({:add, col}), do: {:remove, col}
  defp invert_change({:remove, col}), do: {:add, col}
  defp invert_change({:modify, col, prev}), do: {:modify, prev, col}
  defp invert_change({:rename, from, to}), do: {:rename, to, from}

  defp statements(ops), do: Enum.map_join(ops, "\n\n", &statement/1)

  defp statement({:create, t, cols}) do
    {opts, cols} =
      if Enum.filter(cols, & &1.pk) == [@default_pk],
        do: {"", cols -- [@default_pk]},
        else: {", primary_key: false", cols}

    {stamps, rest} = timestamps(cols)
    lines = Enum.map(rest, &"add #{inspect(&1.name)}, #{&1.type}#{pk(&1)}") ++ stamps

    Enum.join(
      [
        "create table(#{table(t)}#{opts}) do\n#{Enum.join(lines, "\n")}\nend\n"
        | indexes(t, cols, "create")
      ],
      "\n"
    )
  end

  defp statement({:drop, t, _cols}), do: "drop table(#{table(t)})"

  # Renames are statements of their own: render runs of them between alter blocks, in order.
  defp statement({:alter, t, changes}) do
    changes
    |> Enum.chunk_by(&match?({:rename, _, _}, &1))
    |> Enum.map_join("\n\n", fn
      [{:rename, _, _} | _] = renames ->
        Enum.map_join(renames, "\n", fn {:rename, from, to} ->
          "rename table(#{table(t)}), #{inspect(from.name)}, to: #{inspect(to.name)}"
        end)

      changes ->
        drops = indexes(t, for({:remove, c} <- changes, do: c), "drop")
        creates = indexes(t, for({:add, c} <- changes, do: c), "create")
        alter = "alter table(#{table(t)}) do\n#{Enum.map_join(changes, "\n", &change/1)}\nend"
        Enum.join(drops ++ [alter | creates], "\n\n")
    end)
  end

  # ponytail: only foreign keys get an index; a column changed to or from a reference keeps what it had
  defp indexes(t, cols, verb),
    do: for(%{ref: ref} = c <- cols, ref, do: "#{verb} index(#{table(t)}, [#{inspect(c.name)}])")

  defp change({:add, c}), do: "add #{inspect(c.name)}, #{c.type}#{pk(c)}"
  defp change({:remove, c}), do: "remove #{inspect(c.name)}, #{c.type}#{pk(c)}"

  defp change({:modify, c, prev}) when c.pk != prev.pk,
    do: "# TODO: the primary key changed on #{inspect(c.name)}, write this change by hand"

  defp change({:modify, c, prev}), do: "modify #{inspect(c.name)}, #{c.type}, from: #{prev.type}"

  defp timestamps(cols) do
    with %{type: type, pk: false} = ins <- Enum.find(cols, &(&1.name == :inserted_at)),
         %{type: ^type, pk: false} = upd <- Enum.find(cols, &(&1.name == :updated_at)) do
      opts = if type == ":naive_datetime", do: "", else: "type: #{type}"
      {["timestamps(#{opts})"], cols -- [ins, upd]}
    else
      _ -> {[], cols}
    end
  end

  defp pk(%{pk: true}), do: ", primary_key: true"
  defp pk(_), do: ""

  defp table(name), do: inspect(String.to_atom(name))
end
