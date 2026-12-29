# Ampule: threat model

Written in milestone 14, for version 0.1.0. This is the page of version 0.3.0.

**Status.** This page was written by those who built Ampule. Nobody from outside has reviewed
it or the code yet. Nine agents have, each with one border of section 3 to attack, and section 5
says what they found. They are of the same kind as the one that wrote the code, so that is not
the review that the plan asked for before a first version. Versions 0.1.0, 0.2.0, 0.2.1 and 0.3.0
were made without it, by the decision of the owner of the project. That review is still wanted,
and the last section says where a reviewer should start. Read every "stops it" below as "is meant
to stop it, and a test holds that it does for the cases the test has".

**After version 0.1.0.** On 27 December 2026 one agent attacked the code of that version, to
end the VM, to make it stop, or to get out of the sandbox. It broke promises 1 to 4 of section
2. It broke none of the others as they are written, and found two things beside promise 8: a
refusal that told which atoms the VM has, and text of a script that reached a terminal with
its control characters. Section 5 says how. The rows and the items below are as they are
after the mends, which version 0.2.0 has. Version 0.1.0 does not have them.

**After version 0.2.0.** On 28 December 2026 a model of another maker reviewed the code of that
version. It found no way for the text of a script to end the VM, to get out of the sandbox or
to use more than its limits. It found a stored program that brought code of the library with a
float in the place of a whole number, which a row of 4.6 says cannot be, and four smaller
things. Section 5 says which, and what was left as it is. Version 0.2.1 has the mends.

**After version 0.2.1.** On 29 December 2026 one agent attacked the code of that version with the
text of scripts alone. It found no way to end the VM, to get out of the sandbox or to take more
memory than the limits allow. It found scripts that took up to some 20 times as long as as many
plain steps. Version 0.3.0 has the mends for the two slowest kinds, and item 1 of section 6 has
what is left.

The [design](design.md) says how Ampule is built, and its section 9 is the long form of what
this page lists. [Limits and safety](limits-and-safety.md) is the short form for a host
developer.

## 1. Who is who

| Who | Trusted? | What they control |
|---|---|---|
| The **host developer**, who is also the **dialect author** | yes | The application, the dialect, the commands and effects, the limits, where runs and programs are stored. |
| The **script author** | **no** | The text of scripts and of script modules. Through a script: every argument of a command and of an effect, and the result of a run. |
| Whoever can **write where the host stores** snapshots and programs | yes: this is the host and nobody else. A script author cannot write there. A host that shares its store with others signs its snapshots. | The bytes that `Ampule.load/3` and `Ampule.Program.load/2` are given. |
| Whoever **sends values through the host** to a run: the answer to an effect, the value of an event, the context | as far as the host trusts them | Values that pass the door on their way in. The host decides who may send what. |

The model is the one that was agreed for the design: the dialect author is trusted and the
script author is not. Two things follow that are easy to lose sight of. A command is trusted
code that is handed untrusted arguments. And everything that a host shows a script author, a
diagnostic, a report, the result of a run, is output to a stranger.

A script author reads and writes scripts and nothing else. The host stores its snapshots and
loads them, and a script author can neither hand one in nor change one where it is kept. So a
snapshot that somebody changed is no matter of safety (design choices 200 and 231). What this
page says about one is for a host that shares its store with others, and such a host signs.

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
   shown to a script or set by one. What `==` tells about hidden fields is in section 6.
7. **The interpreter's own values.** A function value, a regular expression and a script atom
   cannot be forged or taken apart by a script.
8. **What a script author is told.** Reports and diagnostics hold nothing of the host: no stack
   trace of Elixir, no module name, no exception of a command.
9. **Stored runs.** No script author can write one (section 1). A snapshot that is damaged, or
   that belongs to another program, is refused with a reason, and nothing in it makes
   `Ampule.load/3` raise. For a host that shares its store with others: a snapshot that the host
   signed and somebody changed is refused. One that nobody signed is refused, or is a run within
   the limits that the host names. It can hold what no script could have put there, and it can
   end with the error `:internal` (section 6).

## 3. Where bytes arrive

| Border | What arrives | Code |
|---|---|---|
| Compiling | the text of a script and of its modules | `Ampule.Syntax`, `Ampule.Compiler`, `Ampule.Pattern.Parser` |
| Running | the program that was made from that text | `Ampule.Machine`, `Ampule.Walk`, `Ampule.Library.*`, `Ampule.Pattern.Matcher` |
| The door | values out of a script: arguments, requests, results. Values into one: the context, results of commands, answers, events | `Ampule.Door` |
| Loading | a snapshot, a stored program: what the host stored, and not a script author's (section 1) | `Ampule.Snapshot`, `Ampule.Verifier`, `Ampule.Program` |
| Telling | values of a script inside reports and diagnostics | `Ampule.Render`, `Ampule.Report`, `Ampule.Diagnostic` |
| The runner | answers and events from any process of the host | `Ampule.Runner` |

A script has no other way in. It cannot name a module of the BEAM, send a message, or read
anything that a command does not hand it.

## 4. Threats

