# Ampule: threat model

Written in milestone 14, for version 0.1.0 before its release.

**Status.** This page was written by those who built Ampule. Nobody from outside has reviewed
it or the code yet. The plan asks for that review before a first release, and the last section
says where a reviewer should start. Read every "stops it" below as "is meant to stop it, and a
test holds that it does for the cases the test has".

The [design](design.md) says how Ampule is built, and its section 9 is the long form of what
this page lists. [Limits and safety](limits-and-safety.md) is the short form for a host
developer.

## 1. Who is who

| Who | Trusted? | What they control |
|---|---|---|
| The **host developer**, who is also the **dialect author** | yes | The application, the dialect, the commands and effects, the limits, where runs and programs are stored. |
| The **script author** | **no** | The text of scripts and of script modules. Through a script: every argument of a command and of an effect, and the result of a run. |
| Whoever can **write where the host stores** snapshots and programs | no, unless the host signs what it stores | The bytes that `Ampule.load/3` and `Ampule.Program.load/2` are given. |
| Whoever **sends values through the host** to a run: the answer to an effect, the value of an event, the context | as far as the host trusts them | Values that pass the door on their way in. The host decides who may send what. |

The model is the one that was agreed for the design: the dialect author is trusted and the
script author is not. Two things follow that are easy to lose sight of. A command is trusted
code that is handed untrusted arguments. And everything that a host shows a script author, a
diagnostic, a report, the result of a run, is output to a stranger.

## 2. What is defended

1. **The VM stays up.** No script ends it, and none makes it slow for others beyond the steps
   that the host gave its run.
2. **The time of the host's processes.** A call of `Ampule.run/2` and its relatives comes back
   after the steps it was given, and no single step takes long.
3. **Memory.** A run takes what its limits allow, and a process that runs it can be given a
   limit that kills it and nothing else.
4. **The tables of the VM that never shrink:** atoms above all, and the area for terms that all
   processes share.
5. **What a script can reach.** Only the commands and effects of its dialect, with arguments of
   the declared types, and nothing of the BEAM: no module, no process, no file, no clock.
6. **What the host is handed.** Every value that leaves a script is plain data within the
   limits, a struct of the host is one that its own check accepts, and a hidden field is never
   shown to a script or set by one.
7. **The interpreter's own values.** A function value, a regular expression and a script atom
   cannot be forged or taken apart by a script.
8. **What a script author is told.** Reports and diagnostics hold nothing of the host: no stack
   trace of Elixir, no module name, no exception of a command.
9. **Stored runs.** A snapshot that somebody changed is refused, or is a state that a script
   could have reached by itself.

## 3. Where a stranger's bytes arrive

| Border | What arrives | Code |
|---|---|---|
| Compiling | the text of a script and of its modules | `Ampule.Syntax`, `Ampule.Compiler`, `Ampule.Pattern.Parser` |
| Running | the program that was made from that text | `Ampule.Machine`, `Ampule.Walk`, `Ampule.Library.*`, `Ampule.Pattern.Matcher` |
| The door | values out of a script: arguments, requests, results. Values into one: the context, results of commands, answers, events | `Ampule.Door` |
| Loading | a snapshot, a stored program | `Ampule.Snapshot`, `Ampule.Verifier`, `Ampule.Program` |
| Telling | values of a script inside reports and diagnostics | `Ampule.Render`, `Ampule.Report`, `Ampule.Diagnostic` |
| The runner | answers and events from any process of the host | `Ampule.Runner` |

A script has no other way in. It cannot name a module of the BEAM, send a message, or read
anything that a command does not hand it.

## 4. Threats

Each row names what a script author can try, what stops it, and the tests that hold that.
The tests are files under `test/ampule` and `test/fuzz`.

### 4.1 Compiling

