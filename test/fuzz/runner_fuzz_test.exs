defmodule Ampule.RunnerFuzzTest do
  @moduledoc false
  # Random scripts with handlers, and random scripts that are made of blocks,
  # under random limits, each in a runner. A list of random moves says what the
  # host does at each wait: it answers, it tells the run an event in place of an
  # answer, or it answers and tells the runner an event while the run works, so
  # that the event is held for the next wait. A budget that is used up is added
  # to a random number of times. The worker reports after a random number of
  # steps.
  #
  # The same moves are made with the functions of Ampule, in one process and
  # without a runner. Whatever the script and the host do:
  #
  #   - the run in the runner ends as the run of the functions does: with the
  #     same value, the same error and report, or the same budget used up, after
  #     the same steps;
  #   - the host is asked as often, and is told as often that a budget is used
  #     up;
  #   - the runs that the runner hands over at savepoints are the runs of the
  #     functions at those waits, and so is the run that is parked when the host
  #     has no move left;
  #   - the run that the runner hands over when it fails is the run that the
  #     functions keep, and so is the run at every budget that is used up. A run
  #     that is too large for that is told of in telemetry alone;
  #   - somebody who asks for the run while it is at work, a random number of
  #     times, gets a run of the program, and changes nothing about any of this;
  #   - the telemetry tells of one start and one stop, of every effect from its
  #     start to its stop, of every snapshot and of every event;
  #   - a second runner that takes the run up from one of the savepoints, with
  #     the moves that were left there, ends as the first one.
  #
  # Nothing here raises, hangs or outgrows the memory of the guarded process.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script, only: [summary: 1]

  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Runner
  alias Ampule.Test.Blocks
  alias Ampule.Test.Flow
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  # A run of nearly the most parts that can be stored needs 32 MB to be looked into, and
  # it is held here as the functions keep it and as the runner gave it.
  @memory 128 * 1024 * 1024

  @moduletag :fuzz
  @moduletag timeout: :infinity

  setup_all do
    names =
      for name <- [
            [:start],
            [:stop],
            [:effect, :start],
            [:effect, :stop],
            [:savepoint],
            [:kept],
            [:event]
          ],
          do: [:ampule, :runner | name]

    :ok = :telemetry.attach_many("ampule-runner-fuzz", names, &__MODULE__.forward/4, nil)
    on_exit(fn -> :telemetry.detach("ampule-runner-fuzz") end)
  end

  @doc false
  @spec forward([atom], map, map, term) :: :ok
  def forward([:ampule, :runner | name], measurements, metadata, _config) do
    case metadata do
      %{fuzz: owner, runner: runner} ->
        send(owner, {:telemetry, runner, name, measurements, metadata})
        :ok

      _other ->
        :ok
    end
  end

  # What the host does at the waits of a run, one after the other.
  defp moves do
    event = Generators.event()

    list_of(
      frequency([
        {4, constant(:answer)},
        {2, map(event, fn {event, value} -> {:now, event, value} end)},
        {2, map(event, fn {event, value} -> {:next, event, value} end)}
      ]),
      max_length: 8
    )
  end

  for seed <- Fuzz.seeds() do
    property "a script in a runner ends as it does with the functions (seed #{seed})" do
      check all script <- Generators.built(:script),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                moves <- moves(),
                grants <- integer(0..2),
                looks <- integer(0..3),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(30) do
        outcome =
          Fuzz.guarded(fn -> rules(script, nil, limits, hd(slices), moves, grants, looks) end,
            max_heap_bytes: @memory,
            timeout: 60_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, reports after #{hd(slices)} steps, #{looks} looks, #{grants} " <>
                 "grants and the moves #{inspect(moves, limit: 40, printable_limit: 100)}, " <>
                 "this script:\n\n" <> shown(script)
      end
    end

    property "a block in a runner ends as it does with the functions (seed #{seed})" do
      check all script <- Generators.built(:blocks),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                moves <- moves(),
                grants <- integer(0..2),
                looks <- integer(0..3),
                pick <- integer(0..3),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(30) do
        outcome =
          Fuzz.guarded(fn -> rules(script, pick, limits, hd(slices), moves, grants, looks) end,
            max_heap_bytes: @memory,
            timeout: 60_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, reports after #{hd(slices)} steps, #{looks} looks, #{grants} " <>
                 "grants, block #{pick} and the moves " <>
                 "#{inspect(moves, limit: 40, printable_limit: 100)}, this script:\n\n" <>
                 shown(script)
      end
    end
  end

  # A script and the modules that it is built from, as text.
  defp shown({source, modules}),
    do: Enum.join([source | modules |> Enum.sort() |> Enum.map(&elem(&1, 1))], "\n")

  # ------------------------------------------------------------ the rules

  # Runs in the guarded process. Gives :kept, or a short text that says which
  # rule was broken. It never gives a run or a value of one.
  defp rules({source, modules}, pick, limits, slice, moves, grants, looks \\ 0) do
    dialect = if pick, do: Blocks.dialect(), else: Toolbox

    case Ampule.compile(source, dialect, file: "fuzz.amp", loader: &Map.fetch(modules, &1)) do
      {:error, [diagnostic]} ->
        "the script does not compile: #{diagnostic.message}"

      {:ok, program} ->
        opts = [limits: limits, context: @context] ++ entry(program, pick)
        compared(program, opts, slice, moves, grants, looks)
    end
  end

  defp entry(_program, nil), do: []

  defp entry(program, pick) do
    entries = Program.entries(program)
    [entry: Enum.at(entries, rem(pick, length(entries)))]
  end

  defp compared(program, opts, slice, moves, grants, looks \\ 0) do
    expected = expected(program, opts, moves, grants)
    seen = seen(program, [slice: slice] ++ opts, moves, grants, looks)

    case Fuzz.first_broken(rules_of_a_run(program, expected, seen)) do
      :kept -> Fuzz.first_broken(rules_of_a_second_runner(program, slice, expected))
      words -> words
    end
  catch
    {:broken, words} -> words
  end

  # What is added to a budget that is used up.
  defp grant(:budget), do: [steps: 700]
  defp grant({:quota, effect}), do: [quota: [{effect, 1}]]

  # ------------------------------------------------------------ with the functions

  # What the functions of Ampule give for the moves of the host:
  #
  #   - :ending, how the run ended, see ending/1;
  #   - :asks, how often the host was asked for an effect;
  #   - :pauses, how often a budget was used up;
  #   - :saves, for each wait at a savepoint the run that waits there, the moves
  #     with which a host goes on from there, and the grants that are left;
  #   - :parked, the run that waits when the host has no move left;
  #   - :failed, the run that failed, and nil for one that did not or that could
  #     not start;
  #   - :paused, the run at each budget that was used up;
  #   - :signals, how many events the host sent, and :taken, how many of them
  #     the run took.
  defp expected(program, opts, moves, grants) do
    counts = %{asks: 0, pauses: 0, saves: [], signals: 0, taken: 0, paused: []}
    played(Ampule.run(program, [keep_failed: true] ++ opts), moves, nil, grants, counts)
  end

  defp played({:waiting, %Request{} = request, run} = outcome, moves, held, grants, counts) do
    counts =
      if request.savepoint,
        do: %{counts | saves: [{run, replay(held, moves), grants} | counts.saves]},
        else: counts

    moved(outcome, moves, held, grants, counts)
  end

  defp played({:paused, why, run}, moves, held, grants, counts) when grants > 0 do
    counts = %{counts | pauses: counts.pauses + 1, paused: [run | counts.paused]}
    outcome = run |> Ampule.grant(grant(why)) |> Ampule.continue()
    played(outcome, moves, held, grants - 1, counts)
  end

  defp played({:paused, _why, run} = outcome, _moves, _held, 0, counts),
    do: closed(outcome, %{counts | pauses: counts.pauses + 1, paused: [run | counts.paused]})

  defp played(outcome, _moves, _held, _grants, counts), do: closed(outcome, counts)

  # An event that was held is taken at the wait, and the host is not asked.
  defp moved({:waiting, _request, run}, moves, {event, value}, grants, counts) do
    counts = %{counts | taken: counts.taken + 1}
    played(Ampule.signal(run, event, value), moves, nil, grants, counts)
  end

  defp moved({:waiting, _request, _run} = outcome, [], nil, _grants, counts),
    do: closed(outcome, %{counts | asks: counts.asks + 1})

  defp moved({:waiting, request, run}, [move | moves], nil, grants, counts) do
    counts = %{counts | asks: counts.asks + 1}

    case move do
      :answer ->
        played(Ampule.resume(run, Host.answer(request)), moves, nil, grants, counts)

      {:now, event, value} ->
        counts = %{counts | signals: counts.signals + 1, taken: counts.taken + 1}
        played(Ampule.signal(run, event, value), moves, nil, grants, counts)

      {:next, event, value} ->
        counts = %{counts | signals: counts.signals + 1}
        outcome = Ampule.resume(run, Host.answer(request))
        played(outcome, moves, {event, value}, grants, counts)
    end
  end

  # The moves of a host that takes the run up at this wait: an event that was
  # held for the wait is told there.
  defp replay(nil, moves), do: moves
  defp replay({event, value}, moves), do: [{:now, event, value} | moves]

  defp closed(outcome, counts) do
    parked =
      case outcome do
        {:waiting, _request, run} -> run
        _other -> nil
      end

    failed =
      case outcome do
        {:error, %{reason: :bad_context}, _run} -> nil
        {:error, _error, run} -> run
        _other -> nil
      end

    Map.merge(counts, %{
      ending: ending(outcome),
      saves: Enum.reverse(counts.saves),
      parked: parked,
      failed: failed,
      paused: Enum.reverse(counts.paused)
    })
  end

  # How a run ended, as the runner and the functions can both tell it.
  defp ending({:done, value, run}), do: {:done, value, run.steps}

  defp ending({:error, error, run}),
    do: {:error, error.reason, run.steps, Report.format(error.report)}

  defp ending({:paused, why, run}), do: {:paused, why, run.steps}

  defp ending({:waiting, request, run}),
    do: {:waiting, {request.id, request.effect, request.args}, run.steps}

  # ------------------------------------------------------------ with a runner

  # What a runner shows for the same moves, with the same names. :saves and
  # :parked are snapshots here, and :telemetry is what the runner told, in its
  # order.
  defp seen(program, opts, moves, grants, looks \\ 0) do
    flow = [owner: self(), moves: moves, outcome: granting(grants)]
    opts = [program: program, watchdog: 60_000, metadata: %{fuzz: self()}] ++ opts

    case Runner.start_link(Flow, flow, opts) do
      {:ok, runner} ->
        watched(runner, %{
          asks: 0,
          saves: [],
          outcomes: [],
          waiting: nil,
          parked: nil,
          failed: nil,
          paused: [],
          looks: looks,
          looked: [],
          told: []
        })

      {:error, why} ->
        throw({:broken, "the runner does not start: #{inspect(why, limit: 5)}"})
    end
  end

  # Runs in the runner, as the callback for an outcome.
  defp granting(grants) do
    fn
      {:paused, why} ->
        case Process.get(:grants_left, grants) do
          0 ->
            :stop

          left ->
            Process.put(:grants_left, left - 1)
            {:grant, grant(why)}
        end

      _ended ->
        :stop
    end
  end

  defp watched(runner, seen) do
    receive do
      # The host has answered by now, so the run is at work, waits again or is over.
      {:effect, ^runner, _request} when seen.looks > 0 ->
        looked = [Runner.snapshot(runner) | seen.looked]
        watched(runner, %{seen | asks: seen.asks + 1, looks: seen.looks - 1, looked: looked})

      {:effect, ^runner, _request} ->
        watched(runner, %{seen | asks: seen.asks + 1})

      # The host has no move left, and the run is parked.
      {:waiting, ^runner, request} ->
        parked = Runner.park(runner)
        watched(runner, %{seen | asks: seen.asks + 1, waiting: request, parked: parked})

      {:savepoint, ^runner, snapshot} ->
        watched(runner, %{seen | saves: [snapshot | seen.saves]})

      {:failed, ^runner, snapshot} ->
        watched(runner, %{seen | failed: snapshot})

      {:paused, ^runner, snapshot} ->
        watched(runner, %{seen | paused: [snapshot | seen.paused]})

      {:outcome, ^runner, outcome} ->
        watched(runner, %{seen | outcomes: [outcome | seen.outcomes]})

      {:telemetry, ^runner, [:stop], measured, meta} ->
        shown(%{seen | told: Enum.reverse([{[:stop], measured, meta} | seen.told])}, measured)

      {:telemetry, ^runner, name, measured, meta} ->
        watched(runner, %{seen | told: [{name, measured, meta} | seen.told]})
    after
      10_000 -> throw({:broken, "the runner did not say anything for ten seconds"})
    end
  end

  defp shown(seen, %{steps: steps}) do
    saves = Enum.reverse(seen.saves)

    # The run that is parked is handed over like one at a savepoint, last of all.
    {saves, parked} =
      case {seen.parked, List.last(saves)} do
        {nil, _last} -> {saves, nil}
        {{:ok, snapshot}, snapshot} -> {Enum.drop(saves, -1), snapshot}
        {other, _last} -> throw({:broken, "parking gave #{inspect(other, limit: 5)}"})
      end

    %{
      ending: ending_seen(seen.waiting, seen.outcomes, steps),
      asks: seen.asks,
      pauses: Enum.count(seen.outcomes, &match?({:paused, _why}, &1)),
      saves: saves,
      parked: parked,
      failed: seen.failed,
      paused: Enum.reverse(seen.paused),
      looked: seen.looked,
      told: seen.told
    }
  end

  # The outcomes before a wait are budgets that were used up and added to.
  defp ending_seen(%Request{} = request, _paused, steps),
    do: {:waiting, {request.id, request.effect, request.args}, steps}

  defp ending_seen(nil, [{:done, value} | _before], steps), do: {:done, value, steps}

  defp ending_seen(nil, [{:error, error} | _before], steps),
    do: {:error, error.reason, steps, Report.format(error.report)}

  defp ending_seen(nil, [{:paused, why} | _before], steps), do: {:paused, why, steps}
  defp ending_seen(_waiting, _outcomes, steps), do: {:nothing, steps}

  # ------------------------------------------------------------ the two, side by side

  defp rules_of_a_run(program, expected, seen) do
    [
      {fn ->
         "the runner ended with #{brief(seen.ending)}, and the functions with " <>
           brief(expected.ending)
       end, fn -> seen.ending != expected.ending end},
      {fn ->
         "the runner asked its host #{seen.asks} times, and the functions were asked " <>
           "#{expected.asks} times"
       end, fn -> seen.asks != expected.asks end},
      {fn ->
         "the runner said #{seen.pauses} times that a budget was used up, and the functions " <>
           "#{expected.pauses} times"
       end, fn -> seen.pauses != expected.pauses end},
      {fn ->
         "the runner handed over #{length(seen.saves)} runs at savepoints, and the functions " <>
           "came to #{length(expected.saves)}"
       end, fn -> length(seen.saves) != length(expected.saves) end},
      {"a run that the runner handed over at a savepoint is not the run of the functions there",
       fn ->
         not Enum.all?(Enum.zip(seen.saves, expected.saves), fn {snapshot, {run, _moves, _grants}} ->
           stored?(program, snapshot, run)
         end)
       end},
      {"the run that the runner parked is not the run of the functions where the host has no move",
       fn -> not parked?(program, expected.parked, seen.parked) end},
      {"the run that the runner handed over when it failed is not the run that the functions keep",
       fn -> not failed?(program, expected.failed, seen.failed) end},
      {"a run that the runner handed over at a budget is not the run of the functions there",
       fn -> not paused?(program, expected.paused, seen.paused) end},
      {fn -> "somebody who asked for the run got #{inspect(seen.looked, limit: 5)}" end,
       fn -> not Enum.all?(seen.looked, &looked?(program, &1)) end},
      {fn ->
         "the telemetry tells of #{inspect(kept(seen.told))}, and the functions of " <>
           inspect(kept_by(expected))
       end, fn -> kept(seen.told) != kept_by(expected) end},
      {fn -> "the telemetry of the runner is not in order: #{names(seen.told)}" end,
       fn -> not in_order?(seen.told) end},
      {fn -> "the telemetry says that the runner ended with #{brief(stop(seen.told))}" end,
       fn -> stop(seen.told) != stopped(expected.ending) end},
      {fn -> "the telemetry tells of #{count(seen.told, [:effect, :start])} effects" end,
       fn -> count(seen.told, [:effect, :start]) != expected.asks end},
      {fn -> "the telemetry tells of #{count(seen.told, [:savepoint])} snapshots" end,
       fn ->
         count(seen.told, [:savepoint]) !=
           length(expected.saves) + if(expected.parked, do: 1, else: 0)
       end},
      {fn -> "the telemetry tells of #{count(seen.told, [:event])} events" end,
       fn -> count(seen.told, [:event]) != expected.signals end},
      {fn -> "the telemetry tells of #{taken(seen.told)} events that the run took" end,
       fn -> taken(seen.told) != expected.taken end}
    ]
  end

  defp parked?(_program, nil, nil), do: true

  defp parked?(program, run, snapshot) when is_binary(snapshot) and run != nil,
    do: stored?(program, snapshot, run)

  defp parked?(_program, _run, _snapshot), do: false

  # A run that failed is the same after any slices, for the functions and in a runner.
  defp failed?(_program, nil, snapshot), do: snapshot == nil

  defp failed?(program, run, snapshot) do
    case Ampule.dump(run) do
      {:ok, _expected} -> is_binary(snapshot) and Ampule.load(snapshot, program) == {:ok, run}
      {:error, %{reason: :state_too_large}} -> snapshot == nil
    end
  end

  # The runs that can be stored are handed over, in their order, and go on alike.
  defp paused?(program, runs, snapshots) do
    runs = Enum.filter(runs, &match?({:ok, _snapshot}, Ampule.dump(&1)))

    length(runs) == length(snapshots) and
      Enum.all?(Enum.zip(runs, snapshots), fn {run, snapshot} ->
        case Ampule.load(snapshot, program) do
          {:ok, %Run{status: :paused, keep_failed: false} = stored} ->
            Ampule.where(stored) == Ampule.where(run) and
              Ampule.details(stored) == Ampule.details(run) and
              {stored.steps, stored.effects, stored.quotas} ==
                {run.steps, run.effects, run.quotas} and
              further(stored) == further(run)

          _other ->
            false
        end
      end)
  end

  defp further(run),
    do: run |> Ampule.grant(steps: 300) |> Ampule.continue() |> summary()

  # Whoever asks can come at any moment, also when the run is over.
  defp looked?(program, {:ok, snapshot}) do
    case Ampule.load(snapshot, program) do
      {:ok, %Run{status: status} = run} when status in [:waiting, :paused] ->
        match?({:ok, _details}, Ampule.details(run))

      _other ->
        false
    end
  end

  defp looked?(_program, {:error, why}), do: why in [:too_large, :ended, :not_running]

  defp kept(told), do: for({[:kept], _measured, meta} <- told, do: {meta.status, meta.result})

  defp kept_by(expected) do
    failed = if expected.failed, do: [expected.failed], else: []

    for run <- expected.paused ++ failed do
      case Ampule.dump(run) do
        {:ok, _snapshot} -> {run.status, :ok}
        {:error, %{reason: :state_too_large}} -> {run.status, :too_large}
      end
    end
  end

  # Whether the snapshot is this run, which waits. A run that came to its wait
  # in many small calls differs from one that came there in one call in what it
  # owes to its next small call, and in nothing that a host or a script can see:
  # the two wait at the same place for the same request, after the same steps
  # and with the same budgets left, and go on from there to the same end.
  defp stored?(program, snapshot, %Run{status: :waiting} = run) do
    case Ampule.load(snapshot, program) do
      {:ok, %Run{status: :waiting} = stored} ->
        waiting(stored) == waiting(run) and
          summary(answered(stored)) == summary(answered(run))

      _other ->
        false
    end
  end

  defp waiting(run) do
    {summary({:waiting, run.request, run}), run.effects, run.quotas, run.limits}
  end

  defp answered(run), do: Ampule.resume(run, Host.answer(run.request))

  # One start, then every effect from its start to its stop, then one stop.
  defp in_order?([{[:start], _measured, _meta} | rest]), do: in_order?(rest, nil)
  defp in_order?(_told), do: false

  defp in_order?([{[:stop], _measured, _meta}], nil), do: true

  defp in_order?([{[:effect, :start], _measured, %{id: id}} | rest], nil),
    do: in_order?(rest, id)

  defp in_order?([{[:effect, :stop], _measured, %{id: id}} | rest], id), do: in_order?(rest, nil)

  # No request is open when a run has failed or is paused.
  defp in_order?([{[:kept], _measured, _meta} | rest], nil), do: in_order?(rest, nil)

  defp in_order?([{name, _measured, _meta} | rest], open) when name in [[:savepoint], [:event]],
    do: in_order?(rest, open)

  defp in_order?(_told, _open), do: false

  defp stop(told) do
    case List.last(told) do
      {[:stop], _measured, %{outcome: outcome, reason: reason}} -> {outcome, reason}
      _other -> :nothing
    end
  end

  defp stopped({:done, _value, _steps}), do: {:done, nil}
  defp stopped({:error, reason, _steps, _report}), do: {:error, reason}
  defp stopped({:paused, why, _steps}), do: {:paused, why}
  defp stopped({:waiting, _request, _steps}), do: {:parked, nil}

  defp count(told, name), do: Enum.count(told, &(elem(&1, 0) == name))

  defp taken(told),
    do: Enum.count(told, &match?({[:event], _measured, %{taken: true}}, &1))

  defp names(told), do: told |> Enum.map(&elem(&1, 0)) |> inspect(limit: 60)

  # A second runner takes the run up from one of the savepoints, with the moves
  # and the grants that were left there.
  defp rules_of_a_second_runner(_program, _slice, %{saves: []}), do: []

  defp rules_of_a_second_runner(program, slice, %{saves: saves} = expected) do
    {run, moves, grants} = Enum.at(saves, rem(slice, length(saves)))
    {:ok, snapshot} = Ampule.dump(run)
    again = seen(program, [slice: slice, snapshot: snapshot], moves, grants)

    [
      {fn ->
         "a runner that took the run up from a savepoint ended with #{brief(again.ending)}, " <>
           "and the run that went on with #{brief(expected.ending)}"
       end, fn -> again.ending != expected.ending end},
      {"the telemetry of the second runner does not say that it started with a snapshot",
       fn -> not match?([{[:start], _measured, %{snapshot: true}} | _rest], again.told) end},
      {fn -> "the telemetry of the second runner is not in order: #{names(again.told)}" end,
       fn -> not in_order?(again.told) end}
    ]
  end

  defp brief(ending), do: inspect(ending, printable_limit: 300, limit: 20)

  # ------------------------------------------------------------ the rules themselves

  @script ~S"""
  def count(0, total), do: total
  def count(n, total), do: count(n - 1, total + n)

  checkpoint()
  first = ask("more?")
  notify("ada", first)
  {first, ask("and now?"), count(30, 0)}

  on :poke, what do
    [what, ask("poked?")]
  end

  on :tick, seconds do
    seconds + nil
  end
  """

  # More mails than the quota of a run.
  @mails """
  def mail(0, sent), do: sent
  def mail(n, sent), do: mail(n - 1, [notify("ada", "hello") | sent])
  mail(5, [])
  """

  test "the rules notice what breaks them" do
    {:ok, program} = Ampule.compile(@script, Toolbox, file: "fuzz.amp")
    opts = [limits: [], context: @context]
    moves = [:answer, {:next, :poke, 7}, :answer]

    expected = expected(program, opts, moves, 0)
    assert expected.ending == {:done, [7, "re: poked?"], elem(expected.ending, 2)}
    assert %{asks: 3, pauses: 0, signals: 1, taken: 1, parked: nil} = expected
    assert [{%Run{status: :waiting}, ^moves, 0}] = expected.saves

    seen = seen(program, [slice: 7] ++ opts, moves, 0)
    assert seen.ending == expected.ending
    assert [snapshot] = seen.saves

    assert names(seen.told) ==
             inspect([
               [:start],
               [:savepoint],
               [:effect, :start],
               [:effect, :stop],
               [:effect, :start],
               [:effect, :stop],
               [:event],
               [:effect, :start],
               [:effect, :stop],
               [:stop]
             ])

    broken = fn expected, seen -> Fuzz.first_broken(rules_of_a_run(program, expected, seen)) end
    assert broken.(expected, seen) == :kept
    assert Fuzz.first_broken(rules_of_a_second_runner(program, 7, expected)) == :kept
    assert compared(program, opts, 7, moves, 0) == :kept
    assert rules({@script, %{}}, nil, [], 7, moves, 0) == :kept

    assert broken.(expected, %{seen | ending: {:done, 1, 5}}) =~
             "the runner ended with {:done, 1, 5}"

    assert broken.(%{expected | ending: {:paused, :budget, 9}}, seen) =~ "and the functions with"
    assert broken.(expected, %{seen | asks: 4}) =~ "asked its host 4 times"
    assert broken.(expected, %{seen | pauses: 1}) =~ "said 1 times that a budget was used up"
    assert broken.(expected, %{seen | saves: []}) =~ "handed over 0 runs at savepoints"

    # The run of another wait, where the first one is expected.
    {:waiting, _request, later} = Ampule.resume(elem(hd(expected.saves), 0), nil)
    {:ok, other} = Ampule.dump(later)
    assert broken.(expected, %{seen | saves: [other]}) =~ "is not the run of the functions there"
    assert broken.(expected, %{seen | parked: snapshot}) =~ "the run that the runner parked"
    assert broken.(%{expected | parked: later}, seen) =~ "the run that the runner parked"

    assert broken.(expected, %{seen | told: tl(seen.told)}) =~ "is not in order: [[:savepoint]"
    assert broken.(expected, %{seen | told: Enum.drop(seen.told, -1)}) =~ "is not in order"
    without_a_stop = List.delete_at(seen.told, 3)
    assert broken.(expected, %{seen | told: without_a_stop}) =~ "is not in order"

    retold = fn name, change ->
      Enum.map(seen.told, fn
        {^name, measured, meta} -> {name, measured, change.(meta)}
        other -> other
      end)
    end

    failed = retold.([:stop], &%{&1 | outcome: :error, reason: :not_a_number})
    assert broken.(expected, %{seen | told: failed}) =~ "ended with {:error, :not_a_number}"
    untaken = retold.([:event], &%{&1 | taken: false})
    assert broken.(expected, %{seen | told: untaken}) =~ "tells of 0 events that the run took"
    assert broken.(%{expected | signals: 2}, seen) =~ "tells of 1 events"
    assert broken.(%{expected | asks: 2}, %{seen | asks: 2}) =~ "tells of 3 effects"

    unsaved = Enum.reject(seen.told, &(elem(&1, 0) == [:savepoint]))
    assert broken.(expected, %{seen | told: unsaved}) =~ "tells of 0 snapshots"

    elsewhere = %{expected | ending: {:done, 0, 0}}

    assert Fuzz.first_broken(rules_of_a_second_runner(program, 7, elsewhere)) =~
             "a runner that took the run up from a savepoint ended with {:done, [7, \"re: poked?\"]"

    # A run that fails, one that uses up its budget, and one that somebody asks for.
    moves = [{:now, :tick, 3}]
    failing = expected(program, opts, moves, 0)
    assert %Run{status: :failed} = failing.failed
    seen_failing = seen(program, [slice: 7] ++ opts, moves, 0, 3)
    assert is_binary(seen_failing.failed)
    assert broken.(failing, seen_failing) == :kept
    keeps = "handed over when it failed is not the run that the functions keep"
    assert broken.(failing, %{seen_failing | failed: nil}) =~ keeps
    assert broken.(failing, %{seen_failing | failed: snapshot}) =~ keeps
    assert broken.(%{failing | failed: nil}, seen_failing) =~ keeps

    assert broken.(failing, %{seen_failing | looked: [{:ok, "no run"}]}) =~
             "asked for the run got"

    refused = [{:ok, seen_failing.failed}]
    assert broken.(failing, %{seen_failing | looked: refused}) =~ "asked for the run got"

    unkept = Enum.reject(seen_failing.told, &(elem(&1, 0) == [:kept]))
    assert broken.(failing, %{seen_failing | told: unkept}) =~ "tells of [], and the functions of"

    {:ok, mails} = Ampule.compile(@mails, Toolbox)
    moves = List.duplicate(:answer, 5)
    pausing = expected(mails, opts, moves, 1)
    assert [first, _second] = pausing.paused
    seen_pausing = seen(mails, [slice: 7] ++ opts, moves, 1, 3)
    broken = fn expected, seen -> Fuzz.first_broken(rules_of_a_run(mails, expected, seen)) end
    assert broken.(pausing, seen_pausing) == :kept
    at_a_budget = "handed over at a budget is not the run of the functions there"
    assert broken.(pausing, %{seen_pausing | paused: []}) =~ at_a_budget
    turned = Enum.reverse(seen_pausing.paused)
    assert broken.(pausing, %{seen_pausing | paused: turned}) =~ at_a_budget
    {:ok, granted} = first |> Ampule.grant(quota: [notify: 9]) |> Ampule.dump()
    changed = [granted, List.last(seen_pausing.paused)]
    assert broken.(pausing, %{seen_pausing | paused: changed}) =~ at_a_budget

    # The scripts of the generators compile, and one that does not is noticed.
    assert rules({"1 +", %{}}, nil, [], 7, moves, 0) =~ "the script does not compile"
  end

  test "the moves of the host come to every kind of end" do
    {:ok, program} = Ampule.compile(@script, Toolbox, file: "fuzz.amp")
    opts = [limits: [], context: @context]

    # No move is left at the second wait: the run is parked there.
    assert %{ending: {:waiting, {2, :ask, ["more?"]}, _steps}, asks: 2, parked: %Run{}} =
             expected(program, opts, [:answer], 0)

    assert compared(program, opts, 3, [:answer], 0) == :kept
    assert compared(program, opts, 3, [], 0) == :kept

    # An event in place of an answer, with a value that the event takes and with
    # one that it does not, and an event that is held and never taken.
    assert %{ending: {:error, :not_numbers, _steps, _report}, signals: 1, taken: 1} =
             expected(program, opts, [{:now, :tick, 3}], 0)

    assert %{ending: {:error, :bad_event, _steps, _report}} =
             expected(program, opts, [:answer, {:now, :tick, 30}], 0)

    last = [:answer, :answer, :answer, {:next, :poke, 1}]

    assert %{ending: {:done, _value, _steps}, signals: 1, taken: 0} =
             expected(program, opts, last, 0)

    for moves <- [[{:now, :tick, 3}], [:answer, {:now, :tick, 30}], [{:now, :stop, nil}], last] do
      assert compared(program, opts, 5, moves, 0) == :kept
    end

    # A budget of steps and one of requests, with grants and without.
    few = [limits: [run_steps: 150], context: @context]
    answers = List.duplicate(:answer, 4)
    assert %{ending: {:paused, :budget, _steps}, pauses: 1} = expected(program, few, answers, 0)
    assert %{ending: {:done, _value, _steps}, pauses: 1} = expected(program, few, answers, 2)

    {:ok, mails} = Ampule.compile(@mails, Toolbox)
    answers = List.duplicate(:answer, 5)

    assert %{ending: {:paused, {:quota, :notify}, _steps}, pauses: 2, asks: 4} =
             expected(mails, opts, answers, 1)

    assert %{ending: {:done, [:ok, :ok, :ok, :ok, :ok], _steps}, pauses: 2, asks: 5} =
             expected(mails, opts, answers, 2)

    for grants <- 0..2 do
      assert compared(program, few, 4, List.duplicate(:answer, 4), grants) == :kept
      assert compared(mails, opts, 4, answers, grants) == :kept
    end

    # A budget that is added to, and then a wait that the host has no move for.
    assert %{ending: {:waiting, {4, :notify, _args}, _steps}, pauses: 1, asks: 4} =
             expected(mails, opts, [:answer, :answer, :answer], 1)

    assert compared(mails, opts, 33, [:answer, :answer, :answer], 1) == :kept

    # A block, and a script with a module.
    blocks = "main do\n  checkpoint()\n  ask(\"a\")\nend\n\nstep 2 do\n  pick(1, 3)\nend\n"

    for pick <- 0..1 do
      assert rules({blocks, %{}}, pick, [], 9, [:answer, {:next, :stop, nil}], 1) == :kept
    end

    module = %{"Alpha" => "defmodule Alpha do\n  def asked(t), do: ask(t)\nend\n"}
    script = "import Alpha\ncheckpoint()\nasked(\"a\") <> asked(\"b\")"
    assert rules({script, module}, nil, [], 2, [:answer, :answer, :answer], 0) == :kept
    assert rules({script, %{}}, nil, [], 2, [], 0) =~ "module Alpha is not available"
  end
end
