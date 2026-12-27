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
          | {:waiting, {id :: pos_integer, effect :: atom, args :: [term]},
             steps :: non_neg_integer, report :: String.t()}
          | {:paused, :slice | :budget | {:quota, atom}, steps :: non_neg_integer,
             report :: String.t()}
          | {:error, reason :: atom, steps :: non_neg_integer, report :: String.t()}

  @branching ~S"""
  def kind(n) when is_integer(n) and n < 0, do: :negative
  def kind(0), do: :zero
  def kind(n) when n in 1..9 when n == 100, do: :small
  def kind(_), do: :other

  def sum([], total), do: total
  def sum([first | rest], total), do: sum(rest, total + first)

  def frame(<<len, body::binary-size(len), rest::binary>>), do: {body, rest}
  def frame(_), do: :short

  limit = pick(2, 6)
  double = &(&1 * 2)
  add = &add/2
  kinds = [kind(-1), kind(0), kind(limit), kind(100), kind(50)]

  label =
    cond do
      limit > 10 -> raise "limit #{limit} is too high"
      limit in 1..5 and @settings.retries > 0 -> "low"
      true -> "none"
    end

  found =
    with {:ok, name} <- {:ok, ask("name?")},
         size when size > 3 <- byte_size(name),
         <<first, _::binary>> <- name do
      {first, size}
    else
      :error -> :none
      _ -> :short
    end

  missed =
    with {:ok, value} <- :error do
      value
    else
      :error -> unless limit > 100, do: :none
      other when other === @level -> :level
    end

  span = 1..limit//2
  options = [a: 1, b: 2]
  check = fn
    %{size: size} when size > 5 -> :large
    %{size: _} -> :little
    _ -> :unknown
  end

  {frame(<<3, "abcdef">>), frame(<<9>>), kinds, label, found, missed, span.last, options[:b],
   double.(add.(1, 2)), sum([1, 2, 3] -- [2], 0), @level in [1, 2, 3], check.(%{size: 9}),
   <<limit::16, "!">>}
  """

  @doc """
  A script for `Ampule.Test.Toolbox` that goes through every construct that
  branches: guards, functions and function values with several clauses, `cond`,
  `unless`, `with` with and without a match, `&`, ranges, `in`, `--`, access, and
  `<<>>` as a value and as a pattern. With the answers of `Ampule.Test.Host` it
  ends with `branching_result/0`.
  """
  @spec branching() :: String.t()
  def branching, do: @branching

  @doc "What the script of `branching/0` ends with."
  @spec branching_result() :: tuple
  def branching_result do
    kinds = for name <- ~w(negative zero small small other), do: %Ampule.Symbol{name: name}

    {{"abc", "def"}, %Ampule.Symbol{name: "short"}, kinds, "low", {?r, 9},
     %Ampule.Symbol{name: "none"}, 4, 2, 6, 4, true, %Ampule.Symbol{name: "large"}, <<0, 4, "!">>}
  end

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

  With `answer:` and a function that gives the answer to a request, a run that waits
  is answered and goes on in the same way. The other options go to `Ampule.run/2`.

  ## Examples

      iex> program = Ampule.Test.Script.compile!("1 + 2 + 3")
      iex> {:done, 6, run} = Ampule.Test.Script.in_slices(program, [1, 2])
      iex> run.steps
      6

  """
  @spec in_slices(Program.t(), [pos_integer, ...], keyword) :: Ampule.outcome()
  def in_slices(%Program{} = program, [first | rest] = slices, opts \\ []) do
    {answer, opts} = Keyword.pop(opts, :answer)
    go_on(Ampule.run(program, [steps: first] ++ opts), rest, slices, answer)
  end

  @doc """
  Lets an outcome go on in calls of the given numbers of steps, as `in_slices/3` does
  from the start. The function gives the answer to a request, and can be `nil` for a
  run that is to stay where it waits.
  """
  @spec go_on(
          Ampule.outcome(),
          [pos_integer],
          [pos_integer, ...],
          (Ampule.Request.t() -> term) | nil
        ) ::
          Ampule.outcome()
  def go_on(outcome, [], slices, answer), do: go_on(outcome, slices, slices, answer)

  def go_on({:paused, :slice, run}, [steps | rest], slices, answer),
    do: go_on(Ampule.continue(run, steps: steps), rest, slices, answer)

  def go_on({:waiting, request, run}, [steps | rest], slices, answer) when answer != nil,
    do: go_on(Ampule.resume(run, answer.(request), steps: steps), rest, slices, answer)

  def go_on(outcome, _rest, _slices, _answer), do: outcome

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
  What a term takes in bytes: in memory, and as a copy.

  In memory a part that is used in several places is there once. A copy has it
  every time: a copy is what another process gets that the term is sent to, what
  a process is started with, and what a table keeps. So a term can be small in
  memory and very large as a copy, and a test that has to show that something can
  be sent looks at both. A text of more than 64 bytes is kept outside the term,
  and is in neither number. A constant of a module takes nothing in memory, and
  a copy has it.

  ## Examples

      iex> pair = List.to_tuple(Enum.to_list(1..2))
      iex> Ampule.Test.Script.weight([pair, pair, pair])
      {72, 120}

  """
  @spec weight(term) :: {memory :: non_neg_integer, copy :: non_neg_integer}
  def weight(term) do
    word = :erlang.system_info(:wordsize)
    {:erts_debug.size_shared(term) * word, :erts_debug.flat_size(term) * word}
  end

  @doc """
  Whether a program is about as large as a copy as it is in memory, without its
  dialect.

  The dialect is a constant of its module, which takes nothing in memory and
  which a copy has once. The rest may be twice as large as a copy, and five
  words more for every instruction of the patterns of the program: a pattern
  with a count has one instruction in memory for all the times that the count
  repeats it, and a copy has each of them. The patterns of a program have
  20,000 instructions at the most, so that is 0.8 MB and no more.

  And none of its texts is a piece of a longer text, which the piece would hold
  on to: the storage of the programs counts a text by its bytes. A text that was
  made by adding to it has room to grow until the VM copies it, 256 bytes or as
  much again as it is long, and that is all a text may hold on to.

  ## Examples

      iex> program = Ampule.Test.Script.compile!("x = [1, 2, 3]\\nx ++ x")
      iex> Ampule.Test.Script.light?(program)
      true

  """
  @spec light?(Ampule.Program.t()) :: boolean
  def light?(%Ampule.Program{} = program) do
    {_nodes, _functions, _library, _names, {patterns, _commands, _effects}} =
      Ampule.Program.code(program)

    instructions =
      patterns |> Tuple.to_list() |> Enum.map(&tuple_size(&1.code)) |> Enum.sum()

    held = %{program | dialect: nil}
    {memory, copy} = weight(held)

    copy <= 2 * memory + 5 * :erlang.system_info(:wordsize) * instructions and
      held |> Map.from_struct() |> texts([]) |> Enum.all?(&whole?/1)
  end

  defp whole?(text) when is_binary(text),
    do: :binary.referenced_byte_size(text) <= max(256, 2 * byte_size(text))

  defp whole?(_bits), do: true

  defp texts(term, found) when is_bitstring(term), do: [term | found]
  defp texts([head | tail], found), do: texts(tail, texts(head, found))
  defp texts(term, found) when is_tuple(term), do: texts(Tuple.to_list(term), found)
  defp texts(term, found) when is_map(term), do: texts(Map.to_list(term), found)
  defp texts(_term, found), do: found

  @doc """
  What a run that waits holds where it stands: the parts that were counted when
  it came to wait, and the words that a copy of it takes.

  A run that waits can be sent to another process, so a copy of what it holds
  must be no more than a few words for each part that was counted: 16 words is
  twice what the heaviest value takes, which is a function value in a list.

  ## Examples

      iex> program = Ampule.Test.Script.compile!(~S|{[1, 2, 3], ask("?")}|, dialect: Ampule.Test.Toolbox)
      iex> {:waiting, _request, run} = Ampule.run(program, context: Ampule.Test.Toolbox.context())
      iex> {parts, words} = Ampule.Test.Script.held(run)
      iex> parts > 5 and words <= 16 * parts
      true

  """
  @spec held(Ampule.Run.t()) :: {parts :: non_neg_integer, words :: non_neg_integer}
  def held(%Ampule.Run{status: :waiting} = run) do
    {{:wait, _id, variables, frames, _depth}, _debt} = kept = Ampule.Run.kept(run)
    {:ok, parts} = Ampule.Snapshot.measure(variables, frames, 1_000_000_000)
    {parts, :erts_debug.flat_size(kept)}
  end

  @doc """
  What a step of a script takes on this machine now, in nanoseconds: the best of
  a few runs of a loop that counts down. A test that holds something to the time
  that its steps stand for measures against this.

  ## Examples

      iex> Ampule.Test.Script.nanoseconds_of_a_step() > 0
      true

  """
  @spec nanoseconds_of_a_step() :: pos_integer
  def nanoseconds_of_a_step do
    source =
      "def down(0, sum), do: sum\ndef down(n, sum), do: down(n - 1, sum + n)\ndown(20000, 0)"

    program = compile!(source)

    times =
      for _round <- 1..5 do
        {micros, {:done, _value, run}} = :timer.tc(fn -> Ampule.run(program) end)
        div(micros * 1_000, run.steps)
      end

    max(Enum.min(times), 1)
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

  def summary({:waiting, request, run}) do
    {:waiting, {request.id, request.effect, request.args}, run.steps,
     Report.format(Ampule.where(run))}
  end

  def summary({:paused, why, run}),
    do: {:paused, why, run.steps, Report.format(Ampule.where(run))}

  def summary({:error, error, run}),
    do: {:error, error.reason, run.steps, Report.format(error.report)}

  defp describe({:done, value, _run}, _source), do: "the script ended with #{inspect(value)}"

  defp describe({:waiting, _request, run}, source),
    do: "the script waits:\n" <> Report.format(Ampule.where(run), source: source)

  defp describe({:paused, why, run}, source),
    do:
      "the script paused (#{inspect(why)}):\n" <> Report.format(Ampule.where(run), source: source)

  defp describe({:error, error, _run}, source), do: Report.format(error.report, source: source)
end
