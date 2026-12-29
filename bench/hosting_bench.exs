# What hosting scripts costs: a script of about 500 lines in a dialect with commands
# and effects, as a host would run it.
#
# The script prices an order. It is compiled, stored and loaded, run in one process
# and in many at the same time, stopped at an effect, written out, read back and
# finished. The same order is priced by the same lines compiled as Elixir, to see
# what the interpreter costs. The program is kept in five ways, to see what a run
# pays to get it. Then many runs wait at the same time, each in a runner, and a
# loop shows the steps of a second on one core and on all of them.
#
# The runs that wait take memory: about 70 KB each while they start, so 100,000 of
# them take about 7 GB for a moment. AMPULE_BENCH_RUNS sets another number.
#
#     mix bench bench/hosting_bench.exs
#     AMPULE_BENCH_RUNS=20000 mix bench bench/hosting_bench.exs

defmodule Ampule.Bench.Shop do
  @moduledoc false
  use Ampule.Dialect

  context customer: text(max: 64),
          items: [%{sku: text(max: 32), quantity: 1..1000, price: 0..1_000_000}]

  @doc "The amount with tax, in cents."
  defcommand tax(amount :: 0..1_000_000_000, rate :: 0..100) :: integer do
    amount + div(amount * rate, 100)
  end

  @doc "How many of an article are in stock."
  defcommand stock(sku :: text(max: 32)) :: integer do
    :erlang.phash2(sku, 50)
  end

  @doc "Asks somebody whether an order of that amount is fine."
  defeffect approve(amount :: 0..1_000_000_000) :: boolean, savepoint: true

  @doc "Tells the customer something."
  defeffect notify(line :: text(max: 200)) :: :ok
end

defmodule Ampule.Bench.Orders do
  @moduledoc false
  use Ampule.Runner

  alias Ampule.Request

  # The state is who is told, and whether the approval is given at once or later.
  @impl true
  def handle_effect(%Request{effect: :notify}, state), do: {:reply, :ok, state}
  def handle_effect(%Request{effect: :approve}, {_owner, :now} = state), do: {:reply, true, state}

  def handle_effect(%Request{effect: :approve} = request, {owner, :later} = state) do
    send(owner, {:asked, self(), request.id})
    {:wait, state}
  end

  # A host would store the snapshot here.
  @impl true
  def handle_savepoint(_snapshot, state), do: {:ok, state}

  @impl true
  def handle_outcome(outcome, {owner, _when} = state) do
    send(owner, {:over, self(), outcome})
    {:stop, state}
  end
end

