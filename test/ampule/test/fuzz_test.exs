defmodule Ampule.Test.FuzzTest do
  # Not async: some tests set environment variables, which every process shares.
  use ExUnit.Case, async: false

  alias Ampule.Test.Fuzz

  doctest Ampule.Test.Fuzz

  defp with_env(name, value, fun) do
    before = System.get_env(name)
    System.put_env(name, value)

    try do
      fun.()
    after
      if before, do: System.put_env(name, before), else: System.delete_env(name)
    end
  end

  defp mailbox do
    {:messages, messages} = Process.info(self(), :messages)
    messages
  end

  defp loop_forever(n), do: loop_forever(n + 1)

  describe "seeds/0" do
    test "gives the fixed seeds and then the seed that ExUnit runs with" do
      assert Fuzz.seeds() == [1, 2, 3, ExUnit.configuration()[:seed]]
    end

    test "gives the same seeds each time it is asked" do
      assert Fuzz.seeds() == Fuzz.seeds()
    end

    test "takes the seeds from AMPULE_FUZZ_SEEDS when it is set" do
      with_env("AMPULE_FUZZ_SEEDS", "7", fn -> assert Fuzz.seeds() == [7] end)

      with_env("AMPULE_FUZZ_SEEDS", "0, 12,421337", fn ->
        assert Fuzz.seeds() == [0, 12, 421_337]
      end)
    end

    test "refuses seeds that are not whole numbers" do
      for bad <- ["", "x", "1,,2", "1.5", "-1", "1 2"] do
        with_env("AMPULE_FUZZ_SEEDS", bad, fn ->
          assert_raise ArgumentError, ~r/AMPULE_FUZZ_SEEDS must be whole numbers/, &Fuzz.seeds/0
        end)
      end
    end
  end

  describe "scale/0 and runs/1" do
    test "the scale is 1 unless AMPULE_FUZZ_SCALE is set" do
      assert Fuzz.scale() == 1
      with_env("AMPULE_FUZZ_SCALE", "100", fn -> assert Fuzz.scale() == 100 end)
    end

    test "runs/1 multiplies the base by the scale" do
      assert Fuzz.runs(250) == 250
      with_env("AMPULE_FUZZ_SCALE", " 4 ", fn -> assert Fuzz.runs(250) == 1000 end)
    end

    test "refuses a scale that is not a whole number above 0" do
      for bad <- ["", "0", "-3", "ten", "2.5"] do
        with_env("AMPULE_FUZZ_SCALE", bad, fn ->
          assert_raise ArgumentError,
                       ~r/AMPULE_FUZZ_SCALE must be a whole number above 0/,
                       &Fuzz.scale/0
        end)
      end
    end

    test "runs/1 takes only a whole number above 0" do
      assert_raise FunctionClauseError, fn -> Fuzz.runs(0) end
    end
  end

  describe "guarded/2" do
    test "gives the result and the time it took" do
      assert {:ok, {:sum, 5050}, micros} = Fuzz.guarded(fn -> {:sum, Enum.sum(1..100)} end)
      assert is_integer(micros) and micros >= 0
    end

    test "names an exception and the place where it was raised" do
      assert {:raised, :error, what} = Fuzz.guarded(fn -> raise ArgumentError, "a message" end)
      assert what =~ ~r/^ArgumentError in .+ \(test\/ampule\/test\/fuzz_test\.exs:\d+\)$/
      refute what =~ "a message"
    end

    test "gives the shape of an error that is not an exception" do
      assert {:raised, :error, ":badarith in " <> _} =
               Fuzz.guarded(fn -> 1 + List.first([:a]) end)

      assert {:raised, :error, "{:badmatch, ...} in " <> _} =
               Fuzz.guarded(fn -> :erlang.error({:badmatch, 1}) end)

      assert {:raised, :error, "{:only} in " <> _} =
               Fuzz.guarded(fn -> :erlang.error({:only}) end)

      assert {:raised, :error, "a tuple of 2 in " <> _} =
               Fuzz.guarded(fn -> :erlang.error({1, 2}) end)

      assert {:raised, :error, "a text of 5 bytes in " <> _} =
               Fuzz.guarded(fn -> :erlang.error("hello") end)

      assert {:raised, :error, "a list in " <> _} = Fuzz.guarded(fn -> :erlang.error([1, 2]) end)

      assert {:raised, :error, "a map of 1 in " <> _} =
               Fuzz.guarded(fn -> :erlang.error(%{a: 1}) end)

      assert {:raised, :error, "a term in " <> _} = Fuzz.guarded(fn -> :erlang.error(1.5) end)
    end

    test "catches a throw and an exit" do
      assert {:raised, :throw, ":enough in " <> _} = Fuzz.guarded(fn -> throw(:enough) end)
      assert {:raised, :exit, ":gone in " <> _} = Fuzz.guarded(fn -> exit(:gone) end)
      assert {:raised, :exit, ":normal in " <> _} = Fuzz.guarded(fn -> exit(:normal) end)
    end

    test "a large value in the reason does not reach the caller" do
      outcome =
        Fuzz.guarded(fn ->
          big = Enum.to_list(1..200_000)
          :erlang.error({:big, big, big})
        end)

      assert {:raised, :error, what} = outcome
      assert String.starts_with?(what, "{:big, ...} in ")
      assert byte_size(what) < 200
      assert :erts_debug.flat_size(outcome) < 100
    end

    test "arguments in the stack trace do not reach the caller" do
      outcome = Fuzz.guarded(fn -> String.to_integer(String.duplicate("x", 100_000)) end)

      assert {:raised, :error, what} = outcome

      assert String.starts_with?(what, "ArgumentError in ") or
               String.starts_with?(what, ":badarg in ")

      assert byte_size(what) < 200
    end

    test "reports a process that goes over its memory limit" do
      # At most 4 million list cells, 64 MB, would be built if the limit did not hold.
      assert :memory_limit =
               Fuzz.guarded(fn -> Enum.to_list(1..4_000_000) end, max_heap_bytes: 2 * 1024 * 1024)
    end

    test "counts large binaries towards the memory limit" do
      assert :memory_limit =
               Fuzz.guarded(
                 fn ->
                   binary = :binary.copy(<<0>>, 16 * 1024 * 1024)
                   :erlang.garbage_collect()
                   byte_size(binary)
                 end,
                 max_heap_bytes: 2 * 1024 * 1024
               )
    end

    test "stays under the limit for work that fits" do
      assert {:ok, 100_000, _micros} =
               Fuzz.guarded(fn -> length(Enum.to_list(1..100_000)) end,
                 max_heap_bytes: 8 * 1024 * 1024
               )
    end

    test "stops a function that does not end" do
      started = System.monotonic_time(:millisecond)
      assert :timeout = Fuzz.guarded(fn -> loop_forever(0) end, timeout: 50)
      assert System.monotonic_time(:millisecond) - started < 2_000
    end

    test "leaves nothing behind in the mailbox of the caller" do
      assert mailbox() == []

      Fuzz.guarded(fn -> :ok end)
      Fuzz.guarded(fn -> raise "no" end)
      Fuzz.guarded(fn -> Enum.to_list(1..4_000_000) end, max_heap_bytes: 2 * 1024 * 1024)
      Fuzz.guarded(fn -> loop_forever(0) end, timeout: 20)
      Fuzz.guarded(fn -> Process.sleep(20) end, timeout: 20)

      # An answer that was still on its way would have arrived by now.
      Process.sleep(50)
      assert mailbox() == []
    end

    test "leaves no process behind" do
      before = Process.list()

      Fuzz.guarded(fn -> :ok end)
      Fuzz.guarded(fn -> loop_forever(0) end, timeout: 20)
      Fuzz.guarded(fn -> Process.sleep(:infinity) end, timeout: 20)

      started_here =
        for pid <- Process.list() -- before, Process.info(pid, :current_function) != nil, do: pid

      spawned_by_us =
        for pid <- started_here, Process.info(pid, :parent) == {:parent, self()}, do: pid

      assert spawned_by_us == []
    end

    test "refuses an option it does not know" do
      assert_raise ArgumentError, fn -> Fuzz.guarded(fn -> :ok end, max_heap: 1) end
    end
  end
end
