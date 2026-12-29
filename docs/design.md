# Ampule: design

Version 1, agreed on 26 December 2026.

Ampule is an Elixir library that lets an application run scripts written by people it does not trust. The application defines a small language for its own domain, called a dialect, on top of a base language that looks like Elixir. Ampule compiles scripts in that dialect and runs them in its own interpreter. A script can then use only what the dialect offers, can use only as much processor time and memory as it is given, and can be stopped wherever it waits, stored, and continued later.

**Status.** The design is agreed, and the library is being built in the milestones of the [plan](plan.md), which says how far the work is. The design is the outcome of a discussion on 25 and 26 December 2026 in which each claim was checked on a throwaway implementation. This document calls it "the trial". The trial is not in the repository. The plan rebuilds its experiments as tests.

**How to read this document.**

- Sections 1 to 4 give the picture: what Ampule is, the words used, who is trusted, and one example from start to end.
- Sections 5 to 10 are the reference: the language, dialects, compiling, running, limits and safety, errors and debugging.
- Section 11 lists the public modules and types. Section 12 covers documentation, the demo and testing.
- Section 13 lists the choices that were made while writing this document. They were not part of the discussion and were accepted afterwards, as written. In the text they are marked **(P1)**, **(P2)** and so on. Everything else was agreed in the discussion, or is a detail that fills in a point that was agreed. The section ends with the choices that were made while the library was built. Those are marked **(B1)**, **(B2)** and so on.
- A line that starts with **Measured** reports what the trial showed. A line that starts with **Not in the trial** marks a part that is designed and has not been tried.

**Contents**

- [1. What Ampule is](#1-what-ampule-is)
- [2. Words used](#2-words-used)
- [3. Roles and trust](#3-roles-and-trust)
- [4. One example from start to end](#4-one-example-from-start-to-end)
- [5. The language](#5-the-language)
- [6. Dialects](#6-dialects)
- [7. Compiling](#7-compiling)
- [8. Running](#8-running)
- [9. Limits and safety](#9-limits-and-safety)
- [10. Errors and debugging](#10-errors-and-debugging)
- [11. The public interface](#11-the-public-interface)
- [12. Documentation, demo and testing](#12-documentation-demo-and-testing)
- [13. Choices made while writing this document](#13-choices-made-while-writing-this-document)
- [14. Later](#14-later)
- [Appendix A. The trial](#appendix-a-the-trial)

## 1. What Ampule is

An application that depends on Ampule gets four things.

1. **A base language that looks like Elixir.** Scripts are parsed by Elixir's own parser, so the syntax is Elixir's and Elixir's editor support applies. What a script means is decided by Ampule's compiler and interpreter. Script text is never compiled to BEAM code and never reaches Elixir's evaluator.
2. **Dialects.** A dialect is an ordinary Elixir module in which the application declares what a script can say: the commands it can call, the effects it can ask for, the events it can react to, the structs and atoms it shares with the application, and which parts of the base language are switched on. A telephony application declares `ring`, `bridge` and `on :hangup`. A document application declares `preflight`, `review` and `route`.
3. **Limits that hold.** The interpreter counts its own steps, so the processor time of a script is bounded exactly and repeatably. A script that has used up its steps is paused with its state intact, not killed. Memory is bounded by checks in front of every operation that can make a large value, and the memory limit of the BEAM process stands behind those checks.
4. **Runs that can be stored.** Everything a running script still has to do is ordinary data. Wherever a script waits for the application, its state can be written to a database or a file, typically as a few hundred bytes, and continued later: in another process, on another node, or after a crash.

Two more requirements carry the same weight as these four. A script author who makes a mistake gets a message that is at least as helpful as what Elixir prints for the same mistake in Elixir code. And the library is documented from its module docs, function docs and doctests, with specs and typed structs throughout.

Ampule is written in Elixir alone. It has no native code of its own, neither NIFs nor ports, and nothing in a script can reach native code except through a command that the dialect author wrote. Where Ampule needs a hash or a signature, it uses the `crypto` application that comes with Erlang/OTP.

Ampule is deliberately not these things:

- **It is not fast at computing.** A step takes 26 to 74 ns in the trial, which is roughly a hundred times slower than compiled Elixir. Heavy work belongs in the application's commands, and a script decides what happens when.
- **It is not a general-purpose Elixir.** Scripts have no processes, no macros, no protocols and no `try`.
- **It is not a defence against the dialect author.** Commands are ordinary Elixir code and are trusted.
- **It is not isolation at the level of the operating system.** Scripts from hostile strangers should run on a separate node or in a container with limits of its own. Section 9 says exactly where the line is.

The design was shaped by two example domains, and the demo covers both: a telephony dialplan in the spirit of a Kamailio configuration or a FreeSWITCH dialplan, and a document process in which PDF files are checked, changed by tools, sent to a person for review and routed onward.

## 2. Words used

| Word | Meaning |
|---|---|
| Host | The application that uses Ampule. It stores scripts, starts runs and performs effects. |
| Dialect | An Elixir module of the host that declares what scripts can say. Written by the dialect author. |
| Script | Text in a dialect, written by a script author. |
| Script module | A named set of functions written in the script language, kept by the host, which scripts can import. |
| Program | A compiled script together with the script modules it uses. It is immutable data with a hash. |
| Run | One execution of a program. The whole state of a run is one value. |
| Command | A function of the host that a script can call. It computes a result from its arguments and runs inside the interpreter. |
| Effect | Something the host does for a script: input and output, anything that takes time, anything that changes the world. The script waits for the answer. |
| Wait | The condition of a run that has asked for an effect and has no answer yet. |
| Paused | Said of a run that has used up steps or a quota. It can go on, at once or after its budget is raised. |
| Parked | Said of a run that waits for longer, with its state stored and no process holding it. |
| Savepoint | A wait at which the run is stored. |
| Snapshot | A run in stored form: a binary. |
| Details | What a run holds where it stands, or held where it failed, as data to look at: every call that has not returned, with its variables and their values (section 10.9). |
| Event | Something the host tells a waiting run, such as a hangup or a deadline. |
| Step | The unit in which the interpreter counts work. |
| The door | The one check that every value passes when it goes into a script or comes out of one. |
| Vocabulary | The atoms that a dialect and its host code use. |
| Script atom | An atom in a script that is not in the vocabulary. It is plain data and never enters the atom table of the VM. |

## 3. Roles and trust

Three kinds of people write code that Ampule runs.

- **The host developer** writes the application. Trusted.
- **The dialect author** writes the dialect module and its commands. Trusted, and usually the same person as the host developer.
- **The script author** writes scripts. Not trusted. A script author may be a customer of the application, an administrator in another company, or anybody on the internet.

The threat model follows from that split: the dialect author is trusted, the script author is not. Ampule assumes that a script author will try each of the following, and section 9 explains what stops it.

| A script author may try to | What stops it |
|---|---|
| call code that the dialect does not offer | Script text never becomes BEAM code. The compiler knows only the names the dialect declares. |
| loop forever, or do a huge amount of work in one operation | Every step is counted, and every operation is charged for the size of its work. |
| build values that exhaust memory | Sizes are checked before a value is built. The process memory limit is the backstop. |
| fill the atom table of the VM | No name in a script becomes an atom. |
| make the interpreter crash, to stop the node or to learn about the host | Every operation checks what it is given and returns an error value. Error reports are bounded in size and hold no script value. |
| forge a value of the interpreter, such as a function or a struct | Such values are sealed: no script operation can open or build one. |
| repeat a costly effect very often | Effects have quotas, and a run has a budget for its whole life. |

A script author writes scripts and nothing else. The host writes its snapshots and stored programs and reads them back, and no script author can hand one in or change one where it is kept. A snapshot is still checked in full when it is loaded (section 8.6): what was stored can be damaged, can belong to another program, or can be from before a change of the dialect. A host that shares its store with others signs what it stores.

The dialect author is trusted but can make honest mistakes. Ampule catches the ones it can see: a whole-number parameter without a range, a command that returns something that is not plain data, a command that raises, a command that never returns. It cannot see what a command does with a value that a script chose. A command that puts script text into an SQL statement, a shell command or a file path is as dangerous as it would be anywhere else.

## 4. One example from start to end

The names in this section are the proposed public interface. Section 11 lists it in full.

### 4.1 A dialect

```elixir
defmodule MyPBX.Dialplan do
  use Ampule.Dialect

  context caller: text, destination: text

  entry route(name :: text)

  expose SIP.URI, build: true, check: &SIP.URI.validate/1

  @doc "The caller hung up."
  defevent hangup(cause :: atom)

  @doc "Looks up where a user can be reached."
  defeffect lookup(user :: text(max: 64)) :: SIP.URI.t() | nil

  @doc "Rings a destination and waits for the outcome."
  defeffect ring(uri :: SIP.URI.t(), opts :: [timeout: 1..120] \\ []) :: :answered | :busy | :no_answer

  @doc "Connects the caller to a destination that answered."
  defeffect bridge(uri :: SIP.URI.t()) :: :ok

  @doc "Sends the caller to a voicemail box."
  defeffect voicemail(box :: text(max: 64)) :: :ok

  @doc "Refuses the call."
  defeffect reject(cause :: :busy | :unallocated_number) :: :ok

  @doc "Writes a line to the call log."
  defeffect log(line :: text(max: 500)) :: :ok, quota: 100

  @doc "The national form of a phone number."
  defcommand national(number :: text(max: 32)) :: text do
    MyPBX.Numbers.national(number)
  end
end
```

This module is all the host writes to get a language. `context` names the values a script can read as `@caller` and `@destination`. `entry` says that a script consists of blocks called `route`. `expose` shares a struct of the host with scripts. `defeffect` declares what the host will do for a script, with the types of the arguments and of the answer. `defcommand` is a function of the host that scripts can call.

### 4.2 A script

```elixir
route "internal" do
  case lookup(national(@destination)) do
    nil ->
      reject :unallocated_number

    uri ->
      case ring(uri, timeout: 20) do
        :answered -> bridge(uri)
        _ -> voicemail uri.user
      end
  end
end

on :hangup, cause do
  log "call from #{@caller} ended: #{cause}"
end
```

This is the script author's text. It can call the six effects and the one command, read the two context values, and use the base language. Nothing else exists for it: `File.read!("/etc/passwd")` is a compile error that says `module File is not available`.

### 4.3 Running it

```elixir
{:ok, program} = Ampule.compile(source, MyPBX.Dialplan, file: "dialplan.amp")

{:waiting, %Ampule.Request{effect: :lookup, args: ["0201234567"]}, run} =
  Ampule.run(program,
    entry: {:route, "internal"},
    context: %{caller: "+31611111111", destination: "+31201234567"}
  )

alice = %SIP.URI{user: "alice", host: "example.com"}

{:waiting, %Ampule.Request{effect: :ring, args: [^alice, [timeout: 20]]}, run} =
  Ampule.resume(run, alice)
```

`Ampule.run/2` runs the script until it needs the host. The command `national` ran inside the interpreter. The effect `lookup` did not: the interpreter stopped and returned a request, and the host answered it with `Ampule.resume/3`. The script then stopped again at `ring`. Between two such stops nothing else runs, and each call returns the new state of the run as a value.

### 4.4 Storing a run and continuing it

```elixir
{:ok, snapshot} = Ampule.dump(run)
# The host writes the binary to its database. The process, or the node, may stop now.

{:ok, run} = Ampule.load(snapshot, program)
{:waiting, %Ampule.Request{effect: :bridge}, run} = Ampule.resume(run, :answered)
{:done, :ok, _run} = Ampule.resume(run, :ok)
```

**Measured.** In the trial, a run that waits inside a function with three variables, one of them a `SIP.URI`, was stored as 399 bytes. Another run, parked on a review and stored as 141 bytes, was continued in a second Erlang VM that was started separately, to show that a snapshot holds nothing that belongs to the VM which made it.

**Built.** The library has this as a test. A flow of documents parks at a review. The program and the signed run are written to files, 439 bytes for the run with the document in its context. A second Erlang VM, which is given the files and has compiled and run nothing, loads both and finishes the run. A second test stores a run at each of its stops, more than 150 of them, and loads them all in such a VM.

### 4.5 An event

If the caller hangs up while the phone rings, the host tells the waiting run. The wait is dropped, the rest of the `route` block never runs, and the handler becomes the flow of the script.

```elixir
{:waiting, %Ampule.Request{effect: :log, args: ["call from +31611111111 ended: caller_left"]}, run} =
  Ampule.signal(run, :hangup, :caller_left)
```

**Built.** This section is a test of the library, `test/ampule/dialplan_test.exs`: the dialect of 4.1, the script of 4.2 and the calls of 4.3 to 4.5, as they stand here. The dialect of the test has one line more, an `expose` for `SIP.Params`, because the `SIP.URI` of the tests keeps its parameters in a struct of its own. The run of 4.4, which holds that URI, is stored as 684 bytes, and the run inside the handler as 325. In a second test the call is stored while the phone rings, the caller hangs up in a second Erlang VM, which stores the run inside the handler, and the first VM loads that and finishes it.

### 4.6 When something is wrong

The scripts of the trial differ a little from the one above: they have a main flow, and `ring` takes its time limit as a plain number.

A mistake in the script text is reported when the script is compiled. This is the output of the trial for a misspelt effect:

```text
** (compile error) undefined function rign/2, did you mean ring/2?
    dialplan.amp:3:3
      |
    3 |   rign(uri, 20)
      |   ^
```

A mistake that shows only while the script runs is reported with the place, the calls that led there and the variables at that place. This is the output of the trial for wrong data from the host that was noticed three calls deep inside a script module:

```text
** (script error) arithmetic needs numbers, but this is "high" and 10
    routing.amp:22:24: in weight/2
       |
    22 |     candidate.priority * 10 + load
       |                        ^
    called from better/3, routing.amp:13
    called from route/1, dialplan.amp:3
    called from the main flow, dialplan.amp:7
    variables there:
        candidate = %{priority: "high", uri: %SIP.URI{scheme: :sip, user: "bob", host: "e"... (11 bytes)}}
        load = 3
```

**Built.** A function of a script module is shown with the name of its module, as in `in Routing.weight/2` and `called from Routing.better/3, routing.amp:13`. A place in a module is shown with the file that the loader named for the module, and with the name of the module when it named none. `Ampule.Report.format/2` shows the line of a module when it is given the loader (section 10.3). **(B105)**

## 5. The language

### 5.1 Syntax

A script is parsed by `Code.string_to_quoted/2`, Elixir's own parser, with the option `static_atoms_encoder`. With that option the parser hands every name in the text to Ampule as a piece of text instead of making an atom of it. The compiler then accepts only the constructs described in this section and only the names the dialect declares. Everything else is a compile error with file, line and column.

**Measured.** Parsing 12,000 names that the VM had never seen created 0 atoms with the option and 12,000 without it. Over 160,000 random and damaged inputs the parser created 28 atoms in total, all from a fixed set of its own (names of one-letter sigils, three quote characters, modules that load on first use) and none from a name in script text.

Using Elixir's parser has three consequences.

- A script can look only like something Elixir can parse. A Kamailio variable such as `$ru` becomes `@ru` or a plain name.
- Editors highlight scripts as Elixir. A call can be written without brackets, as in `voicemail ext`.
- The shape of the syntax tree belongs to Elixir and can shift between Elixir releases. Ampule reads it in one module only, and the test suite runs against every supported Elixir version (section 12.3).

The suggested file extension for scripts is `.amp`. Where scripts are kept is the host's business.

### 5.2 Values

| Kind | Written as | Notes |
|---|---|---|
| Whole number | `42`, `1_000`, `0x1F` | At most 1024 bits. A larger result is a script error. The limit is a setting, and work on a number of more than 1,024 bits costs steps by its size (section 9.2). **(B193)** |
| Float | `3.14`, `1.0e-3` | As in Elixir. |
| Text | `"hello #{name}"`, `"""` blocks | A binary, as in Elixir. |
| Atom | `:ok`, `true`, `false`, `nil` | Section 5.3. |
| List | `[1, 2, 3]`, `[head \| tail]`, `[timeout: 20]` | Always ends in a list: `[1 \| 2]` is a script error. **(B13)** |
| Tuple | `{:ok, value}` | |
| Map | `%{name: "alice", "key" => 1}` | Keys are numbers, atoms or text. A key has 1,024 bytes at the most (section 9.9). **(B163)** |
| Range | `1..10`, `1..10//2` | Whole numbers only. **(P1)** |
| Function | `fn x -> x + 1 end`, `&(&1 + 1)` | |
| Regular expression | `~r/^\+31/`, `~r{^/calls/(\d+)$}i` | Only in a dialect that switches it on. It stays inside its script. Section 9.5. |
| Struct | `%SIP.URI{host: "example.com"}` | Only structs that the dialect exposes. Section 5.4. |

Values are immutable, as in Elixir. There are no process identifiers, references, ports or native functions inside a script, and none can get in: the door refuses them (section 9.4).

Text in single quotes, `'abc'`, is refused when a script is compiled, with a message that says to use double quotes. In Elixir it is a list of character numbers, which a script has no use for, and a script author who writes it means a text. **(B17)**

Functions, regular expressions, script atoms and structs are **sealed**. Inside the interpreter a function, a regular expression and a script atom are each a struct of Ampule's own, and a struct that the dialect exposes is the struct of the host itself **(B73)**. No operation of the language can look inside one of them or build one, apart from the struct syntax for exposed structs. A script that writes `%{__struct__: ...}` gets an ordinary map whose key is a script atom with that name.

**Measured.** Sealing closed two real holes. In an earlier trial version a tuple written by a script ran as a function, and in the next one a script took a function value apart with a tuple pattern and built a changed one.

### 5.3 Atoms

A script author writes atoms wherever Elixir allows them: `:ringing`, `%{name: "alice", tries: 0}`, `state.tries`, `[timeout: 20]`, `%{name: who} = state`.

Each dialect has a vocabulary: the atoms that its host code uses. Ampule keeps every atom of a script in one of two forms.

- **A name in the vocabulary** is the ordinary Elixir atom. Every vocabulary has `nil`, `true`, `false`, `:ok` and `:error`. **(B12)**
- **Any other name** is a script atom: a small piece of plain data that holds the name as text. It is garbage-collected like a text and never enters the atom table of the VM.

A script cannot tell the two forms apart: both are written the same, are equal to themselves alone, have their name as their text inside `"#{...}"`, are keys of maps, and are shown as `:name` in a report. So a script does the same in every dialect, whatever the vocabulary. Everything that enters a script passes the door, and the door puts each name into its one form. A script can therefore match on `{:error, :nxdomain}` from the host even if the dialect never listed `:nxdomain`.

Host code is handed Elixir atoms for names in the vocabulary and `%Ampule.Symbol{name: "tries"}` for names that a script made up.

A dialect can switch script atoms off. Then an atom outside the vocabulary is a compile error at the place of the atom, with the nearest name of the vocabulary as a suggestion. That covers the keys of maps and of lists, the name after a dot, and the atoms in patterns.

**Measured.** 20,000 scripts with 120,000 new names compiled and ran, and 0 atoms were added. In a test, one running script called a function that turns a text into a script atom 300,000 times with different names, and 0 atoms were added. The first version offers no such function, although it would be harmless. A map lookup by script atom took about 46 ns against 9 ns for an Elixir atom. In a loop that does little besides lookups, that was 6 to 13% more time per step.

The alternative of letting scripts create real atoms under a quota was rejected. Atoms are never freed and the table is shared by the whole node, so the names of one tenant would stay until the node restarts.

### 5.4 Structs

A dialect can expose structs of the host (section 6.6). A script can then read their fields and match on them:

```elixir
uri = lookup("alice")
%SIP.URI{host: host, params: %SIP.URI.Params{transport: transport}} = uri

secure = %{uri | scheme: :sips, port: 5061, params: %{uri.params | transport: :tls}}

case ring(secure, timeout: 20) do
  :answered -> bridge(secure)
  _ -> bridge(%SIP.URI{user: "voicemail", host: host})
end
```

Building a struct and changing one are possible only if the dialect allows it for that struct. The host receives real structs of its own modules, usable by its own code as they are.

In a script a struct is not a map. Only its declared fields can be read or changed, `Map.put/3` does not accept it, and `:__struct__` is not a key. A wrong field name is a compile error where the struct is built or matched, and a script error where a field is read from a value whose kind is known only at run time.

**Measured.** A script of this shape ran in the trial, and the host received `sips:alice@example.com:5061;transport=tls` for `ring`. Fourteen attempts to break a struct from a script (through map functions, `__struct__`, a wrong shape) all failed.

**As it is built. (B73, B74, B79)** A struct in a script is the host's own struct, with the values of its fields in the form that a script has them. Nothing is converted when it is handed to the host. A script names a struct by the full name of its module. `%Name{field: value}` builds one, `%Name{struct | field: value}` and `%{struct | field: value}` change one, `struct.field` reads a field, also in a guard, and `%Name{field: pattern}` matches one, as `%Name{}` does for any struct of that module. `is_struct/1` and `is_struct/2` are functions of the language, and `is_map/1` is false for a struct. Two structs are equal when they are of one module and hold equal values. A struct has no order and is no key of a map. `inspect/1` shows the fields that a script can read, and `"#{struct}"` and `to_string/1` give the text form that the dialect names for the struct, and are an error for a struct without one **(B80)**.

Building or changing a struct is charged with the parts of the struct (section 9.4), because it is measured before the check of the host is handed it. A struct of more parts than the limit `value_parts` is the error `:struct_too_large`, and one with a function value in it is `:struct_cannot_hold`: what a struct holds goes to code of the host. **(B78)**

Structs defined by scripts themselves are left for later. The same machinery would carry them.

### 5.5 Variables, patterns and operators

Variables are bound with `=` and can be bound again, as in Elixir. The left side of `=` is a pattern.

A variable can be read from the statement after the one that binds it, until its block ends. What the condition of an `if` or the subject of a `case` binds can be read in the branches and after them. What is bound inside a branch, inside a function value, or on the right of `and`, `or`, `&&` and `||` ends there, because that code may not have run. A variable that can be read was therefore bound on every path that leads to the place, and a script that reads one that was not is refused when it is compiled: `undefined variable x`. Elixir has the same rules. **(B1)**

Patterns can be: a literal, a variable, `_`, a tuple, a list (`[]`, `[a, b]`, `[head | tail]`), a map (`%{key: pattern}`), an exposed struct (`%SIP.URI{host: h}`), a text with a fixed start (`"1" <> rest`), a pinned variable (`^expected`), and `<<...>>` in a dialect that has the bit syntax (below). A range cannot stand in a pattern: the compiler says to give it a name and to read `name.first`, `name.last` and `name.step`. A pattern that does not match is a script error that shows the value: `the pattern on the left does not match {:error, :bad_uri}`.

Patterns mean what they mean in Elixir. **(B15)**

- A number in a pattern matches that number alone: `1` does not match `1.0`, although `1 == 1.0`.
- A name that stands twice, as in `{x, x}`, matches when both places hold the same value.
- `pattern = pattern`, as in `{:ok, value} = result` inside a parameter, matches a value against both.
- A pinned variable is read as it was before the pattern, also when the pattern binds the same name again.
- A map pattern matches every map that has its keys. A key is written out or is a pinned variable.

| Group | Operators |
|---|---|
| Arithmetic | `+` `-` `*` `/`, and `div/2`, `rem/2` |
| Comparison | `==` `!=` `===` `!==` `<` `<=` `>` `>=` |
| Logic | `and` `or` `not` `&&` `\|\|` `!` |
| Text and lists | `<>` `++` `--` `in` |
| Other | `\|>` (pipe), `..` (range), `=~` (text against a regular expression) |

`=~` comes with regular expressions, so a dialect without the feature `:regex` does not have it. As in Elixir, it takes a text on its right as well, and then says whether the text on the left has that text in it. It cannot stand in a guard, where Elixir does not take it either: a search is many steps, and a guard is one. **(B119)**

A field is read with `state.tries`, an entry of a map or of a list of options with `options[:timeout]`. `value[key]` gives `nil` when the map has no such key, when the list has no such name, and when the value is `nil`, so `settings[:retry][:delay]` needs no check in between. On anything else it is a script error. A value of the context is read with `@caller`.

`===` and `!==` tell `1` from `1.0`, which `==` and `!=` take for equal. `in` and `--` compare in that strict way, as they do in Elixir: `1 in [1.0]` is `false`. `in` on a list costs a step for every element it compares, and `--` a step for every comparison, which is the product of the two lengths at worst. All the comparisons of one `in` or one `--` count towards the one limit `compare_parts`, so that product has a ceiling. **(B48)**

**Ranges.** `first..last` and `first..last//step` make a range of whole numbers. A script reads `range.first`, `range.last` and `range.step`, asks `x in range`, which costs one step whatever the size of the range and a division more where its numbers have more than 1,024 bits (section 9.2), compares two ranges, and hands a range to the host and takes one from it. `first..last` needs a first number that is not above the last one. Elixir counts down in that case and warns about it, and `10..1` is nearly always a mistake, so a script that means it writes `10..1//-1`. **(B47)**

**The bit syntax.** In a dialect that switches the feature `:bits` on, `<<...>>` puts a text together from bytes and takes one apart:

```elixir
<<version, length::16, body::binary-size(length), rest::binary>> = packet
reply = <<version, 0::16, "ok">>
```

A segment is `integer` (8 bits unless it says otherwise), `binary` (also written `bytes`) or `utf8`, with `size(n)`, `signed` or `unsigned`, and `big` or `little`. What Elixir has besides these is refused by its name: `float`, `bits` and `bitstring`, `utf16` and `utf32`, `native` and `unit`. A value of a script is made of whole bytes. Segments of any size can add up to them, as in `<<high::4, low::4>>`, and a whole that does not is the script error `:not_whole_bytes`. In a pattern, the size of a segment is a number, a variable that the same pattern binds before it, or a pinned variable, `size(^n)`, as Elixir 1.20 asks for it. Section 9.3 says how a size is checked before anything is made. **(B50)**

Inside a text, `#{...}` accepts numbers, atoms and text. A whole number of more than 1,024 bits costs there what `Integer.to_string/1` costs, and is refused where that function refuses it. **(B193)** An exposed struct is accepted if the dialect names a function that turns it into text (section 6.6). Lists, tuples and maps are refused there, because turning them into text walks the whole value (section 9.4).

`++` joins two lists and refuses anything else, so it never makes a list that does not end in a list. **(B13)**

**Not in the trial:** the pin, `===` and `!==`, `--`, `in` and the access brackets. **(P1)**

### 5.6 Control flow

`if` and `unless` with `else`, `cond`, `case` and `with` work as in Elixir, including guards (`when`) in the clauses of `case` and `with`. As in Elixir, only `nil` and `false` count as false.

A `case` or `cond` in which no clause applies is a script error that shows the value: `no clause of this case matches :busy`.

A `with` without `else` gives the value that did not match, as in Elixir. With `else`, a value that none of its clauses matches is a script error, and so is a `cond` in which no condition holds.

Guards can use: values that are written out, variables, `@name` of the context, tuples, lists and ranges of these, `map.field`, the comparison operators with `===` and `!==`, `and`, `or` and `not`, arithmetic, `in` and `not in`, and these functions: `is_integer`, `is_float`, `is_number`, `is_binary`, `is_atom`, `is_boolean`, `is_nil`, `is_list`, `is_tuple`, `is_map`, `is_function` with one and with two arguments, `abs`, `div`, `rem`, `length`, `hd`, `tl`, `elem`, `tuple_size`, `map_size`, `byte_size`, `is_map_key`, and `is_struct` with one and with two arguments, of which the second is the name of a struct that the dialect exposes. `struct.field` reads a field of a struct there as well. `when a when b` holds when one of the two does.

These functions are part of the language. They can be called anywhere, `&length/1` makes a function value of one, and neither a function of a script nor a command can have one of their names. Given a value they cannot work on, they end the run with the error `:bad_argument`: `length needs a list, but this is 5`.

A guard holds when it gives `true`. As in Elixir, a guard that fails inside does not hold, and the next clause is tried: `when length(x) > 1` is false for a number. A limit is the exception. A guard that compares more parts than `compare_parts`, or that would make a number or a list over its limit, ends the run with that error. Otherwise a script could put work that reaches a limit behind a guard, and which clause is chosen would depend on how large a value is. **(B46)**

A guard is not made of nodes of the program. It is a tree of its own that the machine works through in one go, at a step for every operation in it, and it cannot call a function of the script, a command or an effect. A run therefore never pauses or waits inside a guard, and a stored run is never in the middle of one. **(B45)**

There is no `try`. Section 5.11 says how failures are handled.

**Not in the trial:** `unless`, `cond`, `with` and guards. Of these, `unless` was not discussed. **(P1)**

### 5.7 Functions

```elixir
def weight(%{priority: p}, load) when is_integer(p), do: p * 10 + load
def weight(_candidate, _load), do: 1_000

defp better(a, b, load) do
  if weight(a, load) <= weight(b, load), do: a, else: b
end

double = fn x -> x * 2 end
double.(21)

names = Enum.map(candidates, & &1.name)
```

- `def` and `defp` define named functions, with several clauses, patterns and guards. Functions can call themselves and each other.
- `fn` makes a function value, with one clause or several. It keeps the variables it uses. It is called with `f.(x)`. Two function values are equal when the same `fn` in the text made them and they keep equal variables. **(B2)**
- `&` is short for `fn`: `&(&1 + 1)`, `&weight/2`, and `&String.upcase/1` once the library is there (milestone 7). `&name/2` takes a function of the script, a function of the language, a command or an effect. Every `&name/2` of a script is the same function value, whose place in a report is where it is first written. **(B52)**
- The clauses of a function stand together: no other function between them, and all of them `def` or all of them `defp`. Statements of the main flow can stand between them, since a definition is not a statement (section 5.8).
- A call that no clause matches is a script error that names the function and shows the arguments: `no clause of weight/2 matches the arguments %{priority: "high"} and 3`. Up to eight arguments are shown, each the shorter the more there are. **(B51)**
- A function defined in a script cannot have the name and number of arguments of a command, an effect or a library function that needs no module name. That is a compile error.

**Loops are calls.** A script has no other way to repeat itself than calling a function again, and every step of that is counted (section 9.2).

**A call in tail position does not deepen the stack.** A call is in tail position when its result is the result of the function: the last expression of a body or of a branch of `if`, `case`, `cond` or `with`. A loop written that way runs for as many rounds as the step budget allows, in constant memory. Calls that are not in tail position can be nested at most 10,000 deep. Deeper nesting is a script error.

**The last call of the main flow, of a block or of a handler keeps its frame. (B97)** These three are not functions that something returns from: the result of the last statement is the result of the run. The frame of that one call is how a report knows the block or the handler that a run is in, and how a result that cannot leave is reported at the last statement. A function value that is written there is a function of its own, and a call in tail position inside it leaves no frame.

**Measured.** 20 million steps of tail recursion ran in constant memory, and a paused loop was stored as 74 bytes after 5 million steps. Honest recursion 5,000 deep works. In one trial version, a loop written with `case` stopped at the depth limit because the branch left a frame behind. The compiler must therefore mark tail positions itself, and a test runs a long loop through every branching construct.

**Not in the trial:** several clauses, guards and `&`. Of these, `&` and `fn` with several clauses were not discussed. **(P1)**

### 5.8 The top level of a script

A script consists of, in any order:

- `import` lines for script modules (section 5.9);
- function definitions with `def` and `defp`;
- handlers for events, `on :hangup, cause do ... end` (section 8.5);
- and either the **main flow** or **entry blocks**, depending on the dialect.

In a dialect that declares no entries, the statements at the top level are the main flow. They run from top to bottom, and the value of the last one is the result of the run. A definition is not a statement: a script that ends with a `def` gives the value of the statement before it, and a script of definitions alone gives `nil`. **(B3)** The document process of the demo is written this way:

```elixir
doc = document()
report = preflight(doc, "PDF/X-4")

doc =
  if report.errors > 0 do
    fix(doc, report.fixups)
  else
    doc
  end

case review(doc, "prepress") do
  {:approved, by} ->
    route(doc, "press-queue")
    "approved by #{by}"

  {:rejected, reason} ->
    notify("customer", "Rejected: #{reason}")
    "rejected"
end
```

In a dialect that declares entries, a script has no main flow. It consists of entry blocks such as `route "internal" do ... end`, and the host says which one to start (section 6.8). **(P2)** A statement outside of a block is a compile error there: `this stands outside of a block, and a script of this dialect has no main flow`. The value of the last statement of a block is the result of a run that started at it.

Functions are visible in the whole script, whatever the order. A handler does not see the variables of the main flow or of an entry block (section 8.5), and a block does not see those of another block.

A handler stands at the top level of a script, like a function, and like a definition it is not a statement. A dialect with a main flow has handlers too: events and entries are declared apart. **(B87)**

### 5.9 Script modules

A script module is a named set of functions, kept by the host under its name:

```elixir
defmodule Routing do
  import Numbers

  def target(number) do
    case without_country(number) do
      "020" <> _rest -> "amsterdam"
      _ -> "elsewhere"
    end
  end
end
```

A script brings its functions in with `import Routing` and calls `target(number)`, or calls `Routing.target(number)` without importing. `&Routing.target/1` is that function as a value, and with the import `&target/1` is.

- **Everything is fetched when the script is compiled.** The host passes a loader to `Ampule.compile/3` with the option `loader:`. It is a function from a module name to `{:ok, text}` or `:error`, so storage stays the host's business. It can give `{:ok, text, file: "routing.amp"}`, and diagnostics and reports then show that name for a place in the module. **(B100)** It is asked once for each module, in the order in which the names are first met: those of the script first, then those of each module. Modules can import each other in a circle. The result is one program with one hash.
- **A waiting run is pinned to the module versions it was compiled with.** Editing a module affects only scripts compiled afterwards. The program lists what it was built from, in `modules`: each module with its name, its file and the SHA-256 digest of its text, so the host can find what to compile again.
- **A module holds functions only.** Its text is one `defmodule` with the name that it is kept under, and in it `def`, `defp` and `import` and nothing else. It has no statements, so importing does nothing by itself. A function that is written with `defp` is for the module alone. A module can define functions in a dialect that has `:def` switched off: such a dialect gives its script authors the functions of its modules and lets them write none. **(B101)**
- **An import is for the text that it stands in. (B102)** `import Routing` stands at the top level of a script or of a module, takes the name of a module and nothing else, and holds for the whole of that text, wherever it stands. What a module imports is not handed on to the script that imports the module. The modules of the library are not imported: their functions are called as `String.length(s)`.
- **A name without a module means one function. (B103)** It is a function of the text that it stands in, or a public function of one module that the text imports. A name that two imported modules define, or that the text defines and an imported module as well, is a compile error where it is called, as in Elixir, and the message says how the call is written with the name of the module.
- **There is no `use`.** In Elixir it runs a macro of the other module, and scripts have no macros.
- **The loader is asked for any well-formed name a script mentions,** including `System` and `File`. It must treat the name as a lookup key and nothing more. It is also the place where the host decides who may import what. A name is well-formed when it is written as Elixir writes the name of a module, in 255 bytes at the most. It reaches the loader as text, and no name of a module becomes an atom. The loader is not asked for a module of the library, and not at all in a dialect that has `:import` switched off. A loader that gives something else than its three answers is a mistake of the host, and `Ampule.compile/3` raises an `ArgumentError` for it.

**Measured.** A script that imports `Routing`, which imports `Numbers`, parked inside a function of `Routing` and finished later. After `Numbers` was edited the program had a new hash, and the snapshot from before finished on the old program. 16 modules with 960 functions in 85 KB compiled in 13 ms. 10,000 calls into a module cost the same 180,009 steps as calls to a local function. `import "../../etc/passwd"` was a compile error and the loader was never asked. The trial caps a script at 16 modules and 262,144 bytes in total.

**Built.** The scenario is a test of the library, in `test/ampule/modules_test.exs`. A run that waits inside a function of a module is stored. The module is edited, the script that is compiled again has another hash, and that program refuses the stored run as the run of a program that it is not. The stored run finishes on the program that it was started with. 16 modules with 976 functions in 68,574 bytes compile in about 17 ms, and that program is 404,628 bytes when it is stored. 10,000 calls into a module cost 100,005 steps, with the import and by the name of the module, which is what 10,000 calls of a function of the script cost. A script is built from 16 modules at the most, and the script and its modules are within the limit for the size of a script together. **(B107)**

Left for later: `import ... only:`, `alias`, and entry blocks or handlers that live in a module.

### 5.10 The library

Scripts get a library under Elixir's own names: `String.upcase/1`, `Enum.map/2`, `Map.get/3`. A script author who knows Elixir needs no new vocabulary. These rules apply to every function in it.

1. **Elixir's name means Elixir's behaviour.** Where Ampule cannot offer the same behaviour safely, the function is left out instead of changed, or it refuses the arguments that it cannot work on. What a function takes is on its page, and anything else is the error `:bad_argument`. **(B63)**
2. **Each function is priced.** Before it works, it is charged steps in proportion to the size of that work, and it refuses a result over the size limit before allocating it (section 9.3). One call does no more work than one step may cost, and makes or copies no more elements than fit into one value (section 9.2). **(B60)**
3. **No function of the library calls back into the interpreter.** Functions that take a function, such as `Enum.map/2`, `Enum.sort_by/2` and `Map.update/4`, are written in the script language itself. **(P3)** Those that a script uses are compiled into its program, behind its own code. **(B58)** They are counted step by step like any script code, a run can be paused in the middle of one, and a function passed to them can ask for an effect and wait.
4. **No function fails by raising.** Wrong arguments are a script error with the place of the call.
5. **There are no protocols.** `Enum` works on lists, on maps as lists of pairs, and on ranges.
6. **Some things are absent on purpose:** making atoms from text, processes, files, the system, the clock and random numbers. A dialect that wants to give scripts the time offers a command for it.

The first version has this list. **(P3)**

| Module | Functions |
|---|---|
| No module name | the `is_*` checks of section 5.6, `abs`, `div`, `rem`, `round`, `trunc`, `floor`, `ceil`, `min`, `max`, `length`, `hd`, `tl`, `elem`, `put_elem`, `tuple_size`, `map_size`, `byte_size`, `to_string`, `inspect`, `raise`, `then` |
| `String` | `length`, `upcase`, `downcase`, `capitalize`, `trim`, `trim_leading`, `trim_trailing`, `split`, `replace`, `match?`, `contains?`, `starts_with?`, `ends_with?`, `slice`, `at`, `first`, `last`, `pad_leading`, `pad_trailing`, `duplicate`, `reverse`, `to_integer`, `to_float` |
| `Integer`, `Float` | `parse`, `to_string`, `Float.round`, `Float.floor`, `Float.ceil` |
| `List` | `first`, `last`, `flatten`, `wrap`, `delete`, `delete_at`, `insert_at`, `replace_at`, `duplicate`, `to_tuple` |
| `Tuple` | `to_list` |
| `Map` | `new`, `get`, `fetch`, `fetch!`, `put`, `put_new`, `delete`, `has_key?`, `keys`, `values`, `merge`, `take`, `drop`, `to_list`, `update`, `update!` |
| `Keyword` | `get`, `fetch`, `put`, `delete`, `has_key?`, `keys`, `values`, `merge` |
| `Enum` | `map`, `filter`, `reject`, `reduce`, `each`, `find`, `find_index`, `any?`, `all?`, `count`, `sum`, `min`, `max`, `min_by`, `max_by`, `sort`, `sort_by`, `uniq`, `reverse`, `join`, `map_join`, `member?`, `at`, `take`, `drop`, `take_while`, `drop_while`, `zip`, `with_index`, `concat`, `flat_map`, `group_by`, `frequencies`, `chunk_every`, `split_with`, `empty?`, `to_list` |
| `Regex` | `match?`, `run`, `named_captures`, `scan`, `replace`, `split`, `source`, `names`. Only with regular expressions switched on. |

A function is added to the list when it has a price, a size check, documentation with a doctest, and a place in the generator of the fuzz tests (section 12.3).

**As it is built.** All of the list is there: 152 functions, counting each number of arguments. Each module has a page, `Ampule.Library.String` and so on, that says for every function what it takes, what it costs and what it gives, with examples that are tests. **(B71)**

- **Two kinds of function. (B58)** A function that takes no function is written in Elixir. It checks what it is given, says what its work costs before it does it, and holds what it makes to the limits. A function that takes a function is written in the script language, and so are `then/2` and the forms of `Map.new`, `Map.merge`, `Enum.count`, `Enum.all?` and `Enum.any?` that take one. A dialect names the modules that its scripts can call with `library:`, and has them all unless it says so.
- **The functions without a module name are words of the language. (B59)** Of the first row of the table, `round`, `trunc`, `floor`, `ceil`, `min`, `max`, `put_elem`, `to_string`, `inspect` and `then` are functions of the library, and the others are part of the language (section 5.6). Neither a function of a script nor a command can have one of these names. A variable can.
- **`List.zip/1` is `Enum.zip/1`. (B64)** Elixir 1.20 has deprecated `List.zip/1` for it.
- **The order of a map is the order of its keys. (B61)** Where the entries of a map come out as a list, as with `Map.keys/1` or when `Enum` goes through a map, they come in the order of their keys: whole numbers from the smallest up, then floats, then atoms by their names, then texts. An atom of the vocabulary and one that a script made up stand in one row, each at the place of its name **(B165)**. For numbers and texts that is the order Elixir has in a map of up to 32 keys. Elixir promises no order: the one it has for a larger map, and for atoms in any map, differs from one VM to the next. A run that is stored and goes on in another VM must not see another order.
- **Ordering is for numbers and for text. (B62)** `Enum.sort/1`, `Enum.min/1`, `Enum.max/1`, `min/2`, `max/2`, `Enum.sort_by/2`, `Enum.min_by/2` and `Enum.max_by/2` put numbers in order with numbers and texts with texts, as `<` does **(P5)**. Anything else is the error `:not_ordered`. A function that is given to `Enum.sort/2` decides the order itself, and must give `true` or `false`, as in Elixir.
- **An atom is taken in both its forms.** An option such as `trim: true` or `:desc` is read whether the dialect has that atom in its vocabulary or not.
- **A range is counted through where that is all a function needs.** `Enum.each/2`, `Enum.reduce/2,3`, `Enum.take/2`, `Enum.drop/2` and `Enum.zip` do not make a list of a range, and neither do the functions that can work out their answer, such as `Enum.sum/1`, `Enum.count/1`, `Enum.at/2` and `Enum.member?/2`. They take a range of any length, and the first two cost the steps of going through it. The other functions make the list, which has the limit below.
- **What one call can do has limits (section 9.2).** One call makes or copies 65,536 elements at most, and does the work of 562,144 steps at most, with the default limits. Whole numbers that do not fit in a word of the machine count by their bytes where a call makes them out of a range: 6,898 numbers of 1,024 bits at the most. **(B192)** So a text of more than about 140 KB cannot be reversed, and a map of more than about 35,000 entries cannot be listed, in one call. With long texts as keys it is fewer entries. A character has less than 4,096 bytes for the functions that count characters **(B65)**, `Float.parse/1` reads a number of 1,024 bytes at most **(B67)**, and a padding has 256 bytes at most.
- **`Regex` comes with the feature, and `String` takes a regular expression. (B116)** The module `Regex` is there in a dialect that has the feature `:regex` and does not leave the module out with `library:`. `String.split/2,3`, `String.replace/3` and `String.match?/2` take a regular expression where Elixir's take one, and need the feature only. `Regex.source/1` and `Regex.names/1` are there beyond the designed list, because a script cannot look into a regular expression in another way. What is left out: `Regex.compile/2` and `Regex.escape/1`, since a pattern is written out and never made from a text, and the options `capture:`, `return:`, `offset:`, `include_captures:` and `on:`.
- **A function that searches is written in the script language, and is its own loop. (B117)** A search is many steps, so a run has to be able to pause in the middle of one. The functions of `Regex`, `=~` and the three of `String` are therefore written in the script language, around a function that does a bounded piece of the search and that only the library can call (section 9.5). Each of them goes round in a function of its own name. A call from one function of the library to another leaves a frame behind, so that a report can say which function the script called, and a frame keeps what its function holds. With one loop for all of them, a run in the middle of a search would hold the text twice, in the function that the script called and in the loop, and a text of half the size that a run can be stored with could not be searched and stored. A call to a function of the same name takes the place of its caller. So `String.split("a,b", ",")` costs 23 steps where it cost a few before: it is a function of the script language now, which looks at its pattern first.
- **An error names the function.** `String.to_integer needs a whole number in digits, but this is "4 apples"`. A function that is written in the script language says the same when it is given something that none of its clauses takes, at the place where the script called it.

**Not in the trial:** the library itself. The trial has the mechanisms it rests on: charging by size, refusing before allocating, and the counted walk of section 9.4.

### 5.11 Failures

A script has no `try`, so nothing in a script can catch an error. Failures are handled in three ways. **(P4)**

- **A failure that the script should handle is a value.** Commands and effects return `{:ok, value}` and `{:error, reason}`, or an atom such as `:no_answer`, and the script uses `case` or `with`. The types in the dialect say which values can come back (section 6.4).
- **A script can give up with `raise "text"`.** The run ends with a script error that carries the text and the place. `raise` takes one text and nothing else: a script has no kinds of errors with a name, so `raise ArgumentError` is a compile error that says so. The message shows the text on one line and 300 bytes of it at most, with a space in the place of every character that steers a terminal or a log: the control characters, the separators of lines and of paragraphs, and the characters that set the direction of text. What a script raises is written by its author and ends up in the logs of the host, where a line break in it could pass for a line of the host's own. Every text of a report and of a diagnostic is held to the same (section 10.1). **(B53, B188)**
- **Any other error ends the run.** A pattern that does not match, arithmetic on text, a cap that is reached, a command that failed: the host receives an error with a report (section 10), and the script does not continue.

A run that ended with an error does not destroy what was stored before. The last snapshot is still valid, and section 8.4 describes how a host starts again from it.

### 5.12 What is left out

Each of these is a compile error with a sentence of its own. The sentences below are the output of the trial.

| Written in a script | The compiler says |
|---|---|
| `spawn(fn -> ... end)` | spawn is not part of the language: a script has one flow and no processes |
| `send(pid, :hello)` | send is not part of the language: a script has no processes and no messages |
| `receive do ... end` | receive is not part of the language: a script has no messages, it waits by calling an effect of its dialect |
| `try do ... end` | try is not part of the language: a script cannot catch an error |
| `defmacro twice(x) do` | defmacro is not part of the language: a script has no macros |
| `apply(String, :upcase, ["a"])` | apply is not part of the language: call the function by its name, or call a function value with f.() |
| `:erlang.halt()` | :erlang.halt would be a call into a module of the host system, and a script can only call what its dialect offers |
| `File.read!("/etc/passwd")` | module File is not available |
| `:"call_#{n}"` | an atom cannot be made from text in a script |

Also left out: `quote` and `unquote`, `use` and `require`, protocols (`defprotocol`, `defimpl`), `defstruct`, charlists, and `for`. Of these, `for` and structs defined in scripts are candidates for a later version (section 14).

### 5.13 Where a script differs from Elixir

A script author who knows Elixir should expect these differences.

- **Ordering.** `<`, `<=`, `>` and `>=` compare a number with a number or a text with a text. Anything else is a script error, where Elixir would order any two terms. **(P5)**
- **Map keys** are numbers, atoms or text.
- **A list always ends in a list.** `[1 | 2]` and `[1] ++ 2` are script errors. **(B13)**
- **Text in single quotes is refused.** **(B17)**
- **Text interpolation** takes numbers, atoms, text, and structs for which the dialect gives a text form.
- **A struct is not a map. (B79)** `is_map/1` is false for it, a pattern for a map does not match it, and the functions for maps do not take it. Two structs can be compared with `==`, and have no order. `is_struct/1` is false for a range, which is a value of its own in a script.
- **Whole numbers have a size limit,** 1024 bits unless the host sets another.
- **Comparing two very large values can fail.** `==` walks both values and is charged for it. One comparison of more than 300,000 parts is a script error.
- **An error cannot be caught.**
- **An atom cannot be made from text.**
- **`first..last` does not count down.** `10..1` is a script error, and `10..1//-1` is the range. A range cannot stand in a pattern.
- **A guard that reaches a limit ends the run,** where any other failure inside a guard only makes it false.
- **`raise` takes a text and nothing else.**
- **The bit syntax is off unless the dialect switches it on,** a value is made of whole bytes, and a segment is `integer`, `binary` or `utf8`.
- **A text that is written out in `<<>>` can have a size,** as in `<<"abc"::binary-size(2)>>`, which Elixir refuses.
- **A function of the library takes what its page says. (B63)** There is no text as a list of numbers and no text as a list of pieces: `to_string([104, 105])` is a script error. A range for `String.slice/2` counts up. The functions of `Keyword` that make a list take a list of pairs. A function that is handed to the library is looked at before the work starts, so `Enum.map([], 5)` is a script error, where Elixir never looks at the 5.
- **`inspect` writes a list of small whole numbers as a list,** where Elixir writes `~c"hi"`. **(B68)**
- **A map hands out its entries in the order of its keys,** and atoms in the order of their names (section 5.10). In Elixir the order of atoms depends on the VM.
- **Sorting, `min` and `max` follow `<`.** A list of numbers and texts mixed, of atoms or of tuples is put in order with a function that says how, as in `Enum.sort(list, fn a, b -> ... end)`.
- **A character has less than 4,096 bytes** for the functions of `String` that count characters, and `Float.parse/1` reads a number of 1,024 bytes at most (section 9.3).
- **A regular expression cannot ask for what a group matched, and cannot look ahead or behind** (section 9.5). A pattern that does is a compile error, and so are a few rarer things of Elixir's patterns. What a pattern is taken with, it means as in Elixir.
- **A regular expression is written out.** There is no `Regex.compile/2`, and `~r` takes no `#{}`.
- **Two regular expressions are equal when they are written the same,** with the same modifiers. In Elixir 1.20 on Erlang/OTP 29, `~r/a/ == ~r/a/` is false.
- **What one call of `Regex` gives has a size:** the bytes of one value for its texts together, and 65,536 matches (section 9.5).

## 6. Dialects

### 6.1 The dialect module

A dialect is a module that says `use Ampule.Dialect` and then declares its parts. Section 4.1 shows a whole one. The declarations are:

| Declaration | Says |
|---|---|
| `defcommand` | a function of the host that scripts can call (6.2) |
| `defeffect` | something the host does for a script while the script waits (6.3) |
| `defevent` | something the host can tell a waiting script (6.9) |
| `expose` | a struct of the host that scripts can see (6.6) |
| `context` | the values a script can read with `@name` (6.7) |
| `entry` | the kind of block a script consists of (6.8) |
| `vocabulary` | atoms of the host that appear in none of the above (6.5) |

Options of `use Ampule.Dialect` choose the parts of the base language and the limits (6.10).

**Measured.** In the trial, `defcommand`, `defeffect`, a list of atoms and a reference generated from `@doc` work as macros. Structs and events work through plain function calls. The typed signatures of this section are new. **(P6)**

### 6.2 Commands

```elixir
@doc "Repeats a text."
defcommand repeat(piece :: text(max: 1_000), times :: 0..100) :: text do
  String.duplicate(piece, times)
end
```

A command is a function of the dialect module. It computes a result from its arguments and runs inside the interpreter, in the process of the run, between two steps of the script. It must therefore be quick and must not wait. Anything that waits, or that changes something outside, is an effect.

What Ampule does around the body:

1. **Before the body runs,** each argument passes the door on its way out and is checked against its declared type. An argument that is refused is a script error at the place of the call, and the body does not run.
2. **A parameter that can be a whole number must give its range.** `integer` without a range is refused when the dialect is compiled, with a message such as `repeat/2: give a range for times, for example 0..10_000`. A trusted but busy author then cannot forget the one check that matters most. The rule covers the numbers that a signature shows. A whole number inside a value of type `any`, `map` or `[any]` has no range, and a command that uses such a number as a size has to check it itself.
3. **After the body,** the result passes the door on its way in: only plain data and exposed structs get through, sizes and whole numbers are checked, and atoms are put into their form. Then the result is checked against the declared type.
4. **A command that raises, throws or exits** ends the run with `the command failed inside the host application` at the line of the call. What was raised is kept for the host developer only (section 10.4).
5. **A command that never returns** is stopped by the watchdog of the runner (section 8.8).
6. **A call costs steps:** one for the call, plus the size of the arguments and the result. A command that does heavy work says so with `cost: 50`. **(P7)**

As built:

- **The arguments of one call are measured together.** They share one count of the limit `value_parts`, so a command with five parameters is handed no more than a command with one. Each argument is measured before its type is checked, and the first one that is refused ends the call. **(B21)**
- **A parameter has no default, and a name is taken once.** `route/1` and `route/2` are two commands. A command cannot have the name of a word of the language, such as `if` or `div`: that is refused when the dialect is compiled. A script cannot define a function with the name and the number of parameters of a command: that is refused when the script is compiled. **(B25)**
- **A script calls a command like a function:** with or without brackets, and through `|>`.
- **A result that is refused** ends the run with `the result of repeat/2 cannot be handed to a script: it holds a process identifier`, or with `the command repeat/2 gave a result that is not what its dialect declares`. Both are mistakes in the dialect, and the part of the report for the host developer says what the command gave (section 10.4).

A function value of a script cannot be passed to a command or an effect, because nothing in the host can call it. The same holds for regular expression values in the first version.

**Measured.** A command that builds `<<0::size(n)-unit(8)>>` was called with 300 MB as `n`. With only the process memory limit of 8 MB, the process was killed after 4 to 16 ms, after the allocation had happened. With a declared range, the call was refused before the command ran. A 20 GB allocation that the operating system refused aborted the whole VM. That last case is why a range is mandatory and the process limit is only a backstop.

### 6.3 Effects

```elixir
@doc "Asks a person to review a document. Waits until the review is done."
defeffect review(doc :: MyApp.Document.t(), group :: text(max: 64)) :: {:approved, text} | {:rejected, text},
  savepoint: true

@doc "Sends a message to somebody."
defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 50
```

An effect has no body. When a script calls one, the interpreter stops and returns a request to the host. The host performs it in whatever way it likes and answers. The same dialect can therefore be driven by a production host, by a test with fixed answers, and by a notebook in which a person clicks the answers.

- **Arguments** are checked like those of a command before the request leaves the interpreter.
- **The answer** is checked at the door and against the declared type when the host gives it.
- **`quota: n`** limits how often one run can ask for this effect (section 9.2).
- **`savepoint: true`** says that a run is stored when it waits here (section 8.4).
- **A parameter can have a default,** written with `\\` as in Elixir. Only the last parameters can have one. The default is a value of the host: it is checked against the type of the parameter when the dialect is compiled, and the request holds it like an argument that the script wrote. **(B32)**
- **A name with a number of arguments is a command or an effect, not both.** An effect with defaults takes its name with every number of arguments that a call can have.

A dialect that wants to let script authors decide where a run is stored declares an effect for it and answers it at once:

```elixir
@doc "Stores the run at this point."
defeffect checkpoint(label :: text(max: 100)) :: :ok, savepoint: true
```

No construct of the language is needed for savepoints.

### 6.4 Types

The types in a signature are Ampule's own small set. They look like Elixir's typespecs where a typespec can say the same thing. **(P6)**

| Type | Accepts |
|---|---|
| `any` | any value that can pass the door |
| `lo..hi` | a whole number in that range |
| `integer` | any whole number. Allowed for results and answers, not for parameters. |
| `float` | a float |
| `boolean`, `nil`, `:name` | these atoms |
| `atom` | any atom, of the vocabulary or made up by the script |
| `text`, `text(max: n)` | a text, of at most `n` bytes. As in Elixir, a text is any binary: whether it is valid UTF-8 is not checked. **(B22)** |
| `[type]` | a list of values of that type |
| `[name: type, ...]` | options: a keyword list with only these keys, each at most once, each optional |
| `{type, type}` | a tuple |
| `map`, `%{name: type}` | any map, or a map that has at least these keys |
| `Module.t()` | a struct that the dialect exposes |
| `a \| b` | a value that either type accepts |

A list written with keys, such as `[retry: 0..5]`, is always read as options and never as a list of pairs. Elixir reads `[{:retry, 0..5}]` as the same text, so that is options as well.

There is no type for a range yet. A range passes the door, so a parameter of type `any` takes one, and the code of the host checks what it gets. **(B55)**

A type that is not one of these is refused when the dialect is compiled. Where a typespec of Elixir has another name for the same thing, the message says so: `String.t() is written as text`.

Every parameter must have a type. `any` has to be written out, and the reference of the dialect marks every parameter that can carry a whole number without a range (section 6.2).

The types do four jobs. They check arguments before a command or an effect gets them. They check what comes back. They are a source of the vocabulary (6.5). And they are printed in the reference for script authors (6.11). A later version can also use them to find mistakes when a script is compiled, such as a text written where a number is expected.

For each command Ampule also generates the `@spec` of the function. In it a parameter of type `atom` is `atom() | Ampule.Symbol.t()`, because a name that the script made up arrives as a script atom, and a result of type `atom` is `atom()`, because the host makes it. **(B23)**

### 6.5 Vocabulary

The vocabulary of a dialect is derived, so that it is not typed twice:

- atoms written in the types of commands, effects, events, entries and the context;
- the names of the fields of exposed structs that a script can read, and the atoms among the default values of all their fields; **(B75)**
- the names of events;
- and what the dialect lists with `vocabulary [:udp, :tcp, :tls]`.

The last form is for atoms that host code uses and that appear in none of the declarations, typically inside the check of a struct.

A host atom that is missing from the vocabulary does not break safety, but it gives a confusing error: the atom comes back from a script as `%Ampule.Symbol{}`, and host code that compares it with the Elixir atom finds no match.

**Inside a struct, every atom is one of the vocabulary. (B76)** A struct that the host hands to a script, with an atom in it that the vocabulary does not have, would come back to the host with an `Ampule.Symbol` where its code expects that atom. The door refuses such a struct, and names the struct and the atom for the host developer. Outside of a struct such an atom becomes a script atom, as before.

**Measured.** With `:tls` left out of the vocabulary, a script's `transport: :tls` was refused by the host's own check with `transport must be :udp, :tcp or :tls`. When a check of the host refuses a value that holds script atoms, the part of the error report that is meant for the host developer therefore names those atoms.

The Elixir atom `:__struct__` can never be in a vocabulary.

### 6.6 Structs

```elixir
expose SIP.URI, build: true, check: &SIP.URI.validate/1, text: &SIP.URI.to_string/1
expose SIP.URI.Params, build: true, check: &SIP.URI.Params.validate/1
expose MyPBX.Call, fields: []
```

Ampule reads the fields, the defaults and the enforced keys from the host's own `defstruct`, so nothing is written twice. The declaration is called `expose` because `struct` is already a function of Elixir's `Kernel`. **(P8)**

| Option | Meaning |
|---|---|
| none | Scripts can read the fields and match on the struct. |
| `build: true` | Scripts can also build one and change one. Requires `check:`. |
| `check: fun` | A function of the host that returns `:ok` or `{:error, message}`. It runs when a script builds or changes the struct, and also when the host hands one in. The message is shown to the script author. |
| `fields: [...]` | The fields a script can read, match on and set. Without the option, all of them. A field that is not listed is hidden **(B75)**. **(P9)** |
| `text: fun` | A function that gives the text form used by `"#{uri}"`. **(P9)** |
| `upgrade: fun` | A function that brings a stored struct of an older shape up to date (section 8.7). |

**Handles.** `fields: []` without `build` makes a struct that a script can receive, keep and pass back, and can neither look into nor build. That is how a script refers to something that lives in the host, such as a call, a document or a row in a database. The host makes the handle, and the script cannot forge one.

What makes sharing structs safe:

- **The shape is always right.** In a script a struct is not a map (section 5.4).
- **The content is checked by the host's own rule.** A struct with the right shape can still hold a port written as text, or a host name with a line break and a SIP header in it. The check runs wherever such a struct could come into being or come in.
- **Only plain data is inside.** A struct that holds a process identifier, a reference or a function is refused at the door.
- **Stored state with an older shape is noticed** when it is loaded (section 8.7).

**Measured.** All attempts to get a wrong `SIP.URI` past the check from a script were refused with the check's message. One real gap was found by the fuzz test and closed: at first only the shape of a struct from the host was checked at the door, so a wrong `SIP.URI` handed in by the host could pass through a script and back to host code as if it were valid. The check now runs at the door too. In 40,000 generated scripts answered with random host values, the host was never handed a broken value.

**Not in the trial:** the macro itself, `fields:`, `text:`.

**As it is built.** The functions are written as `&Module.name/1`. A dialect does not compile when it lets scripts build a struct without a check, lists a field that the struct does not have, lets scripts build a struct while it hides a field that must be given, or has a default that a script cannot hold. A function that does not exist, and a struct whose fields have changed since the dialect was compiled, are found when the dialect is first used. Each message names the struct. The reference of the dialect (section 6.11) has a section for its structs: what a script can do with each, its fields with their defaults, and whether it has a text form.

**A hidden field (B75)** is one that `fields:` does not list. A script cannot read it, match on it or set it, and `inspect/1`, a report and a message never show it. A script that builds the struct gets the default of the field. The name of the field is not in the vocabulary, so a script cannot even write it as an atom, unless the vocabulary has the name for another reason. That is not what keeps the field hidden: every operation asks the dialect which fields a script can read.

Two things about a hidden field came out of the review of milestone 14. A refusal of the door named an atom that it found inside one, and the name of one that was missing, in a message that a script author reads: it names the struct now and nothing of the field **(B168)**. And `==` compares all the fields of two structs, the hidden ones as well, so a script that holds two structs learns whether their hidden fields differ. That was left as it is. A script cannot put a value of its choice into such a field to compare with, and an `==` that left hidden fields out would call two tickets of two owners the same ticket.

**The functions of the host that a dialect names for a struct are code of the host.** When one raises, throws or exits, or gives something that it must not give, the run ends with `:check_failed` or `:text_failed`, and the report keeps what happened for the host developer (section 10.4). The message of a check that refuses is shown to the script author as one line of 200 bytes at most. The text form of a struct is a text within the limit `value_bytes`.

**Tested.** The fuzz test of structs (section 12.3) runs scripts that build, change, read, match and hand over structs, and that try what must not work. In the build it is 1,800 scripts, and 60,000 with `mix fuzz`.

### 6.7 Context

```elixir
context caller: text, destination: text, call: MyPBX.Call.t()
```

The context is the set of values that the host gives a run when it starts. A script reads them with `@caller`. They are checked at the door and against their types, they cannot be changed, and they are part of the state of the run, so a stored run carries them along. A name that the dialect does not declare is a compile error with a suggestion.

`Ampule.run/2` takes the values with its option `context:`, as a map or a keyword list with exactly the names that the dialect declares. A name too many or too few raises `ArgumentError`, because that is a mistake in the code of the host. A value that the door or its type refuses does not raise. The outcome is `{:error, error, run}` with the reason `:bad_context` and a message such as `the run cannot start: @attempts must be a whole number from 0 to 10, and the host gave 11`, and nothing of the script has run. The values of a context usually come from data, such as a request or a row of a database, and a host that starts runs from data should not have to rescue. **(B24)**

The values cost a step for every part when the run starts (section 9.2).

### 6.8 Entries

```elixir
entry route(name :: text)
```

With this line, a script of the dialect consists of blocks such as `route "internal" do ... end`. **(P2)**

- The value after the name is the key of the block. It is written out in the script: a text, a whole number or an atom. Each key can be used once.
- **The key has a type that a script can write out: (B88)** `text`, whole numbers, `atom`, atoms that are listed such as `:inbound | :outbound`, or a union of those. The key that a script writes is checked against it when the script is compiled: `the key of a step block is a whole number from -5 to 5, and this is :night`. A whole number needs no range here, unlike a parameter of a command, because the key stands in the text of the script.
- The host starts a run at one block: `Ampule.run(program, entry: {:route, "internal"})`. `Ampule.Program.entries/1` lists the blocks a program has, in the order of the script and in the form that `entry:` takes. A key that is an atom is an atom of the vocabulary, or an `Ampule.Symbol` for a name that the vocabulary does not have, so listing the blocks of a script makes no atom. **(B94)**
- **No block is started when none is named. (B93)** `run/2` without `entry:` raises for a program of blocks, and so does an entry that the program does not have. The message lists the blocks that it has.
- `entry main()` declares a block without a key, which a script has once: `main do ... end`, started with `entry: :main`.
- A dialect can declare several entries.
- A dialect without entries has scripts with a main flow (section 5.8).
- **The name of an entry is written like the name of a function. (B89)** A script writes it before a block, where it could write a call. So it has no `?` or `!` at its end, is no word of the language, and is not the name of a command or of an effect.
- A report names a block by its name and its key, as in `route "internal"`, with a key of more than 40 bytes cut.

Blocks cannot call each other. What two blocks share goes into a function. A call of a block is a compile error, and so is a function with the name of an entry, so `route "internal"` is a block wherever a script has it. **(B90)**

**Not in the trial.** The first proposal of the discussion showed this form as `handler route(name)`. The trial ran scripts with a main flow only.

### 6.9 Events

```elixir
@doc "The caller hung up."
defevent hangup(cause :: atom)
```

An event is something the host can tell a run while the run waits. A script reacts with a handler, `on :hangup, cause do ... end`. The value that comes with the event is checked at the door and against the declared type. A handler for an event that the dialect does not declare is a compile error with a suggestion.

- **An event comes with one value, or with none:** `defevent deadline()`. Several values go into a tuple or a map. Any type of a signature can be the type of the value.
- **A handler takes the value in a variable, or leaves it out: (B86)** `on :hangup, cause do` or `on :hangup do`. A pattern in that place is a compile error. With a pattern, a value that does not match would be an error of the run or an event that nobody handles, and the script says neither. What the value is can be looked at inside the handler, with `case`.
- **A script has one handler for an event at the most.** A second one is a compile error that names the line of the first.
- The names of events join the vocabulary (section 6.5).

Section 8.5 describes what happens when an event arrives. In the first version a handler takes over the run. Handlers that run on the side and return to the wait are declared with `mode: :side` and come later.

### 6.10 Features and limits

```elixir
use Ampule.Dialect                                   # the default set
use Ampule.Dialect, enable: [:regex]                 # the default set and regular expressions
use Ampule.Dialect, features: [:if, :case, :pipe]    # exactly these
```

| Feature | Constructs | By default |
|---|---|---|
| `:if` | `if`, `unless`, `cond` | on |
| `:case` | `case` | on |
| `:with` | `with` | on |
| `:pipe` | `\|>` | on |
| `:fn` | `fn` and `&` | on |
| `:def` | `def` and `defp` | on |
| `:import` | script modules | on |
| `:raise` | `raise` | on |
| `:regex` | `~r`, `=~` and the module `Regex` of the library | off |
| `:bits` | `<<...>>` as a value and as a pattern | off |

Values, variables, patterns with `=`, operators, guards, ranges, the functions of the language such as `length`, calls to commands and effects, the context and text interpolation are always there. **(P10)**

A stored program names the features that its code uses, among them `:with`, `:raise`, `:regex` and `:bits`, and is refused by a dialect that has one of them switched off (section 7.2).

A dialect without `:fn`, `:def` and `:import` has no way to repeat anything, so every script in it ends. That is a property worth having for a language of routing rules.

Further options:

- `library: [String, Map]` limits the library to these modules. Without the option, the whole library of section 5.10 is there. `Regex` is there with the feature `:regex` only, whatever the option says. **(B116)**
- `atoms: :declared` switches script atoms off (section 5.3).
- `limits: [...]` sets the limits for runs of this dialect (section 9.7). The host can set others for a single run.

### 6.11 What a dialect module provides

- **`__dialect__/0`** returns the compiled description, an `%Ampule.Dialect{}`. `Ampule.compile/3` accepts the module.
- **Each command is an ordinary function** of the module with its `@doc` and a generated `@spec`, so it can be called and tested from Elixir.
- **A reference for script authors.** `Ampule.Dialect.reference/1` returns Markdown that lists the context, the entries, the events, the effects and commands with their types and docs, the structs, the features and the limits. The same text is added to the documentation of the dialect module.
- **The names that are written without brackets,** in the form that Elixir's formatter takes as `locals_without_parens`.

### 6.12 What stays the dialect author's part

Ampule cannot see what host code does with a value. These points stay with the dialect author and the host developer.

- **Every argument was chosen by the script author.** Putting one into an SQL statement, a shell command, a file path, a URL or a template needs the same care as any input from outside.
- **An effect can be asked for twice** after a crash (section 8.4). The host must be able to perform it again without harm, using the number of the request.
- **Effects that cost money or reach people need a quota.**
- **No cache may be keyed by values from scripts** unless it is bounded. Memory in ETS is outside the limit of the process: in the trial a process limited to 8 MB put 122 MB into a table and was not stopped.
- **A pattern or a subject from a script must not go to `Regex` unguarded** (section 9.5).
- **A command must be quick.** A command that is stuck in native code that never yields cannot be stopped by anything.
- **Things that live in the host are given to scripts as handles,** not as data that holds process identifiers or references.

## 7. Compiling

### 7.1 From text to program

`Ampule.compile/3` takes the text of a script, a dialect and options, and goes through these stages.

1. **Limits first.** The text must be within the size limit (262,144 bytes in the trial, for a script and its modules together) and must be valid UTF-8. For invalid text the error gives the line and column of the first wrong byte.
2. **Parsing, in a process of its own** with a memory limit and a time limit. Elixir's parser is the first thing that touches the untrusted text, and it needs far more memory than the text is long. As built, the process may take 16 MB and 1,536 bytes for each byte of the text, and 5 seconds and a millisecond for every 50 bytes. A text that needs more is refused with a diagnostic, like a text with a mistake in it: `the script needs more memory to be read than its size allows`, or `the script takes too long to read`. What comes back to the process that compiles is the syntax tree as Ampule reads it, and none of the memory that parsing took. **(B123)**
3. **Script modules.** For every `import` and every call such as `Routing.target(x)`, the loader of the host is asked for the text, which goes through stages 1 and 2 as well, and then for the modules that this text names. The size limit counts the script and its modules together, and a script is built from 16 modules at the most. The text of a module must be one `defmodule` with the name that was asked for.
4. **Compiling.** One walk over the syntax tree resolves every name: a variable becomes a numbered slot, a function an entry in the function table, a call becomes a command, an effect or a library function of the dialect, an atom takes its form (section 5.3). The same walk checks the features of the dialect, the fields of structs, the events and the context names, compiles regular expressions, marks calls in tail position, and notes the place in the text of every node it makes. The functions of the modules are compiled into the same table as those of the script, each with the imports of its own module, so a call into a module is a call like any other. **(B104)**
5. **The result** is a program: a table of numbered nodes with everything resolved.

Every stage is bounded and none of them fails by raising. Whatever the text, the caller gets a program or a list of diagnostics.

Elixir's parser gives no place for a value that is written out, such as a number, a text, an atom or a list. The parser is therefore asked to hand every such value over together with its place (its `literal_encoder` option, with `token_metadata` for the quote that a text was written with), so a diagnostic or a report can point at `2` in `x + 2` and not only at the `+`. **(B19)** A name that is written as `name:` is handed over in the same way, so a mistake in a key is shown at the key. **(B28)** This costs no measurable parse time.

The options of `Ampule.compile/3` are `file:`, the name that diagnostics and reports show for the script; `loader:`, the function that gives the text of a script module (section 5.9); and `limits:`, limits that differ from those of the dialect. They hold while the script is compiled, and they are the limits of every run of the program unless the run is given others (section 9.7). **(B4)**

**Measured.**

- The parser needs roughly 250 to 500 times the size of the text in memory: 16 to 32 MB for a script of 64 KB, 64 to 128 MB for 240 KB. The longest parse over 47 hostile shapes of 240 KB took 187 ms.
- As built, with the limit as the memory of the parsing process and large binaries counted: of 35 hostile shapes of 262,144 bytes, the worst that parses needed 896 bytes for each byte of the text, and the worst that does not, a row of one operator such as `-` or `^`, 1,920, which is 480 MB. The slowest of them took 394 ms. That is not the slowest text there is: the parser takes time with the square of the size for names with dots between them, as in `A.A.A`. It took 1.4 seconds for 80,000 bytes of them and 5.3 for 160,000, and a text of the largest size of that kind runs into the limit on the time of the parsing process after 10.2 seconds. So the limit is what bounds the time of reading, and a text can be written that takes all of it. **(B158)** The syntax tree that comes back took up to 17 MB. A sum of 32,768 numbers is parsed by a process that may have 16 MB when the parsing is done elsewhere, and not when it parses itself. A script of 107 KB that is mostly comments is compiled by a process that may have 1 MB, and parsing it there takes more than 4 MB.
- With `static_atoms_encoder` the parser raises instead of returning an error for invalid UTF-8 and while wording some syntax errors (1,500 of 20,000 random inputs). A second pass in which every name becomes one fixed atom yields the error with its position.
- Of 30,000 random and damaged texts, 7,162 made the first trial compiler raise. In the last trial version none did: 29,222 were refused with a message, 718 compiled and ran, and 60 were refused only by a catch-all that says `this piece of syntax is not part of the language` with the position. The goal for the real compiler is that the catch-all is never reached.

### 7.2 The program

A program is immutable data, an `%Ampule.Program{}`. Any number of runs can use one program at the same time, and it can be stored with `Ampule.Program.dump/1` and read back with `Ampule.Program.load/3`.

| Part | Content |
|---|---|
| `hash` | the identity of the program (7.3) |
| `id` | 32 bytes that cover all of the program, also what the hash leaves out (7.3) **(B124)** |
| `dialect` | the dialect module it was compiled for |
| `file` | the name that diagnostics and reports show for the script |
| nodes, functions, entries, handlers | the code. Opaque to the host. Behind the functions of the script come those of the library that it uses and that are written in the script language (section 5.10), and the code says where they begin and what they are called. It ends in three tables, which have each pattern, each command and each effect of the program once. **(B175)** |
| `modules` | the script modules it was built from, in the order in which the loader was asked: each with its name, its file and the SHA-256 digest of its text |
| `needs` | what it uses from the dialect (7.3) |
| `debug` | for every node its place in the text, the names of variables, the names of functions |
| `warnings` | diagnostics that did not stop the compilation |
| `format` | the version of the stored form |

What a program needs is read off its code: the features whose constructs are in it, among them `:with`, `:raise` and `:bits`, the commands and the effects that it calls, the modules of the library that it calls, the names of the context that it reads, the structs that it names, each with the fields that it uses and whether it builds or changes one, in its nodes, its patterns and its guards, the events that it has handlers for, and the entries that it has blocks of, each with whether those blocks have keys. `unless` and `cond` are code of `if`, and `&` is code of `fn`. A program that was built from script modules needs `:import`, and it needs `:def` only for the functions that the script itself defines. **(B101)** In a stored program those are told apart by their numbers: a function of `fn` is one that a function value names and no call does, and every other function of the script that is not the main flow, a block, a handler or a function of a module is one of `def`. What names a function says nothing in code that somebody may have changed. **(B189)**

**A regular expression is in the code as its text. (B115)** The node of a `~r` holds the pattern and the modifiers. When a program is linked to its dialect, after compiling and after loading, each pattern is compiled to the instructions of the matcher (section 9.5), and a pattern that stands twice in a script is compiled once. The instructions are in a table of the program and not in its nodes: a node and a value of a run have the pattern as its text and its modifiers, and a function of `Regex` finds the instructions in the table by that text. The instructions are not hashed and not stored.

**A program is about as large as a copy as it is in memory. (B175)** A term of the BEAM that holds one piece in many places has it once, and a copy has it once for every place. A program is copied whenever a host sends it, starts a process with it or keeps it in a table. So nothing of a program is in its code in more than one place: its patterns, what the machine needs to call each of its commands, and what a run needs for the request of each of its effects are in tables at the end of the code, and a node has a number. A set of a pattern is in a table of that pattern, and an instruction has its number. The fuzz tests of the compiler hold every program that they compile to this, and those of the machine every run that waits (section 12.3).

**The blocks and the handlers stand beside the code. (B85)** A block is a function without arguments, and a handler is one that takes the value of its event or nothing. The code lists each block with its name, its key and the number of its function, and each handler with its event. The list is part of what is hashed.

**The functions of script modules stand in the table of functions, behind those of the script. (B104)** The code says for each module which functions are its own, and that is part of what is hashed. The names of the modules are not: they are in `modules`, and in what reports need.

**A stored program (B38)** holds the version of its form, the hash, the name of the file, the code with every atom as its name, what error reports need, and the list of its script modules with their files and digests. It does not hold the dialect or the limits. `Ampule.Program.load/3` is given the dialect, and links the code to it as compiling does. The functions of the library that are written in the script language are part of the stored code, as they were when the script was compiled. Those that are written in Elixir are named by the code, and a program that names one that is not there is refused. Since the review of milestone 14 the code behind the code of the script must be what this version of Ampule compiles for the functions of the library that the script calls, or the program is refused with `:library` **(B154)**. So a stored program is read by the version of Ampule that wrote it, and by a later one as long as that compiles the same code for those functions.

Loading a program is a border, like loading a snapshot (section 8.6). The binary is gone through before the VM reads it. A stored program holds 109 atoms: `nil`, `true` and `false`, the kinds of its nodes and patterns, the operators, the words of a segment of `<<>>` and the names of what reports need. Any other atom is refused where it stands, in one text, whether the VM has an atom of that name or not, so the VM is never asked about a name that a stranger chose, and no atom is made. **(B190)** Every node, pattern, clause and function of the code is checked for its form and for what it refers to, and what is written out in it against the limits. Two forms that no script compiles to are refused because the machine does not count them: a list pattern that is a rest and no element, which cost no step, and a node or a function with more parts than a script of the largest size can write, twice `source_bytes` and 1,024, which a call went through in one piece. **(B186)** The hash is made again from the code and compared. The functions of each script module must be functions of the script and no block or handler, and what reports need must name each function with the module that it is written in. A call or a function value that names a block, a handler or the main flow is refused: a run starts at those, and no script compiles to a call of one. **(B106)** What the program needs is compared with the dialect. A program that is refused comes with a reason: `:not_a_program`, `{:format, version}`, `{:damaged, why}`, `:library` or `{:missing, list}`. For a struct, the list has `{:struct, name}` when the dialect does not expose it, `{:field, name, field}` when a script cannot read that field of it, and `{:build, name}` when a script can no longer build it. **(B82)** It has `{:event, name}` for an event that the dialect no longer declares, and `{:entry, name}` for an entry that it no longer declares or whose blocks are now written with a key where the program has them without one, or the other way round. **(B85)** Nothing a stored program holds makes `load/3` raise.

**The hash is not a signature.** Whoever can change a stored program can make the hash of the changed code. What protects the host is the check of the code: code that passes it can do nothing that a script could not do, under the same limits, with one exception that is known. The check does not follow which variables are bound where, so code that was changed can read a variable that has no value, and its run then ends with the error `:internal`, which no script that was compiled can bring about (B155). A host that must know that a program is the one it compiled keeps it where script authors cannot write, or keeps the text and compiles it again.

**Measured** in the trial: a script that compiles in 161 µs is stored in 6 µs as 1,532 bytes and loaded in 37 µs. As built, since the review of milestone 14, loading takes about what compiling takes: 155 against 174 µs for a script that calls `Enum.map/2`, 0.6 ms for both with a script that calls twelve functions of `Enum`, and 22 against 32 ms for a script of 100 KB. Loading compiles the functions of the library that the script calls, to compare them with what the program brings, which is some 50 µs for each, and it checks the shape of the code (B155). Before the review it took half of that or less. So a stored program saves little time. What it is for is the runs that wait: it is their program as it was, when the text has changed or is gone.

### 7.3 Identity

- **The hash covers what the program does:** the nodes, the function table, the entries and handlers, and the names it needs from the dialect. It does not cover places in the text or names of variables. **(P11)** Formatting a script again or changing a comment gives the same hash, and any change of meaning gives another. The same holds for the text of a script module: its functions are code of the program.
- **Compiling is repeatable.** The same text, the same modules, the same dialect and the same Ampule version give the same program.
- **A program lists what it needs from its dialect:** the commands and effects it calls with their number of arguments, the events it handles, the entries whose blocks it has, the structs and fields it uses, the features, the context names, and its atoms when the dialect declares its atoms. When a stored program is loaded, the list is checked against the dialect as it is at that moment. **(P11)** A dialect can therefore grow while runs wait. Taking away or changing something that a stored program uses is reported when the program is loaded, with the list of what is missing.
- **Atoms are stored as names.** A stored program and a stored run keep every atom as its name and give it its form again when loaded. The vocabulary can therefore change between storing and loading.
- **The compiler gives every atom as its name, and the hash is made of that form.** **(B14)** A last pass, linking, gives each name its form in the dialect of the program: the Elixir atom for a name in the vocabulary, a script atom for any other. The same script has the same hash in every dialect, and the code that is hashed holds no atom that comes from a script. Linking can be undone, which is how a program is stored. For that, `:nil`, `:true` and `:false` compile to the same code as `nil`, `true` and `false`, which they are in Elixir. **(B39)**
- **The hash is a SHA-256** over the code in Erlang's external term format, with the version of that format fixed and with the version of the form of the code. The code holds tuples, lists, numbers, text and a fixed set of atoms. It holds no maps, because the order of a map in that format is not fixed. **(B5)**
- **A program has an `id` as well. (B124)** Two programs with one hash do the same, and can differ in everything else: in their dialect, and with it in the code as it runs and in their limits, in the name of their file, and in the places and the names that their reports show. The `id` is a SHA-256 over the hash, the dialect, the file, what reports need and the list of script modules. Whoever keeps one copy of a program for many users of it, as the runner does (section 8.8), knows the program by its `id`. A stored run still names its program by the hash: it can go on with any program that does the same. Making the `id` took 1.7 µs for a script of 13 lines and 0.6 ms for one of 3,000 functions, 1.5% of what compiling them took, and 12 µs more for a dialect of 30 declarations.

### 7.4 Diagnostics

A problem found while compiling is an `%Ampule.Diagnostic{}` with a severity, a message, a suggestion where there is one, the file, the line and the column. `Ampule.Diagnostic.format/1` gives the text with the line of the script and a marker under the place, as in section 4.6. The diagnostic carries that line itself, as `excerpt`, cut to 160 characters, so that it can be shown where the text of the script is not at hand. **(B6)**

- **Suggestions.** For a name that does not exist, the compiler proposes the closest existing one: a variable, a function with its number of arguments, a field of a struct, an event, a context name. The trial uses the Jaro distance with a threshold of 0.8, over at most 500 candidates of at most 64 bytes each.
- **A mistake in a script module** is reported with the module. The diagnostic has the name of the module in `module`, the file that the loader named for it in `file`, and the line of the module in `excerpt`. For a mistake in the script itself `module` is `nil`. **(B105)**
- **A message of Elixir's parser is put into the words of a script.** The parser words its errors for Elixir, some of them at length, and it shows a name in the form in which Ampule handed it over (section 5.3). Ampule keeps the first sentence, makes the parser's hint the hint of the diagnostic, shows names and atoms as the script has them, and gives `syntax error` in place of a message that would still show the inner form. A fuzz test fails when a diagnostic shows any of it. **(B7)**
- **The first version stops at the first error.** `Ampule.compile/3` returns a list, so that a later version can report several errors, and warnings such as a variable that is never used. **(P12)**

Section 10.2 shows more messages.

### 7.5 Cost

**Measured.** A script of 1,718 bytes compiled to 239 nodes in 594 µs. The stored program is 5,322 bytes, of which 2,177 bytes are the information for error reports (9.1 bytes per node). 16 modules with 960 functions in 85 KB compiled in 13 ms.

**A program is never much larger than its text.** The one construct that could make it so was `&name/255`, which stands for a function value with 255 parameters. With a function of its own for each, a script of 73 kB that wrote it 8,000 times compiled to 2 million nodes in 2.2 seconds and 441 MB. Every `&name/255` of a script is now a value of one function, and the same script compiles to 16,000 nodes in 26 ms. **(B52)** The review of milestone 14 found a second one. A function value keeps the variables that its body reads, and one that stands inside another makes the outer one keep them as well: 2,000 variables under 2,000 function values inside each other were 42 KB of text and 4 million kept variables, 65 MB of code. The function values of a script keep no more variables together than the script has bytes, and a script with more does not compile. **(B157)** The tests hold the compiler to a time limit on the largest scripts of each shape that fit under the size limit: a guard of 20,000 operations, a function of 10,000 clauses, a `with` of 10,000 steps, `<<>>` of 50,000 segments. Each takes under 80 ms.

## 8. Running

### 8.1 The machine

A program is a table of numbered nodes. The state of a run is a small value that says three things:

- which node is being worked on, or which value was just produced;
- the variables of the function that is active, as a map from the number of a slot to its value. The variables of its callers are in the frames that return to them. **(B8)**
- the **continuation**: a list of frames that says what remains to be done with the next value. A frame says, for instance, "the second operand of this `+` comes next" or "this call returns to node 214 with these variables".

All of it is ordinary data: node numbers, tuples, lists and the values of the script. Nothing about the script is remembered on the stack of the BEAM. The interpreter can therefore stop between any two steps and hand the state back, and the state can be stored.

- **A step** is one node worked on. Work whose amount depends on the size of a value is charged extra steps (section 9.2).
- **Every call of the interpreter is given a number of steps.** When they are used up, it returns the state.
- **Stopping is exact.** The same program with the same state and the same answers gives the same next state, step for step.
- **An operation of bounded size may overdraw.** The debt is part of the state and is paid first by the next call.
- **A run that owes steps starts no work.** A node is not begun, and a value that comes back to a call, an operator or a pattern that waits for it is not worked on: the run pauses with that value in its state. So a call takes a run no further than its steps and one operation. **(B181)**
- **A run ends at the same place however its steps are given.** A run that has used exactly its steps owes nothing, and works on a value that comes back: that is free, or it is the one operation that takes the run past its steps. A call that was given fewer steps than the run has left can be past its own steps at that place. It goes on with no steps then, as far as a run in one call comes. **(B195)**
- **What one step can cost has a limit,** so a call of 1,000 steps is never long (section 9.2). **(B49)**

**Measured.**

- Stopping after exactly N steps, twice, gave identical states. Running in slices of 1,000 steps had no measurable overhead. Storing and restoring every 100,000 steps gave 57 snapshots of 354 to 728 bytes and no visible overhead.
- Speed in the last trial version, with every check and with the information for error reports: 26 ns per step in a loop of tail calls, 45 ns with calls that are not tail calls, 74 ns in a loop with an effect.
- `fib(27)` took 157 to 180 ms for 5.7 million steps in the first trial version. luerl took 350 to 550 ms for the same function on the same machine.
- While a script looped for 20 million steps on one scheduler thread, another process was never delayed by more than 2 ms. The interpreter is ordinary Elixir code, and the BEAM takes turns as usual.
- In the library as it stands after milestone 2, on the same machine: 25 ns per step in a loop of tail calls (12 million steps in 302 ms), and 21 ns with calls that are not tail calls. A run in calls of 2,000 steps takes the same time as a run in one call. A script of 12 lines compiles in 24 µs, and one of 200 kB with 14,000 variables in 42 ms. The time grows with the length of the script. A test holds the compiler to that with the largest scripts that fit under the size limit, after a first version had taken 1.5 seconds for that script.
- After milestone 3: 20 ns per step in the loop of tail calls (12 million steps in 239 ms), because `==` on two numbers no longer goes through the counted walk, and 21 ns with calls that are not tail calls. A list of 100,000 elements is built and added up in 46 ms (2.1 million steps, 22 ns each). A map with three keys that are script atoms is changed 100,000 times in 46 ms (1.8 million steps, 25 ns each). Compiling takes what it took: 26 µs for the script of 12 lines, 48 ms for the one of 200 kB.
- After milestone 6: 20 ns per step in the loop of tail calls (12 million steps in 247 ms), and `fib(24)` with its 150,049 calls that are not tail calls in 31 ms. Choosing a clause counts what it uses against a limit of its own, which costs two additions for every call and nothing that could be measured.
- The functions of the interpreter's loop call each other at every step, and hand the same five values on. With those at the same places in the arguments of each function, a step takes 24 ns. With one function taking them one place later, a step took 54 ns, because every call then moved every argument. The benchmark of the machine is there to notice this.

### 8.2 The functional interface

The interpreter is used through pure functions. They start no process, send no message and read no clock. That makes scripts testable without processes, and it is the base on which the runner (8.8) is built. **(P13)**

| Function | For a run that | What it does |
|---|---|---|
| `Ampule.run(program, opts)` | does not exist yet | starts a run and runs it |
| `Ampule.resume(run, answer, opts)` | waits | answers the request and runs on |
| `Ampule.signal(run, event, value, opts)` | waits | delivers an event and runs on |
| `Ampule.continue(run, opts)` | is paused | runs on |
| `Ampule.grant(run, opts)` | is paused or waits | adds to its budget: `steps: n`, or `quota: [notify: n]` for an effect |

Each of the first four returns an outcome:

```elixir
@type outcome ::
        {:done, value :: term, Ampule.Run.t()}
        | {:waiting, Ampule.Request.t(), Ampule.Run.t()}
        | {:paused, :slice | :budget | {:quota, effect :: atom}, Ampule.Run.t()}
        | {:error, Ampule.Error.t(), Ampule.Run.t()}
```

- **`:done`**: the script ended. The value has passed the door.
- **`:waiting`**: the script asked for an effect.
- **`:paused`**: the run can go on and nothing is lost. `:slice` means that the steps given to this call with `steps: n` are used up, and the host calls `Ampule.continue/2` when it likes. `:budget` means that the steps for the whole life of the run are used up, and `{:quota, name}` that the run asked for an effect more often than its quota allows. In those two cases the host decides: it adds steps or raises the quota with `Ampule.grant/2` and continues, or it gives the run up.
- **`:error`**: the run ended with an error and cannot go on (section 10).

**Budgets pause, caps fail.** A run that has used up steps or a quota still has its whole state, so a host can look at where it stands and let it go on. A run that reaches a cap on size or depth has asked for something that cannot be done, and ends with an error. **(P14)**

Options: `entry:`, `context:`, `limits:` and `keep_failed:` for `run`, and `steps:` for every function that runs. Without `steps:` a call runs until the script needs the host or its budget is used up. With `keep_failed: true` a run that fails can be looked into and stored (section 10.9). `entry:` names the block at which a run of a program of blocks starts (section 6.8). A program with a main flow takes no `entry:`.

A call that makes no sense, such as answering a run that does not wait or starting at an entry the program does not have, raises `ArgumentError`. It is a mistake of the host developer and not of the script. **(P15)**

For tests, notebooks and simple hosts there is a loop that answers requests with a function **(P16)**:

```elixir
Ampule.run(program, context: context)
|> Ampule.drive(fn
  %Ampule.Request{effect: :lookup, args: [user]} -> {:reply, Directory.find(user)}
  %Ampule.Request{effect: :log} -> {:reply, :ok}
  %Ampule.Request{effect: :ring} -> :park
end)
```

`Ampule.drive/3` answers as long as the function gives a reply and returns the first outcome it cannot advance.

### 8.3 Commands and effects while running

A call to a command is worked off inside the interpreter (section 6.2). A call to an effect ends the call of the interpreter:

1. The arguments are worked out and checked, like those of a command.
2. The quota of the effect is looked at. A run that has used it up pauses here. It keeps the arguments, and goes on from this point when the host has raised the quota. **(B33)**
3. What the run holds is measured (section 8.6). A run that holds more than can be stored ends with the error `:state_too_large`.
4. The request gets the next number of the run: 1, 2, 3 and so on. The number is the count of the requests that the run has made. **(B31)**
5. The interpreter returns `{:waiting, %Ampule.Request{id: 7, effect: :ring, args: [...], savepoint: false}, run}`.
6. The host performs the effect and calls `Ampule.resume/3` with the answer. The answer passes the door and is checked against the type of the effect. It costs the run a step for every part.

An answer that is refused ends the run with the error `:bad_answer` at the place where the script waits, for instance `the answer of the host cannot be handed to a script: :process_identifier`. **(P17)** What was stored before stays valid (8.4). The author of the script is shown that the host gave an answer that cannot be used, and the host developer is shown the answer.

`Ampule.eval/2` has nobody who answers. A script that asks for an effect in it, or goes over a quota, ends with the error `:no_host`. **(B34)**

**Measured.** One resume in the same process costs 0.3 to 0.5 µs on top of the steps of the script. In the library, a request that `Ampule.drive/3` answers costs 0.65 µs on top of the steps around it: a loop of 10,000 rounds takes 2.2 ms, and 8.7 ms when each round asks the host.

### 8.4 Waits, savepoints and starting again

Every wait is a point at which a run can be stored. The dialect says at which waits it is stored, with `savepoint: true` on the effect.

- **The state is stored before the host performs the effect.** After a crash the host loads the snapshot, finds the request in `run.request`, performs it and answers.
- **A savepoint is paid for by what is written.** A run that comes to wait pays a step for every 4 parts of what it holds (section 8.6). At a savepoint the context of the run is written as well, and is paid for in the same way, each time. **(B180)**
- **A repeated request has the same number.** The host uses the identity of the run and the number of the request to make sure that performing an effect twice does no harm.
- **Effects since the last savepoint are asked for again.** A run that starts again from a snapshot repeats what it did after that snapshot. Each effect is therefore performed at least once, and possibly more often.
- **An effect that must not happen twice should be a savepoint.** If the answers differ the second time, the script can take another path, and a number can then belong to another request than before the crash. At a savepoint nothing lies between the stored state and the request, so the repeated request is certain to be the same one.
- **A run that ended with an error can start again from its last snapshot** once the cause is repaired, if the cause was outside the script: an answer of the wrong kind, a command with a bug. A mistake in the script itself will show again, and needs a corrected script and a new run.

The alternative is to keep a journal of all answers and to run the script again from the start against that journal. Eight of the nine durable-execution systems looked at in the investigation work that way. It was not chosen because the cost of starting again grows with the history of the run, and because a snapshot is small here.

### 8.5 Events

A script has one flow. A run is either running or it waits, and **an event is taken only while the run waits**. Between two waits the code of a script runs without interruption, so no two pieces of one script ever run at the same time. Processes stay where the dialect author puts them: inside commands and effects.

An event can reach a waiting run in three ways.

1. **As the answer to the wait.** A timeout or an outcome is an ordinary value: `ring` returns `:no_answer`. The host owns the clock.
2. **Through a handler that takes over.** The wait is dropped, the rest of the flow never runs, and the handler becomes the flow. This is for a hangup, a cancellation, or a deadline on the whole job.
3. **Through a handler on the side.** The handler runs to its end, and then the script is back at the same wait with its variables intact. This is for a key press during a bridged call. It comes after the first version.

```elixir
case ring(uri, timeout: 20) do
  :answered -> bridge(uri)
  :no_answer -> voicemail(uri.user)     # way 1: a timeout is a value
end

on :hangup, cause do                    # way 2: can happen at any wait
  log("caller left: #{cause}")
end
```

- **A handler that takes over cannot see the variables of the flow it replaces,** because that flow is gone. It gets the value that came with the event, and the context.
- **A handler can call effects and wait,** and another event can take over again.
- **A handler that is missing behaves like an empty one.** An event that takes over then ends the run with `nil`. **(P18)**
- **An event that arrives while the run is computing is held** until the run reaches its next wait. The effect of that wait is not started. Holding events is a job of the runner (8.8). `Ampule.signal/4` itself needs a run that waits.
- **There are no parallel branches.** When two things must happen at once, such as ringing two phones or running two preflight tools, one effect does that in the host and the script gets one combined answer.
- **Events are paid from the same budget.**

**Built. (B91, B95, B96)** `Ampule.signal(run, event, value, opts)` takes the name of the event as an atom. The value passes the door and is checked against the type of the event, as an answer is. An event without a value is sent without one.

- **With a handler,** the run goes on in the handler, in the same call and for the steps that the call is given. What remained to be done is dropped, all of it. In its place stands one frame, which names the handler and keeps the place of the wait and up to 5 of the calls that led there, for reports. A run therefore does not grow with the events that it takes. A second event, while the handler waits, replaces the handler in the same way. The value of the last statement of the handler is the result of the run.
- **Without a handler,** the run ends with `nil`.
- **A value that the event does not take** ends the run with the error `:bad_event`, at the place where the script waits. The author of the script reads that the host sent a value that is not what the dialect declares, and the host developer is shown the value and the type (section 10.4). A run is a value, so the one that the host holds still waits: it can be sent the event again, or be answered.
- **An event that the dialect does not declare, and an event for a run that does not wait,** are mistakes of the host and raise `ArgumentError`.
- **An event costs a step for every part of its value,** and one step at the least. The steps, the quotas and the numbers of the requests go on from where they were, so the first request of a handler has the number after that of the wait that was dropped. The handler starts with no call open, and the depth of calls counts from there.

**Measured.**

| Test | Result |
|---|---|
| Hangup while the phone rings | `ring` dropped, handler ran, `voicemail` never ran |
| Hangup arrives while the script is computing | held through 74 more runs of 1,000 steps until the next wait, whose effect was never started |
| Key press during a bridge, and a second one while the first handler was busy | second one held until the first ended; the script was still waiting on the same bridge and finished later with its variables |
| 200,000 key presses against a budget of 1,000,000 steps | 166,666 handlers ran, then the run was stopped |
| Run parked on a review, stored in 141 bytes, deadline delivered in a second Erlang VM that was started separately | handler ran there |
| Event that carries a process identifier, or a list of 300,000 elements | refused |
| 20,000 random scripts with two random handlers each, events at random waits, 8,395 handler runs | no exception, nothing stopped from outside, slowest run 32 ms |

**Tested.** The library has the first row as the test of section 4, the fifth as a test with two Erlang VMs, with a call that rings in place of the review, the sixth as unit tests, and the last as a fuzz test (section 12.3). The second and the fourth row are tests of the runner (section 8.8), which holds an event while a run computes: an event that is held takes the next wait without the host being asked, and a run that is sent events without end is paused when the steps of its life are used up. Handlers on the side come later, so the third row has no test yet.

### 8.6 Snapshots

`Ampule.dump/2` turns a run into a binary, and `Ampule.load/3` turns the binary and the program back into a run. **(P19)** In place of the program, `load/3` also takes a function from a hash to the program with that hash, for a host that keeps several versions.

A snapshot holds the version of its format, the hash of the program, the state of the machine (node numbers, variables, continuation), the context, the counters (steps used, effects asked for), the quotas, the limits and the arguments of the request that is open. It does not hold the program. The host keeps programs by their hash.

**The form. (B37)** Four bytes that say what it is, `AMPR`. One byte for the version of the form. One byte that says whether it is signed. The 32 bytes of the hash. The 32 bytes of the signature, when there is one. Then the state, in Erlang's external term format. A value of a script is written in a form of its own: an atom of either kind as its name, a tuple, a map and a function value each as a tagged tuple with a list, and a regular expression as its pattern and its modifiers. **(B115)** So no atom that comes from a script is in the binary, and no map, whose order in that format is not fixed.

**Why snapshots are small.** The code is referred to by number, so a snapshot holds only values and node numbers.

**Measured.** 74 bytes for a paused loop, 141 bytes for a run parked on a review, 399 bytes for a run that waits inside a function with three variables, one of them a struct.

**The size is checked before a run is written out.** Writing a value out repeats everything that is shared inside it. The state is therefore measured in its written-out form, by the counted walk of section 9.4, and a run whose state is over the limit ends with an error instead of producing a huge snapshot.

**Measured.** A value of 4,000 words in memory became 4.2 MB when written out. A tuple that holds itself twice, 22 levels deep, is 33 MB written out.

**A run that waits can always be stored. (B35)** What a run holds is measured when it asks for an effect, before the request is made: its variables and its calls, as large as they are written out, against the limit `value_parts`. The arguments of the request are measured apart, like those of a command. A run that holds more ends with the error `:state_too_large`. The walk is charged to the run, one step for every 4 parts. A call that is being worked out counts with the nodes that it has still to work on, one part for each: they are a piece of the program and cost nothing in memory, and a copy of the run has them for itself. **(B176)** A run that waits is therefore never larger than the limit when it is written out or sent to another process, and `dump/2` does not fail on it. The alternative is to measure only when a run is stored. A host would then learn that a run cannot be stored after the request has gone out. The price is that a script cannot wait while it holds more than `value_parts`, so a dialect that sets that limit low sets it for waits as well.

**A paused run is measured when it is stored. (B30)** It holds whatever its script was working on. `dump/2` counts first, with a walk that builds nothing, and gives `{:error, error}` with the reason `:state_too_large` for a run that holds too much. The run is as it was, and can go on to a place where it waits. So `dump/2` returns `{:ok, binary}` or that error. It raises for a run that has ended, which is a mistake of the host. A run that failed can be stored when the host asked for that before it failed (section 10.9).

**A text is counted once for every place that holds it.** The walk that measures a run counts what it would write, and a text that two variables hold is written twice. With the default limit of 100,000 parts, at 8 bytes of text for a part, a paused run can be stored while the texts in its variables and in its calls are under 800 KB together. A run in the middle of a search holds the text of the search in the function of the library that searches, and usually in a variable of the script as well. So a search through a text of over about 400 KB cannot be stored while it goes on, and `dump/2` says so with `:state_too_large`. The run is as it was and can go on. Counting and writing a text once is in section 14.

**Measured.** A run that waits with one variable is written out in under 1 µs, as 203 bytes, and read back in 1.3 µs. One that waits with 5,000 rows in a variable is 484 KB, written out in 2 ms and read back in 6 ms. The signature adds 0.4 ms to each.

**Measured.** Under the limit of 100,000 parts, a run that held nested tuples up to that limit was 476 KB written out. Writing it fitted into a process limited to 8 MB of memory, and writing it and reading it back into one limited to 32 MB. Refusing a paused run that holds a tuple of 2^60 parts fitted into 2 MB. Before `dump/2` counted first, a refusal built up to the limit and needed 32 MB.

**Loading is a border.** No script author writes a snapshot: the host stores it and loads it (section 3). `Ampule.load/3` still takes nothing in a snapshot at its word and checks it in full, because what was stored can be damaged, can belong to another program or to the dialect as it was before a change, and can come from a store that the host shares with others. A signature proves in addition that the host wrote it.

- **The binary is gone through before the VM reads it. (B190)** A stored run holds 38 atoms: `nil`, `true` and `false`, the six places at which a run can stand, one of which is where it failed, the 21 kinds of frames, seven marks of values that are written in a form of their own, and one for a value that was left out. An atom of a script and an atom of the host are in it as their names, which are texts. Any other atom is refused where it stands with "it has an atom that no run holds", whether the VM has an atom of that name or not, and a process, a reference, a function and bits that are not whole bytes cannot be decoded. The safe form of `binary_to_term` by itself answered for every name: one that is an atom of the VM was read and went on to the checks, and one that is none could not be decoded. So a refusal told which atoms the VM has, and with them which modules the host has loaded.
- It is then decoded with the `:safe` option. That alone is not enough: in the trial, `binary_to_term` with `:safe` still decoded a callable `&System.halt/0`.
- So everything is checked: the format version, that the hash is the hash of the given program, that every node number exists and is of the right kind for its frame, that every value passes the door (which also puts atoms into their form and checks structs against their shape and the host's check), that the limits are limits (section 9.7), that the counters are numbers within them, and that the whole has no more parts than the limit. The run that is handed back is made anew from what was read.
- **The frame of a block and the frame of a handler are checked like the others. (B91)** Such a frame is the last of what remains to be done, and nowhere else. It names a block or a handler of the program. That of a handler names a wait that is an effect, and at most 5 calls that are calls.
- **A value is checked against the larger of two limits:** that of the run and that of the program. A run holds what its script writes out, which is within the limits that the program was compiled with, and what it makes, which is within its own. The two differ when the host gives one run limits of its own. **(B41)**
- **The context is checked against the dialect as it is now.** A name that the dialect no longer declares is dropped, and its value is not looked at. **(B184)** A name that the program reads must be there, with a value of its type.
- **A regular expression must be one that the program has. (B115)** A snapshot names it by its pattern and its modifiers, and the run gets the one that the program was linked with. So loading a snapshot compiles nothing, and whoever changes a snapshot cannot put a pattern into a run. What a search stands at is a value like any other when it is loaded, and the matcher checks it before it goes on (section 9.5).
- **A compressed binary is refused.** Its size says nothing about the size of what it holds.
- `Ampule.dump(run, sign: key)` adds a signature (HMAC with SHA-256) over the hash and the state, and `Ampule.load(binary, program, verify: key)` checks it first, before anything is decoded. With `verify:`, a snapshot that is not signed is refused as well. Without it, a signed snapshot is read like any other.
- **A struct of the host is stored by the name of its module and the names of its fields, as text. (B81)** It is loaded as the struct that the host has now. The dialect must expose it. The fields are those of its `defstruct` today, and the check of the host is asked again, because its rules may have changed while the run was stored. A struct that was stored with other fields goes to the function that the dialect names as `upgrade:` (section 8.7). The name of a field that the struct no longer has becomes an atom only when the VM has that atom already, which it has when that function names the field. The VM is asked for that atom only for a struct with such a function, and a struct with a stored field of another name is refused in the same words whether the VM has an atom of that name or not. **(B183)** A struct holds no function value, in a snapshot as anywhere.
- **A run can stand with a value in its hand. (B181)** That is where a run pauses that owes steps when a value comes back (section 8.1). The snapshot names the node that the value is for, and `load/3` takes it only when the frame on top is the one of that node.
- **No counter of a run goes beyond 2^60 - 1. (B185)** `load/3` takes no larger one, and a run that was loaded with a counter at that number counts no further: its steps stay there, and an effect that was asked for that often is not asked for again, as at a quota. So what `dump/2` writes of a run, `load/3` takes.
- **A refusal is a value.** `load/3` gives `{:ok, run}` or `{:error, reason}`, with `:not_a_snapshot`, `{:format, version}`, `:bad_signature`, `{:unknown_program, hash}`, `{:damaged, why}` or `{:invalid_struct, why}` as the reason. The last is for a struct that the host does not take as it is now, and its text names the struct. Nothing that a binary holds makes it raise or make an atom. **(B37)**

**What a changed snapshot can do.** A script author cannot change one, so this is no matter of safety (choices 200 and 231). It is what a host has to know that shares its store with others. Whoever can write where snapshots are kept, and has no key, can change counters and values within these rules: give a run more steps, effects that were never counted, or other values in its variables. The limits on sizes cannot be raised that way. A snapshot whose signature was not checked gets those of the dialect at the most, or those that the host names with `limits:` in `load/3` and in the options of a runner, and it owes no more steps than it has used, and no more than one step can cost by its limits. **(B156, B182)** A state that passes the checks can also be one that no run reaches, for instance without a variable that the code reads next. Such a run ends with the error `:internal`. It does not raise, and it stays within its limits. A host that keeps snapshots where somebody else could change them must sign them.

**Why only plain data is in a run.** Native values do not survive being stored. In the trial, values were written to disk and read back in another VM:

| Value | After the round trip |
|---|---|
| Process identifier | decoded as an identifier of the new VM. It pointed at no process, and could match an unrelated one. |
| ETS table, counter, compiled `Regex` | `ArgumentError` on use |
| Reference | still a reference, matches nothing |
| `&String.upcase/1` | still callable |

**Not in the trial:** the full check and the signature. The trial put the values of a stored state through the door when it was read back. It did not check node numbers and frames.

**Tested.** Every bit of a snapshot is turned over in turn, and `load/3` gives a run or a reason each time. A fuzz test changes parts of the state of random runs and lets every run that is accepted go on (section 12.3).

### 8.7 Upgrades

Things change while a run waits, sometimes for weeks. Each kind of change has its answer.

| What changes | What happens |
|---|---|
| The script is edited | A waiting run finishes on the program it started with. The host keeps old programs until no run needs them. Moving a waiting run onto new code is not offered. |
| A script module is edited | The same: the module is part of the program. Runs compiled afterwards get the new text. |
| The dialect gains something | Nothing. Stored programs still load (section 7.3). |
| The dialect loses or changes something a stored program uses | Loading that program fails with the list of what is missing. The dialect author keeps such things until the runs that use them are gone. |
| The dialect loses a name of the context that no stored program reads | A stored run loads without that value. |
| A struct changes shape | Stored state is checked when loaded, with a message such as `SIP.URI: missing :display`. The dialect can name a function that brings the old shape up to date (`upgrade:`, section 6.6). It is handed the struct as a map of the fields that were stored, and what it gives goes through the door and must be that struct. **(B81)** |
| The check of a struct becomes stricter | A stored struct that the check now refuses is reported when the run is loaded, with the reason that the check gives. |
| A struct is no longer exposed | A run that holds one is refused when it is loaded, and a program that names it when that is loaded. |
| Ampule is upgraded | Programs and snapshots carry the version of their format. Before version 1.0 there is no promise. From 1.0 on, a newer Ampule of the same major version reads what an older one wrote. **(P20)** As built, that promise cannot be kept yet for a script that calls a function of the library which is written in the script language: a stored program brings the code of those functions, a version of Ampule that compiles other code for them refuses it with `:library`, and the program that it compiles from the text has another hash, so a run that waits cannot go on with it. What it takes to keep the promise is in section 14. **(B154)** |
| Elixir is upgraded | A stored program does not depend on the parser. The host keeps the compiled programs of waiting runs and does not compile their text again. |

**Measured.** After a module was edited the program had a new hash, and a snapshot from before finished on the old program. A stored run with a struct of an older shape was noticed on loading.

### 8.8 The runner

The functional interface is all a host needs in tests and in a notebook. In production a run needs an owner, and Ampule ships one: `Ampule.Runner`. **(P21)** It does six jobs.

1. **It runs the interpreter in a process of its own** with a memory limit, so that the limit that kills can only hit that process.
2. **It keeps the last known place.** When the worker is killed, the run is reported as failed with the place where it last was seen. It is not started again by itself, because it would do the same again. The last stored state is with the host, which was handed it at the savepoint.
3. **It is the watchdog.** A worker that does not report within a time limit, for instance because a command never returns, is killed.
4. **It holds events** until the run waits. The queue has a maximum length.
5. **It calls the host:** to perform an effect, to store a snapshot, and to tell how the run ended.
6. **It reports** what it does as `:telemetry` events.

```text
supervisor of the host
└── Ampule.Runner        one for each active run: the state of the host, the queue of events, the watchdog
    └── worker           runs the interpreter under the memory limit
```

A host writes a module with callbacks, roughly like this:

```elixir
defmodule MyPBX.CallFlow do
  use Ampule.Runner

  @impl true
  def handle_effect(%Ampule.Request{effect: :lookup, args: [user]}, state) do
    {:reply, MyPBX.Directory.find(user), state}
  end

  def handle_effect(%Ampule.Request{effect: :ring, args: [uri, opts]} = request, state) do
    MyPBX.Calls.ring(state.call, uri, opts, request.id)
    {:wait, state}
  end

  @impl true
  def handle_savepoint(snapshot, state) do
    MyPBX.Store.put(state.call_id, snapshot)
    {:ok, state}
  end

  @impl true
  def handle_outcome(outcome, state) do
    MyPBX.Calls.finished(state.call, outcome)
    {:stop, state}
  end
end
```

The answer to a request that waits comes later through `Ampule.Runner.reply(runner, request_id, answer)`, and an event through `Ampule.Runner.signal(runner, :hangup, cause)`. The callbacks as they were built are in a table further down. The jobs above and the rules below were fixed before.

- **A parked run needs no process.** After a savepoint the host can stop the runner, and start one again from the snapshot when the answer is there.
- **The worker never ends with a reason that holds a value of the script** (rule 5 in section 9.8). The runner reads only a fixed set of reasons. As built the two are linked, and the runner traps exits.
- **Values are checked in the process that sends them.** `reply` and `signal` run the door in the calling process, so that an oversized value never reaches the mailbox of the runner.
- **The program is not copied for every piece of work.** The runner keeps the programs that are in use in storage that all processes share (`:persistent_term`), and a worker lives as long as its run is active. Taking a program out of that storage makes the VM look through every process, so it is done seldom and for several programs at once. The storage has a bound, and a program that it has no room for is copied. **(B130)**
- **How many runs are active at once is the host's decision.** An active run costs two processes. A parked run costs none.

**Measured.** Starting a process for one resume and copying the program into it cost 5.5 µs for a program of 21 nodes, 33 µs for 609 nodes (58 KB in memory), 245 µs for 4,809 nodes (457 KB) and 1.1 ms for 19,209 nodes (1.8 MB). With the program in shared storage it cost 3 µs whatever the size. In the same process a resume costs 0.3 to 0.5 µs.

**Not in the trial:** the runner as a module. The trial has its parts as test drivers: the process with a memory limit, the watchdog, the budget for the life of a run, the quotas and the queue of events.

**The runner as built. (B125)** A module of the host has these callbacks. `use Ampule.Runner` makes it a child that a supervisor can start, with `restart: :temporary`.

| Callback | It is given | It answers |
|---|---|---|
| `init/1` | the second argument of `start_link/3` | `{:ok, state}` or `{:stop, reason}`. A module that uses `Ampule.Runner` has one already: the argument is the state. |
| `handle_effect/2` | the request | `{:reply, answer, state}`, `{:wait, state}`, `{:park, state}` or `{:stop, reason, state}` |
| `handle_savepoint/2` | the run as a binary | `{:ok, state}` or `{:stop, reason, state}`. Optional: a run of a module without it is not written out at its savepoints. |
| `handle_failed/2` | a run that ended with an error, as a binary | `{:ok, state}`. Optional: a run of a module without it is not written out when it fails (section 10.9). |
| `handle_paused/2` | a run that has used up a budget, as a binary | `{:ok, state}`. Optional, in the same way. |
| `handle_outcome/2` | `{:done, value}`, `{:error, error}`, `{:paused, :budget}` or `{:paused, {:quota, effect}}` | `{:stop, state}`, and for a run that is paused also `{:grant, grants, state}` with what `Ampule.grant/2` takes |
| `handle_info/2` | a message that the runner does not know | `{:noreply, state}`, `{:reply, request_id, answer, state}`, `{:signal, event, value, state}`, `{:park, state}` or `{:stop, reason, state}`. Optional. |

The functions are `start_link/3` and `start/3`, `reply/3`, `signal/3`, `park/2`, `snapshot/2` and `info/1`. A start takes these options, and those of `GenServer.start_link/3`:

| Option | Default | What it is |
|---|---|---|
| `:program` | must be given | the program of the run |
| `:context`, `:entry`, `:limits` | | for a new run, as `Ampule.run/2` takes them |
| `:snapshot` | | a run to take up, in place of the three before |
| `:sign`, `:verify` | | the key that the runner signs its snapshots with, and the key that the snapshot of the start must be signed with |
| `:memory` | 64 MB | the most that the worker may take (section 9.3) |
| `:watchdog` | 2 s | how long the worker may work without a report, or `:infinity` |
| `:slice` | 100,000 steps | after which a worker that is working reports. They take 2 to 3 ms. |
| `:max_events` | 32 | the events that the runner holds for a run that is working |
| `:metadata` | `%{}` | goes into every telemetry event |

- **The worker holds the run, and the runner never does.** A run that is paused holds values that nobody has measured (rule 1 in section 9.8). The worker reports with small messages: that a slice is done, with the steps and the number of the node where the run stands; that the run waits, with the request, which has passed the door; that it has ended, with the value, which has passed the door, or with the error, which is text. The runner keeps the last place for the report of a run that it loses, and no state of the run. Whatever is raised in the worker is caught there and reported as one atom, the run ends with the error `:internal`, and the worker ends normally. The two are linked, so that neither outlives the other, and the runner traps exits.
- **A run that is lost ends with one of three errors. (B126)** `:out_of_memory` when the worker was killed, `:stalled` when the watchdog ended it, and `:worker_failed` when it ended in any other way. Their report has the place where the run stood when its worker reported last, and no variables. For a run that stood inside a function of the library, that is the call of the script into the library **(B171)**. The VM says `killed` for a worker that went over its limit, and says the same when another process kills it, so that is `:out_of_memory` as well. The watchdog is a timer of the runner that looks at the time of the last report. A run that waits is not watched.
- **A snapshot of the start is read by the worker,** under its limit, and `start_link/3` waits for it. One that is no run of the program gives `{:error, {:snapshot, why}}` with the reason of `Ampule.load/3`, or with `:failed` for a run that failed and was kept (section 10.9), and no callback but `init/1` has run. A run that is taken up asks `handle_effect/2` again for the request that it waited for, with the same number. So a host that parks runs makes its effects safe to ask for twice.
- **A savepoint comes before its effect.** At a wait for an effect with `savepoint: true` the worker writes the run out and sends the binary with its report. `handle_savepoint/2` is given it before `handle_effect/2` is asked, and before an event that the runner holds takes the wait. **(B127)** So what the host has stored is a run that waits for that request, whatever happens next.
- **Parking.** `{:park, state}` from a callback ends the runner at once, and the run is what the host stored last. `park/2` asks from outside, for a run of any dialect: a run that waits is written out by its worker now, a run that is working when it next waits, and the caller gets the binary as the runner ends. A run that ends first gives `{:error, :ended}`. Events that the runner holds at that moment are not in the binary. They are lost with the runner, and telemetry tells of each.
- **Snapshots to look into.** `handle_failed/2`, `handle_paused/2` and `snapshot/2` give a run as a binary at a place that is no savepoint. Section 10.9 has them.
- **Events.** A run that waits takes an event at once, and its request is given up. No callback tells the host of that: the host gave the event itself, and the telemetry event of the effect ends with `answered: false`. **(B128)** A run that is working has its events held, 32 at the most, and `signal/3` gives `{:error, :full}` for one more. At the next wait the first of them takes it, and `handle_effect/2` is not asked for that request. An event that the run did not come to is reported by telemetry with `taken: false` when the runner ends.
- **The door is in the process that sends.** `reply/3` and `signal/3` ask the runner which program and which limits the run has, read the program from the shared storage, or ask the runner for what the check needs where the program is not stored, which is what the dialect shares and not the program **(B179)**, check the value in their own process, and send the runner what the check gave: the value as a script holds it, or a refusal of a few words. A value that is refused ends the run with `:bad_answer` or `:bad_event`, as it does with the functions of `Ampule`. What a callback answers is checked in the runner, where it already is.
- **A runner that is gone gives `{:error, :not_running}`.** `reply/3`, `signal/3`, `park/2`, `snapshot/2` and `info/1` do not exit for it: an answer that comes after a call was hung up is no mistake of the host.
- **Other messages.** With `handle_info/2` the host is given what the runner is sent, such as the result of work that `handle_effect/2` started or a timer for a deadline, and the exits of the processes that the runner is linked to. Without it, such an exit ends the runner unless its reason is `:normal`, and any other message is logged and dropped.
- **A run that waits gives its memory back.** A runner hibernates after a second without a message, and a worker that has waited for a second collects its garbage.
- **Telemetry.** `[:ampule, :runner, :start]` and `[:ampule, :runner, :stop]`, with how the run ended and its steps; `[:ampule, :runner, :effect, :start]` and `[:ampule, :runner, :effect, :stop]`; `[:ampule, :runner, :savepoint]` with the bytes; `[:ampule, :runner, :kept]` for a run that failed or is paused, with the bytes and whether it could be written; `[:ampule, :runner, :event]` with how long the event was held and whether it was taken. The metadata has the runner, the module of the host, the hash of the program and what `:metadata` gave. The page of `Ampule.Runner` has the table.

**The storage of programs, as built. (B129, B130)** Ampule is an OTP application with one process, which looks after a small ETS table: a row for each runner with the `id` of its program (section 7.3), and a row for each program that is stored. A runner that starts puts its program into `:persistent_term` under that `id` unless it is there already, and works with the stored one from then on. The worker is started with it, and `reply/3` and `signal/3` read it, so no process has a copy. The process looks through the table once a minute. A program that had no runner at two looks in a row is on its way out, and stays when a runner claims it before it has gone. The programs on their way out go one at a time, a second apart unless the host sets `shared_pace:`: taking one out makes the VM look through the memory of every process, which was measured as 0.2 ms of processor time for each megabyte that the processes hold. The table belongs to the application and not to the process, so a process that is started anew finds what is stored and who uses it. **(B170)**

The room of that storage is bounded, because the room of the VM for it is. The VM keeps such terms in an area of a fixed size, 1 GB unless it is started with another (`+MIscs`), and a VM whose area is full ends: `literal_alloc: Cannot allocate 1048576 bytes of memory (of type "literal")`. A first version of the storage had no bound, and the fuzz test of the runner ended its VM that way, with some 6,000 programs in 39 seconds. A program that is taken out is freed some time after `:persistent_term.erase/1` has returned, when the VM has gone through its processes. So the process that owns the table gives out the room as well. A program is stored when the storage has fewer than 10,000 programs, or than the host sets with `shared_programs:`, when the bytes of the stored programs, of those that were taken out since the last look, and its own are within 256 MB, or within what the host sets with `config :ampule, shared_bytes:`, and within a quarter of the area, and when the area of the VM stays half empty by what the VM says of it. Where the VM does not say how full its area is, nothing is stored. **(B170)** A program counts as the bytes of a copy of it and, for each of its texts that the VM keeps outside of the term, the bytes of the text and 64 more: a copy has eight words for such a text and not the text. **(B178)** A program without room is not stored. Its runner and its worker then have a copy each, the run works as any other, the event `[:ampule, :programs, :full]` tells of it, and the next look comes within a second. The one who starts the runner hands the program over once, inside the run. A program that is larger as a copy than `:memory` lets a worker be is not copied at all: its run ends with `:out_of_memory` as soon as the runner has started, and a snapshot is refused with `{:snapshot, :out_of_memory}`. **(B179)** The room is one for all the runners of the VM, and who comes first has it: a script author who fills it makes the programs of others copies (threat model, section 6).

**Measured, as built** (`bench/runner_bench.exs` for the runs).

- A program of 18,002 nodes takes 1.75 MB. Putting it into the storage took 0.7 to 1.0 ms. Sending it to another process from there took under a microsecond and left the heap of that process at 1,864 bytes. Sending a copy took 1.1 ms and 2.5 MB.
- Taking a program out while 200 processes had it copied it into each of them: 196 MB. That is why a program stays while it has a runner. An erase with 20,200 processes alive took 0.6 ms. 150 programs of 2.4 MB each, taken out among 2,000 idle processes, were freed 200 ms later. What the VM says about its area with `:erlang.system_info({:allocator, :erts_mmap})` is counted in pieces of about 10 MB.
- 10,000 runs that wait for an answer: 13 to 17 µs to start each, 20.5 KB of memory for a run that has just come to its wait, and 8.5 KB two seconds later, for both processes together. The numbers are the same for a program of 15,046 nodes, which takes 2 MB. 40,000 runs, started by 16 processes, all waited after 66 to 69 ms.
- From the answer to the end of such a run: 8.4 to 9.4 µs. `1 + 2` in a runner took 8.3 µs, and 0.61 µs with `Ampule.run/2`. A call of a dialplan that is started, answered and over took 20.9 µs.
- A script that builds a list without end, and a command that takes 100 MB, ended as `:out_of_memory` within 342 ms at the most. The VM grew by 17 MB at the most under a limit of 16 MB, and by 70 MB under 64 MB.

## 9. Limits and safety

### 9.1 What is promised, and on what it rests

The promises are of four kinds, and it matters which is which.

**Holds because of how Ampule is built.** No bug in a library function can undo these.

- A script can call only the commands and effects of its dialect. Script text is data for Ampule's interpreter and is never turned into BEAM code.
- No name in a script becomes an atom of the VM.
- The count of steps is exact, because the interpreter counts its own work.
- A run is plain data and can be stored wherever it waits.

**Holds as far as the implementation is right.** These are what the tests of section 12.3 are for, and where sandboxes usually fail.

- Every operation is charged for the size of its work, and no single step takes long.
- Every value is measured before it is built.
- The compiler and the interpreter never fail by raising, whatever the script.
- A snapshot is checked in full when it is loaded.

**Rests on the dialect author and the host.** Section 6.12 lists these.

- Commands are trusted code.
- Effects have quotas where they need them, and can be performed twice without harm.
- Snapshots are kept out of the reach of script authors, or are signed.

**Is not covered.**

- **It is one shared VM.** A command that asks for a single allocation which the operating system refuses aborts the whole VM. Scripts from hostile strangers belong on a separate node or in a container with limits of its own.
- **Native code that never yields cannot be stopped,** neither by the watchdog nor by anything else in the VM.
- **It is not a proof.** In the trial, random scripts found six holes in an interpreter that had already been hardened by hand. In milestone 14, reading the library function by function against the rules of section 9.8 found sixteen more places where a call did more work than it charged, or work that no limit held, which thirteen milestones of fuzz tests had not found, and looking at how a map finds a key found one more that is older than all of them (section 9.9). The fuzz tests are therefore part of the product, the threat model says what was looked at and what was not (`docs/threat-model.md`), and a review by somebody outside comes before Ampule faces hostile input.

### 9.2 Processor time

The interpreter counts steps. Three budgets and two caps are built on that count.

| Limit | Bounds | When it is reached |
|---|---|---|
| Steps of one call (`steps:`) | how long the host's process is busy | the run pauses, reason `:slice` |
| Steps of the whole life of a run | everything a run ever does, across all waits and events | the run pauses, reason `:budget` |
| Quota of an effect | how often one run can ask for it | the run pauses, reason `{:quota, name}` |
| Depth of calls | nesting of calls that are not tail calls | script error |
| Size of whole numbers | the cost of arithmetic | script error |

- **The budget for the whole life is the real limit.** The steps of one call only decide when the host gets its process back.
- **Work that grows with a value is charged by its size.** That includes the interpreter's own measuring: the size check before a command is called, comparing two texts, a map with text keys.
- **No single step may take long.** A fuzz test fails when one call of bounded steps takes longer than a time limit.

The charges as they are built **(B9)**:

| Work | Steps |
|---|---|
| One node of the program | 1 |
| Joining text with `<>`, and a text with values in it | 1 more for every 16 bytes of the result |
| Ordering two texts with `<` and its relatives | 1 more for every 8 bytes of the shorter one |
| Comparing with `==` and `!=` | 1 more for every part that is looked at (section 9.4). Two texts of different sizes cost 1, whatever their sizes. An entry of a map costs 1, and 1 for every 16 bytes of a key that is a text or a script atom. Two maps of more than 32 entries cost 1 more for every 8 entries, once, when the walk comes to their first long key (section 9.9). **(B162)** |
| A clause that is tried and does not match | 1 more, and 1 for every 4 parameters: it may have bound all of them before it failed **(B159)** |
| A pattern | nothing for a variable, `_` and a value that is written out, except 1 for every 64 bytes of a text; 1 for every element of a tuple, a list or a map that is looked at; 1 for every `=` inside a pattern; for a pinned variable and for a name that stands a second time, the parts that the comparison looks at. The compiler makes one text of the texts that follow each other in front of `<>`. Code that was stored and changed can have several, and each after the first costs 1. |
| A key of a map that is a text or a script atom, wherever a map is made, changed, read or matched | 1 more for every 16 bytes |
| A long key, where a map of 64 entries or more is read, matched or changed with it (section 9.9) | 1 more for every 16 entries of the map, and as much again for every 512 bytes of the key. Twice that where the map is changed. Nothing for the entries of a map that is written out. **(B138)** |
| A map that gets its 33rd entry, or goes back to 32 | 1 more for every entry, and for every 16 bytes of its keys: the BEAM makes the map anew in its other form **(B145)** |
| `++` | 1 more for every 4 elements of the list on the left, which is the one that is copied |
| Making a function value | 1 more for every variable it keeps |
| The result of a run on its way to the host | 1 for every part (section 9.4) |
| A call of a command | 1 more for every part of the arguments, what the command says it costs with `cost:`, and 1 for every part of the result. A result that is refused as too large is charged the limit `value_parts`, which is the most that was walked. **(B29)** |
| The context of a run | 1 for every part of its values, when the run starts **(B29)** |
| A call of an effect | 1 more for every part of the arguments, as for a command, and 1 for every 4 parts of what the run holds where it waits (section 8.6) **(B35)**. At a savepoint the parts of the context count with what the run holds. **(B180)** |
| The answer of the host | 1 for every part |
| A guard | 1 for every operation, `and`, `or` and `when` in it that is worked on, and what the operation costs by size, as it does outside a guard. A tuple, a list or a range that is written out in it costs 1, and 1 for every 4 of its parts. **(B159)** |
| `cond` | 2 for every condition that does not hold |
| `length` | 1 more for every 8 elements. The walk is one piece of work, so a list whose walk costs more than one step may, one of more than 8 times that limit in elements, is the error `:too_much_work`, as for the walks of the library. **(B159)** |
| `in` on a list, and `--` | 1 more for every element that is compared. `in` on a range costs nothing more, unless its numbers have more than 1,024 bits (below). `--` stops where nothing is left on the left, so it goes through nothing without comparing. **(B174)** |
| `value[key]` on a list of options | 1 more for every 4 entries that are looked at, and `:too_much_work` behind 4 times the limit for one step in entries **(B159)** |
| `===` and `!==` | as `==`, and for two texts 1 more for every 8 bytes |
| `<<>>` as a value | 1 more for every segment, and for every 16 bytes of the result |
| `<<>>` as a pattern | 1 for every segment, and 1 more for every 64 bytes of a whole number that is read |
| A function of the library that is written in Elixir | what its page says, by the size of what it is given and of what it makes: for most of them 1 for every 2 to 16 bytes of a text, or 1 for every 1 to 8 elements of a list. Putting n values in order costs about n / 4 times the number of times that n can be halved, and more for texts by their bytes. Listing a map costs putting its keys in order. **(B70)** Whole numbers that do not fit in a word, where a call makes them out of a range, cost 1 for every 64 bytes, as the elements of a list do. **(B192)** Going through the characters of a text that is not valid UTF-8 costs 2 for every byte, and a split that leaves out empty pieces 1 more for every byte that the pattern took. **(B201)** |
| Work on a whole number of more than 1,024 bits, in a dialect that allows one **(B193)** | `+`, `-`, the other sign and `abs`: 1 more for every 128 bytes of the longer number. `*`: that, and 1 for every 8,192 in the product of the bytes of the two numbers. `div` and `rem`: 1 for every 128 bytes of the first number, and unless the second fits in a word, 1 for every 4,096 in the product of the bytes of the first number and those of the quotient. `in` with a range divides by its step, and costs the same. `#{}`: what `Integer.to_string/1` costs. A function of the library: 1 for every 128 bytes of such a number that it is given, and two divisions for a range of them. Putting such numbers in order: by the bytes that are compared. |
| A function of the library that is written in the script language | the steps of its code, 10 to 18 for every element that it hands to the function it was given |
| A search for a regular expression | 1 for every instruction of the pattern that the matcher looks at: a few for every character of the text, and more for a pattern with many ways to match. A question to the engine about a character beyond ASCII costs 32, 1 more for every range of the set and 24 more for every letter such as `\w` after the first, and for a set that is asked without regard to case 1 for every 16 characters of each of its ranges, 300 for a range at the most. A question is asked once for a character: the copies of a set that a count makes find the answer for 1, and 1 for every 32 bytes of the question. Setting a search up costs 1 for every 128 instructions of the pattern and for every 64 places that it keeps. The search goes on in pieces of 16,384 at the most, with a few steps of the script language between two (section 9.5). **(B113, B144, B160)** |

An operation is charged when it is done, so the count can go below zero. The run then pauses before the next node, and before a value that comes back is worked on, and the next call pays what is owed (section 8.1). **(B181)**

**What one step can cost has a limit. (B49)** A run pauses between two steps and not inside one. Most steps do one thing, and that thing has a limit of its own: a comparison stops at `compare_parts`, a text at `value_bytes`. Two kinds of step do as many things as a script writes into them. Choosing a clause tries patterns and guards one after the other, for a `case`, a `with`, a `=` or a call. And a map that is written out is made or changed with all its keys at once. A script decides how many comparisons stand in one choice and how large the values are that each of them walks, and the product of the two is not bounded by any limit for a single comparison.

So what one choice costs, all the patterns and guards that are tried between two steps, counts towards one limit: the parts of one comparison and the bytes of a script, which is 562,144 steps with the defaults. A choice also does work that does not grow with any value, at most a step for every two bytes of the script. The second half of the limit is there for that work, which must never reach the limit by itself: a function of 10,000 clauses is chosen from at 10,000 steps, whatever `compare_parts` is set to. Where the cost grows with a value, at a pinned variable, a name that stands twice, a key, a segment of bytes or an operation of a guard, the work stops once the limit is used up, and the run ends with the error `:comparison_too_large`. The keys of one map that is written out are held to the same number. The limit is looked at between two pieces of work, and the last piece can be a comparison of `compare_parts` by itself: so the most that one choice takes is the limit and one comparison more, 862,143 steps with the defaults, which a reviewer measured as 8.3 ms. The alternative is a choice that can pause between two clauses, which is in section 14.

The list on the left of `++` can have as many elements as fit into the limit for one value at 16 bytes each, which is 65,536 with the default. A longer one is a script error, so that no single operation copies more than that limit. **(B18)**

**One call of the library is one step. (B60)** A function of the library that is written in Elixir runs from start to end between two steps, like the choice of a clause. So it is held to the same limit. It works out what its work costs before it starts, and work over the limit for one step is the error `:too_much_work`. It makes or copies 65,536 elements at most, as `++` does, and more is the error `:list_too_large`. Whole numbers that do not fit in a word count by their bytes there, where a call makes them out of a range: 8 bytes and its own for each, beside the 16 of its element, so one call makes 6,898 numbers of 1,024 bits and no more. A list of 65,536 such numbers was 10 MB, and 60 of them were 606 MB that a run held after a million steps. **(B192)** Both are refused before the work is done: asking for a list of a billion numbers costs under 20,000 units of the VM's own count of work. Two functions find out what they are given only by going through it, `List.flatten/1` with the lists inside a list and `Enum.join/2` with its pieces. They stop when they have done the work of one step, and a call that is refused is charged the work that it did. So the steps of a run can go over its budget by what one step may cost, as they can with a comparison. The functions that are written in the script language pause like any script code. They hold the list that they are given or that they build to the same 65,536 elements, except where a range is counted through (section 5.10). The alternative, a function in Elixir that can pause in the middle of its work, is in section 14.

**The price of a function is set by the time it takes. (B70)** A step of the library must not take much longer than a step of a script, which is about 30 ns on the machine of the measurements. Each function that is written in Elixir was called with the largest and the most awkward values that the limits allow: a megabyte of text of eleven kinds, among them text without a letter of one byte, text of one character with thousands of accents, and nothing but spaces; lists of 65,536 whole numbers, floats, both mixed, and texts; maps of 30,000 and of 65,536 entries. Each call ran in a process of its own, because a call that makes much garbage is several times slower in a process that holds other large values. Where a call took more than about 100 ns for a step that it charged, its price went up or its work was done another way. A test repeats the measurement in every build (section 12.3).

**Above 1,024 bits a whole number costs by its size. (B193)** A dialect can raise `integer_bits` to 65,536, and a number of that size has 8 KB. Work on it cost a step, as work on a small number does: `rem`, `div` and `*` took 10 to 15 µs for a charged step, writing such a number into a text 0.5 to 1.5 µs, and counting a range of such numbers 15 to 21 µs. The prices are in the table above. A run knows from its limits, and from the limits that its program was compiled with, whether it can hold such a number. A run that cannot looks at no size, and a number of 1,024 bits or fewer costs what it cost, with any limit. Measured at 65,536 bits, in ns for a charged step, before and after: `rem(a, b)` 10,121 and 6, `b * b` 5,215 and 11, `-a` 482 and 10, `#{a}` 523 and 27, `Enum.count/1` of a range 15,381 and 3, `Enum.max/1` of a range 21,718 and 4. The slowest division, by a number of 2 to 7 words, takes 0.95 ms and costs 16,436 steps where it cost 3. The price of a division is one rule for all of them, and charges a division by a number of 64 bytes or more 10 to 100 times its work. At the default limit the prices are as they were: a call that counts a range of numbers of 1,024 bits takes 0.2 to 0.6 µs for its 2 to 6 steps, which is item 23 of section 6 of the threat model.

**Measured.**

- Before one step had a limit, a guard that asked `x in list` 2,000 times for a list of 100,000 elements kept one call of 1,000 steps busy for 2 seconds, and charged it 200 million steps. A `case` of 2,000 clauses that each pinned a list of 50,000 elements took 0.8 seconds, and so did one pattern with 2,000 pinned variables, which had been possible since milestone 3. A map that was changed with a key of 1 MB written 2,000 times took 0.8 seconds. A script of the largest size can write each of these ten times as often. With the limit, the longest call of 1,000 steps over all these scripts takes 7 ms and 660,000 steps.
- With 1,000,000 steps, a function that calls itself, a function value that calls itself, and two functions that call each other were all paused at the budget after about 20 ms. The stored state was 74 bytes for the named functions, still 74 bytes after 5 million steps, and under 200 bytes for the function value.
- With a fresh budget at every resume, a loop with an effect in it was still running after 20,000 effects. A budget for the life of the run stopped it at 1,000,000 steps, and a quota stopped it after 50 calls of `notify`.
- Recursion that is not a tail call reached 166,666 nested calls and 5.3 MB of state within 1,000,000 steps. Hence the cap of 10,000.
- Before the interpreter's own measuring was charged, one call of 100,000 steps took over 2 seconds. Afterwards, over 60,000 random hostile scripts and 10.5 billion steps, 99.4% of such calls took under 5 ms and the longest 17 ms.
- Without a cap on whole numbers, repeated squaring kept one call busy for up to 390 ms, and `Integer.to_string/1` took 459 ms on a number of 1.6 million bits. With the cap of 1024 bits both are gone.
- For comparison: luerl's sandbox with a limit of 100,000 reductions stopped a loop after about 30 million, and the state was lost.
- The library, before its prices were set by the worst value: `String.first/1` on a text that is one long character took 40 ms for 1 step, `String.slice/2` with a range took 122 ns for every byte, `String.at(text, -1)` 113 ns, and `String.capitalize/1` 71 ns. Afterwards the slowest calls are `String.split/1` on 1 MB of spaces at 95 ns for a charged step and `String.length/1` on Korean text at 93 ns. Text in Chinese costs 62 to 69 ns for a step, which is about twice what text with ASCII letters in it costs. Those figures are of calls in a process that holds nothing else, and a run that holds much is slower (choice 201). The case of a text is changed in 10 ns for a byte. 65,536 whole numbers are put in order in 4 ms, floats in 7 ms, both mixed in 12 ms, and 65,536 short texts in 14 ms. Every function on lists, maps and numbers stays under 48 ns for a charged step.

### 9.3 Memory

Memory is limited in two layers, and both are needed.

**The first layer refuses before allocating.** Every operation that can make a large value knows the size of its result from the sizes of what it is given: joining texts, repeating a text, building a list, arithmetic on large numbers, the captures of a regular expression, every library function. It checks that size against the limit for one value before it builds anything. A script that asks for too much gets a script error, and the process stays alive. The caps on the depth of calls and on the size of the state at a wait belong to this layer too.

**The second layer is the memory limit of the process** that runs the interpreter (`max_heap_size`). It catches what the first layer misses. It has four properties that shape the design.

- **It counts large binaries only with `include_shared_binaries: true`.** Without that option a text of 128 MB was built under a limit of 8 MB.
- **It is checked only when the process collects garbage.** The interpreter therefore forces a collection after it has made a large value.
- **It kills.** It cannot pause a run. That is why the interpreter runs in a process of its own (section 8.8).
- **It cannot stop a single allocation that the operating system refuses.** That aborts the VM. It can only happen inside a command, which is why whole-number parameters must have a range (section 6.2).

Further rules:

- **The caps of the first layer must add up to well below the process limit.** With a process limit of 8 MB, 5 to 9 of 30,000 random scripts were killed by the limit instead of getting an error. With 32 MB none were.
- **A slice of a binary is copied at the door.** In the trial a slice of 65 bytes kept the 100 MB binary it came from alive. That holds on the way out as well: a text that keeps more than twice its own size alive is copied when it leaves a script as a part of a result or of an argument (section 9.4). **(B167)**
- **`<>` copies its two texts into one of their size. (B169)** The BEAM's own way to join two binaries makes one that can grow, of 256 bytes at the least and outside the heap of the process, and a collection goes through each of those. A run that held 80,000 short texts made with `<>` took 196 ns for a step of an empty loop, against 25. Joined by copying, a short text is in the heap, and that run takes 35 ns for a step.
- **Storing costs memory in the process that does it,** in proportion to the limit `value_parts`: up to 32 MB for writing a run of 100,000 parts and reading it back (section 8.6). A process limit leaves room for that, or the run is stored by another process than the one that is limited.
- **Elixir's functions for text are not called on a whole text where they need many times its size. (B65, B66, B67)** `String.upcase/1` and `String.downcase/1` needed 51 to 72 bytes of memory for every byte of the text, which is 51 MB for a text of 1 MB. The functions that go through a text character by character needed 12 to 50 bytes for every byte of one character, which is 20 MB for a letter under 290,000 accents. `Float.parse/1` needed 57 bytes for every digit, which is 14 MB for 250,000 digits. So the library changes the case of a text in pieces of 4,096 bytes. That gives the same text, because the other case of a letter does not depend on the letters next to it: no code point of Unicode has one that does in Elixir, and 200,000 random cuts gave no difference. In text that is not valid UTF-8 Elixir takes the byte behind some wrong bytes for a part of them, so a piece ends behind a whole character where it can (choice 143). `String.capitalize/1` gives its first piece to Elixir's function and the others to `String.downcase/1`. A character of 4,096 bytes or more is refused by the functions that count characters: `String.length`, `slice`, `at`, `first`, `last`, `reverse`, `capitalize`, the two that pad, and `split` and `replace` with an empty pattern. The check costs little: two ASCII letters next to each other are two characters, unless they are a carriage return and a line feed, and where 4,096 bytes have no such pair, Elixir finds the last character in them. `Float.parse/1` reads a number of 1,024 bytes at most. A float has 17 digits that count, and the longest that Elixir writes out in full has 325. The line of a script in an error report and the text in a diagnostic are cut by their bytes before their characters are counted.
- **A call of the library needs memory for a moment, and the process limit leaves room for it. (B72)** With the default limits, the calls that need most ran in a process limited to 28 MB and not in one limited to 24 MB: grouping or sorting 65,536 pairs that have texts as keys, and dropping 65,536 text keys from a map. Making 65,536 pairs out of nothing needs 20 MB. The heap of such a call grows by 11 MB at the most. The collector of the VM holds the old and the new copy of the heap at once, and the limit counts both. So a process of a run should have 64 MB at the least with the default limits. A host that wants less lowers `value_bytes`, from which the 65,536 elements follow. A test holds every call of the library to 32 MB (section 12.3).
- **The bit syntax is off by default.** A dialect for binary protocols can switch it on. The interpreter then holds the size as a number before it builds anything, and checks it first: the sizes of all segments are added up as numbers, and a whole that is over `value_bytes` or is not whole bytes is refused before a byte of it is made. A whole number that a pattern reads is held to `integer_bits` like any other. The VM has no whole number of more than 4,194,240 bits: a segment of 4,194,304 bits or more is refused without being read, and a smaller one that the VM does not read as a number is the error `:number_too_large`, as a number is that was read and is over the limit. **(B50, B191)**

**Measured** for the bit syntax, with a limit of 1 MB for one value inside a process limited to 8 MB:

| Script | Result |
|---|---|
| Feature off, `<<0::size(8000000000)>>` | compile error at line 2, column 5; nothing ran |
| Feature on, size of 1 GB written out | refused before allocating |
| Feature on, 100 GB | refused before allocating |
| Size computed while running, or hidden behind a function and arithmetic | refused before allocating |
| `<<258::size(16)>>` | returns `<<1, 2>>` |

**As built,** the worker of a runner has this limit as its option `:memory`, 64 MB by default, with large binaries counted (section 8.8). A script that builds a list without end and a command that takes 100 MB both ended as a run with the error `:out_of_memory`, within a third of a second, and the VM grew by 17 MB at the most under a limit of 16 MB. The process that parses a text has a limit of its own (section 7.1).

**Known gap.** There is no graceful limit yet on the total memory that a run holds while it computes between two waits. The process limit covers that case by killing. Section 14 lists it.

### 9.4 The door and the counted walk

**The door** is the one function through which every value passes on its way into a script or out of one.

| Direction | Values | What the door does |
|---|---|---|
| In | results of commands, answers to effects, values of events, the context, a stored state being loaded | lets only plain data and exposed structs through; refuses process identifiers, references, ports, functions, lists that are not proper, whole numbers over the limit; puts every atom into its form; copies slices of binaries; checks structs against their shape and the host's check; measures the size and charges for it |
| Out | arguments of commands and effects, the result of a run | measures the size by the counted walk and refuses a value over the limit; hands script atoms over as `%Ampule.Symbol{}`; refuses function values and regular expressions; copies a text that keeps more than twice its own size alive **(B167)** |

**Measured.** The door was tested with 200,000 random terms against a checker that was written separately. It made no wrong decision and raised no exception. It also refuses a script atom with extra keys, and a map in which the atom `:x` and the script atom `x` are two different keys.

As built so far **(B16)**, the door lets in numbers, text, atoms in both forms, lists, tuples, maps and ranges of three whole numbers with a step that is not 0 (reason `:invalid_range` for any other), and gives one of these reasons for anything else: `:process_identifier`, `:reference`, `:port`, `:function`, `:improper_list`, `:bitstring`, `:whole_number_too_large`, `:struct`, `:invalid_symbol`, `:map_key`, `:long_map_key` (B163), `:same_name_twice`, `:too_large`. It makes the value anew as it walks, and stops at the limit: a tuple or a map with more elements than the limit has parts left is refused before anything is made of it.

**Structs at the door. (B77)** A struct that the dialect exposes is let in when it has the fields of its `defstruct` and no others, when each of its values is let in, when every atom in it is one of the vocabulary (section 6.5), and when the check of the host says `:ok`. It counts as the map that it is: 3 parts, and for every field 1 and the parts of its value. The reasons for a refusal name the struct: `{:struct, name}` for one that the dialect does not expose, which replaces `:struct`, `{:invalid_struct, name, what}` for one of another shape or one that the check refuses, `{:check_failed, name, host}` when the check itself failed, and `{:unknown_atom, name, atom}`. What is wrong inside a field that scripts do not see is named without the field and without what it holds: the atom is `nil` there **(B168)**. On the way out a struct is measured like a map, and is handed over as it is.

The size of a value is counted in **parts**, and the limit is `value_parts`:

| Value | Parts |
|---|---|
| A number, an atom of the vocabulary | 1 |
| A whole number that fills more than a word of the machine | 1, and 1 for every 8 bytes **(B166)** |
| A text, a script atom | 1, and 1 for every 8 bytes |
| A range | 1, and the parts of its first, its last and its step, which is 4 for numbers of a word **(B177)** |
| A list | 1 for every element and 1 for its end, and the parts of the elements |
| A tuple | 1, and the parts of its elements |
| A map | 1, and the parts of its keys and of its values |
| A function value, in a comparison | 1, and for every variable it keeps 1 and the parts of the value |

The result of a run goes through the door, and the run is charged a step for every part, since that is work the interpreter does for the script. A result with more parts than the limit ends the run with `:result_too_large`, and one with a function value in it with `:result_cannot_leave`. So what a host gets from `{:done, value, run}` can be compared, sent and stored like any term of that size.

The door fuzz test holds the door to `Ampule.Test.DoorChecker`, which was written apart from it and names every reason a term has. On random terms, the door must let in what the checker lets in, as the same value with the same number of parts, and must refuse the rest for one of the checker's reasons. It runs 2,000 terms in every build and 200,000 with `mix fuzz`. Four mistakes planted in the door one at a time (a name whose bytes are not counted, one name let in as two keys, a limit off by one, the end of a list not counted) were each found within the 2,000. A second property does the same with terms that have structs of a dialect in them, sound ones and ones that are broken in every way the door must notice, and the generator says of each term which of the two it is.

**Measured** as built: 5,000 rows of a host, each a map with a number, a text and a list of two atoms, are 64,002 parts. They go in through the door in 2.1 ms, are measured on their way out in 0.35 ms, and the counted comparison of two such values takes 0.7 ms. The value of 60 rounds from above is refused by the door on its way out in 1 ms and by the comparison in 4 ms, which is the time that walking through as many parts as the limits allow takes, and a report shows its first 70 characters. A run that ends this way has paid for the walk: its steps include the parts that were looked at.

**The counted walk** exists because of one fact about the BEAM. A script can write:

```elixir
def pair(x, n) do
  if n == 0 do
    x
  else
    pair({x, x}, n - 1)
  end
end

a = pair(0, 26)
b = pair(0, 26)
a == b
```

`{x, x}` stores `x` once and points at it twice. After 60 rounds the value occupies about 180 words of memory, and has 2^60 parts when somebody walks through it. The BEAM's own operations walk through all of it: `==`, ordering, using a value as a map key, `term_to_binary`, sending a message, turning a value into text.

**Measured** with the BEAM's own operations:

- The script above used 594 steps, and its one comparison took 266 ms. Each further round doubles that. At 40 rounds it is over an hour.
- The comparison cannot be interrupted. A kill that was sent after 20 ms had no effect until the comparison was done, and another process on the same scheduler thread stood still for 500 ms.
- The same value as a map key took 235 ms. When a value of 22 rounds was returned to the owning process, that process grew by 194 MB.

The rule that follows is the most important one for the implementation: **no operation of the BEAM whose cost depends on the size of a value is ever applied to a value of a script.** Such work is done by the interpreter itself, part by part, counted in steps and with a cap. That is the counted walk. Map keys and the values inside a text are limited to numbers, atoms and text for the same reason.

**Measured** with the counted walk:

| Operation on the value of 60 rounds | Result |
|---|---|
| `a == b` | script error after the cap on compared parts, in 20 ms |
| Returning it, or handing it to an effect | refused in 1 ms; the owning process did not grow |
| Handing it to a command (28 rounds) | refused before the command ran |
| Using it as a map key, or inside a text | script error |
| Comparing two ordinary values of 8,191 parts each | `true`, charged 8,503 steps |

### 9.5 Regular expressions

Scripts can have `~r`, but a pattern from a script never reaches the BEAM's regular expression engine. That engine tries alternatives one after the other, and some patterns make it try exponentially often.

**Measured** with the BEAM's engine:

| Problem | Observation |
|---|---|
| A limit that is hit is easy to miss | `^(a+)+$` on 31 bytes ran about 100 ms and then failed. Elixir's `Regex` raises. The Erlang function reports "no match" unless asked to report errors. |
| The limit counts for each starting position, not for the match | `(a?){10}a{10}b` on 64 KB ran 2.2 s without reaching a limit of 100,000 |
| Its memory is outside the process | `^((a\|b)(a\|b))*c` on 1 MB used 953 MB. A process limited to 8 MB was not killed. |
| Results far larger than the input | a replace turned 10 KB into 50 MB, a scan of 1 MB returned 45 MB |
| `\C` splits characters | it returned half of an `é`, which is not valid text |

Ampule therefore has a matcher of its own that does not go back. It walks through the subject once and follows all alternatives side by side, as RE2, Go and Rust do for the same reason. A match is then ordinary work of the interpreter.

**Measured** with a matcher of 363 lines in the trial:

- **Same answers.** On 28,387 random pairs of pattern and subject it agreed with the BEAM's engine every time.
- **Cost that grows in a straight line and is counted exactly.** `^(a+)+$` costs 9 steps for each character: 280 steps for the 31 bytes above, 287 ms for 1 MB.
- **Fast enough.** Typical matches of a dialplan took 0.8 to 4.5 µs against about 0.3 µs for the BEAM's engine. The worst case was a search in a log line of 2 KB, at 159 µs.
- **It can be paused.** A match on 64 KB under a budget of 50,000 steps took 13 calls, with the state stored in between, and gave the same answer.
- **A compiled pattern is plain data** inside the program, so it survives being stored.

**As it is built.** The rest of this section says what the library has. The numbers above are those of the trial.

**The matcher. (B109)** A pattern is compiled to instructions: take a character, take one of a set, go on at two places, jump, note where a group starts or ends, hold at a place such as `^`. The matcher goes through the text once. At each character it has a list of threads, one for each instruction that a way through the pattern has reached, and each thread carries the places that its groups have noted. The list is in the order in which an engine that goes back would try those ways. So the first thread that reaches the end of the pattern is the match that the BEAM's engine finds, with the same groups. There are never more threads than instructions.

**What a pattern can have.** Characters and sets of them (`[a-z]`, `[^0-9]`, `\d`, `\w`, `\s` and their opposites, `.`), characters by their number (`\x41`, `\x{20AC}`), groups (`(...)`, `(?:...)`, `(?<name>...)`), `|`, the counts `*`, `+`, `?`, `{3}`, `{3,}` and `{3,5}`, each also in the form that takes as little as it can, and the places `^`, `$`, `\A`, `\z`, `\Z`, `\b` and `\B`. The modifiers are `i`, `m`, `s`, `x` and `u`. A pattern is written between any of the delimiters that Elixir has for `~r`, or as a block between `"""`.

**What it cannot have** is refused when the script is compiled. The diagnostic points at the place inside the pattern, and most of them have a hint.

| Script | Message |
|---|---|
| `~r/a/` in a dialect that has not switched it on | `~r is switched off in this dialect` |
| `~r/(ab)\1/` | `asking for what a group matched, as in \1, is not supported`, with the hint `a pattern of a script never goes back, so it cannot ask for the same text again` |
| `~r/a(?=b)/` | `looking ahead is not supported`, with the hint `a pattern of a script goes through the text once, and never looks at a place twice` |
| `~r/(a*)*/` | `a count around something that can match nothing is not supported, as in (a*)*`, with the hint `what is counted has to take a character at least, as in (a+)*` |
| `~r/a++/` | `a count that keeps what it has taken, as in a++, is not supported` |
| `~r/a\Cb/` | `\C is not supported`, with the hint `it takes one byte, which can be half of a character` |
| `~r/[[:alpha:]]/` | `a named set such as [:alpha:] is not supported`, with the hint `the characters are written out, as in [A-Za-z]` |
| `~r/(?i)a/` | `this kind of group is not supported`, with the hint `there are (...), (?:...) and (?<name>...), and the modifiers stand behind the pattern, as in ~r/a/i` |
| `~r/\p{L}/`, `~r/\R/` and any other escape that is not in the list above | `\p is not supported in a pattern of a script` |
| `~r/a{1001}/` | `a count is 1000 at the most` |
| `~r/(a{1000}){1000}/` | `this pattern needs 1,002,003 instructions, and the limit is 5,000`, with the hint `a count such as {1000} repeats everything that it stands behind` |
| A pattern of 257 bytes | `a pattern is 256 bytes long at the most, and this one has 257` |
| `~r/a/q` | `the modifier q is not supported`, with the hint `the modifiers are i, m, s, x and u` |
| `~r/#{x}/` | `a pattern is written out: ~r cannot have #{} in it` |

An escape that the matcher does not know is refused, and never read as the letter behind the backslash. So a pattern never means something else in a script than it means in Elixir. The price is that backreferences and lookaround cannot be offered. A matcher of this kind cannot do them. That price was accepted in the discussion.

**A count around something that can match nothing. (B110)** Choice P22 refuses such patterns, because the trial matcher differed from the BEAM's engine on them. As built, the refusal is for a count without a highest number: `*`, `+` and `{2,}`. Those make a loop in the instructions, and the loop is where the two could differ. A count with a highest number, as in `(?:a?){3}`, is written out as that many copies. It has no loop, it agrees with the engine in every case that was compared, and it is allowed.

**A pattern means what it means in Elixir, also where that is not what one expects. (B111)**

- **Bytes or characters.** Without `u` a pattern works on bytes, as in Elixir: `.` takes one byte, and an `é` in the pattern is two. With `u` it works on characters, `\d`, `\w`, `\s`, `\b` and `i` follow Unicode, and the text must be valid UTF-8. A text that is not ends the run with `:bad_argument`.
- **The modifier `s`.** Elixir asks the engine for two things with it: a `.` that takes the end of a line, and lines that end at a carriage return, at a line feed, or at the two together. So `$`, `\Z` and `^` under `m` hold at each of those in a pattern with `s`. The matcher does the same. It also does two things that the engine does in that mode, which the random comparison found: a pattern that names neither of the two characters is not tried from the place between a carriage return and a line feed, and neither is one of which every way starts with `^` under `m`.
- **Groups that took no part.** `Regex.run(~r/(a)?(b)/, "b")` gives `["b", "", "b"]`, and the groups behind the last one that took part are left out, as in Elixir.

**The BEAM's engine is asked about one character at a time. (B112)** Which characters are letters, digits and blanks, and which are the same letter in another case, is knowledge about Unicode that the engine has and that Ampule does not repeat. For a character beyond ASCII, a pattern with `u` that needs to know asks the engine. The text of the question is that one character, 4 bytes at the most. The pattern of the question is one that Ampule writes from the numbers of characters and from the letters `d`, `w` and `s`, and never text of a script. A question takes about a microsecond and has no way to take longer. Rule 3 of section 9.8 says this now. A set of letters of ASCII needs no question: a test goes through every character that there is, and only U+017F, the long s, and U+212A, the Kelvin sign, are a letter of ASCII in another case. The parser knows those two.

**The price. (B113)** One instruction that the matcher looks at is one step. Noting the place of a group copies the places of the thread, and costs one more for every 8 of them. A question to the engine costs 32 and more by what it asks (the table of section 9.2), and a set with ranges beyond ASCII one more for every 8 ranges. What the engine said about a character is kept for as long as the matcher is at that character, so a set that a count has copied a thousand times asks once and not a thousand times, and the two letters next to an edge of a word are asked about once at a place **(B160)**. The search itself is a function that is written in Elixir and that only the library can call. It does 16,384 steps of work at the most and then gives back where it stands: the place in the text, the best match so far, and the threads. The function that the script called, `Regex.run/2` or `=~`, is written in the script language and calls it again until the search is done (rule 3 of section 5.10). So a run that is asked to pause does so at most 16,384 steps late, and what the search stands at is a value in a variable of that function, which a snapshot takes like any other.

**A pattern that can only match at the start of the text is tried there only.** That is one of which every way starts with `\A`, or with `^` without `m`. `number =~ ~r/^\+31/` costs the same for a number of 12 bytes and for a text of a megabyte.

**Measured**, on the machine of the other measurements. The steps are those of the whole script, and the time in brackets is that of Elixir's `Regex` for the same pattern and text.

| Script | Steps | Time |
|---|---|---|
| `"+31201234567" =~ ~r/^\+31/` | 45 | 2.6 µs (1.1 µs) |
| `Regex.run(~r/^\+31(\d{2})(\d+)$/, "+31201234567")` | 110 | 6.1 µs (1.6 µs) |
| `Regex.named_captures(~r/^(?<user>[^@]+)@(?<host>.+)$/, "ann@example.com")` | 142 | 6.1 µs (1.5 µs) |
| `String.split("a, b,c ,d", ~r/\s*,\s*/)` | 148 | 6.5 µs (2.6 µs) |
| `Regex.replace(~r/[^0-9]/, "+31 (20) 123-45-67", "")` | 166 | 9.9 µs (3.4 µs) |
| `~r/ERROR\|WARN\|timeout \d+ms/` in a log line of 2 KB that has none of them | 18,600 | 600 µs (3.9 µs) |
| `^(a+)+$` on 30 times `a` and a `b` | 341 | 16 µs. The BEAM's engine tries for about 100 ms and gives up. |
| `^(a+)+$` on 1 MB of `a` | 10.1 million | 0.40 s |
| `(a?){10}a{10}b` on 64 KB | 5.5 million | 0.16 s. The BEAM's engine: 2.2 s. |
| `^((a\|b)(a\|b))*c` on 1 MB | 16.6 million | 0.45 s, in the memory of the process. The BEAM's engine: 953 MB outside of it. |

- **A short pattern on a short text costs 3 to 4 times what it costs in Elixir.** That is the price of an interpreter around the search, and it is a few microseconds.
- **A search through a long text for a pattern that can start anywhere is the slow case,** about 150 times slower than the engine for the log line. The matcher starts the pattern anew at every character, which is 9 instructions here, where the engine first looks for a character that a match can start with. Doing the same is in section 14. The steps are counted either way.
- **The same answers.** Before the fuzz tests were written, 320,000 random pairs of pattern and text were compared with the BEAM's engine, for the first match and for all matches, with the place of every group, and none differed. The fuzz tests compare 1,200 more with every build and 120,000 with `mix fuzz` (section 12.3). In milestone 14 a run of four times that size found the first pair on which the two differ: for `(?:a|^a){0}k` the engine of Erlang/OTP 29.2 finds no `k` in `ak`. A group with the count 0 takes no part in a match, so the matcher is right, and a script finds here what Elixir's `Regex` does not find. The engine finds it as well when an empty group is written in front of the pattern, and [a page of its own](beam-regex-bug.md) says why. That is what the fuzz test asks it now when the two differ, and the matcher is held to that answer (choice 151).
- **Paused and stored.** A search for `(a\|b)*c` in 64 KB, in calls of 50,000 steps, stopped 17 times. Each time the run was stored, 66 KB at the most, and loaded again. It gave the same answer in the same 889,655 steps as in one call.

**A regular expression is a value that stays in its script. (B114)** It is a sealed value (section 5.2): a variable can hold it, a function can take it, a list and a tuple can have it in them. Two are equal when they have the same pattern and the same modifiers. `inspect` shows it as it is written, `~r/a\/b/i`. It cannot be the key of a map, be put in order or be put into a text. It cannot leave: not as the result of a run, not as an argument of a command or an effect, not in a field of a struct, and none comes in through the context or an answer.

**A program holds the text of its patterns. (B115)** The code has the pattern and its modifiers, and that is what is hashed and stored. The instructions are made from it when the program is linked to its dialect, after compiling and after loading, so a stored program has no instruction that somebody could have changed. A program that is loaded has every pattern compiled again under the same rules, and one with a pattern that does not compile is refused. All the patterns of a program together have 20,000 instructions at the most, since a program keeps each of them as the matcher walks it. In a snapshot a regular expression is its pattern and its modifiers, and it must be one that the program has: loading a snapshot compiles nothing, and no pattern comes out of one.

**What a search stands at is checked when it comes back.** The state of a search that was stored is a value of the run, and whoever can change a snapshot can change it. The matcher looks at a state before it goes on from it: the place is in the text, no thread is at an instruction that the pattern has not, and each has a slot for every place. It looks at the match that comes of it as well: every place is in the text, and each start is before its end. A state that fails ends the run with the error `:bad_argument`. One that passes can give a match that the search would not have found, but not one that is not in the text.

**What one call gives is counted together. (B118)** The texts that one call of `Regex` gives hold no more bytes together than one value can have, and one call finds 65,536 matches at the most, with the default limits. `Regex.scan/2` counts the matches and the pieces of every match together against that number. All of it is checked before anything is made.

| Script | What happens |
|---|---|
| 40 nested groups around `.*` on a text of 64 KB | `what Regex.run gives would hold 2686976 bytes of text, and what one call gives can hold 1048576 at most` |
| A replacement that would turn 10 KB into 50 MB | `Regex.replace is given more than it can work on in one call`, before anything is made |
| `Regex.scan(~r/a/, text)` on 100,000 times `a` | `Regex.scan makes or copies 65536 elements at most in one call, and this would be more` |

The result of a replacement is put together in one text, whose size is worked out first. The first version of `Regex.scan/2` and of `Regex.replace/3` did neither, and the test of section 12.3 that calls every function with the largest values found them at 32 MB of memory for one call.

**For commands: `Ampule.Regex`. (B120)** A dialect author will sometimes run a pattern of the host on text from a script. That goes to the BEAM's engine, which is safe for the pattern, since the host wrote it, and not for the text. `Ampule.Regex.match/3`, `run/3`, `named_captures/3` and `scan/3` call the engine with a guard around it and give `{:ok, result}` or `{:error, reason}`.

| Guard | Default | Reason when it is reached |
|---|---|---|
| The size of the text | 65,536 bytes | `:text_too_long` |
| The tries of the engine from one place | 100,000 | `:match_limit` |
| The depth of the engine, which its memory outside of the process grows with | 10,000 | `:depth_limit` |
| The time of the whole search | 100 ms | `:timeout` |
| The memory of the process that searches | 8 MB | `:too_large` |

- **The search runs in a process of its own.** The limit of the engine counts its tries from every place in the text anew, so it does not bound the time: `(a?){10}a{10}b` on 64 KB ran 2.2 s under a limit of 100,000. The timeout does. A second process stops the search when the time is over, so the guard does not depend on the caller being alive.
- **A search that was given up is an error,** and never "no match". One case needed care: when all the matches are asked for and the engine gives up at a later match, Erlang's `:re.run/3` fails with an error of its own instead of giving the reason (seen with Erlang/OTP 29.2). The guard reports that as `:match_limit`. The fuzz test found it, in the comparison and not in the matcher.
- **What was matched comes back as pieces of the text,** so nothing is copied, and a pattern with `\C` raises, since it can give half of a character.
- **Measured.** `^(a+)+$` on 31 bytes: `{:error, :match_limit}` after 1 ms. `^((a\|b)(a\|b))*c` on 1 MB, with a size limit that lets the text in: `{:error, :depth_limit}` after 0.3 ms, where the engine without the guard took 953 MB. `(a?){10}a{10}b` on 64 KB: `{:error, :timeout}` after 101 ms. A guarded call costs 5.5 µs, against 0.9 µs for `Regex.run/2`.

### 9.6 Other resources of the VM

| Resource | Why a script cannot exhaust it |
|---|---|
| Atoms | No name of a script becomes an atom (section 5.3). |
| Processes, ports, ETS tables, timers, loaded code | A script has no word for any of them. They matter only through the host: an active run costs two processes, a parked run none. |
| References | A script cannot make one. They are also not a leak: making and dropping 10 million of them grew the VM by 22 KB. |
| ETS memory | Not counted by the process limit. Commands must not fill tables with values from scripts (section 6.12). |
| Logs, metrics, storage | Reached only through effects, which have quotas. |
| The mailbox of the runner | The queue of events has a maximum length, and values are checked before they are sent (section 8.8). |
| The area of the VM for terms that all processes share | The programs of runners are kept there, and the VM ends when it is full. A script cannot make a program: the host compiles. The storage still has a bound, 256 MB and half of the area at the most, because a host can compile a text for every request, and a program that it has no room for is copied (section 8.8). **(B130)** |

| Timers | A script has no word that starts one. Ampule keeps one for each runner that works, its watchdog, and one for the storage of programs. A host that starts a timer for a wait, as for a call that rings for 20 seconds, has one for each run that waits, because a run waits for one request at a time. It holds the time that a script may ask for to a range with the type of the parameter, and it lets a timer whose wait was given up for an event run out, or cancels it: a runner refuses the answer to a request that is over with `:not_waiting`, and a host that uses the functions compares the number of the request with `run.request.id` (section 8.8). **(B147)** |
| The time that a map takes to find a key | Keys can be made that all have the same hash, and a map of them is gone through entry by entry. Every look with such a key is charged by the entries of the map (section 9.9). **(B138)** |

The written threat model, `docs/threat-model.md`, goes through the resources of the VM one by one, and says for each threat what stops it and which tests hold that.

### 9.7 The limits in one table

Each limit is a field of `%Ampule.Limits{}`. A dialect sets the limits for its runs, and the host can set others for a single run. The last column gives the values that the trial was tested with. The defaults of the library are set when it is built.

| Limit | When it is reached | Trial value |
|---|---|---|
| Size of a script with its modules | compile error | 262,144 bytes |
| Number of script modules | compile error | 16. As built this is a fixed number and no field of the limits. **(B107)** |
| Parts of one node and of one function of a stored program | the program is refused when it is loaded | not in the trial. As built: twice the size of a script and 1,024. Not a field. **(B186)** |
| Regular expression: length, instructions, repeat count | compile error | 256 bytes; 5,000; 1,000. As built there is one more, 20,000 instructions for all the patterns of a program, and none of the four is a field. **(B115)** |
| Memory and time of the compiling process | compile error | not in the trial. As built, for the process that parses: 16 MB and 1,536 bytes for each byte of the text, and 5 s and a millisecond for every 50 bytes. Not fields. **(B123)** |
| Steps of one call | paused, `:slice` | 1,000 to 100,000. In a runner: its option `:slice`, 100,000. |
| Steps of the life of a run | paused, `:budget` | 1,000,000 to 2,000,000 |
| Quota of an effect | paused, `{:quota, name}` | 30 to 50 |
| Depth of calls | script error | 10,000 |
| Size of one value | script error, before allocating | 1 MB |
| Size of a whole number | script error | 1024 bits. Above that, in a dialect that allows it, work on a number costs by its size (section 9.2). **(B193)** |
| Parts walked by one comparison. With the bytes of a script: what the patterns and guards of one choice of a clause cost together (section 9.2) | script error | 300,000 |
| Parts of a value that leaves, and of the state at a wait | script error | 100,000 |
| Work of one call of the library (section 9.2) | script error | the limit for one step: 562,144 steps |
| Elements that one call of the library makes or copies | script error, before allocating | the bytes of one value / 16: 65,536. Whole numbers of more than a word that a call makes out of a range count by their bytes: 6,898 numbers of 1,024 bits. **(B192)** |
| Bytes of one character, for the functions that count characters | script error | 4,096. Not a field. |
| Elements of a list that one call of the library walks through and does not copy | script error | 4 times the limit for one step, and 8 times for `Enum.all?/1` and `Enum.any?/1`. No list of a run is that long under the default limits. **(B140)** |
| Bytes that the texts of a list to look for have together | script error | 1,024. Not a field. **(B141)** |
| Bytes of a key of a map | script error `:not_a_key` | 1,024 for a text and for the name of a script atom, and as many for a whole number. Not a field. **(B163)** |
| Levels of a value that `inspect/1` and a report show | what is deeper is shown as `...` | 16. Not a field. **(B142)** |
| Text that one call of `Regex` gives, all of its pieces together | script error, before allocating | the size of one value: 1 MB **(B118)** |
| Work of one piece of a search for a regular expression | the search goes on in the next step | 16,384 steps. Not a field. **(B113)** |
| Memory of the worker process | worker killed, run failed with `:out_of_memory` | 8 MB and 32 MB. With the library: 64 MB or more (section 9.3). As built: the option `:memory` of a runner, 64 MB. |
| Time without a report from the worker | worker killed, run failed with `:stalled` | 2 s. As built: the option `:watchdog` of a runner. |
| Events held for a run | the event is refused | not in the trial. As built: the option `:max_events` of a runner, 32. |
| Programs that the runners share | the program is copied for its runs | not in the trial. As built: 256 MB, or `config :ampule, shared_bytes:`, and a quarter of the area of the VM at the most; 10,000 programs, or `shared_programs:`. One program is taken out in a second, or in the milliseconds of `shared_pace:`. **(B130, B170)** |

The fields that exist so far are `source_bytes`, `run_steps`, `call_depth`, `value_bytes`, `integer_bits`, `compare_parts` and `value_parts`. Their defaults are the trial values: 262,144 bytes, 1,000,000 steps, 10,000 calls, 1,048,576 bytes, 1024 bits, 300,000 parts and 100,000 parts. The steps of one call are not a field: each call is given them with `steps:`.

**Every limit has a ceiling. (B40)** It is 1,000,000,000,000,000 for each, and 65,536 bits for `integer_bits`. `Ampule.Limits.new/1` raises above it, and a snapshot that names more is refused. So any sum of limits is a small number, and the largest whole number that the interpreter is asked for is one that the VM can make. `Ampule.Limits.valid?/1` says whether a term is limits within their ceilings.

**Quotas are not in this struct. (B36)** They belong to the effects of a dialect. A run starts with them in `run.quotas`, where `Ampule.grant/2` raises them for that run.

### 9.8 Rules for the implementation

Each rule below was a hole in the trial until it was measured. None of them can be seen from the code of Ampule, so they are written down here, and every new operation and library function is held against them.

1. **Never apply an operation of the BEAM whose cost depends on the size of a value to a value of a script.** Use the counted walk (section 9.4).
2. **The budget belongs to the run for its whole life.** The steps of one call are only scheduling. Quotas, the cap on depth, the cap on the state and the watchdog complete it (section 9.2).
3. **A pattern from a script never reaches the BEAM's regular expression engine** (section 9.5). The matcher asks that engine what Unicode says about one character, with a pattern that Ampule writes from numbers and a text of 4 bytes at the most. **(B112)** A command that runs a pattern of the host on a text from a script calls the engine through `Ampule.Regex`.
4. **The process memory limit is a backstop with known gaps** (section 9.3). Tests of memory always run with a limit of the operating system and with bounded sizes.
5. **An exception inside the interpreter's process is a way to attack.** The reason of the exit and the stack trace hold values of the script, whole argument lists, and are copied in full to every process that is linked to the dying one or monitors it. The memory limit of the dying process does not apply to that copy. In the trial, a script of one line that made the interpreter raise while it held a tuple nested in itself 22 levels deep pushed the memory of the node up by between 100 MB and 1 GB. So every operation checks what it is given and returns an error value, a last rescue turns anything else into an error of fixed size, and nothing prints, sends or formats an exception or a stack trace that came out of the interpreter.
6. **Charge all work whose cost depends on the size of a value,** including the interpreter's own measuring. An operation of bounded size may overdraw, and the debt is paid by the next call.
7. **Whole numbers have a size limit everywhere they can appear:** results of arithmetic, numbers written in a script, results of commands, answers of the host.
8. **The parser is a border.** It can raise, it needs 250 to 500 times the size of the text in memory, and it makes atoms from a fixed set of its own: one for each letter that starts a sigil in a text, 52 at most. It runs guarded, in a process of its own, with a limit of its own (section 7.1).
9. **The interpreter's own values are sealed structs.** A tag that cannot be written in a script is not enough: a script can still take a value apart and put the tag into a new one. `:__struct__` is never in a vocabulary, and only plain data enters a script.
10. **The graceful caps add up to well below the process limit** (section 9.3).
11. **A struct from the host is checked at the door,** not only when a script builds or changes one (section 6.6).
12. **A test that counts atoms takes its baseline after warming up.** The first call of `:erlang.memory` adds 314 atoms of its own, and modules of Elixir and OTP that load on first use add a few more.
13. **A call in tail position must not deepen the stack, whatever it is wrapped in.** The compiler marks tail positions itself, and a test runs a long loop through every construct that branches (section 5.7).
14. **Nothing that describes an error may hold a value of a script or walk through one.** Reports carry values only as text made by a renderer with a budget. Elixir's `inspect` is bounded by default, but `limit: :infinity` and the `~p` of Erlang are not. What a command raised goes to the host developer only (section 10).
15. **A key from a script can be one of thousands that the BEAM takes for the same** (section 9.9). No map is read or changed with a long key without the price for a row. Where many keys are gathered, the long ones are put in order and the map is made in one go. A map is listed with `:maps.to_list/1` and put in order as a list, never with the ordered iterator of `:maps`, which looks every key up. Two maps are compared side by side. A map of Ampule's own has no key that a stranger chose either: the compiler keeps a name by its SHA-256, and the loader and a report sort. **(B164, B187, B194)**
16. **A function of Elixir or of OTP is not what its name says on a hostile value.** Each one that the library calls is measured with the worst value that can be made for it, for its time and for the memory that it takes outside the heap of the process. What that found in milestone 14: `:binary.split/3` and its relatives make a table of some 2,000 bytes for every byte of a list of texts, outside the heap; `String.reverse/1` takes the square of the number of bytes that are no characters; `String.first/1` goes through all of such bytes to find the end of the first; the ordered iterator of a map looks every key up; `Enum.zip/1` measures every list to its end; `inspect/2` looks through a list to its end on every level to see whether it is a list of names. What the review after it found: the plain iterator of a map puts a whole row of keys in order at its first step; a map hashes all the keys of a part again when it changes its form; `<>` makes a binary outside the heap however short the two are; `:persistent_term.erase/1` makes the VM go through the memory of every process; and the parser of Elixir takes the square of the size for names with dots.
17. **What a stranger wrote says nothing about how it is to be checked.** A stored program says where the code of its script ends, and a snapshot says which limits its run has. Both were taken at their word, and both words were a way around the check. Whatever a binary says about itself is held against something that the host has: the code that the compiler makes for the library, the limits of the dialect. **(B154, B156)**
18. **A part is not a size in memory.** A whole number has bytes, a text can keep a larger one alive, and a text can live outside the heap. Each was one part, or none. What counts values also asks what they hold on to. **(B166, B167, B169)**
19. **A term that holds one piece in many places is small in memory and large as a copy.** A host copies a program and a run whenever it sends them or starts a process with them. Nothing whose number a script decides stands in a program or in a run that waits in more than one place, unless it is counted for each place. **(B175, B176)**
20. **Every place where work begins looks at the steps.** A node does, and a frame that works with a value that comes back. A new frame that does work is held to that, and a run in small calls ends where a run in one call ends. **(B181, B195)**
21. **The VM is not asked about a name that a stranger chose.** Whether a name is an atom of the VM says which modules the host has loaded. What is stored is gone through as bytes before the VM reads it, and a refusal has the same words for a name that is an atom and for one that is none. A new kind of node, pattern, operator, frame or state of the machine is added to the lists of `Ampule.Verifier` and `Ampule.Snapshot`, or what was stored with it is refused. **(B183, B190)**
22. **Text of a stranger reaches a terminal or a log through `Ampule.Report.plain/1`:** every message, hint, name, value and line that a report or a diagnostic has. **(B188)**
23. **A whole number is not a word.** Work on a number costs by its bytes where a dialect allows long ones, and a list of numbers takes the room of their bytes. **(B192, B193)**

### 9.9 Keys that hash the same

A map of the BEAM finds a key by a hash of it. The hash has no secret in it: it is the same in every VM, and each of its steps can be undone. So keys can be written that all have the same hash, as many as somebody wants. `Ampule.Test.Colliding` makes them with arithmetic alone, 16 bytes each. A map keeps such keys in one row, in their order, and goes through the row on every look. Measured on OTP 29, where a step of a script takes 33 ns:

| What | Time |
|---|---|
| A look for the last of the keys of one row, keys of 16 bytes | 7 to 13 ns for every entry of the row |
| The same with keys of 1,040 bytes that are the same in their first 1,024 | 24 to 32 ns for every entry |
| The same with keys of 16,400 bytes | 200 to 220 ns for every entry |
| Putting a value there for a key that the row has | 11 to 14 ns for every entry, and more with long keys as above |
| `:maps.to_list(:maps.iterator(map, :ordered))`, 16,384 keys in one row | 841 ms: it looks every key up |
| `:maps.with/2` and `:maps.without/2` with those keys | 833 ms and 470 ms |
| `Enum.frequencies/1`, `Enum.uniq/1`, `Enum.group_by/2` of Elixir with those keys | 1.6 s each |
| `:maps.from_list/1` with those keys | 5 ms |
| `:maps.merge/2` of two rows of 8,192 keys | 0.5 ms |
| `:maps.to_list/1`, `:maps.keys/1`, `:maps.fold/3`, `==` | as for any other keys |

A script that puts 16,384 such keys into a map one by one, at a step each, would take more than a second for it, and with 65,536 keys about 20 seconds: a step of a third of a millisecond. It was like that from milestone 2 on, and no fuzz test could find it, because no generator writes such keys.

**Which keys can be made like that.** The hash of a value that fits into a word of the machine is that word, mixed in a way that gives a different hash for every word. So whole numbers of up to 64 bits, floats, atoms of the VM and texts of up to 8 bytes cannot be made in numbers that have the same hash. Many of them can share a part of it, which makes the tree of a map a few levels deeper and nothing more. Every other key is a **long key**: a text of more than 8 bytes, a whole number of more than 64 bits, and a script atom with a name of more than 8 bytes.

**What Ampule does. (B138, B139)** It cannot see whether the keys of a map are of that kind: the VM does not hand out the hash that its maps use, but through a switch for debugging. So every look with a long key pays for a map in which they are.

- A look into a map of 64 entries or more with a long key costs a step for every 16 entries, and as much again for every 512 bytes of the key (`Ampule.Walk.key_cost/2`). That holds for `map[key]`, `map.key`, a pattern, `is_map_key/2` and the functions of `Map`. A change costs twice that (`Ampule.Walk.put_cost/2`), because the BEAM copies the row that it went through. Measured with keys that do hash the same, a step of such a look stands for 85 to 190 ns and a step of such a change for 65 to 110 ns. A row of fewer than 64 keys is not charged: going through it takes under a microsecond.
- Where a map is made of many keys at once, no key is looked up. A map that is written out, `Map.new/1`, `Map.merge/2`, `Enum.frequencies/1`, `Enum.uniq/1` and `Enum.group_by/2` put their long keys in order, which brings equal keys together whatever their hash is, and make the map with `:maps.from_list/1`. They pay for the order and not for a row.
- The entries of a map are listed with `:maps.to_list/1` and put in order as a list: whole numbers, then floats, then the rest in the order of terms, which is the order of the ordered iterator.
- Two maps are compared side by side, entry after entry as the VM hands them out, with no look into either. The BEAM keeps two maps with the same keys in the same form whichever way each came to have them, and its own `==` counts on that. A test builds maps on different ways through the border of 32 entries and compares them.
- `Map.take/2`, `Map.drop/2` and `Keyword.merge/2` ask whether their looks fit into one step before they start.
- Beginning to go through a large map is a look as well: the BEAM hands out the keys of one row all at once, and puts them in order for that, which took 1.6 ms for a row of 65,536. So a comparison of two maps of more than 32 entries pays a part for every 8 entries when it comes to their first long key, once, and showing a value takes room for a look into such a map as for text, a character for every 4 entries (section 9.2). **(B162)**
- A key has 1,024 bytes at the most, as a text, as the name of a script atom and as a whole number. The BEAM hashes the keys of a map again when the map changes its form, whichever key the change was about, so a key of a megabyte was the work of a megabyte for anybody's step. **(B163)**
- The compiler has maps of its own with the names of a script as keys. It keeps a name of more than 8 bytes by its SHA-256 there. **(B164)** That was so for the names of variables. The functions of a script were kept by their name and their number of arguments, and 9,709 functions whose names hash the same in such a pair took 1.45 seconds to compile, where other names take 0.09. A function is kept by its name, its number of arguments and that SHA-256 now, and a block by the SHA-256 of its name and its key. **(B194)**
- The loader of a stored program and a report keep no name of a stranger as a key of a map. They found doubles with one: 30,000 names that hash the same took a load 4.1 to 9.4 seconds, and a report about a run with that many variables 3.4 seconds. They sort now, which brings equal names together whatever their hash is. **(B187)**
- A look that does not find its key costs what one that finds it costs: the map went through as much to know. That matters in a guard, where `map.name` for a name that is not there fails the guard and the script goes on. The looks of the guards of one choice count towards the limit for one step, like its comparisons (section 9.2). **(B149)**

**What an honest script pays.** Nothing for numbers, atoms of the vocabulary and texts of up to 8 bytes, in a map of any size. Nothing in a map of fewer than 64 entries. For a longer key in a larger map:

| Entries of the map | A look with a key of 20 bytes | A change |
|---|---|---|
| 100 | 7 steps | 13 |
| 1,000 | 65 steps | 129 |
| 10,000 | 650 steps | 1,299 |
| 60,000 | 3,897 steps | 7,793 |

So a script that fills a map of 10,000 names with `Map.put/3` in a loop pays some 6 million steps, and one that makes it with `Map.new/1` pays 60,000. The page of `Map` says so. This is the price of not knowing which keys are honest, and it is the choice of this milestone that most needs another pair of eyes.

**What was considered instead.**

- *Refusing long keys in large maps.* It needs no price, and breaks every script with a table of names.
- *Counting, for a run, the long keys that it has put into maps,* and charging a look by that count where it is smaller than the map. A look into a table that the host handed over would then cost a step. But the keys of such a table can come from the same stranger, the count has to live in the run and in its snapshots, and a map that came back from a command would have to be counted as well.
- *Seeing that a map is not one row.* The VM hands the keys of a row out next to each other and in their order, so a walk through a map could tell. The walk costs what the map is large, and there is no place to keep its result: a map of a script is a plain map.
- *Keys with a secret in them,* so that nobody outside can make two that hash the same. Every text that is a key would be wrapped, at the door and in every function, and the order of the keys would change.

The second and the third are in section 14.

**What is left.** A row of up to 63 keys costs nothing more: a reviewer measured a look into one at 362 ns and a change at 602, and a pattern of 60 pinned keys into it at 400 ns for a step, against 34. Whole numbers of one word cannot have the same hash, and can share 60 of its 64 bits: a map of 60,000 of them took 14.9 words for a key against 3.7, and a look 79 ns against 24. A host that keeps a map with keys from strangers in its own code has this exposure in its own code, where no step is counted, as any Elixir program has. And the numbers are those of OTP 29: a test with the keys of `Ampule.Test.Colliding` fails when a map of the VM no longer keeps them in one row, which says that the price is to be looked at again.

## 10. Errors and debugging

### 10.1 Principles

- **Every error has a place:** file, line and column, the function, the calls that led there, and the variables at that place.
- **A message speaks about the script.** It says `arithmetic needs numbers, but this is "high" and 10` where the BEAM would say `bad argument in arithmetic expression`.
- **A report is small, whatever the script holds.** It is plain data of limited size. Values appear in it only as text, cut off by a renderer with a budget (rule 14).
- **A report can be printed.** What a report or a diagnostic quotes from a script or from a stored program, a line, a message, a name, a value, has a space in the place of every character that steers a terminal or a log (`Ampule.Report.control?/1`): the control characters, the separators of lines and of paragraphs, and the characters that set the direction of text. That holds for the fields and not only for what `format` gives. A tab is one of those characters, so the marker under a line stands where the column says. **(B188)**
- **There are two readers.** The script author sees what happened in the script. The host developer can also see what happened in the code of the host. A script author never sees the inside of the host, because the message of an exception in a command can give away what is there.
- **Reports are always made.** There is no debug mode to switch on. **(P23)**

**Measured.** A script that holds a tuple nested in itself 60 levels deep and a text of 40,960 bytes, and then fails, gave a report of 561 bytes as data and 504 bytes as text. Over 40,000 fuzzed scripts the largest report was 1,835 bytes, no report was without a place, and no run took another course with reports than without.

### 10.2 While a script is compiled

Section 4.6 shows the form. More messages of the trial:

| Mistake | Message |
|---|---|
| A block that is not closed | `missing terminator: end`, at the `do` that opened it |
| A misspelt variable | `undefined variable calee, did you mean callee?` |
| An argument too few | `undefined function ring/1, did you mean ring/2?` |
| A misspelt field | `a SIP.URI has no field :hots, did you mean :host? (its fields are :scheme, :user, :host, :port, :params)` |
| A field that is required | `a SIP.URI needs a value for :host` |
| A struct of the host that is not exposed | `struct SIP.Message is not part of this dialect` |
| A struct that a script can only read | `a script cannot build or change a PBX.Call in this dialect` |
| A field that the dialect hides, or a handle | `SIP.Params has no field :source`, `a script cannot look into a PBX.Call` |
| The name of a module where a value stands | `SIP.URI is the name of a module, and a module is not a value`, with the hint `a struct is written with %, as in %SIP.URI{}` **(B83)** |
| A module that the loader does not have | `module Billing is not available` |
| A private function of a module | `Routing.weight/2 is not defined or is private` |
| A name that two imported modules define | `target/1 is imported from Routing and from Desk`, with the hint `say which one is meant, as in Routing.target(...)` |
| A name that the script defines and an imported module as well | `twice/1 is defined here and is imported from Numbers as well`, with the hint `the one of the module is called as Numbers.twice(...)` |
| A module of the library after `import` | `import is for script modules, and String is a module of the library`, with the hint `its functions are called with the name of the module, as in String.name(...)` |
| A text that is not a module | `a script module is one defmodule with its functions in it, as in defmodule Routing do ... end` |
| A module under another name | `this is the module Routes, and it was fetched as Routing` |
| A statement in a module | `a script module holds functions, and this is none`, with the hint `what is done when a script runs stands in the script, or in a function` |
| One module too many | `a script is built from 16 script modules at the most, and Extra would be one more` |
| A misspelt event | `event :hangpu is not part of this dialect, did you mean :hangup?` |
| A second handler for an event | `there is a handler on :hangup already, at line 12` |
| A pattern where a handler takes its value | `a handler takes the value of its event in a variable, as in on :hangup, value do ... end`, with the hint `what the value is can be looked at inside the handler, with case` |
| A statement outside of a block | `this stands outside of a block, and a script of this dialect has no main flow` |
| A key of the wrong kind | `the key of a step block is a whole number from -5 to 5, and this is :night` |
| A block that is written twice | `the block route "internal" is written twice` |
| A block that is called | `route is a block of this dialect, and a block cannot be called`, with the hint `what two blocks share goes into a function` |
| A mistake inside a script module | the same messages, with the place in the module: `routing.amp:13:29` |
| A regular expression in a dialect without them | `~r is switched off in this dialect`, `=~ is switched off in this dialect` |
| `Regex` in a dialect that leaves it out of its library | `the module Regex of the library is switched off in this dialect` |
| Something in a pattern that the matcher cannot do | `looking ahead is not supported`, at the place inside the pattern, with the hint `a pattern of a script goes through the text once, and never looks at a place twice`. Section 9.5 has more of them. |
| Patterns that are too large together | `the patterns of this script are too large together: they need more than 20000 instructions` |
| `=~` in a guard | `this cannot stand in a guard` |

### 10.3 While a script runs

A run that fails returns `{:error, %Ampule.Error{}, run}`. The error has a `reason` for programs, a `message` for people, and a `report`.

| Part of the report | Content |
|---|---|
| `kind` | `:error` for a run that failed, `:paused` or `:done` for a report of `Ampule.where/1` (10.5) |
| `message` | what happened, in one line |
| `at` | file, module, line, column, and the function, handler or entry block. The module is `nil` for a place in the script itself, and each call of `stack` has it as well. |
| `stack` | the calls that led there, nearest first. Repeated calls are folded, and at most 25 are kept. |
| `more_calls` | how many calls there are beyond those 25 |
| `variables` | the variables at that place, each as bounded text |
| `waiting` | for a run inside a handler: where the script waited when the event came |
| `hint` | a suggestion, such as the closest key of a map |
| `host` | for the host developer only (10.4) |

`Ampule.Report.format/2` makes the text. A report does not hold the text of the script. `Ampule.Report.format(report, source: text)` shows the line of the script and the marker, and without the text the place alone is shown. With `loader:` as well, the line of a place in a script module is shown: the loader is asked for the text of that module. A host whose modules are edited while runs wait gives a loader that has the texts of the program of the run, which `modules` of the program tells by their digests. **(B105)** A value is shown in at most 70 characters. A text that was cut is followed by its size, as in `"abcdefgh"... (40960 bytes)`, and a function value is shown as `#Function<fn/1>`. **(B10)** A name that was bound more than once is there once, with the value that it has at that place. **(B197)**

A list, a tuple or a map is shown as a script writes it: both forms of an atom as `:name`, a list of names with values as `[timeout: 20]`, a map as `%{name: "alice", "key" => 1}`. A map of up to 32 entries is shown in the order of its keys, so that the same map always looks the same. What does not fit is left out with `...`, and the walk that makes the text stops there, so a value that is huge to walk through costs no more than a small one. **(B20)**

A key that a map does not have gets a hint when the map has one that is like it: `the map %{name: "alice", tries: 0} has no key :nmae, did you mean :name?`. The same name in the other kind counts as well, so `state.name` on `%{"name" => 1}` is answered with `did you mean "name"?`. Only the keys of a map of up to 64 entries are looked at.

Examples from the trial:

```text
** (script error) no clause of this case matches :busy
    dialplan.amp:3:1: in the main flow
      |
    3 | case ring(uri, 20) do
      | ^
    variables there: uri = %SIP.URI{scheme: :sip, user: "alice", host: "example.com", port: nil, ...}
```

```text
** (script error) calls are nested more than 10000 deep (a function that keeps calling itself?)
    dialplan.amp:2:7: in count/1
      |
    2 |   1 + count(n + 1)
      |       ^
    called from count/1, dialplan.amp:2 (25 times)
    ... and 9975 more calls
    variables there: n = 9999
```

```text
** (script error) <> joins two pieces of text, but this is "key " and 5
    dialplan.amp:9:14: in the handler on :digit
      |
    9 |   log("key " <> key)
      |              ^
    which handles an event that arrived
    while the script was waiting at dialplan.amp:3, in route/1
    called from the main flow, dialplan.amp:6
    variables there: key = 5
```

**A report from inside a handler says where the script waited. (B92)** Its place and its calls are those of the handler, and the calls start at the handler, as in `the handler on :hangup`. Its part `waiting` is a map with `at`, the place of the wait that the event ended, `stack`, up to 5 of the calls that led to that wait, and `more_calls`, the count of the others. After a second event it is the wait inside the first handler: of the waits that a run gave up, the last one is kept. A block is named by its name and its key, where the trial has `route/1`. Section 10.5 has such a report.

**A call that went through the library says so. (B69)** The functions of the library that are written in the script language are not calls of the report: the script author did not write them. The call that went into the library names the function it went through. An entry of `stack` is a map with `in`, `file`, `line`, `times` and `through`, which is `nil` for a call that did not go through the library.

```text
** (script error) arithmetic needs numbers, but this is "a" and 2
    totals.amp:1:22: in double/1
      |
    1 | def double(x), do: x * 2
      |                      ^
    called from &double/1, totals.amp:3
    called from the main flow, totals.amp:3, through Enum.map
    variables there: x = "a"
```

Other messages of the trial: `the pattern on the left does not match {:error, :bad_uri}`, `there is no field :nmae in %{name: "alice", tries: 0}, did you mean :name?`, `this would not be a valid SIP.URI: port must be nil or a whole number from 1 to 65535`, `#Function<fn/1> cannot be called with 2 arguments`.

### 10.4 What the host developer sees in addition

When a command raises, throws or exits, the script author reads only that the command failed, at the line of the call. The report keeps the rest in its `host` part, as text: one line with the kind of the failure and its message, cut to 300 characters, and up to 8 frames of the host's stack with the number of arguments in place of the arguments. The frames end where the interpreter begins. Nothing of what was raised is kept as a term, because an exception and a stack trace can hold whole argument lists. **(B26)** `Ampule.Report.format(report, host: true)` shows it:

```text
** (script error) the command failed inside the host application
    dialplan.amp:2:17: in prefix/1
      |
    2 |   {:ok, code} = area_code(caller)
      |                 ^
    called from the main flow, dialplan.amp:6
    variables there: caller = "abc-555-0100"
    in the host application: ** (ArgumentError) errors were found at the given arguments: * 1st argument: not a textual representation of an integer
        (erts 17.1.3) :erlang.binary_to_integer/1
        (my_pbx 1.0.0) lib/my_pbx/dialplan.ex:19: MyPBX.Dialplan.area_code/1
```

A result of a command that is refused has a host part as well, without frames: `area_code/1 is declared to give {:ok, text} | :error, and gave 20`.

A value of an event that is refused is reported at the line where the script waits as well. The script author reads `the host sent the event :digit with a value that is not what the dialect declares`, and the host part says `the event :digit is declared to come with 0..9, and the host sent 11`. **(B95)**

A wrong answer of the host is reported at the line where the script waits: `the answer of the host cannot be handed to a script: :process_identifier`. When a check of the host refuses a value that holds script atoms, the host part names them (section 6.5).

### 10.5 Where a run stands

`Ampule.where/1` gives the same kind of report for a run that has not failed: one that waits, or one that is paused. It works the same on a run that was loaded from a snapshot. For a run that failed it gives the report of the error, and for a run that has ended a report of the kind `:done` without a place.

```text
waiting for the host to answer ring/2
    dialplan.amp:4:13: in route/1
      |
    4 |   outcome = ring(uri, 20)
      |             ^
    called from the main flow, dialplan.amp:15
    variables there:
        callee = "alice"
        uri = %SIP.URI{scheme: :sip, user: "alice", host: "example.com", port: nil, ...}
        attempt = %{callee: "alice", tries: 1}
```

```text
paused: the steps of this run are used up
    dialplan.amp:5:11: in count/2
      |
    5 |     count(n + 1, limit)
      |           ^
    called from the main flow, dialplan.amp:9
    variables there: n = 499, limit = 1000000
```

A run that is paused at a quota says `paused: the quota of notify/2 is used up`, at the call that went over it.

A run inside a handler says where the script was waiting when the event arrived. This is the run of section 4.5, as the library shows it:

```text
waiting for the host to answer log/1
    dialplan.amp:15:3: in the handler on :hangup
       |
    15 |   log "call from #{@caller} ended: #{cause}"
       |   ^
    which handles an event that arrived
    while the script was waiting at dialplan.amp:7, in route "internal"
    variables there: cause = :caller_left
```

### 10.6 Stepping

Because a run can be continued with `steps: 1`, a tool can run a script one step at a time and ask where it stands after each. The trial printed a line whenever the line of the script changed:

```text
15 | route("alice")
 1 | def route(callee) do                     callee = "alice"
 2 |   uri = lookup(callee)
   the script waits for lookup; the host answers %SIP.URI{scheme: :sip, user: "alice", h...}
 3 |   attempt = %{callee: callee, tries: 1}  uri = %SIP.URI{scheme: :sip, user: "alice", host: "example.com", port: nil, ...}
 4 |   outcome = ring(uri, 20)                attempt = %{callee: "alice", tries: 1}
   the script waits for ring; the host answers :no_answer
 5 |   finish(outcome, attempt)               outcome = :no_answer
```

The demo builds its step-by-step view on this (section 12.2). No separate debugger is needed.

### 10.7 Compared with Elixir

The same mistakes were made in ordinary Elixir modules and compiled with Elixir 1.20.5.

| | Elixir | Ampule in the trial |
|---|---|---|
| Place of a compile error | file and line, with the source line when compiled from a file | file, line, column, source line and marker |
| A misspelt name | reported, without a suggestion | reported, with the closest name |
| A wrong field of a struct | `KeyError` or `ArgumentError` while compiling | a sentence with the fields of the struct |
| Error while running | exception with the stack, file and line | message about the script, stack, source line, column, variables |
| Variables at the place of an error | not shown | shown, as bounded text |
| A run that waits | not applicable | where it stands, with variables, also after loading |
| Type mistakes found while compiling | yes, as warnings (`state.nmae`, `double.(1, 2)`) | no |
| Several errors and warnings in one compilation | yes | no, the first error only |
| Tools of the BEAM: debugger, tracing, observer | yes | do not apply to a script; stepping takes their place |

Elixir stays ahead in the last three rows. Warnings and several errors are planned (section 7.4). Type checks while compiling can later come from the types of the dialect (section 6.4).

### 10.8 Cost

**Measured,** the last trial version against the one before it, which made no reports for errors while running:

- A loop of tail calls: 26.2 against 27.9 ns per step. A loop with an effect: 73.7 against 64.7 ns per step, about 0.1 µs more for each wait.
- The stored state of a run that waits three calls deep: 188 against 169 bytes.
- Compiling a script of 1,718 bytes: 594 against 484 µs. The stored program: 5,322 against 3,145 bytes.
- Making the text of a report: 15 to 16 µs on average.

### 10.9 Looking into a run

**Status.** Designed on 29 December 2026 with the owner of the project. The four steps under "Building it" are built: the details of a run and their text, keeping a run that failed, what a runner gives of its run, and the tools. That part is in section 11 as well. Unless it says otherwise, a measurement is of a throwaway version that ran on a copy of version 0.3.0.

A report is small on purpose: it has the variables of one call, each cut to 70 characters. Whoever looks for a mistake often needs more: what the callers held, and more of a value. And of a run that failed nothing is left but its report. This section adds two things: the **details** of a run, with the variables of every call that has not returned, and a snapshot of a run that failed.

**A run that failed is looked into in the same way as one that is paused or waits. (B203)** All three stand at a node of the program, with variables and with what remains to be done. There is one kind of snapshot, which `Ampule.dump/2` makes, and it says which of the three its run is.

| The run | Its snapshot | Can go on |
|---|---|---|
| waits, or is paused | can be made at any time (section 8.6) | yes |
| failed | is there when the host asked for it before the run failed | no |
| has ended with a value | none: nothing is left of it | no |
| was lost by its runner (`:out_of_memory`, `:stalled`, `:worker_failed`) | none: what it held is gone with its process. The last savepoint is what there is. | from that savepoint |

#### Keeping a run that failed

```elixir
{:error, _error, run} = Ampule.run(program, context: context, keep_failed: true)
{:ok, snapshot} = Ampule.dump(run)

# later, or on another node
{:ok, run} = Ampule.load(snapshot, program)
:failed = run.status
```

**The option is given once, to `run/2`, and the run remembers it, (B207)** also in its snapshots. A script that waits for days is continued from another place in the code of the host, where an option of each call is soon forgotten. `load/3` takes the option as well, for a run that was stored without it. A run without the option is written as it was before, so the snapshots of version 0.3.0 can still be read, and version 0.3.0 can read them. That was tried with 1,070 runs in each direction.

**What the option does.** While the script runs, nothing: the machine does not see it, and a step costs what it cost. When the script fails, the machine gives the reason, the node, the variables and the continuation. The report is made of them, as today, and then they are dropped. With the option they are first counted and written, as `dump/2` counts and writes a paused run, and the failed run keeps the binary. `dump/2` then only puts the header in front, and the signature when there is a key.

**The binary is written at once, and the state is never kept. (B208)** Today a failed run can be sent to another process, because it keeps its report in the place of its state. With the state in it, a script of a few lines that nests a tuple in itself 60 times would end the VM of a host that starts its runs in a `Task`: the message would be a copy of 2^60 parts. A binary that was measured before it was written is as large as it is.

**What does not fit is refused, as for a paused run. (B205)** `dump/2` gives the error `:state_too_large`, and the host still has the error of the script with its report. For a run that failed without the option, `dump/2` raises, as it does today.

**A failed run does not go on.** `continue/2`, `resume/3`, `signal/4` and `grant/2` refuse one, as they do now. One that was loaded has the status `:failed` and is refused in the same way, and a runner that is started with one gives `{:error, {:snapshot, :failed}}`.

**A run that could not start is kept as well. (B219)** The value that the host gave for a name of the context can be wrong because of what the host was sent, so a run that fails for `:bad_context` is nothing unusual. With the option it has its report and no calls. So a host that asks for failed runs can store every one of them, and `dump/2` never raises for one.

**What the snapshot holds beside the state** is the message of the error, its hint and its part for the host developer, as text, and the values that the failing operation was given. The place, the calls and the variables of the report are made again from the state, so `where/1` gives the report of the error for a loaded run as well.

**What the operation failed on is kept as it was. (B206)** The message shows it cut, and often nothing else has it. A `case` on the result of a function, a map of six fields that no clause took, gave a message with room for three of them, and the field that mattered was not among the three. No variable held the map. The machine gives those values to the report mixed with words for the message, as in `[:length, "a list", 5]`, so each reason of an error says which of them are values of the script. They are counted after what the run holds, one by one. One that does not fit has a mark in its place, and the others are there: when a map has no such key, the map can be huge, and the key is what one wants to see. **(B218)** At most 255 values are kept, and after the first that does not fit the others are looked at up to 64 parts.

**A run that was loaded is written anew. (B220)** A snapshot that nobody signed can name limits, and the run gets them only as far as the host allows. The binary that a failed run keeps still named the others. When the host then stored the run with a signature, it would have signed them, and limits under its signature are taken as they are. So `load/3` writes the binary again from what it has checked.

#### The details of a run

```elixir
{:ok, details} = Ampule.details(run)

# the data, for a tool or for code of the host
[nearest | _callers] = details.calls
for variable <- nearest.variables, do: {variable.name, variable.value}

# the text, for a person
details |> Ampule.Run.Details.format(source: source) |> IO.puts()
```

```text
** (script error) no clause of this case matches %{carrier: "none", country: "XX", reason: "no carrier deli"... (35 bytes)}
    order.amp:4:3: in total/1
      |
    4 |   case shipping(order.country) do
      |   ^
        order = %{amount: 5000, country: "XX"}
        tax = 1050
    called from the main flow, order.amp:10
        order = %{amount: 5000, country: "XX"}
    failed on: %{carrier: "none", country: "XX", reason: "no carrier delivers to this country", status: :blocked, zone: 9}
    context: country = "XX"
```

```elixir
defmodule Ampule do
  @spec details(Ampule.Run.t(), keyword) ::
          {:ok, Ampule.Run.Details.t()} | {:error, :not_kept | :too_large | :ended}
end

defmodule Ampule.Run.Details do
  @type value ::
          number | boolean | nil | atom | String.t() | [value] | tuple | map | struct
          | Ampule.Symbol.t() | Ampule.Run.Details.Mark.t()

  @type variable :: %{name: String.t(), value: value, visible: boolean}

  @type call :: %{
          in: String.t(),
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          through: String.t() | nil,
          variables: [variable]
        }

  @type t :: %__MODULE__{
          report: Ampule.Report.t(),
          calls: [call],
          more_calls: non_neg_integer,
          failed_on: [value],
          context: [{name :: String.t(), value}]
        }

  @spec format(t, keyword) :: String.t()
end

defmodule Ampule.Run.Details.Mark do
  @type t :: %__MODULE__{
          kind: :too_large | :hidden | :function | :regex,
          text: String.t(),
          variables: [Ampule.Run.Details.variable()]
        }
end
```

In the example `shipping/1` is a command of the host, and no clause takes what it gives. The message was cut before `status: :blocked`, which is why none does. As data the same value is this, in a dialect that does not declare the names:

```elixir
%Ampule.Run.Details{
  failed_on: [
    %{
      %Ampule.Symbol{name: "carrier"} => "none",
      %Ampule.Symbol{name: "country"} => "XX",
      %Ampule.Symbol{name: "reason"} => "no carrier delivers to this country",
      %Ampule.Symbol{name: "status"} => %Ampule.Symbol{name: "blocked"},
      %Ampule.Symbol{name: "zone"} => 9
    }
  ],
  calls: [%{in: "total/1", line: 4, ...}, %{in: "the main flow", line: 10, ...}],
  ...
}
```

- **It takes any run that stands somewhere:** one that waits, is paused or failed, as it came from `Ampule` or as it was loaded. The errors are for a run that failed and was not kept or was too large, and for one that has ended with a value.
- **The values are the real ones, (B212)** in the form in which a result leaves a script: a name of the vocabulary as an atom, any other as an `Ampule.Symbol`, a struct of the host as that struct. A tool can open a large map part by part, and code of the host can compare and search. How a value is shown is the business of whoever shows it.
- **An `Ampule.Run.Details.Mark` stands where a value cannot be given.** `:too_large` is for a value that does not fit, with its first characters as text. `:hidden` is for a field that was left out. `:function` has the place where a function value was written and the variables that it holds, and `:regex` the expression as a script writes it.
- **The values are counted before they are given.** Together they have `value_parts` parts at the most, from the nearest call outwards, and the context as many again. In a run that was loaded they all fit, because they were counted when it was written. A paused run that never was a snapshot can hold a value that is small in memory and huge as a copy, and gets a mark for that value and the real ones for the others. So the details can be sent to another process, and a paused run that is too large for a snapshot can be looked into as well.
- **What the work is bounded by. (B214)** A value that does not fit was counted for nothing, and a script can hold thousands of those. So that counting has a limit of its own, ten times `value_parts`, and after it a value is looked at up to 64 parts. The first 1,000 marks of a value that does not fit have its first characters, 200 at the most, and the others have `...`. A call that would bring the variables of all calls over `value_parts` is counted with `more_calls`. The nearest call is always there.
- **A variable that cannot be read at the place,** because the branch that bound it is over, is there and is marked as not visible. The ones that can be read come first, and are counted first. **(B215)** A name that was bound more than once is visible once, with the value that a report shows (choice 197).
- **A field of a struct that scripts cannot read has a mark in the place of its value. (B209)** So whoever looks sees that something was left out. With `hidden: true` the value is there. A snapshot holds those fields in any case, because a run that goes on needs them.
- **`failed_on` is a list,** in the order in which the message names the values: for `a + b` both, for a call that no clause takes its arguments one by one. It is empty for a run that has not failed, and for an error that is not about a value of the script, such as calls that are nested too deep, a value that would have been too large, and a command that failed.
- `calls:` is the most calls, 50 when it is not given.
- `format/2` writes values as a script writes them, with the renderer of reports. It takes `source:`, `loader:` and `host:` as `Ampule.Report.format/2` does, and `width:`, the most characters of a value, 1,000 when it is not given. What it gives passes `Ampule.Report.plain/1` (rule 22 in section 9.8).

The details are not a debugger. They show one moment and change nothing. A tool that steps through a script (section 10.6) can ask for them after each step, and has then what a debugger shows.

These are not in the details, because the run does not have them: the value that a name had before a statement bound it again, a call in tail position, whose place the next call has taken, and how the script came to where it is. Stepping (section 10.6) shows those.

#### The program is needed

A snapshot has the numbers of nodes and of variables. Their names and places are in the program, so a stored run is read with its program, failed or not. **(B204)** For a host that means three things.

- **It keeps the program for as long as it wants to look into the runs that failed on it,** and not only for as long as runs wait.
- **It keeps the program itself and does not compile the text again.** The hash covers neither names nor places (section 7.3), so a program of the same script in another layout is taken, and shows its own lines and names.
- **A later version of Ampule can refuse the program,** and with it the snapshot, as for a run that waits (choice 154).

A failed run is also read like any other in that its structs are checked by the host. When the check has become stricter since, the snapshot is refused with `{:invalid_struct, why}`. Looking into a run that is in memory does not ask the host again, because its structs were checked when they came in. **(B222)**

#### Safety

- **A report is always made, and a failed run is kept only when the host asks for it.** A report is safe to log and to show to the author of the script. A snapshot holds the values of the run, with whatever personal data was in them, and the fields that scripts cannot read. Whether that is kept after a failure, where, and for how long is for the host to say.
- **The error and the report hold no value of the script.** So rule 14 of section 9.8 stays as it is, and a host that logs an error logs no more than today. The details hold values, and `inspect` shows none of them, as it shows none of a run: `#Ampule.Run.Details<failed, 3 calls>`. Showing them is a decision, made with `format/2` or with code of the host.
- **Loading is the border that it is** (section 8.6). A failed run has the same nodes, frames and values as a paused one, and they are checked in the same way. What is new is one state, three texts, and the values that the operation failed on. The state is added to the atoms that a stored run holds (rule 21), the texts have the limits of a report and pass `Ampule.Report.plain/1` when they are read, and the values are checked like those of a variable.
- **Writing the binary is not charged to the script,** which has ended. It happens once for each run and is bounded by `value_parts`.

#### In a runner

- **Two optional callbacks are given a snapshot and the state,** and answer `{:ok, state}`. **(B210)** `handle_failed/2` is called for a run that failed, and `handle_paused/2` for one that has used up its steps or a quota. A module that has one of them gets those runs, and needs no option. For a callback that it leaves out, nothing is written. A run that is too large is not given to either.
- **`handle_outcome/2` is called after them, as today.** It says what happened, and for a run that is paused it adds to the budget or gives the run up. So what the first callback has put into the state, such as the number under which the snapshot was stored, is there for the second. A run that is given more and uses that up as well is written again.
- **The snapshot of a paused run is one that can go on.** A host can give the run up, look into it, and later load it, add to its budget and let it go on. Without the callback, what the run did since its last savepoint is lost when it is given up.
- **Neither is `handle_savepoint/2`:** a host stores what that one is given as the place to start again from, and a run that failed must not take the place of the last good savepoint.
- **Neither is called** for a run that ended with a value, for one that waits, at the end of a slice, for a run whose worker is gone, and for one that did not start because its context was refused.
- **The worker tells the error first and writes the snapshot after that.** The run is written in the process that holds it, because sending its state to another one is what must not happen. That process has a limit on its memory, and a run that fails can be close to it. When the worker is killed while it writes, or does not come back in time, the host is given the error of the script and no snapshot, where it would otherwise read `:out_of_memory`. Between the two the run is over for everybody who asks: an event is refused with `:not_running`, and `snapshot/2` gives `:ended`. **(B224)** So the worker does not use the option of `run/2`, which writes before the error is given back. It holds the state for the moment between the two, and the state never leaves it.
- **A run that is paused is written before the host is told. (B223)** It is alive, and the host is about to say whether it goes on. When the worker is killed while it writes, there is no run left to add to, and the host is told so with `:out_of_memory`. With the 64 MB that a worker may take by default there is room for the largest run that may be written.
- **A run that was started with `keep_failed: true` goes on in a runner without it. (B221)** Its snapshot can come from a run outside of a runner. For the reason above, the worker takes the option off when it loads the run, and the snapshots that it makes do not have it. A host that loads one with `load/3` can give the option again.
- **`Ampule.Runner.snapshot/2` takes a snapshot from outside, and the run goes on.** A run that waits or is paused is written at once, and one that is working at the end of its slice, for which the worker looks at its messages between two slices. **(B211)** That is the answer to "what is it doing all this time?". It gives `{:error, :too_large}` for a run that holds too much at that moment, which goes on and can be asked for again, and `{:error, :ended}` when the runner ends first. Everybody who asks gets the run as it is after they asked, and one who asks while the run is being parked gets the one that is parked. **(B225)** A run that has not changed since it was written is not written again: those who ask between the same two slices, or one after the other of a run that waits, get one binary. **(B233)** It is a snapshot like any other: a host that starts a second run with it asks for the effects that follow a second time. A command that does not return holds this up as it holds up everything else, until the watchdog ends it.
- **Telemetry** has `[:ampule, :runner, :kept]` for both callbacks, with the bytes of the snapshot, whether the run failed or is paused, and what became of it: `:ok`, `:too_large`, or `:lost` for a failed run whose worker ended while it wrote. It is the one place where a host sees why a callback was not called. A snapshot that somebody asks for has no event.

#### Tools

- `Ampule.Run.Details.format/2`, for a terminal;
- a task, `mix ampule.details SNAPSHOT --program FILE --dialect MODULE --source SCRIPT`, for a run and a program that were stored in files;
- a view in the notebook *A dialplan*, with the script on one side, and on the other the calls, the variables of the chosen one, and values that open part by part. The same view shows a run that waits, one that is paused and one that failed.

**The task** is run in the project that has the dialect. It compiles the project and does not start the application. Its options are those of `details/2` and `format/2`, and `--limit` for a run that was given more than its dialect allows.

- **`--program` or `--source` is enough. (B228)** Without a stored program the script is compiled. When it is another version of the script, the hash is another, and the task says so and shows nothing. With both, the program of the file is taken, and the script is only there to show its lines.
- **The signature is not looked at, (B229)** because a key on a command line is a key in the history of a shell. Everything else of a snapshot is checked, as always when one is loaded.
- **Each thing that can be wrong has a sentence of its own:** a file that is not there, a snapshot in the place of a program, a script that does not compile, a dialect that lacks what the program uses. A check of a struct that needs the running application fails, and `mix do app.start + ampule.details` starts it first.

**The view** draws its values with a few lines of its own code, as elements of HTML that the browser opens and closes. **(B230)** `Kino.Tree` was meant for that. It raises for a map with a key that is a struct, which every map of a script has whose names are not in the vocabulary. Every text is escaped. A value is opened up to ten levels deep, with 100 parts of each: without that, a list that a script had nested 40,000 times in itself took 14 seconds and gave 5 MB, and with it 5 ms and 1 KB.

#### What was measured

3,000 scripts of the generator of the fuzz tests were run with the default limits, each in a process of 64 MB. A run that failed was written in the form of today, as a paused run that stands at the node of its failure.

| | Run to the end | Stopped at a random step |
|---|---|---|
| Runs | 2,033 failed | 678 paused, 1,331 waited, 699 had failed |
| Written, and read back with the same report | 1,711 | 555, 1,331 and 689 |
| Too large | 322 | 123, 0 and 10 |
| Bytes: in the middle, 95 of 100, at the most | 586, 503,087, 1,080,446 | 537, 11,441, 639,514 |
| To write, in µs | 9, 2,495, 6,781 | 8, 47, 5,520 |
| To read, in µs | 30, 5,107, 16,280 | 26, 96, 11,784 |

- **No snapshot was refused when it was read, and none gave another report.** The place, the calls and the variables were compared, and the details of the loaded run were the same as those of the run before it was written.
- **Making the details** took 11 µs in the middle and 1.8 ms at the most. The throwaway version made every value into a text of up to 1,000 characters.
- **The version that was built,** which gives the values themselves, was measured on the same scripts, stopped at a random step. It took 67 µs in the middle, 1.1 ms for 95 of 100 and 10 ms at the most, and as a copy the details had 4 KB, 22 KB and 8.9 MB. The 123 paused runs that are too large for a snapshot all have details, and 119 of them a mark for what does not fit.
- **Scripts that were written to make it slow** came to 46 ms, with 20,000 variables that each hold a tuple of 2^60 parts, and to a copy of 17 MB, with 98,000 variables in 50 calls. A run that holds nearly 100,000 parts in function values needs a process of 12 MB for its details, as much as for its snapshot.
- **Keeping a run that failed, as it was built,** was measured on another 3,000 scripts, which ran to their end. Of 2,124 that failed, 1,801 were kept, and each came back from its snapshot as the same run, with the report of its error. 323 were too large. The option took 5 µs in the middle, 2.5 ms for 95 of 100 and 9 ms at the most. A snapshot had 711 bytes, 538 KB and 1.1 MB. Reading it back, which writes it again, took 33 µs, 8 ms and 27 ms, and the details 56 µs, 5 ms and 16 ms. 1,256 of the runs had failed on a value of the script, and ten of those on one that did not fit.
- **A script that does not fail** takes as long with the option as without it.
- **Keeping a run takes memory in the process that runs it,** as much as storing a paused run. The worst that the fuzz tests found is a script that puts function values into each other until they have nearly 100,000 parts. It runs in a process of 1 MB, and needs 16 MB when it is kept, 24 MB when it is loaded and 32 MB for its details. The same script, paused shortly before it fails, needs 16 MB, 24 MB and 20 MB. Simple scripts are far from that: one with two orders in a list takes 128 KB with the option and without it, and one with 10,000 orders 8 MB in the place of 4 MB. Of 357 random scripts that were kept, half needed 512 KB or less to run and be kept, and the largest 24 MB.
- **A runner that is asked for its run all the time** was measured with five scripts that work without end, under the default limits, for six seconds each. A script with nothing in hand gave 1,995 snapshots, each after some 3 ms, which is the rest of a slice. With values of nearly the largest size in hand and a lot of garbage made beside them an answer took 4 ms in the middle and 9 ms at the most, and the worker took 10 MB in the place of 7 MB. No run was lost by it. Most of those answers were `:too_large`: a script in the middle of an `Enum.map/2` over 45,000 elements holds more than 100,000 parts.
- **The largest run in a small worker:** the tower of functions with 14 levels runs in less than 1 MB, and has 475 KB as a snapshot. In a worker of 8 MB the host is given its error and no snapshot, and in one of 64 MB both. With 15 levels it is too large, which is found without memory being taken: the worker of 1 MB lives.
- **One failed run in six was too large.** The generator makes large values on purpose. Most often it was a script that calls itself without end, which holds 10,000 calls when it fails, or one that made a value over a limit.
- **No process was killed while it wrote.** That the worker tells the error first is a precaution, and costs nothing.

#### Building it

Each step is of use without the next.

1. `Ampule.details/2` and `Ampule.Run.Details.format/2`, for a run that waits or is paused. That works for every run that is stored today. (done)
2. `keep_failed: true`, and `dump/2`, `load/3`, `where/1` and `details/2` for a run that failed. (done)
3. `handle_failed/2`, `handle_paused/2` and `Ampule.Runner.snapshot/2`. (done)
4. The task and the view in the notebooks, and a part of the guide on debugging. (done)

It is done when the fuzz test of stored runs writes and reads every run that fails and holds its report against that of the error, the tests that change snapshots at random do so with failed runs as well and none of them goes on, and the tests of `Ampule.Test.Intact` show that the details have no field that scripts cannot read unless it was asked for. Every reason of an error has a test that says which of its values are kept.

## 11. The public interface

### 11.1 Modules

| Module | Purpose |
|---|---|
| `Ampule` | Compiling and running: `compile/3`, `run/2`, `resume/3`, `signal/4`, `continue/2`, `grant/2`, `where/1`, `details/2`, `dump/2`, `load/3`, `drive/3`, `eval/2` |
| `Ampule.Dialect` | `use Ampule.Dialect` and its declarations, the struct that describes a dialect, `reference/1` |
| `Ampule.Program` | A compiled script, with its `hash` and its `id`: `dump/1`, `load/3`, `entries/1` |
| `Ampule.Run` | The state of a run |
| `Ampule.Run.Details`, `Ampule.Run.Details.Mark` | What a run holds where it stands (section 10.9): `Ampule.Run.Details.format/2`, and what stands where a value cannot be given |
| `Ampule.Request` | What a script asks of the host |
| `Ampule.Error`, `Ampule.Report` | An error of a run, and the report that describes a place in a run: `Ampule.Report.format/2` |
| `Ampule.Diagnostic` | A finding of the compiler: `format/1` |
| `Ampule.Limits` | The limits of section 9.7: `new/1`, `merge/2`, `ceiling/1`, `valid?/1` |
| `Ampule.Symbol` | A script atom as host code sees it |
| `Ampule.Runner` | The process that owns a run (section 8.8): `use Ampule.Runner` and its callbacks, `start_link/3`, `start/3`, `reply/3`, `signal/3`, `park/2`, `snapshot/2`, `info/1` |
| `Ampule.Regex` | The guarded regular expressions for commands (section 9.5): `match/3`, `run/3`, `named_captures/3`, `scan/3` |

There is one task for Mix, `mix ampule.details`, which shows a stored run (section 10.9).

Everything else is internal and has `@moduledoc false`: the reader of Elixir's syntax tree, the compiler, the machine, the door, the library, the matcher for regular expressions, the worker of a runner, the storage of programs and the application that starts it.

### 11.2 Types and functions

```elixir
defmodule Ampule do
  @type dialect :: module | Ampule.Dialect.t()
  @type source :: String.t()
  @type loader ::
          (name :: String.t() -> {:ok, source} | {:ok, source, [file: String.t()]} | :error)

  @type outcome ::
          {:done, term, Ampule.Run.t()}
          | {:waiting, Ampule.Request.t(), Ampule.Run.t()}
          | {:paused, :slice | :budget | {:quota, atom}, Ampule.Run.t()}
          | {:error, Ampule.Error.t(), Ampule.Run.t()}

  @spec compile(source, dialect, keyword) ::
          {:ok, Ampule.Program.t()} | {:error, [Ampule.Diagnostic.t(), ...]}
  @spec run(Ampule.Program.t(), keyword) :: outcome
  @spec resume(Ampule.Run.t(), term, keyword) :: outcome
  @spec signal(Ampule.Run.t(), atom, term, keyword) :: outcome
  @spec continue(Ampule.Run.t(), keyword) :: outcome
  @spec grant(Ampule.Run.t(), keyword) :: Ampule.Run.t()
  @spec where(Ampule.Run.t()) :: Ampule.Report.t()
  @spec details(Ampule.Run.t(), keyword) ::
          {:ok, Ampule.Run.Details.t()} | {:error, :not_kept | :too_large | :ended}
  @type load_error ::
          :not_a_snapshot
          | {:format, non_neg_integer}
          | :bad_signature
          | {:unknown_program, binary}
          | {:damaged, String.t()}
          | {:invalid_struct, String.t()}

  @spec dump(Ampule.Run.t(), keyword) :: {:ok, binary} | {:error, Ampule.Error.t()}
  @spec load(binary, Ampule.Program.t() | (binary -> Ampule.Program.t() | nil), keyword) ::
          {:ok, Ampule.Run.t()} | {:error, load_error}
  @spec drive(outcome, (Ampule.Request.t() -> {:reply, term} | :park), keyword) :: outcome
  @spec eval(source, keyword) ::
          {:ok, term} | {:error, Ampule.Error.t() | [Ampule.Diagnostic.t(), ...]}
end

defmodule Ampule.Request do
  @type t :: %__MODULE__{id: pos_integer, effect: atom, args: [term], savepoint: boolean}
end

defmodule Ampule.Run do
  @type status :: :waiting | :paused | :done | :failed
  @opaque state :: tuple

  @type t :: %__MODULE__{
          program: Ampule.Program.t(),
          status: status,
          request: Ampule.Request.t() | nil,
          steps: non_neg_integer,
          effects: %{atom => pos_integer},
          quotas: %{atom => pos_integer},
          limits: Ampule.Limits.t(),
          keep_failed: boolean | :later,
          state: state
        }
end

defmodule Ampule.Run.Details do
  @type value ::
          number | boolean | nil | atom | String.t() | [value] | tuple | map | struct
          | Ampule.Symbol.t() | Ampule.Run.Details.Mark.t()

  @type variable :: %{name: String.t(), value: value, visible: boolean}

  @type call :: %{
          in: String.t(),
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          through: String.t() | nil,
          variables: [variable]
        }

  @type t :: %__MODULE__{
          report: Ampule.Report.t(),
          calls: [call],
          more_calls: non_neg_integer,
          failed_on: [value],
          context: [{name :: String.t(), value}]
        }

  @spec format(t, keyword) :: String.t()
end

defmodule Ampule.Run.Details.Mark do
  @type t :: %__MODULE__{
          kind: :too_large | :hidden | :function | :regex,
          text: String.t(),
          variables: [Ampule.Run.Details.variable()]
        }
end

defmodule Ampule.Program do
  @type missing ::
          {:feature, atom}
          | {:library, String.t()}
          | {:command, String.t(), non_neg_integer}
          | {:effect, String.t(), non_neg_integer}
          | {:context, String.t()}
          | {:struct, String.t()}
          | {:field, String.t(), String.t()}
          | {:build, String.t()}
          | {:event, String.t()}
          | {:entry, String.t()}
          | {:atom, String.t()}

  @type load_error ::
          :not_a_program
          | {:format, non_neg_integer}
          | {:damaged, String.t()}
          | {:missing, [missing, ...]}

  @type module_version :: %{name: String.t(), file: String.t() | nil, digest: binary}

  @spec dump(t) :: binary
  @spec load(binary, Ampule.dialect(), keyword) :: {:ok, t} | {:error, load_error}
  @spec entries(t) :: [atom | {atom, String.t() | integer | atom | Ampule.Symbol.t()}]
end

defmodule Ampule.Symbol do
  @type t :: %__MODULE__{name: String.t()}
end

defmodule Ampule.Diagnostic do
  @type t :: %__MODULE__{
          severity: :error | :warning,
          message: String.t(),
          hint: String.t() | nil,
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          excerpt: String.t() | nil
        }
end

defmodule Ampule.Error do
  @type t :: %__MODULE__{reason: atom, message: String.t(), report: Ampule.Report.t()}
end

defmodule Ampule.Regex do
  @type reason ::
          :text_too_long | :invalid_text | :match_limit | :depth_limit | :timeout | :too_large

  @type option ::
          {:max_bytes, pos_integer}
          | {:match_limit, pos_integer}
          | {:depth_limit, pos_integer}
          | {:timeout, pos_integer}
          | {:memory, pos_integer}

  @spec match(Regex.t(), binary, [option]) :: {:ok, boolean} | {:error, reason}
  @spec run(Regex.t(), binary, [option]) :: {:ok, [binary] | nil} | {:error, reason}
  @spec named_captures(Regex.t(), binary, [option]) ::
          {:ok, %{String.t() => binary} | nil} | {:error, reason}
  @spec scan(Regex.t(), binary, [option]) :: {:ok, [[binary]]} | {:error, reason}
end

defmodule Ampule.Runner do
  @type runner :: GenServer.server()
  @type state :: term
  @type outcome ::
          {:done, term}
          | {:error, Ampule.Error.t()}
          | {:paused, :budget | {:quota, effect :: atom}}

  @type option ::
          {:program, Ampule.Program.t()}
          | {:context, map | keyword}
          | {:entry, term}
          | {:limits, keyword}
          | {:snapshot, binary}
          | {:sign, binary}
          | {:verify, binary}
          | {:memory, pos_integer}
          | {:watchdog, pos_integer | :infinity}
          | {:slice, pos_integer}
          | {:max_events, non_neg_integer}
          | {:metadata, map}
          | GenServer.option()

  @type on_start :: {:ok, pid} | :ignore | {:error, {:already_started, pid} | term}

  @callback init(arg :: term) :: {:ok, state} | {:stop, reason :: term}
  @callback handle_effect(Ampule.Request.t(), state) ::
              {:reply, answer :: term, state}
              | {:wait, state}
              | {:park, state}
              | {:stop, reason :: term, state}
  @callback handle_savepoint(snapshot :: binary, state) ::
              {:ok, state} | {:stop, reason :: term, state}
  @callback handle_failed(snapshot :: binary, state) :: {:ok, state}
  @callback handle_paused(snapshot :: binary, state) :: {:ok, state}
  @callback handle_outcome(outcome, state) :: {:stop, state} | {:grant, keyword, state}
  @callback handle_info(message :: term, state) ::
              {:noreply, state}
              | {:reply, request_id :: pos_integer, answer :: term, state}
              | {:signal, event :: atom, value :: term, state}
              | {:park, state}
              | {:stop, reason :: term, state}
  @optional_callbacks handle_savepoint: 2, handle_failed: 2, handle_paused: 2, handle_info: 2

  @spec start_link(module, term, [option]) :: on_start
  @spec start(module, term, [option]) :: on_start
  @spec reply(runner, pos_integer, term) :: :ok | {:error, :not_waiting | :not_running}
  @spec signal(runner, atom, term) :: :ok | {:error, :full | :not_running}
  @spec park(runner, timeout) :: {:ok, binary} | {:error, :ended | :not_running}
  @spec snapshot(runner, timeout) ::
          {:ok, binary} | {:error, :too_large | :ended | :not_running}
  @spec info(runner) ::
          %{
            status: :working | :waiting,
            request: Ampule.Request.t() | nil,
            steps: non_neg_integer,
            events: non_neg_integer,
            program: binary
          }
          | {:error, :not_running}
end
```

`Ampule.eval/2` runs a script in the default dialect. Its option `enable:` switches features on that the default dialect has switched off, as in `Ampule.eval(script, enable: [:regex])`. **(B121)**

The structs `Ampule.Program`, `Ampule.Report`, `Ampule.Limits` and `Ampule.Dialect` are described in sections 7.2, 10.3, 9.7 and 6.11.

`Ampule.Error` is an exception, so a host can raise it and `Exception.message/1` works on it. A run in a runner can end with three reasons that the functions of `Ampule` never give: `:out_of_memory`, `:stalled` and `:worker_failed` (section 8.8). **(B126)**

### 11.3 Rules of the interface

- **Every public function has a `@doc`, a `@spec` and at least one doctest.** Every public struct has a `@type t` and a `@typedoc`. What a host must not rely on is an `@opaque` type.
- **No public function raises because of something a script does.** Raising is for misuse by the host (section 8.2).
- **`inspect` shows no value of a script.** A run, a program and a function value have `Inspect` implementations of their own, such as `#Ampule.Run<paused, 50 steps>`. Whatever options `inspect` is given, and whatever a log line or a crash report prints, nothing that a script holds is walked or shown (rule 14 in section 9.8). **(B11)**
- **The functions of `Ampule` start no process,** with one exception: `compile/3` parses in a process of its own (section 7.1).
- **Ampule is an OTP application with one process,** which gives out the room for the programs that runners share (section 8.8). It has nothing to do for a host without a runner. Its settings are `config :ampule, shared_bytes:`, the most that those programs take together, `shared_programs:`, how many of them there are at the most, and `shared_pace:`, the milliseconds between two programs that are taken out. **(B129, B170)**
- **A function of `Ampule.Runner` does not exit because a runner is gone.** It gives `{:error, :not_running}`. What a callback gives back in a form that it cannot have raises `ArgumentError` in the runner, with a message that names the callback and the forms that it has.
- **`Ampule.eval/2` is the bare language for a text from a stranger. (P16)** `Ampule.eval("@price * 1.21", context: %{price: 100})` returns `{:ok, 121.0}`. Without a dialect, the names of the context are those of the `context:` option. With the option `dialect:` the text is run in that dialect. A script that asks for an effect in it ends with an error, because nobody answers. A script that uses up the steps of its run gives an error with the reason `:out_of_steps`, whose report says where the script was. **(B27)** It is the shortest way to show the library, and most doctests use it.

## 12. Documentation, demo and testing

### 12.1 Documentation

The documentation is generated with ExDoc from the code.

- **Module docs** explain each public module with an example that runs.
- **Function docs** have doctests.
- **Guides** come along as extra pages: getting started, writing a dialect, the language for script authors, hosting runs (effects, savepoints, events), limits and safety, debugging scripts, and a one-page summary of the language.
- **The reference of a dialect** is generated (section 6.11), so a host has documentation for its script authors without writing it.
- **Examples cannot go stale.** Elixir examples are doctests. Script examples in the guides are compiled by a test that takes them out of the pages.
- **Specs are checked** by Dialyzer in the build, and the code compiles without warnings.
- **This document stays in `docs/`** and is changed when a decision changes.

**The guides, as built.** Seven pages in `guides/`: getting started, writing a dialect, the language, the language on one page, hosting runs, limits and safety, and debugging scripts. They are extra pages of the generated documentation, in a group of their own. The README names the most important ones where it begins, and all of them under *Documentation*.

**Every example of a page is run, and what the page shows is compared. (B132)** The design asked for the scripts in the guides to be compiled. `Ampule.Test.Pages` does more, because a page that shows a result which the library no longer gives is as stale as one whose script does not compile. A comment in front of a block says what the block is:

| Mark | The block |
|---|---|
| none, on an `elixir` block | is code of a host. It is evaluated, with what the blocks before it bound. A block that the compiler warns about fails. |
| `<!-- script -->` | is the text of a script, and is run with `Ampule.eval/2`. The mark can name a dialect, a context and features, and say that the script is only compiled or that it must fail. With `as: :source` the blocks of a host after it have the text in a variable of that name. |
| `<!-- script: lines: true -->` | is a script whose lines say what they give, as in `div(7, 2)  # => 3`. The script is run up to each such line. |
| `<!-- result -->`, on a `text` block | must show the value that the block before it gave. |
| `<!-- output -->`, on a `text` block | must show the text that the block before it gave: a text as it is, or the diagnostic or the report of a script that failed. |
| `<!-- not run -->` | is left alone. |

The seven guides and the README have 120 blocks that are run, 72 of a host and 48 scripts, 87 blocks whose text is compared, and 73 lines that say what they give. `test/ampule/pages_test.exs` has one test for each page.

- **A page is checked in a VM of its own. (B133)** Pages define modules, and two pages use the same name for different ones. A VM for each keeps them apart, takes a third of a second, and the pages are checked side by side.
- **The value of a script is shown as its author would write it:** `:waiting`, and not the `Ampule.Symbol` that the host is handed. The checker makes atoms of those names. They are names of a page of the repository, and they are gone with the VM of the page. The keys of a map are shown in their order: without that, a page showed a map of a script in one order in one VM and in another in the next, because the VM keeps atoms in the order in which it first saw them.
- **Elixir's evaluator is given the text of a page,** which is a file of the repository, and never the text of a script author.
- **`Ampule.Test.Pages.fill/1` writes into a page what its examples give.** Nobody copies output by hand, and what is reviewed is the change of the page.
- **What the checker found while the pages were written:** the README showed a struct in the block that defines it, which Elixir does not compile; a guide showed a frame of the stack of the host that names the version of the VM; a list of one small number was shown as a charlist; and a snapshot of a runner that was not signed was loaded with `verify:` in an example, which is refused.

**A newcomer's path was tried. (B137)** The plan asks that a newcomer gets from the README to a running dialect with the documentation alone. An agent that knew nothing of Ampule was given the README and the guides, and was told to read nothing else: no code, no tests, no design. It was to build a dialect for a domain that the pages do not use, the triage of helpdesk tickets, with a command, effects with a savepoint and a quota, an event, and a runner, and to test all of it. Its dialect compiled and its first run worked at the first try, and its eleven tests passed after six rounds, most of which went into the exact texts of reports. It read nothing but the pages. It reported two sentences that were wrong and eleven things that it had to guess, and the guides were changed for each:

- **Wrong:** a guide said that a signed snapshot which was changed is refused, which holds only when `load/3` is given `verify:`; and that a run is stored at a savepoint, which only a runner does.
- **Missing:** the table of the types; what a wrong context gives; `grant/2` for steps, and that a grant adds; the answer `{:grant, grants, state}` of `handle_outcome/2`; an example of `park/2`; which callbacks a module can leave out, and the options of `start_link/3`; that `eval/2` makes an error of a run that is paused; the value of an event and the mistakes of a host with events; `vocabulary` inside a module; the third argument of `drive/3`; and that the text of a report has no line feed at its end.

This is one try by one reader, and a reader of this kind forgives less and knows more Elixir than some. It shows that the path exists, and not that every newcomer finds it.

### 12.2 Demo

**First, two Livebook notebooks** in `demo/`. They are documentation that can be tried.

1. **A dialplan.** The telephony dialect of section 4 is defined in a cell. The script is edited in a text field, and the diagnostics of the compiler show while typing. The script runs against a pretended phone system in which the reader clicks the answers: answered, busy, no answer, hang up. A log shows each effect, and a step-by-step view shows each line with its variables (section 10.6).
2. **A document process.** The flow of section 5.8 runs up to the review and parks. The notebook shows the snapshot and its size, kills the process that owns the run, and starts again from the snapshot. A review inbox lets the reader approve or reject, and a deadline arrives as an event.

**Later, a LiveView playground** in `demo/playground` with both dialects, an editor with live diagnostics, a live log of effects, the review inbox and the kill-and-restart button.

The code of the notebooks is run by a test, so that the demo keeps working.

**The notebooks, as built.** `demo/dialplan.livemd` and `demo/document_process.livemd`. Both install Ampule from the repository that they lie in, and are pages of the generated documentation as well.

1. **A dialplan** has the dialect of section 4 in a cell, with a struct of two fields in place of `SIP.URI`, and the reference that Ampule writes from it. The script stands in a text field, and what the compiler says about it shows under the field at every change. A form starts a call at a route, for a number. The phone system of the notebook answers `lookup`, `log` and the like by itself, and the reader says how a phone that rings ends: answered, busy, no answer, or the caller hangs up. A log shows every request with what it gave, and one that was given up for an event. Next to it stands the script, with a mark at the line where the run stands and the variables there. With "line by line" the run is given one step at a time, and a button lets it go on to its next line (section 10.6): steps of one, until the place is on another line, 1,000 for a click at the most. Under the log are the functions that have not returned, and the variables of the one that is chosen, whose values open with a click, also for a script that failed (section 10.9). A last section has four scripts that mean harm, a call outside of the dialect, a loop without end, a text of a gigabyte and a thousand lines to the log, with what Ampule answers to each.
2. **A document process** has the flow of section 5.8, which reads its document from the context, a runner with its callbacks, and an office: a store for the snapshot, an inbox for the review, and a log. Buttons start a flow, park it, kill its runner, start it again from the store, approve or reject the review, and let the deadline pass. The notebook shows the process that owns the flow, the size of the snapshot, 472 bytes, the request in the inbox, and where the stored run stands with its variables, which `Ampule.load/3` and `Ampule.where/1` tell from the snapshot alone. After a kill, an answer has nobody to go to, and the notebook says so. A new runner takes the run from the store and asks for the review again, under the same number.

- **The code of a notebook is in plain modules that its cells define, and Kino only draws. (B135)** A call is a struct with a run and a log, and each thing that a reader can do is a function on it. What is shown is a text in Markdown that a function gives. One process takes the events of the form and the buttons, one after the other. So a reader sees all of the code of a host, and a test can call it.
- **The notebooks are run by a test, without Livebook. (B134)** `Ampule.Test.Notebook` evaluates the cells of a notebook in their order, each with what the cells before it bound, and raises for a cell that the compiler warns about. A click, a change of the form and a submit are sent to the control as the message that Livebook sends, and a frame is asked what it shows. `test/ampule/demo_test.exs` plays a reader with that, in 30 tests: every way a call can go, the compiler while the script changes, a call line by line through a function and through the handler, the look inside a script that waits, is paused or failed, a flow that is approved, rejected, overtaken by its deadline, killed and taken up again, parked and taken up again, and every button that has nothing to do. Kino is a dependency of the tests for this, which adds to the list of P24.
- **Nine mistakes were planted in the notebooks and the pages,** one at a time: a script that gives up a try too early, a compiler that is not asked when the script changes, an effect that is no savepoint any more, a snapshot that is not kept, an answer that is never sent, a slice of two steps, a wrong result on a page, a wrong line of the summary, and a function that the library does not have. The tests found eight. The slice of two steps changes nothing that a reader of that notebook sees.
- **What the test does not show.** *A dialplan* was opened in Livebook 0.19.13 on 29 December 2026, installed by its first cell, and played in a browser: a call that is busy, the look into the outer function, and a script that fails. The pictures showed what no test had: seven buttons that did not fit in a row, and the values far below the script. Both were changed. *A document process* has not been opened there. The test knows nothing of how they look, of the installation in the first cell, or of the part of Kino that runs in the browser, such as the delay after which a change of the text field is sent. It asks a frame what it shows with a function of Kino that is not documented, so a new version of Kino can break the test without breaking the notebooks.
- **"Parks" was read as two buttons. (B136)** The design says that the flow runs up to the review and parks, and that the notebook then kills the process that owns the run. A run that is parked in the sense of section 8.8 has no process to kill. So the flow waits at the review with its runner alive, and the reader can end that runner in good order, which is parking, or kill it.

### 12.3 Testing

- **The build is one command,** `mix ci`: formatting, compiling without warnings, Credo, the tests, Dialyzer and the documentation. A GitHub Actions workflow runs the same command. It is started by hand until Actions can run for the repository, so until then the build runs on the developer's machine before every push.
- **Unit tests and doctests** for every construct of the language and every function of the library.
- **Property tests:**
  - compiling the same text twice gives the same program;
  - a run in one call and the same run in many small calls give the same result and the same count of steps;
  - a run that is dumped and loaded at any wait continues exactly as one that was not;
  - the door agrees with a checker that is written separately, on random terms;
  - the counted comparison agrees with `==` on ordinary values;
  - the matcher for regular expressions agrees with the BEAM's engine on the patterns both support;
  - every library function agrees with the Elixir function of the same name on ordinary values.
- **Fuzz tests.** The five of the trial are built again, and each new operation and library function goes into their generators.

  | Fuzz test | In the trial |
  |---|---|
  | Random hostile scripts against the interpreter | 60,000 scripts, 10.5 billion steps |
  | Random and damaged texts against the compiler | 30,000 texts |
  | Events and script modules | 20,000 scripts with handlers, events at random waits. As built, for events and for script modules: see below. |
  | Atoms and structs | 200,000 random terms at the door; 40,000 scripts answered with random host values. As built: see below. |
  | Error reports | 40,000 scripts |
  | Stored runs and stored programs that somebody changed | not in the trial |
  | Regular expressions against the BEAM's engine | 28,387 pairs of pattern and text. As built: see below. |
  | A runner against the functions of `Ampule` | not in the trial. As built: see below. |

  A fuzz test passes when there is no exception, no internal error, nothing stopped from outside by the memory limit or the watchdog, every call of bounded steps within a time limit, no atom made from script text, every report small and with a place, and no broken value handed to the host.

  The generator of the trial has a known weakness: about nine in ten of its scripts end early on a type error, so long interactions are thinly covered. The real generator also makes scripts that are right in their types.

  **The fuzz test of structs, as built. (B84)** Its scripts are written for a dialect with five structs: one that scripts build, with a struct inside it and a strict check, one with a hidden field, a handle, one that scripts only read, and one whose functions fail on request. Seven statements in eight build, change, read, match and hand over structs. The eighth tries what must not work: a value that the check refuses, a hidden field, a struct that a script cannot make, each function of the library with a struct where it takes something else, a map with the key `__struct__`. The host answers with terms of its own, sound and broken, stores the run at every request and goes on with what it loads. `Ampule.Test.Intact`, which was written apart from Ampule, looks at everything that reaches the host: the arguments of every command and of every request, the result, and the text of every report. It knows what the code of the host counts on in each struct. The hosts of the test put one word into every hidden field and into nothing else, so that word anywhere else is something that got out, and a handle without it is one that the host did not make. Half of the scripts run in a dialect whose vocabulary has the names of the hidden fields, because a script that cannot write such a name would be kept from the field by that alone. Six mistakes planted in Ampule one at a time were each found: a change without the check, a hidden field that can be read, one that can be set, `Map.put/3` that takes a struct, a pattern for a map that matches a struct, and `inspect/1` that shows hidden fields.

  A second fuzz test counts the atoms of the VM around scripts that have a name of their own choosing in every place where a struct can stand, with a host that answers with that name and with snapshots in which the name of a struct or of a field was replaced by it.

  The scripts of the other fuzz tests work with two structs of the dialect of the tests as well, so structs are in the scripts that are compared with Elixir, stored at every stop, and changed where they are stored.

  **The fuzz test of events and blocks, as built. (B98, B99)** The dialect of the tests declares three events: one that takes any value, one that takes a number from 0 to 9, and one without a value. Most scripts of the generators have handlers, for one, two or all three of them, and a handler does what a main flow does: it computes, calls functions, asks the host and fails. One flow in four asks the host before it does anything else, so that an event finds a run with all of its steps left. For each script the host of the test has a list of moves: at each wait it answers, or it sends an event, with a value that the event takes most of the time. Each event is held to its rules. A value that the event does not take ends the run with `:bad_event` where it waits, and nothing else does. An event without a handler ends the run with `nil`. The steps only grow. The same event to the same run gives the same end. Calls of a few steps end where one call ends. A run that is stored inside the handler and loaded is the same run, and goes on to the same end. A report says where the script waited exactly when a handler took the run over, and its calls start at the handler that took it over last. A second property runs scripts of blocks from each of their blocks, in a dialect with an entry for each kind of key. Seven mistakes planted in Ampule one at a time were each found: an event whose value is not checked against its type, one whose value does not pass the door, a handler on top of the flow that it replaces, a handler that is not given its value, a handler that takes every event, a block that starts at the main flow, and a snapshot that does not take the frame of a handler.

  The fuzz test of stored runs sends an event to half of its runs before it stores them, so that runs are changed where they are stored inside a handler, and it runs scripts of blocks as well. The test of atoms has scripts with a name of their own choosing as the key of a block, as the event and as the variable of a handler, and a stored program whose blocks and handlers were given that name.

  **The fuzz test of script modules, as built. (B108)** `Ampule.Test.Generators.modular/1` writes each script twice: once with its functions in it, and once with every function in one of three modules that import each other, where the script keeps its imports, its main flow, its blocks and its handlers. About half of the functions are called by the name of their module wherever they are called, and a function that only its own module names is written with `defp`. Both scripts run under the same random limits, and the one in modules is held to these rules. It compiles. The loader is asked once for each module and for nothing else. The program lists the modules with the digests of their texts, and needs `:import`. It does what the other script does: the same result after the same steps, the same request to the host, the same error with the same message, in the function of the same name and after the same calls. Every place of its reports names the module of the function that it is in, and none in the script itself. In calls of a few steps it ends where one call ends. Stored and loaded it is the same program, and a run of it that is written out and read back at its stops ends where the others end. A second property makes a function private that is called from outside of its module, and the script must be refused with a message that names that function.

  Half of the scripts of the fuzz tests of events and of stored runs are built from modules, and a script of those tests that does not compile now breaks a rule. The compiler is given scripts with a module that has gone wrong, and must answer with a diagnostic that points into the text of that module. The test of atoms has a name of its own choosing as the name of a module, of a function in one, of a module that is not there and of one that is no module, and a stored program whose modules were given that name. Seven mistakes were planted in Ampule one at a time: a module that sees the imports of the script, a module that is fetched each time it is named, a call by the name of a module that leaves no frame behind in the main flow, a private function that can be called from outside, a program that does not need `:import`, a function value of a module that reports place in the script, and function values with a name that modules share. The fuzz tests found the first six. The seventh needs two modules with a function of the same name, which the generator does not write, and a unit test finds it. The first long run of these tests found a mistake that was not planted: a module with clauses where its functions stand, as in `defmodule M do x -> 1 end`, made `Ampule.compile/3` raise.
  **The fuzz test of regular expressions, as built. (B122)** `Ampule.Test.Patterns` makes patterns at random out of everything that a pattern can have and out of some things that it cannot, with random modifiers, and texts out of the characters that the patterns name, ends of lines of every kind and characters beyond ASCII. Five rules are held to them. The matcher finds what the BEAM's engine finds, for the first match and for all of them, with the place of every group, and a pattern that it does not take is refused with a message and a place inside the pattern. A search that is done in pieces of a random size, with what it stands at written out and read back between two pieces, finds the same. The work of a search is under a bound that grows with the length of the text and the size of the pattern and with nothing else. Each function of `Regex`, the three of `String` and `=~` give in a script what Elixir gives for the same text of a call. And a run that searches a long text, stopped every few hundred or thousand steps, stored and loaded each time, ends as it does in one call, in the same number of steps.

  The engine can be made slow by a random pattern, which is why scripts do not get it. So the test asks it in a process with a limit on its memory and its time, with a limit on its tries, and leaves out a pair on which it gives up. Elixir's own functions have no such limit and are asked only about a pair that the engine did not give up on. Elixir's evaluator is given text that the test made, and never text of a script author.

  The generators of the other fuzz tests write regular expressions into their scripts: tests with `=~`, the functions of `Regex` and of `String` with 14 patterns, long searches, calls that are refused for their size, and a regular expression where none can stand. So they are in the scripts that are compared with Elixir, stored at every stop, and changed where they are stored, where a run can be in the middle of a search. The test of atoms has a name of its own choosing as the name of a group, as a modifier, as an option and in every place of a pattern where a name can stand.

  Nine mistakes were planted in the matcher: the order of two ways swapped, `$` at the wrong place before a last line feed, a match that took nothing counted twice, a search that forgets its best match when it goes on, threads that are not folded, the place between a carriage return and a line feed, a dot that takes a line feed, a character of three bytes counted as two, and a byte beyond ASCII as part of a word. The short run of every build found seven of them. The one about the carriage return was found at 30 times the size, and is found by `mix fuzz`. The threads that are not folded were found by a test with fixed patterns in the same file, as a process that ran out of the memory it was given. The unit tests had missed two of the nine, and have trials for them now. The fuzz test also found a mistake that was not planted, in the guard for commands and in the test's own comparison: Erlang's function fails with an error of its own when the engine gives up at a later match of a search for all of them (section 9.5). And a long run of the fuzz test of the library found one from milestone 7: `String.duplicate/2` of an empty text with a count of 2 to the power of 64 or more passed every check of its size, and Elixir's function then raised inside the interpreter. It is a script error now.
  **The tests of the runner, as built. (B131)** The unit tests drive a runner with a module of the tests whose callbacks do what a test hands them as functions, and which tells the test of every call. They hold a runner to the sentences of section 8.8 one by one: what each callback can answer, and what a wrong answer raises; an event for a run that waits, one that is held, the order of several, one too many, and events without end against a budget; the savepoint before its effect, with its signature; parking from a callback and from outside, while the run waits and while it works; a grant; the three errors of a lost run with their reports; what arrives in the mailbox of the runner for an answer and for an event that no script can hold; a runner under a supervisor; every telemetry event. The memory bombs are a script that builds a list without end and commands that take a large binary and a long list, in a worker of 16 MB, and the test run has a limit of the operating system.

  The storage of programs has tests that are not run beside others, because they look at what the whole VM has stored: a program is stored once for all its runs and taken out at the second look; one that is used again in between stays; a storage without room stores nothing, tells of it, and its runs work; 150 programs never take more than a bound of 2 MB; a look within a second makes room. The tests of reading a text hold a process of 16 MB that parses a long sum by itself and is killed against one that lets the text be read for it, and compile a script and a module of 2,500 lines of comments in a process of 2 MB.

  **The fuzz test of the runner** has the functions of `Ampule` as its model. For a random script, or a script of blocks, under random limits, with a random number of steps for a slice and a random list of moves of the host, which at each wait answers, sends an event, or answers and sends an event that the runner must hold, the model says with `run/2`, `resume/3`, `signal/4`, `continue/2` and `grant/2` how the run goes. A runner is then held to it. It ends in the same way, with the same value, or the same error and report, after the same number of steps. It asks the host for the same requests in the same order, and pauses for the same budgets. The binary of each savepoint, and that of a run that is parked, is the run of the model at that wait. The telemetry events come in order and in the right number. A second runner that takes the run up from a savepoint ends as the first did. Two runs are compared by what can be seen of them, where they stand, their requests, quotas and limits, and how they go on after one more answer, and not with `==`: a run that was advanced in slices differs from one that was advanced in one call in a number that only the next call reads.

  Fifteen mistakes were planted in the runner, one at a time: events that are held and never told, events taken last in first out, one event too many held, an event held for a run that waits, no snapshot at a savepoint that an event takes, the host asked before the run is handed over at a savepoint, a grant given twice, the steps of a finished run not kept, a request that an event takes left open in telemetry, a parked run written out one step off, a program known by its hash, a watchdog that never ends a worker, a worker that goes on without its slice, and an answer and an event that do not go through the door. The tests found thirteen as they stood. They did not find the answer that does not go through the door: no test gave a runner an answer that no script can hold. Tests were added that give a runner such answers and such events, and that look at what arrives in its mailbox, and the event was planted after them. One of the others left the fuzz test waiting for minutes for a runner that would not speak, and its waits were cut to ten seconds.

  With section 10.9 the model also says which run the host is handed when a run fails and at every budget that is used up, and the runner is asked for its run up to three times while it works. The answers must be runs of the program, and asking must change nothing about the rest. Twelve mistakes were planted in this part, one at a time, and the tests found each of them: among them a run that is written before its error is told, a host that is told of the error first, a snapshot without its signature, a worker that does not look for the question between two slices, a waiting worker that stays watched after it was asked, questions that keep a silent worker alive, and an event that is held for a run that has failed.

  The long run of the fuzz tests, a hundred times the size of the run of every build, holds 24,000 runs in a runner to the model. A quarter of that took 42 seconds by itself.
- **Tests that no step is long.** Scripts write the same costly comparison a thousand times into one choice of a clause, and the same long key into one map. They run in calls of 1,000 steps, and a test fails when one call takes more steps than the limit for one step, or when the run ends at another step than it does in a single call.
- **The library against Elixir.** A file of 497 calls, 116 of them with regular expressions, is run as scripts and evaluated by Elixir, and both must give the same value or both an error. Every example on the pages of the library is a test. A property calls each function with random arguments of the kinds that it takes, and one time in ten with another kind, and gives Elixir the same text. Where a script gets a value, Elixir must give the same one. Where Elixir raises, the script must get an error. A script may get an error where Elixir gives a value for the reasons that section 5.13 names and for a limit, and no others. At least half of the calls must give a value in both, so that the test can tell. A second property does the same with texts of up to 60,000 bytes, made of the pieces that a cut at 4,096 bytes can go wrong on: letters whose other case is longer, characters of several code points, and a character of 4,081 bytes. Elixir's evaluator is given text that the tests made, and never text of a script author. It does what a call says with a number of any size, as in `List.duplicate(0, n)`, so it is asked in a process with a limit on its memory and its time, and never about a call that a script was refused for a limit. A long fuzz run found that out: it took 8 GB before the limit of the operating system stopped it.
- **Tests of the time and the memory of the library.** Each function that is written in Elixir is called with six sets of the largest and most awkward values, and with the worst value that was found for it. Each call is made in a process of its own, limited to 32 MB. It may take 8 times as long as a script takes for the steps that the call charges, and 3 ms more. A call that is refused may take as long as the largest step. Since milestone 14 the worst values are about a hundred more: what the check of the library found, and every function that takes a map or makes one with 30,000 keys that hash the same. A value in which one part is there many times is made in the process of the call, because sending it there would make it as large as it looks.
- **Tests with keys that hash the same** (section 9.9). `Ampule.Test.Colliding` makes them, and a test holds that a map of the VM keeps them in one row. Scripts fill a map with 2,048 of them key by key, look them up in each of the five ways that the language has, change them and take them out. Each script must pay for the rows, must take no longer than 8 times what its steps stand for, and must pay the same for keys of the same size that hash differently, so that nothing depends on a hash that Ampule cannot see. Each function of the library that takes keys gives with them what Elixir gives.
- **Tests of the bounds of the library.** What the check of milestone 14 changed is held by a test each: the walks that end, the columns of `Enum.zip/1`, the list of texts to look for, text that is not valid UTF-8 against Elixir at every size around a piece, a map at the border of 32 entries, the 16 levels of `inspect/1`, and the prices of a regular expression.
- **Tests of the edges** (`test/ampule/edges_test.exs`). In milestone 14 the lines that no test reached were listed for the modules that a hostile script meets: 216 of them. They are of three kinds. Some are the last line of defence, which a correct Ampule never reaches: the rescue around the interpreter, `:internal` for a program that the verifier would have refused, the second count of a state that was counted before it is written. Most are messages for something that is written or stored wrongly, in the parser, the compiler and the verifier. The rest are places where a budget ends in the middle of something: in a pattern for bits, in a guard behind a comparison, between the entries of two maps. Those have tests now, which run a script at every budget around the place. The others were left as they are. Reading them found the hole of choice 149.
- **A long loop through every branch.** 200,000 rounds through each of `if`, `unless`, `cond`, `case` with and without guards, `with` and its `else`, the clauses of a function and of a function value, `&`, `and`, `or`, `&&` and `||`, and through all of them in one loop, with a stack of two frames at most and a state that stays under 150 words.
- **A test with two Erlang VMs.** A run is stored by the VM of the tests and finished by a second one, which is started for it and is given the files alone (section 4.4). In another test the second VM is told of an event: a call is stored while the phone rings, the caller hangs up in the second VM, which stores the run inside the handler, and the first VM loads that and finishes it (section 8.5).
- **The examples of the documentation and the cells of the notebooks are tests** (sections 12.1, 12.2). A page is checked in a VM of its own, and a notebook is played by a test that clicks its buttons.
- **A short fuzz run in every build,** with fixed seeds and one new seed. Long runs are started with `mix fuzz`, and run every night once the build runs on a server.
- **The long runs of milestone 14.** `mix fuzz` passed after the changes of the milestone: 178 tests in 14 minutes. A run of four times that size, `AMPULE_FUZZ_SCALE=400 mix fuzz`, took 56 minutes and failed two of the 178. Neither was a mistake of the library.

  The first was the pattern of section 9.5 that the engine of the BEAM is wrong about, after 94,369 pairs on which the two agreed. The cause is a line of PCRE2 that has been wrong since 2017 ([a page of its own](beam-regex-bug.md)).

  The second was a process of the test itself. The test of the interpreter runs each script once more with the run written out and read back at up to thirty stops, in a process that may take 64 MB, and after 9,745 scripts that process was ended. The script held a state that is 744 KB when it is written out, close to the most that can be stored, and the test stopped seven times at one place of it, where it wrote the state out, read it back and compared the two each time. The heap of the test stood at 26 MB then, and a collection needs the old heap and the new one. The process has 128 MB now. What the library does with such a state was measured apart from the test: a runner stored a list of 14,200 maps at thirty savepoints, 823 KB each time, in a worker of 32 MB, and a worker of 16 MB ended after the first of them with `:out_of_memory`, as section 9.3 says it can.

  The run also showed that a fuzz test which failed did not say why. Seven of them asserted with a pattern and a message, and such an assertion raises a match error before it makes its message, so neither the script nor the way in which the guarded process ended was shown. They say both now (choice 152). Both tests passed with their seeds at that size after the changes, and then the whole run was made again with a new seed: 179 tests passed in 56 minutes, the 178 and the one that was added for the pattern.
- **The review of milestone 14.** Nine agents were given a copy of the repository each, the threat model, and one border to attack: the counted walk and the door; the interpreter; the library; keys that hash the same; stored runs and stored programs; regular expressions; reading and compiling a script; the runner; and, for the ninth, the documentation alone and a fuzzer of its own to write. Each had a VM under a limit on its memory, the rules of section 9.8 for its own probes, and the task to show what it found with a probe and to say how sure it was. They wrote some 250 probes and reported 63 findings.

  The gravest was in stored programs: a binary says itself where the code of the script ends, and what stood behind that was checked against no dialect, so a changed program read a hidden field and handed the host a struct that its check had not seen (choice 154). Three could take much from a host: a program that grows with the square of its text, 65 MB of code from 42 KB (choice 157), a snapshot that names its own limits (choice 156), and a storage of programs that stopped every start of a new program for two minutes (choice 170). The others were bounded, and most were of two kinds: work that the size of a script bounds and no step counts, in a clause, a guard, a set of a regular expression or a call that is refused; and memory that the count of parts does not see, in a large whole number, a text cut out of a larger one, or a text joined with `<>`. Choices 154 to 171 say what was done about each.

  Every finding was measured again in the repository before anything was changed, each change has a test, and the probes of the reviewers were run again against the changed code. What was found and left is in section 6 of the threat model: a run of changed code that ends with `:internal`, the counters of an unsigned snapshot, the memory of loading, the time of a step that grows with what a run holds, and `==` on structs with hidden fields.

  The fuzz tests were run after the changes. `mix fuzz` failed one test of 179, and not through the library. The test of script modules writes a run out and reads it back at up to thirty stops, in a process of 64 MB, and a run that held function values which keep each other, nearly the largest state that can be stored, took that process to its limit at the seventh stop. The code from before the review does the same with that script. It is the mistake that the long run of milestone 14 found in the test of the interpreter, and it has the same mend: twice the room for the process that stores. A run of four times the size then passed, 179 tests in 58 minutes.

  Two things about the review itself. What the reviewers found sound is in their reports and not here. Among it: no name of a script became an atom in 545 shapes of text, nothing raised in some 790,000 calls of the library, and the keys that section 9.9 charges as long are the ones that can be made to hash the same. And it is no review from outside. The agents are of the same kind as the one that wrote the code and read the same design, and the ninth, which was kept from the tests and wrote a fuzzer of its own, is the nearest to a stranger that this review had.
- **Every supported version of Elixir and OTP** is in the build matrix, with a test of the shapes that the parser gives (section 5.1).
- **Tests of memory run under a limit of the operating system** and with bounded sizes (rule 4 in section 9.8).
- **Benchmarks are kept:** time per step for the standard loops, compile time, size of snapshots, and what a run in a runner costs: starting it, its memory while it waits, an answer, and a bomb.
- **The attack on version 0.1.0.** On 27 December 2026 one agent was asked to end the VM, to make it stop, or to get out of the sandbox, with scripts alone. It read the code and went after what looked weakest, with five helpers that each took one border: stored snapshots, stored programs, the compiler, the runner, and the matcher with the library. Every probe ran in a VM of its own under a limit on its memory. Nothing got out and nothing made an atom, over millions of changed snapshots, programs and scripts. What it found is choices 173 to 197 of section 13. The gravest was a program that is small in memory and gigabytes large as a copy, which `Ampule.Runner` copied when a run was started. The mends came with the tests that the attack showed to be missing: that a program and a run that waits are about as large as a copy as they are in memory (`copy_test`, and a rule in the fuzz tests of the compiler and of the machine), that the storage counts what the VM holds (`programs_test`), and that a call takes a run no further than its steps and one operation (`steps_test`, with a property, and a function of that shape in the scripts of the fuzz tests). What the report of the attack listed beside those was mended after them, by three agents that each took a part of it: the ways to learn from a refusal which atoms the VM has, the code of a stored program that no script compiles to, the characters of a script in reports, and the prices of whole numbers above 1,024 bits (choices 186 to 194). Then the fuzz tests were given what they lacked (choice 196), and the new property for long whole numbers found a mistake in one of the mends: a run in small calls that ended elsewhere than a run in one call (choice 195). `mix fuzz` at its full size then found one more, which no smaller run had: the loader refused a program of the compiler in which a statement binds its name twice (choice 187), and beside it stood a report that showed an old value for such a name, in version 0.1.0 as well (choice 197). After all of it `mix fuzz` passed: 199 tests, 172 of them properties, in 21 minutes. The agent and its helpers are of the same kind as the one that wrote the code, so this is again no review from outside.

- **Before Ampule faces hostile input:** a written threat model, and a review by somebody outside.

**Dependencies. (P24)** At run time Ampule depends on `:telemetry` and nothing else. For development and testing it uses `ex_doc`, `stream_data`, `dialyxir`, `credo` and `benchee`, and `kino` for the test that runs the notebooks (B134). The requirement for Elixir stays at `~> 1.20`, as the skeleton has it, until the build matrix shows which older versions work.

## 13. Choices made while writing this document

These were not part of the discussion. They were reviewed with the rest of this document and accepted as written on 26 December 2026. Each keeps its alternative here, so that a later change of mind has a place to start. The ones that shape the most are 2, 3, 6, 13, 14 and 21.

1. **Small parts of Elixir that the trial did not have** (sections 5.2, 5.5, 5.6, 5.7): ranges, the pin, `===` and `!==`, `--`, `in`, the access brackets, `unless`, `&`, and `fn` with several clauses. A script author who knows Elixir expects them, and each is small. The alternative is to leave each out until somebody asks.
2. **Entries** (sections 5.8, 6.8). `entry route(name :: text)` gives scripts blocks such as `route "internal" do ... end` with a written-out key, and the host starts a run at one of them. The first proposal showed this as `handler route(name)` without details. The alternative is to let the host call a function of the script by name, `def route("internal") do`, which gives patterns for free and looks less like a language of its own.
3. **The library** (section 5.10). Functions that take a function are written in the script language, so they are counted, can be paused and never call back into the interpreter. They are slower than native ones would be. The alternative is native functions with frames of their own in the machine, which is faster and is more interpreter code to get right. The list of functions is a first proposal.
4. **Failures** (section 5.11). `raise` ends a run, failures to handle are values, and a failed run can start again from its last snapshot. A way for a script to tidy up after an error is left for later (section 14).
5. **Ordering** (section 5.13). `<` and its relatives compare numbers with numbers and text with text. Elixir's ordering of any two terms is a source of quiet mistakes, and ordering large values needs a counted walk. The alternative is that walk.
6. **Typed signatures** (sections 6.1 to 6.4). Every parameter has a type from a small set of Ampule's own, and a whole-number parameter gives its range in the type. The trial has `ranges: [n: 0..10_000]` as an option, and the discussion named typed parameters as a source of the vocabulary. Alternatives: keep parameters without types and the option, or take the names from Elixir's typespecs (`String.t()` for `text`).
7. **`cost:` on a command** (section 6.2), for commands that do heavy work.
8. **`expose`** as the name of the declaration for structs (section 6.6). The discussion used `struct`, which is taken by `Kernel.struct/2`.
9. **`fields:` and `text:` on exposed structs** (section 6.6). `fields: []` gives handles, which the discussion described without a form. `text:` gives a struct a text form, which the discussion listed as not built.
10. **Features** (section 6.10): their names, which of them are on by default, and `enable:` beside `features:`. The first proposal had `features:` only.
11. **Identity of a program** (section 7.3). The hash covers what a program does and not its layout. A program lists what it needs from the dialect, and that is checked when it is loaded, so a dialect can grow while runs wait. The alternative is one hash over everything including the dialect, which is simpler and makes every change of a dialect a new program.
12. **One error for each compilation** in the first version (section 7.4), with a result type that allows more.
13. **The functional interface** (sections 8.2, 11.2): the names `run`, `resume`, `signal`, `continue`, `grant`, `where`, `dump` and `load`; outcomes that always carry the run; a run that holds its program.
14. **Budgets pause, caps fail** (section 8.2). In the discussion a run that had used up the steps of its life was stopped. Pausing it keeps the state, so the host can look, add to the budget, or give it up.
15. **Misuse raises `ArgumentError`** (section 8.2).
16. **`Ampule.drive/3` and `Ampule.eval/2`** (sections 8.2, 11.3) as conveniences.
17. **An answer that is refused ends the run** (section 8.3). The alternative is to return an error and leave the run waiting.
18. **A handler that is missing behaves like an empty one** (section 8.5).
19. **The form of a snapshot** (section 8.6): a header with the version and the hash of the program, decoding with `:safe`, a full check, and a signature as an option. The discussion fixed only that snapshots are checked and signed or kept out of reach.
20. **Versions of stored forms** (section 8.7): no promise before 1.0, readable within a major version afterwards.
21. **The runner** (section 8.8): an owner and a worker for each active run, programs in shared storage, values checked in the process that sends them, no process for a parked run. The discussion fixed the jobs. The form follows from the measurement in that section.
22. **Patterns in which a loop wraps something that can match nothing are refused** (section 9.5). The discussion left open whether they get a rule or are refused. As built, this holds for a count without a highest number, and a count with one is allowed (choice 110).
23. **Reports are always made** (section 10.1). The trial has a switch. The measured cost is small enough to drop it.
24. **Dependencies and the Elixir requirement** (section 12.3): `:telemetry` as the only dependency at run time, the tools for development, and `~> 1.20` until the build shows that older versions work.

### Choices made while building

These were made while a milestone was built, where the design left a point open or where building showed a better way. Each is marked in the text. They have not been reviewed yet.

Milestone 2, the core machine:

1. **Where a variable can be read** (section 5.5). A binding counts from the next statement on. What a branch, a function value or the right side of `and`, `or`, `&&` and `||` binds ends there. These are Elixir's rules. They also mean that nothing has to be put back when a branch ends, so a call in tail position finds no frame in its way.
2. **When two function values are equal** (section 5.7): made by the same `fn`, with equal kept variables. The alternative is that a function value is equal to itself alone, which is cheaper and is not what Elixir does.
3. **A definition is not a statement** (section 5.8). The alternative is that `def` gives a value, as it does in Elixir, where that value is of no use.
4. **Limits given to `Ampule.compile/3` are the limits of the runs** (section 7.1), so that one option sets the limits of a program. The alternative is to keep them for compiling alone.
5. **How the hash is made** (section 7.3). The design said what it covers.
6. **`excerpt` in a diagnostic** (sections 7.4, 11.2). The alternative is that `Ampule.Diagnostic.format/1` takes the text of the script, as `Ampule.Report.format/2` does. A diagnostic is made once and shown soon after, and a report is kept with a run, where the line would be dead weight.
7. **Messages of the parser are reworded** (section 7.4). The alternative is to pass them on as Elixir words them, which shows the script author a form of names that exists only inside Ampule.
8. **Variables in a map** (section 8.1) in place of a tuple of slots. A function value can then keep some of the variables of the function around it without a second numbering, and the speed is that of the trial.
9. **The charges** (section 9.2). The design said that such work is charged, and not how much.
10. **`kind`, `message` and `more_calls` in a report, and `source:` for its text** (section 10.3).
11. **`Inspect` implementations** (section 11.3).

Milestone 3, values and the door:

12. **The atoms of every vocabulary** (section 5.3): `nil`, `true`, `false`, `:ok` and `:error`. Nearly every host writes `{:ok, value}` and `{:error, reason}`. The alternative is that each dialect lists them.
13. **A list always ends in a list** (sections 5.2, 5.5, 5.13). Elixir allows `[1 | 2]`. Every walk over a list would need a case for it, and nothing in the language has a use for it. The alternative is to allow it as Elixir does.
14. **Atoms as names in the code, and linking** (section 7.3). The design said that a stored program keeps its atoms as names. The compiler now never gives them another form, so the hash of a script is the same in every dialect. The alternative is to resolve atoms while compiling and to turn them back into names for the hash and for storing.
15. **Patterns as in Elixir** (section 5.5): a name can stand twice, `pattern = pattern` matches both, a pin reads the value from before the pattern. The trial refused a name that stands twice.
16. **Parts, `value_parts` and the charge for a result** (sections 9.2, 9.4, 9.7). The design said that a value is measured by the counted walk and gave the trial's limit. What a part is, and that the walk over a result is charged to the run, were open.
17. **Text in single quotes is refused** (section 5.2). The alternatives are to take it for a list of numbers, as Elixir does, which surprises whoever writes it, or to take it for a text, which is a quiet difference from Elixir.
18. **The limit of `++`** (section 9.2). It follows from the rule that no operation makes more than the limit for one value at once (section 9.3), with 16 bytes for an element of a list.
19. **The place of a value that is written out** (section 7.1), through two more options of the parser.
20. **How lists, tuples and maps are shown in a report** (section 10.3).

Milestone 4, dialects:

21. **The arguments of a call are measured together** (section 6.2). The alternative is that each argument can be as large as the limit, and then a command with ten parameters is handed ten times the limit.
22. **A text is any binary** (section 6.4). The alternative is to check every text for valid UTF-8 on its way into a command, which costs time in proportion to its size on every call. Host code that needs valid text checks with `String.valid?/1`.
23. **The spec of a command** (section 6.4): a parameter of type `atom` can be a script atom, a result of that type is an atom.
24. **A refused value of the context is an outcome, and a wrong name raises** (section 6.7). The alternative is to raise for both, as for every other mistake of the host. A wrong name is a mistake in code. A wrong value is usually a mistake in data.
25. **A parameter has no default, and a name is taken once** (section 6.2). A default would be a second way to write an optional argument, next to options. A function of a script with the name of a command would decide by its place in the text which of the two a call means.
26. **The part for the host developer is text** (section 10.4): the kind and the message in one line, and the frames. The design named the module of the exception as a field of its own. It also covers what a command throws or exits with, and a result that is refused.
27. **`Ampule.eval/2` gives an error for a script that uses up its steps** (section 11.3). The design did not say what it gives. The alternative is a third form of result for a run that is paused, which a caller of `eval/2` can do nothing with.
28. **The place of a name written as `name:`** (section 7.1). Until now such a name had the place of the list or the map around it. With `atoms: :declared` a key can be a mistake, and it is shown where it stands.
29. **The charges of a call and of the context** (section 9.2). The design said that a call costs one step and the size of its arguments and its result. That a refused result is charged the whole limit, and that the context is charged at all, were open.

Milestone 5, effects and snapshots:

30. **`Ampule.dump/2` gives `{:ok, binary}` or an error** (sections 8.6, 11.2). The design had it give the binary. A paused run can hold more than may be written out, and that is the doing of the script, so it is not a reason to raise.
31. **The number of a request is the count of the requests of its run** (section 8.3). The design said 1, 2, 3 and so on. No counter of its own is kept or stored.
32. **A default belongs to the last parameters and is a value of the host** (section 6.3). The alternative is a default that is an expression of the script language, which would be code that no script author wrote.
33. **A pause at a quota keeps the arguments** (section 8.3). The interpreter works the arguments out and hands the call to the run, which keeps the counts. The alternative is to look at the quota before the arguments, and then the interpreter has to know about quotas.
34. **`Ampule.eval/2` gives the error `:no_host`** for a script that asks for an effect (sections 8.3, 11.3). The design said that such a script ends with an error and gave it no name.
35. **What a run holds is measured at every wait, and charged** (sections 8.6, 9.2). The design said that the size is checked before a run is written out. Measured at the wait, a run that waits can always be stored and sent. The price is the charge, and that a script cannot wait while it holds more than `value_parts`.
36. **Quotas are kept in the run** (section 9.7), and `Ampule.grant/2` takes a run that waits as well as one that is paused.
37. **The form of a snapshot, and how a refusal is told** (section 8.6). Also here: a compressed binary is refused, a signed snapshot is read without `verify:`, a name of the context that the dialect has dropped is dropped, and a changed state that passes every check can end with the error `:internal`.
38. **Stored programs** (section 7.2): their form, the check of the code, and that the hash is not a signature. A stored program cannot be signed. The alternative is a signature as for snapshots. A program is checked in full, can do no more than a script can, and can be made again from the text, so the host has less to lose.
39. **`:nil`, `:true` and `:false` are `nil`, `true` and `false`** in the code (section 7.3). Until now they were kept as names, and came to the same value when a program was linked. The hash of a script that writes them so has changed.
40. **Ceilings of the limits** (section 9.7). A fuzz test loaded a snapshot whose limit for whole numbers was 16 million bits, and the next answer of the host raised inside the VM. The alternative is to check a limit wherever it is used.
41. **A value in a snapshot is checked against the larger of the limits of the run and of the program** (section 8.6). A fuzz test stored a run with limits below those of its program, which held a number that its script writes out, and the snapshot was refused.
42. **`dump/2` counts before it writes** (section 8.6). The walk that writes also counts and gives up at the limit. Counting first costs a second walk for a paused run that is stored, and saves the memory for one that is refused.
43. **A step for every `=` inside a pattern** (section 9.2). Without it, a pattern of many `=` around one value did work that nobody was charged for.
44. **The hint for a wrong number of arguments names the nearest one** (section 10.2), now that an effect with defaults has several.

Milestone 6, the rest of the language:

45. **A guard is a tree that is worked through in one go** (section 5.6), and not nodes of the program. A run never pauses inside a guard, so no state of a guard has to be stored or checked. The price is choice 49. The alternative is guards as nodes, which can pause, and which make every choice of a clause a place where a run can be stored.
46. **A guard that reaches a limit ends the run** (section 5.6). The design said that a guard that fails inside counts as false. For the limits on comparisons, numbers, lists and texts that would let a script hide such work behind a guard.
47. **`first..last` counts up** (section 5.5). `10..1` is a script error that says how to write it. Elixir counts down and warns. The alternative is what Elixir does today.
48. **`in` and `--` compare as `===` does, and each counts all its comparisons towards `compare_parts`** (section 5.5). The first is what Elixir does. The second bounds `--`, whose cost is the product of two lengths.
49. **What one step can cost has a limit** (sections 8.1, 9.2). The patterns and guards of one choice of a clause, and the keys of one map that is written out, are held to the parts of one comparison and the bytes of a script. This also closes what milestone 3 left open with pinned variables. A run that reaches it ends with `:comparison_too_large`. The alternative is in section 14.
50. **The bit syntax** (sections 5.5, 9.3): whole bytes only, three kinds of segment, a size in a pattern that is written out, bound before it in the same pattern, or pinned. A text that is written out can have a size, which Elixir refuses. A segment for a whole number of 4,194,304 bits or more is refused.
51. **A call that no clause matches names the function and shows up to eight arguments** (section 5.7). The alternative is the list of the arguments alone, as the trial had it.
52. **Every `&name/2` of a script is one function value** (sections 5.7, 7.5). A report for an error inside it shows the first place it is written. The alternative, a function for each place, let a script of 73 kB compile to 2 million nodes.
53. **The text of `raise` is shown on one line, 300 bytes at most** (section 5.11), and `raise` takes a text alone. The alternative is to show the text as it is, with which a script could write lines into the log of a host.
54. **The functions of the language are words of the language** (section 5.6): neither a function of a script nor a command can have the name of one, with any number of arguments. A value that one of them cannot work on is the error `:bad_argument`.
55. **No type for a range in signatures yet** (section 6.4). A parameter of type `any` takes a range.
56. **The clauses of a function stand together, and statements can stand between them** (section 5.7). The second follows from choice 3. The alternative is to refuse a statement between two clauses.
57. **`is_struct` and `&Module.name/1` wait** for structs and for the library (sections 5.6, 5.7). `&Module.name/1` came with the library.
58. **The library has two kinds of function** (sections 5.10, 7.2). One that takes no function is written in Elixir, priced and held to the limits. One that takes a function is written in the script language, and those that a script uses are compiled into its program, so a stored program brings them along, and a run that was stored in the middle of one goes on in the same code. The alternative, to compile them once with Ampule and to link every program to them, would let a new version of Ampule change the code under a stored run.
59. **The functions of the library without a module name are words of the language** (section 5.10), like those of choice 54: `round`, `trunc`, `floor`, `ceil`, `min`, `max`, `put_elem`, `to_string`, `inspect` and `then`.
60. **One call of the library does the work of one step at most, and makes or copies 65,536 elements at most** (section 9.2). More is the error `:too_much_work` or `:list_too_large`, before the work is done. With the defaults that rules out reversing a text of more than about 140 KB and listing a map of more than about 35,000 entries in one call. The alternative is in section 14.
61. **The order of a map is the order of its keys,** and atoms come in the order of their names (section 5.10). Elixir has the atoms of a small map in the order in which the VM came to know them.
62. **The library puts in order what `<` puts in order** (section 5.10): numbers with numbers, texts with texts. So `Enum.sort_by/2` with a key that is `true` or `false`, or a tuple, is a script error.
63. **A function of the library takes what its page says** (sections 5.10, 5.13). No text as a list of numbers or of pieces, no range that counts down for a slice, a list of pairs for `Keyword`, and a function is looked at before the work starts.
64. **`Enum.zip/1` takes the place of `List.zip/1`** (section 5.10), which Elixir has deprecated.
65. **A character has less than 4,096 bytes** for the functions that count characters (section 9.3). A longer one, a letter under two thousand accents, is the error `:bad_argument`.
66. **The case of a text is changed in pieces of 4,096 bytes** (section 9.3). The result is the one Elixir gives for the whole text.
67. **`Float.parse/1` reads a number of 1,024 bytes at most** (section 9.3). A longer one is the error `:bad_argument`. What comes behind the number does not count.
68. **`inspect` writes a float as Elixir does,** `10000000000.0` and `1.0e16`, and a list of numbers as a list (section 5.13).
69. **A report names the function of the library that a call went through** (section 10.3), and does not show the functions of the library as calls.
70. **The price of a function of the library is set by the time that its worst value takes** (section 9.2): about 100 ns for a charged step at the most, measured in a process of its own. A test holds each call to 8 times the time of the same steps of a script.
71. **The pages of the library are made from tables** (section 5.10): one row for a function, with its signature, its description, its examples and its price. The examples are doctests, and a test compares each of them with Elixir.
72. **A process of a run should have 64 MB at the least** with the default limits (section 9.3). One call of the library can need 28 MB for a moment.
73. **A struct in a script is the struct of the host itself** (sections 5.2, 5.4): the same term, with the values of its fields in the form that a script has them. It is sealed because a script cannot write the key `:__struct__` and because every operation for maps refuses it. The alternative, a struct of Ampule's own that is turned into the host's at the border, would make a copy at every call, and would have a second place where a struct takes its shape.
74. **A script names a struct by the full name of its module,** as in `%SIP.URI{}` (section 6.6). A shorter name with an option `as:` is left for later (section 14).
75. **A field that a dialect does not list is hidden** (section 6.6): not read, not matched, not set and never shown, and a script builds the struct with its default. Only the names of the fields that a script can read join the vocabulary, with the atoms of all defaults (section 6.5). A dialect in which scripts build a struct must list the fields that must be given.
76. **Inside a struct that the host hands over, an atom that the vocabulary does not have is refused** (sections 6.5, 9.4). The alternative is to make it a script atom, as outside of a struct. The host would then get its own struct back with an `Ampule.Symbol` in it.
77. **The door names the struct that it refuses** (section 9.4): `{:struct, name}` replaces `:struct`, and there are reasons for a struct that is not valid, for a check that failed and for an atom that is not known.
78. **Building or changing a struct costs its parts in steps** (section 5.4), and a struct is within the limit `value_parts` and holds no function value. It is measured before the check of the host sees it, so that the check is handed something of limited size.
79. **A struct is equal to one with the same content, has no order and is no key of a map** (sections 5.4, 5.13). `is_struct` is a word of the language (choice 54), and it is false for a range.
80. **A struct without a text form is an error in `"#{}"` and in `to_string/1`** (section 5.4), and `Enum.join/2` does not take structs. The alternative is to show such a struct as `inspect/1` does, which would put a text into a message that the dialect author never chose.
81. **A snapshot keeps a struct by names, and it is loaded as the struct of today** (sections 8.6, 8.7): the check runs again, another shape goes to `upgrade:`, and the name of a field that is gone becomes an atom only when the VM has it already. A struct that the host does not take is the refusal `{:invalid_struct, why}`, apart from `{:damaged, why}`: the snapshot is whole, and the host has changed.
82. **A stored program says which structs it names** (section 7.2), with the fields it uses and whether it builds one, and is refused with what is missing when the dialect no longer has them.
83. **The name of a module that stands alone is a compile error** (section 10.2). In Elixir it is an atom, and a script has no use for that atom.
84. **The fuzz test of structs holds what reaches the host to a checker that was written apart from Ampule** (section 12.3), in two dialects, of which one has the names of the hidden fields in its vocabulary.
85. **A program lists its blocks and its handlers beside its code** (sections 7.2, 7.3): each block with its name, its key and its function, each handler with its event. The list is hashed. A stored program is refused when the dialect lacks an event or an entry that it uses, and an entry is the same one only while its blocks are written with a key, or without one, as the program has them.
86. **A handler takes the value of its event in a variable, or leaves it out** (section 6.9). A pattern in that place is a compile error: a value that does not match it would be an error of the run or an event that nobody handles, and the script says neither. A script has one handler for an event at the most.
87. **A dialect with a main flow has handlers too** (section 5.8). Events and entries are declared apart, and a handler stands at the top level of a script, where it is not a statement.
88. **The key of a block has a type that a script can write out** (section 6.8): text, whole numbers, `atom`, atoms that are listed, or a union of those. A whole number needs no range, unlike a parameter of a command, because the key stands in the text of the script. The key that a script writes is checked against the type when the script is compiled.
89. **The name of an entry is written like the name of a function** (section 6.8), without `?` or `!` at its end. It is no word of the language and not the name of a command or of an effect. A script writes it before a block, where it could write a call.
90. **A block cannot be called, and no function of a script has the name of an entry** (section 6.8). So `route "internal"` is a block wherever a script has it, and the message for a call of it can say what to do instead.
91. **A run that started at a block, and a run inside a handler, say so in the last frame of what remains to be done** (sections 8.5, 8.6). The frame of a handler names the handler, the wait that was dropped and up to 5 of the calls that led to it, with the count of the others. Nothing else of the flow that the handler replaced is kept. The alternative is to keep that flow, or every wait that was given up. A host that sends events could then make a run larger without the script doing anything.
92. **A report from inside a handler says where the script waited when the event arrived** (sections 10.3, 10.5), in a part of its own, `waiting`. After a second event that is the wait inside the first handler.
93. **A program of blocks has no block that is started when none is named** (sections 6.8, 8.2). `run/2` without `entry:` raises for it and lists the blocks that the program has. The alternative, to start at `main` or at the first block, would let a missing option run something.
94. **`Ampule.Program.entries/1` gives the blocks as `run/2` takes them** (section 6.8): the name, or the name with the key. A key that is an atom is an atom of the vocabulary, or an `Ampule.Symbol` for a name that the vocabulary does not have.
95. **A value that an event does not take ends the run with the error `:bad_event`** at the place where it waits (sections 8.5, 10.4), like an answer that is refused (choice P17). The run that the host holds is a value and still waits. An event that the dialect does not declare, and an event for a run that does not wait, are mistakes of the host and raise.
96. **An event costs a step for every part of its value, and one at the least** (section 8.5), like an answer. Steps, quotas and the numbers of requests go on. The depth of calls counts from the handler on, because the handler starts with no call open.
97. **The main flow, a block and a handler keep the frame of a call that is their last statement** (section 5.7). Inside a function a call in tail position leaves no frame. In one of those three it leaves one, which is how a report knows the block or the handler that a run is in, and how the result of a run is checked at its last statement. A function value that is written in one of them is a function of its own, and loops in constant memory by calling itself in tail position. A first version of this milestone did not let it.
98. **The dialect of the tests has events, and a second one has entries** (section 12.3). `Ampule.Test.Toolbox` declares three events, and `Ampule.Test.Blocks` is the toolbox with four entries: one without a key, and one for each kind of key. The generators write handlers into scripts of every kind, and scripts of blocks.
99. **The fuzz test of events holds every event to rules that are stated apart from the code** (section 12.3), and was shown seven planted mistakes, each of which it found.
100. **The loader can name the file of a module** (section 5.9). The designed loader gives `{:ok, text}` or `:error`. As built it can give `{:ok, text, file: "routing.amp"}` as well, and diagnostics and reports then show that name for a place in the module, as the option `file:` does for the script. Without it they show the name of the module. The alternative, a second function of the host for the names of files, is one more thing to hand over, and one that can disagree with the first.
101. **A module defines functions whatever the dialect says about `:def`** (sections 5.9, 7.2). `:def` says whether a script author writes functions. A module is kept by the host, and the host decides at its loader who may write one. A program needs `:def` for the functions of the script itself and `:import` for its modules, so a stored program that was built from modules is refused by a dialect that has switched `:import` off since.
102. **An import holds for the whole text that it stands in, and is not handed on** (section 5.9). In Elixir an import holds from its line on, to the end of the function or the module that it stands in. A script has one place for its imports, the top level, and there the order of the lines does not matter, as it does not for its functions. An `import` inside a function is a compile error. What a module imports is its own business: a script that imports `Routing` does not get the functions of `Numbers` with it, so a module can change what it is built from without changing what its users see.
103. **A name without a module must mean one function** (section 5.9). A name that two imported modules define is refused where it is called, and so is one that the text defines itself and imports as well. Elixir does the same, and a reader never has to know which of two functions wins. The price: a module that gains a function can stop a script from compiling that has a function of the same name and imports the module. That is found when the script is compiled again, and never in a run that waits.
104. **The functions of modules are functions of the program** (sections 7.1, 7.2). They stand in the same table as the functions of the script, behind them, and a call into a module is the same node as a call of a function of the script, at the same cost. The code says which functions belong to which module, and what reports need says the module of each function. The alternative, a program for each module and a link between them when a run starts, would make a run depend on several stored things, and that a run is pinned to its modules would be something to check and not something that holds by the way a program is made. The stored form of a program has one part more for it, the list of the modules, so a program that an earlier milestone stored is refused as no program.
105. **A place names its module** (sections 4.6, 7.4, 10.3, 11.2). A diagnostic has the field `module`, and a place and a call of a report have the key `module`, which is `nil` in the script itself. A function of a module is named with the module in front, as in `Routing.weight/2`. `Ampule.Report.format/2` takes the option `loader:` and shows the line of a module with it. A report holds no text of a module, as it holds none of the script, so the line that is shown is a line of the text that the loader has at that moment.
106. **A stored program cannot call a block, a handler or the main flow** (section 7.2). The check of a stored program took a call of any function of the script, and the functions of the blocks and the handlers are among those. No script compiles to such a call. No harm was shown with one, and it runs under the limits like any other call. But a report, and the check of the result at the last statement, count on a block being where a run starts, so the check now holds a stored program to it.
107. **Sixteen modules is a fixed number** (sections 5.9, 9.7). The design has the number of modules among the limits. As built it is a constant of the library: a snapshot writes the limits of its run out as seven numbers, and an eighth would change the form of every stored run for a number that only compiling looks at. The size of the script and its modules together is under the limit `source_bytes`, which a dialect does set. Making the number a limit is in section 14.
108. **The fuzz tests write their scripts a second time, in modules** (section 12.3). The plan asks for a fuzz test of events and script modules. A script in modules has to do what the same script does with its functions in it, step for step, and that rule needs no second opinion from outside: the script without modules is the second opinion. Seven mistakes were planted, six of which the fuzz tests found, and a long run found one that was not planted.
109. **The matcher keeps its threads in the order in which the BEAM's engine tries the ways through a pattern** (section 9.5). The first thread that reaches the end is then the match of that engine, with the same groups, and nothing has to be compared afterwards. The alternative is a matcher that finds the longest match, which is simpler to make fast and gives other answers than Elixir for a pattern such as `a|ab`.
110. **A count with a highest number can stand around something that can match nothing** (section 9.5). Choice P22 refuses a loop around something that can match nothing. A count such as `{3}` or `{0,3}` makes no loop: it is written out as copies, and on those the matcher and the engine agreed in every case that was compared. So `(?:a?){3}` is a pattern, and `(a*)*`, `(a|)+` and `(a*){2,}` are not.
111. **A pattern means what it means in Elixir, with the modifier `s` as Elixir has it** (section 9.5). Elixir's `s` is more than the name says: it also makes a carriage return, and a carriage return with a line feed, an end of a line. The matcher does the same, and two things besides that the engine does in that mode about the place between those two characters. The alternative, an `s` that only changes the dot, would be easier to describe and would give other answers than Elixir for texts from Windows. Whatever the matcher cannot do as Elixir does it is refused when the script is compiled, an unknown escape among it.
112. **The BEAM's engine is asked about single characters** (sections 9.5, 9.8). What Unicode says about a character, whether it is a letter and which letter it is in another case, is asked from the engine for one character at a time, with a pattern that Ampule writes from numbers. The alternatives are tables of Unicode inside Ampule, which have to be kept up with every version of Unicode and can then disagree with Elixir, or `\w` and `i` for ASCII only under `u`, which is not what Elixir does. Rule 3 of section 9.8 has a second sentence for it.
113. **A search costs a step for every instruction that it looks at, and goes on in pieces of 16,384** (sections 9.2, 9.5). The price is the work of the matcher itself, and a step of it takes about as long as a step of a script: 25 to 40 of them in a microsecond. The size of a piece decides how late a run can pause. It is well under what one step may cost, and large enough that the steps of the script language between two pieces do not count. A pattern that can only match at the start of the text is tried there only.
114. **A regular expression is a sealed value that stays in its script** (sections 5.2, 9.5). It can be held, handed to a function and compared, and it is shown as it is written. It cannot be a key, be put in order, go into a text, or go to a command, an effect or the host, and none comes in. A command that wants a pattern from a script takes it as a text and decides itself what to do with it. Handing regular expressions to commands is in section 14.
115. **A program holds the text of its patterns, and a snapshot names them** (sections 7.2, 8.6, 9.7). The instructions of the matcher are made when a program is linked, so they are never read from a place where somebody could have changed them, and a snapshot cannot bring a pattern of its own. The price is that loading a program compiles its patterns again: 20,000 instructions at the most, which is why all the patterns of a program have that limit together. The four limits of a pattern are fixed numbers and not fields of the limits, for the reason of choice 107.
116. **`Regex` is a module of the library that comes with the feature, and `String` takes a regular expression** (sections 5.10, 6.10). `=~`, `~r` and the functions of `String` need the feature `:regex`. The module `Regex` needs the feature and its place in `library:`, like any module. A stored program names both. `Regex.source/1` and `Regex.names/1` were added to the designed list. What makes a pattern from a text is left out, and so are five options.
117. **Each function that searches is its own loop** (sections 5.10, 8.6). A first version had one loop for all of them. A run in the middle of a search then held the text in two frames of the library, and a search through 400 KB could not be stored. A function of the library that calls itself leaves no frame, so every function that searches now goes round under its own name, and a stored search has the text once: 400,489 bytes for a text of 400,000.
118. **What one call of `Regex` gives is counted together** (sections 9.5, 9.7). A match hands out pieces of the text, and a pattern with 40 groups hands the same megabyte out 40 times. Each piece is within the limit for a value, and the list of them is not. So the texts of one call are added up against `value_bytes`, its matches against the elements that one call makes, and for `Regex.scan/2` the pieces of all matches as well. A replacement is checked by the size that the result will have. All of it is refused before it is made.
119. **`=~` takes a text on its right as well, and cannot stand in a guard** (section 5.5). With a text it is `String.contains?/2`, as in Elixir. It is a function of the library that the compiler calls, so it is counted and can pause like the others.
120. **The guarded form for commands runs the engine in a process of its own** (section 9.5). The design asked for limits on the engine. The measurement showed that those limits do not bound the time, because they count from every place in the text anew. So `Ampule.Regex` adds a process with a limit on its memory and a second one that ends it after a time, 100 ms unless the command says otherwise. That costs 5 µs for a call. The alternative, limits alone, leaves a command that can be kept busy for seconds by a text of 64 KB.
121. **`Ampule.eval/2` takes `enable:`** (section 11.2). The examples of the pages of `Regex` are run with it, and a host that tries a script with a regular expression needs no dialect for it. An example on a page can say which features it needs.
122. **The fuzz tests for regular expressions compare with the engine under limits, and were shown nine planted mistakes** (section 12.3). The engine is asked in a process of its own, with a limit on its tries, and Elixir's functions only for a pattern that the engine did not give up on. Of the nine mistakes, the short run of every build found seven and a longer run the eighth. The ninth was found by a test with fixed patterns, and the unit tests have trials now for the two that they had missed.
123. **A text is parsed in a process of its own, whose limits grow with the text** (sections 7.1, 9.7). The design asked for a memory limit and a time limit, and the numbers are from measurement: 16 MB and 1,536 bytes for each byte, which is 400 MB for the largest text, and 5 seconds and a millisecond for every 50 bytes. A fixed limit would either refuse a long script that is honest or allow a short one what the longest needs. Which hostile texts of the largest size are refused is not the same from run to run, because the limit is looked at when the process collects its garbage: a row of `^` was refused and a row of `-` was not. In both cases the process that compiles keeps its memory, and that is what the limit is for. The reader takes the two numbers as options, for the tests alone.
124. **A program has an `id` next to its hash** (sections 7.2, 7.3). The storage of the runners first knew a program by its hash, and a test was handed the program of another dialect: the same script, compiled for two dialects, has one hash by design (choice 14). The `id` covers the dialect, the file, the places and the names as well. It is a field of the struct that a host can read. The alternative, the hash with the dialect, would still hand a run the program of another file, whose reports name that file.
125. **The callbacks of the runner** (section 8.8). The design left them open. Five were built: `init/1`, `handle_effect/2` and `handle_outcome/2`, and the optional `handle_savepoint/2` and `handle_info/2`. A module without `handle_savepoint/2` has runs that are never written out, which saves the work for a host that does not park. `{:park, state}` and `park/2` are the two ways to end a runner and keep the run. There is no `handle_call/3` and no `handle_cast/2`: a runner is not a server of the host, and what the host wants from it goes through the functions or through a message. The door of `reply/3` and `signal/3` costs a call of its own, to ask the runner for the program and the limits, before the checked value is sent with a second one. A snapshot that is refused is an error of the start, so a supervisor of the host sees it where it starts the child.
126. **Three errors for a run whose process is lost** (sections 8.8, 11.2). `:out_of_memory`, `:stalled` and `:worker_failed` are reasons of `Ampule.Error` that only a runner gives, with a report of the last place that the worker told of. A worker that is killed by another process than its runner is reported as `:out_of_memory`, because the VM gives the same reason for both. No code of Ampule or of a host has cause to kill a worker, and the alternative, asking the VM why, does not exist.
127. **A savepoint is handed over before anything else happens at its wait** (section 8.8). When the runner holds an event at a savepoint, the request of that wait is given up at once and the host is never asked for it. The snapshot is still handed over first. Leaving it out would save the host one write, and would leave a run that fails in the handler with nothing newer than the savepoint before. With it, what the host stores is always a run that waits for a request, and a runner that takes it up asks for that request.
128. **No callback for a request that is given up** (section 8.8). When an event takes a wait, the host is not told through a callback that its request is over. The one that gave the event is the host, and what the script wants next is what its handler asks for. A host that has started work for the request, such as a phone that rings, ends it where it sends the event. Telemetry reports the request as not answered. A callback for it is in section 14.
129. **Ampule is an application, for the programs that the runners share** (sections 8.8, 11.3). Until this milestone Ampule started nothing. Sharing a program between processes without copying it needs `:persistent_term`, and taking a program out again needs somebody who knows that no runner has it. That is one process and one ETS table, started by the application of Ampule. The alternatives: a table of ETS, which copies the program at every read, 1.1 ms for 1.8 MB; a process of the host, which every host would have to write; or no sharing, which costs a run the size of its program twice.
130. **The storage of programs is bounded, and a program without room is copied** (sections 8.8, 9.6, 9.7). The fuzz test of the runner ended its VM: 6,000 programs in 39 seconds filled the area that the VM has for such terms, and a VM whose area is full does not raise, it ends. A host that compiles a text for every request does the same. So the storage counts its bytes, with those of the programs that were taken out at the last look and may not be freed yet, takes 256 MB at the most and never more than half of the area, and looks for programs to take out within a second when it is full. A program without room is not an error: its runs have copies. The alternative, refusing to start the run, would make a full storage a failure of the host.
131. **The runner is tested against the functions, and was shown fifteen planted mistakes** (section 12.3). The functions of `Ampule` say how a run goes, so they are the model for a runner, as the script without modules is for the script with them (choice 108). Thirteen mistakes were found by the tests as they stood. An answer that does not go through the door was not, and it and the event have tests now.
132. **Every example of a guide is run, and what the page shows is compared** (section 12.1). The design asked for the scripts of the guides to be compiled. A block of a host is evaluated as well, a result and an output on a page must be what was given, and a block that the compiler warns about fails. The README is checked in the same way. The alternative, compiling the scripts alone, leaves a page that shows a result which the library no longer gives.
133. **A page is checked in a VM of its own** (section 12.1). Two pages can define a module of the same name, and the checker makes atoms of the names in the results of scripts. A VM for each page keeps both away from the VM of the tests. It costs a third of a second for a page.
134. **The notebooks are tested without Livebook, and Kino is a dependency of the tests** (section 12.2, P24). The cells are evaluated, and events are sent to the controls as Livebook sends them. The alternatives: Livebook itself in the tests, which is an application with a web server; or tests of the modules of a notebook without Kino, which leave untested how the buttons are tied to them. The price is one undocumented function of Kino in the tests, and that the notebooks were never seen in a browser.
135. **The code of a notebook is in modules that its cells define** (section 12.2). They are not modules of the tests, and not of the library: a reader sees the whole of a small host. Their names begin with `Demo`.
136. **The flow of the demo can be parked and can be killed** (section 12.2), because the design asked for both in one sentence, and a parked run has no process.
137. **The way of a newcomer was tried by an agent that was given the README and the guides alone** (section 12.1). It got to a running dialect, and the two mistakes and eleven gaps that it reported were mended. It is one try, and says nothing of how the pages read to a person.

Milestone 14, hardening:

138. **A long key in a large map is charged for a row** (sections 9.2, 9.9). Keys can be made that all hash the same, and Ampule cannot see which keys are of that kind, so every look with a key of more than a word into a map of 64 entries or more costs a step for every 16 entries, and a change twice that. The rate is from measurement: with it a step stands for 85 to 190 ns in the worst case, against 33 for a step of a script. A step for every 8 entries would keep the worst case under 100 ns and cost an honest script twice as much. The alternatives, and why none of them was built, are in section 9.9. **This choice costs honest scripts something, and should be looked at first.**
139. **A map is made in one go where it can be, listed without a look, and compared side by side** (section 9.9). A map that is written out was made key by key, each at the price of choice 138, and is made with `:maps.from_list/1` now at no price for its entries: the text of a script is the bound on its keys. The entries of a map were listed with the ordered iterator of `:maps`, which looks every key up, and are put in order as a list now. The order is the same, and a test compares the two on keys of every kind.
140. **Every function of the library was read against rules 1, 5 and 6 of section 9.8** (section 12.3). Three agents were given a part of the library each, the rules and a VM, and the task to find a call that does more work than it charges, raises, or works before it asks. They wrote 67 probes and reported sixteen findings, all of which were measured again and mended: walks through a list that were charged afterwards or never refused, `Enum.zip/1` that measured every list, a map that changed its form without a price, `Map.merge/2` at a quarter of its work, texts that Elixir goes through in the square of their length, a list of texts to look for that could end the VM, `inspect/1` that did more work than its text is long, and four in regular expressions (choice 144). A list that one call walks through and does not copy has a bound now, 4 times the limit for one step, so that the walk itself cannot be the long step. What was left as it is: a call that is refused after a walk of 65,536 elements is not charged for the walk, since the run ends there; `String.length/1` of a megabyte of bytes that are no characters stands for 160 ns a step; `put_elem/3` copies its tuple at the price that it has.
141. **The texts of a list to look for have 1,024 bytes together** (sections 5.10, 9.7). `String.split/3`, `String.replace/3` and `String.contains?/2` hand a list of texts to the BEAM, which makes a table of some 2,000 bytes for every byte of them in memory that no limit of a run counts: five texts of 880 KB ended a VM that had 8 GB. With 1,024 bytes the table has 2 MB at the most, and the call costs 2 steps for each of those bytes. A longer list is the error `:bad_argument`. One text of any size is looked for as before, and `String.starts_with?/2` and `String.ends_with?/2` take a list of any size that their work allows, because they look at one text after the other. The alternative, looking for each text of a long list by itself, gives other pieces than Elixir where two of the texts overlap.
142. **`inspect/1` shows 16 levels and costs a step for every 2 bytes** (sections 9.7, 10.3). The renderer looked at every level of a value before it knew that there was no room to show it, and asked on every level whether a list is a list of names by going through it. It also put the keys of a small map in order by comparing them in full: 32 keys of 200 KB took 1.6 ms for a text of 1,000 bytes. It now shows 16 levels and `...` for what is deeper, takes a list for a list of names when the pairs that it could show have atoms in front, and shows as many elements of a tuple as fit. The atoms of the VM among the keys of a small map come in the order of their names, as they did, without the keys being put in order as texts. A name that is not a plain one is shown in quotes, as `["two words": 1]`, which Elixir reads as the same list.
143. **Text that is not valid UTF-8 is handled as Elixir handles it, in the time of its length** (section 5.10). `String.reverse/1` of Elixir turns each run of characters around and leaves a byte that is no character where it is, in the square of the number of such bytes: the library finds the runs itself. `String.first/1` looks at the start of a text alone. The functions that change the case hand a long text to Elixir in pieces, and Elixir takes the byte behind some wrong bytes for a part of them, so a piece ends behind a whole character where its last 64 bytes have one. One difference from Elixir is left and is on the page of `String`: a letter behind 64 or more bytes that are no characters, at the end of a piece, can come out in the other case. Making that the same would mean going through the text as Elixir's tables do, which are not a part of its interface.
144. **Four changes to regular expressions** (sections 9.2, 9.5). A count around a group that can match nothing, as in `(?:(?:(?:){1000}){1000}){1000}`, was copied a thousand million times while the pattern was compiled, 20 seconds for 30 bytes: a group that makes no instruction is copied once now. A question about a character was 32 steps whatever it asked, and with a set of wide ranges without regard to case each of those steps stood for 11 µs: it costs by the width of its ranges now. A search did not charge what it sets up for each of its pieces. And the text to put in for a match was read before the call asked whether reading it fits into a step. `Regex.split/3` holds its pieces to the elements that one call makes.
145. **A map that changes its form is charged for it** (section 9.2). The BEAM keeps a map of up to 32 entries as a row of keys and a larger one as a tree, and makes it anew at the border: with the 33rd key every key is hashed, and going back to 32 compares them. With long keys that was the work of thousands of steps for one. `Map.put/3`, `Map.put_new/3`, `Map.delete/2` and `Map.drop/2` charge a step for every entry and for every 16 bytes of the keys there, and `Map.merge/2` charges that for both maps always.
146. **The keys that hash the same are made by the tests** (section 12.3). `Ampule.Test.Colliding` undoes the hash of OTP 29 for texts, so that the tests need neither a list of such keys in a file nor the switch for debugging of the VM, which logs a warning. One of its tests fails when a map no longer keeps the keys in one row, which is how a new OTP with another hash will be noticed.
147. **Timers were looked at and need nothing in Ampule** (section 9.6). The reasoning is in the table there and in the threat model.
148. **The threat model is a page of the documentation, and the review is not done** (section 12.3). `docs/threat-model.md` names who is trusted, what is defended, every threat with what stops it and the test that holds that, and what is left. It ends with what a reviewer from outside should look at first. That review is not a part of what was built, and choice 172 says how version 0.1.0 came without it.
149. **A look that finds nothing costs the same, and guards that look are held to one step** (section 9.9). Found while tests were written for lines that none reached: `map.name` in a guard, for a long name that a large map does not have, failed the guard without a charge, and a `case` of many such guards had no limit on what one choice costs. A script could go through a row of its keys again and again for the two steps of a clause. A look that misses now costs what `Ampule.Walk.key_cost/2` says, in a guard and outside one, and a guard that looks checks what is left of the choice as a comparison does. Every other look was read again for this: `map[key]`, `is_map_key/2`, patterns and the functions of `Map` charged a miss already.
150. **The tests of the notebooks wait for their listeners and end their runners.** A cell that calls `Kino.listen/2` listens a moment after it is over, so a click of a test could reach nobody. That was seen once. A flow that a test left waiting kept its runner, and with it a program in the shared storage, which failed the tests of that storage for one order of the tests. `Ampule.Test.Notebook.listened!/2` waits for the listeners, and the tests of the document flow press the button that kills the runner when they are over. Both were mistakes of the tests of milestone 13 and none of the library.
151. **The engine of the BEAM is asked a second time when it and the matcher differ** (sections 9.5, 12.3). A long run found a pattern that the engine is wrong about: where a group with the count 0 stands at the start and its second part starts with `^`, as in `(?:a|^a){0}k`, it looks only at the start of the text. The fuzz test has the engine as its measure, so it had to stop comparing such patterns, or ask again. It asks again, with `(?:)` in front of the pattern, which means the same and which the engine is right about, and it passes only when the matcher gives that second answer. A mistake of the matcher gets through only where the engine gives the same wrong answer to the second question. Leaving patterns out by their shape would need a list of everything that the engine is wrong about, and nobody has one. The same is done where a function of `Regex` is compared with Elixir's. A unit test holds the matcher to the right answer for this pattern, and passes with an engine that has been mended. The mistake is in PCRE2, the library that the BEAM has its engine from, and [a page of its own](beam-regex-bug.md) has the cause and a mend that was tried. It has not been reported to anybody.
152. **The test that stores a run at every stop has 128 MB, and a fuzz test that fails says why** (section 12.3). The process in which the fuzz test of the interpreter writes a run out and reads it back at every stop was ended at 64 MB in a long run. That was the doing of the test, which holds several copies of a state of the largest size at once, so its process was given twice the room, and the process that only runs the script kept its 64 MB, which is the number of section 9.3. Seven fuzz tests asserted with `assert {:ok, :kept, _} = outcome, message`, which raises a match error before the message is made. They assert with `match?` now, and `Ampule.Test.Fuzz.broken/1` puts into the message what the guarded process ended with. The five properties of regular expressions had the same fault, and say what their process ended with as well.

The review of milestone 14 (section 12.3):

153. **Nine agents reviewed the code against the threat model, and that is not the review from outside** (section 12.3). Each was given a copy of the repository, the threat model, one border of it to attack, and a VM under a limit on its memory. They wrote some 250 probes and reported 63 findings: one that let a stored program read a hidden field, three that could take much memory or time from a host, and the rest bounded. Every finding was measured again. What was mended has a test, and what was left is in section 6 of the threat model. The agents are of the same kind as the one that wrote the code, which is what the plan means to exclude with "somebody outside".
154. **A stored program brings the code that this version of Ampule compiles for the library, or it is refused** (sections 7.2, 8.7). A stored program says itself where the code of the script ends, and what stands behind that was looked up in no dialect: it is the code of the library, written with every feature and with functions that count on what they are handed. A binary that put the end at 0 ran a script that read a hidden field of a struct, built a struct that the host's check never saw, and used features that its dialect does not have. Now the compiler is asked for the code of the functions of the library that the script calls, and the stored code behind the script must be that, or the reason is `:library`. The price is that a stored program is tied to the code of the library: a version of Ampule that compiles one of those functions otherwise refuses the program, and the program that it compiles from the text has another hash. Before 1.0 nothing is promised there (P20). Section 14 has what a promise needs. **This choice decides what an upgrade of Ampule does to runs that wait, and should be looked at.**
155. **The verifier holds a stored program to what the machine counts on** (section 7.2). The parts of a node come before it and every node stands in one place, so the code is a tree and no node is a part of itself. A call that takes the place of its caller is the last thing that its function does, so `call_depth` counts. The code of a script names only those functions of the library that a script can call. A block has a key of the type that the dialect declares for its entry. A name that a report shows has 255 characters at the most and none that ends a line or moves a cursor, and so has the name of the file. What it does not do is follow which variables are bound: code that was changed can read a variable without a value, and ends with `:internal`. Of 7,317 copies of one stored program with one byte changed, 5,848 are refused, and 778 of the 1,469 others end that way. It is an error with a report of fixed size and no way out, and it is written down as known.
156. **A snapshot that nobody signed is held to the limits that the host names** (section 8.6). A snapshot holds the limits of its run, and whoever can write it chose them: one that named a ceiling for every limit loaded. Now a snapshot whose signature was not checked has none of the limits on sizes above those of the dialect, or of `limits:` in `Ampule.load/3` and in the options of a runner, where a host gave the run others. The steps that a run owes are no more than those it has used: with 2^59 of them a call came back 18 million times without a step. The steps of its life, its counters, its quotas and the number of its request are what a run counts, and no check can know them: that is what the signature is for.
157. **A script keeps no more variables in its function values than it has bytes** (section 7.5). A function value holds the list of the variables that it keeps, and one inside another makes the outer one keep the same. 2,000 variables under 2,000 function values inside each other were 42 KB of text and 65 MB of code. Such a script is a compile error now.
158. **The process that parses is watched, and its time limit is what bounds parsing** (section 7.1). The parser of Elixir takes time with the square of the size for names with dots between them, 10.2 seconds for the largest text, which is the limit. The process that reads went on after its caller was gone or had given up. A watcher ends it now, at the time limit and when the caller ends. Names of functions and of modules, and messages of the parser, are shown without characters that end a line, and a call that no clause of a function of the library takes no longer raises in `Ampule.run/2`. The block of an entry or of a handler that is written as clauses, `main do x -> 1 end`, made `Ampule.compile/3` raise with the text of the script in the stack trace, and is a diagnostic now.
159. **What a clause, a guard and a walk cost** (section 9.2). Three pieces of work in the choice of a clause were bounded by the size of the script alone. A clause that fails cost 1, and can have bound 255 parameters first: 6,300 ns for a step. It costs 1 and 1 for every 4 parameters. A tuple or a list that is written out in a guard was made for nothing, and costs 1 for every 4 parts. A pattern of many texts in front of `<>` is one text when the compiler is done with it. `length/1` and `list[key]` walked a list of any length in one step, 8 million elements in 10 ms, and stop where one step may walk no further, with `:too_much_work`. The most that one choice costs is the limit for a step and one comparison more, 862,143 steps with the defaults, and the pages say that now.
160. **A question about a character is asked once, and five more changes to regular expressions** (sections 9.2, 9.5). A set with letters such as `\w` beyond ASCII asks the engine of the BEAM, and a count copies the set: a thousand copies asked a thousand times at each character, about a hundred times what was charged, and one piece of a search took a second. The answer is kept for the character, each letter after the first is priced, and what the engine said about the two letters next to an edge of a word is kept. A search for all matches held its places without a count: the matches times the groups are the elements of the call now. A set that begins with `]` read a range that follows wrongly, a set that looks like a named one, as `[.a.]`, was taken where the engine refuses it, and with the modifier `x` and without `u` the engine skips the byte 0x85 inside a pattern: that byte is refused there.
161. **A call of the library that is refused pays for the work that found that out, where it is more than a walk of one call's elements** (sections 9.2, 9.8). `Enum.concat/1` and `Enum.flat_map/2` listed map after map, each within its own limit: 21,845 maps of three keys of a megabyte in one call took 692 ms. What the maps cost together is looked at now. `Enum.frequencies/1`, `Enum.sum/1`, `Enum.join/2`, the padding functions, `Float.parse/1` and `Regex.replace/4` charge what they did before they refused. Padding is charged by its bytes as well as by its characters: a character can have 255 bytes, and a step made a kilobyte. `String.split/1` charges for the table that the BEAM makes of the blanks at every call.
162. **The first look at a row is paid for in a comparison and where a value is shown** (section 9.9). The BEAM hands out the keys of a large map that hash the same all at once, so beginning to go through such a map is work for every key of its row: 1.6 ms for 65,536, which `==`, `in`, a pinned variable and `inspect/1` did for a few steps. A comparison of two maps of more than 32 entries pays a part for every 8 entries, once, when it comes to their first long key. Showing a value takes room for a look into a large map as if it were text, a character for every 4 entries, and shows a map that there is no room to look into as `%{...}`.
163. **A key of a map has 1,024 bytes at the most** (sections 5.2, 9.7). The BEAM hashes a key again whenever the map around it changes its form, which a change of another key brings about, so a key of a megabyte made every such change the work of a megabyte for the price of a short key. A text, the name of a script atom and a whole number as a key have 1,024 bytes at the most, which is more than the longest name of an atom. A longer one is the error `:not_a_key` where a script makes the map, `:long_map_key` at the door, and a damaged snapshot. The alternative was a price for every key of a map at every change, which honest scripts would pay.
164. **The compiler keeps the names of variables by their SHA-256** (sections 7.5, 9.9). Its maps of names are maps of the BEAM, and names can be found that all hash the same: 15,400 of them as the parameters of one function compiled in 2.75 seconds, where other names take 26 ms. A name of more than 8 bytes is kept by its SHA-256, which nobody can make the same for two names. A fixture of 8,000 such names holds five shapes of script to three times the time of other names.
165. **Atoms of both forms come in the order of their names** (section 5.10, which changes B61). A map handed out the atoms of the vocabulary before those that a script made up. So a script could see which names its dialect has, and a run that was stored and loaded under a dialect with a larger vocabulary saw another order, which B61 was made to prevent. The two rows are one now, by name, in `Map.keys/1` and its relatives and where a small map is shown.
166. **A whole number of more than a word counts by its bytes** (section 9.4). Every number was one part. Two tuples of 49,000 references to one number of 1,024 bits were 98,002 parts and a snapshot of 12.8 MB, and a runner held 61 MB for an answer of that kind. Such a number is 1 part and 1 for every 8 bytes, at the door, in a comparison and in a stored run.
167. **A text that leaves a script is copied when it keeps more than twice its size alive** (section 9.4). A text that was cut out of a larger one is a reference into it, and the door copied such texts on the way in and not on the way out: a result of 65 bytes kept a megabyte alive in the host, and fourteen of them 14 MB. The result of a run, the arguments of a command and those of an effect are looked through for such texts, which are copied. The name of a script atom that the host hands in is copied as a text is.
168. **A message of the door names nothing of a hidden field** (sections 6.6, 9.4). An atom that the vocabulary does not have, inside a struct, is named in the refusal, and so was one in a field that scripts do not see, with the name of the field in another message. Both need a mistake of the host, and both went into an error that a script author reads. Inside such a field the refusal names the struct and nothing else.
169. **`<>` makes a text of the size of the two** (section 9.3). The BEAM joins two texts into one that can grow: at least 256 bytes, outside the heap, and gone through at every garbage collection. A run that held 80,000 short keys made with `<>` took 196 ns for a step of an empty loop where it takes 25 otherwise, and `in` on its maps 430 ns. The two are copied into a text of their size now, which is in the heap when it is short: 35 and 82 ns.
170. **The storage of programs: a pace, a number, a table that stays, and nothing without a reading** (section 8.8). Taking a program out makes the VM look through every process: 0.2 ms of processor time for each megabyte that the processes hold, 1.3 seconds for one program on a VM with 6 GB. A script author decides how many programs there are, and all that were unused went in one sweep, inside the process that every start of a new program waits for: 60,000 small programs took it 124 seconds. Programs go one at a time now, a second apart unless the host says otherwise, and there are 10,000 at the most, so the storage is full for longer and the programs without room are copied. The table belongs to the application and not to the process, which finds what was stored when it is started anew: before, it forgot the programs and they stayed in the VM. The room that the VM gives back late is bounded by what the VM says of its area and by nothing else, so where the VM says nothing, nothing is stored, and the limit of the storage is a quarter of the area at the most. The alternative, a storage without `:persistent_term`, means a copy of the program in every worker, which is what the storage is there to avoid.
171. **Four small things in the runner** (sections 8.8, 11.2). The option `:memory` takes the size of the smallest process of the VM at the least: with 7 bytes it set no limit at all, and with a little more the start failed with a stack trace. A run that was lost while it stood inside a function of the library is reported at the call into the library, where one in twenty had no place. `:limits` can be given with `:snapshot`, for choice 156. And `context:` with a struct raises the `ArgumentError` that the page promises.

Version 0.1.0:

172. **Version 0.1.0 was made without the review from outside** (section 12.3, choice 148). The plan made that review the condition for a first version. On 27 December 2026 the owner of the project decided to make the version after the review by the nine agents (choice 153), knowing that it is not that review. So the README, the guide to limits and safety and the threat model say in their first lines that nobody from outside has reviewed Ampule, and that scripts of hostile strangers belong on a node of their own until somebody has. The version is the number in `mix.exs` and the tag `v0.1.0` of the repository, which the links from the documentation to the source point at. Nothing was published as a package. With the version, the branch `master` of the repository became `main`.

The attack on version 0.1.0 (section 12.3):

173. **One agent attacked version 0.1.0, and what it found was mended after that version** (section 12.3). On 27 December 2026 the owner of the project asked whether somebody who can only hand in scripts can end the VM, make it stop, or get out of the sandbox. One agent went after that, with five helpers that each took one border, all of the same kind as the one that wrote the code: so this is not the review from outside either. Nothing got out of the sandbox and nothing made an atom. A script could end the VM of a host (choice 175), make a million steps take an hour (174), and have the storage of programs hold gigabytes that it did not count (178). Smaller things were found beside them, and more while those were mended (176, 177 and 181). The choices from here on are what was changed. What was left is in section 6 of the threat model. The code of version 0.1.0 has all of it.
174. **`--` stops where nothing is left on the left** (section 9.2). `[] -- list` went through the whole list on the right and compared nothing, so it cost no step: a run with the default limits took 15 seconds for its million steps where 35 ms are right, and about an hour with a list of two million elements where no watchdog ends it. The same happened whenever the list on the left ran empty first. The walk ends there now, and what honest scripts pay is the same.
175. **A program has each pattern, command and effect once, in tables, and a pattern each of its sets** (sections 7.2, 9.5). A term of the BEAM that holds one piece in many places has it once, and a copy has it once for every place. The compiler made every place of a script that has a pattern point at one compiled pattern, a count wrote an instruction with the whole set for each of its rounds, and the call of a command or of an effect held its whole description. A script of 23 KB with one pattern in 1,000 places was a program of 0.1 MB in memory and of 244.5 MB as a copy, and a script of 189 bytes waited with 7 GB. A host copies a program and a run whenever it sends them, and `Ampule.Runner` did so itself: a start with a script of 92 KB took 4.8 GB for a moment, which ended a VM that had 4 GB. Now the code ends in three tables, a node has a number, a pattern in a run is its text and its modifiers, and the functions of `Regex` find the instructions in the table by that text. The same script is 0.3 MB as a copy. The alternative, to count a program by what a copy of it takes and to refuse a large one, would have left a waiting run as it was, and would refuse scripts that do no harm.
176. **A call that is being worked out counts with the nodes that it has still to work on** (section 8.6). A frame holds the arguments, the elements or the pieces that are still to come as the rest of a list of nodes, which is a piece of the program and costs nothing in memory. A copy of the run has it for itself, once for every frame, and the count took a frame for one part: a script of 200 KB waited with 40,000 parts, 9.8 MB in memory and 15,253 MB as a copy. Each such node is a part now, where a run comes to wait and in a snapshot. A run of version 0.1.0 that was stored inside such lists with more than `value_parts` nodes to come is refused, which takes a function that calls itself from inside a list of thousands of elements, hundreds of calls deep.
177. **A range is counted by the size of its numbers** (section 9.4, with choice 166). A range was four parts whatever its numbers were. In a dialect that allows 65,536 bits a script of 231 bytes waited with 19,000 ranges of large numbers: 95,517 parts and 151 MB as a copy. A range is one part and the parts of its three numbers, wherever a value is counted.
178. **The storage counts the texts of a program** (section 8.8). A program was counted as the words of a copy. The VM keeps a text of more than 64 bytes outside of the term that has it, and the texts that the parser of Elixir reads from a script are outside whatever their size, so a copy has eight words for each and not the text: 10,000 programs with one text of 250,000 bytes were counted as 19 MB and held 2.4 GB. A program now counts as the words of a copy and, for each text outside of the term, its bytes and 64 more. The room is still one for all the runners of the VM, and who comes first has it: that is left, and section 14 names what would change it.
179. **A runner is handed its program once, and a program that fits no worker is not copied** (section 8.8). The one who started a runner handed it the program twice, and the limit of the worker was looked at when the worker next collected its garbage: for a program of 269 MB as a copy that the storage had no room for, the VM held 1.3 GB more for a moment, to end the run for want of memory. Now the program is handed over once, inside the run. Where the storage has no room and one copy is more than `:memory` allows, nothing is copied: the run ends with `:out_of_memory` as soon as its runner has started, and a snapshot is refused with `{:snapshot, :out_of_memory}`. `reply/3` and `signal/3` asked the runner for the whole program when the storage did not have it, 8.3 ms an answer for a program of 20 MB. They ask for what the check needs.
180. **A savepoint is charged for the context that it writes out** (sections 8.4, 9.2). A run that comes to wait pays a step for every 4 parts of what it holds, because that is what a snapshot of it has. A snapshot has the context as well, which is the host's and which the script paid for once, at its start: with a context of 790 KB a script made 10,125 savepoints in 200,000 steps, and the runner handed 7.6 GB to `handle_savepoint/2`. A savepoint costs a step for every 4 parts of the context now, which makes that 5 savepoints. A wait that is no savepoint costs what it cost.
181. **A run that owes steps starts no work with a value that comes back** (sections 8.1, 9.2). Only a node looked at the steps that are left. Where a call returns into an operation that waits for its value, and the result of that into the next, no node is between them: `def f(n, a), do: (if n == 0, do: a, else: echo(f(n - 1, a)))`, 5,000 calls deep with a list of 49,000 elements, came back from `Ampule.run/2` after 24 seconds and 980 million steps with a limit of a million. It was found while the snapshots were mended, and it is not what the threat model said of the longest step. A frame that works with a value now begins only in a run that owes nothing. Otherwise the run pauses with the value in its state, a new place for a run to stand, which a snapshot can hold. Version 0.1.0 cannot read such a snapshot. The check is one comparison for such a frame, and a step takes what it took: 22.8 ns in a counting loop.
182. **A snapshot that nobody signed owes no more than a step can cost** (section 8.6, with choice 156). Choice 156 held what a run owes to what it has used. A snapshot can say that it has used 10^15 steps and owes them all, and then every call of the host pays and does no work: a runner paid 3 million slices in a second with the status `:working`, most of an hour for the whole debt. What such a snapshot owes is held to what one step can cost by the limits of the run, 2,310,720 steps with the defaults, and a worker pays what a run owes with one call. A run owes no more than that by the limits that it ran with, since every step is held to a limit (section 9.2). Of 46 scripts that were written to make one step dear, the dearest left a run owing 561,020 steps with the defaults, a `with` of eight guards that each take the `length` of a list of 4,490,000. The fuzz tests store a run where it pauses, read it back and compare all of it, what it owes included. So the bound changes no run that is read with its own limits. A run that a host reads with lower limits than it ran with can owe more: one that compared two lists of 3 million elements with `compare_parts` at 10 million owed 5,900,012 steps. Such a number is lowered and not refused. Read with the limits of the dialect, that run reaches its request after 24 calls of 100,000 steps in place of 60, with the same result and the same 54,000,024 steps used. A refusal would lose it, at the one snapshot of many that was written right after a dear step. And a refusal would find out nobody who wrote a snapshot by hand: a number that passes is as easy to write.
183. **A refusal of a stored struct does not say which atoms the VM has** (section 8.6, with choice 81). A struct that was stored with a field which it does not have now was refused in two texts, one for a name that is an atom of the VM and one for any other, so whoever can change a snapshot could ask which atoms the VM has, and so which modules the host has loaded. There is one text now, the struct is read to its end in both cases, and the VM is asked for an atom only for a struct with an `upgrade:` function, which is handed the old fields by their atoms. For such a struct a difference is left: its function is asked for a name that is an atom.
184. **A name of the context that the dialect does not declare is not looked at** (section 8.6). Its value was read with the whole limit of parts, checked and then dropped: 200 such names in a snapshot of 10 MB took 716 ms to load. The value is not looked at now, and the load takes 62 ms. The memory of decoding is what is left, as number 14 of section 6 of the threat model says.
185. **A counter of a run ends at 2^60 - 1** (section 8.6). `load/3` takes a counter below 2^60, and a run counted on from there, so a snapshot with a counter at its end loaded, the run asked once more, and what `dump/2` wrote of it was refused. The steps of a run stay at that number, and an effect that was asked for that often is not asked for again: the run pauses with `{:quota, name}`. For an effect without a quota `Ampule.grant/2` has nothing to add to and raises, as it does for steps at their ceiling, which ends a runner whose host grants (number 13 of section 6 of the threat model). A host that grants at every pause stops at a number of its own, and the documentation of `grant/2` and of the runner says so.
186. **A stored program has no list pattern of a rest alone, and no node larger than a script can write it** (sections 7.2, 9.7). A stored program could hold the pattern `[ | rest]`, which no script can write. The machine went on to the rest without a step and without asking for a list, so a function with 100,000 of them inside each other took 0.5 ms for every step, and the million steps of the default limit would have taken 508 seconds. And a `case` of 2,000,000 clauses loaded under the default limits, where a call of 1,000 steps went through all of them in one piece. The verifier refuses the first, and holds every node and every function of the script to twice `source_bytes` and 1,024 parts: its tuples, the elements of its lists, and a part for every 64 bytes of a text. A script writes three parts in two bytes at the most. The compiler makes neither form, which 12,000 generated scripts with 196,388 list patterns showed, and the machine is as it was. The number of nodes and the size of the binary are held to nothing still: what loading costs grows with them, in proportion, and what a step costs does not. And a program that was compiled with a larger `source_bytes` than the dialect that it is loaded for can be refused for a node that its own limit allowed.
187. **The loader and a report sort the names of a stranger, and keep none as a key of a map** (sections 9.8, 9.9, with choice 138). The loader of stored programs took the doubles out of lists of names with `Enum.uniq/1`, which keeps what it has seen in a map, and a report put the names of the variables into a map. With 30,000 names that hash the same a load took 4.1 seconds for names of the context, 9.4 for the fields of one struct and 4.1 for the events of handlers, where other names took 57, 52 and 14 ms. A failing run of a program with that many names of variables took 3.4 seconds, and every `Ampule.where/1` as long. Doubles are found by sorting now: the loads take 45, 37 and 10 ms, the run 20 and its report 14. The verifier also refuses a variable with two names, which the compiler never makes: the program of that report had 30,000 names for one variable. A variable that is named twice by its one name is another thing. The compiler makes it of a statement that binds its name twice, as `a = a = 1` does, and it loads. The rule as it was first written refused it, and with it a program that this code had compiled itself: `mix fuzz` found that at its full size, after 4,349 damaged scripts of one seed, where the tests of every day run 60.
188. **Reports and diagnostics hold no character that steers a terminal or a log** (sections 5.11, 10.1, with choice 53). Three places decided this, each in its own way. The loader looked for the bytes below 32 and for 127 in a label and in the name of a file, so U+0085, U+009B, U+2028 and U+202E of a stored program came out of `Ampule.Report.format/2`. A compile error showed the line of the script as it is, with the escape sequences that clear a terminal and set its title. And a text that a script raises kept the characters that turn text around. One function says which characters those are now, `Ampule.Report.control?/1`: the control characters, the separators of lines and of paragraphs, and the characters that set the direction of text, 79 in all. `plain/1` puts a space in the place of each, in every message, hint, name, value and line of a report and of a diagnostic, in the fields as well as in what `format` prints, so a host that shows the fields in its own way gets text that it can print. A tab is one of them, which changed one test: a terminal that shows a tab puts the marker under a line in the wrong place. The characters that are not shown and that some writing needs, the joiners of no width among them, stay as they are, and so does the name of a file that the host gives.
189. **Whether a stored program needs `def` is read off the numbers of its functions** (section 7.2, with choice 101). The loader counted: the functions of the script, less the main flow, the blocks, the handlers, the functions of the modules, and the functions that a function value names. In the code of the compiler a function value names a function of its own. A stored program can have one that names a function of `def`, and that function was taken off the count: `def f(x), do: x` with `f(5)` loaded in a dialect without `def`, and ran. Now a function of `fn` is one that a function value names and no call does, and every other function of the script that is not the main flow, a block, a handler or a function of a module is one of `def`. The other features were looked at in the same way, and one node was missing: `cond` ends with a node of its own, which a stored program can hold without an `if`, and which is a use of `if` now. For 12,000 generated programs the features are what they were. `|>` leaves no node, so no loader can ask for it. And a stored program can bring its functions as a script module into a dialect without `def`, as a compiled one can: such a program needs `:import`.
190. **What is stored holds no atom but its own, and the VM is not asked about a name** (sections 7.2, 8.6, 9.8, with choice 183). A stored program and a stored run were read with the safe form of `binary_to_term`, which refuses a name that is no atom of the VM. A name that is an atom was read, and was refused later for what it was, in other words, or not at all: in the value of a name of the context that the dialect does not declare, which is dropped without a look (choice 184), the name of an atom gave a run and any other name a refusal. So `load/3` told whoever wrote the binary which atoms the VM has, and with that which modules the host has loaded, in every place of a program and of a run and not in a struct alone. The binary is gone through now before the VM reads it (`Ampule.Stored`). A stored program holds 109 atoms and a stored run 36, which the two modules list by name, and any other is refused where it stands, with one text, whether the VM knows the name or not. A process, a reference, a function and bits that are not whole bytes cannot be decoded. Looking at the term after the VM had read it gave one refusal as well, and took 83 ms for a name that is an atom against 38 ms for one that is none, in a binary of 8 MB: both take 18 ms now. Going through a stored program of 1.6 MB takes 3.6 ms of the 63 ms that loading it takes, and a snapshot of 274 KB loads in 4.0 ms where it took 3.6. The price is two lists that have to be kept: a new kind of node, pattern, operator, frame or state is added to them, or what was stored with it is refused, which the tests of storing notice. What choice 183 left for a struct with an `upgrade:` function is still left.
191. **A whole number that the VM does not read out of bits is over the limit** (section 9.3, with choice 50). The VM has no whole number of more than 65,535 words, which is 4,194,240 bits. It reads a segment of any size as a number when the number fits, and for any other its match fails. The machine took that match for one that cannot fail, and refused a segment by its size from 4,194,304 bits on. So a script that read 4,194,241 to 4,194,303 bits that are not zeros made the machine raise, and the run ended with `:internal` and all its steps counted as used. It is the error `:number_too_large` now, with the steps that the run used.
192. **The whole numbers that a call makes out of a range count by their bytes** (sections 5.10, 9.2, 9.7, with choices 60 and 166). `Enum.to_list/1` of a range asked for room for the number of its elements and cost a step for every 4 of them, whatever the size of the numbers. A list of 65,536 numbers of 1,024 bits is 10 MB, and 60 such lists were 606 MB that a run held after a million steps. A whole number that does not fit in a word of the machine counts with what it takes in memory now: 8 bytes and its own, beside the 16 of its element. One call makes no more of them than `value_bytes` has room for, which is 6,898 numbers of 1,024 bits with the default limits, at a step for every 64 bytes. More is the error `:list_too_large`, which says how many numbers of that size a call makes. That holds for every function that lists a range, for `Enum.take/2` and `Enum.drop/2` of a range, for the ranges that `Enum.zip` is given, and for `Enum.with_index/2` when it counts from a large number. A list of numbers that fit in a word costs what it cost.
193. **Work on a whole number of more than 1,024 bits costs steps by its size** (sections 5.5, 9.2, with choice 70). A dialect can raise `integer_bits` to 65,536, and a number of that size has 8 KB. Work on it cost a step: `rem`, `div` and `*` took 10 to 15 µs for a charged step, writing such a number into a text 0.5 to 1.5 µs, and counting a range of such numbers 15 to 21 µs. The prices are in the table of section 9.2, with what was measured. A run knows from its limits, and from the limits that its program was compiled with, whether it can hold such a number. One that cannot looks at no size, so a number of 1,024 bits or fewer costs what it cost with any limit, and the tests of steps that existed pass unchanged. Two things took time at a high limit with small numbers as well: the check of the limit negated the limit for every operation, 0.9 µs at 65,536 bits, and compares the size of the result now. Three things are left as they are. The price of a division is one rule, which charges a division by a number of 64 bytes or more 10 to 100 times its work. A function of the library pays two divisions for a range of long numbers that it is given, whether it divides or not. And at the default limit nothing has a new price: a call that counts a range of numbers of 1,024 bits takes 0.2 to 0.6 µs for its 2 to 6 steps, because a price there would be paid by honest scripts.
194. **The compiler keeps a function by its name, its number of arguments and a hash that a script does not choose** (section 9.9, with choice 164). The compiler kept the functions of a script in maps with the name and the number of arguments as the key. Names can be found for which those keys all have one hash: 9,709 functions with such names are a script of 262 KB that took 1.45 seconds to compile, and 0.09 seconds with other names. The key has the name as choice 164 keeps it for a variable now as well, which is the SHA-256 of a name of more than 8 bytes: for the functions of a script and of a module, for the clauses that were seen, and for the functions that `&` makes. A block is known by its name and its key, and a script writes the key with any bytes in it, so the map of the blocks has the SHA-256 of the two. That script compiles in 90 ms now. The hints for a name that is not there read the names out of the keys, in a fixed order.
195. **A run ends at the same place whether its steps are given at once or in small calls** (section 8.1, with choice 181). Choice 181 left one place where the two parted. A call that was given fewer steps than the run has left can end, with a value that has come back, on exactly the last step of the run. The call is past its own steps, so the machine starts no work with the value, and the run has no step left, so no later call went on with it. A run that is given all of its steps in one call owes nothing at that place and does the next operation. In a script of the fuzz tests that doubles a text, with 20,000 steps, the run in one call stood at a later node after 21,279 steps, and the run in calls of 1,745 steps stayed where it was after 20,000. A call that ends in that way goes on with no steps now, which is as far as the run in one call comes, and the run owes what that one owes. The property of choice 196 found it, in two of some 3,900 scripts, and version 0.1.0 does not have it. The alternative, a frame that begins no work in a run that has used exactly its steps, is one rule for every place, and with it `1 + 2` is no longer done with the 3 steps that it takes.
196. **The fuzz tests were given what the attack and its mends showed them to lack** (section 12.3). A program that `load/3` makes of a stored one is held to what a copy of it takes, as a compiled one is. The test that changes what is stored puts the atoms and the tuples of the form that it changes for the most part: with both forms refusing an atom that is not their own, one list of changes in ten of a stored run and one in eight of a stored program ended at that refusal and never reached the checks behind it, and one in 23 does now. A new property puts an atom that its writer chose into any place of a stored run and of a stored program. And every script defines a function that squares a whole number, whose bits double with each round, and a property runs the scripts under a limit of 2,048, 16,384 or 65,536 bits: such a run keeps the rules of the machine, and comes to the end of the run with the default limit unless that one had a number that was too large. It found the mistake of choice 195 at 40 times its usual size. And the scripts have a statement that binds its name twice and binds it again after that, for what choices 187 and 197 are about.
197. **A report shows the value that a name has, also after a statement that bound the name twice** (section 10.3). `a = a = 2` binds two variables: a new one for the match on the right, and after it the one that the name had, which a statement uses again. The name stands for that one from then on, and the new one keeps what it was given. Of two variables with one name a report chose the one with the larger number, which is the new one here: after `a = 1`, `a = a = 2` and `a = 3` it showed `a = 2` under a message about 3, and version 0.1.0 does the same. A report now takes the variable that can be seen from the later node on, and of two that can be seen from the same node on the one that the compiler wrote first, which was bound last. For every other script that is the variable that it took before. This was found while the mistake of choice 187 was looked at, and it is no matter of safety.

Version 0.2.0:

198. **Version 0.2.0 has the mends of the attack** (section 12.3, with choices 172 and 173). On 28 December 2026 the owner of the project went through the choices that were left to the owner, and decided three of them. What a snapshot that nobody signed owes beyond the cost of a step is lowered and not refused (choice 182). A run with a counter at its end pauses, as a run at the ceiling of its steps does, and the documentation says that a grant has an end (choice 185). And the format of a snapshot keeps the number 1, although version 0.1.0 does not read a run that stands with a value in its hand (choice 181): before version 1.0 there is no promise that one version reads what another wrote, so the number is raised only after Ampule has reached that version. Then the owner made the version. It is the number in `mix.exs` and the tag `v0.2.0` of the repository, which the links from the documentation to the source point at. The review from outside has not happened: the README, the guide to limits and safety and the threat model still say so in their first lines, and still put scripts of hostile strangers on a node of their own. Nothing was published as a package.

After version 0.2.0:

199. **Stored code is held to the compiler's with `===`, a function has no more names than its text has bytes, and a description by hand is held to what the declarations refuse** (sections 6.2, 6.3, 6.6, 7.2, 8.6, 9.5). On 28 December 2026 a model of another maker reviewed version 0.2.0, with a reader for each of five parts of the code and probes of its own. It found no way for the text of a script to end the VM, to leave the sandbox or to pass its limits, and reported two findings as grave and twelve as smaller. Each was measured again. Five were mended. The code that a stored program brings for the library was compared with what the compiler gives by `==`, for which 0 and 0.0 are the same: in a program of 30 calls of the library, 34 of the 1,245 whole numbers behind the script could be written as floats, in a number that is written out, in a pattern and in a guard. Seven of those programs gave what the script gives, four another result and 23 an error of a script, and none hung or ended with `:internal`. Whoever writes a stored program writes the code of its script as well, so this gave little, and it broke what the threat model says of such code. The comparison is `===` now, also for the number of arguments of a function value, which a stored program and a snapshot could write as 1.0: such a function could be called, and `is_function(f, 1)` said that it is none. The names of the variables of a function had no bound on their number, and a report looks through them and sorts them at no step: with 200,000 names in a stored program of 4 MB a run of 7 steps took 20 ms to fail, and 183 to 263 ms with 2,000,000 in one of 40 MB. A script binds a name in two bytes at the least, as each `a=` of `a=a=1` does, so a function of the script has no more names now than `source_bytes` says. In a description that is written by hand, the default of a field of a struct could be the atom `:__struct__`, which the vocabulary by name then had, and a script wrote `%{__struct__: :id}`, a map that the host takes for a struct. A module that exposes such a struct compiled, and was refused at its first use. The declaration refuses it now, and a description by hand is refused when it is used. And such a description could give a command or an effect a whole number without a range, which `defcommand` and `defeffect` refuse. Two sentences were wrong: the README said of every snapshot that a changed one is refused, and that no search takes longer than its size says. A function that looks for every match starts a search behind each match: `Regex.scan/2`, `Regex.replace/3`, `Regex.split/2` and the two functions of `String` that take a pattern used 3 million steps for `~r/(?:|a*c)/` in a text of 1,000 times `a` and 48 million in one of 4,000, all counted. Three findings were left as they are. A snapshot that nobody signed can go on at any node of its program, also one of the library: that is what promise 9 of the threat model and the page of `Ampule.load/3` say of such a snapshot, whoever can write it can write the value that the node gives as well, and of 40 pauses of `Enum.map([1, 2, 3], fn x -> x * 2 end)` 29 stand behind the code of the script, so the bound that the review asked for refuses the runs of the host. A limit for the process of `Ampule.Regex` that counts shared texts ended a search of 1,000 bytes out of a text of 100 MB, which is the host's own text. And the storage of programs can keep a program that a sweep has taken the row of, when the process that puts it there stands still for two sweeps between the answer of the storage and its next line: nobody has shown that, the program counts in what the VM says of its area, which the storage asks before it lets a program in, and putting it there in the process of the storage would copy every program once more. What is smaller is as it was: a process that asks a runner which its host ends with a reason of its own ends with that reason, the limit on whole numbers that the compiler makes anew for every number it reads, 150 ms against 48 to 68 ms for 65,000 of them at 65,536 bits, a pattern of a stored program with bytes that are no UTF-8, and the last element of `Enum.join/2`, which can go over the work of one call by its own cost.

Version 0.2.1:

200. **Version 0.2.1 has the mends of the review** (section 12.3, with choice 199). On 28 December 2026 the owner of the project read the review of choice 199 and what was measured of it, and decided one thing: a snapshot that somebody changed is no matter of safety, because a host keeps its snapshots where no script author can write. The threat model says the same of a snapshot that nobody signed, and has the signature for a host that cannot keep them there, so the finding about such a snapshot stays as it is written down. Then the owner had the mends merged and made the version. It is the number in `mix.exs` and the tag `v0.2.1` of the repository, which the links from the documentation to the source point at. The review was the work of a model and not of a person, so the review from outside has not happened: the README, the guide to limits and safety and the threat model say so in their first lines, and still put scripts of hostile strangers on a node of their own. Nothing was published as a package.

After version 0.2.1:

201. **Bytes that are no characters, and pieces that a split leaves out, are paid for** (section 9.2). An attack of 29 December 2026 on version 0.2.1 with the text of scripts found no way out of the sandbox and none to end the VM, and one script that got 733 ms out of the million steps of the default, where a plain loop takes 39. It asked for a character of a megabyte of `"\xFF"` again and again, at the price of letters, while it held 23,000 short texts. What is held matters because the VM copies it when it collects garbage: at some sizes every collection is a full one, and the time goes up and down with the size. `length`, `last`, `at`, `slice` and the two `pad` functions of `String` cost 2 steps for every byte of a text that is not valid UTF-8, four times what they cost for other text. So with the default limits they refuse such a text of more than 281,072 bytes, or of more than 140,536 where a place is counted from the end, and one stray byte in a long text is enough for that. The owner chose this over going through the stray bytes one by one, which is more code and gains little where every second byte is stray. `String.split/1`, and `String.split/3` with `trim: true`, cost a step more for every byte that the pattern took, because an empty piece that is left out is as much work as one that is kept. Twice the price before the work would have refused every text of more than some 562,000 bytes, so this is charged when the work is done. The bytes that the pattern took and the pieces that are left are together no more than the bytes of the text, so a call owes at the most what one call may cost and a step for every byte of a text, which is under the bound of choice 182 with any limits. The load test makes the calls that leave the most garbage with 13 sizes of what a run holds, and allows 16 times a plain step. Text with accents, Korean text and line ends are allowed 40 times: they are as slow as they were, up to some 500 ms for the million steps. The owner left that as it is, and the threat model has it (section 6, item 1).

Version 0.3.0:

202. **Version 0.3.0 has the mends of the attack on version 0.2.1** (choice 201). The owner of the project had them merged and made the version on 29 December 2026. A script that ran with version 0.2.1 can end otherwise: with the default limits, `length`, `last`, `at`, `slice` and the two `pad` functions of `String` refuse a text that is not valid UTF-8 from 281,073 bytes on, or from 140,537 where a place is counted from the end, and a split that leaves out empty pieces uses more steps. The number of the version is in `mix.exs` and in the tag `v0.3.0` of the repository, which the links from the documentation to the source point at. The review from outside has not happened: the README, the guide to limits and safety and the threat model say so in their first lines, and still put scripts of hostile strangers on a node of their own. Nothing was published as a package.

Looking into a run (section 10.9), designed on 29 December 2026. The owner of the project went through these on that day and decided them:

203. **A run that failed is stored as a snapshot,** with one more state. The first draft had a form of its own for it, a core, for fear that a failed run goes on by mistake. The functions that let a run go on refuse a failed one already, and with one form the same tools look into every run.
204. **A stored run is read with its program,** also when it failed. The draft put the names and the places into the core as text, so that it could be read without. That took 840 bytes in the middle where a snapshot takes 586, and gave a second form to write, read and check.
205. **A failed run that is too large is refused.** The draft cut it: with the 50 nearest calls, the 10 outermost and a share of the room for each value, all of the 2,033 failed runs of the measurement gave something to look at. A snapshot that was cut cannot go on, so it needs marks for what is left out and rules for who may read them. That can be added later, and is in section 14.
206. **What the failing operation was given is stored with the run.** The first version of this section left it in the message, where it is cut. The price is a list that has to be kept: for every reason of an error, which of its values are values of the script.
207. **A failed run is kept when the host asks for it, once, with `keep_failed: true`,** and the run remembers it. A report is always made (choice P23), and a snapshot holds values. The alternative is an option of every call that runs the script, as `steps:` is.
208. **A failed run keeps a binary and not its state.** The alternative costs nothing when a run fails, and is dangerous to send to another process.
209. **A field that scripts cannot read has a mark in the details, and its value with `hidden: true`.** The value is in the snapshot. The alternative is to show it always, and a host that shows the details to the author of a script then has to know about it.
210. **A runner has a callback for a run that failed and another for one that is paused,** with the words that this document has for the two. A loop that does not end uses up its steps, so it is paused and has not failed, and it is what one most wants to look into. The alternative is one callback for both. No name for it says that a run which ended well is not meant, and a host that adds to the budget as a matter of course would pay for a snapshot each time.
211. **`Ampule.Runner.snapshot/2` reaches a run that is working at the end of its slice.** The alternative is to let it wait for the next wait of the run, as `park/2` does. A script that never waits could then not be looked into.
212. **The details have the real values,** and `format/2` makes text of them. The first version of this section had text only, for fear of values that are huge as a copy. What was loaded from a snapshot has been counted already, so that is a matter of a run that is still in memory, and there a mark stands for the value that does not fit.
213. **The module is `Ampule.Run.Details`,** because it shows what a run holds, whether the run was stored or not. It was `Ampule.Picture` at first, which says the same as snapshot. `Ampule.Snapshot.Analyzer` was looked at: the function takes a run and not a snapshot, what it gives is data and no conclusion, and `Ampule.Snapshot` is an internal module. It is the first public module that is not directly under `Ampule`.

Made while the first step of it was built, on the same day. The owner of the project agreed with them:

214. **Counting values that do not fit has a limit of its own,** and so have the texts of their marks and the number of variables. Without it a script with 20,000 variables that each hold a tuple of 2^60 parts has each of them counted up to `value_parts`, which is 2,000 million parts of work for the host. The price is that after ten such counts a value of more than 64 parts gets a mark, also where there was room for it.
215. **The variables that can be read at the place come first,** and the others after them, each in the order of their slots. So what most readers want to see is counted before the values of branches that are over. The alternative is one order for all, with the ones that cannot be read in between.
216. **A function value that is held too often does not fit as a whole.** What a function value holds is counted as part of it, as a snapshot counts it, and it gets the mark `:too_large` and not `:function` when that is too much. The alternative is a mark with its place and with marks for what it holds, which needs a rule for where such a mark stops.
217. **A variable that the last statement of a block binds is not there.** Nothing can read it, so the compiler gives it no name, and a report does not have it either.

Made while the second step was built, on the same day. The owner of the project was shown them before the step was committed:

218. **Of the values that an operation failed on, each is kept that fits.** Section 10.9 said that the run is written without them when they do not all fit. Then the key that a huge map does not have is lost with the map. The price is a mark more in the form of a snapshot, and a limit on the counting: 255 values, and 64 parts for each after the first that does not fit.
219. **A run that could not start is kept when the host asks for failed runs,** with its report, no calls and no context. The value that was refused is in the message, cut, and in nothing else. The alternative is that `dump/2` raises for it, and a host then has to tell this error from all others before it stores a run.
220. **A failed run that is loaded is written anew.** Keeping the binary as it came is cheaper, and would bring limits that a stranger wrote under the signature of the host. Writing it is at most a fifth of the time that reading a failed run takes, in the middle, and at most 37 of 100 over all runs that were measured.
221. **A runner takes the option off a run that it loads.** The alternative is to refuse such a snapshot, or to let the worker write the run before it tells the error, which can end the worker without the error being told. With the third step a runner has its own way to keep a run.
222. **`details/2` does not ask the host about the structs of a failed run,** and `load/3` does. Otherwise a check with another answer than a moment ago, for instance one that looks at a date, would keep the host from looking into a run that it has in its hands.

Made while the third step was built, on the same day. The owner of the project agreed with them:

223. **A paused run is written before the host is told that it is paused,** and is lost when the worker has no memory for that. The alternative is to tell the host first, as with an error. Then a host can add to the budget of a run that is gone a moment later, and has to be told of the same run twice.
224. **A run that has failed is over while it is written.** An event that comes in that moment is refused, and is not held and then dropped. The host is told of the error when the snapshot is there or is lost, and the watchdog looks after that.
225. **`snapshot/2` refuses a run that holds too much, and does not wait until it holds less.** The one who asks knows how long to go on asking, and the runner does not. Each question is answered with a snapshot of its own, so what was told to the run before the question is in the answer.
226. **A callback for a snapshot answers `{:ok, state}` and nothing else.** `handle_savepoint/2` can stop the runner as well. Here `handle_outcome/2` follows at once, and it is the place to stop.
227. **`:keep_failed` of a run can be `:later`,** in the worker of a runner and nowhere else. It is how the worker gets the state of a run that failed after it has told the error. The alternative is a second way through every function that runs a script.

Made while the fourth step was built, on the same day. The owner of the project agreed with them:

228. **`mix ampule.details` compiles the script when it is given no program.** Many hosts keep the script and not the program. The hash says whether it is the right one, so the worst that can happen is a refusal. The alternative is to ask for the program always, which section 10.9 advises to keep.
229. **The task does not check the signature of a snapshot,** and its documentation says so. It has no option for the key. The alternative is to read the key from a variable of the environment, which can be added when somebody needs it.
230. **The view of the notebook makes its own HTML** in place of `Kino.Tree`, which cannot show the maps of a script. The price is some 60 lines in the notebook, which escape what a script wrote. The alternative is to turn the names in the keys into texts first, and then a reader cannot tell a name from a text.

Decided by the owner of the project on 29 December 2026, after the review of section 10.9 as it was built:

231. **A script author cannot write a snapshot, and no page says otherwise** (sections 3 and 8.6, with choice 200). A script author reads and writes scripts and nothing else. The host stores its snapshots and loads them, and a script author can neither hand one in nor change one where it is kept. Choice 200 said so already. The table of section 3, the README, the guide to limits and safety and the threat model still had a changed snapshot among the things that a script author may try, and the threat model counted whoever can write the store among those who are not trusted and had changed snapshots among its threats. They say now that nobody but the host writes there, and section 4.6 of the threat model says what loading does and names no threat. The full check of `load/3` stays, for a snapshot that is damaged, that belongs to another program, or that is from before a change of the dialect. The signature stays, for a host that shares its store with others. The code does what it did: what choices 156, 182 and 220 hold a snapshot to that nobody signed is built and tested, and whether it stays is another decision. The review found that such a snapshot can say that its run is kept when it fails, which the host did not ask for. That is left as it is, since whoever can write a snapshot can write every value in it.

Made while what else that review found was mended, on the same day. The owner of the project agreed with them:

232. **The details find a variable that is written down twice by sorting** (with choice 187). The reader took the doubles out of the variables that cannot be read with a map of their slots and names. A script chooses the names, and names can be made that a map cannot tell apart by their hash. Nobody made such names for this map. The rule of choice 187 holds here as well, and sorting costs no more.
233. **A run that has not changed is written once for all who ask a runner for it** (with choice 225). The worker wrote the run for each question: 200 questions between two slices, about a run of 198 KB, held the script up for 682 ms and made 200 binaries with the same bytes. Now it writes once for those who ask between the same two slices, and once for those who ask one after the other of a run that waits. What was told to the run before a question is still in its answer, since anything that is told to the run ends the sharing. A worker that waits drops the binary after a second without work, with the rest of what its work left behind.
234. **In the text of the details, a function value without room for what it holds is shown without it, and the name of a variable is cut after 40 characters.** A function value in a file with a long path took 170 characters at a width of 40, and a name of 200 characters was written in full. A report cuts a name at the same length.
235. **The details do not have the value that a paused run has in its hand:** the arguments of an effect that it has not asked for yet, or a value that a function is about to give back. The run and its snapshot have it, and the documentation of `Ampule.Run.Details` says that the details do not. The alternative is to give it, counted like the values that an operation failed on. It can be added when a tool for stepping needs it.
236. **A run of an earlier version that is held in memory is not read** (with choice 198). Such a run has no field for `keep_failed`, and the functions that read the field raise for it. Before version 1.0 a run crosses a change of version neither in memory nor as a snapshot.

## 14. Later

Not in the first version, in no particular order:

- **Handlers on the side** (`mode: :side`). They work in the trial.
- **A handler for errors,** so that a script can tidy up before a failed run ends.
- **A handler that takes the value of its event apart in its head,** with a pattern in place of the variable.
- **Storing the answer of an effect when it arrives,** so that a crash between an answer and the next savepoint does not repeat the effect.
- **A callback of the runner for a request that is given up,** when an event takes its wait (section 8.8).
- **The events that a runner holds, kept when its run is parked.** They are lost with the runner now.
- **Structs defined by scripts.**
- **A shorter name for a struct in scripts,** with `expose SIP.URI, as: URI`.
- **`for`, `alias`, `import ... only:`, default arguments, more sigils.**
- **Entry blocks and handlers in script modules.**
- **The number of script modules as a limit that a dialect sets.**
- **Function values and regular expressions as arguments of commands.**
- **A search that skips to where a match can start.** A pattern that can start anywhere is started anew at every character of a long text, which costs about 9 steps for a character where the BEAM's engine looks for a first character (section 9.5).
- **A text that a run holds in several places, counted and stored once,** and a frame of the library that drops what it no longer needs. A run could then be stored in the middle of a search through a text of any size that a value can have (section 8.6).
- **The options of `Regex` that are left out,** such as `capture:` and `include_captures:`.
- **Warnings and several errors in one compilation. Type checks from the types of the dialect.**
- **A graceful limit on the total memory of a run** while it computes (section 9.3).
- **A choice of a clause that can pause between two clauses,** so that one which compares much takes its steps instead of ending the run (section 9.2).
- **A lower price for long keys in large maps:** a count of the long keys that a run has made, or a look at a map that shows it is not one row (section 9.9).
- **A type for ranges in signatures.**
- **Storing a run with less memory.** `dump/2` and `load/3` build the written form of a run in memory (section 8.6).
- **A formatter for scripts.** Elixir's formatter makes an atom of every name in the text, so it must not run on a text from a stranger inside the VM of the host.
- **Dialects that include other dialects,** and dialects built while the host runs.
- **Moving a waiting run to a newer program.**
- **Stored programs that a later version of Ampule reads** (choice 154): a program that the host signs, so that the code which it brings for the library can be taken as it is, or the functions of the library kept by their version beside the programs.
- **A check of which variables are bound,** in a stored program and in a stored run, so that neither can end with `:internal` (choice 155).
- **A storage for the programs of runners that costs the VM nothing when a program goes** (choice 170).
- **A share of that storage for each host or each author of scripts,** so that one who fills it does not make the programs of the others copies (choice 178).
- **A bound on the number of nodes and on the bytes of a stored program** (choice 186).
- **A price for work on whole numbers of up to 1,024 bits, and a price for a division that follows the size of what it divides by** (choice 193).
- **The LiveView playground** (section 12.2).
- **More to look at in a run (section 10.9):** a snapshot of a failed run that is cut where it is too large (choice 205), what an expression has half worked out, and something for a run whose process was killed, beyond its last savepoint.

## Appendix A. The trial

The trial was written during the discussion to check claims, and thrown away as a design: ten versions of an interpreter, the last one 1,900 lines of Elixir, a matcher for regular expressions of 363 lines, and experiments numbered up to 38. Everything was measured with Elixir 1.20.5 on OTP 29 on Linux. The numbers in this document come from those experiments. The plan builds them again as tests of the real library.

### A.1 What exists on the BEAM today

Nothing found in the investigation combines Elixir-like syntax, a configurable language, an exact limit on processor time and stopping in the middle of a run with a state that can be stored.

**luerl** (1.5.1 with later fixes), measured:

| Property | How luerl does it | Measured |
|---|---|---|
| Isolation | a list of forbidden names: `luerl_sandbox` overwrites about a dozen globals | `debug`, `string.rep`, `os.time` and `setmetatable` stay available |
| Limit on processor time | looks at the reduction counter of the process every 100 ms, then kills | a limit of 100,000 took effect at 29 to 34 million; every limited run takes at least 100 ms; the state is lost |
| Limit on memory | only `max_heap_size` | a text of 128 MB was built under a limit of 8 MB |
| Stopping in the middle | not possible | no coroutines; host functions that call back into Lua recurse on the Erlang stack |
| Tail calls | none | recursion 1 million deep took 2.4 s and 347 MB |
| Speed | | `fib(27)` in 350 to 550 ms |

What luerl does well was taken over: the whole state is one immutable value, host functions are the only way out, and code is compiled once and run many times.

**Others.** The `lua` package (1.1.0, a Lua VM in Elixir) counts instructions and charges library work by size, but ends a run when the budget is used up and does not offer stopping in the middle. Dune takes Elixir syntax and runs it through Elixir's own evaluator; its README says that it cannot offer strong security guarantees. Of nine durable-execution systems looked at, eight continue by replaying a journal and not from a snapshot.

### A.2 The fuzz runs

| Run | Result |
|---|---|
| 3,000 random scripts, before the fixes | the interpreter raised in 1,835 |
| 60,000 random scripts, 10.5 billion steps, after the fixes | no exception, nothing stopped from outside, no call of 100,000 steps took longer than 17 ms |
| 30,000 random and damaged texts into the compiler | first 7,162 raised; in the end none |
| 20,000 scripts with handlers and modules, 8,395 handler runs | no exception, no internal error |
| 200,000 random terms at the door | no wrong decision |
| 40,000 scripts with atoms and structs, answered with random host values | no exception; the host was never handed a broken value |
| 40,000 scripts with error reports | every script error had a report with a place; the largest was 1,835 bytes |
| Atoms, from a cold start, 160,000 inputs | 28 atoms, all from the parser's fixed set |

The fuzz runs found six holes in an interpreter that had been hardened by hand: a failing script that took memory from the owning process, large whole numbers, measuring that was not charged, a parser that raises, a value of the interpreter that a script could forge, and a command that leaked a process identifier into a script. Later runs found two more: a struct from the host that was checked only for its shape, and a function value that a script could take apart.

### A.3 What the trial does not have

These parts of the design have not been tried: guards, `cond`, `with` and `unless`; functions with several clauses; `&`; ranges; the pin, `===` and `!==`, `--`, `in` and the access brackets; the library; typed signatures; entries; the macros for structs and events, with `fields:` and `text:`; the runner as a module, with its limit on held events; compiling in a process of its own; the full check and the signature of snapshots; warnings; a graceful limit on total memory.
