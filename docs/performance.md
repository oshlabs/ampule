# Ampule: performance

Measured on 28 December 2026, for version 0.2.0. The part *Where to keep the program*, at the end
of section 5, was measured on 29 December, for version 0.3.0.

A script in Ampule is slower than the same lines compiled as Elixir. That is the price of what a
script is: every step of it is counted, every value that it makes has a size that is checked, its
run can stop at any step and go on later, in another process or in another VM, and nothing of the
BEAM is in its reach. Compiled Elixir has none of that.

This page says how large the price is, where it is paid, and how many runs a machine does in a
given time. Every figure comes from a benchmark in `bench/`, and section 3 says how each is
measured and how to measure it again. The examples of sections 2 and 4 are run by the build, as
those of the guides are.

## 1. In short

| What | Figure |
|---|---|
| Pure computing in a script, against the same loop in compiled Elixir | 80 to 230 times slower |
| A script that decides and lets its host do the work, against the same lines in compiled Elixir | 26 times slower |
| Steps of the interpreter on one core | 45 to 56 million a second |
| Steps of the interpreter on all cores | 800 to 960 million a second |
| To compile a script of 514 lines | 3.2 ms |
| A whole run of that script: 4,563 steps, 61 calls of a command, 3 requests | 174 µs |
| To write out a run that waits, with a signature, and to read it back | 7 µs and 31 µs |
| Whole runs of that script in a second, on one core and on all | 5,700 and 106,000 |
| Memory of a run that waits in a runner | 11 KB |
| A call of a command, on top of the steps around it | 0.26 µs |
| A request and its answer, on top of the steps around them | 0.86 µs |

The first two rows are what matters for a design. A script that computes pays the whole price of
the interpreter. A script that says what happens when, and leaves the work to the commands and
effects of its dialect, pays far less, because the work is compiled Elixir. And an effect of a
real host, a query or a call over the network, usually takes longer than the whole run around it.

## 2. What a script has for its price

One small dialect and one script show everything that the figures below are about. The dialect is
what the application lets a script do: a command, which is a function of the application that
answers at once, and two effects, which the application carries out while the script waits.

```elixir
defmodule MyShop.Orders do
  use Ampule.Dialect

  context customer: text(max: 64),
          items: [%{sku: text(max: 32), quantity: 1..1000, price: 0..1_000_000}]

  @doc "The amount with tax, in cents."
  defcommand tax(amount :: 0..1_000_000_000, rate :: 0..100) :: integer do
    amount + div(amount * rate, 100)
  end

  @doc "Asks somebody whether an order of that amount is fine."
  defeffect approve(amount :: 0..1_000_000_000) :: boolean, savepoint: true

  @doc "Tells the customer something."
  defeffect notify(line :: text(max: 200)) :: :ok
end
```

The script prices an order, tells the customer, and asks for an approval:

```elixir
source = ~S"""
def line_total(item) do
  base = item.price * item.quantity
  if item.quantity >= 10, do: base - div(base * 5, 100), else: base
end

total = Enum.reduce(@items, 0, fn item, sum -> sum + line_total(item) end)
with_tax = tax(total, 21)
notify("order of #{@customer}: #{with_tax}")

if approve(with_tax) do
  {:ok, with_tax}
else
  {:refused, with_tax}
end
"""

{:ok, program} = Ampule.compile(source, MyShop.Orders)

context = %{
  customer: "ada",
  items: [%{sku: "pen", quantity: 12, price: 150}, %{sku: "ink", quantity: 1, price: 990}]
}

{:ok, loaded} = Ampule.Program.load(Ampule.Program.dump(program), MyShop.Orders)
loaded.hash == program.hash
```

<!-- result -->
```text
true
```

**Compiling** is where the text of a stranger is checked: what is not part of the language or of
the dialect does not compile. The program is plain data. It can be kept in memory, used by any
number of runs at the same time, and stored and loaded again, as the last two lines do.

**A run is a value.** `Ampule.run/2` works until the script needs its host, and hands back the
run with a request. No process is started and nothing is sent:

```elixir
{:waiting, request, run} = Ampule.run(program, context: context)
{request.effect, request.args, run.steps}
```

