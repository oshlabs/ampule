# Debugging scripts

Two people read what Ampule says about a mistake, and they are not the same person. The author of
a script has never seen your code, and must be told what is wrong in the words of the script.
You, the host developer, need to know what your own code did. This page shows what each of them
gets.

```elixir
defmodule MyShop.Rules do
  use Ampule.Dialect

  context total: 0..1_000_000

  @doc "The amount with tax, in cents."
  defcommand with_tax(amount :: 0..1_000_000, rate :: 0..100) :: integer do
    amount + div(amount * rate, 100)
  end

  @doc "The discount of a customer, in percent."
  defcommand discount(customer :: text(max: 64)) :: 0..100 do
    String.to_integer(customer)
  end

  @doc "Asks a manager whether a discount of that many percent is fine."
  defeffect approve(percent :: 1..100) :: boolean
end
```

## When a script does not compile

`Ampule.compile/3` gives a list of diagnostics for a script that it refuses. A diagnostic has the
message, the place and, where there is one, a hint. `Ampule.Diagnostic.format/1` makes the text
that an author is shown:

```elixir
source = """
total = with_tax(@total, 21)

if total > 10_000 do
  aprove(10)
end
"""

{:error, [diagnostic]} = Ampule.compile(source, MyShop.Rules, file: "rules.amp")
Ampule.Diagnostic.format(diagnostic)
```

<!-- output -->
```text
** (compile error) undefined function aprove/1, did you mean approve/1?
    rules.amp:4:3
      |
    4 |   aprove(10)
      |   ^
```

The text has no line feed at its end, and neither has the text of a report.

The parts are there one by one as well, for an editor that marks the place:

```elixir
{diagnostic.message, diagnostic.file, diagnostic.line, diagnostic.column}
```

<!-- result -->
```text
{"undefined function aprove/1", "rules.amp", 4, 3}
```

The name of the file is what the option `file:` gave. Scripts mostly have no file, so give each
one a name that its author knows it by.

## When a run fails

A run that fails gives `{:error, error, run}`. The error is an `Ampule.Error` with a reason, which
is an atom for your code, a message, and a report. The report says what happened, where, how the
script came there, and what its variables were:

```elixir
source = """
def price(%{amount: amount, rate: rate}) do
  with_tax(amount, rate)
end

order = %{amount: @total, rate: "21"}
price(order)
"""

{:ok, program} = Ampule.compile(source, MyShop.Rules, file: "rules.amp")
{:error, error, _run} = Ampule.run(program, context: %{total: 5_000})
Ampule.Report.format(error.report, source: source)
```

<!-- output -->
```text
** (script error) with_tax/2: rate must be a whole number from 0 to 100, but this is "21"
    rules.amp:2:3: in price/1
      |
    2 |   with_tax(amount, rate)
      |   ^
    called from the main flow, rules.amp:6
    variables there: amount = 5000, rate = "21"
```

With `source:` the text shows the line of the script. The report itself holds no text of the
script, so the host hands it over when it formats one.

```elixir
{error.reason, error.message}
```

<!-- result -->
```text
{:bad_argument, "with_tax/2: rate must be a whole number from 0 to 100, but this is \"21\""}
```

A value in a report is written out by Ampule itself, in a few words: a long text is cut, and a
large list or map shows its first elements. A report is small whatever the script held, and it
is safe to log.

## What only the host developer sees

When a command of your dialect raises, the author of the script reads that the command failed,
and no more: what was raised is about your code, and can hold what is not theirs to see. The
report keeps the rest in a part of its own, which `host: true` shows:

```elixir
{:ok, program} = Ampule.compile(~S|discount("ada")|, MyShop.Rules, file: "rules.amp")
{:error, error, _run} = Ampule.run(program, context: %{total: 5_000})
Ampule.Report.format(error.report)
```

<!-- output -->
```text
** (script error) the command failed inside the host application
    rules.amp:1:1: in the main flow
```

```elixir
error.report |> Ampule.Report.format(host: true) |> String.split("\n") |> Enum.take(3)
```

<!-- result -->
```text
["** (script error) the command failed inside the host application",
 "    rules.amp:1:1: in the main flow",
 "    in the host application: ** (ArgumentError) errors were found at the given arguments: * 1st argument: not a textual representation of an integer"]
```

Under these lines the text has the frames of the stack of your code, up to eight of them. The
report keeps all of this as text, and nothing of what was raised as a term.

