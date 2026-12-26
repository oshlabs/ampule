# The loops of baseline_bench.exs as scripts, as far as the language goes yet: the
# count down in tail calls, and the Fibonacci number with calls that are not tail
# calls. What counts is how many times slower a script is than the same loop in
# Elixir, and how many steps the interpreter takes in a second.
#
# One script calls a command of a dialect in a loop, to see what a call into the
# host costs on top of the steps around it.
#
#     mix bench bench/machine_bench.exs

defmodule Ampule.Bench.Dialect do
  @moduledoc false
  use Ampule.Dialect

  context step: 1..10, name: text

  defcommand add(sum :: 0..1_000_000_000, more :: 0..1_000) :: integer do
    sum + more
  end

  defcommand label(row :: %{id: 0..1_000_000, tags: [atom]}) :: text do
    "row #{row.id} has #{length(row.tags)} tags"
  end

  defcommand lookup(key :: text(max: 64), opts :: [default: any, deep: boolean]) :: any do
    Keyword.get(opts, :default, key)
  end
end

defmodule Ampule.Bench.Machine do
  @moduledoc false

  @count_down """
  def count_down(n, sum) do
    if n == 0, do: sum, else: count_down(n - 1, sum + n)
  end

  count_down(1_000_000, 0)
  """

  @fib """
  def fib(n) do
    if n < 2, do: n, else: fib(n - 1) + fib(n - 2)
  end

  fib(24)
  """

  @text ~S"""
  def line(n, text) do
    if n == 0, do: text, else: line(n - 1, "#{n} and " <> text)
  end

  line(2_000, "")
  """

  @list """
  def build(n, list) do
    if n == 0, do: list, else: build(n - 1, [n | list])
  end

  def total(list, sum) do
    case list do
      [] -> sum
      [head | rest] -> total(rest, sum + head)
    end
  end

  total(build(100_000, []), 0)
  """

  # The keys are script atoms: no dialect names them.
  @map """
  def count(n, state) do
    if n == 0 do
      state.total
    else
      count(n - 1, %{state | total: state.total + n, last: n})
    end
  end

  count(100_000, %{total: 0, last: nil, name: "counter"})
  """

  @patterns """
  def classify(n, seen) do
    if n == 0 do
      seen
    else
      seen =
        case {rem(n, 3), seen} do
          {0, %{fizz: count}} -> %{seen | fizz: count + 1}
          {1, %{one: count}} -> %{seen | one: count + 1}
          {_, %{other: count}} -> %{seen | other: count + 1}
        end

      classify(n - 1, seen)
    end
  end

  classify(100_000, %{fizz: 0, one: 0, other: 0})
  """

  # A call of a command with every round, and a value of the context.
  @commands """
  def walk(n, sum) do
    if n == 0, do: sum, else: walk(n - 1, add(sum, @step))
  end

  walk(100_000, 0)
  """

  # The same loop without the command.
  @no_commands """
  def walk(n, sum) do
    if n == 0, do: sum, else: walk(n - 1, sum + 3)
  end

  walk(100_000, 0)
  """

  # A command that is handed a map and gives a text.
  @rows ~S"""
  def walk(n, last) do
    if n == 0, do: last, else: walk(n - 1, label(%{id: n, tags: [:new, :open], name: last}))
  end

  walk(20_000, "")
  """

  @scripts [
    count_down: @count_down,
    fib: @fib,
    text: @text,
    list: @list,
    map: @map,
    patterns: @patterns
  ]

  @doc "The scripts by name, compiled, each with the limits it needs."
  @spec programs() :: %{String.t() => Ampule.Program.t()}
  def programs do
    for {name, source} <- @scripts, into: %{} do
      {:ok, program} =
        Ampule.compile(source, %Ampule.Dialect{}, limits: [run_steps: 100_000_000])

      {Atom.to_string(name), program}
    end
  end

  @doc "The scripts that call commands, compiled in the dialect of this file."
  @spec programs_of_the_dialect() :: %{String.t() => Ampule.Program.t()}
  def programs_of_the_dialect do
    for {name, source} <- [commands: @commands, no_commands: @no_commands, rows: @rows],
        into: %{} do
      {:ok, program} =
        Ampule.compile(source, Ampule.Bench.Dialect, limits: [run_steps: 100_000_000])

      {Atom.to_string(name), program}
    end
  end

  @doc "Runs a program of the dialect in one call."
  @spec with_context(Ampule.Program.t()) :: term
  def with_context(program) do
    {:done, value, _run} = Ampule.run(program, context: %{step: 3, name: "bench"})
    value
  end

  @doc "Runs a program in one call."
  @spec whole(Ampule.Program.t()) :: term
  def whole(program) do
    {:done, value, _run} = Ampule.run(program)
    value
  end

  @doc "Runs a program in calls of the given number of steps."
  @spec in_calls(Ampule.Program.t(), pos_integer) :: term
  def in_calls(program, steps), do: go_on(Ampule.run(program, steps: steps), steps)

  defp go_on({:paused, :slice, run}, steps), do: go_on(Ampule.continue(run, steps: steps), steps)
  defp go_on({:done, value, _run}, _steps), do: value

  @doc "The steps a program takes."
  @spec steps(Ampule.Program.t()) :: non_neg_integer
  def steps(program) do
    {:done, _value, run} = Ampule.run(program)
    run.steps
  end