<!-- result -->
```text
{:notify, ["order of ada: 3267"], 111}
```

The command `tax/2` was called on the way and is not seen here: it ran inside the call, as the
function of the application that it is. The effect `notify/1` stopped the run. The host does what
the effect means and answers, and the run goes on to its next request:

```elixir
{:waiting, request, run} = Ampule.resume(run, :ok)
{request.effect, request.args, request.savepoint}
```

<!-- result -->
```text
{:approve, [3267], true}
```

**A run can be stored.** The approval may take a week, so the dialect made that effect a
savepoint. The host writes the run out, with a signature, and nothing has to stay in memory:

```elixir
{:ok, snapshot} = Ampule.dump(run, sign: "a key of the host")
byte_size(snapshot)
```

<!-- result -->
```text
391
```

A week later, in any process of any VM that has the program, the run is read back and finished:

```elixir
{:ok, run} = Ampule.load(snapshot, program, verify: "a key of the host")
{:done, value, run} = Ampule.resume(run, true)
{value, run.steps}
```

<!-- result -->
```text
{{:ok, 3267}, 128}
```

**A run can be paused at any step.** With `steps:` a call works for about that many steps and
comes back, so no script keeps a scheduler of the VM busy. The host goes on with the run when it
likes. A step is charged when it is done, so a call can take some steps more than it was given:

```elixir
{:paused, :slice, paused} = Ampule.run(program, context: context, steps: 50)
{:waiting, request, _run} = Ampule.continue(paused)
{paused.steps, request.effect}
```

<!-- result -->
```text
{68, :notify}
```

**A run has a budget.** The steps of its whole life have a limit, and a run that reaches it is
not over: it is paused with all of its state, and the host decides whether it gets more.

```elixir
{:paused, :budget, paused} = Ampule.run(program, context: context, limits: [run_steps: 20])
{:waiting, request, _run} = paused |> Ampule.grant(steps: 1_000) |> Ampule.continue()
{paused.steps, request.effect}
```

<!-- result -->
```text
{20, :notify}
```

So a script that never ends takes the steps that it was given and no more. Nothing has to be
killed for that:

<!-- script: error: true -->
```elixir
def wait_for_it(n), do: wait_for_it(n + 1)

wait_for_it(0)
```

<!-- output -->
```text
** (script error) the script used up the 1000000 steps of its run
    script:1:37: in wait_for_it/1
    called from the main flow, script:3
    variables there: n = 249999
```

The [guide to hosting runs](hosting-runs.md) has the rest: quotas, events, the runner that owns a
run in production. [Limits and safety](limits-and-safety.md) lists the limits.

## 3. How it is measured

**The machine.** One desktop computer: an AMD Ryzen 9 7950X3D with 16 cores and 32 threads, 64 GB
of memory, Linux 7.3, Erlang/OTP 29 with its JIT, Elixir 1.20.5. The VM had its 32 schedulers.
The machine was not set apart for the measurement: it is a desktop in use.

**The benchmarks** are the files in `bench/`. `mix bench` runs all of them, and
`mix bench bench/hosting_bench.exs` runs one.

| File | What it measures |
|---|---|
| `bench/baseline_bench.exs` | Three loops in compiled Elixir, as the yardstick. |
| `bench/machine_bench.exs` | The same loops as scripts, calls of commands, the door for values of the host, compiling. |
| `bench/storage_bench.exs` | Requests and their answers, runs written out and read back, programs stored and loaded. |
| `bench/runner_bench.exs` | Runs in runners, and scripts that take memory without end under a limit. |
| `bench/hosting_bench.exs` | A script of 514 lines as a host runs it: in one process, in many at the same time, and as runs that wait. Sections 5, 7, 8 and 9 are from this file. |

**One call.** The other files use Benchee, which calls a function for two seconds and gives
the average and the median of a call. `bench/hosting_bench.exs` does the same by hand: it calls
the function for a third of a second without looking, then for a second and a half, and gives the
median.

