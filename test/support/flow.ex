defmodule Ampule.Test.Flow do
  @moduledoc ~S"""
  A runner for tests: it tells its owner what it is asked, and does what the test
  says.

  Its argument is a keyword list.

  - `:owner`: the process that is told. It gets `{:effect, runner, request}`,
    `{:savepoint, runner, snapshot}`, `{:failed, runner, snapshot}`,
    `{:paused, runner, snapshot}`, `{:outcome, runner, outcome}` and
    `{:info, runner, message}`.
  - `:effect`: a function that is given a request and says what to do with it:
    `{:reply, answer}`, `:wait`, `:park` or `{:stop, reason}`. Without it, a request is
    answered as `Ampule.Test.Host` answers it.
  - `:outcome`: a function that is given an outcome and says `:stop` or
    `{:grant, grants}`. Without it, the runner stops.
  - `:info`: a function that is given a message and says `:noreply`,
    `{:reply, id, answer}`, `{:signal, event, value}`, `:park` or `{:stop, reason}`.
    Without it, nothing is done with a message.
  - `:moves`: a list that says what is done at each wait of the run, one after the
    other, in place of `:effect`. `:answer` answers as the host of the tests does.
    `{:now, event, value}` tells the run the event in place of an answer.
    `{:next, event, value}` answers, and tells the runner the event while the run
    works, so that it is held for the wait after this one. At a wait that the list
    has no move for, the owner gets `{:waiting, runner, request}` in place of
    `{:effect, runner, request}`, and the run is left waiting.

  ## Examples

      iex> program = Ampule.Test.Script.compile!(~S|ask("who?") <> "!"|, dialect: Ampule.Test.Toolbox)
      iex> {:ok, runner} =
      ...>   Ampule.Runner.start_link(Ampule.Test.Flow, [owner: self()],
      ...>     program: program,
      ...>     context: Ampule.Test.Toolbox.context()
      ...>   )
      iex> receive do
      ...>   {:effect, ^runner, request} -> {request.effect, request.args}
      ...> end
      {:ask, ["who?"]}
      iex> receive do
      ...>   {:outcome, ^runner, outcome} -> outcome
      ...> end
      {:done, "re: who?!"}

  """
  use Ampule.Runner

  alias Ampule.Request
  alias Ampule.Test.Host

  @typedoc "What a test hands to the runner."
  @type arg :: [
          owner: pid,
          effect: (Request.t() -> {:reply, term} | :wait | :park | {:stop, term}),
          outcome: (Ampule.Runner.outcome() -> :stop | {:grant, keyword}),
          info: (term ->
                   :noreply
                   | {:reply, pos_integer, term}
                   | {:signal, atom, term}
                   | :park
                   | {:stop, term}),
          moves: [move]
        ]

  @typedoc "What is done at one wait of a run."
  @type move :: :answer | {:now, atom, term} | {:next, atom, term}

  @doc "Starts the runner, for a supervisor: the argument and the options, as a pair."
  @spec start_link({arg, [Ampule.Runner.option()]}) :: Ampule.Runner.on_start()
  def start_link({arg, opts}), do: Ampule.Runner.start_link(__MODULE__, arg, opts)

  @impl true
  def init(arg) do
    {:ok,
     %{
       owner: Keyword.fetch!(arg, :owner),
       effect: Keyword.get(arg, :effect, &Host.reply/1),
       outcome: Keyword.get(arg, :outcome, fn _outcome -> :stop end),
       info: Keyword.get(arg, :info, fn _message -> :noreply end),
       moves: Keyword.get(arg, :moves)
     }}
  end

  @impl true
  def handle_effect(%Request{} = request, %{moves: nil} = state) do
    send(state.owner, {:effect, self(), request})

    case state.effect.(request) do
      {:reply, answer} -> {:reply, answer, state}
      :wait -> {:wait, state}
      :park -> {:park, state}
      {:stop, reason} -> {:stop, reason, state}
      other -> other
    end
  end

  def handle_effect(%Request{} = request, %{moves: []} = state) do
    send(state.owner, {:waiting, self(), request})
    {:wait, state}
  end

  def handle_effect(%Request{} = request, %{moves: [move | moves]} = state) do
    send(state.owner, {:effect, self(), request})
    state = %{state | moves: moves}

    case move do
      :answer ->
        {:reply, Host.answer(request), state}

      {:now, event, value} ->
        send(self(), {:flow_signal, event, value})
        {:wait, state}

      # The message is in the mailbox before the worker can report anything, so
      # the event comes to a run that is working.
      {:next, event, value} ->
        send(self(), {:flow_signal, event, value})
        {:reply, Host.answer(request), state}
    end
  end

  @impl true
  def handle_savepoint(snapshot, state) do
    send(state.owner, {:savepoint, self(), snapshot})
    {:ok, state}
  end

  @impl true
  def handle_failed(snapshot, state) do
    send(state.owner, {:failed, self(), snapshot})
    {:ok, state}
  end

  @impl true
  def handle_paused(snapshot, state) do
    send(state.owner, {:paused, self(), snapshot})
    {:ok, state}
  end

  @impl true
  def handle_outcome(outcome, state) do
    send(state.owner, {:outcome, self(), outcome})

    case state.outcome.(outcome) do
      :stop -> {:stop, state}
      {:grant, grants} -> {:grant, grants, state}
      other -> other
    end
  end

  @impl true
  def handle_info({:flow_signal, event, value}, state), do: {:signal, event, value, state}

  def handle_info(message, state) do
    send(state.owner, {:info, self(), message})

    case state.info.(message) do
      :noreply -> {:noreply, state}
      {:reply, id, answer} -> {:reply, id, answer, state}
      {:signal, event, value} -> {:signal, event, value, state}
      :park -> {:park, state}
      {:stop, reason} -> {:stop, reason, state}
      other -> other
    end
  end
end