| Threat | What stops it | Tests |
|---|---|---|
| A text that makes the parser of Elixir raise, hang or take much memory | The parser runs in a process of its own with a limit on its memory and its time that grow with the text. A text has `source_bytes` at the most. What the parser raises never reaches the caller. | `read_test`, `compile_cost_test`, `compiler_fuzz_test` |
| Names that become atoms while a text is parsed | The parser is told to make no atoms of names: it hands them over as text. It makes atoms from a fixed set of its own, 52 at the most. | `atoms_test`, `atoms_fuzz_test` |
| A construct of Elixir that Ampule does not have: `quote`, `send`, `:erlang.halt()`, a module of the BEAM | The compiler takes what it knows and refuses the rest. Nothing of a script is ever evaluated or compiled by Elixir. | `compile_errors_test`, `language_test`, `compiler_fuzz_test` |
| A pattern of a regular expression that takes long to compile or makes a huge program | A pattern has 256 bytes, 5,000 instructions and a count of 1,000 at the most, and all patterns of a program 20,000 instructions. A group that makes no instruction is not copied by a count. | `pattern_test`, `library_bounds_test` |
| A script module that the host fetches by a name of the script | The loader of the host is asked once for each name, a name is text, and the modules count towards `source_bytes` and a fixed number of 16. | `modules_test`, `modules_fuzz_test` |
| A diagnostic that carries the text of a huge script back | The line that a diagnostic shows is cut by its bytes. | `compile_errors_test`, `report_fuzz_test` |

### 4.2 Running: time

| Threat | What stops it | Tests |
|---|---|---|
| A loop without end | Every node of a program costs a step. A run pauses when the steps of its call or of its life are used up, and keeps its state. | `steps_test`, `machine_fuzz_test` |
| Recursion without end | `call_depth`. A call in tail position leaves no frame. | `machine_test`, `branches_test` |
| One operation on a large value: comparing, joining, `++`, `in`, a pattern | Each is charged by the size of its work, and stops at a limit of its own. | `operators_test`, `walk_test`, `values_test` |
| Many costly comparisons in one choice of a clause, many guards that look into a large map, or many long keys in one map | All of them count towards one limit for a step. | `one_call_test`, `edges_test` |
| One call of the library that does much work | It works out its cost first, and work over the limit for one step is refused. It makes or copies 65,536 elements at the most. A list is walked through no further than 4 times that limit. | `library_load_test`, `library_bounds_test`, `library_fuzz_test` |
| A function of Elixir that is slow on one kind of value: text that is no UTF-8, a letter under thousands of accents, a list of texts to look for | Each was measured with the worst value that could be made for it, and is given the value in pieces, replaced, or bounded (design 9.8, rule 16). | `library_load_test`, `library_bounds_test` |
| **Keys of a map that all hash the same,** so that every look goes through all of them | A look with a key of more than a word into a map of 64 entries or more is charged by the entries of the map, whether it finds the key or not. Maps are made in one go, listed without a look, and compared side by side (design 9.9). | `long_keys_test`, `colliding_test`, `library_load_test`, `edges_test` |
| A regular expression that goes back in the text without end, as `(a+)+$` does in most engines | No pattern of a script reaches the engine of the BEAM. Ampule's matcher never goes back, and its work is counted and done in pieces. | `regular_expressions_test`, `regex_fuzz_test` |
| A whole number of a million digits | `integer_bits`, everywhere a number can come from. | `limits_test`, `operators_test` |
| An effect that costs the host something, asked for without end | Quotas, and the steps of the run's life. | `effect_test` |
| Events without end against a run | An event is taken only while the run waits, costs steps like any code, and a runner holds 32 unless the host says otherwise. | `events_test`, `runner_test` |

### 4.3 Running: memory

