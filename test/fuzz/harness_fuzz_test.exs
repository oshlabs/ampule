defmodule Ampule.Test.HarnessFuzzTest do
  @moduledoc false
  # The guard that every fuzz test relies on is tested the way it is used: with
  # random functions that return, raise, throw, exit, use too much memory or do
  # not end. Whatever they do, the test process must get the right small answer
  # and nothing else.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Test.Fuzz

  @moduletag :fuzz
  @moduletag timeout: :infinity

  @max_heap_bytes 2 * 1024 * 1024

  # What the function does. Every size is bounded: a reason holds at most 10,000
  # list cells, which fits under the limit with room to spare, and the largest
  # list that is asked for would take 16 MB, which does not.
  defp behaviour do
    frequency([
      {4, tuple({constant(:return), small_term()})},
      {3, tuple({constant(:raise), integer(0..10_000)})},
      {2, tuple({constant(:error), integer(0..10_000)})},
      {2, tuple({constant(:throw), integer(0..10_000)})},
      {2, tuple({constant(:exit), integer(0..10_000)})},
      {2, tuple({constant(:grow), integer(600_000..1_000_000)})},
      {1, constant(:loop)}
    ])
  end

  defp small_term do
    one_of([integer(), boolean(), binary(max_length: 32), list_of(integer(), max_length: 8)])
  end

  defp act({:return, term}), do: term
  defp act({:raise, size}), do: raise(ArgumentError, String.duplicate("x", size))
  defp act({:error, size}), do: :erlang.error({:big, Enum.to_list(1..size//1)})
  defp act({:throw, size}), do: throw({:big, Enum.to_list(1..size//1)})
  defp act({:exit, size}), do: exit({:big, Enum.to_list(1..size//1)})
  defp act({:grow, cells}), do: length(Enum.to_list(1..cells))
  defp act(:loop), do: loop(0)

  defp loop(n), do: loop(n + 1)

  defp expected?({:return, term}, {:ok, result, micros}), do: result === term and micros >= 0
  defp expected?({:raise, _size}, {:raised, :error, "ArgumentError in " <> _}), do: true
  defp expected?({:error, _size}, {:raised, :error, "{:big, ...} in " <> _}), do: true
  defp expected?({:throw, _size}, {:raised, :throw, "{:big, ...} in " <> _}), do: true
  defp expected?({:exit, _size}, {:raised, :exit, "{:big, ...} in " <> _}), do: true
  defp expected?({:grow, _cells}, :memory_limit), do: true
  defp expected?(:loop, :timeout), do: true
  defp expected?(_behaviour, _outcome), do: false

  for seed <- Fuzz.seeds() do
    property "a guarded function tells how it ended and nothing else (seed #{seed})" do
      check all behaviour <- behaviour(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(40) do
        # A function that does not end is given little time. Any other is given
        # plenty, so that a busy machine does not make it look like one.
        timeout = if behaviour == :loop, do: 30, else: 10_000

        outcome =
          Fuzz.guarded(fn -> act(behaviour) end,
            max_heap_bytes: @max_heap_bytes,
            timeout: timeout
          )

        assert expected?(behaviour, outcome), "#{inspect(behaviour)} gave #{inspect(outcome)}"
        assert :erts_debug.flat_size(outcome) < 100 or match?({:return, _}, behaviour)
        assert Process.info(self(), :message_queue_len) == {:message_queue_len, 0}
      end
    end
  end
end
