# Limits and safety

Ampule exists to run scripts of people whom your application does not trust. This page says what
it promises about such a script, what the promise rests on, and what stays your part.

Ampule is at version 0.3.0. Nine agents have reviewed it against its threat model, and so has a
model of another maker. No person outside of its project has reviewed it yet. An attack on
version 0.1.0 found a script that ends the VM of a host, and others that take more time and memory
than their limits allow. They are mended in version 0.2.0. Treat the promises below as what the
design and its tests aim at, and put scripts of hostile strangers on a node of their own until
that review has happened.

## Who is trusted

| Who | Writes | Trusted |
|---|---|---|
| The host developer | the application | yes |
| The dialect author | the dialect and its commands, mostly the same person | yes |
| The script author | scripts | no |

A script author may be a customer of your application, an administrator in another company, or
anybody on the internet. Ampule assumes that a script author will try each of these:

| A script author may try to | What stops it |
|---|---|
| call code that the dialect does not offer | The text of a script never becomes code of the BEAM. The compiler knows the names that the dialect declares, and no others. |
| run forever, or do a huge amount of work in one operation | Every step is counted, and every operation is charged for the size of its work. |
| build values that use up the memory | The size of a value is checked before the value is made. A limit on the memory of the process is the second net. |
| fill the table of atoms of the VM | No name of a script becomes an atom. |
| make the interpreter fail, to stop the node or to learn about the host | Every operation checks what it is given and gives an error as a value. Reports of errors are small and hold no value of a script. |
| forge a value of the interpreter, such as a function or a struct | Such values are sealed: nothing in the language can open one or make one. |
| repeat a costly effect very often | Effects have quotas, and a run has steps for its whole life. |

A script author writes scripts and nothing else. Your application writes its stored runs and
programs and reads them back, and a script author cannot change one. *Stored runs and programs*
below says what is checked all the same, and what to do when others can write where you keep
them.

## Time

The interpreter counts its own work in steps. A step is one small operation of a script: a call,
a comparison, an addition. An operation whose work grows with a value costs more steps, by the
size of that value, so that no single step takes long.

| Limit | What it bounds | When it is reached |
|---|---|---|
| `steps:` of one call | how long the calling process is busy | the run pauses, with `:slice` |
| `run_steps` | everything a run ever does, over all its waits | the run pauses, with `:budget` |
| the quota of an effect | how often a run asks for it | the run pauses, with `{:quota, name}` |
| `call_depth` | calls inside calls | the run ends with an error |

**Budgets pause, and caps fail.** A run that has used up its steps or a quota still has all of
its state. The host looks at where it stands and lets it go on, or gives it up. A run that
reaches a cap on a size or a depth has asked for something that cannot be done, and ends.

```elixir
source = """
def count(n), do: count(n + 1)

count(0)
"""

{:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, limits: [run_steps: 10_000])
{:paused, :budget, run} = Ampule.run(program)
Ampule.Report.format(Ampule.where(run))
```

<!-- output -->
```text
paused: the steps of this run are used up
    script:1:25: in count/1
    called from the main flow, script:3
    variables there: n = 2499
```

A loop that calls itself as its last act, as `count` does, takes no memory for its rounds. One
that does not is stopped by its depth:

<!-- script: error: true -->
```elixir
def sum(0), do: 0
def sum(n), do: n + sum(n - 1)

sum(100_000)
```

<!-- output -->
```text
** (script error) calls are nested more than 10000 deep (a function that keeps calling itself?)
    script:2:21: in sum/1
    called from sum/1, script:2 (25 times)
    ... and 9975 more calls
    variables there: n = 90001
```

### Maps with long keys

A look into a map costs a step, with one exception that is worth knowing. The BEAM finds a key
by a hash of it, and keys can be written that all have the same hash: a map of 10,000 of them is
gone through entry by entry on every look. Ampule cannot see whether the keys of a map are of
that kind, so it charges a look by what it would cost if they were. In a map of 64 entries or
more, a key that is a text of more than 8 bytes costs a step for every 16 entries of the map,
and putting a value there costs twice that. Numbers, atoms of the vocabulary and short texts
cannot be made like that, and cost one step in a map of any size. A key has 1,024 bytes at the
most, whatever the size of its map.

