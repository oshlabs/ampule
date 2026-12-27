# What a run in a runner costs.
#
# 10,000 runs of a small script that wait for their host at the same time: the
# time to start them, the memory of each while it waits, and the time to answer
# them. The same start from 16 processes at once. One short run from its start
# to its end, next to the same run without a runner. And scripts that take
# memory without end, each under a limit: how long it takes until the run has
# failed, and how much the VM grew in the meantime.
#
#     mix bench bench/runner_bench.exs

defmodule Ampule.Bench.Phone do
  @moduledoc false
  use Ampule.Dialect, limits: [run_steps: 100_000_000]

  context caller: text(max: 32)

  defeffect ring(number :: text(max: 32)) :: :answered | :busy
  defeffect log(line :: text(max: 200)) :: :ok

  @doc "Takes memory in the host, as one binary."
  defcommand hog(megabytes :: 0..512) :: :ok do
    Process.put(:held, :binary.copy(<<0>>, megabytes * 1024 * 1024))
    :ok
  end
end

defmodule Ampule.Bench.Call do
  @moduledoc false
  use Ampule.Runner

  alias Ampule.Request

  @impl true
  def handle_effect(%Request{effect: :log}, owner), do: {:reply, :ok, owner}

  def handle_effect(%Request{effect: :ring} = request, owner) do
    send(owner, {:ringing, self(), request.id})
    {:wait, owner}
  end

  @impl true
  def handle_outcome(outcome, owner) do
    send(owner, {:over, self(), outcome})
    {:stop, owner}
  end
end

defmodule Ampule.Bench.Runs do
  @moduledoc false

  alias Ampule.Bench.Call
  alias Ampule.Runner

  # A script as a dialplan has them: a few lines, an effect that is answered at
  # once and one that waits.
  @call ~S"""
  def route(number, tries) do
    target = "desk-" <> number

    case ring(target) do
      :answered -> {:ok, target, tries}
      :busy -> if tries < 3, do: route(number, tries + 1), else: {:busy, target}
    end
  end

  prefix = String.slice(@caller, 0, 3)
  names = %{"+31" => "nl", "+32" => "be"}
  log("call from " <> Map.get(names, prefix, "elsewhere"))
  route(@caller, 0)
  """

  @bombs [
    {"texts of 1 MB in a list",
     "def grow(list, n), do: grow([String.duplicate(\"a\", 1_000_000) | list], n + 1)\ngrow([], 0)"},
    {"numbers in a list", "def grow(list, n), do: grow([n | list], n + 1)\ngrow([], 0)"},
    {"tuples of lists",
     "def grow(all, n), do: grow({all, Enum.to_list(1..60_000)}, n + 1)\ngrow(nil, 0)"},
    {"a command that takes 200 MB", "hog(200)"}
  ]

  @doc "The script of a call, compiled, and the same with 3,000 functions that it does not use."
  @spec programs() :: %{String.t() => Ampule.Program.t()}
  def programs do
    padding = Enum.map_join(1..3_000, "\n", &"def f#{&1}(a), do: a + #{&1} * 3")

    for {name, source} <- [small: @call, large: padding <> "\n" <> @call], into: %{} do
      {:ok, program} = Ampule.compile(source, Ampule.Bench.Phone)
      {Atom.to_string(name), program}
    end
  end

  @doc "The scripts that take memory without end, by name."
  @spec bombs() :: [{String.t(), Ampule.Program.t()}]
  def bombs do
    for {name, source} <- @bombs do
      {:ok, program} = Ampule.compile(source, Ampule.Bench.Phone)
      {name, program}
    end
  end

  @doc "Starts a run of a call for an owner."
  @spec start(Ampule.Program.t(), pid, pos_integer, keyword) :: pid
  def start(program, owner, number, opts \\ []) do
    context = %{caller: "+3120#{number}"}
    {:ok, runner} = Runner.start(Call, owner, [program: program, context: context] ++ opts)
    runner
  end

  @doc """
  A process that collects what the runners tell: the runs that wait, with their
  requests. Messages for the process that measures would fill its mailbox, and
  the time of a start would be the time to look through it.
  """
  @spec collector() :: pid
  def collector, do: spawn(fn -> collect([], 0) end)

  defp collect(waiting, over) do
    receive do
      {:ringing, runner, id} ->
        collect([{runner, id} | waiting], over)

      {:over, _runner, _outcome} ->
        collect(waiting, over + 1)

      {:count, from} ->
        send(from, {:count, length(waiting), over})
        collect(waiting, over)

      {:take, from} ->
        send(from, {:taken, waiting})
        collect([], over)
    end
  end

  @doc "Waits until so many runs wait, and gives them."
  @spec waiting(pid, pos_integer) :: [{pid, pos_integer}]
  def waiting(collector, count) do
    send(collector, {:count, self()})

    receive do
      {:count, ^count, _over} ->
        send(collector, {:take, self()})

        receive do
          {:taken, waiting} -> waiting
        end

      {:count, _fewer, _over} ->
        Process.sleep(1)
        waiting(collector, count)
    end
  end

  @doc "Waits until so many runs are over."
  @spec over(pid, pos_integer) :: :ok
  def over(collector, count) do
    send(collector, {:count, self()})

    receive do
      {:count, _waiting, ^count} ->
        :ok

      {:count, _waiting, _fewer} ->
        Process.sleep(1)
        over(collector, count)
    end
  end

  @doc "The memory of all processes, after the work that is on its way has been done."
  @spec memory() :: non_neg_integer
  def memory do
    Process.sleep(50)
    :erlang.memory(:processes)
  end

  @doc "Runs a function while the memory of the VM is watched, and gives its growth at the most."
  @spec watched((-> result)) :: {result, non_neg_integer} when result: term
  def watched(fun) do
    :erlang.garbage_collect()
    before = :erlang.memory(:total)
    parent = self()
    sampler = spawn(fn -> sample(parent, before) end)
    result = fun.()
    send(sampler, :stop)

    receive do
      {:peak, peak} -> {result, max(peak - before, 0)}
    end
  end

  defp sample(parent, peak) do
    receive do
      :stop -> send(parent, {:peak, peak})
    after
      1 -> sample(parent, max(peak, :erlang.memory(:total)))
    end
  end
