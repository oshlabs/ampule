# Ampule: plan

This plan builds the library described in [design.md](design.md), in milestones that each end with something that runs and is tested. A milestone that is finished is marked as done.

## Decided before the first milestone

- The 24 choices in section 13 of the design are accepted as written.
- The licence is Apache-2.0.
- The build is one command, `mix ci`. A GitHub Actions workflow runs the same command. It is started by hand until Actions can run for the repository.

## Rules for every milestone

- One branch and one pull request for each milestone.
- `mix ci` passes before anything is pushed.
- Tests come with the code: unit tests, doctests, and a property test wherever a rule can be stated.
- Everything public gets its doc, spec and doctest when it is added.
- Every new operation goes into the fuzz generators. No change may make a fuzz test fail.
- The library is written fresh. The trial is a source of answers and of test cases, not of code.
- A decision that changes is changed in the design document in the same pull request.

## Milestones

1. **Ground work** (done)
   - Builds: `mix ci` (format, no warnings, Credo, tests, Dialyzer, ExDoc) and the workflow that runs it, the licence, `mix fuzz` and `mix bench` with the layout for fuzz tests and benchmarks.
   - Done when: the build is green on the skeleton.
2. **Core machine** (done)
   - Builds: parsing with names as data; compiler and machine for numbers, text, variables, `if`, `case`, `def`, `fn` and tail calls; steps, pausing and continuing; errors with places from the first day, and `Ampule.where`.
   - Done when: a paused loop continues exactly, one call gives the same as many small calls, and the fuzz tests for the interpreter, the compiler and the error reports pass.
   - Open: the choices made while building it are listed at the end of design section 13 and have not been reviewed.
3. **Values and the door** (done)
   - Builds: lists, tuples, maps, patterns, atoms in two forms, sealed values, the door, the counted walk.
   - Done when: the door agrees with a separately written checker on random terms, and no test adds an atom to the VM.
   - Open: the choices made while building it are listed at the end of design section 13 and have not been reviewed.
4. **Dialects** (done)
   - Builds: `use Ampule.Dialect`, `defcommand` with types, `context`, `vocabulary`, features, the generated reference, `Ampule.eval`.
   - Done when: wrong arguments are refused before a command runs, and a command that raises gives a report with the part for the host developer.
   - Open: the choices made while building it are listed at the end of design section 13 and have not been reviewed. A dialect can already name the features `:import` and `:regex`, whose constructs come with milestones 10 and 11. The option `library:` came with milestone 7.
5. **Effects and snapshots** (done)
   - Builds: `defeffect`, requests, `resume`, `drive`, quotas, the budget for the life of a run, `grant`, `dump` and `load` with the full check and the signature, stored programs.
   - Done when: the document flow, with a map in place of the document, parks at a review, is stored, and finishes in a second Erlang VM that is started separately; damaged snapshots are refused without an exception.
   - Open: the choices made while building it are listed at the end of design section 13 and have not been reviewed. A stored program cannot be signed (choice 38). Writing a run of the largest size out and reading it back takes up to 32 MB in the process that does it (design 8.6), which the runner of milestone 12 has to count in.
6. **The rest of the language** (done)
   - Builds: guards, `cond`, `with`, functions with several clauses, `&`, ranges, `raise`, the other small parts of Elixir in choice 1 of design 13, and the bit syntax as a feature that is off by default.
   - Done when: a long loop runs through every branching construct in constant memory.
   - Open: the choices made while building it are listed at the end of design section 13 and have not been reviewed. The one to look at first is choice 49: what one step can cost now has a limit, and a choice of a clause that goes over it ends the run instead of pausing. `is_struct` waits for milestone 8. `&Module.name/1` came with milestone 7. A signature has no type for a range yet.
7. **The library** (done)
   - Builds: the functions of design 5.10. Those that take a function are written in the script language; the others are priced and size-checked.
   - Done when: each agrees with the Elixir function of the same name on random ordinary values, and no call exceeds its time limit.
   - Open: the choices made while building it are choices 58 to 72 at the end of design section 13 and have not been reviewed. The ones to look at first: one call of the library does the work of one step at most and makes 65,536 elements at most (60), so a map of more than about 35,000 entries cannot be listed in one call; the library puts in order what `<` puts in order (62), so `Enum.sort_by/2` with a key that is `true` or `false` is a script error; a map hands out atoms in the order of their names (61). One call can need 28 MB of memory for a moment, so a process of a run should have 64 MB (72), which the runner of milestone 12 has to count in. `Regex` comes with milestone 11.
