# Getting started

Ampule runs scripts that people outside your team write, inside your Elixir application. A script
can do what your application lets it do and nothing else, it cannot take more processor time or
memory than you allow, and a run of it can be stored and continued later.

This page goes from nothing to a script that asks your application a question and waits for the
answer. Every example on it is run by the tests of Ampule.

## Installing

Add Ampule to the dependencies in `mix.exs`:

<!-- not run -->
```elixir
def deps do
  [
    {:ampule, github: "oshlabs/ampule", tag: "v0.1.0"}
  ]
end
```

Ampule needs Elixir 1.20 or later. It has one dependency of its own, `:telemetry`, and no native
code.

## A first script

`Ampule.eval/2` takes the text of a script and gives its result.

```elixir
Ampule.eval("""
prices = [120, 80, 45]
Enum.sum(prices) * 1.21
""")
```

<!-- result -->
```text
{:ok, 296.45}
```

The script looks like Elixir because the language is a part of Elixir: values, patterns, `case`,
functions, the pipe, and a library under the names that Elixir has, such as `Enum.sum/1`. It is
not run by Elixir. Ampule compiles the text itself and runs it in an interpreter of its own, which
counts every step.

A script reads values of the application with `@name`. They are the context of its run:

```elixir
Ampule.eval(~S|"#{@customer} pays #{round(@total * 1.21)}"|,
  context: %{customer: "ada", total: 1000}
)
```

<!-- result -->
```text
{:ok, "ada pays 1210"}
```

## What a script cannot do

A script has no way to reach your application, the file system or the Erlang VM. What is not part
of the language does not compile, and the author of the script is told why:

```elixir
{:error, [diagnostic]} = Ampule.eval(~S|File.read!("/etc/passwd")|)
Ampule.Diagnostic.format(diagnostic)
```

<!-- output -->
```text
** (compile error) module File is not available
    script:1:6
      |
    1 | File.read!("/etc/passwd")
      |      ^
```

A script that never ends is stopped when it has used up its steps. Nothing has to be killed for
that, and the error says where the script was. `Ampule.eval/2` has nobody to hand an unfinished
run to, so there it is an error. `Ampule.run/2`, which comes next, gives the run back paused, and
the host decides whether it gets more steps.

```elixir
source = """
def count(n), do: count(n + 1)

count(0)
"""

{:error, error} = Ampule.eval(source)
Ampule.Report.format(error.report)
```

<!-- output -->
```text
** (script error) the script used up the 1000000 steps of its run
    script:1:25: in count/1
    called from the main flow, script:3
    variables there: n = 249999
```

## A dialect

The bare language can compute and nothing more. What a script can do in your application is
said by a dialect: a module that declares the functions, the questions and the values that
scripts get.

```elixir
defmodule MyShop.Rules do
  use Ampule.Dialect

  context total: 0..1_000_000, customer: text(max: 64)

  @doc "The amount with tax, in cents."
  defcommand with_tax(amount :: 0..1_000_000, rate :: 0..100) :: integer do
    amount + div(amount * rate, 100)
  end

  @doc "Asks a manager whether a discount of that many percent is fine."
  defeffect approve(percent :: 1..100) :: boolean
end
```

- `context` names the values that a script reads with `@total` and `@customer`, with their types.
- `defcommand` is a function of your application that a script can call. It runs at once.
- `defeffect` is something that your application does for a script while the script waits. It
  has no code in the dialect: the run stops and hands your application a request.

A script author writes rules in that dialect:

<!-- script: dialect: MyShop.Rules, compile: true -->
```elixir
discount = if @total > 50_000, do: 10, else: 0

total =
  if discount > 0 and approve(discount) do
    @total - div(@total * discount, 100)
  else
    @total
  end

"#{@customer} pays #{with_tax(total, 21)}"
```

Your application compiles the text once, and runs the program as often as it likes:

```elixir
source = ~S"""
discount = if @total > 50_000, do: 10, else: 0

total =
  if discount > 0 and approve(discount) do
    @total - div(@total * discount, 100)
  else
    @total
  end

"#{@customer} pays #{with_tax(total, 21)}"
"""

{:ok, program} = Ampule.compile(source, MyShop.Rules, file: "rules.amp")

Ampule.run(program, context: %{total: 20_000, customer: "bob"})
```

<!-- result -->
```text
{:done, "bob pays 24200", #Ampule.Run<done, 27 steps>}
```

For a small order the script is done at once. For a large one it asks for approval, and the run
comes back waiting, with the request:

```elixir
{:waiting, request, run} = Ampule.run(program, context: %{total: 80_000, customer: "ada"})
{request.effect, request.args}
```

<!-- result -->
```text
{:approve, [10]}
```

A run is a value. Your application keeps it for as long as the answer takes, and then hands the
answer to `Ampule.resume/3`:

```elixir
{:done, text, _run} = Ampule.resume(run, true)
text
```

<!-- result -->
```text
"ada pays 87120"
```

The answer is checked against the type that the dialect declares, as the arguments of a command
are. A script is never handed something that the dialect did not promise, and your code is never
handed something that a signature does not allow.

## When the script is wrong

The author of a script is somebody else, so what Ampule says about a mistake is written for a
reader who has never seen your code. A name that does not exist:

```elixir
{:error, [diagnostic]} = Ampule.compile("aprove(10)", MyShop.Rules, file: "rules.amp")
Ampule.Diagnostic.format(diagnostic)
```

<!-- output -->
```text
** (compile error) undefined function aprove/1, did you mean approve/1?
    rules.amp:1:1
      |
    1 | aprove(10)
      | ^
```

A mistake that shows only when the script runs:

```elixir
{:ok, wrong} = Ampule.compile(~S|"total: " <> @total|, MyShop.Rules, file: "rules.amp")
{:error, error, _run} = Ampule.run(wrong, context: %{total: 100, customer: "ada"})
Ampule.Report.format(error.report)
```

<!-- output -->
```text
** (script error) <> joins two pieces of text, but this is "total: " and 100
    rules.amp:1:11: in the main flow
```

## Storing a run

A run that waits can be written out as a binary and read back later, in another process or on
another machine, by an application that has the same program:

```elixir
{:waiting, _request, run} = Ampule.run(program, context: %{total: 80_000, customer: "ada"})
{:ok, snapshot} = Ampule.dump(run)

# Days later:
{:ok, run} = Ampule.load(snapshot, program)
{:done, text, _run} = Ampule.resume(run, false)
{byte_size(snapshot), text}
```

<!-- result -->
```text
{202, "ada pays 96800"}
```

## Where to go from here

- [Writing a dialect](writing-a-dialect.md): commands, effects, types, structs of your
  application, entries and events.
- [The language](the-language.md): what a script author can write, and the
  [summary](language-summary.cheatmd) on one page.
- [Hosting runs](hosting-runs.md): effects, savepoints, events and `Ampule.Runner`, the process
  that owns a run in production.
- [Limits and safety](limits-and-safety.md): what is promised about a script that is hostile,
  and what stays your part.
- [Debugging scripts](debugging-scripts.md): diagnostics, reports and stepping.