The same holds for an answer of the host that the dialect does not promise, for a command that
gives something else than its signature says, and for an event with a wrong value. The author
of the script reads that the host got something wrong, and you read what.

## Where a run stands

`Ampule.where/1` gives the same kind of report for a run that has not failed: one that waits, or
one that is paused. It works on a run that was loaded from a snapshot as well, so the question
"what is this run waiting for, since last week?" has an answer:

```elixir
source = """
def checkout(total) do
  discount = if total > 50_000, do: 10, else: 0
  approved = approve(discount)
  {total, discount, approved}
end

checkout(@total)
"""

{:ok, program} = Ampule.compile(source, MyShop.Rules, file: "rules.amp")
{:waiting, _request, run} = Ampule.run(program, context: %{total: 80_000})
run |> Ampule.where() |> Ampule.Report.format(source: source)
```

<!-- output -->
```text
waiting for the host to answer approve/1
    rules.amp:3:14: in checkout/1
      |
    3 |   approved = approve(discount)
      |              ^
    called from the main flow, rules.amp:7
    variables there: total = 80000, discount = 10
```

A run shows nothing of what it holds when it is inspected, whatever options `inspect/2` is
given, so a run in a log line or in a crash report of your application gives nothing away:

```elixir
inspect(run)
```

<!-- result -->
```text
"#Ampule.Run<waiting, 15 steps>"
```

## Looking into a run

A report is small on purpose: it has the variables of one function, each as a short text. For a
closer look, `Ampule.details/2` gives every function that has not returned, with the values of its
variables as they are. This is the run from above, which waits for a manager:

```elixir
{:ok, details} = Ampule.details(run)
for call <- details.calls, do: {call.in, call.line, Map.new(call.variables, &{&1.name, &1.value})}
```

<!-- result -->
```text
[{"checkout/1", 3, %{"discount" => 10, "total" => 80000}}, {"the main flow", 7, %{}}]
```

`Ampule.Run.Details.format/2` writes it out for a person to read, as you will see below.

### A run that failed

When a run fails, only its report is left, and what the script held is gone. A run that is started
with `keep_failed: true` keeps it. Take a script that works for most customers:

```elixir
source = """
def rate(customer) do
  case customer.kind do
    "shop" -> 10
    "school" -> 20
  end
end

def pay(customers, total) do
  Enum.map(customers, fn customer -> total - rate(customer) end)
end

customers = [%{name: "Ada", kind: "shop"}, %{name: "Grace", kind: "museum"}]
pay(customers, @total)
"""

{:ok, program} = Ampule.compile(source, MyShop.Rules, file: "rules.amp")
{:error, _error, run} = Ampule.run(program, context: %{total: 5_000}, keep_failed: true)
{:ok, details} = Ampule.details(run)
Ampule.Run.Details.format(details, source: source)
```

<!-- output -->
```text
** (script error) no clause of this case matches "museum"
    rules.amp:2:3: in rate/1
      |
    2 |   case customer.kind do
      |   ^
        customer = %{kind: "museum", name: "Grace"}
    called from a function in pay/2, rules.amp:9
        total = 5000
        customer = %{kind: "museum", name: "Grace"}
    called from pay/2, rules.amp:9, through Enum.map
        customers = [%{kind: "shop", name: "Ada"}, %{kind: "museum", name: "Grace"}]
        total = 5000
    called from the main flow, rules.amp:13
        customers = [%{kind: "shop", name: "Ada"}, %{kind: "museum", name: "Grace"}]
    failed on: "museum"
    context: total = 5000
```

Each function has its own variables under it, so you see which customer it was and which list that
one came from. **Failed on** has the values that the operation was given, here the one that no
clause took. They are in `details.failed_on` as values.

A run that failed can be stored like any other, with `Ampule.dump/2`, and looked into later or
somewhere else. It cannot go on:

```elixir
{:ok, snapshot} = Ampule.dump(run)
{:ok, loaded} = Ampule.load(snapshot, program)
{loaded.status, Ampule.details(loaded) == {:ok, details}}
```

<!-- result -->
```text
{:failed, true}
```

> #### What is kept has the values of the script {: .warning}
>
> A report shows a value as a short text. A snapshot and the details have all of it, and the
> fields of your structs that scripts cannot read, with whatever personal data is in them. So
> nothing is kept unless you ask for it. Decide who may read these snapshots, and delete them when
> the mistake is found. `inspect/2` shows no value of either.

A run that holds more than its limit `:value_parts` allows is not kept, and its details are
`{:error, :too_large}`. The report is always there.

