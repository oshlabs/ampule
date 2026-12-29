defmodule Ampule.StructFuzzTest do
  @moduledoc false
  # Code of a host uses a struct as it is. It reads the port of a URI as a
  # number, because the check of the dialect says that it is one, and it takes
  # a call for one of its own calls, because a script cannot make one. So
  # whatever a script does, the host must never be handed a struct that it
  # would not have made itself, and a script must never learn what is in a
  # field that the dialect hides.
  #
  # The scripts here build, change, read, match and hand over structs, and now
  # and then try what must not work: a value that the check refuses, a hidden
  # field, a struct that a script cannot make, a function of the library that
  # takes a struct for a map. The host answers with terms of its own, sound
  # ones and broken ones. Ampule.Test.Intact, which was written apart from
  # Ampule, looks at everything that reaches the host:
  #
  #   - the arguments of every command, which the commands of the dialect show
  #     to it;
  #   - the arguments of every request;
  #   - the result of the script;
  #   - what a report says, which is for the author of the script.
  #
  # The host stores the run at every request and goes on with what it loads,
  # so a struct that was stored is held to the same.
  #
  # A script cannot write the name of a hidden field as an atom, because the
  # vocabulary has no such name. That alone would keep it from the field, and
  # a vocabulary can have the name for another reason. So half of the scripts
  # run in the dialect as it is, and half in one whose vocabulary has the names
  # of the hidden fields.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Dialect
  alias Ampule.Report
  alias Ampule.Run.Details
  alias Ampule.Test.Dialplan
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Intact
  alias Ampule.Test.StructGenerators

  @moduletag :fuzz
  @moduletag timeout: :infinity

  # The dialect of the tests, and the same with the names of its hidden fields
  # in its vocabulary.
  defp dialects do
    %Dialect{vocabulary: vocabulary} = dialect = Dialplan.__dialect__()
    [dialect, %{dialect | vocabulary: vocabulary ++ [:source, :id, :secret, :password]}]
  end

  for seed <- Fuzz.seeds() do
    property "the host is never handed a broken value (seed #{seed})" do
      check all source <- StructGenerators.script(),
                answers <- list_of(StructGenerators.host_term(), length: 4),
                dialect <- member_of(dialects()),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(150) do
        assert {:ok, program} = Ampule.compile(source, dialect), source

        assert {:ok, {:kept, _end, _structs}, _micros} =
                 Fuzz.guarded(fn -> verdict(program, answers) end),
               source
      end
    end
  end

  # What the test process gets back is small: whether everything held, how the
  # run ended, and how many structs the host was handed.
  defp verdict(program, answers) do
    Intact.watch()
    outcome = Ampule.run(program, context: StructGenerators.context(), keep_failed: true)
    {ending, structs, problems} = drive(outcome, program, answers, 0, [])
    {seen, seen_by_commands} = Intact.seen()

    case Enum.uniq(problems ++ seen_by_commands) do
      [] -> {:kept, ending, structs + seen}
      problems -> {Enum.join(Enum.take(problems, 3), "; "), ending, structs + seen}
    end
  end

  defp drive({:waiting, request, run}, program, answers, structs, problems) do
    problems =
      Intact.problems(request.args) ++ said(Ampule.where(run)) ++ looked(run) ++ problems

    structs = structs + Intact.structs(request.args)
    {run, problems} = stored(run, program, problems)
    {outcome, answers, problems} = answered(request, run, answers, problems)
    drive(outcome, program, answers, structs, problems)
  end

  defp drive({:done, value, _run}, _program, _answers, structs, problems),
    do: {:done, structs + Intact.structs(value), Intact.problems(value) ++ problems}

  # What a run failed on can be a struct, and is in no variable.
  defp drive({:error, error, run}, program, _answers, structs, problems) do
    problems =
      if Ampule.details(run) == {:error, :too_large} do
        problems
      else
        {loaded, problems} = stored(run, program, problems)
        looked(run) ++ looked(loaded) ++ problems
      end

    {error.reason, structs, said(error.report) ++ problems}
  end

  defp drive({:paused, _why, _run}, _program, _answers, structs, problems),
    do: {:paused, structs, problems}

  # The host answers a question with the next of its terms. A broken term must
  # end the run, and then the host answers the same question with nil.
  defp answered(%{effect: :ask}, run, [{term, kind} | answers], problems) do
    case {Ampule.resume(run, term), kind} do
      {{:error, %{reason: :bad_answer}, _run}, :broken} ->
        {Ampule.resume(run, nil), answers, problems}

      {{:error, %{reason: :bad_answer}, _run}, :sound} ->
        {Ampule.resume(run, nil), answers, ["a sound answer is refused" | problems]}

      {outcome, :sound} ->
        {outcome, answers, problems}

      {outcome, :broken} ->
        {outcome, answers, ["a broken answer is let in" | problems]}
    end
  end

  defp answered(%{effect: :ask}, run, [], problems), do: {Ampule.resume(run, nil), [], problems}

  defp answered(%{effect: :ring, id: id}, run, answers, problems) do
    answer = if rem(id, 2) == 0, do: :answered, else: :busy
    {Ampule.resume(run, answer), answers, problems}
  end

  defp answered(%{effect: :transfer}, run, answers, problems),
    do: {Ampule.resume(run, :ok), answers, problems}

  # A run that can be stored can be loaded, and goes on from what was loaded.
  defp stored(run, program, problems) do
    with {:ok, snapshot} <- Ampule.dump(run),
         {:ok, loaded} <- Ampule.load(snapshot, program) do
      {loaded, problems}
    else
      {:error, :state_too_large} -> {run, problems}
      {:error, _other} -> {run, ["a run that was stored is not loaded" | problems]}
    end
  end

  # What a report says is for the author of the script, who must not learn
  # what a hidden field holds.
  defp said(%Report{} = report) do
    if String.contains?(Report.format(report), "SECRET"),
      do: ["a report says what a hidden field holds"],
      else: []
  end

  # The details of a run hold the values of the script, and a mark in the place of
  # a field that scripts cannot read.
  defp looked(run) do
    {:ok, details} = Ampule.details(run)
    written = :erlang.term_to_binary(details)

    cond do
      :binary.match(written, "SECRET") != :nomatch ->
        ["the details have what a hidden field holds"]

      Details.format(details) =~ "SECRET" ->
        ["the text of the details says what a hidden field holds"]

      true ->
        []
    end
  end

  # The property says little when the scripts do not get anywhere, or when the
  # host never sees a struct.
  test "the scripts hand structs to the host, and end in every way" do
    scripts = Generators.sample(StructGenerators.script(), 1_200, 1)
    answers = StructGenerators.host_term() |> Generators.sample(4_800, 2) |> Enum.chunk_every(4)

    verdicts =
      for {{source, answers}, dialect} <-
            Enum.zip(Enum.zip(scripts, answers), Stream.cycle(dialects())) do
        assert {:ok, program} = Ampule.compile(source, dialect), source

        assert {:ok, {:kept, ending, structs}, _micros} =
                 Fuzz.guarded(fn -> verdict(program, answers) end),
               source

        {ending, structs}
      end

    ends = Enum.frequencies_by(verdicts, &elem(&1, 0))

    # The ways to end that are about structs, each of which some script reaches.
    for ending <- [
          :bad_argument,
          :bad_result,
          :cannot_build,
          :check_failed,
          :invalid_struct,
          :no_field,
          :not_a_struct,
          :struct_cannot_hold,
          :text_failed
        ] do
      assert Map.get(ends, ending, 0) > 0, "no script ends with #{ending}"
    end

    assert ends.done > length(verdicts) / 3
    assert ends.invalid_struct > 50
    assert ends.cannot_build > 20
    assert ends.no_field > 30

    # More than half of the scripts hand the host a struct, and those that end
    # well hand it many.
    handed = for {_ending, structs} <- verdicts, structs > 0, do: structs
    assert length(handed) > length(verdicts) / 2
    assert Enum.sum(handed) > 3 * length(verdicts)
  end

  describe "the test notices" do
    # A host that is handed what a script could never have made.
    test "a struct that is not valid" do
      Intact.watch()
      Dialplan.echo(%SIP.URI{host: "example.com", port: 0})
      assert Intact.seen() == {2, ["a SIP.URI whose port is not one"]}
    end

    test "what a hidden field holds" do
      {:ok, program} = Ampule.compile(~S|ask("who?")|, Dialplan)
      run = Ampule.run(program, context: StructGenerators.context())
      secret = StructGenerators.context()[:call].secret

      assert {:ok, {"a text with something hidden in it", :done, 0}, _micros} =
               Fuzz.guarded(fn -> verdict_of(run, program, [{secret, :sound}]) end)
    end

    test "an answer that the door is wrong about" do
      {:ok, program} = Ampule.compile(~S|ask("who?")|, Dialplan)
      run = Ampule.run(program, context: StructGenerators.context())

      assert {:ok, {"a broken answer is let in", :done, 0}, _micros} =
               Fuzz.guarded(fn -> verdict_of(run, program, [{1, :broken}]) end)

      assert {:ok, {"a sound answer is refused", :done, 0}, _micros} =
               Fuzz.guarded(fn -> verdict_of(run, program, [{self(), :sound}]) end)
    end
  end

  defp verdict_of(outcome, program, answers) do
    Intact.watch()

    case drive(outcome, program, answers, 0, []) do
      {ending, structs, []} -> {:kept, ending, structs}
      {ending, structs, problems} -> {Enum.join(Enum.uniq(problems), "; "), ending, structs}
    end
  end
end
