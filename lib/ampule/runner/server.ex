defmodule Ampule.Runner.Server do
  @moduledoc false
  # The process that owns a run, for Ampule.Runner: a GenServer that keeps the
  # state of the host, asks the callbacks of the host, holds the events and
  # watches the worker.
  #
  # The run itself is in the worker (Ampule.Runner.Worker). What this process
  # knows of it is what the worker reported last: the request that it waits for,
  # its steps, and the node at which it stood.

  use GenServer

  alias Ampule.Error
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Runner.Programs
  alias Ampule.Runner.Worker

  require Logger

  defstruct [
    :module,
    :host,
    :program,
    :limits,
    :config,
    :worker,
    :token,
    :meta,
    :born,
    # :working, the worker has something to do. :waiting, the run waits for the
    # answer to its request and the host has been asked. :dumping, the run waits
    # and the worker writes it out, to be parked. :paused, a budget is used up
    # and the host is being asked. :keeping, the run has failed and the worker
    # writes it out, for the host. :over, the run has ended.
    status: :working,
    request: nil,
    asked: nil,
    node: nil,
    steps: 0,
    events: :queue.new(),
    held: 0,
    # When the worker reported last, for the watchdog, and nil while it has
    # nothing to do.
    reported: nil,
    timer: nil,
    stalled: false,
    parking: [],
    # Who asked for the run as it is, in the order in which the worker answers.
    asking: :queue.new(),
    # The error of a run that is :keeping, which the host has not been told yet.
    error: nil,
    over: :stopped,
    reason: nil
  ]

  @typedoc ~S"""
  How a run starts: with a run, which has its program, or with a snapshot and
  the program that it is a run of. A run that cannot start has the error that
  it ends with, or why its snapshot is refused, and its program without the
  code: nothing runs it.
  """
  @type job ::
          {:run, Ampule.Run.t()}
          | {:load, snapshot :: binary, Program.t(), key :: binary | nil, limits :: keyword}
          | {:failed, Error.t() | {:snapshot, :out_of_memory}, Program.t()}

  @typedoc "The settings of a runner, from the options of Ampule.Runner.start_link/3."
  @type config :: %{
          memory: pos_integer,
          watchdog: pos_integer | :infinity,
          slice: pos_integer,
          max_events: non_neg_integer,
          sign: binary | nil,
          savepoints: boolean,
          failed: boolean,
          paused: boolean,
          info: boolean
        }

  # ------------------------------------------------------------ starting

  @impl true
  def init({module, arg, job, config, metadata}) do
    Process.flag(:trap_exit, true)
    {program, job} = taken(job, config.memory)

    case module.init(arg) do
      {:ok, host} ->
        meta = Map.merge(metadata, %{runner: self(), module: module, program: program.hash})

        begin(job, %__MODULE__{
          module: module,
          host: host,
          program: program,
          config: config,
          meta: meta,
          born: System.monotonic_time()
        })

      {:stop, reason} ->
        :ok = Programs.release()
        {:stop, reason}

      other ->
        :ok = Programs.release()
        raise ArgumentError, "init/1 gives {:ok, state} or {:stop, reason}, got: #{shown(other)}"
    end
  end

  @doc false
  # A program that the shared storage has no room for is copied into the runner
  # and into the worker. Where one copy is larger than the worker may be, the
  # run cannot work, so nothing is copied: the runner gets the program without
  # its code, and the run ends as one that the worker had no memory for. Once,
  # the copies were made before the limit of the worker was looked at, and with
  # a program of 269 MB as a copy the VM held 1.3 GB more for a moment.
  @spec fitting(job, Programs.placed(), pos_integer) :: job
  def fitting({:failed, _why, _program} = job, _placed, _memory), do: job

  def fitting(job, {:copied, program, bytes}, memory) when bytes > memory do
    why =
      case job do
        {:run, _run} -> too_large(bytes, memory)
        {:load, _snapshot, _program, _key, _limits} -> {:snapshot, :out_of_memory}
      end

    {:failed, why, Program.without_code(program)}
  end

  def fitting(job, _placed, _memory), do: job

  defp too_large(bytes, memory) do
    message =
      "the program of the run takes #{bytes} bytes as a copy, which is more than the " <>
        "#{memory} bytes that the process of a run may have, and the storage that the " <>
        "runners share had no room for it"

    report = %Report{kind: :error, message: message}
    %Error{reason: :out_of_memory, message: message, report: report}
  end

  # The program of the run and how the run starts. The program is the one of
  # the shared storage when the storage has it or has room for it, and the run
  # then has that one as well: neither process holds a copy.
  #
  # A run that cannot start has its program without the code, which is neither
  # claimed nor stored: the storage would have it in the place of the program.
  defp taken({:failed, why, program}, _memory), do: {program, {:failed, why}}

  defp taken(job, memory) do
    :ok = job |> program_of() |> Programs.claim()
    placed = job |> program_of() |> Programs.place()

    # The storage can have lost the program since the runner was started.
    case fitting(job, placed, memory) do
      {:failed, why, program} ->
        :ok = Programs.release()
        {program, {:failed, why}}

      {:run, run} ->
        {elem(placed, 1), {:run, %{run | program: elem(placed, 1)}}}

      {:load, snapshot, _program, key, limits} ->
        {elem(placed, 1), {:load, snapshot, key, limits}}
    end
  end

  defp program_of({:run, run}), do: run.program
  defp program_of({:load, _snapshot, program, _key, _limits}), do: program

  defp begin({:run, run}, state) do
    state = hire(%{state | limits: run.limits}, {:run, run})
    emit(state, [:start], %{system_time: System.system_time()}, %{snapshot: false})
    {:ok, state}
  end

  # A run that cannot start has no worker. The host hears of it like of any
  # other run that ended with an error.
  defp begin({:failed, %Error{} = error}, state) do
    emit(state, [:start], %{system_time: System.system_time()}, %{snapshot: false})
    {:ok, %{state | limits: state.program.dialect.limits}, {:continue, {:failed, error}}}
  end

  # The storage had no room for the program, and a copy of it is larger than the
  # worker may be: the snapshot is refused like one that the worker had no
  # memory to read.
  defp begin({:failed, {:snapshot, why}}, state), do: refused(state, why)

  # The snapshot is read in the worker, under its limit on memory, and the one
  # who starts the runner waits for it: a snapshot that is no run of this
  # program is an error of the start.
  defp begin({:load, snapshot, key, limits}, state) do
    state = hire(state, {:load, snapshot, state.program, key, limits})
    %{token: token, worker: worker} = state

    receive do
      {^token, {:loaded, limits}} ->
        emit(state, [:start], %{system_time: System.system_time()}, %{snapshot: true})
        {:ok, %{state | limits: limits}}

      {^token, {:not_loaded, why}} ->
        refused(state, why)

      {^token, :crashed} ->
        refused(state, :crashed)

      {:EXIT, ^worker, :killed} ->
        refused(%{state | worker: nil}, :out_of_memory)

      {:EXIT, ^worker, _reason} ->
        refused(%{state | worker: nil}, :crashed)
    after
      state.config.watchdog ->
        refused(state, :stalled)
    end
  end

  defp refused(state, why) do
    dismiss(state)
    :ok = Programs.release()
    {:error, {:snapshot, why}}
  end

  defp hire(state, job) do
    token = make_ref()
    settings = Map.take(state.config, [:slice, :sign, :savepoints, :failed, :paused])
    worker = Worker.start(token, job, settings, state.config.memory)
    watch(%{state | worker: worker, token: token, status: :working})
  end

  # The worker is killed, and what it may still have sent is dropped.
  defp dismiss(%{worker: worker}) when is_pid(worker) do
    true = Process.exit(worker, :kill)

    receive do
      {:EXIT, ^worker, _reason} -> :ok
    after
      5_000 -> :ok
    end
  end

  defp dismiss(_state), do: :ok

  @impl true
  def handle_continue({:failed, error}, state), do: ended({:error, error}, state)

  # ------------------------------------------------------------ what the worker reports

  @impl true
  def handle_info({token, report}, %{token: token} = state) when is_reference(token),
    do: reported(report, state)

  # The worker has told the error of the run, and came to its end while it wrote
  # the run out. What it told counts.
  def handle_info({:EXIT, worker, _reason}, %{worker: worker, status: :keeping} = state)
      when is_pid(worker),
      do: failed(%{state | worker: nil}, :lost)

  def handle_info({:EXIT, worker, reason}, %{worker: worker} = state) when is_pid(worker) do
    # The VM kills a process that takes more memory than it may, and so does the
    # watchdog. A kill that is not the watchdog's is taken for the first.
    state = given_up(%{state | worker: nil})

    cond do
      reason == :killed and state.stalled -> ended({:error, lost(:stalled, state)}, state)
      reason == :killed -> ended({:error, lost(:out_of_memory, state)}, state)
      true -> ended({:error, lost(:worker_failed, state)}, state)
    end
  end

  def handle_info({:watchdog, token}, %{token: token} = state) when is_reference(token) do
    now = System.monotonic_time(:millisecond)

    cond do
      state.reported == nil ->
        {:noreply, %{state | timer: nil}}

      now - state.reported >= state.config.watchdog ->
        true = Process.exit(state.worker, :kill)
        {:noreply, %{state | timer: nil, stalled: true}}

      true ->
        left = state.config.watchdog - (now - state.reported)
        {:noreply, %{state | timer: Process.send_after(self(), {:watchdog, token}, left)}}
    end
  end

  def handle_info(message, %{config: %{info: true}} = state) do
    case state.module.handle_info(message, state.host) do
      {:noreply, host} ->
        {:noreply, %{state | host: host}}

      {:reply, id, answer, host} ->
        state = %{state | host: host}

        if waits_for?(state, id),
          do: {:noreply, answered(state, admitted(state, answer))},
          else: {:noreply, state}

      {:signal, event, value, host} ->
        state = %{state | host: host}
        :ok = Ampule.declared!(state.program, event)
        {_taken, state} = signalled(state, event, admitted(state, value))
        {:noreply, state}

      {:park, host} ->
        {:stop, :normal, %{state | host: host, over: :parked}}

      {:stop, reason, host} ->
        {:stop, reason, %{state | host: host}}

      other ->
        raise ArgumentError,
              "handle_info/2 gives {:noreply, state}, {:reply, id, answer, state}, " <>
                "{:signal, event, value, state}, {:park, state} or {:stop, reason, state}, " <>
                "got: #{shown(other)}"
    end
  end

  # A runner traps exits, to learn how its worker ended. Without a callback for
  # them, the exit of another process that the runner is linked to ends the
  # runner, as it would end a process that does not trap exits.
  def handle_info({:EXIT, _pid, :normal}, state), do: {:noreply, state}
  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  def handle_info(message, state) do
    Logger.warning(fn ->
      "#{inspect(state.module)} has no handle_info/2, and its runner got: #{shown(message)}"
    end)

    {:noreply, state}
  end

  defp reported({:kept, snapshot}, %{status: :keeping} = state), do: failed(state, snapshot)
  defp reported(_crashed_or_unknown, %{status: :keeping} = state), do: failed(state, :lost)

  defp reported({:slice, steps, node}, state) do
    {:noreply, %{state | steps: steps, node: node, reported: System.monotonic_time(:millisecond)}}
  end

  defp reported({:waiting, %Request{} = request, snapshot, steps, node}, state) do
    state = rest(%{state | steps: steps, node: node, request: request, status: :waiting})

    case saved(state, snapshot) do
      {:ok, state} -> arrived(state, snapshot)
      {:stop, _reason, _state} = stop -> stop
    end
  end

  defp reported({:paused, why, snapshot, steps, node}, state) do
    state = rest(%{state | steps: steps, node: node, status: :paused})
    state = if snapshot, do: handed(state, :handle_paused, snapshot), else: state
    ended({:paused, why}, state)
  end

  defp reported({:done, value, steps}, state), do: ended({:done, value}, %{state | steps: steps})

  # The host is told of the error when the run has been written out.
  defp reported({:error, error, steps}, %{config: %{failed: true}} = state),
    do: {:noreply, watch(%{state | steps: steps, status: :keeping, error: error})}

  defp reported({:error, error, steps}, state),
    do: ended({:error, error}, %{state | steps: steps})

  # The worker answers in the order in which it was asked.
  defp reported({:snapshot, snapshot}, state) do
    {{:value, from}, asking} = :queue.out(state.asking)
    given = if is_binary(snapshot), do: {:ok, snapshot}, else: {:error, :too_large}
    :ok = GenServer.reply(from, given)
    state = %{state | asking: asking}

    if state.status == :waiting and :queue.is_empty(asking),
      do: {:noreply, rest(state)},
      else: {:noreply, watch(state)}
  end

  defp reported({:dumped, {:ok, snapshot}}, %{status: :dumping} = state) do
    case saved(rest(state), snapshot) do
      {:ok, state} -> parked(state, snapshot)
      {:stop, _reason, _state} = stop -> stop
    end
  end

  # A grant that Ampule.grant/2 does not take is a mistake in the code of the host.
  defp reported({:invalid, message}, _state), do: raise(ArgumentError, message)
  defp reported(_crashed_or_unknown, state), do: ended({:error, lost(:internal, state)}, state)

  # What is done with a run that has come to a wait: it is parked when that was
  # asked for, it is told the first event that was held for it, and otherwise
  # the host is asked for the effect.
  defp arrived(%{parking: [_ | _]} = state, snapshot) when is_binary(snapshot),
    do: parked(state, snapshot)

  defp arrived(%{parking: [_ | _]} = state, nil) do
    order(state, :dump)
    {:noreply, watch(%{state | status: :dumping})}
  end

  defp arrived(%{held: held} = state, _snapshot) when held > 0 do
    {{:value, {event, admitted, since}}, events} = :queue.out(state.events)
    waited = System.monotonic_time() - since
    emit(state, [:event], %{held: waited}, %{event: event, taken: true})
    {:noreply, told(%{state | events: events, held: held - 1}, event, admitted)}
  end

  defp arrived(state, _snapshot), do: ask(state)

  defp ask(%{request: request} = state) do
    measured = %{system_time: System.system_time(), steps: state.steps}
    emit(state, [:effect, :start], measured, about(request))
    state = %{state | asked: System.monotonic_time()}

    case state.module.handle_effect(request, state.host) do
      {:reply, answer, host} ->
        state = %{state | host: host}
        {:noreply, answered(state, admitted(state, answer))}

      {:wait, host} ->
        {:noreply, %{state | host: host}}

      {:park, host} ->
        {:stop, :normal, given_up(%{state | host: host, over: :parked})}

      {:stop, reason, host} ->
        {:stop, reason, given_up(%{state | host: host})}

      other ->
        raise ArgumentError,
              "handle_effect/2 gives {:reply, answer, state}, {:wait, state}, {:park, state} " <>
                "or {:stop, reason, state}, got: #{shown(other)}"
    end
  end

  defp saved(state, nil), do: {:ok, state}
  defp saved(%{config: %{savepoints: false}} = state, _snapshot), do: {:ok, state}

  defp saved(state, snapshot) do
    emit(state, [:savepoint], %{bytes: byte_size(snapshot)}, %{})

    case state.module.handle_savepoint(snapshot, state.host) do
      {:ok, host} ->
        {:ok, %{state | host: host}}

      {:stop, reason, host} ->
        {:stop, reason, %{state | host: host}}

      other ->
        raise ArgumentError,
              "handle_savepoint/2 gives {:ok, state} or {:stop, reason, state}, " <>
                "got: #{shown(other)}"
    end
  end

  # Whoever asked for the run while it was being parked gets the same snapshot.
  defp parked(state, snapshot) do
    asking = :queue.to_list(state.asking)
    Enum.each(state.parking ++ asking, &GenServer.reply(&1, {:ok, snapshot}))
    {:stop, :normal, given_up(%{state | parking: [], asking: :queue.new(), over: :parked})}
  end

  # The run has failed, and has been written out, was too large for that, or was
  # lost while it was written.
  defp failed(%{error: %Error{} = error} = state, snapshot),
    do: ended({:error, error}, state |> rest() |> handed(:handle_failed, snapshot))

  # Hands a run that failed or is paused to the host, when it could be written.
  defp handed(state, callback, snapshot) do
    status = if callback == :handle_failed, do: :failed, else: :paused

    if is_binary(snapshot) do
      emit(state, [:kept], %{bytes: byte_size(snapshot)}, %{status: status, result: :ok})
      %{state | host: taken_by(state.module, callback, snapshot, state.host)}
    else
      emit(state, [:kept], %{bytes: 0}, %{status: status, result: snapshot})
      state
    end
  end

  defp taken_by(module, callback, snapshot, host) do
    case apply(module, callback, [snapshot, host]) do
      {:ok, host} ->
        host

      other ->
        raise ArgumentError, "#{callback}/2 gives {:ok, state}, got: #{shown(other)}"
    end
  end

  # The host is told how the run ended, or that a budget is used up, which it
  # can add to.
  defp ended(outcome, state) do
    paused? = match?({:paused, _why}, outcome)

    case state.module.handle_outcome(outcome, state.host) do
      {:stop, host} ->
        {:stop, :normal, %{state | host: host, status: :over} |> summed(outcome)}

      {:grant, grants, host} when paused? and is_list(grants) ->
        order(state, {:grant, grants})
        {:noreply, watch(%{state | host: host, status: :working})}

      {:grant, _grants, _host} when not paused? ->
        raise ArgumentError,
              "handle_outcome/2 gave {:grant, grants, state} for a run that has ended. " <>
                "Only a run that is paused can go on"

      other ->
        raise ArgumentError,
              "handle_outcome/2 gives {:stop, state}, or {:grant, grants, state} for a run " <>
                "that is paused, got: #{shown(other)}"
    end
  end

  defp summed(state, {:done, _value}), do: %{state | over: :done}

  defp summed(state, {:error, %Error{reason: reason}}),
    do: %{state | over: :error, reason: reason}

  defp summed(state, {:paused, why}), do: %{state | over: :paused, reason: why}

  # The error of a run whose worker is gone. What is known of the place is the
  # node of the last report.
  defp lost(:internal, state) do
    message = Report.words(:internal, [], state.limits)
    %Error{reason: :internal, message: message, report: last_seen(state, message)}
  end

  defp lost(reason, state) do
    message =
      case reason do
        :out_of_memory ->
          "the run needed more memory than the #{state.config.memory} bytes that the process " <>
            "of a run may have, and was ended"

        :stalled ->
          "the run did not report for #{state.config.watchdog} ms, as with a command " <>
            "that does not return, and was ended"

        :worker_failed ->
          "the process of the run ended, and the run with it"
      end

    %Error{reason: reason, message: message, report: last_seen(state, message)}
  end

  defp last_seen(%{node: nil} = state, message),
    do: Report.build(state.program, :error, message, nil, nil)

  defp last_seen(state, message) do
    hint = "the place is where the run stood when it last reported"
    Report.build(state.program, :error, message, hint, {state.node, %{}, []})
  end

  # ------------------------------------------------------------ answers and events

  defp admitted(state, value), do: Ampule.admit(state.program, state.limits, value)

  defp waits_for?(%{status: :waiting, request: %Request{id: id}}, id), do: true
  defp waits_for?(_state, _id), do: false

  # The answer goes to the worker, and the run goes on.
  defp answered(state, admitted) do
    order(state, {:answer, admitted})
    working(settled(state, true))
  end

  # An event for a run that waits is told at once, and the request of the run is
  # given up. For a run that is working it is held, when there is room.
  defp signalled(%{status: :waiting} = state, event, admitted) do
    emit(state, [:event], %{held: 0}, %{event: event, taken: true})
    {:ok, told(state, event, admitted)}
  end

  defp signalled(%{status: status} = state, event, _admitted)
       when status in [:dumping, :keeping, :over] do
    emit(state, [:event], %{held: 0}, %{event: event, taken: false})
    {{:error, :not_running}, state}
  end

  defp signalled(%{held: held, config: %{max_events: most}} = state, event, _admitted)
       when held >= most do
    emit(state, [:event], %{held: 0}, %{event: event, taken: false})
    {{:error, :full}, state}
  end

  defp signalled(state, event, admitted) do
    events = :queue.in({event, admitted, System.monotonic_time()}, state.events)
    {:ok, %{state | events: events, held: state.held + 1}}
  end

  defp told(state, event, admitted) do
    order(state, {:signal, event, admitted})
    working(settled(state, false))
  end

  defp working(state), do: watch(%{state | status: :working, request: nil})

  # The request that the host was asked is closed: with an answer, or given up.
  defp settled(%{asked: nil} = state, _answered?), do: state

  defp settled(%{asked: since, request: request} = state, answered?) do
    measured = %{duration: System.monotonic_time() - since}
    emit(state, [:effect, :stop], measured, Map.put(about(request), :answered, answered?))
    %{state | asked: nil}
  end

  defp given_up(state), do: settled(state, false)

  defp about(%Request{} = request),
    do: %{effect: request.effect, id: request.id, savepoint: request.savepoint}

  defp order(%{worker: worker, token: token}, order) do
    _sent = send(worker, {token, order})
    :ok
  end

  # ------------------------------------------------------------ the watchdog

  # The worker has something to do from now on, and is expected to report.
  defp watch(%{config: %{watchdog: :infinity}} = state), do: state

  defp watch(%{timer: nil} = state) do
    timer = Process.send_after(self(), {:watchdog, state.token}, state.config.watchdog)
    %{state | timer: timer, reported: System.monotonic_time(:millisecond)}
  end

  defp watch(state), do: %{state | reported: System.monotonic_time(:millisecond)}

  # The worker has nothing to do. The timer is left to run out.
  defp rest(state), do: %{state | reported: nil}

  # ------------------------------------------------------------ what others ask

  @impl true
  def handle_call({:door, :reply, id}, _from, state) do
    if waits_for?(state, id),
      do: {:reply, {:ok, state.program.id, state.limits}, state},
      else: {:reply, {:error, :not_waiting}, state}
  end

  def handle_call({:door, :signal}, _from, state),
    do: {:reply, {:ok, state.program.id, state.limits}, state}

  def handle_call(:door, _from, state), do: {:reply, {:ok, Ampule.door(state.program)}, state}

  def handle_call({:reply, id, admitted}, _from, state) do
    if waits_for?(state, id),
      do: {:reply, :ok, answered(state, admitted)},
      else: {:reply, {:error, :not_waiting}, state}
  end

  def handle_call({:signal, event, admitted}, _from, state) do
    {taken, state} = signalled(state, event, admitted)
    {:reply, taken, state}
  end

  def handle_call(:park, from, %{status: :waiting} = state) do
    order(state, :dump)
    {:noreply, watch(given_up(%{state | status: :dumping, parking: [from]}))}
  end

  def handle_call(:park, from, state),
    do: {:noreply, %{state | parking: [from | state.parking]}}

  def handle_call(:snapshot, _from, %{status: :keeping} = state),
    do: {:reply, {:error, :ended}, state}

  # A worker that writes the run out to be parked has no other order to do.
  def handle_call(:snapshot, from, %{status: :dumping} = state),
    do: {:noreply, %{state | asking: :queue.in(from, state.asking)}}

  # One that works is watched already. To ask it for the run is no sign of life
  # from it: whoever asked often would keep a worker alive that never reports.
  def handle_call(:snapshot, from, state) do
    order(state, :snapshot)
    state = %{state | asking: :queue.in(from, state.asking)}
    {:noreply, if(state.status == :waiting, do: watch(state), else: state)}
  end

  def handle_call(:info, _from, state) do
    status =
      case state.status do
        :dumping -> :waiting
        :keeping -> :working
        status -> status
      end

    info = %{
      status: status,
      request: state.request,
      steps: state.steps,
      events: state.held,
      program: state.program.hash
    }

    {:reply, info, state}
  end

  # ------------------------------------------------------------ the end

  @impl true
  def terminate(_reason, state) do
    if is_pid(state.worker), do: Process.exit(state.worker, :kill)
    asking = :queue.to_list(state.asking)
    Enum.each(state.parking ++ asking, &GenServer.reply(&1, {:error, :ended}))
    :ok = Programs.release()
    now = System.monotonic_time()

    # The events that the run did not come to.
    for {event, _admitted, since} <- :queue.to_list(state.events) do
      emit(state, [:event], %{held: now - since}, %{event: event, taken: false})
    end

    measured = %{duration: now - state.born, steps: state.steps}
    emit(state, [:stop], measured, %{outcome: state.over, reason: state.reason})
    :ok
  end

  defp emit(state, event, measurements, more) do
    :telemetry.execute([:ampule, :runner | event], measurements, Map.merge(state.meta, more))
  end

  # What the host gave, for a message. It is a term of the host and never a value
  # of a script, and it is shown in part.
  defp shown(term), do: inspect(term, limit: 5, printable_limit: 60)
end