Each row names what a script author can try, what stops it, and the tests that hold that.
Section 4.6 is the exception: it names nothing that a script author can try. The tests are
files under `test/ampule` and `test/fuzz`.

### 4.1 Compiling

| Threat | What stops it | Tests |
|---|---|---|
| A text that makes the parser of Elixir raise, hang or take much memory | The parser runs in a process of its own with a limit on its memory and its time that grow with the text. A watcher ends that process at its time limit, and when its caller ends. A text has `source_bytes` at the most. What the parser raises never reaches the caller. | `read_test`, `compile_cost_test`, `compiler_fuzz_test` |
| A text that compiles to a program of many times its size, or takes long to compile | Function values inside each other keep no more variables together than the text has bytes. The compiler keeps long names by their SHA-256, those of variables and of functions and the keys of blocks, so names that hash the same cost nothing more. | `compile_cost_test` |
| Names that become atoms while a text is parsed | The parser is told to make no atoms of names: it hands them over as text. It makes atoms from a fixed set of its own, 52 at the most. | `atoms_test`, `atoms_fuzz_test` |
| A construct of Elixir that Ampule does not have: `quote`, `send`, `:erlang.halt()`, a module of the BEAM | The compiler takes what it knows and refuses the rest. Nothing of a script is ever evaluated or compiled by Elixir. | `compile_errors_test`, `language_test`, `compiler_fuzz_test` |
| A pattern of a regular expression that takes long to compile or makes a huge program | A pattern has 256 bytes, 5,000 instructions and a count of 1,000 at the most, and all patterns of a program 20,000 instructions. A group that makes no instruction is not copied by a count. A pattern keeps each of its sets once, and a program each of its patterns. | `pattern_test`, `library_bounds_test`, `copy_test` |
| A script module that the host fetches by a name of the script | The loader of the host is asked once for each name, a name is text, and the modules count towards `source_bytes` and a fixed number of 16. | `modules_test`, `modules_fuzz_test` |
| A diagnostic that carries the text of a huge script back | The line that a diagnostic shows is cut by its bytes. | `compile_errors_test`, `report_fuzz_test` |
| A diagnostic that carries characters of the script which steer a terminal or a log: an escape sequence that clears the screen, a mark that turns text around | The message, the hint and the line of a diagnostic have a space in the place of such a character. | `compile_errors_test`, `report_test` |

### 4.2 Running: time

| Threat | What stops it | Tests |
|---|---|---|
| A loop without end | Every node of a program costs a step. A run pauses when the steps of its call or of its life are used up, and keeps its state. | `steps_test`, `machine_fuzz_test` |
| Operations that follow each other with no node between them: a row of calls that return, each into a command or a `++` | A run that owes steps starts no work with a value that comes back. It pauses with the value in its state, and ends at the same place whether its steps are given at once or in small calls. | `steps_test`, `machine_fuzz_test` |
| Recursion without end | `call_depth`. A call in tail position leaves no frame. | `machine_test`, `branches_test` |
| One operation on a large value: comparing, joining, `++`, `in`, a pattern | Each is charged by the size of its work, and stops at a limit of its own. | `operators_test`, `walk_test`, `values_test` |
| Many costly comparisons in one choice of a clause, many guards that look into a large map, or many long keys in one map | All of them count towards one limit for a step. | `one_call_test`, `edges_test` |
| Work in a choice that only the size of the script bounds: a clause of 255 parameters that fails at the last, a list written out in a guard, `length/1` of a list of millions | A clause that fails is charged by its parameters and a guard by what it makes. `length/1` and `list[key]` end where one step may walk no further. | `choice_cost_test` |
| One call of the library that does much work | It works out its cost first, and work over the limit for one step is refused. It makes or copies 65,536 elements at the most. A list is walked through no further than 4 times that limit. | `library_load_test`, `library_bounds_test`, `library_fuzz_test` |
| A function of Elixir that is slow on one kind of value: text that is no UTF-8, a letter under thousands of accents, a list of texts to look for | Each was measured with the worst value that could be made for it, and is given the value in pieces, replaced, or bounded (design 9.8, rule 16). | `library_load_test`, `library_bounds_test` |
| **Keys of a map that all hash the same,** so that every look goes through all of them | A look with a key of more than a word into a map of 64 entries or more is charged by the entries of the map, whether it finds the key or not. Maps are made in one go, listed without a look, and compared side by side, and the first look at a row is paid for in a comparison and in showing a value. A key has 1,024 bytes at the most (design 9.9). | `long_keys_test`, `colliding_test`, `library_load_test`, `edges_test`, `render_test`, `values_test` |
| A regular expression that goes back in the text without end, as `(a+)+$` does in most engines | No pattern of a script reaches the engine of the BEAM. Ampule's matcher never goes back, and its work is counted and done in pieces. | `regular_expressions_test`, `regex_fuzz_test` |
| A set such as `[\w\d]` beyond ASCII, which asks the engine of the BEAM about one character, copied a thousand times by a count | The answer is kept for the character, so the copies ask once, and a question is priced by what it asks. | `pattern_test`, `regular_expressions_test` |
| A whole number of a million digits | `integer_bits`, everywhere a number can come from. | `limits_test`, `operators_test` |
| Work on a whole number of 65,536 bits, in a dialect that allows one: a division took 10 µs for one step | Above 1,024 bits work on a number costs by its size, also where a function of the library is given the number, or a range of such numbers. | `steps_test`, `walk_test`, `library_bounds_test`, `machine_fuzz_test` |
| An effect that costs the host something, asked for without end | Quotas, and the steps of the run's life. | `effect_test` |
| A savepoint asked for without end, where a runner writes the run out each time, with the context of the host | A run pays a step for every 4 parts of what is written, the context as well. | `effect_test` |
| Events without end against a run | An event is taken only while the run waits, costs steps like any code, and a runner holds 32 unless the host says otherwise. | `events_test`, `runner_test` |