For a script this means: fill a large map of names in one go, with `Map.new/1`, `Map.new/2`,
`Enum.group_by/2` or by writing it out, and not with `Map.put/3` in a loop. Made in one go, a
map of 10,000 names costs some 60,000 steps. Filled one by one it costs 6 million. The page of
`Ampule.Library.Map` has the numbers.

A map of your own code is not protected by this. If a command keeps a map whose keys come from
scripts, somebody can give it keys that make every look slow, as in any Elixir program. Give
such a map a bound on its size, or keys that you make yourself.

## Memory

Memory is limited in two layers, and both are needed.

**The first layer refuses before it allocates.** Every operation that can make a large value
knows the size of its result from what it is given, and checks it against the limits before it
makes anything. The script gets an error, and the process goes on:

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

<!-- script: error: true -->
```elixir
Enum.reduce(1..400, 1, fn _round, number -> number * 1_000_000 end)
```

<!-- output -->
```text
** (script error) the result is a whole number of more than 1024 bits
    script:1:52: in a function in the main flow
    called from the main flow, script:1, through Enum.reduce
    variables there:
        _round = 52
        number = 1000000000000000000000000000000000000000000000000000000000000000000000...
```

**The second layer is a limit on the memory of the process** that runs the interpreter. It
catches what the first layer misses, above all a command of the dialect that takes more than it
should. It can only kill, which is why `Ampule.Runner` runs the interpreter in a process of its
own: the run ends with the error `:out_of_memory`, and nothing else is touched. The functions
of `Ampule` set no such limit. An application that calls them directly gives the process that
does so a `max_heap_size`, or accepts that the first layer is all there is.

## The limits

Each limit is a field of `Ampule.Limits`.

| Limit | Default | When it is reached |
|---|---|---|
| `source_bytes` | 262,144 | the script does not compile. It counts a script and its modules together. A stored program is refused when one of its nodes or functions is larger than a script of that size can write it. |
| `run_steps` | 1,000,000 | the run pauses |
| `call_depth` | 10,000 | the run ends with an error |
| `value_bytes` | 1,048,576 | an error, before the text is made |
| `integer_bits` | 1,024 | an error. A dialect can raise it, up to 65,536. Work on a number of more than 1,024 bits then costs steps by the size of the number. |
| `compare_parts` | 300,000 | an error: one comparison walks through that many parts of two values |
| `value_parts` | 100,000 | an error: a value that goes to the host or comes from it, and the state of a run that waits, have that many parts |

A dialect sets the limits of its runs, a compilation can set others for one program, and a run
can be given others again:

<!-- not run -->
```elixir
use Ampule.Dialect, limits: [run_steps: 50_000, value_bytes: 65_536]

Ampule.compile(source, MyApp.Rules, limits: [run_steps: 10_000])
Ampule.run(program, limits: [run_steps: 500_000])
```

A few bounds are fixed, or follow from these. One call of the library makes or copies 65,536
elements at the most with the default limits. Whole numbers that do not fit in 64 bits count by
their bytes where a call makes a list of them out of a range: 6,898 numbers of 1,024 bits. A
list of texts to look for, as `String.split/2`, `String.replace/3` and `String.contains?/2`
take one, has 1,024 bytes together. `inspect/1` shows 16 levels of a value that is nested, and
"..." for what lies deeper. A regular expression is written in 256 bytes.

The limits follow the question of how much one run may cost you. On the machine where this page
was written, the million steps of the default took between 2 and 55 milliseconds in ordinary
scripts, by what a script did with them. A script that is made to be slow gets more out of them:
up to 190 milliseconds with keys that are made for it (see *Maps with long keys* above), and up
to some 500 where it goes through a megabyte of accented letters again and again, with
`String.length/1` for example, while it holds a few megabytes of other values. One such call took
up to some 240 milliseconds, and a run cannot pause inside a call. For memory, the functions of
the library need room for a moment while they work, 28 MB in the largest case that was measured
with the default limits, which is why a runner gives its worker 64 MB.

## What crosses the border

