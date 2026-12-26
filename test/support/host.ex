defmodule Ampule.Test.Host do
  @moduledoc ~S"""
  A host for the effects of `Ampule.Test.Toolbox`, whose answers depend on nothing but
  the request.

  Each effect is also a function here, which gives what the host answers. A test that
  lets Elixir evaluate a script imports them, and then Elixir calls a function where
  the script asks the host.

  ## Examples

      iex> program = Ampule.Test.Script.compile!(~S|ask("who?") <> "!"|, dialect: Ampule.Test.Toolbox)
      iex> outcome = Ampule.run(program, context: Ampule.Test.Toolbox.context())
      iex> {:done, "re: who?!", _run} = Ampule.drive(outcome, &Ampule.Test.Host.reply/1)

  """

  alias Ampule.Request

  @doc """
  The answer to a request, in the form that `Ampule.drive/3` takes.

  ## Examples

      iex> Ampule.Test.Host.reply(%Ampule.Request{id: 1, effect: :pick, args: [2, 10]})
      {:reply, 6}

  """
  @spec reply(Request.t()) :: {:reply, term}
  def reply(%Request{} = request), do: {:reply, answer(request)}

  @doc """
  The answer to a request, as `Ampule.resume/3` takes it.

  ## Examples

      iex> Ampule.Test.Host.answer(%Ampule.Request{id: 1, effect: :ask, args: ["who?"]})
      "re: who?"

  """
  @spec answer(Request.t()) :: term
  def answer(%Request{effect: effect, args: args}), do: apply(__MODULE__, effect, args)

  @doc """
  Answers every request of a run, until the script has ended, has failed or is paused.

  ## Examples

      iex> program = Ampule.Test.Script.compile!("pick(1, 3) + pick(5)", dialect: Ampule.Test.Toolbox)
      iex> outcome = Ampule.run(program, context: Ampule.Test.Toolbox.context())
      iex> {:done, 54, _run} = Ampule.Test.Host.drive(outcome)

  """
  @spec drive(Ampule.outcome()) :: Ampule.outcome()
  def drive(outcome), do: Ampule.drive(outcome, &reply/1)

  @doc """
  Like `drive/1`, and raises the quota of an effect whenever a run has used it up, so
  that only the steps of the run can pause it.

  ## Examples

      iex> source = ~S|[notify("a"), notify("b"), notify("c"), notify("d")]|
      iex> program = Ampule.Test.Script.compile!(source, dialect: Ampule.Test.Toolbox)
      iex> outcome = Ampule.run(program, context: Ampule.Test.Toolbox.context())
      iex> {:paused, {:quota, :notify}, _run} = Ampule.Test.Host.drive(outcome)
      iex> {:done, [:ok, :ok, :ok, :ok], _run} = Ampule.Test.Host.finish(outcome)

  """
  @spec finish(Ampule.outcome()) :: Ampule.outcome()
  def finish(outcome) do
    case drive(outcome) do
      {:paused, {:quota, effect}, run} ->
        run |> Ampule.grant(quota: [{effect, 3}]) |> Ampule.continue() |> finish()

      other ->
        other
    end
  end

  @doc "What the host answers to a question."
  @spec ask(String.t()) :: String.t()
  def ask(question), do: "re: " <> question

  @doc "The number in the middle."
  @spec pick(integer, integer) :: integer
  def pick(low, high \\ 100), do: div(low + high, 2)

  @doc "Always works."
  @spec notify(String.t(), String.t()) :: :ok
  def notify(_to, _message \\ "hello"), do: :ok

  @doc "Approves every document that has something in it."
  @spec review(map, String.t()) :: {:approved, String.t()} | {:rejected, String.t()}
  def review(document, group \\ "editors") do
    if map_size(document) > 0, do: {:approved, group}, else: {:rejected, "empty"}
  end

  @doc "Nothing to say."
  @spec checkpoint() :: nil
  def checkpoint, do: nil

  @doc "Gives back what it is handed."
  @spec fetch(value) :: value when value: term
  def fetch(what), do: what
end