end

alias Ampule.Bench.Machine

programs = Machine.programs()
in_dialect = Machine.programs_of_the_dialect()
sum = 100_000 * 3
^sum = Machine.with_context(in_dialect["commands"])
^sum = Machine.with_context(in_dialect["no_commands"])
"row 1 has 2 tags" = Machine.with_context(in_dialect["rows"])

for {name, program} <- Enum.sort(programs) do
  IO.puts("#{name}: #{Machine.steps(program)} steps")
end

source = File.read!(Path.join(__DIR__, "machine_bench.exs"))

many_names =
  Enum.map_join(1..14_000, "\n", &"v#{&1}=1") <> "\n" <> Enum.map_join(1..14_000, "+", &"v#{&1}")

{:ok, _program} = Ampule.compile(~s(x = 1\nx + 1), %Ampule.Dialect{})

# What a host might hand to a script: 5,000 rows.
rows = for id <- 1..5_000, do: %{id: id, name: "row #{id}", tags: [:new, :open]}
names = Ampule.Dialect.names(%Ampule.Dialect{})
limits = Ampule.Limits.new()
{:ok, rows_inside, parts} = Ampule.Door.admit(rows, names, limits)
{:ok, same_rows, ^parts} = Ampule.Door.admit(rows, names, limits)
IO.puts("the rows: #{parts} parts")

Benchee.run(
  %{
    "count down from 1,000,000, one call" => fn -> Machine.whole(programs["count_down"]) end,
    "count down from 1,000,000, calls of 2,000 steps" => fn ->
      Machine.in_calls(programs["count_down"], 2_000)
    end,
    "fib(24), 150,049 calls that are not tail calls" => fn -> Machine.whole(programs["fib"]) end,
    "2,000 lines of text joined" => fn -> Machine.whole(programs["text"]) end,
    "a list of 100,000 built and added up" => fn -> Machine.whole(programs["list"]) end,
    "a map changed 100,000 times, keys are script atoms" => fn ->
      Machine.whole(programs["map"])
    end,
    "100,000 tuples and maps matched by a case" => fn -> Machine.whole(programs["patterns"]) end,
    "100,000 calls of a command of two numbers" => fn ->
      Machine.with_context(in_dialect["commands"])
    end,
    "the same loop with + in place of the command" => fn ->
      Machine.with_context(in_dialect["no_commands"])
    end,
    "20,000 calls of a command that is handed a map" => fn ->
      Machine.with_context(in_dialect["rows"])
    end,
    "the door: 5,000 rows of the host go in" => fn ->
      {:ok, _value, _parts} = Ampule.Door.admit(rows, names, limits)
    end,
    "the door: the same rows are measured on their way out" => fn ->
      {:ok, _parts} = Ampule.Door.out(rows_inside, limits.value_parts)
    end,
    "the counted comparison of those rows with their copy" => fn ->
      {true, _left} = Ampule.Walk.equal(rows_inside, same_rows, limits.compare_parts, :loose)
    end,
    "compile a script of 12 lines" => fn ->
      Ampule.compile(
        "def fib(n) do\n  if n < 2, do: n, else: fib(n - 1) + fib(n - 2)\nend\n\n" <>
          "def count(n, sum) do\n  case n do\n    0 -> sum\n    _ -> count(n - 1, sum + n)\n  end\nend\n\n" <>
          "fib(10) + count(10, 0)\n",
        %Ampule.Dialect{}
      )
    end,
    "compile a script of 2 lines in a dialect with commands" => fn ->
      {:ok, _program} =
        Ampule.compile("x = add(1, @step)\nlookup(@name, default: x)", Ampule.Bench.Dialect)
    end,
    "compile 14,000 variables, each of them read (200 kB)" => fn ->
      {:ok, _program} = Ampule.compile(many_names, %Ampule.Dialect{})
    end,
    "refuse this file, which is Elixir and not a script" => fn ->
      {:error, [_diagnostic]} = Ampule.compile(source, %Ampule.Dialect{})
    end
  },
  warmup: 1,
  time: 2,
  print: [configuration: false]
)