Every value that goes from a script to your code, or from your code to a script, passes one
place, which the design calls the door. It lets plain data through: numbers, text, atoms, lists,
tuples, maps, and the structs that the dialect exposes. It measures what it lets through, so
that neither side is handed more than the limit `value_parts`. It refuses everything else, a
process identifier, a reference, a function, whoever sends it:

```elixir
defmodule MyApp.Lookup do
  use Ampule.Dialect

  @doc "Finds a user."
  defeffect find(name :: text(max: 64)) :: any
end

{:ok, program} = Ampule.compile(~S|find("ada")|, MyApp.Lookup)
{:waiting, _request, run} = Ampule.run(program)
{:error, error, _run} = Ampule.resume(run, %{name: "ada", session: self()})
error.message
```

<!-- result -->
```text
"the answer of the host to find/1 cannot be handed to a script: it holds a process identifier"
```

Atoms pass in one of two forms. A name that your code uses, which is in the vocabulary of the
dialect, is an atom. Any other name is an `Ampule.Symbol`, a small piece of data that holds the
name as a text. So a script can use as many names as it likes, and the table of atoms of the VM,
which is never cleaned up, does not grow by one.

## Regular expressions

The engine for regular expressions of the BEAM goes back in the text when a match fails, and
there are short patterns that keep it busy for years. So a pattern that a script writes is never
handed to that engine. Ampule has a matcher of its own, which never goes back and whose work is
counted in steps like everything else:

<!-- script: enable: [:regex] -->
```elixir
String.duplicate("a", 30) <> "b" =~ ~r/^(a+)+$/
```

<!-- result -->
```text
false
```

The price is that a pattern cannot ask for the same text again and cannot look ahead or behind.
A command of yours that runs a pattern of your own on a text from a script has the opposite
problem, a harmless pattern and a hostile text, and calls the engine through `Ampule.Regex`,
which bounds it.

## Stored runs and programs

Your application writes its snapshots and stored programs, and no script author can change
them where they are kept. Both are checked in full all the same when they are loaded: the form,
every reference inside, the sizes against the limits, the structs against the rules of the
dialect, the hash of the code. What was stored can be damaged, can belong to another program, or
can be from before you changed your dialect. Then it is refused with a reason, and nothing in it
makes the loading function raise.

The check makes sure that what is loaded stays within the dialect and within the limits. It
cannot know whether it is what your application stored. Whoever can write where snapshots are
kept can give a run other values in its variables, more steps, or effects that were never
counted, and can make a run that ends with the error `:internal`. So keep them where only your
application can write. Where others can write as well, sign them with
`Ampule.dump(run, sign: key)` and load them with `Ampule.load(snapshot, program, verify: key)`.
The signature is looked at only when `verify:` is given. A snapshot whose signature was not
checked gets the limits on sizes of the dialect, or those of `limits:`, and not the ones that it
names itself, and it owes no more steps than one step can cost.

Neither a snapshot nor a stored program holds an atom but the few of its own form. Both are
gone through before the VM reads them, and a name that is not one of theirs is refused in the
same words whether the VM has an atom of that name or not. So a refusal does not tell a
stranger which modules your application has loaded, and loading makes no atom.

A stored program cannot be signed. It is held to the dialect like a text, and the code that it
brings for the library must be what this version of Ampule compiles: after an upgrade of
Ampule, compile your scripts again.

## Reports and diagnostics

A report and a diagnostic are text that your application shows: to the script author, and in
its own logs. What they quote from a script, a line of it, the text that it raised, a value, the
name of a variable, has a space in the place of every character that steers a terminal or a
log: the control characters, the separators of lines, and the characters that turn the
direction of text around. So a script cannot clear a terminal with its error, write a line
that passes for one of your application's, or show a name backwards. That holds for the fields
of `Ampule.Report` and `Ampule.Diagnostic` as well as for what their `format` functions give.
It does not make them HTML: escape them where you show them in a page.

## What the promise rests on

**Holds because of how Ampule is built.** No mistake in a function of the library can undo
these.

- A script can call only the commands and the effects of its dialect. Its text is data for an
  interpreter, and is never turned into code of the BEAM.
- No name of a script becomes an atom.
- The count of steps is exact, because the interpreter counts its own work.
- A run is plain data, and can be stored wherever it waits.