defmodule Ampule.Bench.Hosting do
  @moduledoc false

  alias Ampule.Request

  # Four functions, which the script has 17 times under other names.
  @functions ~S'''
  def line_total_K(item) do
    base = item.price * item.quantity

    cond do
      item.quantity >= 100 -> base - div(base * 15, 100)
      item.quantity >= 10 -> base - div(base * 5, 100)
      true -> base
    end
  end

  def classify_K(item) do
    case {stock(item.sku), item.quantity} do
      {0, _} -> :out
      {have, want} when have < want -> :short
      _ -> :ok
    end
  end

  def label_K(item, state) do
    "#{String.upcase(item.sku)} x#{item.quantity}: #{state}"
  end

  def summary_K(items) do
    items
    |> Enum.map(fn item -> %{sku: item.sku, total: line_total_K(item), state: classify_K(item)} end)
    |> Enum.group_by(& &1.state)
    |> Map.new(fn {state, rows} -> {state, Enum.sum(Enum.map(rows, & &1.total))} end)
  end
  '''

  @main ~S'''
  # The main flow: an order is priced, somebody is asked, and the lines are labelled.
  summary = summary_1(@items)
  total = Enum.reduce(@items, 0, fn item, sum -> sum + line_total_2(item) end)
  with_tax = tax(total, 21)
  notify("order of #{@customer}: #{with_tax}")

  approved =
    if with_tax > 10_000 do
      approve(with_tax)
    else
      true
    end

  labels = Enum.map(@items, fn item -> label_3(item, classify_3(item)) end)
  short = Enum.filter(@items, fn item -> classify_4(item) != :ok end)
  notify("#{length(labels)} lines, #{length(short)} of them short")

  case approved do
    true -> {:ok, with_tax, summary, labels}
    false -> {:refused, with_tax}
  end
  '''

  # What the dialect gives a script, for the same lines as Elixir.
  @host ~S'''
  defp tax(amount, rate), do: amount + div(amount * rate, 100)
  defp stock(sku), do: :erlang.phash2(sku, 50)
  defp approve(amount), do: amount >= 0
  defp notify(line) when is_binary(line), do: :ok
  '''

  @doc "The text of the script: 17 times the four functions, and the main flow."
  @spec source() :: String.t()
  def source, do: functions() <> "\n" <> @main

  defp functions, do: Enum.map_join(1..17, "\n", &String.replace(@functions, "_K", "_#{&1}"))

  @doc "The lines of the script as a module of Elixir, and its function that prices an order."
  @spec native() :: (String.t(), [map] -> term)
  def native do
    main = @main |> String.replace("@items", "items") |> String.replace("@customer", "customer")

    [{module, _code}] =
      Code.compile_string("""
      defmodule Ampule.Bench.NativeOrder do
        @moduledoc false
        #{functions()}
        #{@host}
        def price(customer, items) do
          #{main}
        end
      end
      """)

    Function.capture(module, :price, 2)
  end

  @doc "The context of a run: a customer, and an order of 20 lines."
  @spec context() :: %{customer: String.t(), items: [map]}
  def context do
    items =
      for n <- 1..20, do: %{sku: "sku-#{n}", quantity: rem(n * 37, 150) + 1, price: 100 + n * 13}

    %{customer: "ada", items: items}
  end

  @doc "Answers every effect at once."
  @spec answer(Request.t()) :: {:reply, term}
  def answer(%Request{effect: :notify}), do: {:reply, :ok}
  def answer(%Request{effect: :approve}), do: {:reply, true}

  @doc "The time of one call in microseconds, as the median of the calls of so many milliseconds."
  @spec median((-> term), pos_integer) :: non_neg_integer
  def median(fun, ms \\ 1_500) do
    _warm = repeat(fun, now() + 300, 0)
    times = Enum.sort(timed(fun, now() + ms, []))
    Enum.at(times, div(length(times), 2))
  end

  defp timed(fun, deadline, times) do
    if now() >= deadline do
      times
    else
      {time, _result} = :timer.tc(fun)
      timed(fun, deadline, [time | times])
    end
  end

  @doc "Calls a function in a process of its own, and waits until that process is over."
  @spec apart((-> term)) :: :ok
  def apart(fun) do
    {process, monitor} = spawn_monitor(fun)

    receive do
      {:DOWN, ^monitor, :process, ^process, :normal} -> :ok
    end
  end

  @doc """
  The time of one call in microseconds, as `median/2` gives it, with every call in a
  process of its own. The start of that process is not in the time.
  """
  @spec median_apart((-> term), pos_integer) :: float
  def median_apart(fun, ms \\ 1_500) do
    _warm = repeat(fn -> apart(fun) end, now() + 300, 0)
    times = Enum.sort(timed_apart(fun, now() + ms, []))
    Enum.at(times, div(length(times), 2)) / 1_000
  end

  defp timed_apart(fun, deadline, times) do
    if now() >= deadline do
      times
    else
      to = self()

      :ok =
        apart(fn ->
          start = System.monotonic_time(:nanosecond)
          _result = fun.()
          send(to, {:took, System.monotonic_time(:nanosecond) - start})
        end)

      receive do
        {:took, time} -> timed_apart(fun, deadline, [time | times])
      end
    end
  end

  @doc "The calls of a second, of so many processes that do nothing else."
  @spec rate((-> term), pos_integer, pos_integer) :: non_neg_integer
  def rate(fun, processes, ms \\ 2_000) do
    start = System.monotonic_time(:microsecond)
    deadline = now() + ms

    done =
      1..processes
      |> Enum.map(fn _process -> Task.async(fn -> repeat(fun, deadline, 0) end) end)
      |> Task.await_many(:infinity)
      |> Enum.sum()

    round(done * 1_000_000 / (System.monotonic_time(:microsecond) - start))
  end

  defp repeat(fun, deadline, done) do
    if now() >= deadline do
      done
    else
      fun.()
      repeat(fun, deadline, done + 1)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc "Runs a program in calls of the given number of steps."
  @spec in_calls(Ampule.Program.t(), pos_integer) :: term
  def in_calls(program, steps), do: go_on(Ampule.run(program, steps: steps), steps)

  defp go_on({:paused, :slice, run}, steps), do: go_on(Ampule.continue(run, steps: steps), steps)
  defp go_on({:done, value, _run}, _steps), do: value

  @doc "A time in microseconds, as a text."
  @spec time(number) :: String.t()
  def time(us) when us >= 1_000, do: "#{Float.round(us / 1_000, 2)} ms"
  def time(us) when is_float(us), do: "#{Float.round(us, 1)} µs"
  def time(us), do: "#{us} µs"

  @doc "A whole number with a comma after every three digits."
  @spec number(integer) :: String.t()
  def number(n), do: n |> Integer.to_string() |> String.replace(~r/(\d)(?=(\d{3})+$)/, "\\1,")

  @doc "A line of a table: a name, and the columns to its right."
  @spec row(String.t(), [String.t()]) :: :ok
  def row(name, columns) do
    IO.puts(
      "  " <> String.pad_trailing(name, 46) <> Enum.map_join(columns, &String.pad_leading(&1, 12))
    )
  end