8. **Structs** (done)
   - Builds: `expose`, with reading, matching, building, the host's check, handles, and `upgrade:` for stored structs.
   - Done when: the fuzz test for atoms and structs passes: the host is never handed a broken value.
   - Open: the choices made while building it are choices 73 to 84 at the end of design section 13 and have not been reviewed. The ones to look at first: inside a struct that the host hands over, an atom that the vocabulary does not have is now refused (choice 76); the door names the struct that it refuses, so its reason `:struct` became `{:struct, name}` (choice 77); a script names a struct by the full name of its module, and a shorter name with `as:` is left for later (choice 74). The structs of the tests are modules without a prefix, `SIP.URI`, `PBX.Call`, `Parcel` and `Ticket`, in `test/support`.
9. **Events and entries** (done)
   - Builds: `defevent`, handlers that take over, `signal`, `entry` blocks.
   - Done when: the dialplan of design section 4 runs as a test.
   - Open: the choices made while building it are choices 85 to 99 at the end of design section 13 and have not been reviewed. The ones to look at first: a handler takes the value of its event in a variable, and a pattern in its place is a compile error (86); a program of blocks has no block that is started when none is named, so `run/2` without `entry:` raises for it (93); of the flow that a handler replaces, a run keeps the place of the wait and 5 calls for its reports and nothing else (91). The dialect of the test of section 4 has one line more than section 4.1, an `expose` for the struct that the `SIP.URI` of the tests keeps its parameters in. An `import` line in a script of blocks is refused as a statement outside of a block until milestone 10. Holding an event while a run computes is a job of the runner of milestone 12, and the fuzz test for events gets its script modules with milestone 10.
10. **Script modules** (done)
    - Builds: the loader, `import`, calls by module name, programs pinned to their modules.
    - Done when: an edited module gives a new program while a waiting run finishes on the old one, and the fuzz test for events and script modules passes.
    - Open: the choices made while building it are choices 100 to 108 at the end of design section 13 and have not been reviewed. The ones to look at first: the loader can name the file of a module, which the designed loader could not (100); a module can define functions in a dialect that has `:def` switched off (101); 16 modules is a fixed number and not a limit that a dialect sets (107). The stored form of a program has changed, so a program that an earlier milestone stored is refused as no program. The check of a stored program now refuses one that calls a block, a handler or the main flow (106). A place in a report and a diagnostic have the module as well, so code that compares a place with a map has one key more. Of seven planted mistakes the fuzz tests found six, and the unit tests the seventh. A long run of the fuzz tests found one mistake that was not planted, a module with clauses where its functions stand, which made `Ampule.compile/3` raise. `mix fuzz` takes about 13 minutes now.
11. **Regular expressions** (done)
    - Builds: the matcher that never goes back, `~r`, the `Regex` functions with size checks, the guarded form for commands.
    - Done when: it agrees with the BEAM's engine on random patterns, and a long match can be paused and stored.
    - Open: the choices made while building it are choices 109 to 122 at the end of design section 13 and have not been reviewed. The ones to look at first: Elixir's modifier `s` also changes where a line ends, and the matcher follows it (111); a count with a highest number can stand around something that can match nothing, which choice P22 refused (110); a regular expression cannot leave its script, not even to a command (114); what one call of `Regex` gives has a size, and one call finds 65,536 matches at the most (118); `Regex` needs the feature and its place in `library:` (116). `String.split/2,3`, `String.replace/3` and the new `String.match?/2` take a regular expression, and a plain `String.split/2` costs 23 steps where it cost a few. A short pattern costs 3 to 4 times what it costs in Elixir. A search through a long text for a pattern that can start anywhere is about 150 times slower than the BEAM's engine, 600 µs for 2 KB; skipping to where a match can start is in design 14. A paused run counts a text once for every variable and call that holds it, so a search through more than about 400 KB cannot be stored while it goes on; storing a text once is in design 14 as well. `Ampule.Regex`, the guard for commands, stops a search after 100 ms unless it is told otherwise. `Ampule.eval/2` has the option `enable:`. Of nine planted mistakes the fuzz tests found eight, one of them only at a larger size, and a test with fixed patterns the ninth. The fuzz tests found one mistake that was not planted: Erlang's `:re.run/3` fails when its engine gives up at a later match of a search for all of them, which the guard for commands now reports as a limit. A long run of the fuzz tests also found a mistake of milestone 7: `String.duplicate/2` of an empty text with a count of 2 to the power of 64 or more ended a run with the error `:internal`, and is a script error now, as it is an error in Elixir. `mix fuzz` still takes about 13 minutes.