| Threat | What stops it | Tests |
|---|---|---|
| A value that is large when it is made: `String.duplicate`, `<<0::size(n)>>`, a list of a billion numbers | The size of a result is known from what an operation is given, and is checked before anything is made. | `limits_test`, `bits_test`, `library_test` |
| A value that is small in memory and huge to walk through: `x = {x, x}`, sixty times | Nothing walks a value of a script without counting: comparing, measuring, showing, sending and storing all use the counted walk. | `walk_test`, `render_test`, `door_test` |
| Many values that are each within the limit | The memory limit of the process that runs the interpreter, which a runner sets, with large binaries counted. It kills that process and nothing else. | `runner_test` |
| Memory outside the heap of the process, which that limit does not see | A list of texts to look for has 1,024 bytes together, because the BEAM makes a table for it outside the heap. Texts over 64 bytes are counted with the option of the limit. | `library_bounds_test`, `library_load_test` |
| A function of Elixir that needs many times the size of what it is given | Changing the case, counting characters and reading a float are done in pieces or with a bound. Every call of the library is tested in a process of 32 MB. | `library_load_test` |
| An exception inside the interpreter, whose reason and stack trace are copied to every linked process | Every operation checks what it is given and returns an error. A last rescue makes anything else an error of fixed size. Nothing prints, sends or formats what came out of the interpreter. | all fuzz tests fail on an exception or an `:internal` error |
| The state of a run that waits, stored | It has `value_parts` at the most, checked before it is written. | `snapshot_test` |

### 4.4 Tables of the VM

| Resource | Why a script cannot fill it | Tests |
|---|---|---|
| Atoms | No name of a script becomes an atom. A name that the vocabulary of the dialect does not have is a script atom, a sealed struct around a text. | `atoms_test`, `symbol_test`, `atoms_fuzz_test`, which counts the atoms of the VM around hostile scripts |
| Processes, ports, ETS tables, loaded code | A script has no word for any of them. A runner costs two processes while its run works and none while it is parked. | by construction |
| The area for terms that all processes share | The storage of programs has a bound and copies a program that it has no room for. | `programs_test`, `runner_fuzz_test` |
| References | A script cannot make one. | by construction |
| Timers | A script has no word that starts one. Ampule keeps one for each runner that works. A host has one for each run that waits, and bounds the time that a script may ask for. | by construction |
| The mailbox of a runner | Values are checked by the door in the process that has them, before they are sent. The events that a runner holds have a maximum. | `runner_test` |
| Logs | Ampule logs nothing of a script. What a command logs is the host's. | by construction |

### 4.5 The door

| Threat | What stops it | Tests |
|---|---|---|
| A value of the host that a script should not get: a pid, a reference, a function, a struct that is not exposed | The door refuses it, with a reason for the host developer. | `door_test`, `door_fuzz_test`, with a checker that was written apart |
| A value that looks like one of the interpreter's own: a map with `__struct__`, a forged function value | Only plain data enters. The interpreter's values are sealed structs that a script can neither open nor make, and `:__struct__` is in no vocabulary. | `values_test`, `struct_fuzz_test` |
| A struct of the host with a field that its check refuses, or a hidden field read or set | A struct is checked where a script builds or changes one and where one comes in, and hidden fields are kept out of patterns, of `inspect/1` and of reports. | `structs_test`, `struct_host_test`, `struct_fuzz_test` with `Ampule.Test.Intact` |
| A small part of a large binary that keeps the whole alive | A text is copied at the door. | `door_test` |
| A result or an argument that is huge | `value_parts` and `value_bytes`, counted on the way out. | `door_test`, `command_test` |
| Arguments of the wrong type for a command | The types of the signature are checked before the command is called. | `command_test`, `type_test` |

### 4.6 Stored runs and programs