end

defmodule Ampule.Bench.Keeping do
  @moduledoc false

  # The places where a host can keep a program between two runs of it.

  @doc "Puts the program into each place that is in memory."
  @spec keep(Ampule.Program.t()) :: :ok
  def keep(program) do
    :persistent_term.put(__MODULE__, program)
    __MODULE__ = :ets.new(__MODULE__, [:named_table, :public, read_concurrency: true])
    true = :ets.insert(__MODULE__, {:program, program})
    {:ok, _agent} = Agent.start_link(fn -> program end, name: __MODULE__)
    :ok
  end

  @doc "Takes it out again."
  @spec drop() :: :ok
  def drop do
    :ok = Agent.stop(__MODULE__)
    true = :ets.delete(__MODULE__)
    true = :persistent_term.erase(__MODULE__)
    :ok
  end

  @doc "The places by name, each with the function that gets the program from there."
  @spec places(String.t(), binary, module) :: [{String.t(), (-> Ampule.Program.t())}]
  def places(source, stored, dialect) do
    [
      {"in :persistent_term", fn -> :persistent_term.get(__MODULE__) end},
      {"in an ETS table", fn -> :ets.lookup_element(__MODULE__, :program, 2) end},
      {"in another process, an Agent", fn -> Agent.get(__MODULE__, & &1) end},
      {"stored, and loaded for every run",
       fn ->
         {:ok, program} = Ampule.Program.load(stored, dialect)
         program
       end},
      {"nowhere, the text is compiled for every run",
       fn ->
         {:ok, program} = Ampule.compile(source, dialect, file: "order.amp")
         program
       end}
    ]
  end
end

defmodule Ampule.Bench.Waiting do
  @moduledoc false

  # Collects what the runners tell, so that the process that measures has an empty
  # mailbox: with a full one, the time of a start is the time to look through it.

  @doc "Starts the process that the runners tell."
  @spec start() :: pid
  def start, do: spawn(fn -> collect([], 0, 0) end)

  defp collect(asked, waiting, over) do
    receive do
      {:asked, runner, id} ->
        collect([{runner, id} | asked], waiting + 1, over)

      {:over, _runner, {:done, _value}} ->
        collect(asked, waiting, over + 1)

      {:count, from} ->
        send(from, {:count, waiting, over})
        collect(asked, waiting, over)

      {:take, from} ->
        send(from, {:taken, asked})
        collect([], waiting, over)
    end
  end

  @doc "Waits until the function says yes to the runs that wait and those that are over."
  @spec until(pid, (non_neg_integer, non_neg_integer -> boolean)) :: :ok
  def until(collector, enough?) do
    send(collector, {:count, self()})

    receive do
      {:count, waiting, over} ->
        if enough?.(waiting, over) do
          :ok
        else
          Process.sleep(1)
          until(collector, enough?)
        end
    end
  end

  @doc "The runs that wait, each with the number of its request."
  @spec take(pid) :: [{pid, pos_integer}]
  def take(collector) do
    send(collector, {:take, self()})

    receive do
      {:taken, asked} -> asked
    end
  end
end

alias Ampule.Bench.Hosting
alias Ampule.Bench.Keeping
alias Ampule.Bench.Orders
alias Ampule.Bench.Shop
alias Ampule.Bench.Waiting
alias Ampule.Program
alias Ampule.Runner