### From a snapshot in a file

In the project that has the dialect, a task of Mix shows a stored run in the terminal:

<!-- not run -->
```console
$ mix ampule.details run.snapshot --dialect MyShop.Rules --source rules.amp
```

It prints the text that you saw above. It needs the script as it was when the run was started: a
script that was changed since is another program, and the task says so. `mix help ampule.details`
has its options.

### Runs in production

A run in an `Ampule.Runner` is looked into with two callbacks and a function:

- `handle_failed/2` is given a run that failed, as a snapshot, before `handle_outcome/2` is told of
  the error. Store it with the report, for the author of the script or for yourself.
- `handle_paused/2` is given a run that has used up its budget. Nothing is wrong with it but that it
  did not end, and its details show which loop it was in and how far it had come.
- `Ampule.Runner.snapshot/2` asks for the run at any moment, and the run goes on. That is for the
  question "what is it doing all this time?".

A module without the two callbacks has runs that are not kept. The part "Looking into a run" of
`Ampule.Runner` says when they are called, and what they cost.

## Stepping

A run can be continued for one step at a time, and asked where it stands after each. So a tool
that shows a script line by line is a few lines of code, and Ampule needs no debugger of its
own:

```elixir
defmodule MyShop.Trace do
  @doc "Runs a program step by step. Gives each line that it came to, with the variables there."
  def lines(program, source, context, answer) do
    text = String.split(source, "\n")

    program
    |> Ampule.run(context: context, steps: 1)
    |> walk(answer, [])
    |> Enum.map(fn {line, variables} ->
      code = text |> Enum.at(line - 1) |> String.pad_trailing(48)
      shown = Enum.map_join(variables, ", ", fn {name, value} -> "#{name} = #{value}" end)
      String.trim_trailing("#{line} | #{code}#{shown}")
    end)
  end

  defp walk({:paused, :slice, run}, answer, seen),
    do: walk(Ampule.continue(run, steps: 1), answer, note(seen, Ampule.where(run)))

  defp walk({:waiting, request, run}, answer, seen),
    do: walk(Ampule.resume(run, answer.(request), steps: 1), answer, seen)

  defp walk(_ended, _answer, seen), do: Enum.reverse(seen)

  # A line is noted once for as long as the run stays on it.
  defp note([{line, _before} | _] = seen, %{at: %{line: line}}), do: seen
  defp note(seen, %{at: %{line: line}, variables: variables}), do: [{line, variables} | seen]
  defp note(seen, _report), do: seen
end

program
|> MyShop.Trace.lines(source, %{total: 80_000}, fn _request -> true end)
|> Enum.join("\n")
```

<!-- output -->
```text
12 | customers = [%{name: "Ada", kind: "shop"}, %{name: "Grace", kind: "museum"}]
13 | pay(customers, @total)                          customers = [%{kind: "shop", name: "Ada"}, %{kind: "museum", name: "Grace"}]
9 |   Enum.map(customers, fn customer -> total - rate(customer) end)customers = [%{kind: "shop", name: "Ada"}, %{kind: "museum", name: "Grace"}], total = 80000
2 |   case customer.kind do                         customer = %{kind: "shop", name: "Ada"}
3 |     "shop" -> 10                                customer = %{kind: "shop", name: "Ada"}
9 |   Enum.map(customers, fn customer -> total - rate(customer) end)customers = [%{kind: "shop", name: "Ada"}, %{kind: "museum", name: "Grace"}], total = 80000
2 |   case customer.kind do                         customer = %{kind: "museum", name: "Grace"}
```

The notebook *A dialplan* in the `demo` folder of the repository builds its view of a running
script on this. It also shows a way to look into a run by hand: the functions that have not returned
on one side, and values that open part by part on the other.

## A script module in a report

A place in a script module is shown with the name of the module, and with the name of its file
when the loader gives one, as `{:ok, text, file: "routing.amp"}`. `Ampule.Report.format/2` takes the
loader with `loader:` to show the line of a module, as it takes the text of the script with
`source:`.

## What to tell a script author

- Show the text of `Ampule.Diagnostic.format/1` where the script is edited, when it is saved.
- Show `Ampule.Report.format(error.report, source: source)` for a run that failed. It is written
  for them.
- Keep the part for the host, `host: true`, in your own logs.
- Show the details of a run only to somebody who may see everything that the script was given.
- Use `error.reason` in your code, and never the text of a message.
