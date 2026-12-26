# Three loops in Elixir itself, as the yardstick for the interpreter: the benchmarks
# of the machine run the same loops as scripts, and what counts is how many times
# slower a script is than the figures printed here.
#
#     mix bench bench/baseline_bench.exs

defmodule Ampule.Bench.Baseline do
  @moduledoc false

  @doc "Adds the numbers from n down to 1 in a tail call: one round for each number."
  @spec count_down(non_neg_integer, integer) :: integer
  def count_down(0, sum), do: sum
  def count_down(n, sum), do: count_down(n - 1, sum + n)

  @doc "The nth Fibonacci number the slow way: calls that are not tail calls."
  @spec fib(non_neg_integer) :: non_neg_integer
  def fib(n) when n < 2, do: n
  def fib(n), do: fib(n - 1) + fib(n - 2)

  @doc "Builds a list of n numbers and adds them up: memory that is made and dropped."
  @spec build_and_sum(non_neg_integer) :: integer
  def build_and_sum(n), do: n |> build([]) |> sum(0)

  defp build(0, list), do: list
  defp build(n, list), do: build(n - 1, [n | list])

  defp sum([], total), do: total
  defp sum([n | rest], total), do: sum(rest, total + n)
end

alias Ampule.Bench.Baseline

Benchee.run(
  %{
    "count down from 1,000,000" => fn -> Baseline.count_down(1_000_000, 0) end,
    "fib(24), 150,049 calls that are not tail calls" => fn -> Baseline.fib(24) end,
    "build and sum a list of 100,000" => fn -> Baseline.build_and_sum(100_000) end
  },
  warmup: 1,
  time: 2,
  print: [configuration: false]
)
