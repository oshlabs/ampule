# Hosting runs

Your application is the host of its scripts. It compiles them, starts runs, answers what they ask
for, and keeps them while they wait. This page shows how: first with the functions of `Ampule`,
which are all that a test or a small application needs, and then with `Ampule.Runner`, the
process that owns a run in production.

The examples use a small dialect for the documents of a print shop:

```elixir
defmodule MyPrint.Flow do
  use Ampule.Dialect

  context document: text(max: 100)

  @doc "Checks a document with the preflight tool, and gives the problems that it found."
  defeffect preflight(document :: text(max: 100)) :: [text(max: 200)]

  @doc "Asks a group of people to review a document. That can take days."
  defeffect review(document :: text(max: 100), group :: text(max: 64)) ::
              {:approved, text} | {:rejected, text},
            savepoint: true

  @doc "Sends a message to somebody."
  defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 2

  @doc "A review took too long."
  defevent deadline()
end

source = ~S"""
problems = preflight(@document)

if problems != [] do
  notify("prepress", "#{@document}: #{Enum.join(problems, ", ")}")
end

case review(@document, "editors") do
  {:approved, by} -> "approved by #{by}"
  {:rejected, why} -> "rejected: #{why}"
end

on :deadline do
  notify("editors", "#{@document} was not reviewed in time")
  "expired"
end
"""

{:ok, program} = Ampule.compile(source, MyPrint.Flow, file: "flow.amp")
context = %{document: "flyer.pdf"}
```

## A run is a value

`Ampule.run/2` starts a run and works on it until the script needs the host. What comes back is
an outcome, with the run as a value that your application holds:

| Outcome | The run | What the host does |
|---|---|---|
| `{:done, value, run}` | has ended with this result | uses the value |
| `{:waiting, request, run}` | asked for an effect | performs it, and calls `Ampule.resume/3` with the answer |
| `{:paused, why, run}` | can go on, and has used up a budget | calls `Ampule.continue/2`, after `Ampule.grant/2` where it wants to give more |
| `{:error, error, run}` | has ended with an error | reports `error` |

```elixir
{:waiting, request, run} = Ampule.run(program, context: context)
request
```

<!-- result -->
```text
%Ampule.Request{id: 1, effect: :preflight, args: ["flyer.pdf"], savepoint: false}
```

The request has the name of the effect, the arguments, which were checked against the types of
the dialect, and a number: 1 for the first request of a run, 2 for the second, and so on. The
host performs the effect and answers:

```elixir
{:waiting, request, run} = Ampule.resume(run, ["the fonts are not embedded"])
{request.id, request.effect, request.args}
```

<!-- result -->
```text
{2, :notify, ["prepress", "flyer.pdf: the fonts are not embedded"]}
```

The functions start no process, send no message and read no clock. Where the run is kept
between two calls, and for how long, is up to you.

An answer is checked as well. One that the dialect does not promise ends the run, and the error
tells you, the host developer, what was wrong with it:

```elixir
{:error, error, _run} = Ampule.resume(run, :sent)
error.message
```

<!-- result -->
```text
"the host answered notify/2 with a value that is not what the dialect declares"
```

The context is checked in the same way when a run starts. A value of the wrong type ends the
run before its first step:

```elixir
{:error, error, _run} = Ampule.run(program, context: %{document: 7})
{error.reason, error.message}
```

<!-- result -->
```text
{:bad_context,
 "the run cannot start: @document must be a text of at most 100 bytes, and the host gave 7"}
```

A key that is missing from the context, and one that the dialect does not declare, is a mistake
in the code of the host and not in a value. It raises `ArgumentError`, and so does every call
that makes no sense: an answer for a run that does not wait, an event that the dialect does not
have.

For a test, a notebook and a simple host, `Ampule.drive/3` is the loop that answers every request
with a function, until the script has ended or the function says `:park`. Like the other
functions it takes `steps:`, the most steps that each answer may take.

```elixir
answers = fn
  %Ampule.Request{effect: :preflight} -> {:reply, []}
  %Ampule.Request{effect: :notify} -> {:reply, :ok}
  %Ampule.Request{effect: :review} -> :park
end

{:waiting, request, run} = program |> Ampule.run(context: context) |> Ampule.drive(answers)
{request.id, request.effect, request.savepoint}
```

<!-- result -->
```text
{2, :review, true}
```

## Slices and budgets

A script cannot keep a scheduler of the VM busy. With `steps:` a call works for about that many
steps and then comes back, and the host goes on with the run when it likes:

```elixir
{:paused, :slice, paused} = Ampule.run(program, context: context, steps: 3)
{:waiting, request, _run} = Ampule.continue(paused)
request.effect
```

<!-- result -->
```text
:preflight
```

Apart from the steps of one call, a run has steps for its whole life, the limit `run_steps`, and
each effect can have a quota. A run that has used one of them up is not over. It comes back
paused, with all of its state, and the host decides: it grants more, or it gives the run up.
A grant adds to what the run has: `steps: n` to the steps of its life, and `quota: [name: n]` to
the requests of an effect. It has an end: the steps of a run and a quota are
1,000,000,000,000,000 at the most, and `Ampule.grant/2` raises for a run that cannot be given
more, which ends a runner. A host that grants at every pause counts what it has given, and
gives the run up at a number of its own.

```elixir
endless = "def count(n), do: count(n + 1)\ncount(0)"
{:ok, counting} = Ampule.compile(endless, MyPrint.Flow, limits: [run_steps: 1_000])

{:paused, :budget, run} = Ampule.run(counting, context: context)
{:paused, :budget, run} = run |> Ampule.grant(steps: 500) |> Ampule.continue()
{run.steps, run.limits.run_steps}
```

<!-- result -->
```text
{1500, 1500}
```

A quota works in the same way:

```elixir
{:ok, chatty} =
  Ampule.compile(~S|Enum.each(1..3, fn n -> notify("ops", "message #{n}") end)|, MyPrint.Flow)

{:paused, why, run} = chatty |> Ampule.run(context: context) |> Ampule.drive(answers)
why
```

<!-- result -->
```text
{:quota, :notify}
```

```elixir
{:done, value, _run} =
  run |> Ampule.grant(quota: [notify: 1]) |> Ampule.continue() |> Ampule.drive(answers)

value
```

<!-- result -->
```text
:ok
```

## Savepoints

A run that waits can be written out, and read back in another process, after a restart or on
another machine. The dialect says at which effects that is worth doing, with `savepoint: true`:
at the ones that take long, and at the ones that must not happen twice.

With the functions of this section that mark is all there is: the request says
`savepoint: true`, and it is your code that calls `Ampule.dump/2` then. A run can be written out
at any wait, and while it is paused. A runner, further down, writes a run out by itself.

```elixir
{:waiting, %Ampule.Request{savepoint: true}, run} =
  program |> Ampule.run(context: context) |> Ampule.drive(answers)

key = "a secret of the host"
{:ok, snapshot} = Ampule.dump(run, sign: key)
byte_size(snapshot)
```

<!-- result -->
```text
274
```

The snapshot holds the state of the run and the hash of its program, and not the program. With
`sign:` it is signed. `Ampule.load/3` is given the same key with `verify:`, and then refuses a
snapshot that somebody changed where it was kept, and one that was never signed. Without
`verify:` it does not look at the signature.

```elixir
{:ok, loaded} = Ampule.load(snapshot, program, verify: key)
changed = binary_part(snapshot, 0, byte_size(snapshot) - 1) <> "!"

{loaded.request.effect, Ampule.load(changed, program, verify: key)}
```

<!-- result -->
```text
{:review, {:error, :bad_signature}}
```

A loaded run waits for the same request, with the same number, in `run.request`. That is the
rule to build on:

- **The run is stored before the host performs the effect.** After a failure the host loads
  the snapshot, performs the effect and answers.
- **Effects since the last savepoint are asked for again,** with the same numbers. So each
  effect is performed at least once. The host remembers the run and `request.id` where an effect
  must not be performed twice, or declares that effect as a savepoint.
- **A snapshot is checked when it is loaded,** all of it, and refused with a reason when it is
  damaged, when it belongs to another program, or when the dialect no longer has what the run
  uses. Nothing in a snapshot makes `Ampule.load/3` raise.
- **A snapshot that was not signed gets the limits of the dialect.** A run keeps its limits in
  its snapshot, and so could anybody who wrote one. Without `verify:`, the limits on the sizes
  of values are those of the dialect at the most. A run that you started with larger ones is
  loaded with the same `limits:`, which `Ampule.load/3` and a runner both take, or is signed.

## Events

An event is something that the host tells a run while it waits: the caller hung up, a deadline
has passed. `Ampule.signal/4` gives the run the event. The wait is dropped, and the handler of
the script for that event takes the run over:

