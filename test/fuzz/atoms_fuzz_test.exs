defmodule Ampule.AtomsFuzzTest do
  @moduledoc false
  # Atoms are never freed, and the table of atoms is one for the whole VM. With
  # structs a script has more places for a name of its own choosing: the name
  # of a struct, the name of a field, an atom inside a struct. A host hands
  # over terms with such names in them, and loads a snapshot that somebody may
  # have rewritten. None of these names may become an atom, whether the script
  # compiles, is refused, runs or fails.
  #
  # Each script is run twice, with one name and then with another, and the
  # atoms are counted around the second run: the first run loads the modules
  # that are used and makes what atoms they make.
  #
  # Not async: nothing else may make atoms while this test counts them.
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Dialplan
  alias Ampule.Test.Fuzz
  alias Ampule.Test.StructGenerators

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "no name in a script with structs becomes an atom (seed #{seed})" do
      check all template <- StructGenerators.template(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(25) do
        assert counted(template) == :same, template
      end
    end
  end

  test "no name in any one place becomes an atom" do
    ends =
      for place <- StructGenerators.places() do
        template = StructGenerators.preamble() <> place <> "\nv"
        assert counted(template) == :same, place
        template |> exercise(fresh("ending")) |> String.split(":", parts: 2) |> hd()
      end

    # The places are of every kind: refused by the compiler, failing in a run,
    # and going well.
    assert Enum.count(ends, &(&1 == "refused")) > 10
    assert Enum.count(ends, &(&1 == "failed")) > 10
    assert Enum.count(ends, &(&1 == "done")) > 10
  end

  test "the test notices an atom that is made" do
    template = StructGenerators.preamble() <> "v = :NAME"
    assert counted(template) == :same
    assert counted(template, &String.to_atom/1) == :more
  end

  # Whether there are as many atoms after a script as before it.
  defp counted(template, also \\ fn _name -> :ok end) do
    exercise(template, fresh("warm"))
    also.(fresh("warm"))
    before = :erlang.system_info(:atom_count)
    name = fresh("fresh")
    exercise(template, name)
    also.(name)
    if :erlang.system_info(:atom_count) == before, do: :same, else: :more
  end

  defp fresh(tag), do: "#{tag}#{System.unique_integer([:positive])}x"

  # Everything that is done with a script and makes text out of it: compiling
  # it, running it with a host that answers with the name, storing and loading
  # the run, and the report of however it ends.
  defp exercise(template, name) do
    source = StructGenerators.named(template, name)

    case Ampule.compile(source, Dialplan, file: "atoms.amp") do
      {:error, [diagnostic]} ->
        "refused: " <> Diagnostic.format(diagnostic)

      {:ok, program} ->
        outcome = Ampule.run(program, context: StructGenerators.context(), steps: 5_000)
        ended(outcome, {program, source, name}, answers(name))
    end
  end

  defp ended({:waiting, request, run}, {program, source, name} = script, answers) do
    report = Report.format(Ampule.where(run), source: source)
    run = stored(run, program, name)
    {answer, answers} = answer(request, answers)

    outcome =
      case Ampule.resume(run, answer) do
        {:error, %{reason: :bad_answer} = error, _run} ->
          _text = Report.format(error.report, source: source)
          Ampule.resume(run, nil)

        outcome ->
          outcome
      end

    ended(outcome, script, answers) <> report
  end

  defp ended({:done, value, run}, _script, _answers) do
    shared = Dialect.shared(Dialplan.__dialect__())
    "done: " <> Render.text(value, 200, shared) <> Report.format(Ampule.where(run))
  end

  defp ended({:paused, _why, run}, {_program, source, _name}, _answers),
    do: "paused: " <> Report.format(Ampule.where(run), source: source)

  defp ended({:error, error, _run}, {_program, source, _name}, _answers),
    do: "failed: " <> Report.format(error.report, source: source)

  # What a host hands over with a name in it: sound terms and broken ones.
  defp answers(name) do
    symbol = %Symbol{name: name}
    uri = %SIP.URI{host: "a.example"}

    [
      symbol,
      %{symbol => %{uri | user: name}},
      Map.put(uri, name, 1),
      %PBX.Note{text: name, tags: [symbol, %{symbol => symbol}]},
      %{uri | params: symbol},
      {symbol, %{uri | scheme: symbol}}
    ]
  end

  defp answer(%{effect: :ask}, [answer | answers]), do: {answer, answers}
  defp answer(%{effect: :ask}, []), do: {nil, []}
  defp answer(%{effect: :ring}, answers), do: {:busy, answers}
  defp answer(%{effect: :transfer}, answers), do: {:ok, answers}

  # The run as it is loaded from its snapshot. Before that, the snapshot is
  # loaded as somebody could have rewritten it: with the name for a struct, and
  # with the name for a field.
  defp stored(run, program, name) do
    {:ok, snapshot} = Ampule.dump(run)

    for change <- [
          fn _struct, fields -> {"M" <> name, fields} end,
          fn struct, [_first | fields] -> {struct, [{name, 1} | fields]} end,
          fn struct, fields -> {struct, [{name, 1} | fields]} end
        ] do
      {:error, _refusal} = Ampule.load(rewritten(snapshot, change), program)
    end

    {:ok, loaded} = Ampule.load(snapshot, program)
    loaded
  end

  # A snapshot with its structs changed. The function is given the name of a
  # struct and its fields by their names, as they are stored.
  defp rewritten(<<"AMPR", 1, 0, hash::binary-size(32), body::binary>>, change) do
    state = rewrite(:erlang.binary_to_term(body), change)
    <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>
  end

  defp rewrite({:s, name, fields}, change) do
    stored =
      fields
      |> Enum.map(&rewrite(&1, change))
      |> Enum.chunk_every(2)
      |> Enum.map(fn [field, value] -> {field, value} end)

    {name, stored} = change.(name, stored)
    {:s, name, Enum.flat_map(stored, fn {field, value} -> [field, value] end)}
  end

  defp rewrite(term, change) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&rewrite(&1, change)) |> List.to_tuple()

  defp rewrite([head | tail], change), do: [rewrite(head, change) | rewrite(tail, change)]
  defp rewrite(term, _change), do: term
end