12. **The runner** (done)
    - Builds: `Ampule.Runner` with a worker under a memory limit, the watchdog, the queue of events, savepoints, shared programs and telemetry; compiling in a process of its own.
    - Done when: memory bombs end as failed runs under a limit of the operating system, and the cost of 10,000 active runs is measured.
    - Open: the choices made while building it are choices 123 to 131 at the end of design section 13 and have not been reviewed. The ones to look at first: the storage in which runners share their programs is bounded, 256 MB unless `config :ampule, shared_bytes:` says otherwise, and a program without room is copied, because the fuzz test filled the area that the VM has for shared terms, and a VM whose area is full ends (130); a program has a public `id` next to its hash (124); no callback tells the host that a request was given up for an event (128); a savepoint is handed over even when an event then takes its wait (127); a worker that any process kills is reported as `:out_of_memory` (126). Ampule is an OTP application with one process now, and depends on `:telemetry`. `Ampule.compile/3` parses in a process of its own, and a hostile text of the largest size can make that process take up to 400 MB for a moment before it is refused. A run that waits costs 9 KB in two processes, and 20 KB when it has just come to its wait. A run in a runner takes 8 µs more than the same run with the functions. The events that a runner holds are lost when its run is parked from outside; keeping them is in design 14. Of fifteen planted mistakes the tests found thirteen as they stood, and tests were added for an answer and an event that do not go through the door. `mix fuzz` takes about 14 minutes now.
13. **Guides and demo** (done)
    - Builds: the guides of design 12.1 and the two Livebook notebooks of design 12.2, run by a test.
    - Done when: a newcomer gets from the README to a running dialect with the documentation alone.
    - Open: the choices made while building it are choices 132 to 137 at the end of design section 13 and have not been reviewed. The ones to look at first: the notebooks are tested without Livebook, with Kino as a dependency of the tests, and have never been opened in Livebook, so how they look and whether their first cell installs is not known (134); the newcomer was an agent that was given the README and the guides alone, which got to a running dialect and whose two mistakes and eleven gaps were mended, and no person has tried it (137); every example of the guides and of the README is run and compared in every build, each page in a VM of its own (132, 133); the flow of the demo can be parked and can be killed (136). The guides say what the library does today, and nobody else has read them. Of nine mistakes that were planted in the notebooks and the pages, the tests found eight, and the ninth changes nothing that a reader sees. `mix fuzz` was not run for this milestone, because no code of the library changed.
14. **Hardening and first release** (built, and not done: the review is open)
    - Builds: the written threat model, generators that make well-typed scripts, long fuzz runs, a check of every library function against rules 1, 5 and 6 of design 9.8, a review by somebody outside.
    - Done when: that review has no open finding. Then version 0.1.0.
    - Open: the review by somebody outside has not been done, so this milestone is not done and there is no version 0.1.0. Both are for the owner of the project, and `docs/threat-model.md` ends with what a reviewer should look at first. The choices made while building it are choices 138 to 152 at the end of design section 13 and have not been reviewed. The ones to look at first: a key of more than 8 bytes costs a step for every 16 entries of a map of 64 entries or more, and a change twice that, because such keys can be made to hash the same, and that costs honest scripts something (138, with the other ways in design 9.9); a list of texts to look for has 1,024 bytes at the most (141); `inspect/1` shows 16 levels (142); the functions that change the case can differ from Elixir behind 64 bytes that are no characters (143); a look that finds nothing costs what one that finds costs (149). The check of the library was done by three agents and by no person. It had sixteen findings, all mended, among them keys that hash the same and a list of texts to look for that ended a VM of 8 GB. Reading the 216 lines that no test reached found one more hole, a look in a guard that cost nothing. `mix fuzz` passes in 14 minutes. A run of four times that size failed two tests, neither through the library: the engine of the BEAM is wrong about `(?:a|^a){0}k`, where the matcher is right, and a process of the test ran out of the memory that the test gave it. A second run of that size passed, 179 tests in 56 minutes. The mistake of the BEAM's engine has not been reported to its authors. Two tests of milestone 13 could fail for the order or the timing of a run, and were mended.

## After the first release

The list in section 14 of the design: handlers on the side, a handler for errors, structs defined by scripts, the LiveView playground and the rest.