```elixir
{:waiting, request, run} = Ampule.signal(loaded, :deadline)
{:done, value, _run} = Ampule.resume(run, :ok)
{request.args, value}
```

<!-- result -->
```text
{["editors", "flyer.pdf was not reviewed in time"], "expired"}
```

An event that is declared with a value, as `defevent hangup(cause :: :caller_left | :network)`
is, takes the value as the third argument: `Ampule.signal(run, :hangup, :caller_left)`. An event
has one value at the most, so several go into a tuple or a map. The value is checked like an
answer, and one of the wrong type ends the run with the reason `:bad_event`. A script that has no
handler for an event ends, with `nil` as its result.

An event is taken only while a run waits. What happens with one that comes while the script is
computing is the business of the owner of the run, and the runner below holds it until the next
wait.

## The runner

In production a run needs an owner while it is active: somebody who asks the application for
the effects, who holds events until the run can take them, and who ends a run that takes too
much memory or does not come back. `Ampule.Runner` is that owner. Your module says what the
effects do:

```elixir
defmodule MyPrint.Runs do
  use Ampule.Runner

  @impl true
  def handle_effect(%Ampule.Request{effect: :preflight}, state) do
    {:reply, [], state}
  end

  def handle_effect(%Ampule.Request{effect: :notify, args: [to, message]}, state) do
    send(state.owner, {:mail, to, message})
    {:reply, :ok, state}
  end

  def handle_effect(%Ampule.Request{effect: :review} = request, state) do
    # Somebody will answer later, with Ampule.Runner.reply/3 and the number of the request.
    send(state.owner, {:review_wanted, self(), request.id})
    {:wait, state}
  end

  @impl true
  def handle_savepoint(snapshot, state) do
    send(state.owner, {:store, snapshot})
    {:ok, state}
  end

  @impl true
  def handle_outcome(outcome, state) do
    send(state.owner, {:finished, outcome})
    {:stop, state}
  end
end
```

The callbacks run in the runner. The script runs in a second process, the worker, which has a
limit on its memory. An effect is answered at once with `{:reply, answer, state}`, or later, from
any process, with `Ampule.Runner.reply/3`:

```elixir
{:ok, runner} =
  Ampule.Runner.start_link(MyPrint.Runs, %{owner: self()}, program: program, context: context)

snapshot =
  receive do
    {:store, snapshot} -> snapshot
  end

id =
  receive do
    {:review_wanted, ^runner, id} -> id
  end

:ok = Ampule.Runner.reply(runner, id, {:approved, "bob"})

receive do
  {:finished, outcome} -> outcome
end
```

<!-- result -->
```text
{:done, "approved by bob"}
```

The run was handed to `handle_savepoint/2` before the review was asked for. Days later, a new
runner takes the run up from the snapshot. It asks for the review again, with the same number,
and an event reaches it with `Ampule.Runner.signal/3`:

```elixir
{:ok, runner} =
  Ampule.Runner.start_link(MyPrint.Runs, %{owner: self()}, program: program, snapshot: snapshot)

^id =
  receive do
    {:review_wanted, ^runner, id} -> id
  end

:ok = Ampule.Runner.signal(runner, :deadline)

mail =
  receive do
    {:mail, to, message} -> {to, message}
  end

outcome =
  receive do
    {:finished, outcome} -> outcome
  end

{mail, outcome}
```

<!-- result -->
```text
{{"editors", "flyer.pdf was not reviewed in time"}, {:done, "expired"}}
```

### Parking

A run that was stored needs no process while it waits. `handle_effect/2` can end its runner with
`{:park, state}`. The run is then as it was stored last, so that is an answer for an effect that
is a savepoint. `Ampule.Runner.park/2` parks a run from outside, for a node that is taken down.
It writes the run out where it waits, and gives the snapshot, which `handle_savepoint/2` is
handed as well:

```elixir
{:ok, runner} =
  Ampule.Runner.start_link(MyPrint.Runs, %{owner: self()}, program: program, context: context)

receive do
  {:review_wanted, ^runner, _id} -> :ok
end

{:ok, parked} = Ampule.Runner.park(runner)
{parked == snapshot, Ampule.Runner.park(runner)}
```

<!-- result -->
```text
{true, {:error, :not_running}}
```

### The callbacks and the options