source = Hosting.source()
context = Hosting.context()
native = Hosting.native()
key = "a key of the host, 32 bytes long"

{:ok, program} = Ampule.compile(source, Shop, file: "order.amp")
stored = Program.dump(program)
{:ok, loaded} = Program.load(stored, Shop)
true = loaded.hash == program.hash

{:waiting, %{effect: :notify}, first} = Ampule.run(program, context: context)
{:waiting, %{effect: :approve}, waiting} = Ampule.resume(first, :ok)
{:ok, snapshot} = Ampule.dump(waiting)
{:ok, signed} = Ampule.dump(waiting, sign: key)

{:done, {:ok, amount, _summary, labels}, finished} =
  program |> Ampule.run(context: context) |> Ampule.drive(&Hosting.answer/1)

{:ok, ^amount, _summary, ^labels} = native.(context.customer, context.items)

IO.puts("""

the script: #{length(String.split(source, "\n")) - 1} lines, #{Hosting.number(byte_size(source))} bytes, 68 functions
its program: #{Hosting.number(:erts_debug.flat_size(program) * :erlang.system_info(:wordsize))} bytes in memory, #{Hosting.number(byte_size(stored))} bytes stored
one run: #{Hosting.number(finished.steps)} steps, 61 calls of a command, 3 requests
the run at its savepoint: #{Hosting.number(byte_size(snapshot))} bytes, #{Hosting.number(byte_size(signed))} with a signature
#{:erlang.system_info(:schedulers_online)} schedulers, Erlang/OTP #{System.otp_release()}, Elixir #{System.version()}
""")

whole_of = fn program ->
  {:done, _value, _run} =
    program |> Ampule.run(context: context) |> Ampule.drive(&Hosting.answer/1)
end

whole = fn -> whole_of.(program) end

to_savepoint = fn ->
  {:waiting, _request, run} = Ampule.run(program, context: context)
  {:waiting, %{effect: :approve}, run} = Ampule.resume(run, :ok)
  {:ok, _snapshot} = Ampule.dump(run, sign: key)
end

from_savepoint = fn ->
  {:ok, run} = Ampule.load(signed, program, verify: key)
  {:waiting, %{effect: :notify}, run} = Ampule.resume(run, true)
  {:done, _value, _run} = Ampule.resume(run, :ok)
end

in_a_runner_of = fn program ->
  {:ok, runner} = Runner.start(Orders, {self(), :now}, program: program, context: context)

  receive do
    {:over, ^runner, {:done, _value}} -> :ok
  end
end

in_a_runner = fn -> in_a_runner_of.(program) end

compile = fn -> {:ok, _program} = Ampule.compile(source, Shop) end
load = fn -> {:ok, _program} = Program.load(stored, Shop) end

IO.puts("In one process, the median of one call:")

# A call of the compiled lines takes a few microseconds, so 1,000 of them are timed.
thousand = fn -> Enum.each(1..1_000, fn _call -> native.(context.customer, context.items) end) end
Hosting.row("the order in Elixir, compiled", [Hosting.time(Hosting.median(thousand) / 1_000)])

for {name, fun} <- [
      {"the order as a script: a whole run", whole},
      {"compile the text of the script", compile},
      {"store the program", fn -> Program.dump(program) end},
      {"load the stored program", load},
      {"start a run, to its first request", fn -> Ampule.run(program, context: context) end},
      {"write out the run at its savepoint", fn -> Ampule.dump(waiting) end},
      {"the same with a signature", fn -> Ampule.dump(waiting, sign: key) end},
      {"read it back", fn -> Ampule.load(snapshot, program) end},
      {"read it back and check the signature",
       fn -> Ampule.load(signed, program, verify: key) end},
      {"start, to the savepoint, write out signed", to_savepoint},
      {"read back signed, answer, to the end", from_savepoint},
      {"a whole run in a runner", in_a_runner}
    ] do
  Hosting.row(name, [Hosting.time(Hosting.median(fun))])
end

processes = [1, 4, 8, 16, 32]
IO.puts("\nIn many processes at the same time, calls a second:")
Hosting.row("processes", Enum.map(processes, &Integer.to_string/1))

