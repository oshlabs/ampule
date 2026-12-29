defmodule Ampule.RunnerTest.Tools do
  @moduledoc false
  # A dialect for the tests of the runner: commands that keep a worker busy, that
  # never return and that take memory, and a few effects and events.
  use Ampule.Dialect, limits: [run_steps: 50_000_000]

  context who: text(max: 32)

  @doc "Waits in the worker until the test lets it go on."
  defcommand hold(gate :: text(max: 64)) :: :ok do
    test = gate |> String.to_charlist() |> :erlang.list_to_pid()
    send(test, {:held, self()})

    receive do
      :release -> :ok
    end
  end

  @doc "Never returns."
  defcommand hang() :: :ok do
    Process.sleep(:infinity)
  end

  @doc "Takes memory in the host as one binary, and keeps it."
  defcommand hog(megabytes :: 0..512) :: :ok do
    Process.put(:hog, :binary.copy(<<0>>, megabytes * 1024 * 1024))
    :ok
  end

  @doc "Takes memory in the host as a list, and keeps it."
  defcommand hog_list(elements :: 0..50_000_000) :: :ok do
    Process.put(:hog, Enum.to_list(1..elements))
    :ok
  end

  @doc "Asks the host a question."
  defeffect ask(question :: text(max: 100)) :: text(max: 200)

  @doc "Asks the host for anything."
  defeffect fetch(what :: any) :: any

  @doc "Lets somebody look at something. A run is stored while it waits here."
  defeffect review(what :: text(max: 100)) :: :approved | :rejected, savepoint: true

  @doc "Writes a line. One run can do this twice."
  defeffect log(line :: text(max: 200)) :: :ok, quota: 2

  @doc "Something happened, and this is what."
  defevent poke(what :: any)

  @doc "Time went by."
  defevent tick(seconds :: 0..9)

  @doc "The run is to stop."
  defevent stop()
end

defmodule Ampule.RunnerTest.Plain do
  @moduledoc false
  # A runner with the two callbacks that every runner has, and no others.
  use Ampule.Runner

  @impl true
  def handle_effect(request, owner) do
    send(owner, {:effect, self(), request})

    case request.args do
      ["link"] ->
        spawn_link(fn -> exit(:the_linked_process_failed) end)
        {:wait, owner}

      _other ->
        {:wait, owner}
    end
  end

  @impl true
  def handle_outcome(outcome, owner) do
    send(owner, {:outcome, self(), outcome})
    {:stop, owner}
  end
end

defmodule Ampule.RunnerTest.Odd do
  @moduledoc false
  # A runner whose callbacks for a snapshot give what they may not.
  use Ampule.Runner

  @impl true
  def handle_effect(_request, state), do: {:wait, state}

  @impl true
  def handle_failed(_snapshot, state), do: {:stop, :failed, state}

  @impl true
  def handle_paused(_snapshot, _state), do: :ok

  @impl true
  def handle_outcome(_outcome, state), do: {:stop, state}
end

defmodule Ampule.RunnerTest.Transient do
  @moduledoc false
  use Ampule.Runner, restart: :transient, id: :the_one

  @spec start_link(term) :: Ampule.Runner.on_start()
  def start_link(_arg), do: :ignore

  @impl true
  def init(:stop), do: {:stop, :not_today}
  def init(:odd), do: :neither

  @impl true
  def handle_effect(_request, state), do: {:wait, state}

  @impl true
  def handle_outcome(_outcome, state), do: {:stop, state}
end

