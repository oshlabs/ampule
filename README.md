# Ampule

Ampule is an Elixir library for running scripts written by people an application does not trust.
The application defines a small language for its own domain, on top of a base language that looks
like Elixir. A script can use only what that language offers, gets exact limits on processor time
and memory, and can be stopped wherever it waits, stored, and continued later.

**Status:** version 0.3.0. The [design](docs/design.md) says how it is built, and
the [plan](docs/plan.md) lists the milestones that led to it. The
[threat model](docs/threat-model.md) says what a hostile script can try and what stops it. Nine
agents have reviewed the code against it, and so has a model of another maker. No person from
outside the project has yet. An attack
on version 0.1.0 found a script that ends the VM of a host, and others that take more time and
memory than their limits allow: section 5 of the threat model has them, and they are mended in
version 0.2.0. Version 0.2.1 has the mends of what the other model found, in stored programs and
in dialects that are written by hand. An attack on version 0.2.1 found no way out of the sandbox
and none to end the VM, but scripts that took up to some 20 times as long as their steps stand
for. Version 0.3.0 charges more for the two slowest kinds. Until somebody from outside has
reviewed Ampule, put scripts of hostile strangers on a node of their own.

## Where to start

| Guide | What it is about |
|---|---|
| [Getting started](guides/getting-started.md) | A first script, a first dialect, and a run that waits. |
| [Writing a dialect](guides/writing-a-dialect.md) | Each declaration of a dialect, with two dialects built on the way. |
| [The language](guides/the-language.md) | For the author of a script: what a script can say. |
| [The language on one page](guides/language-summary.cheatmd) | The same, as a summary to keep open. |
| [Hosting runs](guides/hosting-runs.md) | Effects, savepoints, events and budgets, and the runner that owns a run in production. |
| [Limits and safety](guides/limits-and-safety.md) | What is promised about a hostile script, what it rests on, and what stays your part. |
| [Debugging scripts](guides/debugging-scripts.md) | What the author of a script is told, and what the host developer sees. |

[Performance](docs/performance.md) says how fast a script is next to compiled Elixir, what a
run, a pause and a stored run cost, and how many runs a machine does in a second.

