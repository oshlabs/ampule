# The loops of baseline_bench.exs as scripts, as far as the language goes yet: the
# count down in tail calls, and the Fibonacci number with calls that are not tail
# calls. What counts is how many times slower a script is than the same loop in
# Elixir, and how many steps the interpreter takes in a second.
#
#     mix bench bench/machine_bench.exs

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

  @doc "The scripts by name, compiled, each with the limits it needs."
  @spec programs() :: %{String.t() => Ampule.Program.t()}
  def programs do
    for {name, source} <- [count_down: @count_down, fib: @fib, text: @text], into: %{} do
      {:ok, program} =
        Ampule.compile(source, %Ampule.Dialect{}, limits: [run_steps: 100_000_000])

      {Atom.to_string(name), program}
    end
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

for {name, program} <- Enum.sort(programs) do
  IO.puts("#{name}: #{Machine.steps(program)} steps")
end

source = File.read!(Path.join(__DIR__, "machine_bench.exs"))

many_names =
  Enum.map_join(1..14_000, "\n", &"v#{&1}=1") <> "\n" <> Enum.map_join(1..14_000, "+", &"v#{&1}")

{:ok, _program} = Ampule.compile(~s(x = 1\nx + 1), %Ampule.Dialect{})

Benchee.run(
  %{
    "count down from 1,000,000, one call" => fn -> Machine.whole(programs["count_down"]) end,
    "count down from 1,000,000, calls of 2,000 steps" => fn ->
      Machine.in_calls(programs["count_down"], 2_000)
    end,
    "fib(24), 75,025 calls that are not tail calls" => fn -> Machine.whole(programs["fib"]) end,
    "2,000 lines of text joined" => fn -> Machine.whole(programs["text"]) end,
    "compile a script of 12 lines" => fn ->
      Ampule.compile(
        "def fib(n) do\n  if n < 2, do: n, else: fib(n - 1) + fib(n - 2)\nend\n\n" <>
          "def count(n, sum) do\n  case n do\n    0 -> sum\n    _ -> count(n - 1, sum + n)\n  end\nend\n\n" <>
          "fib(10) + count(10, 0)\n",
        %Ampule.Dialect{}
      )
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
