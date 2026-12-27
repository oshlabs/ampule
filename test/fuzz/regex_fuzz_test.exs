defmodule Ampule.RegexFuzzTest do
  @moduledoc false
  # A script has regular expressions, and they are looked for by a matcher of
  # Ampule's own, since the engine of the BEAM can be made to try for longer
  # than anything else in a run may take. So there are two things to show.
  #
  # The matcher finds what that engine finds: the same first match and the
  # same matches when all are asked for, with the same places for every group.
  # The patterns here are made at random by the test, so the engine can be
  # asked about them. It is asked with limits and in a process of its own,
  # since a random pattern can make it try for long, and a pattern that it
  # gives up on is left out. The engine is wrong about some patterns. So when
  # the two differ, it is asked once more about the same pattern in another
  # way of writing it, and the matcher is held to that answer.
  #
  # And the matcher cannot be made slow, and stops wherever it is asked to: its
  # work grows with the text and not faster, a search that is done in pieces
  # finds the same, and a run that is stored in the middle of a search and
  # loaded again goes on to the same end in the same number of steps.
  #
  # Elixir evaluates scripts here, to say what a function of Regex gives. They
  # are scripts that this test makes: nothing that a script writer wrote ever
  # reaches Elixir's evaluator.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Dialect
  alias Ampule.Pattern
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Patterns

  @moduletag :fuzz
  @moduletag timeout: :infinity

  @dialect %Dialect{features: Dialect.features()}

  for seed <- Fuzz.seeds() do
    property "the matcher finds what the engine of the BEAM finds (seed #{seed})" do
      check all {source, modifiers, text} = trial <- Patterns.trial(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(300) do
        outcome = Fuzz.guarded(fn -> compared(source, modifiers, text) end, timeout: 30_000)
        assert ended(outcome) in [:same, :refused, :limit, :engine], told(trial, outcome)
      end
    end

    property "a search in pieces, with what it stands at stored in between, finds the same (seed #{seed})" do
      check all {source, modifiers, text} = trial <- Patterns.trial(),
                budget <- integer(1..80),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(100) do
        outcome =
          Fuzz.guarded(fn -> in_pieces(source, modifiers, text, budget) end, timeout: 30_000)

        assert ended(outcome) in [:same, :refused], told({trial, budget}, outcome)
      end
    end

    property "the work of a search grows with the text and not faster (seed #{seed})" do
      check all {source, modifiers, text} = trial <- Patterns.trial(),
                times <- integer(1..60),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(100) do
        outcome = Fuzz.guarded(fn -> worked(source, modifiers, text, times) end, timeout: 30_000)
        assert ended(outcome) in [:bounded, :refused], told({trial, times}, outcome)
      end
    end

    property "the functions of Regex and of String give what Elixir's give (seed #{seed})" do
      check all {source, modifiers, text} = trial <- Patterns.trial(),
                call <- member_of(calls()),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(200) do
        outcome = Fuzz.guarded(fn -> called(source, modifiers, text, call) end, timeout: 30_000)

        assert ended(outcome) in [:same, :refused, :limit, :not_written, :engine],
               told({trial, call}, outcome)
      end
    end

    property "a search that is paused, stored and loaded goes on to the same end (seed #{seed})" do
      check all {source, modifiers, text} = trial <- Patterns.trial(),
                times <- integer(10..150),
                steps <- integer(20..4_000),
                call <- member_of(searches()),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(40) do
        start = {times, steps, call}
        # Every stop leaves a snapshot behind, which counts until it is cleared away.
        guard = [timeout: 60_000, max_heap_bytes: 256 * 1024 * 1024]
        outcome = Fuzz.guarded(fn -> stored(source, modifiers, text, start) end, guard)
        assert ended(outcome) in [:same, :refused, :not_written], told({trial, start}, outcome)
      end
    end
  end

  # What a comparison said, or how its process ended when it said nothing.
  defp ended({:ok, verdict, _micros}), do: verdict
  defp ended(outcome), do: outcome

  # What was tried and what came of it, for the message of a failure.
  defp told(tried, outcome),
    do: inspect({tried, ended(outcome)}, limit: 200, printable_limit: 2_000)

  # ------------------------------------------------------------ the matcher

  defp compared(source, modifiers, text) do
    with {:ok, pattern} <- compiled(source, modifiers) do
      engine = engine(source, modifiers, text)
      ours = {ours_run(pattern, text), ours_scan(pattern, text)}

      cond do
        :limit in Tuple.to_list(engine) -> :limit
        ours == engine -> :same
        ours == engine(Patterns.again(source), modifiers, text) -> :engine
        true -> {:differs, ours, engine}
      end
    end
  end

  defp engine(source, modifiers, text),
    do:
      {Patterns.engine_run(source, modifiers, text),
       Patterns.engine_scan(source, modifiers, text)}

  # A pattern that the matcher does not take is refused with a message and,
  # where there is one, a place in the pattern.
  defp compiled(source, modifiers) do
    case Pattern.compile(source, modifiers) do
      {:ok, %Pattern.Compiled{} = pattern} ->
        {:ok, pattern}

      {:error, {place, message, hint}}
      when (is_nil(place) or (is_integer(place) and place <= byte_size(source))) and
             is_binary(message) and (is_nil(hint) or is_binary(hint)) ->
        :refused
    end
  end

  defp ours_run(pattern, text) do
    case Pattern.run(pattern, text) do
      {:ok, nil} -> :nomatch
      {:ok, places} -> {:match, Patterns.pairs(places)}
      :invalid -> :invalid
    end
  end

  defp ours_scan(pattern, text) do
    case Pattern.scan(pattern, text) do
      {:ok, []} -> :nomatch
      {:ok, matches} -> {:match, Enum.map(matches, &Patterns.pairs/1)}
      :invalid -> :invalid
    end
  end

  defp in_pieces(source, modifiers, text, budget) do
    with {:ok, pattern} <- compiled(source, modifiers) do
      first = first_in_pieces(pattern, text, budget, nil)
      all = all_in_pieces(pattern, text, budget, nil)

      if first == Pattern.run(pattern, text) and all == Pattern.scan(pattern, text),
        do: :same,
        else: {:differs, first, all}
    end
  end

  defp first_in_pieces(pattern, text, budget, state) do
    case Pattern.first(pattern, text, state, budget) do
      {:more, state, _work} -> first_in_pieces(pattern, text, budget, kept(state))
      {:match, places, _work} -> {:ok, places}
      {:nomatch, _work} -> {:ok, nil}
      {:invalid, _work} -> :invalid
    end
  end

  defp all_in_pieces(pattern, text, budget, progress) do
    case Pattern.all(pattern, text, progress, budget, 2 * byte_size(text) + 2) do
      {:more, progress, _work} -> all_in_pieces(pattern, text, budget, kept(progress))
      {:done, matches, _work} -> {:ok, matches}
      {_invalid_or_over, _work} -> :invalid
    end
  end

  # What a search stands at, as it comes back from where it was stored.
  defp kept(state), do: state |> :erlang.term_to_binary() |> :erlang.binary_to_term()

  # No instruction is looked at more than a few times for one character, and
  # the most that a look costs is a question to the engine about a character
  # on each side of a place, or a copy of the places of the groups.
  defp worked(source, modifiers, text, times) do
    with {:ok, pattern} <- compiled(source, modifiers) do
      long = String.duplicate(text, times)
      count = tuple_size(pattern.code)
      slots = 2 * (pattern.groups + 1)
      bound = (byte_size(long) + 2) * count * (240 + slots)

      {_found, work} = first_at_once(pattern, long)
      {_all, more} = all_at_once(pattern, long)

      cond do
        work > bound -> {:first, work, bound}
        # Every match starts a search of its own.
        more > bound * (byte_size(long) + 2) -> {:all, more, bound}
        true -> :bounded
      end
    end
  end

  defp first_at_once(pattern, text) do
    case Pattern.first(pattern, text, nil, 1_000_000_000) do
      {:match, places, work} -> {places, work}
      {:nomatch, work} -> {nil, work}
    end
  end

  defp all_at_once(pattern, text) do
    {:done, matches, work} =
      Pattern.all(pattern, text, nil, 1_000_000_000, 2 * byte_size(text) + 2)

    {length(matches), work}
  end

  # ------------------------------------------------------------ the library

  # Calls of the functions, with REGEX for the regular expression and TEXT for
  # the text.
  defp calls do
    [
      "Regex.run(REGEX, TEXT)",
      "Regex.scan(REGEX, TEXT)",
      "Regex.match?(REGEX, TEXT)",
      "TEXT =~ REGEX",
      "Regex.named_captures(REGEX, TEXT)",
      "Regex.split(REGEX, TEXT)",
      "Regex.split(REGEX, TEXT, trim: true)",
      "Regex.split(REGEX, TEXT, parts: 2)",
      "Regex.split(REGEX, TEXT, parts: 3, trim: true)",
      ~S|Regex.replace(REGEX, TEXT, "<\\0>")|,
      ~S|Regex.replace(REGEX, TEXT, "[\\1\\2]")|,
      ~S|Regex.replace(REGEX, TEXT, "\\g{1}-\\\\", global: false)|,
      ~S|Regex.replace(REGEX, TEXT, "")|,
      "Regex.replace(REGEX, TEXT, fn x -> x <> x end)",
      "Regex.replace(REGEX, TEXT, fn a, b -> b <> a end)",
      "Regex.replace(REGEX, TEXT, fn _, _, c -> c <> c end, global: false)",
      "String.split(TEXT, REGEX)",
      "String.split(TEXT, REGEX, parts: 2)",
      "String.split(TEXT, REGEX, trim: true)",
      ~S|String.replace(TEXT, REGEX, "-")|,
      "String.replace(TEXT, REGEX, fn x -> String.upcase(x) end)",
      "String.match?(TEXT, REGEX)",
      "Regex.source(REGEX)",
      "Regex.names(REGEX)"
    ]
  end

  # The searches that a run is stored in the middle of.
  defp searches do
    [
      "Regex.scan(REGEX, TEXT)",
      "Regex.run(REGEX, TEXT)",
      "Regex.split(REGEX, TEXT)",
      ~S|Regex.replace(REGEX, TEXT, "-")|,
      "Regex.replace(REGEX, TEXT, fn x -> x <> x end)",
      "String.split(TEXT, REGEX, trim: true)",
      "TEXT =~ REGEX",
      "Regex.named_captures(REGEX, TEXT)"
    ]
  end

  defp called(source, modifiers, text, call) do
    with {:ok, _pattern} <- compiled(source, modifiers),
         {:ok, written} <- written(source, modifiers) do
      script = script(call, written, text)

      # Elixir's functions ask the engine without a limit, so the engine is
      # asked with one first.
      if Patterns.engine_scan(source, modifiers, text) == :limit,
        do: :limit,
        else: once_more(same(ours(script), elixir(script)), {source, modifiers, text}, call)
    end
  end

  defp script(call, written, text),
    do: call |> String.replace("REGEX", written) |> String.replace("TEXT", inspect(text))

  # Where Elixir's function gives something else, it is asked about the same
  # pattern in another way of writing it: the engine is wrong about some
  # patterns. The matcher is held to that answer.
  defp once_more({:differs, ours, _elixir} = verdict, {source, modifiers, text}, call) do
    again = Patterns.again(source)

    with {:ok, written} <- written(again, modifiers),
         false <- Patterns.engine_scan(again, modifiers, text) == :limit,
         {:ok, _value} = theirs when theirs == ours <- elixir(script(call, written, text)) do
      :engine
    else
      _other -> verdict
    end
  end

  defp once_more(verdict, _trial, _call), do: verdict

  defp same(ours, ours), do: :same

  # A character that Elixir does not take in the text of a program, such as
  # the line separator U+2028, is not taken in a script either.
  defp same({:refused, _message}, {:raised, error})
       when error in [SyntaxError, TokenMissingError, UnicodeConversionError],
       do: :not_written

  defp same(ours, elixir), do: {:differs, ours, elixir}

  # A pattern between the delimiters of ~r, as a script and Elixir both read
  # it. One with #{ in it would be read as a pattern that is put together.
  defp written(source, modifiers) do
    if String.contains?(source, "\#{"),
      do: :not_written,
      else: {:ok, "~r/" <> escaped(source, <<>>) <> "/" <> modifiers}
  end

  defp escaped(<<?\\, c, rest::binary>>, acc), do: escaped(rest, <<acc::binary, ?\\, c>>)
  defp escaped(<<?/, rest::binary>>, acc), do: escaped(rest, <<acc::binary, ?\\, ?/>>)
  defp escaped(<<c, rest::binary>>, acc), do: escaped(rest, <<acc::binary, c>>)
  defp escaped(<<>>, acc), do: acc

  defp ours(script) do
    case Ampule.eval(script, enable: [:regex]) do
      {:ok, value} -> {:ok, value}
      {:error, %Ampule.Error{reason: reason}} -> {:error, reason}
      {:error, [%Ampule.Diagnostic{message: message}]} -> {:refused, message}
    end
  end

  defp elixir(script) do
    {result, _diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          {value, _binding} = Code.eval_string(script)
          {:ok, value}
        rescue
          error -> {:raised, error.__struct__}
        end
      end)

    result
  end

  # ------------------------------------------------------------ a stored run

  defp stored(source, modifiers, text, {times, steps, call}) do
    with {:ok, _pattern} <- compiled(source, modifiers),
         {:ok, written} <- written(source, modifiers) do
      script =
        "text = String.duplicate(#{inspect(text)}, #{times})\n" <>
          (call |> String.replace("REGEX", written) |> String.replace("TEXT", "text"))

      case Ampule.compile(script, @dialect) do
        {:ok, program} -> stored(program, steps, byte_size(text) * times)
        {:error, [%Ampule.Diagnostic{}]} -> :not_written
      end
    end
  end

  # The run is stored at forty stops or so: a call takes the steps that were
  # asked for, or more when the run is long.
  defp stored(program, steps, size) do
    at_once = Ampule.run(program)
    steps = max(steps, div(elem(at_once, 2).steps, 40))
    start = Ampule.run(program, steps: steps)
    {in_slices, stops, kept} = stored_at_every_stop(start, program, steps, 0, 0)

    cond do
      ending(at_once) != ending(in_slices) -> {:differs, kind(at_once), kind(in_slices)}
      # A run that holds more than can be stored is not stored then. With a
      # text of this size that does not happen.
      stops > 0 and kept == 0 and size < 2_000 -> {:never_stored, stops}
      true -> :same
    end
  end

  defp stored_at_every_stop({:paused, :slice, run}, program, steps, stops, kept) do
    case Ampule.dump(run) do
      {:ok, snapshot} ->
        {:ok, loaded} = Ampule.load(snapshot, program)
        true = loaded == run

        stored_at_every_stop(
          Ampule.continue(loaded, steps: steps),
          program,
          steps,
          stops + 1,
          kept + 1
        )

      {:error, %Ampule.Error{reason: :state_too_large}} ->
        stored_at_every_stop(Ampule.continue(run, steps: steps), program, steps, stops + 1, kept)
    end
  end

  defp stored_at_every_stop(outcome, _program, _steps, stops, kept), do: {outcome, stops, kept}

  # How a run ended, with what it gave and the steps that it took.
  defp ending({:done, value, run}), do: {:done, value, run.steps}
  defp ending({:error, error, run}), do: {:error, error.reason, error.message, run.steps}
  defp ending({:paused, :budget, run}), do: {:paused, run.steps}

  defp kind(outcome), do: {elem(outcome, 0), elem(outcome, 2).steps}

  # ------------------------------------------------------------ the test itself

  # In a process with limits, like the comparisons of the properties: a
  # mistake in the matcher can be one that takes all the memory there is.
  defp verdict(compare) do
    {:ok, verdict, _micros} = Fuzz.guarded(compare, timeout: 60_000)
    verdict
  end

  # A long run of these tests found this pattern. Erlang/OTP 29.2 finds no k
  # with it in a text that does not start with one; the matcher does, and it
  # is right. An engine that is right about it says :same here.
  test "a pattern that the engine of the BEAM is wrong about is not held against the matcher" do
    source = "(?:a|^a){0}((?<n16>k))"
    text = "c\tb xk1aa"

    {:ok, pattern} = Pattern.compile(source, "s")
    assert ours_run(pattern, text) == {:match, [{5, 1}, {5, 1}, {5, 1}]}
    assert Patterns.engine_run(Patterns.again(source), "s", text) == ours_run(pattern, text)

    assert verdict(fn -> compared(source, "s", text) end) in [:same, :engine]
    assert verdict(fn -> compared("(?:a|^a){0}k", "", "ak") end) in [:same, :engine]

    for call <- ["Regex.run(REGEX, TEXT)", "TEXT =~ REGEX", "Regex.split(REGEX, TEXT)"] do
      assert verdict(fn -> called(source, "s", text, call) end) in [:same, :engine]
    end

    # The second question is not a way out for a matcher that is wrong.
    wrong = {:differs, {:ok, [["x"]]}, {:ok, nil}}
    assert once_more(wrong, {source, "s", text}, "Regex.scan(REGEX, TEXT)") == wrong
    assert once_more(:same, {source, "s", text}, "Regex.scan(REGEX, TEXT)") == :same
  end

  test "the comparisons notice a difference" do
    assert verdict(fn -> compared("(a)|(b)", "", "xb") end) == :same
    assert verdict(fn -> compared("a++", "", "a") end) == :refused
    assert verdict(fn -> compared("(a+)+$", "", String.duplicate("a", 40) <> "b") end) == :limit
    assert verdict(fn -> in_pieces("(a|b)*c", "", "abababc", 1) end) == :same
    long = fn -> worked("(a?){20}a{20}b", "", "aaaaaaaaaaaaaaaaaaaaaaaa", 40) end
    assert verdict(long) == :bounded

    run = "Regex.run(REGEX, TEXT)"
    scan = "Regex.scan(REGEX, TEXT)"
    assert verdict(fn -> called("(a)|(b)", "", "xb", run) end) == :same
    assert verdict(fn -> called("a{2}", "", "aa", run) end) == :same
    assert verdict(fn -> called("a\#{2}", "", "aa", run) end) == :not_written
    assert verdict(fn -> called("a/b", "x", "a/b", scan) end) == :same
    assert verdict(fn -> called(<<0x2028::utf8>>, "", "a", scan) end) == :not_written
    assert verdict(fn -> stored("(a|b)+", "", "abc", {50, 40, scan}) end) == :same
    assert verdict(fn -> stored(<<0x2028::utf8>>, "", "abc", {50, 40, scan}) end) == :not_written

    # What the comparison would say of a matcher that found something else.
    assert same({:ok, 1}, {:ok, 2}) == {:differs, {:ok, 1}, {:ok, 2}}
    assert ended({:ok, :same, 12}) == :same
    assert ended(:timeout) == :timeout
    assert told({"a", "", "b"}, :memory_limit) == ~S|{{"a", "", "b"}, :memory_limit}|
    assert ours(~S|Regex.run(~r/a/, "b")|) == {:ok, nil}
    assert elixir(~S|Regex.run(~r/a/, "ab")|) == {:ok, ["a"]}
    assert elixir(~S|Regex.run(~r/a/, 1)|) == {:raised, FunctionClauseError}
  end
end