**Holds as far as the implementation is right.** This is what the fuzz tests of Ampule are for,
which run with every build.

- Every operation is charged for the size of its work, and no single step takes long.
- Every value is measured before it is made.
- The compiler and the interpreter never fail by raising, whatever the script.
- A snapshot is checked in full when it is loaded.

**Rests on you.**

- Commands are code that is trusted. Every argument of one was chosen by a script author:
  putting it into an SQL statement, a shell command, a file path or a URL needs the care of any
  input from outside.
- A command is quick and gives its parameters ranges. A table or a cache that is keyed by values
  of scripts has a bound, and so has a map (see *Maps with long keys* above).
- Effects have quotas where they cost something, and can be performed twice without harm.
- Snapshots are kept out of the reach of script authors, or are signed.

**Is not covered.**

- **It is one VM.** A command that asks for a single piece of memory which the operating system
  refuses ends the whole VM. Scripts of hostile strangers belong on a node of their own, or in
  a container with limits of its own.
- **Native code that never yields cannot be stopped,** not by the runner and not by anything
  else in the VM.
- **It is not a proof.** Mistakes were found while Ampule was built. Nearly all of them were of
  the kind that stands above under *Holds as far as the implementation is right*: an operation
  that did more work than it charged, something that was made before it was measured, a
  function that raised. The fuzz tests found a few of them in code that was thought to be
  finished. Before version 0.1.0 the code was read function by function, and that found
  eighteen which the random scripts had missed. The worst of them let a script end the VM. All
  of them are mended and have tests, and the longest run of the fuzz tests since then found
  nothing in the library.

  After that, nine reviewers went through the code, each with one part of it to attack, and
  reported 63 findings. Most were of the same kind again: work that no step counted, or memory
  that no limit saw, each with a bound of its own. Three could take much memory or time from a
  host. One was of another kind, and it was not in what the text of a script can do: a stored
  program that somebody had changed could read a hidden field of a struct, and use features
  that its dialect does not have. What was mended has a test, and what was left is in the
  threat model. The reviewers were agents of the same kind as the one that wrote most of the
  code, so this is not the review from outside.

  After version 0.1.0 one more agent attacked the code, with the question whether scripts alone
  can end the VM. They could. A program with one regular expression in thousands of places was
  small in memory and gigabytes large the moment it was copied to another process, and a runner
  made such a copy when it started. A second script ran for an hour on a million steps, because
  one operation cost none. A third kind was found while those were mended: operations that
  follow each other when calls return, with no look at the steps between them. All of them are
  mended in version 0.2.0 and have tests. Version 0.1.0 has the mistakes. The mend for the third had a mistake of
  its own, which a fuzz test found: a run that was given its steps in small calls could end at
  another place than a run that was given them at once.

  After version 0.2.0 a model of another maker reviewed the code. It found no way for the text
  of a script to end the VM or to get out of the sandbox. It found five smaller things, in
  stored programs and in dialects that are written by hand, and version 0.2.1 has the mends.

  After version 0.2.1 one agent attacked the code again, with scripts alone. It could not end the
  VM, get out of the sandbox or pass the memory limit. It found scripts that took up to some 20
  times as long as their steps stand for. Version 0.3.0 charges more for the two slowest kinds,
  and what is left is in the times that this page gives under *The limits* above.

  More of that kind may still be there. A runner ends a worker that takes more memory than it
  may have, or that does not report within two seconds, whatever the reason. What a runner
  cannot stop is in the two points above this one.

  None of the mistakes that were found let the text of a script reach something that its
  dialect does not give it. A trial of the interpreter, from before the library was written,
  had mistakes of that kind: a script could forge a value of the interpreter, and a command
  handed a script a process identifier. Sealed values and the door were designed after them.

  The fuzz tests are part of the product for that reason. The plan asked for a review by
  somebody outside before a first version. Versions 0.1.0, 0.2.0, 0.2.1 and 0.3.0 were made
  without it, by the decision of the owner of the project, and that review is still wanted.

The [threat model](threat-model.md) goes through all of this threat by threat: what a script
author can try, what stops it, which test holds that, and what is left.