end

alias Ampule.Bench.Call
alias Ampule.Bench.Runs
alias Ampule.Runner

programs = Runs.programs()
count = 10_000

for {name, program} <- Enum.sort(programs, :desc) do
  nodes = program |> Ampule.Program.code() |> elem(0) |> tuple_size()
  bytes = :erts_debug.flat_size(program) * :erlang.system_info(:wordsize)
  collector = Runs.collector()
  before = Runs.memory()

  {started, runners} =
    :timer.tc(fn -> for number <- 1..count, do: Runs.start(program, collector, number) end)

  waiting = Runs.waiting(collector, count)
  at_once = Runs.memory()
  Process.sleep(2_500)
  settled = Runs.memory()

  {answered, :ok} =
    :timer.tc(fn ->
      Enum.each(waiting, fn {runner, id} -> :ok = Runner.reply(runner, id, :answered) end)
    end)

  :ok = Runs.over(collector, count)
  true = Enum.all?(runners, &(not Process.alive?(&1)))

  IO.puts("""
  #{count} runs of the #{name} script (#{nodes} nodes, #{div(bytes, 1024)} KB), all waiting at once:
    to start one: #{Float.round(started / count, 1)} µs
    memory of one while it waits: #{div(at_once - before, count)} bytes at once, #{div(settled - before, count)} bytes after two seconds
    to answer one, to its end: #{Float.round(answered / count, 1)} µs
  """)
end

# The same number of starts from each of 16 processes.
program = programs["small"]
collector = Runs.collector()
starters = 16
each = 2_500

{took, :ok} =
  :timer.tc(fn ->
    1..starters
    |> Enum.map(fn starter ->
      Task.async(fn ->
        for number <- 1..each, do: Runs.start(program, collector, starter * each + number)
      end)
    end)
    |> Task.await_many(60_000)

    _waiting = Runs.waiting(collector, starters * each)
    :ok
  end)

IO.puts(
  "#{starters * each} runs started by #{starters} processes, until all of them wait: " <>
    "#{div(took, 1000)} ms, #{round(starters * each / (took / 1_000_000))} runs a second\n"
)

# Scripts that take memory without end.
for {name, program} <- Runs.bombs(), megabytes <- [16, 64] do
  {{took, outcome}, grew} =
    Runs.watched(fn ->
      :timer.tc(fn ->
        opts = [program: program, context: %{caller: "+31201234567"}]
        {:ok, runner} = Runner.start(Call, self(), [memory: megabytes * 1024 * 1024] ++ opts)

        receive do
          {:over, ^runner, outcome} -> outcome
        after
          60_000 -> :nothing_in_a_minute
        end
      end)
    end)

  ending =
    case outcome do
      {:error, error} -> "failed with #{inspect(error.reason)}"
      other -> inspect(other, limit: 3, printable_limit: 20)
    end

  IO.puts(
    String.pad_trailing("#{name}, under #{megabytes} MB:", 44) <>
      "#{ending} after #{div(took, 1000)} ms, the VM grew by #{div(grew, 1024 * 1024)} MB at most"
  )
end

IO.puts("")
{:ok, sum} = Ampule.compile("1 + 2", %Ampule.Dialect{})
{:done, 3, _run} = Ampule.run(sum)

Benchee.run(
  %{
    "1 + 2 in a runner, from its start to its end" => fn ->
      {:ok, runner} = Runner.start(Call, self(), program: sum)

      receive do
        {:over, ^runner, {:done, 3}} -> :ok
      end
    end,
    "1 + 2 with Ampule.run/2" => fn -> {:done, 3, _run} = Ampule.run(sum) end,
    "a call in a runner: started, answered, over" => fn ->
      runner = Runs.start(program, self(), 1)

      receive do
        {:ringing, ^runner, id} -> :ok = Runner.reply(runner, id, :answered)
      end

      receive do
        {:over, ^runner, {:done, _value}} -> :ok
      end
    end
  },
  warmup: 1,
  time: 2,
  print: [configuration: false]
)
