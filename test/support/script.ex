defmodule Ampule.Test.Script do
  @moduledoc ~S"""
  Short ways to compile and run a script in a test.

  Each function fails the test with the text of the diagnostic or of the report when
  the script does something else than the test expects, so that a failing test shows
  what the script did.

  ## Examples

      iex> Ampule.Test.Script.value!("x = 20\nx * 2 + 2")
      42

      iex> Ampule.Test.Script.error!("1 + nil").reason
      :not_numbers

      iex> Ampule.Test.Script.diagnostic!("1 +").line
      1

  """

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Error
  alias Ampule.Program
  alias Ampule.Report

  @typedoc """
  What a test may keep of an outcome, send to another process or compare: the kind,
  the steps, and for the rest only text of limited size. It never holds the run.
  """
  @type summary ::
          {:done, value :: term, steps :: non_neg_integer}
          | {:paused, :slice | :budget, steps :: non_neg_integer, report :: String.t()}
          | {:error, reason :: atom, steps :: non_neg_integer, report :: String.t()}

  @doc """
  Compiles a script for the bare language, or for the dialect given with `dialect:`.
  The other options go to `Ampule.compile/3`.
  """
  @spec compile!(String.t(), keyword) :: Program.t()
  def compile!(source, opts \\ []) do
    {dialect, opts} = Keyword.pop(opts, :dialect, %Dialect{})

    case Ampule.compile(source, dialect, opts) do
      {:ok, program} ->
        program

      {:error, [diagnostic | _]} ->
        raise ExUnit.AssertionError,
          message: "the script does not compile:\n" <> Diagnostic.format(diagnostic)
    end
  end

  @doc """
  Runs a script to its end and gives its result. The script is in the bare language,
  or in the dialect given with `dialect:`. The other options go to `Ampule.run/2`.

  ## Examples

      iex> Ampule.Test.Script.value!("@price * 2", dialect: %Ampule.Dialect{context: [price: :any]}, context: %{price: 21})
      42

  """
  @spec value!(String.t(), keyword) :: term
  def value!(source, opts \\ []) do
    {dialect, opts} = Keyword.pop(opts, :dialect, %Dialect{})

    case source |> compile!(dialect: dialect) |> Ampule.run(opts) do
      {:done, value, _run} ->
        value

      other ->
        raise ExUnit.AssertionError, message: "expected a result.\n" <> describe(other, source)
    end
  end

  @doc """
  Runs a script that must fail, and gives its error. The options are those of
  `value!/2`.
  """
  @spec error!(String.t(), keyword) :: Error.t()
  def error!(source, opts \\ []) do
    {dialect, opts} = Keyword.pop(opts, :dialect, %Dialect{})

    case source |> compile!(dialect: dialect) |> Ampule.run(opts) do
      {:error, %Error{} = error, _run} ->
        error

      other ->
        raise ExUnit.AssertionError, message: "expected an error.\n" <> describe(other, source)
    end
  end

  @doc """
  Compiles a script that must be refused, and gives the diagnostic. The options are
  those of `compile!/2`.
  """
  @spec diagnostic!(String.t(), keyword) :: Diagnostic.t()
  def diagnostic!(source, opts \\ []) do
    {dialect, opts} = Keyword.pop(opts, :dialect, %Dialect{})

    case Ampule.compile(source, dialect, opts) do
      {:error, [%Diagnostic{} = diagnostic]} ->
        diagnostic

      {:ok, _program} ->
        raise ExUnit.AssertionError, message: "expected a diagnostic, but the script compiles"
    end
  end

  @doc """
  Runs a program in calls of the given numbers of steps, one after the other and
  again from the first, until it does not pause for the steps of a call any more.

  ## Examples

      iex> program = Ampule.Test.Script.compile!("1 + 2 + 3")
      iex> {:done, 6, run} = Ampule.Test.Script.in_slices(program, [1, 2])
      iex> run.steps
      6

  """
  @spec in_slices(Program.t(), [pos_integer, ...], keyword) :: Ampule.outcome()
  def in_slices(%Program{} = program, [first | rest] = slices, opts \\ []) do
    go_on(Ampule.run(program, [steps: first] ++ opts), rest, slices)
  end

  defp go_on({:paused, :slice, run}, [], slices),
    do: go_on({:paused, :slice, run}, slices, slices)

  defp go_on({:paused, :slice, run}, [steps | rest], slices),
    do: go_on(Ampule.continue(run, steps: steps), rest, slices)

  defp go_on(outcome, _rest, _slices), do: outcome

  @doc """
  Runs a function and gives the work it did with its result. The work is counted in
  reductions of the VM, which is about the number of function calls.

  A test that has to show that something stops early measures the work and not the
  time. The time depends on what else the machine is doing, and the work does not.

  ## Examples

      iex> {few, 3} = Ampule.Test.Script.work(fn -> length([1, 2, 3]) end)
      iex> {many, 100_000} = Ampule.Test.Script.work(fn -> Enum.count(1..100_000, &(&1 > 0)) end)
      iex> few < 1_000 and many > 50_000
      true

  """
  @spec work((-> result)) :: {non_neg_integer, result} when result: term
  def work(fun) when is_function(fun, 0) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, later} = Process.info(self(), :reductions)
    {later - before, result}
  end

  @doc """
  The summary of an outcome.

  ## Examples

      iex> program = Ampule.Test.Script.compile!("1 + 2")
      iex> Ampule.Test.Script.summary(Ampule.run(program))
      {:done, 3, 4}

  """
  @spec summary(Ampule.outcome()) :: summary
  def summary({:done, value, run}), do: {:done, value, run.steps}

  def summary({:paused, why, run}),
    do: {:paused, why, run.steps, Report.format(Ampule.where(run))}

  def summary({:error, error, run}),
    do: {:error, error.reason, run.steps, Report.format(error.report)}

  defp describe({:done, value, _run}, _source), do: "the script ended with #{inspect(value)}"

  defp describe({:paused, why, run}, source),
    do: "the script paused (#{why}):\n" <> Report.format(Ampule.where(run), source: source)

  defp describe({:error, error, _run}, source), do: Report.format(error.report, source: source)
end