| Callback | Is called | Answers |
|---|---|---|
| `init/1` | when the runner starts, with the second argument of `start_link/3`. A module that leaves it out has that argument as its state. | `{:ok, state}`, or `{:stop, reason}` |
| `handle_effect/2` | when the script asks for an effect | `{:reply, answer, state}`, or `{:wait, state}` for an answer that comes later with `reply/3`, or `{:park, state}` |
| `handle_savepoint/2` | with the run as a binary, before an effect that is a savepoint is asked for, and when the run is parked. A module that leaves it out has runs that are not written out at their savepoints. | `{:ok, state}`, or `{:stop, reason, state}` |
| `handle_failed/2` | with a run that ended with an error, as a binary to look into with `Ampule.details/2`, before `handle_outcome/2`. A module can leave it out. | `{:ok, state}` |
| `handle_paused/2` | with a run that has used up a budget, in the same way. That one can go on. A module can leave it out. | `{:ok, state}` |
| `handle_outcome/2` | when the run has ended, with `{:done, value}` or `{:error, error}`, and when it is paused, with `{:paused, :budget}` or `{:paused, {:quota, effect}}` | `{:stop, state}`, or for a paused run `{:grant, [steps: 100_000], state}`, with what `Ampule.grant/2` takes |
| `handle_info/2` | with a message that the runner does not know, such as a timer of your own. A module can leave it out. | `{:noreply, state}`, `{:reply, request_id, answer, state}`, or `{:signal, event, value, state}` |

`start_link/3` and `start/3` take the module, the argument for `init/1`, and these options:

| Option | What it is |
|---|---|
| `program:` | The program. It is the one option that must be there. |
| `context:`, `entry:`, `limits:` | For a new run, as `Ampule.run/2` takes them. |
| `snapshot:` | A stored run to take up, in place of the three before. |
| `sign:` | A key. The runner signs the snapshots that it makes. |
| `verify:` | The key that the snapshot of `snapshot:` must be signed with. Without it, that is the key of `sign:`. |
| `memory:` | The most memory that the worker may take, in bytes. 64 MB unless it says otherwise. |
| `watchdog:` | How long the worker may work without a report, in milliseconds. 2,000 unless it says otherwise. |
| `max_events:` | How many events the runner holds for a run that is working. 32 unless it says otherwise. |
| `metadata:` | A map that goes into every telemetry event of the runner. |
| `name:` and the like | As `GenServer.start_link/3` takes them. |

### Under a supervisor

`use Ampule.Runner` makes the module a child that a supervisor can start, with
`restart: :temporary`: a run that failed is not started again by itself, because it would do the
same again. A module that is started that way has a `start_link/1`:

<!-- not run -->
```elixir
def start_link(%{program: program, document: document} = flow) do
  Ampule.Runner.start_link(__MODULE__, flow, program: program, context: %{document: document})
end
```

<!-- not run -->
```elixir
children = [
  {DynamicSupervisor, name: MyPrint.RunSupervisor}
]

DynamicSupervisor.start_child(MyPrint.RunSupervisor, {MyPrint.Runs, flow})
```

### What a runner ends

The worker of a runner has a limit on its memory, 64 MB unless the option `:memory` says
otherwise, and has to report to its runner within two seconds, the option `:watchdog`. A script
is counted by its steps and reports in time whatever it does. What these two catch is the code
around a script: a command of the dialect that takes more memory than it should, or one that does
not return. The run then ends with an error, and nothing else in the application is touched.
One more run ends with `:out_of_memory`, as soon as its runner has started: that of a program
which is larger than its worker may be, where the storage that the runners share has no room
for it.

```elixir
defmodule MyPrint.Stuck do
  use Ampule.Dialect

  @doc "A command with a mistake in it: it never returns."
  defcommand pages(document :: text(max: 100)) :: integer do
    Process.sleep(:infinity)
    byte_size(document)
  end
end

{:ok, stuck} = Ampule.compile(~S|pages("flyer.pdf") + 1|, MyPrint.Stuck, file: "flow.amp")
{:ok, _runner} = Ampule.Runner.start_link(MyPrint.Runs, %{owner: self()}, program: stuck, watchdog: 100)

receive do
  {:finished, {:error, error}} -> Ampule.Report.format(error.report)
end
```

<!-- output -->
```text
** (script error) the run did not report for 100 ms, as with a command that does not return, and was ended
```

### Telemetry

A runner reports what it does with `:telemetry`: the start and the end of a run, each effect with
the time that it took, each savepoint with its size, each run that was kept when it failed or paused, and each event with
the time that it was held. The table of the events is in `Ampule.Runner`.

