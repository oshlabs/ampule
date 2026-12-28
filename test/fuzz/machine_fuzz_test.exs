defmodule Ampule.MachineFuzzTest do
  @moduledoc false
  # Random scripts with loops, deep calls, growing values, requests to the host
  # and mistakes, run under random limits and cut into calls of random size. The
  # host of the tests answers the requests. Whatever a script does, the
  # interpreter must keep its rules:
  #
  #   - it returns one of its outcomes and never raises, hangs or outgrows the
  #     memory that its limits allow;
  #   - the same script under the same limits does the same, step for step;
  #   - many small calls end where one call ends, after the same steps;
  #   - a paused run can go on twice from the same point, to the same end;
  #   - a run never takes many more steps than its budget;
  #   - a run that is written out and read back at its stops is the same run,
  #     and ends where the others end;
  #   - a run that waits is small as a copy, so it can be sent to another
  #     process;
  #   - a result is no larger than its limits let out;
  #   - no single call takes long;
  #   - a run that may hold whole numbers of more than 1,024 bits keeps these
  #     rules, and comes to the end that a run with the default limit comes to,
  #     unless that run had a number that was too large.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script, only: [compile!: 2, summary: 1, in_slices: 3, go_on: 4, held: 1]

  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  # The scripts are in the dialect of the tests, and read its context.
  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  # The longest that one call of at most 2,000 steps may take. The costliest
  # single operation, a comparison of 300,000 parts, takes some milliseconds.
  @call_millis 500

  for seed <- Fuzz.seeds() do
    property "the interpreter keeps its rules (seed #{seed})" do
      check all source <- Generators.script(),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        # Storing has a guarded process of its own: the limit on memory is for
        # what a run and its script hold, and a snapshot that is written and
        # read thirty times is the doing of the test. That process has twice
        # the room. A state of nearly 100,000 parts that was written, read and
        # compared seven times at one place made a heap of 26 MB, and a
        # collection holds the old heap and the new one: a long run of the fuzz
        # tests ended at 64 MB there. A runner stores such a state thirty times
        # in a worker of 32 MB.
        for {rules, megabytes} <- [{&rules/3, 64}, {&rules_of_storing/3, 128}] do
          outcome =
            Fuzz.guarded(fn -> rules.(source, limits, slices) end,
              max_heap_bytes: megabytes * 1024 * 1024,
              timeout: 20_000
            )

          assert match?({:ok, :kept, _micros}, outcome),
                 "#{Fuzz.broken(outcome)} with limits #{inspect(limits)} and calls of " <>
                   "#{inspect(slices)} steps, this script:\n\n#{source}"
        end
      end
    end

    property "a run that may hold longer whole numbers comes to the same end (seed #{seed})" do
      # Half of the scripts square a number for 8 rounds more than the others
      # do: nearly every one of them that squares makes a number of more than
      # 1,024 bits. The other half mostly stays below, and is held against a
      # run with the default limit.
      check all more <- member_of([0, 8]),
                source <- Generators.script(more),
                bits <- member_of([2_048, 16_384, 65_536]),
                slices <- Generators.slices(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(40) do
        outcome =
          Fuzz.guarded(fn -> rules_of_long_numbers(source, bits, slices) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with whole numbers of #{bits} bits and calls of " <>
                 "#{inspect(slices)} steps, this script:\n\n#{source}"
      end
    end
  end

  # Runs in the guarded process. Gives :kept, or a short text that says which
  # rule was broken. It never gives a run: a run can hold a value that is huge
  # when it is copied to the test process.
  defp rules(source, limits, slices) do
    case Ampule.compile(source, Toolbox) do
      {:error, [_diagnostic]} -> :kept
      {:ok, program} -> rules_of_a_run(program, limits, slices)
    end
  end

  # A run whose limit for whole numbers is above 1,024 bits pays for the size of
  # a longer number, and a few functions of the library cost more with a
  # higher limit, whatever their numbers are. Nothing else changes. So a script
  # that makes no number which the default limit refuses comes to the same end
  # under both limits, after as many steps or more, unless the steps run out.
  # And whatever its numbers are, it keeps the rules: it ends as a run, in
  # small calls as in one, and no call takes long.
  defp rules_of_long_numbers(source, bits, slices) do
    case Ampule.compile(source, Toolbox) do
      {:error, [_diagnostic]} ->
        :kept

      {:ok, program} ->
        long = [run_steps: 20_000, integer_bits: bits]
        plain = Host.drive(Ampule.run(program, limits: [run_steps: 20_000], context: @context))
        whole = Host.drive(Ampule.run(program, limits: long, context: @context))
        {pieces, slowest} = timed_slices(program, slices, long)

        Fuzz.first_broken([
          {"the outcome is none of the outcomes", fn -> not outcome?(whole) end},
          {fn ->
             "it ends elsewhere than with the default limit: #{brief(whole)} and #{brief(plain)}"
           end, fn -> not (too_large?(plain) or same_end?(whole, plain)) end},
          {fn -> "small calls end elsewhere: #{brief(whole)} and #{brief(pieces)}" end,
           fn -> summary(whole) != summary(pieces) end},
          {fn -> "#{elem(whole, 2).steps} steps were taken, far over the budget" end,
           fn -> elem(whole, 2).steps > allowed_steps(Limits.new(long)) end},
          {"one call took #{div(slowest, 1_000)} ms", fn -> slowest > @call_millis * 1_000 end}
        ])
    end
  end

  # A number that the default limit refuses: one that the script made, or one
  # that the host handed to it.
  defp too_large?({:error, %Ampule.Error{reason: :number_too_large}, _run}), do: true

  defp too_large?({:error, %Ampule.Error{report: report}, _run}),
    do: Ampule.Report.format(report) =~ "a whole number over the limit"

  defp too_large?(_other), do: false

  # The same end, after as many steps or more. A run that has used up its steps
  # has not come to its end.
  defp same_end?({:paused, :budget, _run}, _plain), do: true

  defp same_end?(whole, plain) do
    same? =
      case {summary(whole), summary(plain)} do
        {{:done, value, _steps}, {:done, value, _other}} -> true
        {{kind, what, _steps, where}, {kind, what, _other, where}} -> true
        _different -> false
      end

    same? and elem(whole, 2).steps >= elem(plain, 2).steps
  end

  # Runs in a guarded process as well, and gives the same.
  defp rules_of_storing(source, limits, slices) do
    case Ampule.compile(source, Toolbox) do
      {:error, [_diagnostic]} -> :kept
      {:ok, program} -> rules_of_a_stored_run(program, limits, slices)
    end
  end

  defp rules_of_a_stored_run(program, limits, slices) do
    whole = Host.drive(Ampule.run(program, limits: limits, context: @context))
    stored = stored_slices(program, slices, limits)

    Fuzz.first_broken([
      {fn ->
         "a run that was stored at its stops: #{stored_brief(stored)}, and not #{brief(whole)}"
       end, fn -> stored_differs?(stored, whole) end}
    ])
  end

  defp rules_of_a_run(program, limits, slices) do
    whole = Host.drive(Ampule.run(program, limits: limits, context: @context))
    again = Host.drive(Ampule.run(program, limits: limits, context: @context))
    {pieces, slowest} = timed_slices(program, slices, limits)
    allowed = allowed_steps(Limits.new(limits))

    Fuzz.first_broken([
      {"the outcome is none of the outcomes", fn -> not outcome?(whole) end},
      {"the second run differs from the first", fn -> summary(whole) != summary(again) end},
      {fn -> "small calls end elsewhere: #{brief(whole)} and #{brief(pieces)}" end,
       fn -> summary(whole) != summary(pieces) end},
      {fn -> "#{elem(whole, 2).steps} steps were taken, far over the budget" end,
       fn -> elem(whole, 2).steps > allowed end},
      {"the result is larger than the limits let out",
       fn -> not leaves?(whole, Limits.new(limits)) end},
      {"one call took #{div(slowest, 1_000)} ms", fn -> slowest > @call_millis * 1_000 end},
      {"going on twice from one point gave two ends",
       fn -> not same_twice?(program, slices, limits) end}
    ])
  end

  defp outcome?({:done, _value, %Ampule.Run{status: :done}}), do: true

  defp outcome?({:paused, :budget, %Ampule.Run{status: :paused}}), do: true
  defp outcome?({:paused, {:quota, :notify}, %Ampule.Run{status: :paused}}), do: true

  defp outcome?({:error, %Ampule.Error{reason: reason}, %Ampule.Run{status: :failed}}),
    do: reason != :internal

  defp outcome?(_other), do: false

  # A result that left went through the door, so it has no function value in it
  # and no more parts than the limit: the test process could hold it and compare
  # it. It is not sent there all the same.
  defp leaves?({:done, value, _run}, limits),
    do: match?({:ok, _parts}, Door.out(value, limits.value_parts))

  defp leaves?(_outcome, _limits), do: true

  # One operation can cost more than what is left: a comparison up to its limit
  # of parts, work on a text or a list in proportion to the largest there can
  # be, the result on its way out up to its limit of parts, and a call of a
  # command up to that limit for its arguments, as much again for its result,
  # and what the command says it costs, which is 50 steps at most here. A
  # request to the host costs up to that limit for its arguments, a quarter of
  # it for what the run holds, and as much again for the answer.
  # One call of a function of the library does the work of one step at the
  # most, which is the parts of a comparison and the bytes of a script.
  defp allowed_steps(limits) do
    limits.run_steps + limits.compare_parts + div(limits.value_bytes, 4) +
      6 * limits.value_parts + 50 + 1_000 + limits.compare_parts + limits.source_bytes
  end

  # Like Ampule.Test.Script.in_slices/3, and measures the longest call.
  defp timed_slices(program, [first | _] = slices, limits) do
    {micros, outcome} =
      :timer.tc(fn -> Ampule.run(program, steps: first, limits: limits, context: @context) end)

    timed(outcome, tl(slices), slices, micros)
  end

  defp timed(outcome, [], slices, slowest), do: timed(outcome, slices, slices, slowest)

  defp timed({:paused, :slice, run}, [steps | rest], slices, slowest) do
    {micros, outcome} = :timer.tc(fn -> Ampule.continue(run, steps: steps) end)
    timed(outcome, rest, slices, max(slowest, micros))
  end

  defp timed({:waiting, request, run}, [steps | rest], slices, slowest) do
    answer = Host.answer(request)
    {micros, outcome} = :timer.tc(fn -> Ampule.resume(run, answer, steps: steps) end)
    timed(outcome, rest, slices, max(slowest, micros))
  end

  defp timed(outcome, _rest, _slices, slowest), do: {outcome, slowest}

  # The run is written out and read back at each of its first stops, and goes
  # on from what was read. Gives how it ended, or what went wrong on the way.
  @stored_stops 30

  defp stored_slices(program, [first | rest] = slices, limits) do
    outcome = Ampule.run(program, steps: first, limits: limits, context: @context)
    stored(outcome, rest, slices, @stored_stops)
  catch
    {:broken, words} -> {:broken, words}
  end

  defp stored(outcome, [], slices, left), do: stored(outcome, slices, slices, left)

  defp stored({:paused, :slice, run}, [steps | rest], slices, left),
    do: stored(Ampule.continue(reloaded(run, left), steps: steps), rest, slices, left - 1)

  defp stored({:waiting, _request, run}, [steps | rest], slices, left) do
    loaded = reloaded(light!(run), left)
    answer = Host.answer(loaded.request)
    stored(Ampule.resume(loaded, answer, steps: steps), rest, slices, left - 1)
  end

  defp stored(outcome, _rest, _slices, _left), do: outcome

  # A run that waits has been measured, so it can be sent: a copy of what it
  # holds has no more than 16 words for each part that was counted. In version
  # 0.1.0 a value that was a pattern was counted as two parts and was megabytes
  # as a copy.
  defp light!(run) do
    {parts, words} = held(run)

    if words > 16 * parts,
      do: throw({:broken, "it waits with #{parts} parts, and a copy of it has #{words} words"})

    run
  end

  defp reloaded(run, left) when left <= 0, do: run

  # A run that was written out holds no more than the limit for it, so it can
  # be compared.
  defp reloaded(run, _left) do
    case Ampule.dump(run) do
      {:ok, snapshot} ->
        case Ampule.load(snapshot, run.program) do
          {:ok, loaded} when loaded == run ->
            loaded

          {:ok, _other} ->
            throw({:broken, "it came back as another run"})

          {:error, reason} ->
            throw({:broken, "it was refused, #{inspect(reason, limit: 5, printable_limit: 200)}"})
        end

      {:error, %Ampule.Error{reason: :state_too_large}} when run.status == :paused ->
        run

      {:error, _error} ->
        throw({:broken, "it waits and could not be written out"})
    end
  end

  defp stored_differs?({:broken, _words}, _whole), do: true
  defp stored_differs?(stored, whole), do: summary(stored) != summary(whole)

  defp stored_brief({:broken, words}), do: words
  defp stored_brief(stored), do: brief(stored)

  defp same_twice?(program, [first | _] = slices, limits) do
    case Ampule.run(program, steps: first, limits: limits, context: @context) do
      {:paused, :slice, run} ->
        one = Ampule.continue(run, steps: List.last(slices))
        other = Ampule.continue(run, steps: List.last(slices))

        summary(one) == summary(other) and
          summary(Host.drive(Ampule.continue(run))) == summary(in_slices_from(run, slices))

      _ended ->
        true
    end
  end

  defp in_slices_from(run, slices),
    do: go_on({:paused, :slice, run}, slices, slices, &Host.answer/1)

  defp brief(outcome), do: outcome |> summary() |> inspect(printable_limit: 300, limit: 20)

  test "in_slices/3 is what the rules compare with" do
    program =
      compile!("def f(n), do: (if n == 0, do: 0, else: 1 + f(n - 1))\nf(40)", dialect: Toolbox)

    assert summary(in_slices(program, [3, 50], context: @context)) ==
             summary(Ampule.run(program, context: @context))

    asks =
      compile!("def f(n), do: (if n == 0, do: 0, else: pick(n, n) + f(n - 1))\nf(10)",
        dialect: Toolbox
      )

    whole = Host.drive(Ampule.run(asks, context: @context))
    assert {:done, 55, _run} = whole
    assert {{:done, 55, _run}, _slowest} = timed_slices(asks, [3, 50], [])
    assert summary(stored_slices(asks, [3, 50], [])) == summary(whole)
    assert rules_of_a_run(asks, [], [3, 50]) == :kept
    assert rules_of_a_stored_run(asks, [], [3, 50]) == :kept

    # A run with limits below those of its program holds what the program
    # writes out, and is stored all the same.
    written = "large = 1_000_000_000_000\n[ask(\"a text of twenty bytes\"), large]"
    assert rules_of_storing(written, [integer_bits: 16, value_bytes: 8], [3, 50]) == :kept
    assert rules_of_storing("1 +", [], [3]) == :kept

    assert {:waiting, _request, waits} = Ampule.run(asks, context: @context)
    assert light!(waits) == waits

    assert stored_differs?({:broken, "it came back as another run"}, whole)
    assert stored_brief({:broken, "it came back as another run"}) == "it came back as another run"

    assert {{:done, 40, _run}, slowest} = timed_slices(program, [3, 50], [])
    assert is_integer(slowest)
  end
end