<!-- not run -->
```elixir
def median(fun, ms \\ 1_500) do
  _warm = repeat(fun, now() + 300, 0)
  times = Enum.sort(timed(fun, now() + ms, []))
  Enum.at(times, div(length(times), 2))
end
```

**Many at the same time.** So many processes call the function for two seconds and do nothing
else. What is given is the number of calls that all of them finished, by the second:

<!-- not run -->
```elixir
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
```

**How far the figures can be trusted.** `bench/hosting_bench.exs` was run three times. The
figures of a run of the script, of compiling and of storing differed by 5% at the most between
the three, and this page has those of the third. The loop that only counts is another matter: it
took 213 ms in one start of the VM and 267 ms in another, and the same within one start every
time. Why is not known. The processor has cores of two kinds, which may be it. So the steps of a
second, and the factors of section 4, are right to about a quarter. The figures of *Where to keep
the program* are from three runs of their own, a day later. They differed by about 5% at the most,
and the page has those of the third.

## 4. Elixir and a script, side by side

The yardstick is a loop in compiled Elixir, and the same loop as a script. This is the first of
three, a count down in tail calls:

```elixir
defmodule Native do
  def count_down(0, sum), do: sum
  def count_down(n, sum), do: count_down(n - 1, sum + n)
end

script = """
def count_down(n, sum) do
  if n == 0, do: sum, else: count_down(n - 1, sum + n)
end

count_down(1_000_000, 0)
"""

{:ok, loop} = Ampule.compile(script, %Ampule.Dialect{}, limits: [run_steps: 100_000_000])
{:done, sum, run} = Ampule.run(loop)
{Native.count_down(1_000_000, 0), sum, run.steps}
```

<!-- result -->
```text
{500000500000, 500000500000, 12000010}
```

Both give the same sum. The script took 12 steps for each round, and each of them was counted
against the budget of the run. Timing the two is one call of `:timer.tc/1` for each:

```elixir
{native, _sum} = :timer.tc(fn -> Native.count_down(1_000_000, 0) end)
{script, _outcome} = :timer.tc(fn -> Ampule.run(loop) end)
script > 20 * native
```

<!-- result -->
```text
true
```

The benchmarks do that for two seconds each, in one VM:

| Loop | Compiled Elixir | Script | Steps of the script | The script is slower by |
|---|---|---|---|---|
| Count down from 1,000,000, in tail calls | 1.16 ms | 268.8 ms | 12,000,010 | 232 times |
| `fib(24)`, 150,049 calls that are not tail calls | 0.275 ms | 34.0 ms | 1,350,440 | 124 times |
| A list of 100,000 built and added up | 0.725 ms | 56.2 ms | 2,100,015 | 78 times |

The count down is the worst case. The JIT of the BEAM makes it a handful of machine instructions,
1.2 ns for a round, and the interpreter walks through 12 steps of about 20 ns each, counting. The
more a loop does that is real work for the VM as well, a call that needs a stack, a list that
needs memory, the smaller the factor. The part after the next table says where the time goes.

Other work of a script, from `bench/machine_bench.exs`:

| What a script does | Time | For each |
|---|---|---|
| 2,000 lines of text joined | 1.23 ms | 0.6 µs a line |
| A map changed 100,000 times | 54.2 ms | 0.54 µs a change |
| 100,000 tuples and maps matched by a `case` | 76.9 ms | 0.77 µs a round |

### Why a script is slower

Compiled Elixir is machine code. The JIT of the BEAM turns the count down into a few
instructions of the processor, with `n` and `sum` in registers, and a round takes 1.2 ns.

A script is not turned into code. Its program is data, a table of numbered nodes, and the
interpreter is a program in Elixir that walks through that table: it takes a node, looks what
kind it is, does what it says, and finds out what comes next. One round of the count down is 12
nodes, among them the `if`, the comparison `n == 0` and each of its two sides. So where the
processor does one subtraction, the interpreter does the work of finding out that a subtraction
is wanted, of what, and where its result goes. Every interpreter pays that.

On top of it, each step does what the promises of Ampule need:

- **It is counted.** A step takes one from the steps that the call was given, and the
  interpreter looks whether any are left. That is what makes the time of a script exact, and the
  same in every run.