### 4.3 Running: memory

| Threat | What stops it | Tests |
|---|---|---|
| A value that is large when it is made: `String.duplicate`, `<<0::size(n)>>`, a list of a billion numbers | The size of a result is known from what an operation is given, and is checked before anything is made. | `limits_test`, `bits_test`, `library_test` |
| A list of whole numbers that are each large, made out of a range: 65,536 numbers of 1,024 bits are 10 MB | Whole numbers that do not fit in a word count by their bytes where a call makes them out of a range, against `value_bytes`. | `library_bounds_test` |
| A value that is small in memory and huge to walk through: `x = {x, x}`, sixty times | Nothing walks a value of a script without counting: comparing, measuring, showing, sending and storing all use the counted walk. | `walk_test`, `render_test`, `door_test` |
| A value that counts as little and is large: one whole number of 1,024 bits, in 49,000 places | A whole number of more than a word counts by its bytes, at the door, in a comparison and in a stored run. A range counts by its numbers. | `walk_test`, `edges_test`, `copy_test` |
| **A program or a run that is small in memory and huge as a copy:** one pattern in a thousand places, a call that waits with thousands of elements still to come. A host copies both when it sends them or starts a process with them | Nothing of a program is in its code in more than one place: its patterns, commands and effects are in tables. A call that is being worked out counts with the nodes that it has still to work on. The fuzz tests hold every program that they compile and every run that waits to a number of words for a part. | `copy_test`, `compiler_fuzz_test`, `machine_fuzz_test` |
| Short texts that the VM keeps outside the heap, where every garbage collection goes through them | `<>` makes a text of the size of the two, which is in the heap when it is short. | `operators_test` |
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
| The area for terms that all processes share | The storage of programs has a bound on its bytes and on the number of its programs, stores nothing where the VM does not say how full the area is, and copies a program that it has no room for. A program counts as a copy of it and as its texts, which the VM keeps outside of the term. | `programs_test`, `runner_fuzz_test` |
| The memory of a runner, and of the one who starts it, for a program that the storage has no room for | The program is handed over once. One that is larger as a copy than a worker may be is not copied: its run ends with `:out_of_memory`. An answer and an event copy no program. | `programs_test` |
| The look through every process that the VM does when a shared term is taken out | The storage takes one program out in a second, however many scripts there were. | `programs_test` |
| References | A script cannot make one. | by construction |
| Timers | A script has no word that starts one. Ampule keeps one for each runner that works. A host has one for each run that waits, and bounds the time that a script may ask for. | by construction |
| The mailbox of a runner | Values are checked by the door in the process that has them, before they are sent. The events that a runner holds have a maximum. | `runner_test` |
| Logs | Ampule logs nothing of a script. What a command logs is the host's. | by construction |

### 4.5 The door

| Threat | What stops it | Tests |
|---|---|---|
| A value of the host that a script should not get: a pid, a reference, a function, a struct that is not exposed | The door refuses it, with a reason for the host developer. | `door_test`, `door_fuzz_test`, with a checker that was written apart |
| A value that looks like one of the interpreter's own: a map with `__struct__`, a forged function value | Only plain data enters. The interpreter's values are sealed structs that a script can neither open nor make, and `:__struct__` is in no vocabulary. | `values_test`, `struct_fuzz_test` |
| A struct of the host with a field that its check refuses, or a hidden field read or set | A struct is checked where a script builds or changes one and where one comes in, and hidden fields are kept out of patterns, of `inspect/1`, of reports and of the reasons that the door gives. The details of a run have a mark in their place, unless the host asks for them with `hidden: true`. | `structs_test`, `struct_host_test`, `details_test`, `struct_fuzz_test` with `Ampule.Test.Intact` |
| A small part of a large binary that keeps the whole alive | A text is copied at the door on its way in, and on its way out when it keeps more than twice its size alive: in a result, in the arguments of a command and in those of an effect. | `door_test` |
| A result or an argument that is huge | `value_parts` and `value_bytes`, counted on the way out. | `door_test`, `command_test` |
| Arguments of the wrong type for a command | The types of the signature are checked before the command is called. | `command_test`, `type_test` |

### 4.6 Stored runs and programs

