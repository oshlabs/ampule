defmodule Ampule.MachineFuzzTest do
  @moduledoc false
  # Random scripts with loops, deep calls, growing values and mistakes, run
  # under random limits and cut into calls of random size. Whatever a script
  # does, the interpreter must keep its rules:
  #
  #   - it returns one of its outcomes and never raises, hangs or outgrows the
  #     memory that its limits allow;
  #   - the same script under the same limits does the same, step for step;
  #   - many small calls end where one call ends, after the same steps;
  #   - a paused run can go on twice from the same point, to the same end;
  #   - a run never takes many more steps than its budget;
  #   - a result is no larger than its limits let out;
  #   - no single call takes long.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script, only: [compile!: 2, summary: 1, in_slices: 3]

  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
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
        outcome =
          Fuzz.guarded(fn -> rules(source, limits, slices) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert {:ok, :kept, _micros} = outcome,
               "with limits #{inspect(limits)} and calls of " <>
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

  defp rules_of_a_run(program, limits, slices) do
    whole = Ampule.run(program, limits: limits, context: @context)
    again = Ampule.run(program, limits: limits, context: @context)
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
  # and what the command says it costs, which is 50 steps at most here.
  defp allowed_steps(limits) do
    limits.run_steps + limits.compare_parts + div(limits.value_bytes, 4) +
      3 * limits.value_parts + 50 + 1_000
  end

  # Like Ampule.Test.Script.in_slices/3, and measures the longest call.
  defp timed_slices(program, [first | _] = slices, limits) do
    {micros, outcome} =
      :timer.tc(fn -> Ampule.run(program, steps: first, limits: limits, context: @context) end)

    go_on(outcome, tl(slices), slices, micros)
  end

  defp go_on({:paused, :slice, run}, [], slices, slowest),
    do: go_on({:paused, :slice, run}, slices, slices, slowest)

  defp go_on({:paused, :slice, run}, [steps | rest], slices, slowest) do
    {micros, outcome} = :timer.tc(fn -> Ampule.continue(run, steps: steps) end)
    go_on(outcome, rest, slices, max(slowest, micros))
  end

  defp go_on(outcome, _rest, _slices, slowest), do: {outcome, slowest}

  defp same_twice?(program, [first | _] = slices, limits) do
    case Ampule.run(program, steps: first, limits: limits, context: @context) do
      {:paused, :slice, run} ->
        one = Ampule.continue(run, steps: List.last(slices))
        other = Ampule.continue(run, steps: List.last(slices))

        summary(one) == summary(other) and
          summary(Ampule.continue(run)) == summary(in_slices_from(run, slices))

      _ended ->
        true
    end
  end

  defp in_slices_from(run, slices) do
    Enum.reduce_while(Stream.cycle(slices), {:paused, :slice, run}, fn
      steps, {:paused, :slice, run} -> {:cont, Ampule.continue(run, steps: steps)}
      _steps, outcome -> {:halt, outcome}
    end)
  end

  defp brief(outcome), do: outcome |> summary() |> inspect(printable_limit: 300, limit: 20)

  test "in_slices/3 is what the rules compare with" do
    program =
      compile!("def f(n), do: (if n == 0, do: 0, else: 1 + f(n - 1))\nf(40)", dialect: Toolbox)

    assert summary(in_slices(program, [3, 50], context: @context)) ==
             summary(Ampule.run(program, context: @context))

    assert {{:done, 40, _run}, slowest} = timed_slices(program, [3, 50], [])
    assert is_integer(slowest)
  end
end
