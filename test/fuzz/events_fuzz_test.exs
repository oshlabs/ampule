defmodule Ampule.EventsFuzzTest do
  @moduledoc false
  # Random scripts with handlers, and random scripts that are made of blocks,
  # run under random limits. One script in two has its functions in script
  # modules, so that a run waits and is taken over inside a module as well.
  # A list of random moves says what the host does at
  # each wait of a run: it answers, or it sends an event, with a value that the
  # event takes or with one that it does not. Whatever the script and the host
  # do, the rules for events hold:
  #
  #   - signal/4 gives one of the outcomes and never raises, hangs or outgrows
  #     the memory that the limits allow;
  #   - a value that the event does not take ends the run with :bad_event at
  #     the place where it waits, and a value that it takes never does;
  #   - an event that the script has no handler for ends the run with nil;
  #   - the same event to the same run gives the same, step for step, and so
  #     it does after the run was written out and read back;
  #   - a handler that runs in many small calls ends where one call ends,
  #     after the same steps;
  #   - a run inside a handler says where it waited when the event came, and a
  #     run outside of one does not;
  #   - what a run does is the doing of the handler that took it over last,
  #     and of nothing that it was doing before: the calls of its report start
  #     at that handler;
  #   - a run that waits inside a handler is written out and read back as the
  #     same run;
  #   - the steps of a run never go down, and never far over its budget.
  #
  # For a script of blocks, a run is started at one of its blocks, and has to
  # keep the same rules. The place of a run that has not done anything is the
  # block, by its name and key.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script, only: [summary: 1, go_on: 4, in_slices: 3]

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Symbol
  alias Ampule.Test.Blocks
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  # What the host does at the waits of a run, one after the other.
  defp moves do
    list_of(frequency([{2, constant(:answer)}, {3, Generators.event()}]),
      min_length: 1,
      max_length: 8
    )
  end

  for seed <- Fuzz.seeds() do
    property "an event at a wait of a script keeps the rules (seed #{seed})" do
      check all script <- Generators.built(:script),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                moves <- moves(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome =
          Fuzz.guarded(fn -> rules(script, limits, slices, moves) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, calls of #{inspect(slices)} steps and the moves " <>
                 "#{inspect(moves, limit: 40, printable_limit: 100)}, this script:\n\n" <>
                 shown(script)
      end
    end

    property "a run that starts at a block keeps the rules (seed #{seed})" do
      check all script <- Generators.built(:blocks),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                moves <- moves(),
                pick <- integer(0..3),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome =
          Fuzz.guarded(fn -> rules_of_blocks(script, pick, limits, slices, moves) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, calls of #{inspect(slices)} steps, block " <>
                 "#{pick} and the moves #{inspect(moves, limit: 40, printable_limit: 100)}, " <>
                 "this script:\n\n" <> shown(script)
      end
    end
  end

  # A script and the modules that it is built from, as text.
  defp shown({source, modules}),
    do: Enum.join([source | modules |> Enum.sort() |> Enum.map(&elem(&1, 1))], "\n")

  # ------------------------------------------------------------ the rules

  # Runs in the guarded process. Gives :kept, or a short text that says which
  # rule was broken. It never gives a run: a run can hold a value that is huge
  # when it is copied to the test process.
  defp rules({source, modules}, limits, slices, moves) do
    case Ampule.compile(source, Toolbox, file: "fuzz.amp", loader: &Map.fetch(modules, &1)) do
      {:error, [diagnostic]} -> "the script does not compile: #{diagnostic.message}"
      {:ok, program} -> played(program, [limits: limits, context: @context], slices, moves)
    end
  end

  defp rules_of_blocks({source, modules}, pick, limits, slices, moves) do
    dialect = Blocks.dialect()

    case Ampule.compile(source, dialect, file: "fuzz.amp", loader: &Map.fetch(modules, &1)) do
      {:error, [diagnostic]} ->
        "the script does not compile: #{diagnostic.message}"

      {:ok, program} ->
        entries = Program.entries(program)
        entry = Enum.at(entries, rem(pick, length(entries)))
        opts = [entry: entry, limits: limits, context: @context]

        Fuzz.first_broken([
          {"the stored program came back as another program",
           fn -> Program.load(Program.dump(program), dialect) != {:ok, program} end},
          {fn -> "at #{inspect(entry)}: #{rules_of_a_block(program, entry, opts, slices)}" end,
           fn -> rules_of_a_block(program, entry, opts, slices) != :kept end},
          {fn -> "at #{inspect(entry)}: #{played(program, opts, slices, moves)}" end,
           fn -> played(program, opts, slices, moves) != :kept end}
        ])
    end
  end

  defp rules_of_a_block(program, entry, opts, slices) do
    whole = Host.drive(Ampule.run(program, opts))
    pieces = in_slices(program, slices, [answer: &Host.answer/1] ++ opts)
    {:paused, :slice, first} = Ampule.run(program, [steps: 1] ++ opts)

    Fuzz.first_broken([
      {"the outcome is none of the outcomes", fn -> not outcome?(whole) end},
      {fn -> "small calls end elsewhere: #{brief(whole)} and #{brief(pieces)}" end,
       fn -> summary(whole) != summary(pieces) end},
      {fn -> "a run that has done nothing stands in #{Ampule.where(first).at.in}" end,
       fn -> Ampule.where(first).at.in != label(entry) end},
      {"a run that has done nothing says where it waited",
       fn -> Ampule.where(first).waiting != nil end}
    ])
  end

  # A block as a report names it. The atoms that a script of the generators
  # writes are atoms of the generators.
  defp label({name, %Symbol{name: key}}),
    do: "#{name} #{inspect(String.to_existing_atom(key))}"

  defp label({name, key}), do: "#{name} #{inspect(key)}"
  defp label(name), do: Atom.to_string(name)

  # Lets the host make its moves. Gives :kept, or the rule that was broken.
  defp played(program, opts, slices, moves) do
    state = %{
      slices: slices,
      handling: false,
      root: if(opts[:entry], do: label(opts[:entry]), else: "the main flow"),
      allowed: allowed_steps(Limits.merge(program.dialect.limits, opts[:limits]))
    }

    play(Ampule.run(program, opts), moves, state)
  catch
    {:broken, words} -> words
  end

  defp play({:waiting, request, run}, [:answer | moves], state),
    do: play(Ampule.resume(run, Host.answer(request)), moves, state)

  defp play({:waiting, _request, run}, [{event, value} | moves], state) do
    outcome = Ampule.signal(run, event, value)

    case Fuzz.first_broken(rules_of_an_event(run, event, value, outcome, state)) do
      :kept ->
        play(outcome, moves, taken_over(state, takes_over?(run, event, value), event))

      words ->
        throw({:broken, "after #{inspect(event)}: #{words}"})
    end
  end

  defp play(outcome, _moves, state), do: Fuzz.first_broken(rules_of_an_end(outcome, state))

  # From here on the run is what the handler of the event does.
  defp taken_over(state, true, event),
    do: %{state | handling: true, root: "the handler on #{inspect(event)}"}

  defp taken_over(state, false, _event), do: state

  defp rules_of_an_end(outcome, state) do
    [
      {"the outcome is none of the outcomes", fn -> not outcome?(outcome) end},
      {fn -> "#{elem(outcome, 2).steps} steps were taken, far over the budget" end,
       fn -> elem(outcome, 2).steps > state.allowed end},
      {"a run says where it waited when an event came, and no handler took it over",
       fn -> not state.handling and waited?(outcome) end},
      {"a run inside a handler does not say where it waited when the event came",
       fn ->
         state.handling and not match?({:done, _value, _run}, outcome) and not waited?(outcome)
       end},
      {fn -> "the calls of the run start at #{root(outcome)}, and not at #{state.root}" end,
       fn -> root(outcome) not in [nil, state.root] end}
    ]
  end

  # What the calls of a run start at: the main flow, a block or a handler. A
  # run that has ended does not say, and neither does a report that leaves
  # calls out.
  defp root({:done, _value, _run}), do: nil
  defp root({:error, error, _run}), do: root_of(error.report)
  defp root({_kind, _what, run}), do: root_of(Ampule.where(run))

  defp root_of(%Report{more_calls: 0, stack: [], at: %{in: place}}), do: place
  defp root_of(%Report{more_calls: 0, stack: stack}), do: List.last(stack).in
  defp root_of(_report), do: nil

  defp rules_of_an_event(run, event, value, outcome, state) do
    takes? = takes?(run, event, value)
    handled? = Atom.to_string(event) in run.program.needs.events

    [
      {"the outcome is none of the outcomes", fn -> not outcome?(outcome) end},
      {"a value that the event does not take did not end the run with :bad_event where it waits",
       fn -> not takes? and not bad_event_at?(outcome, run) end},
      {"a value that the event takes ended the run with :bad_event",
       fn -> takes? and match?({:error, %{reason: :bad_event}, _run}, outcome) end},
      {"an event without a handler did not end the run with nil",
       fn ->
         takes? and not handled? and not match?({:done, nil, %Run{status: :done}}, outcome)
       end},
      {"the run has fewer steps than before the event",
       fn -> elem(outcome, 2).steps < run.steps end},
      {"the same event to the same run gave another end",
       fn -> summary(Ampule.signal(run, event, value)) != summary(outcome) end},
      {fn ->
         "small calls end elsewhere: #{brief(outcome)} and " <>
           brief(sliced(run, event, value, state.slices))
       end, fn -> summary(sliced(run, event, value, state.slices)) != summary(outcome) end},
      {"the run took the event in another way after it was written out and read back",
       fn -> not same_when_stored?(run, event, value, outcome) end},
      {"the run inside the handler did not come back as it was written out",
       fn -> not comes_back?(outcome) end},
      {fn -> "the calls of the run start at #{root(outcome)} after the event" end,
       fn ->
         takes? and handled? and root(outcome) not in [nil, "the handler on #{inspect(event)}"]
       end}
    ]
  end

  # Whether the event takes the value, by the declarations of the toolbox. For
  # a poke, which takes anything, that is what the door lets in. A host can
  # write nil as the atom of that name, which the door reads as nil.
  defp takes?(_run, :tick, value), do: is_integer(value) and value in 0..9
  defp takes?(_run, :stop, value), do: value in [nil, %Symbol{name: "nil"}]

  defp takes?(run, :poke, value) do
    names = Dialect.shared(run.program.dialect)
    match?({:ok, _admitted, _parts}, Door.admit(value, names, run.limits))
  end

  defp takes_over?(run, event, value),
    do: takes?(run, event, value) and Atom.to_string(event) in run.program.needs.events

  defp bad_event_at?({:error, %{reason: :bad_event} = error, %Run{status: :failed}}, run),
    do: error.report.at == Ampule.where(run).at

  defp bad_event_at?(_outcome, _run), do: false

  # The event in calls of few steps, up to the next wait.
  defp sliced(run, event, value, [first | rest] = slices),
    do: go_on(Ampule.signal(run, event, value, steps: first), rest, slices, nil)

  defp same_when_stored?(run, event, value, outcome) do
    with {:ok, snapshot} <- Ampule.dump(run),
         {:ok, loaded} <- Ampule.load(snapshot, run.program) do
      summary(Ampule.signal(loaded, event, value)) == summary(outcome)
    else
      _error -> false
    end
  end

  defp comes_back?({:waiting, _request, run}) do
    case Ampule.dump(run) do
      {:ok, snapshot} -> Ampule.load(snapshot, run.program) == {:ok, run}
      {:error, _error} -> false
    end
  end

  defp comes_back?({:paused, _why, run}) do
    case Ampule.dump(run) do
      {:ok, snapshot} -> Ampule.load(snapshot, run.program) == {:ok, run}
      # A run that is paused can hold more than can be written out.
      {:error, %Ampule.Error{reason: :state_too_large}} -> true
    end
  end

  defp comes_back?(_ended), do: true

  # Whether the report of a run names the place where it waited when an event
  # came.
  defp waited?({:error, error, _run}), do: error.report.waiting != nil
  defp waited?({_kind, _what, run}), do: Ampule.where(run).waiting != nil

  defp outcome?({:done, _value, %Run{status: :done}}), do: true
  defp outcome?({:waiting, %Request{}, %Run{status: :waiting}}), do: true
  defp outcome?({:paused, :slice, %Run{status: :paused}}), do: true
  defp outcome?({:paused, :budget, %Run{status: :paused}}), do: true
  defp outcome?({:paused, {:quota, :notify}, %Run{status: :paused}}), do: true

  defp outcome?(
         {:error, %Ampule.Error{reason: reason, report: %Report{}}, %Run{status: :failed}}
       ),
       do: reason != :internal

  defp outcome?(_other), do: false

  # As for the machine: one operation can cost more than what is left of the
  # budget. An event costs what its value has in parts, up to the limit.
  defp allowed_steps(limits) do
    limits.run_steps + limits.compare_parts + div(limits.value_bytes, 4) +
      6 * limits.value_parts + 50 + 1_000 + limits.compare_parts + limits.source_bytes
  end

  defp brief(outcome), do: outcome |> summary() |> inspect(printable_limit: 300, limit: 20)

  # ------------------------------------------------------------ the rules themselves

  @script ~S"""
  def count(0, total), do: total
  def count(n, total), do: count(n - 1, total + n)

  i = count(pick(1, 9), 0)
  ask("more?")

  on :poke, what do
    [what, ask("poked?"), count(20, 0)]
  end

  on :tick, seconds do
    seconds + nil
  end
  """

  test "the rules notice what breaks them" do
    {:ok, program} = Ampule.compile(@script, Toolbox, file: "fuzz.amp")
    opts = [limits: [], context: @context]
    {:waiting, _request, run} = Ampule.run(program, opts)
    state = %{slices: [3, 50], handling: false, root: "the main flow", allowed: 2_000_000}

    broken = fn event, value, outcome ->
      Fuzz.first_broken(rules_of_an_event(run, event, value, outcome, state))
    end

    named_nil = %Symbol{name: "nil"}

    for {event, value} <-
          [poke: 1, poke: self(), tick: 3, tick: 11, stop: nil, stop: 1] ++
            [stop: named_nil, tick: named_nil, poke: named_nil] do
      assert broken.(event, value, Ampule.signal(run, event, value)) == :kept
    end

    assert takes?(run, :poke, [1, :gold]) and not takes?(run, :poke, self())
    assert takes?(run, :tick, 9) and not takes?(run, :tick, 10) and not takes?(run, :tick, "9")
    assert takes?(run, :stop, nil) and not takes?(run, :stop, :now)
    assert takes?(run, :stop, named_nil) and not takes?(run, :stop, %Symbol{name: "now"})
    assert not takes?(run, :tick, named_nil) and takes?(run, :poke, named_nil)
    assert takes_over?(run, :poke, 1) and not takes_over?(run, :stop, nil)

    poked = Ampule.signal(run, :poke, 1)
    stopped = Ampule.signal(run, :stop, nil)
    refused = Ampule.signal(run, :tick, 11)

    assert broken.(:poke, self(), poked) =~ "did not end the run with :bad_event"
    assert broken.(:poke, 1, refused) =~ "ended the run with :bad_event"
    assert broken.(:stop, nil, poked) =~ "did not end the run with nil"
    assert broken.(:poke, 2, poked) =~ "gave another end"
    assert broken.(:poke, 1, {:done, 1, run}) =~ "none of the outcomes"

    {:waiting, request, handling} = poked
    earlier = %{handling | steps: 0}
    assert broken.(:poke, 1, {:waiting, request, earlier}) =~ "fewer steps"

    # A run that was answered is not the run that took the event.
    {:waiting, _request, answered} = Ampule.resume(run, 5)
    assert bad_event_at?(refused, run)
    refute bad_event_at?(refused, handling)
    refute bad_event_at?(poked, run)
    assert same_when_stored?(run, :poke, 1, poked)
    refute same_when_stored?(answered, :poke, 1, stopped)
    assert comes_back?(poked) and comes_back?(stopped)
    assert summary(sliced(run, :poke, 1, [3, 50])) == summary(poked)

    handling_state = %{state | handling: true, root: "the handler on :poke"}
    assert taken_over(state, true, :poke) == handling_state
    assert taken_over(state, false, :poke) == state
    assert Fuzz.first_broken(rules_of_an_end(poked, handling_state)) == :kept
    assert Fuzz.first_broken(rules_of_an_end(poked, state)) =~ "no handler took it over"

    assert Fuzz.first_broken(rules_of_an_end(poked, %{handling_state | root: "the main flow"})) ==
             "the calls of the run start at the handler on :poke, and not at the main flow"

    assert root(poked) == "the handler on :poke"
    assert root({:waiting, request, run}) == "the main flow"
    assert root(stopped) == nil
    assert root(Ampule.signal(run, :tick, 3)) == "the handler on :tick"

    assert Fuzz.first_broken(rules_of_an_end({:waiting, request, run}, handling_state)) =~
             "does not say where it waited"

    assert Fuzz.first_broken(rules_of_an_end(poked, %{handling_state | allowed: 3})) =~
             "far over the budget"

    assert waited?(poked) and not waited?({:waiting, request, run})
    assert waited?(Ampule.signal(run, :tick, 3)) and not waited?(refused)

    moves = [:answer, {:poke, [1]}, {:tick, 5}, :answer]
    assert played(program, opts, [3, 50], moves) == :kept
    assert rules({@script, %{}}, [], [3, 50], moves) == :kept

    # The same script with its function in a module, which waits in there.
    functions = "def twice(n), do: n * 2\ndef asked(t), do: ask(t)\n"
    module = %{"Alpha" => "defmodule Alpha do\n" <> functions <> "end\n"}
    script = "import Alpha\n" <> String.replace(@script, "ask(", "asked(")

    assert rules(
             {functions <> String.replace(@script, "ask(", "asked("), %{}},
             [],
             [3, 50],
             moves
           ) == :kept

    assert rules({script, module}, [], [3, 50], moves) == :kept

    # The scripts of the generators compile, and one that does not is noticed.
    assert rules({"1 +", %{}}, [], [3], moves) =~ "the script does not compile"

    assert rules({script, %{}}, [], [3], moves) ==
             "the script does not compile: module Alpha is not available"
  end

  test "the rules for blocks notice what breaks them" do
    source = ~S"""
    def count(0, total), do: total
    def count(n, total), do: count(n - 1, total + n)

    main do
      count(pick(1, 9), 0)
    end

    route "é→" do
      ask("where?")
    end

    mode :"two words" do
      1 + nil
    end

    on :stop do
      :stopped
    end
    """

    {:ok, program} = Ampule.compile(source, Blocks.dialect(), file: "fuzz.amp")
    moves = [:answer, {:stop, nil}]

    for {entry, pick} <- Enum.with_index(Program.entries(program)) do
      opts = [entry: entry, limits: [], context: @context]
      assert rules_of_a_block(program, entry, opts, [3, 50]) == :kept
      assert rules_of_blocks({source, %{}}, pick, [], [3, 50], moves) == :kept
    end

    assert Enum.map(Program.entries(program), &label/1) ==
             ["main", ~S|route "é→"|, ~S|mode :"two words"|]

    opts = [entry: :main, limits: [], context: @context]
    assert rules_of_a_block(program, {:route, "é→"}, opts, [3, 50]) =~ "stands in main"
    assert rules_of_blocks({"1 +", %{}}, 0, [], [3], moves) =~ "the script does not compile"
  end
end
