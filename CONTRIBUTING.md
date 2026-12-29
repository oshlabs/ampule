# Contributing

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

## Where things are

| Path | Content |
|---|---|
| `lib/` | The library. `lib/mix/tasks/` has its task for Mix. |
| `test/` | Unit tests, doctests and property tests, laid out like `lib/`. |
| `test/fuzz/` | Fuzz tests. Each is a property that runs once for each seed and is tagged `:fuzz`. |
| `test/support/` | Code that tests share. `Ampule.Test.Fuzz` gives the seeds, the sizes and the guarded runs of the fuzz tests, and its module documentation describes how a fuzz test is written. `Ampule.Test.Generators` makes the scripts for them, `Ampule.Test.Toolbox` is the dialect that those scripts are written in, `Ampule.Test.Host` answers the effects of that dialect, and `Ampule.Test.Mutate` changes stored runs and programs at random places. `Ampule.Test.DoorChecker` and `Ampule.Test.Types` are the second opinions that the door and the types are held to. `Ampule.Test.Documents` is the dialect of the test that finishes a run in a second Erlang VM. `Ampule.Test.Dialplan` is a dialect with structs, `Ampule.Test.StructGenerators` makes scripts and terms of a host for it, and `Ampule.Test.Intact` says whether what a script handed to the host is something the host could have made. `Ampule.Test.Blocks` is the toolbox with entries, for scripts that are made of blocks. `Ampule.Test.Patterns` makes regular expressions and texts at random, and asks the engine of the BEAM about them under limits. `Ampule.Test.Flow` is a runner whose callbacks do what a test hands it, and tell the test of every call. `MyPBX.Dialplan` is the dialect of section 4 of the design, which `test/ampule/dialplan_test.exs` runs from its start to its end. `Ampule.Test.Pages` takes the examples out of a page of documentation and runs them, and `check_page.exs` does that for one page in a VM of its own. `Ampule.Test.Notebook` evaluates the cells of a notebook and plays its reader. |
| `bench/` | Benchmarks. Each file that ends in `_bench.exs` is one. |
| `guides/` | The guides. `test/ampule/pages_test.exs` runs their examples, and those of the README. |
| `demo/` | Two Livebook notebooks. `test/ampule/demo_test.exs` runs their cells and clicks their buttons. |
| `docs/` | The design, the plan, the threat model, and `docs/performance.md`, which says how fast Ampule is. The build runs the examples of that page as well. |

## Examples in the documentation

Every example in the README, in the guides and in `docs/performance.md` is run by the build, and
what a page says an example gives is compared with what it gives. A comment in front of a block
says what the block is: `<!-- script -->` for the text of a script, `<!-- result -->` and `<!-- output -->` for what
the block before it gives, and `<!-- not run -->` for a block that is left alone. The
documentation of `Ampule.Test.Pages` has the rest. After an example was changed, this writes
into the page what its examples give:

    MIX_ENV=test mix run -e 'Ampule.Test.Pages.fill("guides/hosting-runs.md")'

## Fuzz tests

A fuzz test that fails names its seed. To run that seed again:

    AMPULE_FUZZ_SEEDS=421337 mix test test/fuzz

`AMPULE_FUZZ_SCALE` sets how many times longer than their base size the fuzz tests run. Every fuzz
test bounds the sizes it asks for. A long run should still have a memory limit of the operating
system around it, as a second net:

    (ulimit -v 16000000; mix fuzz)
