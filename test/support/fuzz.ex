defmodule Ampule.Test.Fuzz do
  @moduledoc ~S"""
  What the fuzz tests in `test/fuzz` share: the seeds to use, the number of cases to
  run, and a way to run one case so that it cannot harm the test run.

  A fuzz test is a property that runs once for each seed, tagged `:fuzz`:

      defmodule Ampule.SomethingFuzzTest do
        use ExUnit.Case, async: true
        use ExUnitProperties

        alias Ampule.Test.Fuzz

        @moduletag :fuzz
        @moduletag timeout: :infinity

        for seed <- Fuzz.seeds() do
          property "nothing gets out (seed #{seed})" do
            check all input <- some_generator(),
                      initial_seed: unquote(seed),
                      max_runs: Fuzz.runs(200) do
              assert {:ok, _result, _micros} = Fuzz.guarded(fn -> try_it(input) end)
            end
          end
        end
      end

  ## Seeds

  `seeds/0` gives three fixed seeds and the seed of the test run, which ExUnit prints.
  The fixed seeds keep known cases in every run, and the seed of the run adds new ones.
  A failure names its seed in the name of the test. To run that seed alone:

      AMPULE_FUZZ_SEEDS=421337 mix test test/fuzz

  ## Size

  With `mix test` every fuzz test runs at its base size, which takes seconds. `mix fuzz`
  runs only the fuzz tests, a hundred times as long. `AMPULE_FUZZ_SCALE` sets another
  factor for either command.

  ## Rules

  A fuzz test states what must hold as a list of rules, and `first_broken/1` gives the
  first one that does not, in a few words. The words are what the guarded function
  returns, so that a failure says which rule was broken and nothing large leaves the
  guarded process.

  ## Guarded runs

  `guarded/2` runs a function in a process of its own with a limit on memory and on
  time. Whatever the function does, the test process gets back a small value that says
  how it ended.
  """

  @fixed_seeds [1, 2, 3]
  @default_max_heap_bytes 32 * 1024 * 1024
  @default_timeout 5_000
  @grace 5_000

  @typedoc """
  How a guarded function ended.

  - `{:ok, result, micros}`: it returned `result` after `micros` microseconds.
  - `{:raised, kind, what}`: it raised, exited or threw. `what` is a short text that
    names the exception or the shape of the reason, and the place in the code.
  - `:memory_limit`: the process was killed because it went over its memory limit.
  - `:timeout`: it was still running when the time was up, and was killed.
  """
  @type outcome ::
          {:ok, result :: term, micros :: non_neg_integer}
          | {:raised, :error | :exit | :throw, what :: String.t()}
          | :memory_limit
          | :timeout

  @typedoc "An option of `guarded/2`."
  @type guard_option :: {:max_heap_bytes, pos_integer} | {:timeout, pos_integer}

  @doc """
  The seeds every fuzz test runs with.

  These are the fixed seeds followed by the seed of the test run. When
  `AMPULE_FUZZ_SEEDS` is set, it gives the seeds instead, as whole numbers separated by
  commas.

  ## Examples

      iex> [1, 2, 3, seed_of_the_run] = Ampule.Test.Fuzz.seeds()
      iex> seed_of_the_run == ExUnit.configuration()[:seed]
      true

  """
  @spec seeds() :: [non_neg_integer, ...]
  def seeds do
    case System.get_env("AMPULE_FUZZ_SEEDS") do
      nil -> @fixed_seeds ++ [Keyword.fetch!(ExUnit.configuration(), :seed)]
      text -> parse_seeds(text)
    end
  end

  defp parse_seeds(text) do
    seeds =
      text
      |> String.split(",")
      |> Enum.map(&Integer.parse(String.trim(&1)))

    if seeds != [] and Enum.all?(seeds, &match?({seed, ""} when seed >= 0, &1)) do
      Enum.map(seeds, &elem(&1, 0))
    else
      raise ArgumentError,
            "AMPULE_FUZZ_SEEDS must be whole numbers separated by commas, got: #{inspect(text)}"
    end
  end

  @doc """
  The factor by which fuzz tests are made longer.

  It is 1 unless `AMPULE_FUZZ_SCALE` is set. `mix fuzz` sets it to 100.

  ## Examples

      iex> Ampule.Test.Fuzz.scale()
      1

  """
  @spec scale() :: pos_integer
  def scale do
    case System.get_env("AMPULE_FUZZ_SCALE") do
      nil -> 1
      text -> parse_scale(text)
    end
  end

  defp parse_scale(text) do
    case Integer.parse(String.trim(text)) do
      {scale, ""} when scale > 0 ->
        scale

      _other ->
        raise ArgumentError,
              "AMPULE_FUZZ_SCALE must be a whole number above 0, got: #{inspect(text)}"
    end
  end

  @doc """
  The number of cases to run for one seed: `base` times `scale/0`.

  ## Examples

      iex> Ampule.Test.Fuzz.runs(200)
      200

  """
  @spec runs(pos_integer) :: pos_integer
  def runs(base) when is_integer(base) and base > 0, do: base * scale()

  @doc """
  The first rule that is broken, in the words of that rule, or `:kept`.

  A rule is a pair: what to say when it is broken, and a function that says whether it
  is. The rules are asked in order, and the asking stops at the first one that is
  broken, so a rule can count on the ones before it. The words can be a function as
  well, for words that can only be made when the earlier rules hold.

  ## Examples

      iex> Ampule.Test.Fuzz.first_broken([
      ...>   {"is not a number", fn -> not is_number(5) end},
      ...>   {fn -> "is odd: #{5}" end, fn -> rem(5, 2) == 1 end},
      ...>   {"is small", fn -> 5 < 10 end}
      ...> ])
      "is odd: 5"

      iex> Ampule.Test.Fuzz.first_broken([{"is not a number", fn -> not is_number(5) end}])
      :kept

  """
  @spec first_broken([{String.t() | (-> String.t()), (-> boolean)}]) :: :kept | String.t()
  def first_broken(rules) when is_list(rules) do
    Enum.find_value(rules, :kept, fn {words, broken?} ->
      if broken?.(), do: words(words)
    end)
  end

  defp words(words) when is_binary(words), do: words
  defp words(words) when is_function(words, 0), do: words.()

  @doc """
  What went wrong in a guarded function that did not give `:kept`, as the start of the
  message of a failed test.

  A test states its rule as `assert match?({:ok, :kept, _micros}, outcome), message`.
  Written as `assert {:ok, :kept, _micros} = outcome, message` the match raises before
  the message is made, and the test never says which script it was.

  ## Examples

      iex> Ampule.Test.Fuzz.broken({:ok, "the second run differs from the first", 120})
      "Broken: the second run differs from the first,"

      iex> Ampule.Test.Fuzz.broken(:memory_limit)
      "The guarded function ended with :memory_limit,"

  """
  @spec broken(outcome) :: String.t()
  def broken({:ok, words, _micros}) when is_binary(words), do: "Broken: #{words},"

  def broken(outcome),
    do: "The guarded function ended with #{inspect(outcome, limit: 20, printable_limit: 500)},"

  @doc """
  Runs `fun` in a process of its own, under a limit on memory and on time.

  The test process learns how the function ended and nothing else. An exception, an
  exit or a throw is caught inside that process and described in a few words, so that a
  large value in the reason or in the stack trace is never copied or printed. The
  function should return something small, because its result is copied to the caller.

  ## Options

  - `:max_heap_bytes`: the memory limit of the process, large binaries included.
    The default is 32 MB.
  - `:timeout`: the time limit in milliseconds. The default is 5,000.

  A process that is busy inside a single long operation of the VM cannot be killed until
  that operation ends. `guarded/2` waits five more seconds for such a process and then
  returns `:timeout` all the same.

  ## Examples

      iex> {:ok, 3, micros} = Ampule.Test.Fuzz.guarded(fn -> 1 + 2 end)
      iex> is_integer(micros)
      true

      iex> {:raised, :error, what} = Ampule.Test.Fuzz.guarded(fn -> raise ArgumentError, "no" end)
      iex> String.starts_with?(what, "ArgumentError in ")
      true

      iex> Ampule.Test.Fuzz.guarded(fn -> Process.sleep(1_000) end, timeout: 10)
      :timeout

  """
  @spec guarded((-> term), [guard_option]) :: outcome
  def guarded(fun, opts \\ []) when is_function(fun, 0) and is_list(opts) do
    opts =
      Keyword.validate!(opts, max_heap_bytes: @default_max_heap_bytes, timeout: @default_timeout)

    max_heap_words = div(opts[:max_heap_bytes], :erlang.system_info(:wordsize))
    reply_to = Process.alias()

    {pid, monitor} =
      :erlang.spawn_opt(fn -> send(reply_to, {reply_to, measure(fun)}) end, [
        :monitor,
        max_heap_size: %{
          size: max_heap_words,
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        }
      ])

    outcome =
      receive do
        {^reply_to, outcome} ->
          true = Process.demonitor(monitor, [:flush])
          outcome

        {:DOWN, ^monitor, :process, ^pid, :killed} ->
          :memory_limit

        {:DOWN, ^monitor, :process, ^pid, _reason} ->
          {:raised, :exit, "the process ended without an outcome"}
      after
        opts[:timeout] ->
          kill(pid, monitor)
          :timeout
      end

    # After this, an answer that is still on its way is dropped by the VM. One that
    # arrived between the timeout and this line is taken out of the mailbox.
    _ = Process.unalias(reply_to)

    receive do
      {^reply_to, _late} -> outcome
    after
      0 -> outcome
    end
  end

  defp kill(pid, monitor) do
    true = Process.exit(pid, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _reason} -> :ok
    after
      @grace ->
        true = Process.demonitor(monitor, [:flush])
        :ok
    end
  end

  defp measure(fun) do
    started = System.monotonic_time(:microsecond)
    result = fun.()
    {:ok, result, System.monotonic_time(:microsecond) - started}
  catch
    kind, reason -> {:raised, kind, shape(kind, reason) <> place(__STACKTRACE__)}
  end

  # The reason and the stack trace can hold values of any size, so nothing here walks
  # them or prints them: only names, sizes that the VM keeps, and the place.
  defp shape(:error, %module{__exception__: true}), do: inspect(module)
  defp shape(_kind, reason) when is_atom(reason), do: inspect(reason)

  defp shape(_kind, reason) when is_tuple(reason) and tuple_size(reason) > 0 do
    case elem(reason, 0) do
      tag when is_atom(tag) and tuple_size(reason) == 1 -> "{#{inspect(tag)}}"
      tag when is_atom(tag) -> "{#{inspect(tag)}, ...}"
      _other -> "a tuple of #{tuple_size(reason)}"
    end
  end

  defp shape(_kind, reason) when is_binary(reason), do: "a text of #{byte_size(reason)} bytes"
  defp shape(_kind, reason) when is_list(reason), do: "a list"
  defp shape(_kind, reason) when is_map(reason), do: "a map of #{map_size(reason)}"
  defp shape(_kind, _reason), do: "a term"

  defp place(stack) do
    frame = Enum.find(stack, &match?({_, _, _, [_ | _]}, &1)) || List.first(stack)

    case frame do
      {module, function, arity_or_args, location} ->
        arity = if is_list(arity_or_args), do: length(arity_or_args), else: arity_or_args
        " in " <> Exception.format_mfa(module, function, arity) <> file_and_line(location)

      nil ->
        ""
    end
  end

  defp file_and_line(location) do
    case {location[:file], location[:line]} do
      {nil, _line} -> ""
      {file, nil} -> " (#{file})"
      {file, line} -> " (#{file}:#{line})"
    end
  end
end