Two [Livebook](https://livebook.dev) notebooks in `demo/` can be tried. In
[A dialplan](demo/dialplan.livemd) you write the script of a phone system, see what the compiler
says while you type, and play the phone system that the script runs against, line by line if you
like. In [A document process](demo/document_process.livemd) a flow runs up to a review that takes
days, and you kill the process that owns it and start it again from what was stored.

## What there is

What runs so far is the base language, dialects, effects and stored runs: numbers, text, atoms,
lists, tuples, maps, ranges, variables, patterns and guards, `if`, `cond`, `case`, `with`,
functions with several clauses, `fn` and `&`, tail calls, `raise`, and the bit syntax for
dialects that switch it on. A script is compiled, runs for as many steps as it is given, can be paused and
continued, and every error says where in the script it happened. An atom that a script makes up
never becomes an atom of the VM, and what a script gives back is measured before the host gets
it. An application declares the commands, the effects and the context of its own dialect. A
script that calls an effect hands the host a request and waits, and a run that waits can be
stored as a small binary and finished later, in another VM. A script has a library under the
names of Elixir: `String`, `Integer`, `Float`, `List`, `Tuple`, `Map`, `Keyword` and `Enum`, each
function priced by the size of its work. A dialect can share structs of the application with its
scripts: a script reads, matches, builds and changes them, and the application is handed real
structs that its own rule has checked. A dialect can say that its scripts are made of blocks, such
as `route "internal" do ... end`, and declare events, such as a hangup, that the host tells a run
while it waits. Functions that many scripts share go into script modules, which the host keeps
under their names, and a run stays on the modules that it was started with. A dialect can switch
regular expressions on, which are looked for by a matcher of Ampule's own that no pattern can make
slow.

```elixir
defmodule MyApp.Dialplan do
  use Ampule.Dialect

  # What the host gives a run when it starts. A script reads it with @caller.
  context caller: text(max: 32), attempts: 0..10

  @doc "The country of a number, by its prefix."
  defcommand country(number :: text(max: 32)) :: :nl | :be | :unknown do
    case number do
      "+31" <> _rest -> :nl
      "+32" <> _rest -> :be
      _other -> :unknown
    end
  end
end

source = """
def greeting(country) do
  case country do
    :nl -> "welkom"
    :be -> "bienvenue"
    _ -> "welcome"
  end
end

greeting(country(@caller))
"""

{:ok, program} = Ampule.compile(source, MyApp.Dialplan)

# 5 steps, and then the rest
{:paused, :slice, run} = Ampule.run(program, steps: 5, context: %{caller: "+3120123", attempts: 0})
{:done, "welkom", run} = Ampule.continue(run)
```

The signature of a command is checked on every call, before its body runs. A script that calls
`country(1555)` ends with an error that says where it happened, and the code of the command never
sees the number:

```text
** (script error) country/1: number must be a text of at most 32 bytes, but this is 1555
    script:1:1: in the main flow
```

A command is worked off inside the interpreter. An effect is what the host does for a script, in
its own time: the script stops there, and the host answers when it can. In between, the run is
plain data that can be stored.

```elixir
defmodule MyApp.Reviews do
  use Ampule.Dialect

  @doc "Asks a group of people to review a document. A run is stored while it waits here."
  defeffect review(title :: text(max: 200), group :: text(max: 64)) :: :approved | :rejected,
    savepoint: true
end

{:ok, program} = Ampule.compile(~S|{"The plan", review("The plan", "editors")}|, MyApp.Reviews)

# The script asks the host, and waits.
{:waiting, request, run} = Ampule.run(program)
%Ampule.Request{id: 1, effect: :review, args: ["The plan", "editors"], savepoint: true} = request

# The run as a binary of 215 bytes, signed with a key of the host.
{:ok, snapshot} = Ampule.dump(run, sign: "a key of the host")

# Days later, in another Erlang VM:
{:ok, run} = Ampule.load(snapshot, program, verify: "a key of the host")
{:done, {"The plan", :approved}, _run} = Ampule.resume(run, :approved)
```

A snapshot comes back from wherever the host kept it, so `Ampule.load/3` checks all of it and
refuses what is damaged, with a reason and without raising. A snapshot that was signed is refused
when somebody changed it. One that nobody signed can be changed into another run that passes the
checks, so a host that keeps snapshots where others can write signs them.

A dialect can share structs of the application with its scripts. The fields, their defaults and
the keys that must be given are read from the `defstruct`, so nothing is written twice.

```elixir
defmodule MyApp.URI do
  @enforce_keys [:host]
  defstruct user: nil, host: nil, port: 5060

  def validate(%__MODULE__{user: user, host: host, port: port}) do
    cond do
      not (is_nil(user) or is_binary(user)) -> {:error, "user is a text or nil"}
      not is_binary(host) -> {:error, "host is a text"}
      port not in 1..65_535 -> {:error, "port is from 1 to 65535"}
      true -> :ok
    end
  end

  def to_string(uri), do: "sip:#{uri.user}@#{uri.host}:#{uri.port}"
end

defmodule MyApp.Call do
  defstruct [:id]
end

defmodule MyApp.Phones do
  use Ampule.Dialect

  @doc "The address of a phone."
  expose MyApp.URI, build: true, check: &MyApp.URI.validate/1, text: &MyApp.URI.to_string/1

  @doc "A call. A script holds it, and can neither look into it nor make one."
  expose MyApp.Call, fields: []

  context call: MyApp.Call.t(), caller: MyApp.URI.t()

  @doc "Rings a phone, and says how that ended."
  defeffect ring(call :: MyApp.Call.t(), phone :: MyApp.URI.t()) :: :answered | :busy
end
```

A script of that dialect builds an address, and the host is handed structs of its own modules:

```elixir
source = ~S"""
desk = %MyApp.URI{user: "desk", host: @caller.host}

case ring(@call, desk) do
  :answered -> "answered at #{desk}"
  :busy -> ring(@call, %{desk | user: "voicemail"})
end
"""

{:ok, program} = Ampule.compile(source, MyApp.Phones)
context = %{call: %MyApp.Call{id: 7}, caller: %MyApp.URI{user: "alice", host: "example.com"}}

# The host is handed its own structs, and the URI has passed MyApp.URI.validate/1.
{:waiting, request, run} = Ampule.run(program, context: context)
[%MyApp.Call{id: 7}, %MyApp.URI{user: "desk", host: "example.com", port: 5060}] = request.args

{:done, "answered at sip:desk@example.com:5060", _run} = Ampule.resume(run, :answered)
```

In a script a struct is not a map, and the rule of the application is asked about every struct
that a script makes. So the code of the application can use what it is handed as it is:

| A script writes | and gets |
|---|---|
| `%{@caller \| port: "5060"}` | `this is not a valid MyApp.URI: port is from 1 to 65535` |
| `Map.put(@caller, :port, 0)` | `Map.put needs a map as its first argument, but this is %MyApp.URI{...}` |
| `@call.id` | `a script cannot look into a MyApp.Call` |
| `%MyApp.Call{id: 1}` | `a script cannot build or change a MyApp.Call in this dialect`, when it is compiled |

A dialect can say that its scripts are made of blocks, and the host says at which block a run
starts. It can declare events, which the host tells a run that waits. A script reacts with a
handler, which takes the run over: the wait is dropped, the rest of the block never runs, and what
the handler does is what the run does from there on.

```elixir
defmodule MyApp.Switchboard do
  use Ampule.Dialect

  @doc "What is done with a call for one department."
  entry route(department :: text(max: 32))

  @doc "The caller hung up."
  defevent hangup(cause :: :caller_left | :network)

  @doc "Rings a phone, and says how that ended."
  defeffect ring(phone :: text(max: 32)) :: :answered | :busy

  @doc "Writes a line to the log of the call."
  defeffect log(line :: text(max: 200)) :: :ok
end

source = ~S"""
route "sales" do
  case ring("desk") do
    :answered -> "answered"
    :busy -> "busy"
  end
end

route "support" do
  ring "helpdesk"
end

on :hangup, cause do
  log "the call ended: #{cause}"
  "gone"
end
"""

{:ok, program} = Ampule.compile(source, MyApp.Switchboard)
[route: "sales", route: "support"] = Ampule.Program.entries(program)

# The phone rings, and the caller hangs up.
{:waiting, %Ampule.Request{effect: :ring, args: ["desk"]}, run} =
  Ampule.run(program, entry: {:route, "sales"})

{:waiting, %Ampule.Request{effect: :log, args: ["the call ended: caller_left"]}, run} =
  Ampule.signal(run, :hangup, :caller_left)

{:done, "gone", _run} = Ampule.resume(run, :ok)
```

An event is taken only while a run waits, so no two pieces of a script ever run at the same time.
A report from inside a handler says where the script was waiting when the event arrived:

```text
waiting for the host to answer log/1
    script:13:3: in the handler on :hangup
    which handles an event that arrived
    while the script was waiting at script:2, in route "sales"
    variables there: cause = :caller_left
```

In an application a run needs an owner while it is active. `Ampule.Runner` is one: a process for
each run, which asks a module of the application for the effects, holds events until the run can
take them, and keeps the interpreter in a second process with a limit on its memory.

```elixir
defmodule MyApp.CallFlow do
  use Ampule.Runner

  @impl true
  def handle_effect(%Ampule.Request{effect: :ring}, owner) do
    # The answer comes later, from any process, with Ampule.Runner.reply/3.
    {:wait, owner}
  end

  def handle_effect(%Ampule.Request{effect: :log, args: [line]}, owner) do
    send(owner, {:log, line})
    {:reply, :ok, owner}
  end

  @impl true
  def handle_outcome(outcome, owner) do
    send(owner, outcome)
    {:stop, owner}
  end
end

{:ok, runner} =
  Ampule.Runner.start_link(MyApp.CallFlow, self(), program: program, entry: {:route, "sales"})

# The caller hangs up, whatever the script is doing at that moment.
:ok = Ampule.Runner.signal(runner, :hangup, :caller_left)

receive do
  {:log, "the call ended: caller_left"} -> :ok
end

receive do
  {:done, "gone"} -> :ok
end
```

A script that takes more memory than its runner allows, or a command of the dialect that does not
return, ends its own run, with an error that says where the run was, and nothing else in the
application. A run that waits costs two small processes, 9 KB together, whatever the size of its
script. A run that was stored at a savepoint needs no process at all: its runner ends, and another
takes the run up from the binary, in this VM or in another.

Functions that many scripts share go into script modules. A module is a text of its own, which
the host keeps under its name wherever it likes and hands to the compiler through a loader.

```elixir
modules = %{
  "Routing" => ~S"""
  defmodule Routing do
    import Numbers

    def target(number) do
      case national(number) do
        "020" <> _rest -> "amsterdam"
        _ -> "elsewhere"
      end
    end
  end
  """,
  "Numbers" => ~S"""
  defmodule Numbers do
    def national("+31" <> rest), do: "0" <> rest
    def national("0" <> _rest = number), do: number
  end
  """
}

# The name of a module in, its text out, with the name that reports show for it.
loader = fn name ->
  with {:ok, text} <- Map.fetch(modules, name),
       do: {:ok, text, file: String.downcase(name) <> ".amp"}
end

source = ~S"""
import Routing

"to " <> target(@caller)
"""

{:ok, program} = Ampule.compile(source, MyApp.Dialplan, loader: loader, file: "dialplan.amp")
["Routing", "Numbers"] = Enum.map(program.modules, & &1.name)

{:done, "to amsterdam", _run} = Ampule.run(program, context: %{caller: "+3120123", attempts: 0})
```

Everything is fetched when the script is compiled, and the program is the script and its modules
as they were then. A module that is edited afterwards gives another program the next time the
script is compiled, and a run that waits finishes on the program that it was started with. The
loader is asked for a name and nothing else, so who may use which module is decided there. An
error inside a module says where, here for the caller `"112"`:

```text
** (script error) no clause of Numbers.national/1 matches the argument "112"
    routing.amp:5:10: in Routing.target/1
      |
    5 |     case national(number) do
      |          ^
    called from the main flow, dialplan.amp:3
    variables there: number = "112"
```

A dialect can switch regular expressions on. A script then has `~r`, `=~` and the functions of
`Regex`, with what they mean in Elixir. Ampule looks for a pattern with a matcher of its own, which
goes through the text once and never goes back, so no pattern and no text can make a search take
longer than its size says. A function that looks for every match, as `Regex.scan/2` does, starts
a search behind each match, so its work can grow with the square of the length of the text. All of
it is counted in steps, and a run can be paused and stored in the middle of a search. For a
pattern of the host on a text from a script, `Ampule.Regex` puts a guard around Elixir's `Regex`.

```elixir
defmodule MyApp.Numbers do
  use Ampule.Dialect, enable: [:regex]

  context caller: text(max: 32)

  @doc "The digits that a caller typed, found with a pattern of the host."
  defcommand digits(typed :: text(max: 64)) :: text | nil do
    case Ampule.Regex.run(~r/^\s*(\d+)\s*#?$/, typed) do
      {:ok, [_whole, digits]} -> digits
      _no_match_or_refused -> nil
    end
  end
end

source = ~S"""
case Regex.named_captures(~r/^\+(?<country>31|32)(?<rest>\d+)$/, @caller) do
  %{"country" => "31", "rest" => rest} -> "nl " <> rest
  %{"country" => "32", "rest" => rest} -> "be " <> rest
  nil -> if @caller =~ ~r/^0\d{9}$/, do: "national", else: digits(@caller)
end
"""

{:ok, program} = Ampule.compile(source, MyApp.Numbers)
{:done, "nl 201234567", _run} = Ampule.run(program, context: %{caller: "+31201234567"})
{:done, "national", _run} = Ampule.run(program, context: %{caller: "0201234567"})
{:done, "1234", _run} = Ampule.run(program, context: %{caller: " 1234 #"})

# A pattern and a text that keep Elixir's Regex busy until it gives up: 342 steps.
slow = ~S|String.duplicate("a", 30) <> "b" =~ ~r/^(a+)+$/|
{:ok, program} = Ampule.compile(slow, MyApp.Numbers)
{:done, false, %Ampule.Run{steps: 342}} = Ampule.run(program, context: %{caller: ""})
```

The price is what such a matcher cannot do. A pattern that asks for it does not compile, and the
message points into the pattern:

```text
** (compile error) asking for what a group matched, as in \1, is not supported, a pattern of a script never goes back, so it cannot ask for the same text again
    numbers.amp:1:20
      |
    1 | @caller =~ ~r/^(\d)\1+$/
      |                    ^
```

## Development

Ampule is developed on Elixir 1.20 and Erlang/OTP 29.

    mix deps.get
    mix ci

`mix ci` is the build. It checks the formatting, compiles without warnings, runs Credo, the tests
and Dialyzer, and builds the documentation. It has to pass before a change is pushed. The first
run takes about a minute, because Dialyzer builds its tables.

| Command | What it does |
|---|---|
| `mix ci` | Everything the build checks. |
| `mix test` | The tests, with the fuzz tests at a size that takes seconds. |
| `mix fuzz` | Only the fuzz tests, a hundred times as long. |
| `mix bench` | The benchmarks in `bench/`, or the files that are named. |
| `mix docs` | The documentation, in `doc/`. |

The same build runs on GitHub Actions from `.github/workflows/ci.yml`. For now that workflow
starts only by hand. The comment at its top says how to make it run for every push.

### Where things are

| Path | Content |
|---|---|
| `lib/` | The library. |
| `test/` | Unit tests, doctests and property tests, laid out like `lib/`. |
| `test/fuzz/` | Fuzz tests. Each is a property that runs once for each seed and is tagged `:fuzz`. |
| `test/support/` | Code that tests share. `Ampule.Test.Fuzz` gives the seeds, the sizes and the guarded runs of the fuzz tests, and its module documentation describes how a fuzz test is written. `Ampule.Test.Generators` makes the scripts for them, `Ampule.Test.Toolbox` is the dialect that those scripts are written in, `Ampule.Test.Host` answers the effects of that dialect, and `Ampule.Test.Mutate` changes stored runs and programs at random places. `Ampule.Test.DoorChecker` and `Ampule.Test.Types` are the second opinions that the door and the types are held to. `Ampule.Test.Documents` is the dialect of the test that finishes a run in a second Erlang VM. `Ampule.Test.Dialplan` is a dialect with structs, `Ampule.Test.StructGenerators` makes scripts and terms of a host for it, and `Ampule.Test.Intact` says whether what a script handed to the host is something the host could have made. `Ampule.Test.Blocks` is the toolbox with entries, for scripts that are made of blocks. `Ampule.Test.Patterns` makes regular expressions and texts at random, and asks the engine of the BEAM about them under limits. `Ampule.Test.Flow` is a runner whose callbacks do what a test hands it, and tell the test of every call. `MyPBX.Dialplan` is the dialect of section 4 of the design, which `test/ampule/dialplan_test.exs` runs from its start to its end. `Ampule.Test.Pages` takes the examples out of a page of documentation and runs them, and `check_page.exs` does that for one page in a VM of its own. `Ampule.Test.Notebook` evaluates the cells of a notebook and plays its reader. |
| `bench/` | Benchmarks. Each file that ends in `_bench.exs` is one. |
| `guides/` | The guides. `test/ampule/pages_test.exs` runs their examples, and those of this page. |
| `demo/` | Two Livebook notebooks. `test/ampule/demo_test.exs` runs their cells and clicks their buttons. |
| `docs/` | The design, the plan, the threat model, and `docs/performance.md`, which says how fast Ampule is. The build runs the examples of that page as well. |

### Examples in the documentation

Every example in this page, in the guides and in `docs/performance.md` is run by the build, and what a page says an
example gives is compared with what it gives. A comment in front of a block says what the block
is: `<!-- script -->` for the text of a script, `<!-- result -->` and `<!-- output -->` for what
the block before it gives, and `<!-- not run -->` for a block that is left alone. The
documentation of `Ampule.Test.Pages` has the rest. After an example was changed, this writes
into the page what its examples give:

    MIX_ENV=test mix run -e 'Ampule.Test.Pages.fill("guides/hosting-runs.md")'

### Fuzz tests

A fuzz test that fails names its seed. To run that seed again:

    AMPULE_FUZZ_SEEDS=421337 mix test test/fuzz

`AMPULE_FUZZ_SCALE` sets how many times longer than their base size the fuzz tests run. Every fuzz
test bounds the sizes it asks for. A long run should still have a memory limit of the operating
system around it, as a second net:

    (ulimit -v 16000000; mix fuzz)

## Licence

Ampule is released under the Apache License, Version 2.0. See [LICENSE](LICENSE).