Nothing in this section is something that a script author can try. A script author cannot write
where the host keeps its snapshots and programs, and cannot hand one in (section 1). The rows
say what loading does with what the host gives it: a store can damage what it keeps, and a host
can load the snapshot of another program, or one from before it changed its dialect. A host that
shares its store with others signs its snapshots.

| What is loaded | What loading does | Tests |
|---|---|---|
| A snapshot that is damaged, or that belongs to another program | It is checked in full when it is loaded: its form, every reference, the sizes against the limits, the structs against the dialect, the hash of the program. What is wrong is refused with a reason, and nothing raises. | `snapshot_test`, `storage_fuzz_test`, which changes stored runs at random |
| A snapshot that is well formed and is not what the host stored: other values in the variables or in the hidden fields of a struct, more steps, effects that were never counted | The check cannot know what the host stored. Only the host writes its store. A host that shares its store with others signs: `Ampule.dump(run, sign: key)`. The signature is looked at only when `load/3` is given `verify:`. | `snapshot_test` |
| A snapshot that names limits which the host does not allow: a text of a gigabyte, a comparison without end | A snapshot whose signature was not checked has the limits on sizes of the dialect, or of `limits:` where the host gave the run others, and owes no more steps than it has used, and than one step can cost. | `snapshot_test`, `runner_test` |
| A snapshot of a run that failed | It is checked like a run that is paused. No function lets a run go on that failed, and a runner refuses it. Its texts are held to 10,000 bytes and pass `Ampule.Report.plain/1`. What the run keeps is written anew from what was checked, with the limits that the host allows. Its message is what the snapshot says. | `failed_test`, `storage_fuzz_test` |
| A snapshot with a name of the context that the dialect does not declare | The name is dropped without a look at its value. | `snapshot_test` |
| A snapshot or a stored program with a name that is none of its form | A stored run and a stored program are gone through before the VM reads them, and hold no atom but those of their form: any other is refused in one text, whether the VM has it or not. A struct with a field that it does not have now is refused in one text as well, and the VM is asked for an atom only where a function of the host brings the struct up to date. So a refusal does not tell which names are atoms of the VM, and with them which modules are loaded. | `snapshot_test`, `stored_program_test`, `struct_storage_test`, `storage_fuzz_test` |
| A snapshot with a counter at its end | No counter of a run goes beyond 2^60 - 1, so the run can be stored again. | `snapshot_test` |
| A stored program that is not what Ampule wrote | It is linked and verified again when it is loaded, and its patterns are compiled from their text. The code that it brings for the library must be what this version of Ampule compiles, so only the code of the script is a script author's, and that is held to the dialect. A stored program cannot be signed: it belongs where the host keeps its code. | `stored_program_test`, `storage_fuzz_test` |
| A stored program with code that no script compiles to and that the machine does not count: a list pattern of a rest alone, a `case` of two million clauses | The verifier refuses a list pattern without an element, a node or a function with more parts than a script of the largest size can write, a function with more names of variables than such a script has bytes, and a variable with two names. | `stored_program_test` |
| A stored program that uses a feature which its dialect does not have: a function of `def` that a function value names | What a program needs is read off its nodes and off the numbers of its functions, whatever names them. | `stored_program_test` |
| Names that hash the same, in a stored program or among the variables of a report | The loader and a report sort names, and keep none as a key of a map. | `stored_program_test`, `report_test` |
| A snapshot that would make atoms or large terms when it is read | It holds no atom but those of its form, which is looked at before the VM reads it. It is then read with the safe form of `binary_to_term` and counted as it is walked. | `snapshot_test`, `atoms_fuzz_test` |

### 4.7 Telling

| Threat | What stops it | Tests |
|---|---|---|
| A report that holds a huge value, or that takes long to make | Values are in reports as text only, made by a renderer with a budget that shows 16 levels and looks at no more than it shows. | `render_test`, `report_test`, `library_bounds_test`, `report_fuzz_test` |
| A report that tells a script author about the host | A report for the author has places in the script and nothing else. What a command raised is kept for the host developer. | `report_test`, `errors_test` |
| A report that carries characters which steer a terminal or a log: in what a script raised, in a value, in the name of a variable or of a function of a stored program | Every text of a report passes `Ampule.Report.plain/1`, which puts a space in the place of a control character, of a separator of lines and of a character that sets the direction of text. A stored program with such a character in a name is refused. | `report_test`, `command_test`, `branches_test`, `stored_program_test` |
| Details of a run that are huge as a copy, or that take long to make: thousands of variables that each hold a tuple nested in itself 60 times | The values are counted before anything is made of them, and have as many parts together as `value_parts` allows. One that does not fit has a mark in its place. The counting that comes to nothing has a limit as well. | `details_test`, `details_fuzz_test` |
| A run that failed, sent to another process with what it held: small in memory, and huge as a copy | A failed run has its report alone. Where the host asked for more with `keep_failed: true`, what it held was counted and written out at the moment it failed, and the run has that binary, never the state. One that held more than `value_parts` keeps nothing. | `failed_test`, `details_fuzz_test` |
| A run that takes its worker with it when it is written out: small while it runs, and tens of megabytes when a snapshot is made of it | The run is counted first, and one that is too large takes no memory. What may be written needs 16 to 24 MB, which the default limit of a worker has room for. In a smaller worker a run that failed still ends with its own error, which was told before. One that is paused, or that somebody asks for, ends with `:out_of_memory`, and nothing else is hit. | `runner_test`, `runner_fuzz_test` |
| Personal data in what is kept of a run that failed | Nothing is kept unless the host asks for it, with the option or with a callback of its runner. A snapshot of a failed run holds the values of the script and the hidden fields of structs, as the snapshot of any run does, and the host decides where it goes and for how long. The error and its report hold no value but as short text. | `failed_test`, `struct_fuzz_test` |
| Details of a run in a log, with the values of the script in them | `inspect/1` shows how many calls they have, and no value. A host shows them with `Ampule.Run.Details.format/2`, whose text passes `Ampule.Report.plain/1`. The task `mix ampule.details` prints that text and nothing else. | `inspect_test`, `details_test`, `ampule_details_test` |
| `inspect/1` that shows what is hidden or sealed | It shows a function value without what it keeps, a hidden field not at all, and a run as its state alone. | `inspect_test`, `struct_fuzz_test` |

