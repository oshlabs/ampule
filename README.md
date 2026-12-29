# <img src="assets/logo.svg" alt="" height="38" align="top"> Ampule

**Let your users write scripts for your Elixir application, without trusting them with it.**

Ampule is a small scripting language that you put inside your application. Scripts look like
Elixir, but Elixir never runs them. Ampule compiles them itself and runs them in an interpreter of
its own, which counts every step, checks the size of a value before making it, and can stop
anywhere and go on later, even in another VM.

You decide which words the language has. A phone system gives its scripts `ring` and
`voicemail`, a web shop gives them `approve` and `refund`. Behind each word is your own Elixir
code. Whatever you did not offer does not exist.

[Getting started](guides/getting-started.md) ·
[Writing a dialect](guides/writing-a-dialect.md) ·
[The language](guides/the-language.md) ·
[Limits and safety](guides/limits-and-safety.md) ·
[All documentation](#documentation)

> **Status: version 0.3.0, and young.** AI agents have attacked the code, and what they
> found was mended or written down. No person from outside the project has reviewed it yet. Until
> that has happened, run scripts of hostile strangers on a node of their own. The
> [threat model](docs/threat-model.md) says what was found, and what is still open.

## Why Ampule

Sooner or later a customer wants a rule that only they need: ring the desk for twenty seconds, and
then the mobile. Ask a manager, but only above 500 euros. You can build a settings page with a
hundred checkboxes, or you can let them write five lines of code. Then you have to run code that
you did not write.

**Evaluating it as Elixir is the short way, and a risky one.** The script then runs on the BEAM as
real code, behind a list of what it may call. One gap in that list, and it has your whole VM. And
it needs no gap to do harm: memory, processor time and the table of atoms are shared with
everything else that runs there, so each of them needs a guard of its own.

**[Luerl](https://github.com/rvirding/luerl) shows a better way:** an interpreter, for which a
script is only data. But it speaks Lua. Ampule takes that idea to people who like the syntax of
Elixir, with pattern matching, pipes and `case`, and builds the limits, the pausing and the
storing into the interpreter from the start.

## A first look

A platform for web shops lets every shop write its own rule for refunds. It declares what such a
rule can use, in a module that is called a **dialect**:

```elixir
defmodule MyShop.Refunds do
  use Ampule.Dialect

  # What a script can read, as @customer and @amount. The amount is in cents.
  context customer: text(max: 64), amount: 0..1_000_000

  @doc "How many orders a customer has placed."
  defcommand orders(customer :: text(max: 64)) :: integer do
    # Any Elixir code of yours. It runs at once.
    Map.get(%{"ada" => 31, "bob" => 2}, customer, 0)
  end

  @doc "Asks a team to decide. That can take days."
  defeffect approve(amount :: 0..1_000_000, team :: text(max: 32)) ::
              {:approved, text} | {:rejected, text},
            savepoint: true

  @doc "Pays money back."
  defeffect refund(amount :: 0..1_000_000) :: :ok, quota: 1

  @doc "Sends the customer a message."
  defeffect message(body :: text(max: 2_000)) :: :ok, quota: 3
end
```

And this is the rule of one shop, a script in that dialect:

<!-- script: dialect: MyShop.Refunds, compile: true, as: :source -->
```elixir
def pay(note) do
  refund(@amount)
  message("Your money is on its way.")
  "refunded, #{note}"
end

cond do
  @amount <= 2_500 ->
    pay("a small amount")

  @amount <= 10_000 and orders(@customer) > 10 ->
    pay("a loyal customer")

  true ->
    case approve(@amount, "finance") do
      {:approved, by} -> pay("approved by #{by}")
      {:rejected, reason} -> message("Sorry, no refund: #{reason}")
    end
end
```

Your application compiles that text, here `source`, and starts a run. A small refund for a loyal
customer would go straight through. This one is large, so the script comes to `approve` and stops
there:

```elixir
{:ok, program} = Ampule.compile(source, MyShop.Refunds, file: "refunds.amp")

{:waiting, request, run} = Ampule.run(program, context: %{customer: "bob", amount: 48_000})
{request.effect, request.args}
```

<!-- result -->
```text
{:approve, [48000, "finance"]}
```

The finance team answers on Monday. Until then the run needs no process, and not even a VM. It is
a value, and you can store it wherever you like:

```elixir
{:ok, snapshot} = Ampule.dump(run, sign: "a secret of yours")

# On Monday, in another VM:
{:ok, run} = Ampule.load(snapshot, program, verify: "a secret of yours")
{:waiting, request, _run} = Ampule.resume(run, {:approved, "grace"})

{byte_size(snapshot), request.effect, request.args}
```

<!-- result -->
```text
{266, :refund, [48000]}
```

That is a script in the middle of a `case`, in a few hundred bytes. Its author wrote no callback,
no state machine and no job queue, only `case approve(...) do`.

## Go on, try to break it

Here are three scripts of a user that you would rather not have. Under each is what Ampule says.

**Read a file.** There is no such word, so it does not compile:

<!-- script: error: true -->
```elixir
File.read!("/etc/passwd")
```

<!-- output -->
```text
** (compile error) module File is not available
    script:1:6
      |
    1 | File.read!("/etc/passwd")
      |      ^
```

**Never stop.** Every step is counted, and the steps of a run are limited:

<!-- script: error: true -->
```elixir
def forever(n), do: forever(n + 1)

forever(0)
```

<!-- output -->
```text
** (script error) the script used up the 1000000 steps of its run
    script:1:29: in forever/1
    called from the main flow, script:3
    variables there: n = 249999
```

**Eat all the memory.** The size of the text is worked out first, and the text is never made:

<!-- script: error: true -->
```elixir
line = String.duplicate("=", 1_000)
String.duplicate(line, 100_000)
```

<!-- output -->
```text
** (script error) this text would have 100000000 bytes, and a value can have 1048576 at most
    script:2:8: in the main flow
    variables there:
        line = "===================================================================="... (1000 bytes)
```

What else a script author may try, and what is there to stop it:

| To | Is met by |
|---|---|
| call a module, a process, the file system or the network | A script knows the words of its dialect and no others. Its text never becomes code of the BEAM. |
| fill the table of atoms | No name in a script ever becomes an atom of the VM. |
| hang the regex engine with `~r/^(a+)+$/` | A matcher of Ampule's own, which never goes back in the text and is counted like everything else. |
| forge a struct or a function | A script builds only the structs that you allow, and your own check decides whether one is valid. Functions are sealed, and nothing in the language opens one. |
| ask for a costly effect in a loop | An effect can have a quota. |
| change a stored run | A snapshot is checked in full when it is loaded, and can be signed. |

Unit tests and fuzz tests hold Ampule to this with every build. That is not a proof, and a script
still shares a VM with your application. [Limits and safety](guides/limits-and-safety.md) says
what is promised, what the promise rests on, and what stays your part.

## A phone call, with a hangup in the middle

Scripts can be made of blocks, and can react to what happens while they wait. This dialect is for
the customers of a phone system:

```elixir
defmodule MyPBX.Routes do
  use Ampule.Dialect

  context caller: text(max: 32)

  @doc "What is done with a call for one department."
  entry route(department :: text(max: 32))

  @doc "The caller hung up."
  defevent hangup(cause :: :caller_left | :network)

  @doc "Rings a phone, and says how that ended."
  defeffect ring(phone :: text(max: 32), opts :: [timeout: 1..120] \\ []) ::
              :answered | :busy | :no_answer

  @doc "Takes a message."
  defeffect voicemail(box :: text(max: 32)) :: :ok

  @doc "Writes a line to the log of the call."
  defeffect log(line :: text(max: 200)) :: :ok
end
```

One customer's script, with two departments and an answer to a caller who hangs up:

<!-- script: dialect: MyPBX.Routes, compile: true, as: :source -->
```elixir
route "sales" do
  case ring("desk", timeout: 20) do
    :answered -> "answered"
    _busy_or_no_answer -> leave_message("sales")
  end
end

route "support" do
  leave_message("support")
end

def leave_message(box) do
  voicemail(box)
  "message taken"
end

on :hangup, cause do
  log("#{@caller} is gone: #{cause}")
  "gone"
end
```

In production a run has an owner. `Ampule.Runner` is a process for each run, which you put under a
supervisor. It asks your module for the effects, passes events on, hands you the run to store at its
savepoints, and puts a limit on the memory of the interpreter:

```elixir
defmodule MyPBX.Call do
  use Ampule.Runner

  @impl true
  def handle_effect(%Ampule.Request{effect: :log, args: [line]}, owner) do
    send(owner, {:log, line})
    {:reply, :ok, owner}
  end

  def handle_effect(%Ampule.Request{}, owner) do
    # The phone rings. The answer comes later, with Ampule.Runner.reply/3.
    {:wait, owner}
  end

  @impl true
  def handle_outcome(outcome, owner) do
    send(owner, outcome)
    {:stop, owner}
  end
end

{:ok, program} = Ampule.compile(source, MyPBX.Routes, file: "routes.amp")

{:ok, call} =
  Ampule.Runner.start_link(MyPBX.Call, self(),
    program: program,
    entry: {:route, "sales"},
    context: %{caller: "+3120123"}
  )

# The phone at the desk rings, and the caller hangs up.
:ok = Ampule.Runner.signal(call, :hangup, :caller_left)

line =
  receive do
    {:log, line} -> line
  end

receive do
  {:done, value} -> {line, value}
end
```

<!-- result -->
```text
{"+3120123 is gone: caller_left", "gone"}
```

A script does one thing at a time. The handler takes over from the block that was waiting, so its
author never has to think about two pieces of a script running at once.

## What you get

- **A language of your own.** Commands, effects, context, blocks, events, and structs of your
  application that scripts can read, match on and build.
  [Writing a dialect](guides/writing-a-dialect.md)
- **Types at the border.** Every argument, answer and value of the context is checked against its
  type, so your code is handed what its signature says.
  [Types](guides/writing-a-dialect.md#types)
- **Exact budgets.** The same script takes the same number of steps every time. A run that has
  used them up is paused and not killed: look at where it stands, and give it more or give it up.
  [Slices and budgets](guides/hosting-runs.md#slices-and-budgets)
- **Runs that outlive a restart.** Wait for a person for a week, and take the run up again where
  it stood. [Savepoints](guides/hosting-runs.md#savepoints)
- **A library that people know.** `Enum`, `String`, `Map`, `List`, `Keyword` and more, under the
  names that they have in Elixir, each function priced by the size of its work.
  [The language](guides/the-language.md)
- **Script modules,** for functions that many scripts share. You keep them wherever you like.
  [Script modules](guides/hosting-runs.md#script-modules)
- **A reference for your script authors,** written from your declarations by
  `Ampule.Dialect.reference/1`.
- **Nothing to build.** No native code, and one dependency, `:telemetry`.

And errors that somebody who has never seen your code can read, with the place, the call stack,
the variables, and a guess at what was meant:

```elixir
{:error, [diagnostic]} = Ampule.compile(~S|aprove(@amount, "finance")|, MyShop.Refunds)
Ampule.Diagnostic.format(diagnostic)
```

<!-- output -->
```text
** (compile error) undefined function aprove/2, did you mean approve/2?
    script:1:1
      |
    1 | aprove(@amount, "finance")
      | ^
```

[Debugging scripts](guides/debugging-scripts.md) has more, and shows how to run a script line by
line.

## How it compares

| | Scripts are written in | They are run by | A script that takes too long | Stop in the middle, store, go on later |
|---|---|---|---|---|
| [Dune](https://github.com/functional-rewire/dune) | Elixir | Elixir's own evaluator, after a check against a list | its process is killed | no |
| [Luerl](https://github.com/rvirding/luerl) | Lua | an interpreter in Erlang | its process is killed | no |
| [Lua](https://github.com/deviceio/lua) | Lua | a virtual machine in Elixir | gets an error, after a number of instructions | no |
| **Ampule** | a part of Elixir | an interpreter in Elixir | is paused, after a number of steps, and can be given more | yes |

Looked up in December 2026, for Dune 0.3.18, Luerl 1.5.1 and Lua 1.2.0. All three are good at what
they are for. Take Dune for a playground where people learn real Elixir, and mind what its README
says about security. Take Luerl or Lua if your users know Lua.

**Ampule is not for you** if your scripts do heavy computing, or need processes, macros or
packages from Hex. A script cannot have those.

## What it costs

A script is slower than compiled Elixir, because every step of it is counted and checked:

| What | Figure |
|---|---|
| A script that decides, and leaves the work to its host | 26 times slower than the same lines in compiled Elixir |
| A script that does nothing but compute | 80 to 230 times slower |
| A whole run of a script of 514 lines, with 61 commands and 3 effects | 174 µs |
| Such runs in a second, on one core and on all 16 | 5,700 and 106,000 |
| A run that waits in a runner | 11 KB of memory |
| A run that waits in your database | no memory at all |

These are from a desktop computer with a Ryzen 9 7950X3D. For a script that says what should happen
and lets your Elixir code do it, one query to a database usually takes longer than the whole run
around it. [Performance](docs/performance.md) says how this was measured, and how to measure it on
your own machine.

## Installing

Ampule needs Elixir 1.20 or later. It is not on Hex yet, so take it from GitHub:

<!-- not run -->
```elixir
def deps do
  [
    {:ampule, github: "oshlabs/ampule", tag: "v0.3.0"}
  ]
end
```

Then try it in `iex -S mix`:

```elixir
Ampule.eval("Enum.map(1..5, fn n -> n * n end)")
```

<!-- result -->
```text
{:ok, [1, 4, 9, 16, 25]}
```

[Getting started](guides/getting-started.md) goes on from here, to a first dialect and a run that
waits.

## Documentation

| Guide | What it is about |
|---|---|
| [Getting started](guides/getting-started.md) | A first script, a first dialect, and a run that waits. |
| [Writing a dialect](guides/writing-a-dialect.md) | Each declaration of a dialect, with two dialects built on the way. |
| [Hosting runs](guides/hosting-runs.md) | Effects, savepoints, events and budgets, and the runner that owns a run in production. |
| [Limits and safety](guides/limits-and-safety.md) | What is promised about a hostile script, what it rests on, and what stays your part. |
| [Debugging scripts](guides/debugging-scripts.md) | What the author of a script is told, what the host developer sees, and how to look into a run that waits, hangs or failed. |

For the people who write your scripts:

| Guide | What it is about |
|---|---|
| [The language](guides/the-language.md) | What a script can say, with an example for everything. |
| [The language on one page](guides/language-summary.cheatmd) | The same, as a summary to keep open. |

To play with, two [Livebook](https://livebook.dev) notebooks. Clone the repository and open them
from there:

| Notebook | What you do |
|---|---|
| [A dialplan](demo/dialplan.livemd) | Write the script of a phone system, and play the phones that it rings. |
| [A document process](demo/document_process.livemd) | Run a flow up to a review that takes days, kill the process that owns it, and take it up again. |

And for those who want to know how it works:

| Page | What it is about |
|---|---|
| [Threat model](docs/threat-model.md) | What a hostile script can try, what stops it, what reviews found, and what is left. |
| [Performance](docs/performance.md) | What everything costs, how it was measured, and where to keep a program. |
| [Design](docs/design.md) | How Ampule is built, and why, choice by choice. |
| [Plan](docs/plan.md) | The milestones that led here. |
| [A mistake in the BEAM's regex engine](docs/beam-regex-bug.md) | What the fuzz tests of Ampule's matcher found in the engine that they compare it with. |

## Contributing

Reports of mistakes are welcome, and most of all a script that gets out or takes more than its
limits allow. `mix ci` runs everything that the build checks, the examples on this page among them.
[Contributing](CONTRIBUTING.md) says how the project is laid out.

## Licence

Ampule is released under the Apache License, Version 2.0. See [LICENSE](LICENSE).