| Threat | What stops it | Tests |
|---|---|---|
| A snapshot that was changed where it is stored | It is checked in full when it is loaded: its form, every reference, the sizes against the limits, the structs against the dialect, the hash of the program. What is wrong is refused with a reason, and nothing raises. | `snapshot_test`, `storage_fuzz_test`, which changes stored runs at random |
| A changed snapshot that is still well formed: other values in the variables, more steps | The check cannot know what the host stored. The host keeps snapshots away from script authors, or signs them: `Ampule.dump(run, sign: key)`. The signature is looked at only when `load/3` is given `verify:`. | `snapshot_test` |
| A stored program that was changed | It is linked and verified again when it is loaded, and its patterns are compiled from their text. A stored program cannot be signed: it belongs where the host keeps its code. | `stored_program_test`, `storage_fuzz_test` |
| Reading a snapshot makes atoms or large terms | It is read with the safe form of `binary_to_term` and counted as it is walked. | `snapshot_test`, `atoms_fuzz_test` |

### 4.7 Telling

| Threat | What stops it | Tests |
|---|---|---|
| A report that holds a huge value, or that takes long to make | Values are in reports as text only, made by a renderer with a budget that shows 16 levels and looks at no more than it shows. | `render_test`, `report_test`, `library_bounds_test`, `report_fuzz_test` |
| A report that tells a script author about the host | A report for the author has places in the script and nothing else. What a command raised is kept for the host developer. | `report_test`, `errors_test` |
| `inspect/1` that shows what is hidden or sealed | It shows a function value without what it keeps, a hidden field not at all, and a run as its state alone. | `inspect_test`, `struct_fuzz_test` |

## 5. What was looked at for this version

- **The fuzz tests,** fourteen files, run in every build with fixed seeds and a new one, and a
  hundred times larger with `mix fuzz` before a push. They fail on an exception, an internal error, a process
  that the memory limit or the watchdog stopped, a call of bounded steps that takes long, an atom
  made from the text of a script, a report that is large or has no place, and a broken value
  handed to the host. Mistakes were planted in Ampule, milestone by milestone, to see whether
  the tests find them: in the door, the structs, the events, the modules, the matcher and the
  runner. Design 12.3 lists them, and says which few were found only after a test was added.
- **Every function of the library was read against three rules** (design 9.8): no work that grows
  with a value without counting it, nothing raises, and the work is asked for before it is done.
  Three agents, each with a part of the library, wrote 67 probes between them and reported
  sixteen findings. All were measured again and mended, and each has a test now.
- **How a map finds a key** was looked at, because the design had named it as not examined. It
  was a hole from the first milestone on (design 9.9).
- **The lines that no test reached** were listed for the modules of section 3, 216 of them, and
  read. Where a budget can end in such a line, a test now runs a script at every budget around
  it. That found one more hole of the kind above: a guard that looked for a long name which a
  large map does not have paid nothing for the look.
- **A long run of the fuzz tests,** four times the size of `mix fuzz`, which takes 56 minutes. It
  failed two tests, and neither through a mistake of the library. The engine of the BEAM is
  wrong about a pattern that Ampule's matcher is right about: for `(?:a|^a){0}k` it finds no `k`
  in `ak`. And a process of the test that stores a run at every stop held several copies of a
  state of the largest size, and was ended at the 64 MB that the test gave it. Design 12.3 has
  both. The tests were mended, and a second run of that size passed.
- **The resources of the VM** were gone through one by one (4.4 above, design 9.6).
- **Every call of the library is measured** with the largest and the most awkward values that the
  limits allow, in a process of 32 MB, against the time that its steps stand for.

## 6. What is left, and known

These are accepted for this version. None of them lets a script out of its limits, and each is
something a reviewer may weigh differently.

1. **A step is not a fixed time.** A step of a script takes about 30 ns on the machine of the
   measurements. A step that a function of the library charges may stand for up to 8 times
   that in the tests. The slowest that were measured: a look with a long key into a map whose
   keys do hash the same, 85 to 190 ns for a step; `String.length/1` of a megabyte of bytes that
   are no characters, 160 ns.
2. **One step can be long.** A run pauses between two steps. One call of the library can do the
   work of 562,144 steps with the default limits, which is some tens of milliseconds. A search
   for a regular expression works in pieces of 16,384 steps, and a piece ends between two
   characters of the text, so it runs over by what one character costs with the largest
   pattern. A host that needs shorter steps lowers `compare_parts`.