- **Nothing is on the stack of the BEAM.** The variables of a function are a map, and what
  remains to be done is a list of frames: "the right side of this `+` comes next", "this call
  returns there with these variables". The interpreter builds a frame for every call and for
  every operator that has two sides, and the VM collects them as garbage later. Compiled code
  has registers and a stack for this, which cost nothing. But a register cannot be written to a
  database. Because the state of a run is plain data, a run can stop between any two steps, and
  be stored.
- **It is checked.** Every operation looks at what it is given before it works, so that a
  mistake of a script is an error with a place in the script and not an exception of Elixir. An
  operation that can make something large works out the size first and refuses what is over a
  limit: a whole number of too many bits, a text of too many bytes, a call that is too deep.
- **The library is counted as well.** The functions that take a function, `Enum.map/2` and
  its like, are written in the language of scripts and not in Elixir, so that they take steps,
  can be paused in the middle and never run a function of a script outside the count.
- **The border is watched.** Every argument of a command and every answer of the host is
  checked against the types of the dialect, and a value that goes in or out is measured.

None of these is spent carelessly. The loop of the interpreter is written so that a step moves
as little as it can, and `bench/machine_bench.exs` is there to notice when a change makes it
slower: the design has the case of one argument in another place, which took a step from 24 ns
to 54 ns. For an interpreter that runs on the BEAM the speed is ordinary. The trial for the
design ran `fib(27)` in 157 to 180 ms where luerl, the Lua of the BEAM, took 350 to 550 ms on
the same machine.

A script could be made as fast as Elixir by compiling it to code of the BEAM. Then its steps
would not be counted, it could be stopped only by killing its process, and its state would be in
registers and on a stack, where nothing can store it. Those three are what Ampule is for, and
the factor is their price.

### A script that lets its host work

The script of section 5 prices an order with 61 calls of a
command and 3 requests. `bench/hosting_bench.exs` compiles the same lines as a module of Elixir,
with plain functions where the script has commands and effects, and checks that both give the
same amount and the same labels.

| The order of 20 lines | Time |
|---|---|
| The lines compiled as Elixir | 6.8 µs |
| The lines as a script, a whole run with its three requests answered | 174 µs |

That is 26 times slower, and not 232, for the reason that the list above is at 78: much of what
these lines do is real work for the VM in both forms. Texts are built and written in capitals,
maps are made and put into groups, and a command hashes a text. The interpreter adds its steps
around that work, and what a run costs that is no step: the context is checked against its types
when the run starts, and every argument of a command and every answer of the host is checked on
its way.

## 5. A script of 514 lines

The script of `bench/hosting_bench.exs` is what a script of a real host may look like in size:
514 lines, 12,698 bytes, 68 functions. It is four functions, 17 times under other names, and a
main flow. One of the four:

<!-- not run -->
```elixir
def classify_1(item) do
  case {stock(item.sku), item.quantity} do
    {0, _} -> :out
    {have, want} when have < want -> :short
    _ -> :ok
  end
end
```

The main flow prices an order of 20 lines that the host hands it as `@items`, with the commands
`tax/2` and `stock/1` and the effects `notify/1` and `approve/1` of section 2:

<!-- not run -->
```elixir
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
```

One run takes 4,563 steps, calls a command 61 times and asks its host three times. As in a real
script, a run goes through a part of the text and not through all of it.

| In one process | Time |
|---|---|
| Compile the text | 3.21 ms |
| Store the program (61,375 bytes) | 181 µs |
| Load the stored program | 1.58 ms |
| Start a run, to its first request | 97 µs |
| A whole run, each request answered by `Ampule.drive/3` | 174 µs |
| Write out the run at its savepoint (1,761 bytes) | 6 µs |
| The same with a signature (1,793 bytes) | 7 µs |
| Read it back | 30 µs |
| Read it back and check the signature | 31 µs |
| Start a run, go to the savepoint, write it out with a signature | 109 µs |
| Read that back, check the signature, answer, go to the end | 99 µs |
| A whole run in an `Ampule.Runner`, from its start to the message that it is over | 228 µs |

What follows from it:

- **Compile once, and keep the program.** Compiling takes 18 times as long as a run. The program
  is 212 KB in memory. The runs of one process share it, and the runs in runners share one copy
  in the whole VM, however many they are. Where a host keeps it makes a difference too, which the
  end of this section shows.
- **A stored program is not much faster to load than its text is to compile:** 1.58 ms against
  3.21 ms. Loading checks the program as if a stranger had written it, because somebody may have.
  Storing programs is for runs that must go on with the program that they started with, not for
  speed.
- **Storing a run costs next to nothing.** 7 µs to write and 31 µs to read, against 174 µs for
  the run. A savepoint before every effect that takes long is affordable. What the host does with
  the bytes, a row in a database, is not in these figures and will take longer than all of them.
- **The runner costs 54 µs** on top of the run: two processes that are started, the runner and
  the worker that the script runs in, and messages between them and the host. For that, a run
  has an owner, a limit on its memory and a watchdog.

The size of the text matters for compiling, and where a program is copied, as below:

| Text | To compile it |
|---|---|
| 12 lines | 68 µs |
| 514 lines, 12.7 KB | 3.21 ms |
| 14,000 variables, 200 KB | 66 ms |

### Where to keep the program

A host starts most runs in a process that does not have the program yet: the process of a web
request, of a phone call, of a job. The VM copies a value that comes out of an ETS table or from
another process, and this program is 212 KB. What it does not copy is a value in
`:persistent_term`, which all processes read where it stands:

```elixir
:persistent_term.put({MyShop, :order}, program)

{:waiting, request, _run} =
  {MyShop, :order} |> :persistent_term.get() |> Ampule.run(context: context)

request.effect
```

<!-- result -->
```text
:notify
```

Five ways to come by the program of the 514 lines. Every run has a new process, which gets the
program first:

| The program is kept | To get it | That and a whole run | That and a run in a runner | Runs a second, 32 processes |
|---|---|---|---|---|
| In `:persistent_term` | under 0.1 µs | 190 µs | 231 µs | 95,000 |
| In an ETS table | 50 µs | 261 µs | 292 µs | 64,000 |
| In another process, an `Agent` | 79 µs | 292 µs | 330 µs | 17,000 |
| Stored, and loaded for every run | 1.63 ms | 1.87 ms | 1.96 ms | 8,400 |
| Nowhere: the text is compiled for every run | 3.15 ms | 3.85 ms | 3.93 ms | 3,000 |

- **In memory, wherever that is.** Loading the program for every run makes the run 10 times as
  long, and compiling it 20 times.
- **`:persistent_term` is the fastest, for scripts that seldom change.** When an entry is replaced
  or taken out, the VM looks through the memory of every process. And the room for all entries is
  fixed, 1 GB unless the VM is started with another: a VM that runs out of it ends. So it is no
  place for any number of scripts that users write.
- **An ETS table suits many scripts, or scripts that change often.** Each run pays for a copy, and
  a smaller program is a smaller copy. How large the table may grow is for the host to bound.
- **One process that hands the program out is a queue.** With 32 processes that ask, it gives a
  fifth of the runs that `:persistent_term` gives.
- **Runners share one copy among themselves,** wherever the host keeps its own. What a runner costs
  more with an ETS table is the copy of the process that starts it. The runners give their copy up
  a minute or two after the last run of the program, so a host still keeps one: see
  `Ampule.Runner`.
- **After a start of the VM** the texts are compiled again, some 3,300 of this size a second on all
  cores. A stored program is for a run that waits while its script is changed.

## 6. What each capability costs

**Counting steps.** This is the factor of section 4, and it is always paid. A step takes 18 to 22
ns in a loop that only counts, and 38 ns on average in the run of section 5, which also calls
commands and the library.

**A command** costs 0.26 µs for a call, on top of the steps around it: 100,000 rounds of a loop
take 26.5 ms with `+` and 52.0 ms with a command of two numbers in its place. In that time the
arguments are checked against the types of the dialect, the function of the application is
called, and its result is checked. A command that is handed a map costs more, about a microsecond
for a round of its loop, the steps of the loop included. What the command does is compiled Elixir
and has its own speed, so heavy work belongs there.

