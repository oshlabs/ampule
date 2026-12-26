# Ampule

Ampule is an Elixir library for running scripts written by people an application does not trust.
The application defines a small language for its own domain, on top of a base language that looks
like Elixir. A script can use only what that language offers, gets exact limits on processor time
and memory, and can be stopped wherever it waits, stored, and continued later.

**Status:** under construction. The [design](docs/design.md) says what is being built, and the
[plan](docs/plan.md) lists the milestones and how far they are.

What runs so far is the core of the base language and its values: numbers, text, atoms, lists,
tuples, maps, variables, patterns, `if`, `case`, functions and tail calls. A script is compiled,
runs for as many steps as it is given, can be paused and continued, and every error says where in
the script it happened. An atom that a script makes up never becomes an atom of the VM, and what
a script gives back is measured before the host gets it. Dialects, effects and stored runs come
with the next milestones.

```elixir
source = """
def total(n, sum) do
  if n == 0, do: sum, else: total(n - 1, sum + n)
end

total(100, 0)
"""

{:ok, program} = Ampule.compile(source, %Ampule.Dialect{})

# 500 steps, and then the rest
{:paused, :slice, run} = Ampule.run(program, steps: 500)
{:done, 5050, run} = Ampule.continue(run)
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
| `test/support/` | Code that tests share. `Ampule.Test.Fuzz` gives the seeds, the sizes and the guarded runs of the fuzz tests, and its module documentation describes how a fuzz test is written. `Ampule.Test.Generators` makes the scripts for them, and `Ampule.Test.DoorChecker` is the second opinion that the door is held to. |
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