<!-- not run -->
```elixir
:telemetry.attach(
  "log-runs",
  [:ampule, :runner, :stop],
  fn _event, %{duration: duration, steps: steps}, %{outcome: outcome}, _config ->
    Logger.info("a run ended: #{outcome}, #{steps} steps, #{duration} native time units")
  end,
  nil
)
```

## Programs

Compiling a script takes far longer than starting a run of it, so a host compiles a script once
and keeps the program. A program is plain data that any number of runs use at the same time. It
can be stored as well, with `Ampule.Program.dump/1`, and is checked when it is loaded:

```elixir
stored = Ampule.Program.dump(program)
{:ok, loaded} = Ampule.Program.load(stored, MyPrint.Flow)
{byte_size(stored), loaded.hash == program.hash}
```

<!-- result -->
```text
{1332, true}
```

The hash of a program says what the program does. It stays the same when a script is formatted
again or gets another comment, and changes with every change of its meaning. A snapshot names
the program of its run by that hash, so a host that keeps its programs under their hashes can
load any run, whatever script was edited in the meantime: a run always goes on with the program
that it was started with.

A stored program belongs to the version of Ampule that made it. It brings the code of the
functions of the library that its script calls, and `Ampule.Program.load/3` refuses it with
`:library` when that is not the code which this version of Ampule compiles for them. Nothing is
promised here before version 1.0: keep the texts of your scripts, and let the runs that wait
come to their end before you upgrade Ampule, because a script that is compiled again can have
another hash.

```elixir
programs = %{program.hash => program}
{:ok, run} = Ampule.load(snapshot, &Map.get(programs, &1))
run.request.effect
```

<!-- result -->
```text
:review
```

## Script modules

Functions that many scripts share go into script modules. A module is a text of its own, which
you keep under its name wherever you like, and hand to the compiler through a loader: a function
that is given a name and gives the text, with the name of the file that reports show for it.

```elixir
modules = %{
  "Queues" => ~S"""
  defmodule Queues do
    import Names

    def queue(document) do
      case kind(document) do
        "pdf" -> "press"
        _ -> "prepress"
      end
    end
  end
  """,
  "Names" => ~S"""
  defmodule Names do
    def kind(document) do
      [_name, kind] = String.split(document, ".")
      String.downcase(kind)
    end
  end
  """
}

loader = fn name ->
  with {:ok, text} <- Map.fetch(modules, name),
       do: {:ok, text, file: String.downcase(name) <> ".amp"}
end

source = ~S"""
import Queues

"to " <> queue(@document)
"""

{:ok, sorting} = Ampule.compile(source, MyPrint.Flow, loader: loader, file: "sorting.amp")
{:done, value, _run} = Ampule.run(sorting, context: %{document: "flyer.PDF"})
{value, Enum.map(sorting.modules, & &1.name)}
```

<!-- result -->
```text
{"to press", ["Queues", "Names"]}
```

Everything is fetched when the script is compiled, and the program is the script and its modules
as they were then. A module that is edited afterwards gives another program the next time the
script is compiled, and a run that waits finishes on the program that it was started with. The
loader is asked for a name and nothing else, so who may use which module is decided there: treat
the name as a key to look up, and never as a path.

An error inside a module says where it is, and who called:

```elixir
{:error, error, _run} = Ampule.run(sorting, context: %{document: "flyer"})
Ampule.Report.format(error.report, loader: loader)
```

<!-- output -->
```text
** (script error) the pattern on the left does not match ["flyer"]
    names.amp:3:19: in Names.kind/1
      |
    3 |     [_name, kind] = String.split(document, ".")
      |                   ^
    called from Queues.queue/1, queues.amp:5
    called from the main flow, sorting.amp:3
    variables there: document = "flyer"
```

## A list for production

- Compile a script when it is saved, show the author the diagnostics, and keep the program.
- Give every run an owner: an `Ampule.Runner` under a supervisor of your application.
- Mark the effects that take long, and those that must not happen twice, with `savepoint: true`,
  and store the snapshot in `handle_savepoint/2` before anything else happens.
- Sign snapshots, with the options `sign:` and `verify:` of a runner, unless nobody else can
  write where they are kept.
- Make each effect safe to ask for twice, with the run and `request.id`.
- Give effects that cost money or reach people a quota.
- Decide what a paused run means for you: grant more in `handle_outcome/2`, or stop it and tell
  the author.
- Watch the telemetry events, the errors `:out_of_memory` and `:stalled` above all: both mean
  that a command of your dialect has a mistake.