**An effect** costs 0.86 µs for the request and its answer, on top of the steps around them:
10,000 rounds of a loop take 2.5 ms with a number and 11.1 ms with a request that
`Ampule.drive/3` answers. The run stops, becomes a value that the host holds, and goes on with an
answer that was checked.

**Values that cross the border** are walked through and measured. 5,000 rows of a host, 64,002
parts, go in in 2.3 ms and are measured on their way out in 0.46 ms.

**Pausing** costs almost nothing. The loop of 12 million steps, in one call and in slices:

| The loop | Time | Pauses |
|---|---|---|
| In one call | 213 ms | 0 |
| In calls of 2,000 steps | 218 ms | 6,000 |
| In calls of 100 steps | 244 ms | 120,000 |

A pause and the call that goes on take about a quarter of a microsecond together. In the three
runs of the benchmark, slices of 2,000 steps cost between nothing and 2%, and slices of 100 steps
11 to 14%. A slice of 2,000 steps is 40 to 80 µs of work.

**Storing a run** costs by its size, because all that the run holds is written out.

| The run that waits | Its snapshot | To write it | To read it back |
|---|---|---|---|
| Holds a title | 203 bytes | 0.8 µs | 2.1 µs |
| The order of section 5 | 1,761 bytes | 6 µs | 30 µs |
| Holds 5,000 rows | 484,416 bytes | 2.0 ms | 7.3 ms |

A signature adds half a millisecond to writing the largest of them and a quarter to reading it,
and a microsecond to the others. Reading takes longer than writing because what is read is not
trusted: every part of it is checked before it is a run again.

## 7. In many processes at the same time

A run is a value, and a call that works on it shares nothing with another call but the program,
which nobody changes. So runs fill the cores of the machine. Calls a second, by the number of
processes that do nothing else:

| Processes | 1 | 4 | 8 | 16 | 32 |
|---|---|---|---|---|---|
| Compile the text | 313 | 1,116 | 1,849 | 2,918 | 3,331 |
| Load the stored program | 583 | 1,961 | 3,215 | 5,028 | 6,429 |
| A whole run | 5,661 | 22,192 | 41,801 | 77,422 | 105,607 |
| Start a run, go to the savepoint, write it out signed | 8,672 | 34,078 | 64,654 | 118,755 | 160,589 |
| Read that back, answer, go to the end | 9,798 | 38,805 | 72,553 | 135,844 | 176,119 |
| A whole run in a runner | 4,280 | 16,682 | 30,578 | 47,460 | 65,613 |

- **Runs** are 13.7 times as many with 16 processes as with one, on 16 cores, and 18.7 times as
  many with 32. The second thread of a core adds a third.
- **Runs in runners** stop gaining earlier: 11 times with 16 processes, 15 times with 32. Each of
  them starts two processes and ends them.
- **Compiling and loading** gain least, 10.6 and 11 times with 32 processes. Why has not been
  looked into. A host compiles when a script is saved, which is rare.

The loop that only counts takes 45 to 56 million steps a second in one process, 600 to 744
million in 16, and 800 to 960 million in 32.

## 8. How many in a given time

From the table above, for the script of section 5 on this machine, with every request answered at
once. Read it as the most that Ampule allows, before the host has done any work of its own.

| What | A second | A minute | An hour | A day |
|---|---|---|---|---|
| Whole runs, one core | 5,700 | 340,000 | 20 million | 490 million |
| Whole runs, all cores | 106,000 | 6.3 million | 380 million | 9.1 billion |
| Whole runs in runners, all cores | 66,000 | 3.9 million | 236 million | 5.7 billion |
| Runs started and stored at their savepoint, all cores | 161,000 | 9.6 million | 578 million | 13.9 billion |
| Stored runs read back and finished, all cores | 176,000 | 10.6 million | 634 million | 15.2 billion |
| Scripts of 514 lines compiled, all cores | 3,300 | 200,000 | 12 million | 288 million |
| Steps, one core | 45 to 56 million | 2.7 to 3.4 billion | | |
| Steps, all cores | 800 to 960 million | 48 to 58 billion | | |