## 5. What was looked at for this version

- **The fuzz tests,** fifteen files, run in every build with fixed seeds and a new one, and a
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
  in `ak`, and [a page of its own](beam-regex-bug.md) has the cause. And a process of the test that stores a run at every stop held several copies of a
  state of the largest size, and was ended at the 64 MB that the test gave it. Design 12.3 has
  both. The tests were mended, and a second run of that size passed.
- **Nine agents reviewed the code against this page,** after all of the above. Each had a copy
  of the repository, one border of section 3 and the task to break a promise of section 2 and
  to show it with a probe. One of them was given the documentation alone and wrote a fuzzer of
  its own. They wrote some 250 probes and reported 63 findings, and each finding was measured
  again before anything was changed.
  - One broke promise 5 and promise 6. A stored program says where the code of the script ends,
    and the code behind that was held to no dialect: a changed program read a hidden field,
    built a struct that the host's check had not seen, and used features that its dialect does
    not have. The code behind the script must be what Ampule compiles for the library now.
  - Three could take much from a host: a script of 42 KB that compiled to 65 MB of code, a
    snapshot that nobody signed and that named its own limits, and a storage of programs that
    kept every new program from starting for two minutes when 60,000 small ones left it.
  - Most of the others were work that no step counted, bounded by the size of a script or of a
    value: in a clause that fails, in a guard, in a set of a regular expression, in a call of
    the library that is refused, in the first look at a row of a map. Or memory that no part
    counted: a large whole number, a text cut out of a larger one, a text made with `<>`.
  - What was changed has a test. What was left is in section 6, items 11 to 18, and the
    numbers of items 1 to 4 are theirs. Design 12.3 and its choices 153 to 171 have the rest.
    After the changes, `mix fuzz` and a run of four times its size passed, once a process of
    one test had been given the memory that its work needs.
- **One agent attacked version 0.1.0,** on 27 December 2026, with the question whether scripts
  alone can end the VM, make it stop, or get out of the sandbox. It had five helpers, each with
  one border, and every probe ran in a VM of its own under a limit on its memory. Nothing got
  out of the sandbox, and nothing made an atom.
  - One broke promises 1 and 3. A term of the BEAM that holds one piece in many places is
    small, and a copy of it is not. A script of 92 KB with one pattern 4,000 times compiled to a
    program of 0.3 MB that was 978 MB as a copy, and the start of a runner copied it: the VM
    held 4.8 GB more for a moment, and a VM with 4 GB ended. A script of 189 bytes waited as a
    run of 7 GB as a copy, where the page of `Ampule.Run` says that a waiting run can be sent.
  - One broke promise 2. `[] -- list` cost no step, so the million steps of a run took 15
    seconds, and about an hour with a longer list.
  - One broke promise 4 by its bytes. The storage of programs did not count the texts of a
    program, and held 2.4 GB where it counted 19 MB.
  - Three more were found while those were mended. Two are of the first kind: a call that waits
    with thousands of nodes still to come, and ranges of large numbers. The third broke
    promise 2: operations that follow each other when a row of calls returns have no node
    between them, and nothing looked at the steps there, so a script of 95 bytes took 980
    million steps for a limit of a million. Item 2 of section 6 was wrong for such a row.
  - The others were smaller: a savepoint that wrote a large context for nothing, a snapshot
    that owed steps without end, names of the context that were read and dropped, a refusal
    that told which atoms the VM has, a counter at its end. In a stored program: a pattern
    that cost no step, names that hash the same, a function of `def` in a dialect without it.
    In reports and diagnostics: characters of a script that steer a terminal. In a dialect
    that allows whole numbers of 65,536 bits: work on such a number at the price of a step.
    And lists of large numbers out of a range, 606 MB after a million steps.
  - The mends were looked at in turn, and three of them had to be mended again. The refusal
    that told about atoms was in every place of a stored run and of a stored program, and not
    in a struct alone. The mend for operations that follow each other had a mistake of its
    own: a run in small calls ended at another place than a run in one call, when a call
    ended on exactly the last step of the run. A fuzz property that was written for the long
    whole numbers found it. And the stricter loader of stored programs refused a program of
    the compiler in which a statement binds its name twice, as `a = a = 1` does: `mix fuzz`
    found that at its full size, and no smaller test had.
  - What was changed has a test, and design 12.3 with its choices 173 to 197 has the rest. What
    was left is items 19 to 24 of section 6. After the mends `mix fuzz` passed: 199
    tests, 172 of them properties, in 21 minutes.
