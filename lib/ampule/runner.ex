defmodule Ampule.Runner do
  @moduledoc ~S"""
  A process that owns a run.

  The functions of `Ampule` are all that a test or a notebook needs: they take a run and
  give a run. An application needs somebody who holds the run while it is active, who
  asks the application for its effects, who keeps events until the run can take them,
  and who ends a run that takes too much memory or does not come back. That is a
  runner. A module of the host says what the effects do:

      defmodule MyPBX.CallFlow do
        use Ampule.Runner

        def start_link(call) do
          Ampule.Runner.start_link(__MODULE__, call,
            program: MyPBX.Dialplans.program(call.to),
            context: %{caller: call.from}
          )
        end

        @impl true
        def handle_effect(%Ampule.Request{effect: :lookup, args: [user]}, call) do
          {:reply, MyPBX.Directory.find(user), call}
        end

        def handle_effect(%Ampule.Request{effect: :ring, args: [phone]} = request, call) do
          MyPBX.Phones.ring(phone, self(), request.id)
          {:wait, call}
        end

        @impl true
        def handle_outcome(outcome, call) do
          MyPBX.Calls.finished(call, outcome)
          {:stop, call}
        end
      end

  `use Ampule.Runner` makes the module a child that a supervisor can start, as
  `use GenServer` does, with `restart: :temporary`: a run that failed is not started
  again by itself, because it would do the same again. The options of `use` are those
  of `Supervisor.child_spec/2`.

      DynamicSupervisor.start_child(MyPBX.Calls, {MyPBX.CallFlow, call})

  ## Two processes

  ```text
  supervisor of the host
  └── the runner      the state of the host, the events that are held, the watchdog
      └── the worker  the run and the interpreter, under a limit on memory
  ```

  The callbacks run in the runner. The script runs in the worker, and so do the
  commands of the dialect. The worker has a limit on its memory (`:memory`). A script
  or a command that takes more ends the worker and nothing else, and the run ends with
  the error `:out_of_memory`. A worker that does not report for some time (`:watchdog`),
  as with a command that does not return, is ended as well, and the run ends with the
  error `:stalled`. Both errors have a report with the place where the run stood when
  the worker reported last.

  The program is not copied into these processes. A runner puts its program into
  storage that all processes share, and takes it out some time after the last run of
  it has ended. A run that waits therefore costs two small processes, whatever the size
  of its script: some 20 KB when it has just come to its wait, and 9 KB two seconds
  later, and with them what the run holds in its variables and what its request holds.

  That storage is `:persistent_term`, for which the VM has a fixed amount of room: 1 GB,
  unless it is started with another (`+MIscs`, in megabytes). So the programs of the
  runners take a part of it at the most: 256 MB and 10,000 programs, or what the host
  says, and never more than a quarter of that room:

      config :ampule, shared_bytes: 512 * 1024 * 1024, shared_programs: 50_000

  A program counts there as the bytes of a copy of it and the bytes of its texts,
  which is what it takes, or a little more.

  A program that there is no room for is not stored. Its runs do what the others do,
  and each of them has a copy of the program in its two processes. The copy of the
  worker counts towards `:memory`. A run whose program is larger as a copy than
  `:memory` allows cannot work, so nothing is copied for it: the run ends with the
  error `:out_of_memory` as soon as its runner has started, and a snapshot of such a
  program is refused with `{:snapshot, :out_of_memory}`.

  A program is not stored for a host that has more programs with a run than fit, or
  that makes programs faster than they are taken out. The room is one for all the
  runners of the VM, and who comes first has it. A program is on its way out when it
  has had no run for a minute or two, and the programs on their way out go one at a
  time, a second apart: taking one out makes the VM look through the memory of every
  process, which is 0.2 ms of processor time for each megabyte that the processes
  hold. A host with little memory in its processes can set a shorter time, in
  milliseconds, with `config :ampule, shared_pace: 100`. The event
  `[:ampule, :programs, :full]` tells of a program that was not stored.

  Where the VM does not say how full its room is, nothing is stored, and every run has
  its copy.

  ## Effects

  When the script calls an effect, `c:handle_effect/2` is given the request.

  - `{:reply, answer, state}` answers it, and the run goes on.
  - `{:wait, state}` leaves the run waiting. The answer comes later, from any process,
    with `reply/3` and the number of the request, `request.id`.
  - `{:park, state}` ends the runner and leaves the run as it was stored last. See below.

  An answer is checked like the answer that `Ampule.resume/3` is given: it must be
  plain data of the type that the effect declares, or the run ends with the error
  `:bad_answer`.

  ## Events

  `signal/3` tells the run that something has happened, with an event that the dialect
  declares. A run that waits takes it at once: its request is given up, and the handler
  of the script for that event takes over (`Ampule.signal/4`). A run that is working
  takes it when it next comes to a wait, before the host is asked for the effect of
  that wait. Until then the runner holds it, with up to `:max_events` others.

  ## Savepoints and parked runs

  A dialect marks the effects at which a run is to be stored with `savepoint: true`.
  When a run comes to one, `c:handle_savepoint/2` is given the run as a binary, before
  `c:handle_effect/2` is asked for the effect. The host stores it.

  A run that was stored needs no process while it waits. `{:park, state}` ends the
  runner, and a new runner takes the run up from the binary, with the option
  `:snapshot`, a minute or a month later, in this VM or in another. It asks
  `c:handle_effect/2` again for the request that the run was waiting for, with the same
  number, and for what the run asks after it. So a host that parks runs makes its
  effects safe to ask for twice, by remembering the run and `request.id`:

      def handle_effect(%Ampule.Request{effect: :review, id: id}, document) do
        case MyApp.Reviews.decision(document, id) do
          nil ->
            MyApp.Reviews.ask(document, id)
            {:park, document}

          decision ->
            {:reply, decision, document}
        end
      end

  `park/2` does the same from outside, for a run of any dialect, when a node is to be
  taken down: the run is stored at its next wait, and its runner ends.

  ## Budgets

  A run that has used up its steps, or the quota of an effect, is not over.
  `c:handle_outcome/2` is given `{:paused, :budget}` or `{:paused, {:quota, effect}}`,
  and can let the run go on with `{:grant, [steps: 1_000_000], state}`, which takes what
  `Ampule.grant/2` takes.

  A grant that `Ampule.grant/2` refuses ends the runner with its `ArgumentError`. It
  refuses one for a run that cannot be given more, as its documentation says. So a module
  that grants at every pause counts what it has given, and answers `{:stop, state}` at a
  number of its own.

  ## Looking into a run

  Three things give a run as a binary to look into, as `Ampule.dump/2` makes it. With
  `Ampule.load/3` and `Ampule.details/2` one sees every call that had not returned, with
  the values of its variables.

  - `c:handle_failed/2` is given a run that ended with an error, at the place where it
    failed. Such a run cannot go on.
  - `c:handle_paused/2` is given a run that has used up a budget. It can go on: a host
    that gives the run up can load it later, add to its budget and start a runner with it.
  - `snapshot/2` asks for the run from outside, at any time, and the run goes on.

  A module without the first two gets nothing, and its runs are not written out. Both
  are called before `c:handle_outcome/2`, which is told what happened. So what the first
  puts into the state is there for the second:

      def handle_failed(snapshot, call) do
        {:ok, %{call | failure: MyPBX.Failures.store(call.id, snapshot)}}
      end

      def handle_outcome({:error, error}, call) do
        MyPBX.Calls.failed(call, error.message, call.failure)
        {:stop, call}
      end

  A run that holds more parts than its limit `:value_parts` allows is not written out,
  and neither callback is called for it. The same goes for a run of which nothing is
  left but the error: one whose worker was ended, and one that did not start because its
  context was refused. So a state has a value for a run without a snapshot.

  The worker writes the run out, within its limit `:memory`. For a run that holds nearly
  as much as may be written that takes 16 to 24 MB for a moment. The error of a run that
  failed is safe by then: a worker that has no memory left for the snapshot costs the
  snapshot and not the error. A run that is paused, or that somebody asks for, is lost
  with its worker, and ends with the error `:out_of_memory`. With the default for
  `:memory` there is room.

  These snapshots hold the values of the script, with whatever personal data is in them.

  ## Telemetry

  A runner reports what it does with `:telemetry`. Durations are in the `:native` unit
  of time. Every event has this metadata: `:runner`, the process; `:module`, the module
  of the host; `:program`, the hash of the program; and what the option `:metadata` gave.

  | Event | Measurements | More metadata |
  |---|---|---|
  | `[:ampule, :runner, :start]` | `:system_time` | `:snapshot`, whether the run was taken up from one |
  | `[:ampule, :runner, :stop]` | `:duration`, `:steps` | `:outcome`: `:done`, `:error`, `:paused`, `:parked` or `:stopped`. `:reason`: the reason of the error, or which budget, or `nil` |
  | `[:ampule, :runner, :effect, :start]` | `:system_time`, `:steps` | `:effect`, `:id`, `:savepoint` |
  | `[:ampule, :runner, :effect, :stop]` | `:duration` | the same, and `:answered`: `false` for a request that was given up |
  | `[:ampule, :runner, :savepoint]` | `:bytes` | |
  | `[:ampule, :runner, :kept]` | `:bytes` | for a run that `c:handle_failed/2` or `c:handle_paused/2` is for: `:status`, which is `:failed` or `:paused`, and `:result`: `:ok`, or `:too_large` for one that was not written, or `:lost` for a failed one whose worker ended while it wrote |
  | `[:ampule, :runner, :event]` | `:held`, how long the runner kept it | `:event`, and `:taken`: `false` for one that was refused, and for one that the run did not come to |

  The storage of the programs has one event, with metadata of its own:

  | Event | Measurements | Metadata |
  |---|---|---|
  | `[:ampule, :programs, :full]` | `:bytes`, the size of the program that was not stored, and `:stored`, the bytes of the programs that are | `:why`: `:programs` for their number, `:bytes` for the limit of the storage, `:area` for the room of the VM, `:no_reading` where the VM does not say how full it is |

  ## Examples

      iex> defmodule MyApp.Greeting do
      ...>   use Ampule.Dialect
      ...>   defeffect ask(question :: text(max: 100)) :: text(max: 100)
      ...> end
      iex> defmodule MyApp.Greeter do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(%Ampule.Request{effect: :ask}, owner), do: {:reply, "Ada", owner}
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, owner) do
      ...>     send(owner, outcome)
      ...>     {:stop, owner}
      ...>   end
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|"hello " <> ask("your name?")|, MyApp.Greeting)
      iex> {:ok, _runner} = Ampule.Runner.start_link(MyApp.Greeter, self(), program: program)
      iex> receive do
      ...>   outcome -> outcome
      ...> end
      {:done, "hello Ada"}

  """

  alias Ampule.Error
  alias Ampule.Program
  alias Ampule.Request
  alias Ampule.Runner.Programs
  alias Ampule.Runner.Server

  @typedoc "A runner: its process identifier, or a name it was started with."
  @type runner :: GenServer.server()

  @typedoc "What the host keeps in a runner. It is given to every callback."
  @type state :: term

  @typedoc ~S"""
  How a run stands when the host is told.

  - `{:done, value}`: the script has ended, and this is its result.
  - `{:error, error}`: the run ended with an error. Next to the reasons that
    `Ampule.Error` lists, a runner gives `:out_of_memory` and `:stalled` for a run that it
    ended, and `:worker_failed` for a run whose process was ended by somebody else.
  - `{:paused, :budget}` and `{:paused, {:quota, effect}}`: the run has used up its steps,
    or the quota of this effect, and can go on when it is granted more.
  """
  @type outcome ::
          {:done, term}
          | {:error, Error.t()}
          | {:paused, :budget | {:quota, effect :: atom}}

  @typedoc ~S"""
  An option of `start_link/3` and `start/3`.

  - `:program`: the program to run. It is the one option that must be given.
  - `:context`, `:entry`, `:limits`: for a new run, as `Ampule.run/2` takes them.
  - `:snapshot`: a run to take up, as `c:handle_savepoint/2` or `park/2` gave it, in place
    of `:context` and `:entry`. A snapshot that is signed with the key of the runner has
    the limits of its run. One that is not is held to the limits of the dialect, and to
    those of `:limits` when a host gave the run others, as `Ampule.load/3` does. A run
    that was started with `keep_failed: true` goes on without that, and the snapshots
    that the runner makes do not say it: in a runner, `c:handle_failed/2` takes its place.
  - `:sign`: a key, as a binary. The runner signs the snapshots that it makes with it
    (`Ampule.dump/2`).
  - `:verify`: the key that the snapshot of `:snapshot` must be signed with
    (`Ampule.load/3`). Without it, that is the key of `:sign`.
  - `:memory`: the most memory that the worker may take, in bytes. The default is
    67,108,864, which is what a run with the default limits can need. The least is the
    size of the smallest process of the VM, some 2 KB.
  - `:watchdog`: how long the worker may work without a report, in milliseconds, or
    `:infinity`. The default is 2,000.
  - `:slice`: the number of steps after which a worker that is working reports. The
    default is 100,000, which takes some milliseconds.
  - `:max_events`: how many events the runner holds for a run that is working. The
    default is 32.
  - `:metadata`: a map that goes into the metadata of every telemetry event.
  - `:name`, `:timeout`, `:debug`, `:spawn_opt`, `:hibernate_after`: as
    `GenServer.start_link/3` takes them. Without `:hibernate_after`, a runner hibernates
    after a second without a message.
  """
  @type option ::
          {:program, Program.t()}
          | {:context, map | keyword}
          | {:entry, term}
          | {:limits, keyword}
          | {:snapshot, binary}
          | {:sign, binary}
          | {:verify, binary}
          | {:memory, pos_integer}
          | {:watchdog, pos_integer | :infinity}
          | {:slice, pos_integer}
          | {:max_events, non_neg_integer}
          | {:metadata, map}
          | GenServer.option()

  @typedoc ~S"""
  What `start_link/3` gives. A snapshot that is no run of the program is the error
  `{:snapshot, why}`, with the reasons of `t:Ampule.load_error/0`, and with
  `:out_of_memory`, `:stalled` or `:crashed` for a snapshot that the worker could not read,
  and `:failed` for a run that had failed, which cannot go on.
  """
  @type on_start :: {:ok, pid} | :ignore | {:error, {:already_started, pid} | term}

  @doc ~S"""
  Makes the state that the callbacks are given, from the second argument of
  `start_link/3`. It runs in the runner, before the run starts.

  `{:stop, reason}` ends the runner with that reason, and nothing of the run happens.
  A module that uses `Ampule.Runner` has this callback already: the argument is the
  state.
  """
  @callback init(arg :: term) :: {:ok, state} | {:stop, reason :: term}

  @doc ~S"""
  Does what a script asks for, or says who will.

  - `{:reply, answer, state}`: the answer, with which the run goes on.
  - `{:wait, state}`: the answer comes later, with `reply/3` and `request.id`.
  - `{:park, state}`: the runner ends, and the run is left as it was stored last.
  - `{:stop, reason, state}`: the runner ends with that reason.

  It runs in the runner, which does nothing else in the meantime: what takes long is
  better started here and answered later.
  """
  @callback handle_effect(Request.t(), state) ::
              {:reply, answer :: term, state}
              | {:wait, state}
              | {:park, state}
              | {:stop, reason :: term, state}

  @doc ~S"""
  Stores a run that has come to a savepoint.

  The binary is what `Ampule.dump/2` makes. A runner that is started with it as
  `:snapshot` goes on from this place. A module without this callback gets no
  snapshots, and its runs are not written out at their savepoints.
  """
  @callback handle_savepoint(snapshot :: binary, state) ::
              {:ok, state} | {:stop, reason :: term, state}

  @doc ~S"""
  Takes a run that has ended with an error, to be looked into.

  The binary is what `Ampule.dump/2` makes of a run that failed. `Ampule.load/3` reads it,
  `Ampule.where/1` gives the report of its error, and `Ampule.details/2` what it held. It
  cannot go on, so it is nothing to put in the place of the last savepoint.

  `c:handle_outcome/2` is told of the error after this. A module without this callback gets
  no such snapshots, and its runs are not written out when they fail. Neither is a run
  that is too large, or whose worker is gone: see "Looking into a run" above.
  """
  @callback handle_failed(snapshot :: binary, state) :: {:ok, state}

  @doc ~S"""
  Takes a run that has used up its steps or the quota of an effect.

  The binary is what `Ampule.dump/2` makes of a run that is paused. One can look into it,
  for instance to see which loop does not end, and it can go on: with `Ampule.load/3`,
  `Ampule.grant/2` and `Ampule.dump/2` it becomes a snapshot that another runner takes up.

  `c:handle_outcome/2` is told after this, and adds to the budget or gives the run up. A
  run that uses up what was added is given to this callback again. A module without it
  gets no such snapshots.
  """
  @callback handle_paused(snapshot :: binary, state) :: {:ok, state}

  @doc ~S"""
  Is told how a run has ended, or that it has used up a budget.

  `{:stop, state}` ends the runner. For a run that is paused,
  `{:grant, grants, state}` adds to its budget and lets it go on, with what
  `Ampule.grant/2` takes: `steps: 1_000_000`, or `quota: [send_mail: 10]`.
  """
  @callback handle_outcome(outcome, state) :: {:stop, state} | {:grant, keyword, state}

  @doc ~S"""
  Takes a message that the runner was sent and does not know.

  So a host can start work in `c:handle_effect/2` that reports to the runner with a
  message, or set a timer for a deadline.

  - `{:noreply, state}`
  - `{:reply, request_id, answer, state}`: answers the request with that number, when
    the run still waits for it.
  - `{:signal, event, value, state}`: tells the run an event, as `signal/3` does.
  - `{:park, state}` and `{:stop, reason, state}`: as for `c:handle_effect/2`.

  A runner traps exits. With this callback it is given the exits of the processes that
  it is linked to, as `{:EXIT, pid, reason}`. Without it, such an exit ends the runner
  unless the reason is `:normal`, and other messages are logged and dropped.
  """
  @callback handle_info(message :: term, state) ::
              {:noreply, state}
              | {:reply, request_id :: pos_integer, answer :: term, state}
              | {:signal, event :: atom, value :: term, state}
              | {:park, state}
              | {:stop, reason :: term, state}

  @optional_callbacks handle_savepoint: 2, handle_failed: 2, handle_paused: 2, handle_info: 2

  @doc false
  defmacro __using__(opts) do
    quote location: :keep, bind_quoted: [opts: opts] do
      @behaviour Ampule.Runner

      @doc false
      @spec child_spec(term) :: Supervisor.child_spec()
      def child_spec(arg) do
        default = %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}, restart: :temporary}
        Supervisor.child_spec(default, unquote(Macro.escape(opts)))
      end

      @doc false
      @impl Ampule.Runner
      def init(arg), do: {:ok, arg}

      defoverridable child_spec: 1, init: 1
    end
  end

  # A runner that has had nothing to do for a second gives back the memory that
  # its work left behind, and so does its worker.
  @settle_ms 1_000

  @defaults [
    program: nil,
    context: %{},
    entry: nil,
    limits: [],
    snapshot: nil,
    sign: nil,
    verify: nil,
    memory: 64 * 1024 * 1024,
    watchdog: 2_000,
    slice: 100_000,
    max_events: 32,
    metadata: %{}
  ]

  @doc ~S"""
  Starts a runner for a run, linked to the calling process.

  `module` has the callbacks, and `arg` is what its `c:init/1` is given. The run is a new
  one of the program, or the one of the option `:snapshot`. See `t:option/0`.

  The options are checked in the calling process, and so is the context: it is taken
  into the run before any process is started. A mistake of the host in them raises
  `ArgumentError`, as with `Ampule.run/2`. A context with a value that the dialect does
  not take is no such mistake: the runner starts, and `c:handle_outcome/2` is told of
  the error.

  ## Examples

      iex> defmodule MyApp.Sum do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(_request, owner), do: {:stop, :no_effects, owner}
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, owner) do
      ...>     send(owner, {:sum, outcome})
      ...>     {:stop, owner}
      ...>   end
      ...> end
      iex> dialect = %Ampule.Dialect{context: [price: {:integer, 0, 1_000}]}
      iex> {:ok, program} = Ampule.compile("@price * 2", dialect)
      iex> {:ok, _runner} =
      ...>   Ampule.Runner.start_link(MyApp.Sum, self(), program: program, context: %{price: 21})
      iex> receive do
      ...>   {:sum, outcome} -> outcome
      ...> end
      {:done, 42}
      iex> {:ok, _runner} =
      ...>   Ampule.Runner.start_link(MyApp.Sum, self(), program: program, context: %{price: "21"})
      iex> receive do
      ...>   {:sum, {:error, error}} -> error.reason
      ...> end
      :bad_context
      iex> Ampule.Runner.start_link(MyApp.Sum, self(), program: program, snapshot: "no run")
      {:error, {:snapshot, :not_a_snapshot}}

  """
  @spec start_link(module, term, [option]) :: on_start
  def start_link(module, arg, opts) when is_atom(module) and is_list(opts),
    do: launch(:start_link, module, arg, opts)

  @doc ~S"""
  Starts a runner like `start_link/3`, without a link to the calling process.

  ## Examples

      iex> defmodule MyApp.Answer do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(_request, owner), do: {:stop, :no_effects, owner}
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, owner) do
      ...>     send(owner, {:answer, outcome})
      ...>     {:stop, owner}
      ...>   end
      ...> end
      iex> {:ok, program} = Ampule.compile("6 * 7", %Ampule.Dialect{})
      iex> {:ok, _runner} = Ampule.Runner.start(MyApp.Answer, self(), program: program)
      iex> receive do
      ...>   {:answer, outcome} -> outcome
      ...> end
      {:done, 42}

  """
  @spec start(module, term, [option]) :: on_start
  def start(module, arg, opts) when is_atom(module) and is_list(opts),
    do: launch(:start, module, arg, opts)

  defp launch(how, module, arg, opts) do
    {server, opts} = Keyword.split(opts, [:name, :timeout, :debug, :spawn_opt, :hibernate_after])
    server = Keyword.put_new(server, :hibernate_after, @settle_ms)
    given = Keyword.keys(opts)
    opts = Keyword.validate!(opts, @defaults)
    program = program!(opts[:program])
    callbacks!(module)

    config = %{
      memory: whole!(:memory, opts[:memory], least_memory()),
      watchdog: watchdog!(opts[:watchdog]),
      slice: whole!(:slice, opts[:slice], 1),
      max_events: whole!(:max_events, opts[:max_events], 0),
      sign: key!(:sign, opts[:sign]),
      savepoints: function_exported?(module, :handle_savepoint, 2),
      failed: function_exported?(module, :handle_failed, 2),
      paused: function_exported?(module, :handle_paused, 2),
      info: function_exported?(module, :handle_info, 2)
    }

    metadata = metadata!(opts[:metadata])
    placed = Programs.place(program)

    # The runner is handed the program once: inside the run, when there is one.
    # A program that the storage has no room for is copied on its way there, so
    # one that is too large for the worker does not go.
    job = placed |> elem(1) |> job!(opts, given) |> Server.fitting(placed, config.memory)
    apply(GenServer, how, [Server, {module, arg, job, config, metadata}, server])
  end

  defp program!(%Program{} = program), do: program

  defp program!(nil),
    do: raise(ArgumentError, "a runner needs the program of its run, as the option :program")

  defp program!(other) do
    raise ArgumentError,
          "the option :program takes a program, as Ampule.compile/3 gives it, " <>
            "got: #{shown(other)}"
  end

  defp callbacks!(module) do
    missing =
      with {:module, ^module} <- Code.ensure_loaded(module) do
        Enum.find([init: 1, handle_effect: 2, handle_outcome: 2], fn {name, arity} ->
          not function_exported?(module, name, arity)
        end)
      end

    case missing do
      nil ->
        :ok

      {:error, _why} ->
        raise ArgumentError, "there is no module #{inspect(module)}"

      {name, arity} ->
        raise ArgumentError,
              "#{inspect(module)} has no #{name}/#{arity}. A module for a runner has " <>
                "`use Ampule.Runner`, handle_effect/2 and handle_outcome/2"
    end
  end

  # A new run is made here, in the process that starts the runner: a mistake in
  # the options is raised where it was made, and the context has passed the door
  # before it is handed to another process.
  defp job!(program, opts, given) do
    case opts[:snapshot] do
      nil ->
        case Ampule.start(program, Keyword.take(opts, [:context, :entry, :limits])) do
          {:ok, run} -> {:run, run}
          {:error, %Error{} = error, _run} -> {:failed, error, Program.without_code(program)}
        end

      snapshot when is_binary(snapshot) ->
        fresh = Enum.find([:context, :entry], &(&1 in given))

        if fresh do
          raise ArgumentError,
                "a run that is taken up from a snapshot has its context and its place " <>
                  "already, so the option #{inspect(fresh)} cannot be given with :snapshot"
        end

        # A mistake in the limits is one of the host, whatever the snapshot holds.
        _checked = Ampule.Limits.new(opts[:limits])
        key = key!(:verify, opts[:verify]) || key!(:sign, opts[:sign])
        {:load, snapshot, program, key, opts[:limits]}

      other ->
        raise ArgumentError,
              "the option :snapshot takes a binary, as handle_savepoint/2 was given it, " <>
                "got: #{shown(other)}"
    end
  end

  defp whole!(_option, value, least) when is_integer(value) and value >= least, do: value

  defp whole!(option, value, least) do
    raise ArgumentError,
          "the option #{inspect(option)} takes a whole number of #{least} or more, " <>
            "got: #{shown(value)}"
  end

  # The smallest process of this VM. With less than that the VM starts no
  # process, and with less than a word it set no limit at all: a script held
  # 150 MB under a limit of 7 bytes.
  defp least_memory do
    {:min_heap_size, words} = :erlang.system_info(:min_heap_size)
    words * :erlang.system_info(:wordsize)
  end

  defp watchdog!(:infinity), do: :infinity
  defp watchdog!(time) when is_integer(time) and time > 0, do: time

  defp watchdog!(other) do
    raise ArgumentError,
          "the option :watchdog takes a number of milliseconds above 0 or :infinity, " <>
            "got: #{shown(other)}"
  end

  defp key!(_option, nil), do: nil
  defp key!(_option, key) when is_binary(key) and byte_size(key) > 0, do: key

  defp key!(option, _other) do
    raise ArgumentError,
          "the option #{inspect(option)} takes a key, as a binary that is not empty"
  end

  defp metadata!(metadata) when is_map(metadata), do: metadata

  defp metadata!(other),
    do: raise(ArgumentError, "the option :metadata takes a map, got: #{shown(other)}")

  defp shown(term), do: inspect(term, limit: 5, printable_limit: 60)

  @doc ~S"""
  Answers a request that a run waits for.

  It is for a request that `c:handle_effect/2` left waiting with `{:wait, state}`.
  `request_id` is the number of that request, `request.id`. Any process can answer.

  The answer is checked in the calling process, before it is sent: a value of any size
  is measured there, and the runner is sent what the door let in, or that it was
  refused. A refused answer ends the run with the error `:bad_answer`, as with
  `Ampule.resume/3`, and the result here is `:ok` all the same: the answer was taken.

  Gives `{:error, :not_waiting}` when the run does not wait for this request: it was
  answered already, or given up for an event. Gives `{:error, :not_running}` when there
  is no such runner any more.

  ## Examples

      iex> defmodule MyApp.Doorbell do
      ...>   use Ampule.Dialect
      ...>   defeffect ring(phone :: text(max: 32)) :: :answered | :busy
      ...> end
      iex> defmodule MyApp.Porter do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(%Ampule.Request{effect: :ring} = request, owner) do
      ...>     send(owner, {:ringing, self(), request.id})
      ...>     {:wait, owner}
      ...>   end
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, owner) do
      ...>     send(owner, {:over, outcome})
      ...>     {:stop, owner}
      ...>   end
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|{"rang", ring("desk")}|, MyApp.Doorbell)
      iex> {:ok, _runner} = Ampule.Runner.start_link(MyApp.Porter, self(), program: program)
      iex> {runner, id} =
      ...>   receive do
      ...>     {:ringing, runner, id} -> {runner, id}
      ...>   end
      iex> Ampule.Runner.reply(runner, id + 1, :answered)
      {:error, :not_waiting}
      iex> Ampule.Runner.reply(runner, id, :answered)
      :ok
      iex> receive do
      ...>   {:over, outcome} -> outcome
      ...> end
      {:done, {"rang", :answered}}

  """
  @spec reply(runner, pos_integer, term) :: :ok | {:error, :not_waiting | :not_running}
  def reply(runner, request_id, answer) when is_integer(request_id) do
    with {:ok, id, limits} <- call(runner, {:door, :reply, request_id}),
         {:ok, door} <- door(runner, id) do
      call(runner, {:reply, request_id, Ampule.admit(door, limits, answer)})
    end
  end

  @doc ~S"""
  Tells a run that something has happened.

  The event is one that the dialect declares with `Ampule.Dialect.defevent/1`, and the
  value is the one that comes with it. A run that waits takes the event at once. A run
  that is working takes it at its next wait, and the runner holds it until then. What
  the script does with it is described at `Ampule.signal/4`.

  The value is checked in the calling process, like the answer of `reply/3`. Raises
  `ArgumentError` for an event that the dialect does not have.

  Gives `{:error, :full}` when the runner holds as many events as it may, and
  `{:error, :not_running}` when there is no such runner any more, or when it is about to
  end.

  ## Examples

      iex> defmodule MyApp.Line do
      ...>   use Ampule.Dialect
      ...>   defevent hangup(cause :: :caller_left | :network)
      ...>   defeffect ring(phone :: text(max: 32)) :: :answered | :busy
      ...> end
      iex> defmodule MyApp.Operator do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(%Ampule.Request{effect: :ring}, owner) do
      ...>     send(owner, {:ringing, self()})
      ...>     {:wait, owner}
      ...>   end
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, owner) do
      ...>     send(owner, {:over, outcome})
      ...>     {:stop, owner}
      ...>   end
      ...> end
      iex> source = ~S\"""
      ...> ring("desk")
      ...>
      ...> on :hangup, cause do
      ...>   {"gone", cause}
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Line)
      iex> {:ok, _runner} = Ampule.Runner.start_link(MyApp.Operator, self(), program: program)
      iex> runner =
      ...>   receive do
      ...>     {:ringing, runner} -> runner
      ...>   end
      iex> Ampule.Runner.signal(runner, :hangup, :caller_left)
      :ok
      iex> receive do
      ...>   {:over, outcome} -> outcome
      ...> end
      {:done, {"gone", :caller_left}}

  """
  @spec signal(runner, atom, term) :: :ok | {:error, :full | :not_running}
  def signal(runner, event, value \\ nil) when is_atom(event) do
    with {:ok, id, limits} <- call(runner, {:door, :signal}),
         {:ok, door} <- door(runner, id) do
      :ok = Ampule.declared!(door, event)
      call(runner, {:signal, event, Ampule.admit(door, limits, value)})
    end
  end

  @doc ~S"""
  Stores a run at its next wait and ends its runner.

  A run that waits is written out at once, and one that is working when it comes to
  its next wait, before the host is asked for the effect of that wait. The snapshot is
  handed to `c:handle_savepoint/2`, when the module has that callback, and it is the
  result here. A runner that is started with it as `:snapshot` goes on from there, and
  asks for the request that the run waits for.

  The events that the runner holds for the run at that moment are not in the snapshot.
  They are lost with the runner, and telemetry reports each with `taken: false`.

  Gives `{:error, :ended}` when the run came to its end first, and
  `{:error, :not_running}` when there is no such runner any more. When the time is over,
  the call exits as `GenServer.call/3` does, and the run is parked all the same when it
  comes to a wait.

  ## Examples

      iex> defmodule MyApp.Desk do
      ...>   use Ampule.Dialect
      ...>   defeffect review(text :: text(max: 1_000)) :: :approved | :rejected
      ...> end
      iex> defmodule MyApp.Clerk do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(%Ampule.Request{effect: :review}, {owner, nil}) do
      ...>     send(owner, {:asked, self()})
      ...>     {:wait, {owner, nil}}
      ...>   end
      ...>
      ...>   def handle_effect(%Ampule.Request{effect: :review}, {owner, decision}),
      ...>     do: {:reply, decision, {owner, decision}}
      ...>
      ...>   @impl true
      ...>   def handle_outcome(outcome, {owner, decision}) do
      ...>     send(owner, {:over, outcome})
      ...>     {:stop, {owner, decision}}
      ...>   end
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|{"the plan", review("the plan")}|, MyApp.Desk)
      iex> {:ok, _runner} = Ampule.Runner.start_link(MyApp.Clerk, {self(), nil}, program: program)
      iex> runner =
      ...>   receive do
      ...>     {:asked, runner} -> runner
      ...>   end
      iex> {:ok, snapshot} = Ampule.Runner.park(runner)
      iex> Ampule.Runner.park(runner)
      {:error, :not_running}
      iex> {:ok, _runner} =
      ...>   Ampule.Runner.start_link(MyApp.Clerk, {self(), :approved},
      ...>     program: program,
      ...>     snapshot: snapshot
      ...>   )
      iex> receive do
      ...>   {:over, outcome} -> outcome
      ...> end
      {:done, {"the plan", :approved}}

  """
  @spec park(runner, timeout) :: {:ok, binary} | {:error, :ended | :not_running}
  def park(runner, timeout \\ :infinity), do: call(runner, :park, timeout)

  @doc ~S"""
  Gives the run as it is now, as a binary, and lets it go on.

  It is for looking into a run that is at work, or that waits for longer than it should:
  `Ampule.load/3` reads the binary, and `Ampule.details/2` says what the run holds. A run
  that waits is written at once. One that is working is written after the slice that it
  is in (`:slice`), which is some milliseconds, or when the command of the dialect
  returns that it is in.

  The snapshot is like any other, so a runner can be started with it as `:snapshot`. The
  run goes on here as well, and then both ask their host for the effects that follow.

  Gives `{:error, :too_large}` when the run holds more parts at that moment than its limit
  `:value_parts` allows. It goes on, and can be asked for again. Gives `{:error, :ended}`
  when the runner ended before the run was written, and `{:error, :not_running}` when
  there is no such runner any more. When the time is over, the call exits as
  `GenServer.call/3` does.

  ## Examples

      iex> defmodule MyApp.Endless do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(_request, state), do: {:wait, state}
      ...>
      ...>   @impl true
      ...>   def handle_outcome(_outcome, state), do: {:stop, state}
      ...> end
      iex> source = "def count(n), do: count(n + 1)\ncount(0)"
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      iex> {:ok, runner} =
      ...>   Ampule.Runner.start_link(MyApp.Endless, nil,
      ...>     program: program,
      ...>     limits: [run_steps: 1_000_000_000]
      ...>   )
      iex> {:ok, snapshot} = Ampule.Runner.snapshot(runner)
      iex> {:ok, run} = Ampule.load(snapshot, program, limits: [run_steps: 1_000_000_000])
      iex> {:ok, details} = Ampule.details(run)
      iex> [%{in: "count/1", variables: [%{name: "n", value: n}]}, _main] = details.calls
      iex> is_integer(n)
      true
      iex> GenServer.stop(runner)
      iex> Ampule.Runner.snapshot(runner)
      {:error, :not_running}

  """
  @spec snapshot(runner, timeout) ::
          {:ok, binary} | {:error, :too_large | :ended | :not_running}
  def snapshot(runner, timeout \\ :infinity), do: call(runner, :snapshot, timeout)

  @doc ~S"""
  Says how a run stands.

  - `:status`: `:working`, or `:waiting` for the answer to a request.
  - `:request`: the request that it waits for, or `nil`.
  - `:steps`: the steps it had used when its worker reported last.
  - `:events`: how many events the runner holds for it.
  - `:program`: the hash of its program.

  Gives `{:error, :not_running}` when there is no such runner any more.

  ## Examples

      iex> defmodule MyApp.Pause do
      ...>   use Ampule.Dialect
      ...>   defeffect wait_for(what :: text(max: 32)) :: :ok
      ...> end
      iex> defmodule MyApp.Waiter do
      ...>   use Ampule.Runner
      ...>
      ...>   @impl true
      ...>   def handle_effect(_request, owner) do
      ...>     send(owner, {:waiting, self()})
      ...>     {:wait, owner}
      ...>   end
      ...>
      ...>   @impl true
      ...>   def handle_outcome(_outcome, owner), do: {:stop, owner}
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|wait_for("the bus")|, MyApp.Pause)
      iex> {:ok, _runner} = Ampule.Runner.start_link(MyApp.Waiter, self(), program: program)
      iex> runner =
      ...>   receive do
      ...>     {:waiting, runner} -> runner
      ...>   end
      iex> info = Ampule.Runner.info(runner)
      iex> {info.status, info.request.effect, info.request.args, info.events}
      {:waiting, :wait_for, ["the bus"], 0}
      iex> info.program == program.hash
      true
      iex> GenServer.stop(runner)
      iex> Ampule.Runner.info(runner)
      {:error, :not_running}

  """
  @spec info(runner) ::
          %{
            status: :working | :waiting,
            request: Request.t() | nil,
            steps: non_neg_integer,
            events: non_neg_integer,
            program: binary
          }
          | {:error, :not_running}
  def info(runner), do: call(runner, :info)

  # What a value is checked against: what the dialect of the program of a
  # runner shares, and the dialect. It comes from the program in the shared
  # storage, where it costs nothing. Should the storage not have the program,
  # the runner is asked for these two, and not for the program, which it would
  # have to copy for every answer.
  defp door(runner, id) do
    case Programs.fetch(id) do
      %Program{} = program -> {:ok, Ampule.door(program)}
      nil -> call(runner, :door)
    end
  end

  # A runner that is gone is no reason to end the process that asks: runs end
  # while answers and events are on their way.
  defp call(runner, request, timeout \\ 5_000) do
    GenServer.call(runner, request, timeout)
  catch
    :exit, {reason, {GenServer, :call, _args}}
    when reason in [:noproc, :normal, :shutdown, :killed] ->
      {:error, :not_running}

    :exit, {{:shutdown, _why}, {GenServer, :call, _args}} ->
      {:error, :not_running}
  end
end
