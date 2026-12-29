defmodule Ampule.DetailsFuzzTest do
  @moduledoc false
  # The details of random scripts that pause, wait or fail, under small limits and
  # under the default ones. Details give away the values of a script, which a script can
  # make small in memory and huge as a copy, and they are read off the state in
  # another way than a report is. So:
  #
  #   - they agree with the report of the run: the place, the calls, the variables
  #     that can be read there, and what those hold;
  #   - no value has more parts than the limit allows, together, and there is
  #     nothing in them that only the interpreter knows;
  #   - making them takes little work and memory, and they are small as a copy;
  #   - the text is valid, and no character in it steers a terminal;
  #   - a run that was stored and loaded has the same details.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Mark
  alias Ampule.Symbol
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  # A report has the place and 25 calls beside it.
  @calls_of_a_report 26

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "the details of a run keep their rules (seed #{seed})" do
      check all source <- Generators.script(),
                limits <- one_of([constant([]), Generators.limits()]),
                steps <- integer(1..3_000),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        # A run with nearly as many parts as can be stored needs 32 MB for its details
        # when it has failed, and here it is held beside its snapshot, the run that was
        # loaded from that, and the details of both.
        outcome =
          Fuzz.guarded(fn -> rules(source, limits, steps) end,
            max_heap_bytes: 128 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, {:kept, _seen}, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)} and a first call of " <>
                 "#{steps} steps, this script:\n\n#{source}"
      end
    end
  end

  # Runs in the guarded process. Gives {:kept, what was seen} or the rule that was
  # broken.
  defp rules(source, limits, steps) do
    case Ampule.compile(source, Toolbox, file: "fuzz.amp") do
      {:error, [_diagnostic]} -> {:kept, []}
      {:ok, program} -> stops(first(program, limits, steps), program, 4, [])
    end
  end

  defp first(program, limits, steps),
    do: Ampule.run(program, steps: steps, limits: limits, context: @context, keep_failed: true)

  # The run is looked at where it stands, and again where it stands next.
  defp stops({:waiting, request, run}, program, more, seen) do
    with {:kept, what} <- look(run, program) do
      if more > 0,
        do: stops(Ampule.resume(run, Host.answer(request)), program, more - 1, what ++ seen),
        else: {:kept, what ++ seen}
    end
  end

  defp stops({:paused, :slice, run}, program, more, seen) do
    with {:kept, what} <- look(run, program) do
      if more > 0,
        do: stops(Ampule.continue(run, steps: 500), program, more - 1, what ++ seen),
        else: {:kept, what ++ seen}
    end
  end

  defp stops({:paused, _why, run}, program, _more, seen) do
    with {:kept, what} <- look(run, program), do: {:kept, what ++ seen}
  end

  defp stops({:error, error, run}, program, _more, seen) do
    cond do
      Ampule.where(run) != error.report ->
        "a run that failed has another report than its error"

      Ampule.details(run) == {:error, :too_large} ->
        {:kept, [:failed_and_too_large | seen]}

      true ->
        with {:kept, what} <- look(run, program), do: {:kept, what ++ seen}
    end
  end

  defp stops({:done, _value, run}, _program, _more, seen) do
    if Ampule.details(run) == {:error, :ended},
      do: {:kept, [:done | seen]},
      else: "a run that has ended has details"
  end

  defp look(run, program) do
    {:ok, details} = Ampule.details(run, calls: @calls_of_a_report)
    report = Ampule.where(run)
    cap = run.limits.value_parts
    values = values(details)

    broken =
      Fuzz.first_broken([
        {"the details have another report than where/1", fn -> details.report != report end},
        {"the nearest call is not at the place of the report",
         fn -> not place?(details, report) end},
        {"the calls are not those of the report", fn -> not calls?(details, report, cap) end},
        {"the variables are not those of the report", fn -> not variables?(details, report) end},
        {"a value is something that only the interpreter knows",
         fn -> not Enum.all?(values, &plain?/1) end},
        {fn -> "the values have #{parts(details)} parts, and the limit is #{cap}" end,
         fn -> parts(details) > cap end},
        {fn -> "the details take #{:erts_debug.flat_size(details)} words" end,
         fn -> :erts_debug.flat_size(details) > 60 * cap + 100_000 end},
        {"the text is not valid", fn -> not text?(details) end},
        {"a run that was loaded has other details",
         fn -> not same_when_loaded?(run, program, details) end}
      ])

    if broken == :kept, do: {:kept, [run.status | marks(values)]}, else: broken
  end

  defp place?(%{calls: [nearest | _callers]}, %{at: at}),
    do: Map.take(nearest, [:in, :file, :module, :line, :column]) == at

  # A report has the same call many times over as one entry with a count. Under a
  # small limit there can be fewer calls in the details than in the report, and
  # then the others are counted.
  defp calls?(%{calls: [_nearest | callers], more_calls: more}, report, cap) do
    listed =
      for call <- report.stack, _time <- 1..call.times do
        Map.take(call, [:in, :file, :module, :line, :through])
      end

    given = Enum.map(callers, &Map.take(&1, [:in, :file, :module, :line, :through]))

    List.starts_with?(listed, given) and
      length(given) + more == length(listed) + report.more_calls and
      (given == listed or cap < 100_000)
  end

  defp variables?(%{calls: [nearest | _callers]}, report) do
    seen = for %{visible: true} = variable <- nearest.variables, do: variable
    shown = Enum.take(seen, 20)

    length(shown) == length(report.variables) and
      Enum.all?(Enum.zip(shown, report.variables), fn {variable, {name, text}} ->
        String.slice(variable.name, 0, 40) == name and same?(variable.value, text)
      end)
  end

  # A mark is shown in another way than the value that it stands for, and a struct
  # with the fields that a report leaves out.
  defp same?(value, text) do
    if marks([value]) == [],
      do: Report.plain(Render.shown(value, 70)) == text,
      else: true
  end

  defp values(details) do
    details.failed_on ++
      for(call <- details.calls, variable <- call.variables, do: variable.value) ++
      for {_name, value} <- details.context, do: value
  end

  # The kinds of the marks in some values, and :struct for a struct of the host.
  # The values were counted, so all of them can be walked through. The kinds are
  # kept in a set on the way: function values that hold each other can be nested
  # deep, and lists of what is in them took more memory than the details.
  defp marks(values), do: values |> marked(MapSet.new()) |> MapSet.to_list()

  defp marked(%Mark{kind: kind, variables: variables}, seen),
    do: Enum.reduce(variables, MapSet.put(seen, kind), &marked(&1.value, &2))

  defp marked(%{__struct__: module}, seen) when module in [Symbol, Range], do: seen

  defp marked(%{__struct__: _of_the_host} = value, seen),
    do: value |> Map.from_struct() |> marked(MapSet.put(seen, :struct))

  defp marked(value, seen) when is_map(value), do: value |> Map.values() |> marked(seen)
  defp marked(value, seen) when is_tuple(value), do: value |> Tuple.to_list() |> marked(seen)
  defp marked(value, seen) when is_list(value), do: Enum.reduce(value, seen, &marked/2)
  defp marked(_value, seen), do: seen

  defp plain?(%Mark{text: text, variables: variables}),
    do: Report.plain?(text) and Enum.all?(variables, &plain?(&1.value))

  defp plain?(%Symbol{name: name}), do: is_binary(name)
  defp plain?(%Range{}), do: true

  defp plain?(%{__struct__: module} = value) when module in [Parcel, Ticket],
    do: value |> Map.from_struct() |> plain?()

  defp plain?(%{__struct__: _other}), do: false

  defp plain?(value) when is_map(value),
    do: Enum.all?(value, fn {key, value} -> plain?(key) and plain?(value) end)

  defp plain?(value) when is_tuple(value), do: value |> Tuple.to_list() |> plain?()
  defp plain?(value) when is_list(value), do: Enum.all?(value, &plain?/1)
  defp plain?(value), do: is_number(value) or is_binary(value) or is_atom(value)

  # The parts of what the variables hold, counted here in a simple way: every
  # value is a part, with those that it is made of.
  defp parts(details) do
    for(call <- details.calls, variable <- call.variables, do: count(variable.value))
    |> Enum.sum()
    |> Kernel.+(Enum.sum_by(details.failed_on, &count/1))
  end

  defp count(%Mark{kind: :too_large}), do: 0
  defp count(%Mark{variables: variables}), do: 1 + Enum.sum_by(variables, &count(&1.value))
  defp count(%{__struct__: _any_struct}), do: 1

  defp count(value) when is_map(value),
    do: 1 + Enum.sum_by(value, fn {_key, v} -> 1 + count(v) end)

  defp count(value) when is_tuple(value), do: value |> Tuple.to_list() |> count()
  defp count(value) when is_list(value), do: 1 + Enum.sum_by(value, &count/1)
  defp count(_value), do: 1

  defp text?(details) do
    text = Details.format(details)

    [head | _rest] = lines = String.split(text, "\n")

    String.valid?(text) and Enum.all?(lines, &Report.plain?/1) and
      head == details.report |> Report.format() |> String.split("\n") |> hd()
  end

  # A paused run can be too large to be stored, and has its details all the same.
  defp same_when_loaded?(run, program, details) do
    with {:ok, snapshot} <- Ampule.dump(run),
         {:ok, loaded} <- Ampule.load(snapshot, program) do
      Ampule.details(loaded, calls: @calls_of_a_report) == {:ok, details}
    else
      {:error, %{reason: :state_too_large}} -> true
      _refused -> false
    end
  end

  # The property says little when the scripts never stop with anything in hand, or
  # when no value ever needs a mark. These scripts hardly ever hold a struct: the
  # fuzz test of structs looks at the details of its runs as well.
  test "the scripts stop in every way, and hold what needs a mark" do
    seen =
      for {source, number} <- Enum.with_index(Generators.sample(Generators.script(), 800, 1)) do
        limits = if rem(number, 3) == 0, do: [value_parts: 60], else: []

        outcome = Fuzz.guarded(fn -> rules(source, limits, 1 + rem(number * 37, 900)) end)
        assert {:ok, {:kept, seen}, _micros} = outcome, "#{Fuzz.broken(outcome)}\n\n#{source}"
        seen
      end

    seen = seen |> List.flatten() |> Enum.frequencies()

    for what <- [:waiting, :paused, :failed, :done, :function, :too_large, :failed_and_too_large] do
      assert Map.get(seen, what, 0) > 10, "#{what} was seen #{Map.get(seen, what, 0)} times"
    end
  end
end