- **A model of another maker reviewed version 0.2.0,** on 28 December 2026, with the questions
  of the attack and a reader for each of five parts of the code. It found no way for the text of
  a script to end the VM, to get out of the sandbox or to use more than its limits. Each of its
  findings was measured again before anything was changed, and design choice 199 has the
  figures.
  - One was against a row of 4.6. The code that a stored program brings for the library was
    held to that of the compiler with `==`, for which the float 0.0 is the whole number 0. Of
    the 1,245 whole numbers behind a script of 30 calls, 34 could be written as floats: four
    of those programs gave another result, 23 ended with an error of a script, and none with
    `:internal`. A function value of 1.0 arguments was read in the same way, from a stored
    program and from a snapshot.
  - One was work that no step counts, in a stored program: any number of names for the
    variables of a function, which a report looks through and sorts.
  - Two were in a dialect that is written by hand. The default of a field of a struct brought
    the atom `:__struct__` into the vocabulary, and a parameter could be a whole number without
    a range.
  - One was a sentence. A function that looks for every match of a pattern can take steps with
    the square of the length of a text, all of them counted, where the README said that no
    search takes longer than its size says.
  - Three were looked at and left. A snapshot that nobody signed can be made to go on at any
    node of its program: promise 9 and the second row of 4.6 say so, and a run of its own
    stands behind the code of the script whenever it is inside a function of the library, so
    no check of the node tells the two apart. A limit for `Ampule.Regex` that counts the texts
    which its process only points at ended a search of 1,000 bytes out of a text of 100 MB.
    And a program can be put into the storage of programs after a sweep took its row out, when
    its process stands still for two sweeps between two lines: it then stays for as long as
    the storage runs, and counts in what the VM says of its area, which is what the storage
    asks before it lets a program in.
  - This was a review by a model and not by a person, so the first lines of this page stand.
- **An agent attacked version 0.2.1,** on 29 December 2026, with the text of scripts alone. It was
  of the same kind as the one that wrote most of the code. It found no way to end the VM, to get
  out of the sandbox or to pass the memory limit.
  - It found that going through bytes that are no characters cost what letters cost, and that
    blanks which `String.split/1` leaves out cost nothing. In a run that holds much, the first
    got 733 ms out of the million steps of the default and the second 362, where a plain loop
    takes some 40. Both are charged for now (design choice 201).
  - The load tests had not seen it, because they made every call in a process that holds little.
    One of them holds 13 sizes of live data now.
  - Text with accents that are characters of their own, Korean text and line ends were left as
    they are, by the decision of the owner of the project: item 1 of section 6.
- **The resources of the VM** were gone through one by one (4.4 above, design 9.6).
- **Every call of the library is measured** with the largest and the most awkward values that the
  limits allow, in a process of 32 MB, against the time that its steps stand for.

## 6. What is left, and known

These are accepted for this version. None of them lets a script out of its limits, and each is
something a reviewer may weigh differently.

1. **A step is not a fixed time.** A step of a script takes about 30 ns on the machine of the
   measurements. A step that a function of the library charges may stand for up to 8 times
   that in the tests. The slowest that were measured: a look with a long key into a map whose
   keys do hash the same, 85 to 190 ns for a step; `String.length/1` and `String.at/2` on a
   megabyte of letters with an accent that is a character of its own, 125 ns, and on Korean
   text 118 ns; a call that counts a range of numbers of 1,024 bits, 0.2 to 0.6 µs for its 2 to
   6 steps (item 23). And a step takes longer in a run that holds much, because the VM goes
   through what a process holds when it collects garbage. How much longer does not grow evenly
   with what is held: at some sizes every collection copies all of it, and a few megabytes are
   enough. With 39,000 short texts alive, one call of `String.length/1` on the accented letters
   took some 240 ms, 18 times the time of as many plain steps, where it takes 5 times alone. With
   30 lists of 65,535 numbers alive, some 30 MB, the pieces of a search with a regular
   expression took some 20 times. A script that is made for this gets some 500 ms out of the
   million steps of the default, where a plain loop takes 30 to 40. Bytes that are no
   characters gave 733 ms, and blanks that `String.split/1` leaves out 362, until both were
   charged for (design choice 201). The memory limit of the process bounds what a run can hold,
   and so this.