For another script, count its steps: `run.steps` of a finished run says how many it took. At 20
to 40 ns a step, a run of 100,000 steps takes 2 to 4 ms of one core, and the default budget of a
run, 1,000,000 steps, takes 20 to 40 ms.

In a real host the effects decide. A run that asks for three effects of 2 ms each, a query, a
call over the network, spends 6 ms waiting and 0.2 ms working. Then the question is not how fast
the interpreter is, but how many runs can wait at the same time, which is the next section.

## 9. Runs that wait

In production a run has an owner while it is active, an `Ampule.Runner`. The benchmark starts
runs, each in a runner of its own, and lets all of them wait at the savepoint, as runs of a host
wait for a person or a service.

| | 10,000 runs, started by one process | 100,000 runs, started by 16 processes |
|---|---|---|
| Until all of them wait | 471 ms | 894 ms |
| Starts a second | 21,209 | 111,846 |
| Memory of one, right after its start | 70,155 bytes | 69,893 bytes |
| Memory of one, three seconds later | 11,097 bytes | 10,712 bytes |
| All answered by one process, and over | 208 ms | 1,696 ms |
| Answered and over, a second | 47,862 | 58,938 |

- **A run that waits takes 11 KB.** A runner goes to sleep after a second without a message and
  gives its memory back, and its worker collects its garbage. 100,000 runs that wait are 1.1 GB.
- **A run that has just started takes 70 KB,** so 100,000 starts within one second take 7 GB for
  a moment. A host that expects such a burst needs the memory for it, or spreads the starts.
- **A run that will wait for long does not have to stay in memory at all.** With a savepoint the
  host stores the run, 1.8 KB here, ends the runner, and starts another from the snapshot when
  the answer is there. Reading it back is the 31 µs of section 5.

## 10. What the figures do not say

- **They are from one machine on one day.** Another processor gives other figures, and section 3
  says how much they moved between runs on this one.
- **The script is made up.** It has the size of a real one and does things that scripts do. A
  script that works on long lists or long texts takes more steps, and a step of the library on a
  large value can take longer than a step of a loop.
- **Every request was answered at once.** No effect did any work. In a real host that work is
  most of the time of a run.
- **Nothing was stored anywhere.** A snapshot was made and dropped. Where it is kept is the
  business of the host.
- **The processes did nothing else.** A host has other work, and the 32 schedulers are 16 cores.
- **The comparison with Elixir is of two ways to write the same thing.** The module of Elixir
  uses clauses of functions and the script uses `if`, as each would be written.
- **Memory limits are not measured here.** `bench/runner_bench.exs` runs scripts that take memory
  without end in runners with a limit, and says how long the limit takes to end them.
- **Regular expressions are not measured here.** The [plan](plan.md) has figures for them: a
  short pattern costs 3 to 4 times what it costs in Elixir, and a search through a long text for
  a pattern that can start anywhere is about 150 times slower than the engine of the BEAM.

## 11. Measure it yourself

    mix bench                                                    # every file in bench/
    mix bench bench/hosting_bench.exs                            # sections 5, 7, 8 and 9, three minutes
    mix bench bench/baseline_bench.exs bench/machine_bench.exs   # section 4, one minute
    mix bench bench/storage_bench.exs                            # section 6, half a minute

`bench/hosting_bench.exs` lets up to 100,000 runs wait at the same time, which takes about 7 GB
for a moment. `AMPULE_BENCH_RUNS=20000 mix bench bench/hosting_bench.exs` does it with fewer.

To measure a script of your own, compile it once and time what your host does with it:

<!-- not run -->
```elixir
{:ok, program} = Ampule.compile(File.read!("my_script.amp"), MyApp.Dialect)

{microseconds, {:done, _value, run}} =
  :timer.tc(fn ->
    program
    |> Ampule.run(context: context)
    |> Ampule.drive(fn request -> {:reply, MyApp.answer(request)} end)
  end)

{microseconds, run.steps}
```

The first call of anything in a VM is slow, so call it a few times before you look, or leave the
measuring to Benchee as the files in `bench/` do.
