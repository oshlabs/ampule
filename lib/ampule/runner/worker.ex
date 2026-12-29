defmodule Ampule.Runner.Worker do
  @moduledoc false
  # The process that holds a run and runs the interpreter, for Ampule.Runner.
  #
  # It has a limit on its memory, so what a script or a command of the dialect
  # takes too much of ends this process and no other. The run stays here for as
  # long as it is active: a run that is paused holds values that have not been
  # measured, and such a value must not be sent to another process (rule 1 of
  # design 9.8). What leaves is what has passed the door on its way out, the
  # error of a run that failed, which holds text only, and numbers.
  #
  # The runner and the worker are linked, so neither outlives the other. The
  # worker therefore never ends with a reason that could hold a value: it reports
  # with a message and ends normally, and whatever is raised in here is caught
  # and reported as one atom (rule 5 of design 9.8).
  #
  # What the worker tells its runner, each as {token, report}:
  #
  #   {:loaded, limits}                  the snapshot it was started with is a run
  #   {:not_loaded, why}                 it is not, and the worker ends
  #   {:slice, steps, node}              the steps of a slice are used up, it goes on
  #   {:waiting, request, snapshot, steps, node}
  #                                      the run waits. The snapshot is there for a
  #                                      savepoint, and nil otherwise
  #   {:paused, why, snapshot, steps, node}
  #                                      a budget is used up. The snapshot is there
  #                                      for a host that takes it, or :too_large,
  #                                      and nil otherwise
  #   {:done, value, steps}              the run has ended, and so does the worker
  #   {:error, error, steps}             the same, with an error
  #   {:kept, snapshot}                  the run that has just ended with an error,
  #                                      or :too_large, for a host that takes it
  #   {:dumped, result}                  what Ampule.dump/2 gave, when asked
  #   {:snapshot, snapshot}              the run as it is now, or :too_large, when
  #                                      asked
  #   {:invalid, message}                the runner asked for something that the
  #                                      host got wrong, such as a grant
  #   :crashed                           something was raised in here
  #
  # What the runner tells a worker that waits or is paused, as {token, order}:
  #
  #   {:answer, admitted}                the answer to its request, from the door
  #   {:signal, event, admitted}         an event and its value, from the door
  #   {:grant, grants}                   more steps or requests, then go on
  #   :dump                              write the run out
  #
  # And what it tells a worker at any time, which looks for it between two slices:
  #
  #   :snapshot                          write the run out, and go on

  alias Ampule.Program
  alias Ampule.Request
  alias Ampule.Run

  @typedoc "What a worker starts with: a run, or a snapshot of one."
  @type job ::
          {:run, Run.t()}
          | {:load, snapshot :: binary, Program.t(), key :: binary | nil, limits :: keyword}

  @typedoc ~S"""
  How a worker works: the steps of a slice, the key that snapshots are signed
  with, and whether the run is written out at a savepoint, when it fails and when
  it is paused.
  """
  @type config :: %{
          slice: pos_integer,
          sign: binary | nil,
          savepoints: boolean,
          failed: boolean,
          paused: boolean
        }

  @typep state :: %{
           runner: pid,
           token: reference,
           slice: pos_integer,
           sign: binary | nil,
           savepoints: boolean,
           failed: boolean,
           paused: boolean
         }

  @doc """
  Starts a worker for the calling process, linked to it, with a limit on its
  memory in bytes. Its reports carry the token.
  """
  @spec start(reference, job, config, pos_integer) :: pid
  def start(
        token,
        job,
        %{slice: _, sign: _, savepoints: _, failed: _, paused: _} = config,
        memory
      )
      when is_reference(token) and is_integer(memory) and memory > 0 do
    state = Map.merge(config, %{runner: self(), token: token})

    options = [
      :link,
      max_heap_size: %{
        size: div(memory, :erlang.system_info(:wordsize)),
        kill: true,
        error_logger: false,
        include_shared_binaries: true
      }
    ]

    spawned(fn -> guarded(state, fn -> begin(state, job) end) end, options)
  end

  # Without :monitor among the options, what comes back is the process alone.
  @spec spawned((-> :ok), list) :: pid
  defp spawned(work, options) do
    case :erlang.spawn_opt(work, options) do
      worker when is_pid(worker) -> worker
    end
  end

  # Nothing that is raised in here may become the reason that the process ends
  # with, so nothing of it is looked at either.
  @spec guarded(state, (-> term)) :: :ok
  defp guarded(state, work) do
    _done = work.()
    :ok
  catch
    _kind, _reason -> tell(state, :crashed)
  end

  defp tell(state, report) do
    _sent = send(state.runner, {state.token, report})
    :ok
  end

  defp begin(state, {:run, %Run{} = run}), do: go_on(state, %{run | keep_failed: later(state)})

  defp begin(state, {:load, snapshot, program, key, limits}) do
    case Ampule.load(snapshot, program, verify: key, limits: limits) do
      # It can be looked into, and cannot go on.
      {:ok, %Run{status: :failed}} ->
        tell(state, {:not_loaded, :failed})

      {:ok, %Run{} = run} ->
        tell(state, {:loaded, run.limits})
        loaded(state, %{run | keep_failed: later(state)})

      {:error, why} ->
        tell(state, {:not_loaded, why})
    end
  end

  # A run that keeps what it holds when it fails writes that before its error is
  # given back. In here that could take the memory that is left, and the worker
  # would end without having told the error. So the run gives back its state, and
  # is written when the error has been told. For a host that does not take it, it
  # is not kept, whatever its snapshot says.
  defp later(%{failed: true}), do: :later
  defp later(%{failed: false}), do: false

  defp loaded(state, %Run{status: :waiting} = run) do
    tell(state, {:waiting, run.request, nil, run.steps, Run.node(run)})
    idle(state, run)
  end

  defp loaded(state, run), do: go_on(state, run)

  # A run pays what it owes with the steps of its next calls (design 8.1). The
  # worker brings those steps on top of the steps of a slice, in one call. A
  # call for every slice that is owed would do no work, and would tell the
  # runner each time that the run goes on.
  defp go_on(state, run) do
    {_machine, debt} = Run.kept(run)
    worked(state, Ampule.continue(run, steps: state.slice + debt))
  end

  defp worked(state, {:paused, :slice, run}) do
    tell(state, {:slice, run.steps, Run.node(run)})
    :ok = asked(state, run)
    go_on(state, run)
  end

  defp worked(state, {:waiting, %Request{} = request, run}) do
    tell(state, {:waiting, request, snapshot(state, request, run), run.steps, Run.node(run)})
    idle(state, run)
  end

  defp worked(state, {:paused, why, run}) do
    snapshot = if state.paused, do: written(state, run)
    tell(state, {:paused, why, snapshot, run.steps, Run.node(run)})
    idle(state, run)
  end

  defp worked(state, {:done, value, run}), do: tell(state, {:done, value, run.steps})

  defp worked(state, {:error, error, run}) do
    tell(state, {:error, error, run.steps})
    if state.failed, do: tell(state, {:kept, written(state, Ampule.keep_now(run))}), else: :ok
  end

  # Whoever asked for the run while it was working gets it between two slices.
  # The run is written once for all who asked in that time: written for each,
  # 200 questions about a run of 198 KB held the script up for 682 ms.
  defp asked(%{token: token} = state, run, ready \\ nil) do
    receive do
      {^token, :snapshot} ->
        ready = ready || written(state, run)
        tell(state, {:snapshot, ready})
        asked(state, run, ready)
    after
      0 -> :ok
    end
  end

  # A run that is paused or has failed can hold more than may be written out. It
  # is counted first, and one that is too large takes no memory for that.
  defp written(state, run) do
    case Ampule.dump(run, sign: state.sign) do
      {:ok, snapshot} -> snapshot
      {:error, _too_large} -> :too_large
    end
  end

  # A run that waits can always be written out.
  defp snapshot(%{savepoints: true} = state, %Request{savepoint: true}, run) do
    {:ok, snapshot} = Ampule.dump(run, sign: state.sign)
    snapshot
  end

  defp snapshot(_state, _request, _run), do: nil

  # A worker that has had nothing to do for a second gives back the memory that
  # its work left behind: with it, a run that waits took 8,848 bytes here, and
  # 3,824 without.
  @settle_ms 1_000

  # A run that waits is the same run until something else is told to it. So
  # the questions for it that follow each other are answered with what was
  # written for the first of them, and that is dropped with the rest of what
  # the work left behind.
  defp idle(%{token: token} = state, run, settle \\ @settle_ms, ready \\ nil) do
    receive do
      {^token, {:answer, admitted}} ->
        worked(state, Ampule.resume_admitted(run, admitted, steps: state.slice))

      {^token, {:signal, event, admitted}} ->
        worked(state, Ampule.signal_admitted(run, event, admitted, steps: state.slice))

      {^token, {:grant, grants}} ->
        granted(state, run, grants)

      {^token, :dump} ->
        tell(state, {:dumped, Ampule.dump(run, sign: state.sign)})
        idle(state, run)

      {^token, :snapshot} ->
        ready = ready || written(state, run)
        tell(state, {:snapshot, ready})
        idle(state, run, @settle_ms, ready)
    after
      settle ->
        true = :erlang.garbage_collect()
        idle(state, run, :infinity)
    end
  end

  defp granted(state, run, grants) do
    case grant(run, grants) do
      {:ok, run} ->
        go_on(state, run)

      {:invalid, message} ->
        tell(state, {:invalid, message})
        idle(state, run)
    end
  end

  # What is wrong with a grant is a mistake of the host, and the runner raises it
  # in its own process. The message is made from the options that the host gave.
  defp grant(run, grants) do
    {:ok, Ampule.grant(run, grants)}
  rescue
    error in ArgumentError -> {:invalid, error.message}
  end
end