2. **One step can be long.** A run pauses between two steps. One call of the library can do the
   work of 562,144 steps with the default limits, which is some tens of milliseconds, and up to
   some 240 in a run that holds much (item 1). A split that leaves out empty pieces is charged
   for them when it is done: a megabyte of blanks costs 1,572,992 steps, and took up to some
   160 ms. One choice of a clause can do the work of 562,144 steps and a last comparison more,
   862,143 steps. A search for a regular expression works in pieces of 16,384 steps, and a
   piece ends between two characters of the text, so it runs over by what one character costs
   with the largest pattern. A host that needs shorter steps lowers `compare_parts`. A run that
   owes steps starts no other operation, also where operations follow each other with no step
   between them, so a call takes a run its steps and one of these further, and not a row of
   them. One call in the life of a run can take two: the one that ends on exactly the last step
   of the run goes on as far as a run in one call comes (design 8.1).
3. **A call that is refused can have worked first.** Some calls find out that their work is too
   much only after a walk of up to 65,536 elements, and are not charged for it. The run ends
   there. Where a reviewer found more work than that before a refusal, 23 to 145 ms, the call
   charges for it now.
4. **Long keys cost honest scripts something** (design 9.9). A map of fewer than 64 entries is
   not charged, which leaves rows of up to 63 keys, under a microsecond each: a pattern with 60
   pinned keys into such a row took 400 ns for a step. Whole numbers of one word cannot hash
   the same, and can share 60 bits of the hash: such a map takes four times the memory, and a
   look three times the time.
5. **A map of the host's own code** with keys from strangers has no protection from Ampule.
6. **The memory limit of a process kills, and is looked at when the process collects garbage.**
   There is no graceful limit on all that a run holds between two waits.
7. **All the matches of `Regex.scan/2`** are held at once, up to the 65,536 elements that one
   call makes.
8. **Parsing takes memory.** The parser of Elixir needed up to 1,920 bytes for each byte of a
   hostile text. Its process may take 16 MB and 1,536 bytes for each byte, which is 400 MB for
   a text of the largest size, for a moment. The process that calls `Ampule.compile/3` pays for
   what was read and for the program: up to 256 MB for a text of one operator a quarter of a
   million times, and a few times the size of the text for a script that is written to be
   read. A host that compiles the texts of strangers lowers `source_bytes`, compiles few of
   them at a time, and does so in a process that may be lost.
9. **Three functions can change the case of a letter otherwise than Elixir** in text that is not
   valid UTF-8 (the page of `Ampule.Library.String`). It is a difference in a result, and no
   way out.
10. **The numbers are those of one machine and of OTP 29 with Elixir 1.20.** Another OTP can hash
   otherwise, parse otherwise and cost otherwise. Tests notice the first two.
11. **`==` tells whether two hidden fields are the same.** Two structs of the host are equal when
   all their fields are, the hidden ones as well, so a script that holds two of them learns
   whether what it cannot see differs. It cannot read the field, and cannot make a struct with
   a value of its choice in it to compare with. Leaving hidden fields out of `==` would call
   two different tickets the same ticket, which is worse for the scripts of a host.
12. **Changed code and a changed run can end with `:internal`.** A stored program that was
   changed, and a snapshot that nobody signed, are checked for their form and not for which
   variables have a value at which place. One that reads a variable without a value ends its
   run with the error `:internal`, which no compiled script can bring about and which a host
   may take for a bug of Ampule. The report is of fixed size, and nothing else was reached
   that way: of 7,317 copies of a stored program with one byte changed, 778 ended so.
13. **What a snapshot counts is what it says, unless it is signed.** A script author cannot
   write one, so this is for a host that shares its store with others. The steps that a run has
   used, the effects that it has asked for, its quotas and the number of its request are in
   the snapshot, and somebody who can write it can write them: six requests under a quota of
   three were shown, and a hidden field of a struct with another owner in it. A snapshot that
   says its steps are at the ceiling makes `Ampule.grant/2` raise, and a runner whose host
   grants steps ends with that. So does one that says an effect without a quota was asked for
   2^60 - 1 times: the run pauses with `{:quota, name}` before its next request, and there is
   nothing to add to. A host that grants at every pause stops at a number of its own. Only the
   limits on sizes are held to those of the host, and the steps that a run owes to what one
   step can cost. A host whose snapshots a script author can write signs them.
14. **Loading takes memory before a limit is looked at.** A snapshot or a stored program is
   decoded as a whole and then checked. A snapshot of 3 MB needed more than 64 MB before it was
   refused. A host bounds the bytes that it hands to `load/3`, or loads in a process with a
   limit.
15. **Reading a text can take ten seconds.** The parser of Elixir takes time with the square of
   the size for some texts, and what bounds it is the time limit of its process: 5 seconds and
   a millisecond for every 50 bytes. A host that compiles the texts of strangers lowers
   `source_bytes`: 80,000 bytes of the slowest text took 1.4 seconds.
16. **A callback of the host that fails takes its request along.** When `handle_effect/2` raises,
   the runner ends with a reason that holds the request, as any GenServer does with the message
   it was working on. The request has passed the door, so it is plain data within
   `value_parts` and `value_bytes`, some megabytes at the most. What a logger makes of it is
   the host's to bound.
