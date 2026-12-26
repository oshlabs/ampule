# Ampule

Ampule is an Elixir library for running scripts written by people an application does not trust.
The application defines a small language for its own domain, on top of a base language that looks
like Elixir. A script can use only what that language offers, gets exact limits on processor time
and memory, and can be stopped wherever it waits, stored, and continued later.

**Status:** under construction. The [design](docs/design.md) says what is being built, and the
[plan](docs/plan.md) lists the milestones and how far they are.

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
function priced by the size of its work. Structs, events and script modules come with the next
milestones.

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
refuses what is damaged or changed, with a reason and without raising.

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
| `test/support/` | Code that tests share. `Ampule.Test.Fuzz` gives the seeds, the sizes and the guarded runs of the fuzz tests, and its module documentation describes how a fuzz test is written. `Ampule.Test.Generators` makes the scripts for them, `Ampule.Test.Toolbox` is the dialect that those scripts are written in, `Ampule.Test.Host` answers the effects of that dialect, and `Ampule.Test.Mutate` changes stored runs and programs at random places. `Ampule.Test.DoorChecker` and `Ampule.Test.Types` are the second opinions that the door and the types are held to. `Ampule.Test.Documents` is the dialect of the test that finishes a run in a second Erlang VM. |
| `bench/` | Benchmarks. Each file that ends in `_bench.exs` is one. |
| `docs/` | The design and the plan. |

### Fuzz tests

A fuzz test that fails names its seed. To run that seed again:

    AMPULE_FUZZ_SEEDS=421337 mix test test/fuzz

`AMPULE_FUZZ_SCALE` sets how many times longer than their base size the fuzz tests run. Every fuzz
test bounds the sizes it asks for. A long run should still have a memory limit of the operating
system around it, as a second net:

    (ulimit -v 16000000; mix fuzz)

## Licence

Ampule is released under the Apache License, Version 2.0. See [LICENSE](LICENSE).