for {name, fun} <- [
      {"compile the text of the script", compile},
      {"load the stored program", load},
      {"a whole run", whole},
      {"start, to the savepoint, write out signed", to_savepoint},
      {"read back signed, answer, to the end", from_savepoint},
      {"a whole run in a runner", in_a_runner}
    ] do
  Hosting.row(name, for(count <- processes, do: Hosting.number(Hosting.rate(fun, count))))
end

# A host starts most runs in a process that does not have the program yet.
:ok = Keeping.keep(program)
IO.puts("\nWhere the program is kept, with a new process for every run:")
Hosting.row("", ["to get it", "and a run", "in a runner", "32 at once"])

for {name, get} <- Keeping.places(source, stored, Shop) do
  run = fn -> Hosting.apart(fn -> whole_of.(get.()) end) end
  run_in_a_runner = fn -> Hosting.apart(fn -> in_a_runner_of.(get.()) end) end

  Hosting.row(name, [
    Hosting.time(Hosting.median_apart(get)),
    Hosting.time(Hosting.median(run)),
    Hosting.time(Hosting.median(run_in_a_runner)),
    Hosting.number(Hosting.rate(run, 32))
  ])
end

:ok = Keeping.drop()

# Runs that wait at the same time, each in a runner.
many = String.to_integer(System.get_env("AMPULE_BENCH_RUNS", "100000"))
IO.puts("\nRuns that wait at their savepoint at the same time, each in a runner:")

for {count, starters} <- [{10_000, 1}, {many, 16}] do
  collector = Waiting.start()
  each = div(count, starters)
  count = each * starters
  :erlang.garbage_collect()
  Process.sleep(500)
  before = :erlang.memory(:total)

  {started, :ok} =
    :timer.tc(fn ->
      1..starters
      |> Enum.map(fn _starter ->
        Task.async(fn ->
          for _run <- 1..each do
            {:ok, _runner} =
              Runner.start(Orders, {collector, :later}, program: program, context: context)
          end
        end)
      end)
      |> Task.await_many(:infinity)

      Waiting.until(collector, fn waiting, _over -> waiting == count end)
    end)

  at_once = :erlang.memory(:total)
  Process.sleep(3_000)
  settled = :erlang.memory(:total)
  asked = Waiting.take(collector)

  {answered, :ok} =
    :timer.tc(fn ->
      Enum.each(asked, fn {runner, id} -> :ok = Runner.reply(runner, id, true) end)
      Waiting.until(collector, fn _waiting, over -> over == count end)
    end)

  IO.puts("""
    #{Hosting.number(count)} runs, started by #{starters} process(es):
      all of them wait after #{div(started, 1_000)} ms, #{Hosting.number(round(count * 1_000_000 / started))} starts a second
      memory of one: #{Hosting.number(div(at_once - before, count))} bytes at once, #{Hosting.number(div(settled - before, count))} bytes after three seconds
      answered by one process, all over after #{div(answered, 1_000)} ms, #{Hosting.number(round(count * 1_000_000 / answered))} a second
  """)

  Process.sleep(1_000)
end

# The interpreter by itself: a loop that does nothing but count.
{:ok, loop} =
  Ampule.compile(
    "def count_down(n, sum) do\n  if n == 0, do: sum, else: count_down(n - 1, sum + n)\nend\n\n" <>
      "count_down(1_000_000, 0)\n",
    %Ampule.Dialect{},
    limits: [run_steps: 100_000_000]
  )

{:done, _sum, counted} = Ampule.run(loop)
steps = counted.steps
a_second = fn us -> Hosting.number(round(steps * 1_000_000 / us)) <> " steps a second" end

IO.puts("The interpreter, a loop of #{Hosting.number(steps)} steps:")

for {name, fun} <- [
      {"in one call", fn -> Ampule.run(loop) end},
      {"in calls of 2,000 steps", fn -> Hosting.in_calls(loop, 2_000) end},
      {"in calls of 100 steps", fn -> Hosting.in_calls(loop, 100) end}
    ] do
  us = Hosting.median(fun, 3_000)
  Hosting.row(name, [Hosting.time(us), "  " <> a_second.(us)])
end

for count <- [16, 32] do
  rate = Hosting.rate(fn -> Ampule.run(loop) end, count, 4_000)

  Hosting.row("in #{count} processes", [
    "",
    "  " <> Hosting.number(rate * steps) <> " steps a second"
  ])
end