defmodule Ampule.RunnerTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Runner
  alias Ampule.Runner.Programs
  alias Ampule.RunnerTest.Odd
  alias Ampule.RunnerTest.Plain
  alias Ampule.RunnerTest.Tools
  alias Ampule.RunnerTest.Transient
  alias Ampule.Test.Blocks
  alias Ampule.Test.Flow
  alias Ampule.Test.Host
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  doctest Ampule.Runner
  doctest Ampule.Test.Flow

  @context %{who: "ada"}
  @wait 5_000

  setup_all do
    events = [
      [:ampule, :runner, :start],
      [:ampule, :runner, :stop],
      [:ampule, :runner, :effect, :start],
      [:ampule, :runner, :effect, :stop],
      [:ampule, :runner, :savepoint],
      [:ampule, :runner, :kept],
      [:ampule, :runner, :event]
    ]

    :ok = :telemetry.attach_many("ampule-runner-test", events, &__MODULE__.forward/4, nil)
    on_exit(fn -> :telemetry.detach("ampule-runner-test") end)
  end

  @doc false
  @spec forward([atom], map, map, term) :: :ok
  def forward(event, measurements, metadata, _config) do
    case metadata do
      %{test: test} -> send(test, {:telemetry, event, measurements, metadata})
      _other -> :ok
    end

    :ok
  end

  # A runner of Flow for a script of the tools, which the test watches.
  defp start(script, flow \\ [], opts \\ []) do
    {runner, program} = begun(&Runner.start/3, script, flow, opts)
    {runner, Process.monitor(runner), program}
  end

  # The same, linked to the test, which traps exits. A runner that ends by
  # itself can be gone before a test watches it, and a monitor then knows no
  # reason. The exit of a linked process always comes with its reason.
  defp start_linked(script, flow, opts \\ []) do
    Process.flag(:trap_exit, true)
    begun(&Runner.start_link/3, script, flow, opts)
  end

  defp begun(start, script, flow, opts) do
    program = if is_binary(script), do: Script.compile!(script, dialect: Tools), else: script
    opts = [program: program, context: @context] ++ opts
    opts = if opts[:snapshot], do: Keyword.delete(opts, :context), else: opts
    {:ok, runner} = start.(Flow, [owner: self()] ++ flow, opts)
    on_exit(fn -> Process.exit(runner, :kill) end)
    {runner, program}
  end

  # Runner.start/3, for a runner that is ended when the test is over, whatever
  # the test left it doing.
  defp started(module, arg, opts) do
    with {:ok, runner} = started <- Runner.start(module, arg, opts) do
      on_exit(fn -> Process.exit(runner, :kill) end)
      started
    end
  end

  # Sends the run events until its budget is used up, and gives how many
  # handlers ran.
  defp poked(runner, count) do
    assert Runner.signal(runner, :poke, count) == :ok

    receive do
      {:effect, ^runner, %Request{args: ["in the handler"]}} -> poked(runner, count + 1)
      {:outcome, ^runner, {:paused, :budget}} -> count
    after
      @wait -> flunk("the runner said nothing after #{count} events")
    end
  end

  defp worker(runner), do: :sys.get_state(runner).worker

  # The test as a text, by which a command of the tools finds it.
  defp gate, do: self() |> :erlang.pid_to_list() |> List.to_string()

  # The runner has ended, for this reason. One that ended by itself may have
  # been gone before the test watched it: see start_linked/3 for a test that
  # is about the reason.
  defp ended(runner, monitor, reason \\ :normal) do
    assert_receive {:DOWN, ^monitor, :process, ^runner, seen}, @wait
    assert seen in [reason, :noproc]
  end

  describe "a run in a runner" do
    test "ends as it does with the functions of Ampule" do
      program = Script.compile!(Script.branching(), dialect: Toolbox)

      {:ok, runner} =
        Runner.start_link(Flow, [owner: self()], program: program, context: Toolbox.context())

      assert_receive {:outcome, ^runner, {:done, value}}, @wait
      assert value == Script.branching_result()

      {:done, ^value, _run} =
        program |> Ampule.run(context: Toolbox.context()) |> Host.drive()
    end

    test "that fails gives the error that the functions give" do
      source = "x = 1\nask(\"a\") <> x"
      {runner, monitor, program} = start(source)

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      ended(runner, monitor)

      {:waiting, _request, run} = Ampule.run(program, context: @context)
      {:error, expected, _run} = Ampule.resume(run, "re: a")
      assert error == expected
      assert error.reason == :not_text
      assert Report.format(error.report) =~ "script:2"
    end

    test "starts at a block" do
      source = "step 2 do\n  add(@level, 2)\nend\n\nmain do\n  now()\nend"
      {:ok, program} = Ampule.compile(source, Blocks.dialect())
      opts = [program: program, context: Toolbox.context()]

      {:ok, runner} = Runner.start_link(Flow, [owner: self()], [entry: {:step, 2}] ++ opts)
      assert_receive {:outcome, ^runner, {:done, 5}}, @wait

      {:ok, runner} = Runner.start_link(Flow, [owner: self()], [entry: :main] ++ opts)
      assert_receive {:outcome, ^runner, {:done, "2026-12-26"}}, @wait

      assert_raise ArgumentError, ~r/this program has no block/, fn ->
        Runner.start_link(Flow, [owner: self()], [entry: :other] ++ opts)
      end
    end

    test "has the limits that it is given" do
      source = "def loop(n), do: loop(n + 1)\nloop(0)"
      {runner, monitor, _program} = start(source, [], limits: [run_steps: 500])

      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      ended(runner, monitor)
    end

    test "with a context that the dialect does not take ends with an error, and has no worker" do
      program = Script.compile!("@who", dialect: Tools)

      {:ok, runner} =
        started(Flow, [owner: self()], program: program, context: %{who: :nobody})

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :bad_context
      assert error.message =~ "the run cannot start: @who must be"
    end
  end

  describe "an effect" do
    test "is answered by the callback" do
      {runner, monitor, _program} =
        start(~S|ask("who?") <> "!"|, effect: fn request -> {:reply, hd(request.args) <> "?"} end)

      assert_receive {:effect, ^runner, %Request{id: 1, effect: :ask, args: ["who?"]}}, @wait
      assert_receive {:outcome, ^runner, {:done, "who??!"}}, @wait
      ended(runner, monitor)
    end

    test "is answered later, by any process" do
      {runner, monitor, _program} =
        start(~S|[ask("a"), ask("b")]|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1, args: ["a"]}}, @wait
      assert %{status: :waiting, request: %Request{id: 1}, events: 0} = Runner.info(runner)
      assert Runner.reply(runner, 2, "early") == {:error, :not_waiting}

      task = Task.async(fn -> Runner.reply(runner, 1, "one") end)
      assert Task.await(task) == :ok
      assert Runner.reply(runner, 1, "again") == {:error, :not_waiting}

      assert_receive {:effect, ^runner, %Request{id: 2, args: ["b"]}}, @wait
      assert Runner.reply(runner, 2, "two") == :ok
      assert_receive {:outcome, ^runner, {:done, ["one", "two"]}}, @wait
      ended(runner, monitor)
      assert Runner.reply(runner, 2, "late") == {:error, :not_running}
    end

    test "that is answered with something else than it declares ends the run" do
      {runner, _monitor, _program} = start(~S|ask("a")|, effect: fn _request -> {:reply, 42} end)

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :bad_answer

      assert error.message ==
               "the host answered ask/1 with a value that is not what the dialect declares"
    end

    test "that is answered with what no script can hold ends the run, and the answer was taken" do
      for answer <- [self(), Enum.to_list(1..200_000), make_ref()] do
        {runner, _monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :wait end)

        assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
        assert Runner.reply(runner, 1, answer) == :ok
        assert_receive {:outcome, ^runner, {:error, error}}, @wait
        assert error.reason == :bad_answer
        assert error.report.at.line == 1
      end
    end

    test "of any type is answered with what a script can hold, or the run ends" do
      for answer <- [[self()], Enum.to_list(1..200_000), {1, make_ref()}, %{fun: &is_atom/1}] do
        {runner, _monitor, _program} = start("fetch(1)", effect: fn _request -> :wait end)
        assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
        assert Runner.reply(runner, 1, answer) == :ok
        assert_receive {:outcome, ^runner, {:error, %{reason: :bad_answer}}}, @wait

        # The same from the callbacks, which run in the runner.
        {runner, _monitor, _program} =
          start("fetch(1)", effect: fn _request -> {:reply, answer} end)

        assert_receive {:outcome, ^runner, {:error, %{reason: :bad_answer}}}, @wait

        informed = [
          effect: fn _request -> :wait end,
          info: fn {:answer, it} -> {:reply, 1, it} end
        ]

        {runner, _monitor, _program} = start("fetch(1)", informed)
        assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
        send(runner, {:answer, answer})
        assert_receive {:outcome, ^runner, {:error, %{reason: :bad_answer}}}, @wait
      end

      {runner, _monitor, _program} = start("fetch(1)", effect: fn _request -> :wait end)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert Runner.reply(runner, 1, %{"plain" => [1, 2.0, :ok, {"data", nil}]}) == :ok

      assert_receive {:outcome, ^runner, {:done, %{"plain" => [1, 2.0, :ok, {"data", nil}]}}},
                     @wait
    end

    test "is checked in the process that answers, and the runner is sent what the check gave" do
      {runner, _monitor, _program} = start("fetch(1)", effect: fn _request -> :wait end)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait

      :erlang.trace(runner, true, [:receive])
      assert Runner.reply(runner, 1, Enum.to_list(1..200_000)) == :ok
      assert_receive {:outcome, ^runner, {:error, %{reason: :bad_answer}}}, @wait

      # What came to the mailbox of the runner for the answer: the refusal, and
      # not the list.
      assert_received {:trace, ^runner, :receive, {:"$gen_call", _from, {:door, :reply, 1}}}
      assert_received {:trace, ^runner, :receive, {:"$gen_call", _from, {:reply, 1, checked}}}
      assert {:error, _refusal} = checked
      assert :erts_debug.flat_size(checked) < 100
    end

    test "can stop the runner" do
      log =
        capture_log(fn ->
          {runner, _program} =
            start_linked(~S|ask("a")|, effect: fn _request -> {:stop, :enough} end)

          assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
          assert_receive {:EXIT, ^runner, :enough}, @wait
          refute_received {:outcome, ^runner, _outcome}
        end)

      assert log =~ "(stop) :enough"
    end

    test "whose callback gives something else is a mistake of the host" do
      log =
        capture_log(fn ->
          {runner, _program} = start_linked(~S|ask("a")|, effect: fn _request -> :maybe end)
          assert_receive {:EXIT, ^runner, {%ArgumentError{} = error, _stack}}, @wait

          assert error.message =~ "handle_effect/2 gives {:reply, answer, state}"
          assert error.message =~ "got: :maybe"
        end)

      assert log =~ "handle_effect/2 gives"
    end
  end

  describe "an event" do
    @handlers ~S"""

    on :poke, what do
      {"poked", what, ask("in the handler")}
    end

    on :tick, seconds do
      seconds * 2
    end
    """

    test "is taken at once by a run that waits, and the request is given up" do
      {runner, monitor, _program} =
        start(~S|ask("first")| <> @handlers, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1, args: ["first"]}}, @wait
      assert Runner.signal(runner, :poke, [1, "two"]) == :ok
      assert_receive {:effect, ^runner, %Request{id: 2, args: ["in the handler"]}}, @wait
      assert Runner.reply(runner, 1, "too late") == {:error, :not_waiting}
      assert Runner.reply(runner, 2, "yes") == :ok
      assert_receive {:outcome, ^runner, {:done, {"poked", [1, "two"], "yes"}}}, @wait
      ended(runner, monitor)
      assert Runner.signal(runner, :poke, 1) == {:error, :not_running}
    end

    test "is held for a run that is working, and the host is not asked at the next wait" do
      gate = gate()
      source = ~s|hold("#{gate}")\nask("first")| <> @handlers
      {runner, monitor, _program} = start(source)

      assert_receive {:held, worker}, @wait
      assert %{status: :working, events: 0, request: nil} = Runner.info(runner)
      assert Runner.signal(runner, :tick, 4) == :ok
      assert %{status: :working, events: 1} = Runner.info(runner)
      send(worker, :release)

      assert_receive {:outcome, ^runner, {:done, 8}}, @wait
      refute_received {:effect, ^runner, _request}
      ended(runner, monitor)
    end

    test "is taken in the order in which it came" do
      gate = gate()

      source = ~s"""
      hold("#{gate}")
      ask("first")

      on :poke, what do
        ask("in the handler of " <> what)
      end
      """

      {runner, _monitor, _program} = start(source)

      assert_receive {:held, worker}, @wait
      assert Runner.signal(runner, :poke, "a") == :ok
      assert Runner.signal(runner, :poke, "b") == :ok
      send(worker, :release)

      # The first wait is taken by the first event, and the wait of its handler
      # by the second: the host is asked by the handler of the second alone.
      assert_receive {:effect, ^runner, %Request{args: ["in the handler of b"]}}, @wait
      refute_received {:effect, ^runner, %Request{args: ["first"]}}
      refute_received {:effect, ^runner, %Request{args: ["in the handler of a"]}}
      assert_receive {:outcome, ^runner, {:done, "re: in the handler of b"}}, @wait
    end

    test "costs steps of the run, so events without end use up its budget" do
      {runner, monitor, _program} =
        start(~S|ask("first")| <> @handlers, [effect: fn _request -> :wait end],
          limits: [run_steps: 2_000]
        )

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      handlers = poked(runner, 0)
      assert handlers in 20..2_000
      ended(runner, monitor)
    end

    test "is refused when the runner holds as many as it may" do
      gate = gate()
      source = ~s|hold("#{gate}")\nask("first")| <> @handlers
      {runner, _monitor, _program} = start(source, [], max_events: 2)

      assert_receive {:held, worker}, @wait
      assert Runner.signal(runner, :tick, 1) == :ok
      assert Runner.signal(runner, :tick, 2) == :ok
      assert Runner.signal(runner, :tick, 3) == {:error, :full}
      assert %{events: 2} = Runner.info(runner)
      send(worker, :release)
      assert_receive {:outcome, ^runner, {:done, 2}}, @wait
    end

    test "that the script has no handler for ends the run with nil" do
      {runner, monitor, _program} = start(~S|ask("first")|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, _request}, @wait
      assert Runner.signal(runner, :stop) == :ok
      assert_receive {:outcome, ^runner, {:done, nil}}, @wait
      ended(runner, monitor)
    end

    test "with a value that it does not take ends the run" do
      for value <- [11, "four", self()] do
        {runner, _monitor, _program} =
          start(~S|ask("first")| <> @handlers, effect: fn _request -> :wait end)

        assert_receive {:effect, ^runner, _request}, @wait
        assert Runner.signal(runner, :tick, value) == :ok
        assert_receive {:outcome, ^runner, {:error, error}}, @wait
        assert error.reason == :bad_event
      end
    end

    test "with a value that no script can hold ends the run, and the runner is not sent the value" do
      for value <- [[self()], Enum.to_list(1..200_000), {1, make_ref()}] do
        {runner, _monitor, _program} =
          start(~S|ask("first")| <> @handlers, effect: fn _request -> :wait end)

        assert_receive {:effect, ^runner, _request}, @wait
        :erlang.trace(runner, true, [:receive])
        assert Runner.signal(runner, :poke, value) == :ok
        assert_receive {:outcome, ^runner, {:error, %{reason: :bad_event}}}, @wait

        assert_received {:trace, ^runner, :receive,
                         {:"$gen_call", _from, {:signal, :poke, checked}}}

        assert {:error, _refusal} = checked
        assert :erts_debug.flat_size(checked) < 100
      end
    end

    test "that the dialect does not have is a mistake of the one who sends it" do
      {runner, _monitor, _program} = start(~S|ask("first")|, effect: fn _request -> :wait end)
      assert_receive {:effect, ^runner, _request}, @wait

      assert_raise ArgumentError, ~r/this dialect has no event :hangup/, fn ->
        Runner.signal(runner, :hangup, 1)
      end

      assert %{status: :waiting} = Runner.info(runner)
    end
  end

  describe "a savepoint" do
    @review ~S"""
    draft = "the plan of " <> @who
    {draft, review(draft), ask("and then?")}
    """

    test "hands the run to the host before the host is asked for the effect" do
      {runner, _monitor, program} = start(@review, effect: fn _request -> :wait end)

      # The first thing that the host hears of the wait is the run to store.
      assert_receive first, @wait
      assert {:savepoint, ^runner, snapshot} = first
      assert_receive {:effect, ^runner, %Request{id: 1, effect: :review} = request}, @wait
      assert {:messages, []} = Process.info(self(), :messages)

      assert {:ok, run} = Ampule.load(snapshot, program)
      assert run.request == request
      assert {:waiting, %Request{effect: :ask}, _run} = Ampule.resume(run, :approved)
    end

    test "is where another runner takes the run up" do
      {runner, monitor, program} = start(@review, effect: fn _request -> :park end)

      assert_receive {:savepoint, ^runner, snapshot}, @wait
      assert_receive {:effect, ^runner, %Request{id: 1, effect: :review}}, @wait
      ended(runner, monitor)
      refute_received {:outcome, ^runner, _outcome}

      answers = fn
        %Request{effect: :review} -> {:reply, :approved}
        %Request{effect: :ask} -> {:reply, "done"}
      end

      {:ok, second} =
        started(Flow, [owner: self(), effect: answers], program: program, snapshot: snapshot)

      # The request that the run was waiting for is asked again, with its number,
      # and the run is not handed over a second time for it.
      assert_receive {:effect, ^second,
                      %Request{id: 1, effect: :review, args: ["the plan of ada"]}},
                     @wait

      assert_receive {:effect, ^second, %Request{id: 2, effect: :ask}}, @wait
      assert_receive {:outcome, ^second, {:done, {"the plan of ada", :approved, "done"}}}, @wait
      refute_received {:savepoint, ^second, _snapshot}
    end

    test "is signed with the key of the runner" do
      {runner, _monitor, program} =
        start(@review, [effect: fn _request -> :park end], sign: "a key of the host")

      assert_receive {:savepoint, ^runner, snapshot}, @wait
      assert {:ok, _run} = Ampule.load(snapshot, program, verify: "a key of the host")
      assert Ampule.load(snapshot, program, verify: "another key") == {:error, :bad_signature}

      start = fn opts ->
        flow = [owner: self(), effect: fn _request -> :wait end]
        started(Flow, flow, [program: program, snapshot: snapshot] ++ opts)
      end

      assert start.(sign: "another key") == {:error, {:snapshot, :bad_signature}}

      assert start.(sign: "another key", verify: "wrong too") ==
               {:error, {:snapshot, :bad_signature}}

      assert {:ok, second} = start.(sign: "a new key", verify: "a key of the host")
      assert_receive {:effect, ^second, %Request{id: 1, effect: :review}}, @wait
      assert {:ok, third} = start.(sign: "a key of the host")
      assert_receive {:effect, ^third, %Request{id: 1, effect: :review}}, @wait
    end

    test "is not made for a module that does not take it" do
      program = Script.compile!(@review, dialect: Tools)
      opts = [program: program, context: @context, metadata: %{test: self()}]
      {:ok, runner} = started(Plain, self(), opts)

      assert_receive {:effect, ^runner, %Request{id: 1, effect: :review, savepoint: true}}, @wait
      assert Runner.reply(runner, 1, :rejected) == :ok
      assert_receive {:effect, ^runner, %Request{id: 2}}, @wait
      refute_received {:telemetry, [:ampule, :runner, :savepoint], _measurements, _metadata}
    end

    test "that is no run of the program is an error of the start" do
      program = Script.compile!(@review, dialect: Tools)
      other = Script.compile!(~S|review("something else")|, dialect: Tools)
      {:waiting, _request, run} = Ampule.run(other, context: @context)
      {:ok, snapshot} = Ampule.dump(run)

      start = fn snapshot ->
        started(Flow, [owner: self()], program: program, snapshot: snapshot)
      end

      {:waiting, _request, run} = Ampule.run(program, context: @context)
      {:ok, own} = Ampule.dump(run)
      cut = binary_part(own, 0, byte_size(own) - 10)

      assert start.("no snapshot") == {:error, {:snapshot, :not_a_snapshot}}
      assert start.(snapshot) == {:error, {:snapshot, {:unknown_program, other.hash}}}
      assert {:error, {:snapshot, {:damaged, _why}}} = start.(cut)
      refute_received {:outcome, _runner, _outcome}
    end

    test "of a run that failed is an error of the start" do
      program = Script.compile!("1 + nil", dialect: Tools)
      opts = [context: @context, keep_failed: true]
      {:error, _error, run} = Ampule.run(program, opts)
      {:ok, snapshot} = Ampule.dump(run)

      assert started(Flow, [owner: self()], program: program, snapshot: snapshot) ==
               {:error, {:snapshot, :failed}}

      refute_received {:outcome, _runner, _outcome}
    end

    # The worker tells the error of a run, and must not first take the memory to
    # write out what the run held.
    test "of a run that is to be kept when it fails goes on without that" do
      program = Script.compile!(@review, dialect: Tools)
      {:waiting, _request, run} = Ampule.run(program, context: @context, keep_failed: true)
      {:ok, snapshot} = Ampule.dump(run)

      host = [owner: self(), effect: fn _request -> :wait end]
      {:ok, runner} = started(Flow, host, program: program, snapshot: snapshot)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert {:ok, parked} = Runner.park(runner)
      assert {:ok, loaded} = Ampule.load(parked, program)
      assert loaded == %{run | keep_failed: false}
    end

    test "of a run that is paused goes on at once" do
      program =
        Script.compile!("def count(n), do: if(n < 2000, do: count(n + 1), else: n)\ncount(0)",
          dialect: Tools
        )

      {:paused, :slice, run} = Ampule.run(program, steps: 500, context: @context)
      {:ok, snapshot} = Ampule.dump(run)

      {:ok, runner} = started(Flow, [owner: self()], program: program, snapshot: snapshot)
      assert_receive {:outcome, ^runner, {:done, 2000}}, @wait
    end
  end

  describe "a parked run" do
    test "is stored at once when it waits, and its runner ends" do
      {runner, monitor, program} = start(@review, effect: fn _request -> :wait end)
      assert_receive {:savepoint, ^runner, _first}, @wait
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert Runner.reply(runner, 1, :approved) == :ok
      assert_receive {:effect, ^runner, %Request{id: 2, effect: :ask}}, @wait

      worker = worker(runner)
      assert {:ok, snapshot} = Runner.park(runner)
      assert_receive {:savepoint, ^runner, ^snapshot}, @wait
      ended(runner, monitor)
      refute Process.alive?(worker)
      refute_received {:outcome, ^runner, _outcome}
      assert Runner.park(runner) == {:error, :not_running}

      {:ok, second} = started(Flow, [owner: self()], program: program, snapshot: snapshot)
      assert_receive {:effect, ^second, %Request{id: 2, effect: :ask}}, @wait

      assert_receive {:outcome, ^second,
                      {:done, {"the plan of ada", :approved, "re: and then?"}}},
                     @wait
    end

    # A snapshot that nobody signed says what it likes about its limits, so it
    # is held to those of the dialect. A host that gave the run others names
    # them again.
    test "that nobody signed has the limits of the dialect, or those that the host names" do
      source = ~S|x = ask("a")| <> "\n" <> ~S|byte_size(String.duplicate(x, 2_000_000))|
      wide = [value_bytes: 4_000_000]
      flow = [effect: fn _request -> :wait end]
      {runner, monitor, program} = start(source, flow, limits: wide)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert {:ok, snapshot} = Runner.park(runner)
      ended(runner, monitor)

      {second, _monitor, _program} = start(program, flow, snapshot: snapshot)
      assert_receive {:effect, ^second, %Request{id: 1}}, @wait
      assert Runner.reply(second, 1, "a") == :ok
      assert_receive {:outcome, ^second, {:error, %{reason: :value_too_large}}}, @wait

      {third, _monitor, _program} = start(program, flow, snapshot: snapshot, limits: wide)
      assert_receive {:effect, ^third, %Request{id: 1}}, @wait
      assert Runner.reply(third, 1, "a") == :ok
      assert_receive {:outcome, ^third, {:done, 2_000_000}}, @wait

      # With a key, the snapshot says what the limits of its run are.
      {fourth, guard, _program} = start(program, flow, limits: wide, sign: "a key")
      assert_receive {:effect, ^fourth, %Request{id: 1}}, @wait
      assert {:ok, signed} = Runner.park(fourth)
      ended(fourth, guard)

      {fifth, _monitor, _program} = start(program, flow, snapshot: signed, sign: "a key")
      assert_receive {:effect, ^fifth, %Request{id: 1}}, @wait
      assert Runner.reply(fifth, 1, "a") == :ok
      assert_receive {:outcome, ^fifth, {:done, 2_000_000}}, @wait
    end

    test "is stored at its next wait when it is working, and the host is not asked there" do
      gate = gate()
      source = ~s|hold("#{gate}")\nask("first") <> "!"|
      {runner, monitor, program} = start(source)

      assert_receive {:held, worker}, @wait
      parking = Task.async(fn -> Runner.park(runner) end)
      wait_until(fn -> :sys.get_state(runner).parking != [] end)
      send(worker, :release)

      assert {:ok, snapshot} = Task.await(parking)
      ended(runner, monitor)
      refute_received {:effect, ^runner, _request}
      assert_receive {:savepoint, ^runner, ^snapshot}, @wait

      {:ok, second} = started(Flow, [owner: self()], program: program, snapshot: snapshot)
      assert_receive {:effect, ^second, %Request{id: 1, args: ["first"]}}, @wait
      assert_receive {:outcome, ^second, {:done, "re: first!"}}, @wait
    end

    test "at a savepoint is the run that the host was handed there" do
      gate = gate()
      source = ~s|hold("#{gate}")\nreview("this")|
      {runner, monitor, _program} = start(source)

      assert_receive {:held, worker}, @wait
      parking = Task.async(fn -> Runner.park(runner) end)
      wait_until(fn -> :sys.get_state(runner).parking != [] end)
      send(worker, :release)

      assert {:ok, snapshot} = Task.await(parking)
      ended(runner, monitor)
      assert_receive {:savepoint, ^runner, ^snapshot}, @wait
      refute_received {:savepoint, ^runner, _again}
      refute_received {:effect, ^runner, _request}
    end

    test "that comes to its end first is not parked" do
      gate = gate()
      {runner, monitor, _program} = start(~s|hold("#{gate}")\n1 + 2|)

      assert_receive {:held, worker}, @wait
      parking = Task.async(fn -> Runner.park(runner) end)
      wait_until(fn -> :sys.get_state(runner).parking != [] end)
      send(worker, :release)

      assert Task.await(parking) == {:error, :ended}
      assert_receive {:outcome, ^runner, {:done, 3}}, @wait
      ended(runner, monitor)
    end

    test "comes back from the callback of an effect without a process" do
      {runner, monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :park end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      ended(runner, monitor)
      refute_received {:outcome, ^runner, _outcome}
    end

    test "is given to a caller who has no callback for it" do
      program = Script.compile!(~S|ask("a") <> "!"|, dialect: Tools)
      {:ok, runner} = started(Plain, self(), program: program, context: @context)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert {:ok, snapshot} = Runner.park(runner)

      {:ok, second} = started(Flow, [owner: self()], program: program, snapshot: snapshot)
      assert_receive {:outcome, ^second, {:done, "re: a!"}}, @wait
    end
  end

  describe "a budget" do
    @counting "def count(n, limit), do: if(n < limit, do: count(n + 1, limit), else: n)\n"

    test "of steps that is used up can be added to" do
      source = @counting <> "count(0, 3_000)"

      grants = fn
        {:paused, :budget} -> {:grant, [steps: 100_000]}
        _other -> :stop
      end

      {runner, monitor, program} = start(source, [outcome: grants], limits: [run_steps: 5_000])

      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      assert_receive {:outcome, ^runner, {:done, 3_000}}, @wait
      ended(runner, monitor)

      {:paused, :budget, run} = Ampule.run(program, context: @context, limits: [run_steps: 5_000])
      assert {:done, 3_000, _run} = run |> Ampule.grant(steps: 100_000) |> Ampule.continue()
    end

    test "of an effect that is used up can be added to" do
      source = ~S|[log("a"), log("b"), log("c")]|

      grants = fn
        {:paused, {:quota, :log}} -> {:grant, [quota: [log: 1]]}
        _other -> :stop
      end

      {runner, _monitor, _program} =
        start(source, effect: fn _request -> {:reply, :ok} end, outcome: grants)

      assert_receive {:outcome, ^runner, {:paused, {:quota, :log}}}, @wait
      assert_receive {:outcome, ^runner, {:done, [:ok, :ok, :ok]}}, @wait
    end

    test "that is not added to ends the runner" do
      {runner, monitor, _program} =
        start(@counting <> "count(0, 3_000)", [],
          limits: [run_steps: 5_000],
          metadata: %{test: self()}
        )

      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      ended(runner, monitor)

      assert_receive {:telemetry, [:ampule, :runner, :stop], _measured,
                      %{outcome: :paused, reason: :budget}},
                     @wait
    end

    test "cannot be added to with something that Ampule.grant/2 does not take" do
      log =
        capture_log(fn ->
          flow = [outcome: fn _outcome -> {:grant, [steps: -1]} end]

          {runner, _program} =
            start_linked(@counting <> "count(0, 3_000)", flow, limits: [run_steps: 5_000])

          assert_receive {:EXIT, ^runner, {%ArgumentError{} = error, _stack}}, @wait

          assert error.message =~ "steps"
        end)

      assert log =~ "ArgumentError"
    end

    test "is not added to for a run that has ended" do
      log =
        capture_log(fn ->
          {runner, _program} =
            start_linked("1 + 2", outcome: fn _outcome -> {:grant, [steps: 5]} end)

          assert_receive {:EXIT, ^runner, {%ArgumentError{} = error, _stack}}, @wait

          assert error.message =~ "Only a run that is paused can go on"
        end)

      assert log =~ "handle_outcome/2 gave {:grant, grants, state} for a run that has ended"
    end
  end

  # A value that is small in memory and that every level makes twice as large when it
  # is written out. With 14 levels it has nearly as many parts as may be written, and
  # with 15 too many. The run needs less than 1 MB.
  defp tower(levels, last) do
    """
    def tower(f, 0), do: f

    def tower(f, n) do
      g = f
      tower(fn q -> if q > 0, do: f.(q - 1), else: g.(q + 1) end, n - 1)
    end

    def spin(n), do: spin(n + 1)

    held = tower(fn q -> q end, #{levels})
    #{last}
    {held.(0), 1}
    """
  end

  defp kept(runner) do
    assert_receive {:telemetry, [:ampule, :runner, :kept], measured, %{runner: ^runner} = meta},
                   @wait

    {meta.status, meta.result, measured.bytes}
  end

  # The run of a snapshot that a runner of the tools gave.
  defp loaded(snapshot, program, opts \\ []) do
    assert {:ok, run} = Ampule.load(snapshot, program, opts)
    run
  end

  describe "a run that failed" do
    @source """
    def price(order), do: order.count * order.price
    price(%{count: 2, price: ask("how much?")})
    """

    test "is handed to the host before the host is told of the error" do
      {runner, monitor, program} = start(@source, [], metadata: %{test: self()})
      assert_receive {:failed, ^runner, snapshot}, @wait
      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      ended(runner, monitor)
      assert kept(runner) == {:failed, :ok, byte_size(snapshot)}

      run = loaded(snapshot, program)
      assert run.status == :failed
      assert Ampule.where(run) == error.report
      assert {:ok, details} = Ampule.details(run)
      assert details.failed_on == [2, "re: how much?"]

      assert [%{in: "price/1", variables: [%{name: "order", value: order}]}, _main] =
               details.calls

      # The dialect does not know the names of these keys as atoms.
      assert order |> Map.values() |> Enum.sort() == [2, "re: how much?"]
    end

    test "is the run that the functions keep, whatever the slices of the worker" do
      program = Script.compile!(@source, dialect: Tools)
      {:waiting, request, run} = Ampule.run(program, context: @context, keep_failed: true)
      {:error, _error, expected} = Ampule.resume(run, Host.answer(request))

      for slice <- [1, 2, 7, 100_000] do
        {runner, _monitor, _program} = start(program, [], slice: slice)
        assert_receive {:failed, ^runner, snapshot}, @wait
        assert loaded(snapshot, program) == expected
      end
    end

    test "is handed over in the order of the callbacks, and the state goes from one to the next" do
      defmodule Ordered do
        @moduledoc false
        use Ampule.Runner

        @impl true
        def handle_effect(_request, state), do: {:wait, state}

        @impl true
        def handle_failed(snapshot, {owner, seen}),
          do: {:ok, {owner, [{:failed, is_binary(snapshot)} | seen]}}

        @impl true
        def handle_outcome({:error, error}, {owner, seen}) do
          send(owner, {:seen, Enum.reverse([error.reason | seen])})
          {:stop, {owner, seen}}
        end
      end

      program = Script.compile!("1 + nil", dialect: Tools)
      {:ok, _runner} = started(Ordered, {self(), []}, program: program, context: @context)
      assert_receive {:seen, [{:failed, true}, :not_numbers]}, @wait
    end

    test "is signed with the key of the runner" do
      {runner, _monitor, program} = start("1 + nil", [], sign: "a key")
      assert_receive {:failed, ^runner, snapshot}, @wait
      assert loaded(snapshot, program, verify: "a key").status == :failed
      assert Ampule.load(snapshot, program, verify: "another") == {:error, :bad_signature}
    end

    test "is not written out for a module that does not take it" do
      program = Script.compile!("1 + nil", dialect: Tools)

      {:ok, runner} =
        started(Plain, self(), program: program, context: @context, metadata: %{test: self()})

      assert_receive {:outcome, ^runner, {:error, %{reason: :not_numbers}}}, @wait
      assert_receive {:telemetry, [:ampule, :runner, :stop], _measured, %{runner: ^runner}}, @wait
      refute_received {:telemetry, [:ampule, :runner, :kept], _measured, _meta}
    end

    test "is not handed over when it is too large" do
      {runner, monitor, _program} =
        start(tower(15, "nil + 1"), [], metadata: %{test: self()}, memory: 4 * 1024 * 1024)

      assert_receive {:outcome, ^runner, {:error, %{reason: :not_numbers}}}, @wait
      ended(runner, monitor)
      assert kept(runner) == {:failed, :too_large, 0}
      refute_received {:failed, ^runner, _snapshot}
    end

    test "costs the snapshot and not the error when there is no memory to write it" do
      {runner, monitor, _program} =
        start(tower(14, "nil + 1"), [], metadata: %{test: self()}, memory: 2 * 1024 * 1024)

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :not_numbers
      assert error.report.at.line == 11
      ended(runner, monitor)
      assert kept(runner) == {:failed, :lost, 0}
      refute_received {:failed, ^runner, _snapshot}

      {runner, _monitor, _program} = start(tower(14, "nil + 1"))
      assert_receive {:failed, ^runner, _snapshot}, @wait
      assert_receive {:outcome, ^runner, {:error, ^error}}, @wait
    end

    test "costs the snapshot and not the error when it is not written in time" do
      # The worker is held in a command, and the test reports in its place.
      {runner, monitor, _program} =
        start("hold(#{inspect(gate())})", [], metadata: %{test: self()}, watchdog: 300)

      assert_receive {:held, worker}, @wait
      {:error, error, _run} = Ampule.run(Script.compile!("nil + 1"))
      send(runner, {:sys.get_state(runner).token, {:error, error, 5}})

      # The run has ended, and the host has not been told yet.
      assert %{status: :working, steps: 5, request: nil} = Runner.info(runner)
      assert Runner.snapshot(runner) == {:error, :ended}
      assert Runner.signal(runner, :stop, nil) == {:error, :not_running}
      assert Runner.reply(runner, 1, "late") == {:error, :not_waiting}
      refute_received {:outcome, ^runner, _outcome}
      assert Runner.park(runner) == {:error, :ended}

      assert_receive {:outcome, ^runner, {:error, ^error}}, @wait
      ended(runner, monitor)
      refute Process.alive?(worker)
      assert kept(runner) == {:failed, :lost, 0}
    end

    test "is not handed over when nothing is left of it, or when it never started" do
      # The context is refused, the worker is ended, the run needs too much memory.
      program = Script.compile!("1", dialect: Tools)
      {:ok, runner} = started(Flow, [owner: self()], program: program, context: %{who: 5})
      assert_receive {:outcome, ^runner, {:error, %{reason: :bad_context}}}, @wait
      refute_received {:failed, ^runner, _snapshot}

      {runner, _monitor, _program} = start("hold(#{inspect(gate())})")
      assert_receive {:held, worker}, @wait
      Process.exit(worker, :kill)
      assert_receive {:outcome, ^runner, {:error, %{reason: :out_of_memory}}}, @wait
      refute_received {:failed, ^runner, _snapshot}
    end

    test "is handed over when it was taken up from a snapshot" do
      source = ~S|{review("a"), 1 + nil}|
      {runner, _monitor, program} = start(source, effect: fn _request -> :park end)
      assert_receive {:savepoint, ^runner, snapshot}, @wait

      {again, _monitor, _program} =
        start(program, [effect: fn _request -> {:reply, :approved} end], snapshot: snapshot)

      assert_receive {:failed, ^again, failed}, @wait
      assert loaded(failed, program).status == :failed

      assert {:error, {:snapshot, :failed}} =
               started(Flow, [owner: self()], program: program, snapshot: failed)
    end
  end

  describe "a run that has used up a budget" do
    @endless "def count(n), do: count(n + 1)\ncount(0)"

    test "is handed to the host before the host is told, each time" do
      flow = [
        outcome: fn {:paused, :budget} ->
          if Process.put(:granted, true), do: :stop, else: {:grant, [steps: 1_000]}
        end
      ]

      {runner, monitor, program} =
        start(@endless, flow, limits: [run_steps: 1_000], metadata: %{test: self()})

      assert_receive {:paused, ^runner, first}, @wait
      assert_receive {:paused, ^runner, second}, @wait
      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      ended(runner, monitor)
      assert kept(runner) == {:paused, :ok, byte_size(first)}
      assert kept(runner) == {:paused, :ok, byte_size(second)}

      counts =
        for snapshot <- [first, second] do
          run = loaded(snapshot, program)
          assert run.status == :paused
          refute run.keep_failed
          assert {:ok, details} = Ampule.details(run)
          assert [%{variables: [%{name: "n", value: n}]}, _main] = details.calls
          n
        end

      assert [a, b] = counts
      assert a > 100 and b > a + 100
    end

    test "can go on from there in another runner" do
      source =
        "def sum(0, total), do: total\ndef sum(n, total), do: sum(n - 1, total + n)\nsum(1_000, 0)"

      {runner, _monitor, program} = start(source, [], limits: [run_steps: 1_000])
      assert_receive {:paused, ^runner, snapshot}, @wait
      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait

      run = snapshot |> loaded(program) |> Ampule.grant(steps: 100_000)
      {:ok, granted} = Ampule.dump(run)
      {again, _monitor, _program} = start(program, [], snapshot: granted)
      assert_receive {:outcome, ^again, {:done, 500_500}}, @wait
    end

    test "is handed over when it is the quota of an effect" do
      {runner, _monitor, program} =
        start(~S|{log("a"), log("b"), log("c")}|, effect: fn _request -> {:reply, :ok} end)

      assert_receive {:paused, ^runner, snapshot}, @wait
      assert_receive {:outcome, ^runner, {:paused, {:quota, :log}}}, @wait
      run = loaded(snapshot, program)
      assert {run.status, run.effects} == {:paused, %{log: 2}}
    end

    test "is not handed over when it is too large, and can go on" do
      flow = [
        outcome: fn
          {:paused, :budget} -> {:grant, [steps: 1_000_000]}
          _other -> :stop
        end
      ]

      source = tower(15, "Enum.count(1..5_000, fn n -> n > 0 end)")
      opts = [limits: [run_steps: 2_000], metadata: %{test: self()}, memory: 4 * 1024 * 1024]
      {runner, _monitor, _program} = start(source, flow, opts)
      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      assert_receive {:outcome, ^runner, {:done, _value}}, @wait
      assert kept(runner) == {:paused, :too_large, 0}
      refute_received {:paused, ^runner, _snapshot}
    end

    test "ends when there is no memory to write it" do
      opts = [limits: [run_steps: 5_000], metadata: %{test: self()}, memory: 2 * 1024 * 1024]
      {runner, monitor, _program} = start(tower(14, "spin(0)"), [], opts)
      assert_receive {:outcome, ^runner, {:error, %{reason: :out_of_memory}}}, @wait
      ended(runner, monitor)
      refute_received {:telemetry, [:ampule, :runner, :kept], _measured, _meta}
    end

    test "is not written out for a module that does not take it" do
      program = Script.compile!(@endless, dialect: Tools)

      opts = [
        program: program,
        context: @context,
        limits: [run_steps: 1_000],
        metadata: %{test: self()}
      ]

      {:ok, runner} = started(Plain, self(), opts)
      assert_receive {:outcome, ^runner, {:paused, :budget}}, @wait
      assert_receive {:telemetry, [:ampule, :runner, :stop], _measured, %{runner: ^runner}}, @wait
      refute_received {:telemetry, [:ampule, :runner, :kept], _measured, _meta}
    end
  end

  test "a callback for a snapshot that gives something else is a mistake of the host" do
    Process.flag(:trap_exit, true)

    for {source, said} <- [
          {"1 + nil", "handle_failed/2 gives {:ok, state}, got: {:stop, :failed, nil}"},
          {"def f(n), do: f(n)\nf(1)", "handle_paused/2 gives {:ok, state}, got: :ok"}
        ] do
      program = Script.compile!(source, dialect: Tools)
      opts = [program: program, context: @context, limits: [run_steps: 100]]

      capture_log(fn ->
        {:ok, runner} = Runner.start_link(Odd, nil, opts)
        assert_receive {:EXIT, ^runner, {%ArgumentError{message: ^said}, _stack}}, @wait
      end)
    end
  end

  describe "a snapshot that somebody asks for" do
    test "is the run that waits, which goes on" do
      {runner, monitor, program} =
        start(~S|{ask("a"), ask("b")}|, [effect: fn _request -> :wait end], sign: "a key")

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert {:ok, snapshot} = Runner.snapshot(runner)
      run = loaded(snapshot, program, verify: "a key")
      assert {run.status, run.request.args} == {:waiting, ["a"]}
      assert Runner.info(runner).status == :waiting

      # What has been told before the question is in the answer.
      assert Runner.reply(runner, 1, "one") == :ok
      assert {:ok, snapshot} = Runner.snapshot(runner)
      assert_receive {:effect, ^runner, %Request{id: 2}}, @wait
      assert {:ok, details} = snapshot |> loaded(program, verify: "a key") |> Ampule.details()
      assert is_list(details.calls)
      assert Ampule.load(snapshot, program, verify: "other") == {:error, :bad_signature}

      assert Runner.reply(runner, 2, "two") == :ok
      assert_receive {:outcome, ^runner, {:done, {"one", "two"}}}, @wait
      ended(runner, monitor)
      assert Runner.snapshot(runner) == {:error, :not_running}
    end

    test "is a run that works, between two slices, which goes on" do
      limits = [run_steps: 1_000_000_000]
      {runner, _monitor, program} = start(@endless, [], limits: limits, slice: 1_000)

      counts =
        for _time <- 1..5 do
          assert {:ok, snapshot} = Runner.snapshot(runner)
          run = loaded(snapshot, program, limits: limits)
          assert run.status == :paused
          assert {:ok, details} = Ampule.details(run)
          assert [%{variables: [%{name: "n", value: n}]}, _main] = details.calls
          n
        end

      assert counts == counts |> Enum.sort() |> Enum.uniq()
      assert Runner.info(runner).status == :working
      refute_received {:outcome, ^runner, _outcome}
    end

    test "changes nothing about the run" do
      source = """
      def sum(0, total), do: total
      def sum(n, total), do: sum(n - 1, total + n)
      sum(200_000, 0)
      """

      program = Script.compile!(source, dialect: Tools)
      {:done, value, run} = Ampule.run(program, context: @context)

      {runner, _monitor, _program} = start(program, [], slice: 500, metadata: %{test: self()})
      asked = Enum.map(1..20, fn _time -> Runner.snapshot(runner) end)
      assert_receive {:outcome, ^runner, {:done, ^value}}, @wait
      assert_receive {:telemetry, [:ampule, :runner, :stop], measured, %{runner: ^runner}}, @wait
      assert measured.steps == run.steps

      snapshots = for {:ok, snapshot} <- asked, do: snapshot
      assert snapshots != []

      # Each of them comes to the same end.
      for snapshot <- snapshots do
        assert {:done, ^value, again} = snapshot |> loaded(program) |> Ampule.continue()
        assert again.steps == run.steps
      end
    end

    test "comes to everybody who asks" do
      {runner, _monitor, program} =
        start(~S|ask("a")|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, _request}, @wait

      asked = for _one <- 1..50, do: Task.async(fn -> Runner.snapshot(runner) end)
      assert [{:ok, snapshot}] = asked |> Task.await_many(@wait) |> Enum.uniq()
      assert loaded(snapshot, program).status == :waiting
      assert Runner.info(runner).status == :waiting
      assert :sys.get_state(runner).reported == nil
    end

    test "is written once for a run that waits, however many ask" do
      {runner, _monitor, program} =
        start(~S|{ask("a"), ask("b")}|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait

      snapshots = for _one <- 1..50, do: elem(Runner.snapshot(runner), 1)
      assert [snapshot] = Enum.uniq(snapshots)

      # They are one binary of the VM, and not fifty with the same bytes.
      {:binary, held} = Process.info(self(), :binary)
      shared = held |> Enum.frequencies_by(&elem(&1, 0)) |> Map.values() |> Enum.max()
      assert shared >= 50

      # What is told to the run after that is in the next answer.
      assert Runner.reply(runner, 1, "one") == :ok
      assert {:ok, later} = Runner.snapshot(runner)
      assert later != snapshot
      assert_receive {:effect, ^runner, %Request{id: 2}}, @wait
      assert loaded(later, program).status in [:waiting, :paused]
    end

    test "is refused while the run holds too much, and the run goes on" do
      {runner, _monitor, _program} =
        start(tower(15, "spin(0)"), [],
          limits: [run_steps: 1_000_000_000],
          memory: 8 * 1024 * 1024
        )

      # The first slices can end before the tower is there.
      assert Enum.any?(1..50, fn _time -> Runner.snapshot(runner) == {:error, :too_large} end)
      assert Runner.info(runner).status == :working
      refute_received {:outcome, ^runner, _outcome}
    end

    test "waits for a command that does not return, and no longer than the run" do
      {runner, monitor, _program} =
        start("hold(#{inspect(gate())})", [], watchdog: 300)

      assert_receive {:held, _worker}, @wait
      # Asking again and again does not keep the worker alive: it is gone before
      # the last one asks.
      asked =
        for _one <- 1..25 do
          Process.sleep(40)
          Task.async(fn -> Runner.snapshot(runner) end)
        end

      answers = Task.await_many(asked, @wait)
      assert Enum.uniq(answers) -- [{:error, :ended}, {:error, :not_running}] == []
      assert {:error, :ended} in answers
      assert List.last(answers) == {:error, :not_running}
      assert_receive {:outcome, ^runner, {:error, %{reason: :stalled}}}, @wait
      ended(runner, monitor)
    end

    test "is given when the command returns" do
      {runner, _monitor, program} =
        start("hold(#{inspect(gate())})\nask(\"a\")", effect: fn _request -> :wait end)

      assert_receive {:held, worker}, @wait
      task = Task.async(fn -> Runner.snapshot(runner) end)
      refute Task.yield(task, 50)
      send(worker, :release)
      assert {:ok, snapshot} = Task.await(task, @wait)
      assert loaded(snapshot, program).status == :waiting
    end

    test "is the run that is parked, for one who asks while it is" do
      {runner, monitor, _program} =
        start("hold(#{inspect(gate())})\nask(\"a\")", effect: fn _request -> :wait end)

      assert_receive {:held, worker}, @wait
      park = Task.async(fn -> Runner.park(runner) end)
      assert eventually(fn -> :sys.get_state(runner).parking != [] end)
      send(worker, :release)
      assert {:ok, parked} = Task.await(park, @wait)
      assert is_binary(parked)
      ended(runner, monitor)

      # The worker is stopped while it has been told to write the run out.
      {runner, monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :wait end)
      assert_receive {:effect, ^runner, _request}, @wait
      worker = worker(runner)
      :erlang.suspend_process(worker)
      park = Task.async(fn -> Runner.park(runner) end)
      assert eventually(fn -> :sys.get_state(runner).status == :dumping end)
      asked = Task.async(fn -> Runner.snapshot(runner) end)
      assert eventually(fn -> not :queue.is_empty(:sys.get_state(runner).asking) end)
      :erlang.resume_process(worker)
      assert {:ok, parked} = Task.await(park, @wait)
      assert Task.await(asked, @wait) == {:ok, parked}
      ended(runner, monitor)
    end

    test "gives up when the time of the caller is over" do
      {runner, _monitor, _program} = start("hold(#{inspect(gate())})")
      assert_receive {:held, _worker}, @wait
      assert {:timeout, _call} = catch_exit(Runner.snapshot(runner, 20))
    end
  end

  defp eventually(check, times \\ 500) do
    cond do
      check.() -> true
      times == 0 -> false
      true -> Process.sleep(5) && eventually(check, times - 1)
    end
  end

  describe "a run that takes more memory than its process may" do
    @memory 16 * 1024 * 1024

    @bombs [
      {"with texts in a list",
       "def grow(list, n), do: grow([String.duplicate(\"a\", 100_000) | list], n + 1)\ngrow([], 0)"},
      {"with numbers in a list", "def grow(list, n), do: grow([n | list], n + 1)\ngrow([], 0)"},
      {"with a text that it joins to itself",
       "def grow(list, text), do: grow([text <> \"x\" | list], text)\ngrow([], String.duplicate(\"c\", 500_000))"},
      {"in a command, as a binary", "hog(48)"},
      {"in a command, as a list", "hog_list(6_000_000)"}
    ]

    for {name, source} <- @bombs do
      test "#{name} ends with an error, and its runner lives to tell" do
        {runner, monitor, _program} = start(unquote(source), [], memory: @memory)

        assert_receive {:outcome, ^runner, {:error, error}}, 30_000
        assert error.reason == :out_of_memory

        assert error.message ==
                 "the run needed more memory than the 16777216 bytes that the process of a run " <>
                   "may have, and was ended"

        ended(runner, monitor)
      end
    end

    test "is reported at the place where it last was seen" do
      source = "x = 1\n\ndef grow(list, n), do: grow([n | list], n + 1)\ngrow([], x)"
      {runner, _monitor, _program} = start(source, [], memory: @memory, slice: 500)

      assert_receive {:outcome, ^runner, {:error, error}}, 30_000
      assert error.reason == :out_of_memory
      assert error.report.at.line == 3
      text = Report.format(error.report)
      assert text =~ "the run needed more memory than"
      assert text =~ "the place is where the run stood when it last reported"
    end

    test "can go on from its last savepoint" do
      source = "review(\"the plan\")\nhog(48)"

      {runner, _monitor, program} =
        start(source, [effect: fn _request -> {:reply, :approved} end], memory: @memory)

      assert_receive {:savepoint, ^runner, snapshot}, @wait
      assert_receive {:outcome, ^runner, {:error, %{reason: :out_of_memory}}}, 30_000

      # What failed is the process. The run as it was stored is as good as it was.
      assert {:ok, run} = Ampule.load(snapshot, program)
      assert run.status == :waiting
    end
  end

  describe "the watchdog" do
    test "ends a run whose command does not return" do
      {runner, monitor, _program} = start("hang()", [], watchdog: 100)

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :stalled

      assert error.message ==
               "the run did not report for 100 ms, as with a command that does not return, " <>
                 "and was ended"

      ended(runner, monitor)
    end

    test "leaves a run alone that works for longer than that, and reports" do
      source = @counting <> "count(0, 1_500_000)"
      started = System.monotonic_time(:millisecond)
      {runner, _monitor, _program} = start(source, [], watchdog: 40, slice: 10_000)

      assert_receive {:outcome, ^runner, {:done, 1_500_000}}, 60_000
      assert System.monotonic_time(:millisecond) - started > 40
    end

    test "does not watch a run that waits for the host" do
      {runner, _monitor, _program} =
        start(~S|ask("a")|, [effect: fn _request -> :wait end], watchdog: 40)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      Process.sleep(150)
      assert %{status: :waiting} = Runner.info(runner)
      assert Runner.reply(runner, 1, "late, and welcome") == :ok
      assert_receive {:outcome, ^runner, {:done, "late, and welcome"}}, @wait
    end

    test "can be without a limit" do
      {runner, monitor, _program} = start("hang()", [], watchdog: :infinity)

      Process.sleep(150)
      assert %{status: :working} = Runner.info(runner)
      worker = worker(runner)
      watching = Process.monitor(worker)
      Process.exit(runner, :kill)
      ended(runner, monitor, :killed)
      assert_receive {:DOWN, ^watching, :process, ^worker, :killed}, @wait
    end
  end

  describe "the process of a run" do
    test "that somebody ends is a run that failed" do
      {runner, monitor, _program} = start("x = 1\nask(\"a\")", effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      Process.exit(worker(runner), :sabotage)
      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :worker_failed
      assert error.message == "the process of the run ended, and the run with it"
      assert error.report.at.line == 2
      ended(runner, monitor)
    end

    # The code of the library has no place in the text of a script. One lost run
    # in twenty stood there when it last reported, and had a report without a
    # place.
    test "stands at a place of the script wherever it is, also inside the library" do
      source =
        "list = [1, 2, 3]\n\n" <>
          "Enum.map(list, fn x -> x * 2 end) |> Enum.reduce(0, fn x, sum -> x + sum end)"

      program = Script.compile!(source)
      {_nodes, _functions, layout, _shared, _tables} = Ampule.Program.code(program)
      seen = stood(Ampule.run(program, steps: 1), program, elem(layout, 0), [])

      assert length(seen) > 20
      assert Enum.any?(seen, fn {inside?, _line} -> inside? end)
      assert seen |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort() == [1, 3]
      assert Enum.all?(seen, fn {inside?, line} -> not inside? or line == 3 end)
    end

    defp stood({:paused, :slice, run}, program, first, seen) do
      {machine, _debt} = Ampule.Run.kept(run)
      node = Ampule.Run.node(run)
      assert is_integer(node) and node < first

      hint = "the place is where the run stood when it last reported"
      report = Report.build(program, :error, "lost", hint, {node, %{}, []})
      seen = [{elem(machine, 1) >= first, report.at.line} | seen]
      stood(Ampule.continue(run, steps: 1), program, first, seen)
    end

    defp stood({:done, 12, _run}, _program, _first, seen), do: seen

    test "that is lost inside the library is reported at the call into the library" do
      source =
        ~S|def spin(list), do: spin(Enum.map(list, fn x -> x end))| <>
          "\n" <> ~S|spin(String.split(String.duplicate("a ", 500), " "))|

      for _ <- 1..15 do
        {runner, monitor, _program} = start(source, [], slice: 7)
        Process.sleep(5)
        Process.exit(worker(runner), :sabotage)
        assert_receive {:outcome, ^runner, {:error, error}}, @wait
        assert error.reason == :worker_failed
        assert error.report.at.line in [1, 2]
        ended(runner, monitor)
      end
    end

    test "that somebody kills is taken for one that the VM killed" do
      {runner, _monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      Process.exit(worker(runner), :kill)
      assert_receive {:outcome, ^runner, {:error, %{reason: :out_of_memory}}}, @wait
    end

    test "ends with its runner" do
      endings = [
        fn runner -> Process.exit(runner, :kill) end,
        fn runner -> GenServer.stop(runner, :shutdown) end,
        fn runner -> Runner.park(runner) end
      ]

      for ending <- endings do
        {runner, monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :wait end)
        assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
        worker = worker(runner)
        watching = Process.monitor(worker)

        ending.(runner)
        assert_receive {:DOWN, ^monitor, :process, ^runner, _reason}, @wait
        assert_receive {:DOWN, ^watching, :process, ^worker, :killed}, @wait
      end
    end

    test "is the one process that a runner is linked to" do
      {runner, _monitor, _program} = start(~S|ask("a")|, effect: fn _request -> :wait end)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert Process.info(runner, :links) == {:links, [worker(runner)]}
      assert Process.info(worker(runner), :links) == {:links, [runner]}
    end

    test "is not where a command of the host fails" do
      program = Script.compile!(~S|raises("no")|, dialect: Toolbox)

      {:ok, runner} =
        started(Flow, [owner: self()], program: program, context: Toolbox.context())

      assert_receive {:outcome, ^runner, {:error, error}}, @wait
      assert error.reason == :command_failed
    end

    # A run pays what it owes with the steps of its next calls. The text costs
    # 60,000 steps, which are 1,200 slices here. The worker pays them with one
    # call, so the runner hears of one slice, and not of 1,200 that did no work.
    test "pays the steps that it owes in one call, and not slice by slice" do
      source = ~S"""
      ask("go")
      size = byte_size(String.duplicate("0123456789abcdef", 60_000))
      ask("done")
      size
      """

      {runner, _monitor, _program} = start(source, [effect: fn _request -> :wait end], slice: 50)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      :ok = :sys.statistics(runner, true)
      assert Runner.reply(runner, 1, "now") == :ok
      assert_receive {:effect, ^runner, %Request{id: 2}}, @wait

      {:ok, statistics} = :sys.statistics(runner, :get)
      assert Runner.info(runner).steps > 60_000
      assert statistics[:messages_in] < 20
    end
  end

  describe "a message to the runner" do
    defp informed do
      fn
        {:answer, id, answer} -> {:reply, id, answer}
        {:event, event, value} -> {:signal, event, value}
        :park -> :park
        {:stop, reason} -> {:stop, reason}
        :odd -> :maybe
        _other -> :noreply
      end
    end

    test "can answer the request of the run" do
      {runner, _monitor, _program} =
        start(~S|ask("a") <> "!"|, effect: fn _request -> :wait end, info: informed())

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      send(runner, :something)
      send(runner, {:answer, 7, "a request that is not there"})
      send(runner, {:answer, 1, "yes"})
      assert_receive {:info, ^runner, :something}, @wait
      assert_receive {:outcome, ^runner, {:done, "yes!"}}, @wait
    end

    test "can tell the run an event" do
      source = ~S|ask("a")| <> @handlers

      {runner, _monitor, _program} =
        start(source, effect: fn _request -> :wait end, info: informed())

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      send(runner, {:event, :tick, 3})
      assert_receive {:outcome, ^runner, {:done, 6}}, @wait
    end

    test "can park the run, and can stop the runner" do
      for {message, reason} <- [{:park, :normal}, {{:stop, :shutdown}, :shutdown}] do
        {runner, monitor, _program} =
          start(~S|ask("a")|, effect: fn _request -> :wait end, info: informed())

        assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
        send(runner, message)
        ended(runner, monitor, reason)
        refute_received {:outcome, ^runner, _outcome}
      end
    end

    test "is the exit of a process that the runner is linked to" do
      {runner, _monitor, _program} =
        start(~S|ask("a")|, effect: fn _request -> :wait end, info: informed())

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      {:links, links} = Process.info(runner, :links)
      refute self() in links
      spawn(fn -> Process.link(runner) && exit(:the_work_is_over) end)
      assert_receive {:info, ^runner, {:EXIT, _pid, :the_work_is_over}}, @wait
      assert %{status: :waiting} = Runner.info(runner)
    end

    test "with an event that the dialect does not have, or an odd result, is a mistake of the host" do
      for {message, words} <- [
            {{:event, :hangup, 1}, "this dialect has no event :hangup"},
            {:odd, "handle_info/2 gives {:noreply, state}"}
          ] do
        log =
          capture_log(fn ->
            {runner, monitor, _program} =
              start(~S|ask("a")|, effect: fn _request -> :wait end, info: informed())

            assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
            send(runner, message)

            assert_receive {:DOWN, ^monitor, :process, ^runner,
                            {%ArgumentError{} = error, _stack}},
                           @wait

            assert error.message =~ words
          end)

        assert log =~ words
      end
    end

    test "is logged and dropped by a runner without a callback for it" do
      program = Script.compile!(~S|ask("a")|, dialect: Tools)
      {:ok, runner} = started(Plain, self(), program: program, context: @context)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait

      log =
        capture_log(fn ->
          send(runner, {:hello, "there"})
          assert %{status: :waiting} = Runner.info(runner)
        end)

      assert log =~
               "Ampule.RunnerTest.Plain has no handle_info/2, and its runner got: {:hello, \"there\"}"
    end

    test "that is the exit of a linked process ends a runner without a callback for it" do
      program = Script.compile!(~S|ask("link")|, dialect: Tools)

      log =
        capture_log(fn ->
          {:ok, runner} = started(Plain, self(), program: program, context: @context)
          monitor = Process.monitor(runner)
          assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
          ended(runner, monitor, :the_linked_process_failed)
        end)

      assert log =~ "the_linked_process_failed"
    end
  end

  describe "starting a runner" do
    setup do
      {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      %{program: program}
    end

    test "raises for a mistake in the options", %{program: program} do
      start = fn opts -> started(Flow, [owner: self()], opts) end

      for {opts, words} <- [
            {[], "a runner needs the program of its run, as the option :program"},
            {[program: :none], "the option :program takes a program"},
            {[program: program, memory: 0],
             "the option :memory takes a whole number of 1864 or more, got: 0"},
            {[program: program, memory: 7],
             "the option :memory takes a whole number of 1864 or more, got: 7"},
            {[program: program, memory: 1_863],
             "the option :memory takes a whole number of 1864 or more, got: 1863"},
            {[program: program, slice: 1.5],
             "the option :slice takes a whole number of 1 or more, got: 1.5"},
            {[program: program, max_events: -1],
             "the option :max_events takes a whole number of 0 or more"},
            {[program: program, watchdog: 0], "the option :watchdog takes"},
            {[program: program, sign: 7], "the option :sign takes"},
            {[program: program, metadata: [a: 1]], "the option :metadata takes a map"},
            {[program: program, colour: :red], "unknown keys [:colour]"},
            {[program: program, snapshot: 5], "the option :snapshot takes a binary"},
            {[program: program, snapshot: "x", context: %{}],
             "the option :context cannot be given with :snapshot"},
            {[program: program, snapshot: "x", entry: :main],
             "the option :entry cannot be given with :snapshot"},
            {[program: program, snapshot: "x", limits: [steps: 1]], ":steps is not a limit"},
            {[program: program, context: %{who: 1}],
             "this dialect has no context, and the option :context has :who"},
            {[program: program, entry: :main], "so a run takes no option :entry"},
            {[program: program, limits: [steps: 1]], ":steps is not a limit"}
          ] do
        error = assert_raise ArgumentError, fn -> start.(opts) end
        assert error.message =~ words
      end
    end

    test "raises for a module that is no runner", %{program: program} do
      error = assert_raise ArgumentError, fn -> started(String, [], program: program) end

      assert error.message ==
               "String has no init/1. A module for a runner has `use Ampule.Runner`, " <>
                 "handle_effect/2 and handle_outcome/2"

      error = assert_raise ArgumentError, fn -> started(No.Such.Module, [], program: program) end
      assert error.message == "there is no module No.Such.Module"
    end

    test "gives what init/1 says", %{program: program} do
      assert started(Transient, :stop, program: program) == {:error, :not_today}

      capture_log(fn ->
        assert {:error, {%ArgumentError{} = error, _stack}} =
                 started(Transient, :odd, program: program)

        assert error.message == "init/1 gives {:ok, state} or {:stop, reason}, got: :neither"
      end)
    end

    test "takes the options of a GenServer", %{program: program} do
      name = {:global, {__MODULE__, System.unique_integer([:positive])}}
      source = Script.compile!(~S|ask("a")|, dialect: Tools)
      flow = [owner: self(), effect: fn _request -> :wait end]
      opts = [program: source, context: @context, name: name]

      assert {:ok, runner} = started(Flow, flow, opts)
      assert started(Flow, flow, opts) == {:error, {:already_started, runner}}
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert %{status: :waiting, program: hash} = Runner.info(name)
      assert hash == source.hash
      assert Runner.reply(name, 1, "by name") == :ok
      assert_receive {:outcome, ^runner, {:done, "by name"}}, @wait

      assert {:ok, runner} = started(Flow, [owner: self()], program: program, hibernate_after: 5)
      assert_receive {:outcome, ^runner, {:done, 3}}, @wait
    end

    test "is linked to the one who starts it with start_link/3, and not with start/3" do
      program = Script.compile!(~S|ask("a")|, dialect: Tools)
      flow = [owner: self(), effect: fn _request -> :wait end]
      opts = [program: program, context: @context]

      {:ok, linked} = Runner.start_link(Flow, flow, opts)
      {:ok, free} = started(Flow, flow, opts)
      {:links, links} = Process.info(self(), :links)
      assert linked in links
      refute free in links
      assert Runner.park(linked) |> elem(0) == :ok
      assert Runner.park(free) |> elem(0) == :ok
    end
  end

  describe "under a supervisor, a runner" do
    test "has the child_spec of a process that is not started again" do
      assert Flow.child_spec(:arg) ==
               %{id: Flow, start: {Flow, :start_link, [:arg]}, restart: :temporary}

      assert Transient.child_spec(:arg) ==
               %{id: :the_one, start: {Transient, :start_link, [:arg]}, restart: :transient}
    end

    test "runs, ends, and is gone" do
      supervisor = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
      program = Script.compile!(~S|ask("a")|, dialect: Tools)
      flow = [owner: self(), effect: fn _request -> :wait end]
      child = {Flow, {flow, [program: program, context: @context]}}

      {:ok, first} = DynamicSupervisor.start_child(supervisor, child)
      {:ok, second} = DynamicSupervisor.start_child(supervisor, child)
      assert_receive {:effect, ^first, %Request{id: 1}}, @wait
      assert_receive {:effect, ^second, %Request{id: 1}}, @wait
      assert %{active: 2} = DynamicSupervisor.count_children(supervisor)

      # One run comes to its end, and the other fails: neither is started again.
      assert Runner.reply(first, 1, "yes") == :ok
      Process.exit(worker(second), :sabotage)
      assert_receive {:outcome, ^first, {:done, "yes"}}, @wait
      assert_receive {:outcome, ^second, {:error, %{reason: :worker_failed}}}, @wait
      wait_until(fn -> DynamicSupervisor.count_children(supervisor).active == 0 end)
      refute_received {:effect, _runner, _request}
    end

    test "is ended with its supervisor, and its worker with it" do
      supervisor = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
      program = Script.compile!(~S|ask("a")|, dialect: Tools)
      flow = [owner: self(), effect: fn _request -> :wait end]
      opts = [program: program, context: @context, metadata: %{test: self()}]

      {:ok, runner} = DynamicSupervisor.start_child(supervisor, {Flow, {flow, opts}})
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      watching = Process.monitor(worker(runner))

      :ok = DynamicSupervisor.terminate_child(supervisor, runner)
      assert_receive {:DOWN, ^watching, :process, _worker, :killed}, @wait

      assert_receive {:telemetry, [:ampule, :runner, :stop], _measured,
                      %{outcome: :stopped, reason: nil}},
                     @wait
    end
  end

  describe "telemetry" do
    test "tells what a run does" do
      source = ~S"""
      review("this")
      ask("that")

      on :tick, seconds do
        seconds
      end
      """

      answers = fn
        %Request{effect: :review} -> {:reply, :approved}
        %Request{effect: :ask} -> :wait
      end

      {runner, monitor, program} =
        start(source, [effect: answers], metadata: %{test: self(), call: "c-1"})

      assert_receive {:effect, ^runner, %Request{id: 2}}, @wait
      assert Runner.signal(runner, :tick, 3) == :ok
      assert_receive {:outcome, ^runner, {:done, 3}}, @wait
      ended(runner, monitor)
      assert_receive {:savepoint, ^runner, snapshot}

      common = %{runner: runner, module: Flow, program: program.hash, test: self(), call: "c-1"}
      events = telemetry()

      assert [
               {[:start], start, start_meta},
               {[:savepoint], savepoint, savepoint_meta},
               {[:effect, :start], review, review_meta},
               {[:effect, :stop], reviewed, reviewed_meta},
               {[:effect, :start], ask, ask_meta},
               {[:event], event, event_meta},
               {[:effect, :stop], given_up, given_up_meta},
               {[:stop], stop, stop_meta}
             ] = events

      assert %{system_time: time} = start
      assert_in_delta time, System.system_time(), System.convert_time_unit(60, :second, :native)
      assert start_meta == Map.put(common, :snapshot, false)

      assert savepoint == %{bytes: byte_size(snapshot)}
      assert savepoint_meta == common

      assert %{system_time: _time, steps: steps} = review
      assert steps > 0
      assert review_meta == Map.merge(common, %{effect: :review, id: 1, savepoint: true})
      assert %{duration: duration} = reviewed
      assert duration >= 0

      assert reviewed_meta ==
               Map.merge(common, %{effect: :review, id: 1, savepoint: true, answered: true})

      assert %{steps: more} = ask
      assert more > steps
      assert ask_meta == Map.merge(common, %{effect: :ask, id: 2, savepoint: false})

      assert event == %{held: 0}
      assert event_meta == Map.merge(common, %{event: :tick, taken: true})

      assert given_up_meta ==
               Map.merge(common, %{effect: :ask, id: 2, savepoint: false, answered: false})

      assert %{duration: _duration} = given_up

      assert %{duration: whole, steps: total} = stop
      assert whole >= duration
      assert total > more
      assert stop_meta == Map.merge(common, %{outcome: :done, reason: nil})
    end

    test "tells how long an event was held, and which were not taken" do
      gate = gate()
      source = ~s|hold("#{gate}")\nask("first")| <> @handlers
      {runner, monitor, _program} = start(source, [], max_events: 2, metadata: %{test: self()})

      assert_receive {:held, worker}, @wait
      assert Runner.signal(runner, :tick, 1) == :ok
      assert Runner.signal(runner, :tick, 2) == :ok
      assert Runner.signal(runner, :tick, 3) == {:error, :full}
      Process.sleep(20)
      send(worker, :release)
      assert_receive {:outcome, ^runner, {:done, 2}}, @wait
      ended(runner, monitor)

      assert [
               {[:start], _start, _meta},
               {[:event], %{held: 0}, %{event: :tick, taken: false}},
               {[:event], %{held: held}, %{event: :tick, taken: true}},
               {[:event], %{held: left}, %{event: :tick, taken: false}},
               {[:stop], _stop, %{outcome: :done}}
             ] = telemetry()

      # Both were held through the sleep of the test. The second came later
      # and was held until the runner ended, so neither is the longer one by rule.
      assert System.convert_time_unit(held, :native, :millisecond) >= 20
      assert System.convert_time_unit(left, :native, :millisecond) >= 20
    end

    test "tells how a runner ended" do
      endings = [
        {"1 <> 2", [], {:error, :not_text}},
        {~S|ask("a")|, [effect: fn _request -> :park end], {:parked, nil}},
        {"hang()", [], {:error, :stalled}},
        {~S|[log("a"), log("b"), log("c")]|, [effect: fn _request -> {:reply, :ok} end],
         {:paused, {:quota, :log}}}
      ]

      for {source, flow, {outcome, reason}} <- endings do
        {runner, monitor, _program} =
          start(source, flow, watchdog: 100, metadata: %{test: self()})

        ended(runner, monitor)
        events = telemetry()
        assert {[:stop], %{duration: _duration, steps: _steps}, meta} = List.last(events)
        assert {meta.runner, meta.outcome, meta.reason} == {runner, outcome, reason}
      end
    end

    test "says that a run was taken up from a snapshot" do
      {runner, monitor, program} = start(@review, effect: fn _request -> :park end)
      assert_receive {:savepoint, ^runner, snapshot}, @wait
      ended(runner, monitor)

      flow = [owner: self(), effect: fn _request -> :wait end]
      opts = [program: program, snapshot: snapshot, metadata: %{test: self()}]
      {:ok, second} = started(Flow, flow, opts)
      monitor = Process.monitor(second)
      assert_receive {:effect, ^second, %Request{id: 1}}, @wait
      assert {:ok, again} = Runner.park(second)
      ended(second, monitor)

      assert [
               {[:start], _start, %{snapshot: true, runner: ^second}},
               {[:effect, :start], _asked, %{effect: :review, id: 1}},
               {[:effect, :stop], _closed, %{effect: :review, answered: false}},
               {[:savepoint], %{bytes: bytes}, _meta},
               {[:stop], _stop, %{outcome: :parked}}
             ] = telemetry()

      assert bytes == byte_size(again)
    end
  end

  # The telemetry events that this process was sent, in their order, without
  # the first two parts of their names.
  defp telemetry(events \\ []) do
    receive do
      {:telemetry, [:ampule, :runner | name], measurements, metadata} ->
        telemetry([{name, measurements, metadata} | events])
    after
      0 -> Enum.reverse(events)
    end
  end

  describe "the program of a run" do
    test "is not copied into the processes of the run" do
      functions = Enum.map_join(1..2_000, "\n", &"def f#{&1}(a), do: a + #{&1}")

      {runner, _monitor, program} =
        start(functions <> "\nask(\"a\")", effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert :erts_debug.flat_size(program) * 8 > 1_000_000

      for process <- [runner, worker(runner)] do
        {:memory, bytes} = Process.info(process, :memory)
        assert bytes < 200_000
      end
    end

    test "is asked of the runner by one who has an answer, when the storage has lost it" do
      {runner, _monitor, program} =
        start(~S|ask("lost") <> "!"|, effect: fn _request -> :wait end)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait

      _erased = :persistent_term.erase({Programs, program.id})
      assert Programs.fetch(program.id) == nil
      assert Runner.reply(runner, 1, "found") == :ok
      assert_receive {:outcome, ^runner, {:done, "found!"}}, @wait
    end

    test "is told from a program that does the same and is not the same" do
      source = "x = 1\nask(\"a\") <> x"
      one = Script.compile!(source, dialect: Tools)
      moved = Script.compile!("\n\n" <> source, dialect: Tools)
      other = Script.compile!(source, dialect: Toolbox)
      assert one.hash == moved.hash and one.hash == other.hash
      assert Enum.uniq([one.id, moved.id, other.id]) == [one.id, moved.id, other.id]

      # Each run has the places of its own text, and the dialect of its own program.
      for {program, line} <- [{one, 2}, {moved, 4}, {one, 2}] do
        {runner, _monitor, _program} = start(program, effect: fn _request -> {:reply, "b"} end)
        assert_receive {:outcome, ^runner, {:error, error}}, @wait
        assert {error.reason, error.report.at.line} == {:not_text, line}
      end

      {:ok, runner} = started(Flow, [owner: self()], program: other, context: Toolbox.context())
      assert_receive {:effect, ^runner, %Request{effect: :ask}}, @wait
      assert_receive {:outcome, ^runner, {:error, %{reason: :not_text}}}, @wait
    end

    test "needs the application of Ampule" do
      assert Process.whereis(Programs) != nil
      assert {:ok, _apps} = Application.ensure_all_started(:ampule)
    end
  end

  defp wait_until(condition, tries \\ 500) do
    cond do
      condition.() -> :ok
      tries == 0 -> flunk("waited for something that did not happen")
      true -> Process.sleep(2) && wait_until(condition, tries - 1)
    end
  end
end