3. **A call that is refused can have worked first.** Some calls find out that their work is too
   much only after a walk of up to 65,536 elements, and are not charged for it. The run ends
   there.
4. **Long keys cost honest scripts something** (design 9.9). A map of fewer than 64 entries is
   not charged, which leaves rows of up to 63 keys, under a microsecond each.
5. **A map of the host's own code** with keys from strangers has no protection from Ampule.
6. **The memory limit of a process kills, and is looked at when the process collects garbage.**
   There is no graceful limit on all that a run holds between two waits.
7. **All the matches of `Regex.scan/2`** are held at once, up to the 65,536 elements that one
   call makes.
8. **Parsing takes memory.** The parser of Elixir needed up to 1,920 bytes for each byte of a
   hostile text. Its process may take 16 MB and 1,536 bytes for each byte, which is 400 MB for
   a text of the largest size, for a moment. A host that compiles the texts of strangers lowers
   `source_bytes`, or compiles few of them at a time.
9. **Three functions can change the case of a letter otherwise than Elixir** in text that is not
   valid UTF-8 (the page of `Ampule.Library.String`). It is a difference in a result, and no
   way out.
10. **The numbers are those of one machine and of OTP 29 with Elixir 1.20.** Another OTP can hash
   otherwise, parse otherwise and cost otherwise. Tests notice the first two.

## 7. What is not covered

- **It is one VM.** A command that asks for one piece of memory which the operating system
  refuses ends the whole VM, and a bug in the BEAM is a bug for every run. Scripts of hostile
  strangers belong on a node of their own, or in a container with limits of its own.
- **Commands and effects.** They are the host's code, and every argument of one was chosen by a
  script author. Putting it into an SQL statement, a shell command, a path or a URL needs the
  care of any input from outside. A command that does not come back cannot be stopped.
- **What a script may know.** A script that is allowed to ask for a customer's record can read
  it. Ampule limits what a script can call, and not what the calls give.
- **Timing.** A script cannot read a clock, but whoever sends it and gets its result back can
  measure how long it took. Nothing in Ampule runs in constant time.
- **Many runs.** The limits are for one run. How many runs a stranger may start, and how many
  programs may be compiled, is the host's to bound.

## 8. For a reviewer from outside

The places where a mistake would matter most, in the order in which they are worth a look:

1. **`Ampule.Walk` and `Ampule.Door`:** the counted walk and the one function that every value
   passes. A walk that misses a kind of value, or counts it too low, is a way to much work.
2. **`Ampule.Machine`:** the charge of every operation, and the last rescue. Is there a path on
   which an operation of the BEAM is applied to a value of a script before its size is known?
3. **`Ampule.Library.*` and `Ampule.Library.Tools`:** each function against the three rules. The
   check of milestone 14 was done by agents of the same kind as the one that wrote the code,
   which is the weakest point of this page.
4. **Design 9.9:** whether the keys that fit into a word really cannot be made to hash the same
   in numbers, on every OTP that is supported, and whether the price is right.
5. **`Ampule.Snapshot` and `Ampule.Verifier`:** what a changed snapshot or program can be made
   to do before it is refused.
6. **`Ampule.Pattern.Parser` and `Ampule.Pattern.Matcher`:** the bound on the work of a search,
   and the one place where the engine of the BEAM is asked about a character.
7. **`Ampule.Syntax`:** the limits of the process that parses, and what the parser of a later
   Elixir does with a text that this one refuses.
8. **`Ampule.Runner.Worker` and `Ampule.Runner.Server`:** that a run never leaves the worker
   with a value in the reason of an exit, and that the door is used in the process that has the
   value.

What would help most is a fuzzer that was not written by the authors: the generators of the
tests write what their authors thought of.