17. **A run that waits keeps what its texts were cut from.** A text that leaves a script is
   copied when it keeps much more than itself alive. Inside a run it is not: a waiting run of
   141 parts held 7 MB. Its snapshot has 1,295 bytes, so parking the run gives the memory back,
   and the memory limit of the worker counts it.
18. **Every program that leaves the storage costs the VM a look through all its processes,**
   0.2 ms of processor time for each megabyte that they hold. The storage takes out one in a
   second, so that is what all script authors together can cause, and a host with many
   gigabytes in its processes sets a longer pace or fewer programs.
19. **The storage of programs is one room for all runners, and who comes first has it.** A
   script author who has runs of many programs, or of large ones, fills it: 10,050 scripts of
   five bytes took its 10,000 places in under two seconds. The programs of the others are
   copied meanwhile, into the runner and into the worker, which was 3.5 MB for each waiting
   run of a program of 1 MB. The room comes back as those runs end, a program in a second. A
   host bounds how many runs a stranger may have (section 7).
20. **A struct with an `upgrade:` function tells about one atom.** A struct that was stored
   with a field which it does not have now goes to that function only when the name of the
   field is an atom of the VM. Whoever can change a snapshot, and sees what the function makes
   of it, learns whether a name is an atom. No atom is made, and a struct without such a
   function tells nothing.
21. **A run with lower limits than its dialect takes values up to the limits of the dialect
   from a snapshot** (design 8.6). A run holds what its script writes out, which is within the
   limits of the program. With `value_bytes: 1_000` for one run, a text of 1,001 bytes in a
   snapshot loads.
22. **A stored program is as long as its writer makes it.** Each node and each function of it
   has a bound, and the number of its nodes and the bytes of its binary have none. Loading
   takes time and memory in proportion to them (item 14), and a step of its run takes what a
   step takes. A host bounds the bytes that it hands to `Ampule.Program.load/3`: the largest
   that the compiler made of a script, in what was measured, is 109 times the bytes of its text.
23. **Whole numbers of up to 1,024 bits cost a step.** Work on a number costs by its size only
   above 1,024 bits, which a dialect has to allow. Below that a call that counts a range of
   numbers of 1,024 bits takes 0.2 to 0.6 µs for its 2 to 6 steps, and `div` and `rem` of two
   such numbers about 160 ns for a step. A price there would be paid by honest scripts. Above
   1,024 bits the price of a division is one rule for all, which charges a division by a
   number of 64 bytes or more 10 to 100 times its work.
24. **Characters that are not shown stay in a report.** `Ampule.Report.plain/1` takes out what
   steers a terminal or a log. It leaves the joiners and the spaces of no width, the soft
   hyphen and their like, which some writing needs, so a name in a report can look like
   another name. A report is plain text, and a host that shows it in a page escapes it as any
   text of a stranger. The name of a file that the host gives with `file:` is shown as it
   was given.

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
   Is there a second place where work follows work with no look at the steps between? The
   attack on version 0.1.0 found the first, where a row of calls returns. The mend had a
   mistake at the last step of a run, which a fuzz property found (design choice 195): is
   there another place where a run in small calls and a run in one call part?
3. **`Ampule.Library.*` and `Ampule.Library.Tools`:** each function against the three rules. The
   check of milestone 14 and the review after it were done by agents of the same kind as the
   one that wrote the code, which is the weakest point of this page. That review found
   something at every border it was sent to, so there is more to find.
4. **Design 9.9:** whether the keys that fit into a word really cannot be made to hash the same
   in numbers, on every OTP that is supported, and whether the price is right.
5. **`Ampule.Snapshot` and `Ampule.Verifier`:** what a changed snapshot or program can be made
   to do before it is refused, and after it is accepted. A script author cannot write either
   (section 1), so this is about a host that shares its store. The gravest finding of the review
   was here, and item 12 of section 6 is what is left of it. `Ampule.Stored` goes through the
   bytes of what is stored before the VM reads them, with a walk that was written for it: is
   there a form that the VM reads and the walk does not know, or reads otherwise?
6. **`Ampule.Pattern.Parser` and `Ampule.Pattern.Matcher`:** the bound on the work of a search,
   and the one place where the engine of the BEAM is asked about a character.
7. **`Ampule.Syntax`:** the limits of the process that parses, and what the parser of a later
   Elixir does with a text that this one refuses.
8. **`Ampule.Runner.Worker` and `Ampule.Runner.Server`:** that a run never leaves the worker
   with a value in the reason of an exit, and that the door is used in the process that has the
   value.
9. **What a copy takes.** A term that holds one piece in many places is small in memory and
   large when it is sent, and no limit of a run counts memory that way. The tests hold a
   program and a run that waits to it. Is there anything else that a host is handed, or that
   Ampule sends, which a script can make small and wide: a request, an error, a report?

What would help most is a fuzzer that was not written by the authors: the generators of the
tests write what their authors thought of. The reviewer that wrote one, from the documentation
alone, reported six findings that the fuzz tests of the repository had not brought up.
