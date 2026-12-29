# Writing a dialect

A dialect is the language of one application: the base language of Ampule, and what the
application adds to it. This page builds two, a flow for documents of a print shop and the routes
of a phone system, and goes through each kind of declaration on the way. `Ampule.Dialect` is the
reference for all of them.

The people in this story have different parts. You write the dialect and the application around
it, and Ampule trusts your code. Script authors write scripts in the dialect, and nothing they
write is trusted.

## The module

A dialect is a module that says `use Ampule.Dialect` and declares its parts.

```elixir
defmodule MyPrint.Document do
  @enforce_keys [:id]
  defstruct [:id]
end

defmodule MyPrint.Report do
  defstruct errors: 0, fixups: []
end

defmodule MyPrint.Flow do
  use Ampule.Dialect, limits: [run_steps: 100_000]

  @doc "A document of a customer. A script holds it, and cannot look into it."
  expose MyPrint.Document, fields: []

  @doc "What the preflight tool found in a document."
  expose MyPrint.Report

  context document: MyPrint.Document.t(), customer: text(max: 200)

  @doc "The name of the file of a document in a paper size."
  defcommand file_name(title :: text(max: 100), size :: :a4 | :a5) :: text do
    "#{title}-#{size}.pdf"
  end

  @doc "Checks a document against a profile with the preflight tool."
  defeffect preflight(doc :: MyPrint.Document.t(), profile :: text(max: 40) \\ "PDF/X-4") ::
              MyPrint.Report.t()

  @doc "Applies fixes to a document, and gives the document that came out."
  defeffect fix(doc :: MyPrint.Document.t(), fixups :: [text(max: 100)]) :: MyPrint.Document.t()

  @doc "Asks a group of people to review a document. That can take days."
  defeffect review(doc :: MyPrint.Document.t(), group :: text(max: 64)) ::
              {:approved, text} | {:rejected, text},
            savepoint: true

  @doc "Puts a document into a queue of the press."
  defeffect route(doc :: MyPrint.Document.t(), queue :: text(max: 64)) :: :ok

  @doc "Sends a message to somebody."
  defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 10
end
```

A script of this dialect is the process that a document goes through:

<!-- script: dialect: MyPrint.Flow, compile: true -->
```elixir
report = preflight(@document)

doc =
  if report.errors > 0 do
    fix(@document, report.fixups)
  else
    @document
  end

case review(doc, "prepress") do
  {:approved, by} ->
    route(doc, "press-queue")
    "approved by #{by}"

  {:rejected, reason} ->
    notify(@customer, "Rejected: #{reason}")
    "rejected"
end
```

## Commands and effects

Both are called like a function in a script. They differ in who does the work, and when.

**A command** is a function of your module. It runs inside the interpreter, between two steps of
the script, and gives its result at once. So it is quick, it does not wait, and it changes
nothing outside. `file_name` above is one, and it is an ordinary function as well:

```elixir
MyPrint.Flow.file_name("flyer", :a5)
```

<!-- result -->
```text
"flyer-a5.pdf"
```

**An effect** has no code in the dialect. When a script calls one, the run stops and your
application is handed a request. It does the work in whatever way it likes, with a tool, a queue
or a person, and answers a millisecond or a month later. Everything that waits, costs money,
reaches people or changes something is an effect.

That split is what makes one dialect usable in three places. In production the effects are
performed. In a test they are answered with fixed values. In a notebook a person clicks the
answers.

```elixir
source = ~S"""
report = preflight(@document)

doc =
  if report.errors > 0 do
    fix(@document, report.fixups)
  else
    @document
  end

case review(doc, "prepress") do
  {:approved, by} ->
    route(doc, "press-queue")
    "approved by #{by}"

  {:rejected, reason} ->
    notify(@customer, "Rejected: #{reason}")
    "rejected"
end
"""

{:ok, program} = Ampule.compile(source, MyPrint.Flow, file: "flow.amp")
context = %{document: %MyPrint.Document{id: 7}, customer: "ada@example.com"}

answers = fn
  %Ampule.Request{effect: :preflight, args: [_doc, "PDF/X-4"]} ->
    {:reply, %MyPrint.Report{errors: 1, fixups: ["embed the fonts"]}}

  %Ampule.Request{effect: :fix} ->
    {:reply, %MyPrint.Document{id: 8}}

  %Ampule.Request{effect: :review, args: [%MyPrint.Document{id: 8}, "prepress"]} ->
    {:reply, {:approved, "bob"}}

  %Ampule.Request{effect: :route} ->
    {:reply, :ok}
end

{:done, result, _run} = program |> Ampule.run(context: context) |> Ampule.drive(answers)
result
```

<!-- result -->
```text
"approved by bob"
```

`Ampule.drive/3` answers each request of a run with a function. It is how a test runs a script
of a dialect to its end. Its third argument is a list of options, of which there is one,
`steps:`, for the most steps that each answer may take.
[Hosting runs](hosting-runs.md) is about doing the same in production.

What a declaration can say besides its signature:

| Option | On | Says |
|---|---|---|
| `cost: 50` | a command | a call costs that many steps more, for a command that does heavy work |
| `savepoint: true` | an effect | a run should be stored before this is asked for. A runner then hands the run to your code first, and a host without a runner sees the mark on the request. See [Hosting runs](hosting-runs.md). |
| `quota: 10` | an effect | one run can ask for it that often |
| a default, `\\ "PDF/X-4"` | the last parameters of an effect | what the request holds when the script leaves the argument out |

## Types

The parameters and the result of a command, the parameters and the answer of an effect, and the
values of the context have types. Ampule checks every value against its type on its way into your
code and on its way out, so your code is handed what the signature says, and a script is handed
what the dialect promised.

| Type | Accepts |
|---|---|
| `any` | any value that a script can hold, except a function |
| `lo..hi` | a whole number in that range |
| `integer` | any whole number. For results and the context, and not for parameters. |
| `float` | a float |
| `boolean`, `nil`, `:name` | these atoms |
| `atom` | any atom: one of the vocabulary, or one that the script made up |
| `text`, `text(max: n)` | a text, of `n` bytes at the most |
| `[type]` | a list of values of that type |
| `[name: type, ...]` | options: a keyword list with these keys and no others, each of which can be left out |
| `{type, type}` | a tuple |
| `map`, `%{name: type}` | any map, or a map that has these keys at the least |
| `Module.t()` | a struct that the dialect exposes |
| `a \| b` | a value that either type accepts |

The values of the context have types as well. A run that is started with a value of the wrong
type ends at once, with the reason `:bad_context`, and a context with a key too few or too many
raises `ArgumentError`.

A script that calls a command with something else is told so, at the place of the call:

```elixir
{:ok, wrong} = Ampule.compile(~S|file_name("flyer", :a3)|, MyPrint.Flow, file: "flow.amp")
{:error, error, _run} = Ampule.run(wrong, context: context)
Ampule.Report.format(error.report)
```

<!-- output -->
```text
** (script error) file_name/2: size must be :a4 or :a5, but this is :a3
    flow.amp:1:1: in the main flow
```

**A parameter that is a whole number gives its range.** `integer` without a range is refused
when the dialect is compiled. A number from a script that reaches your code as a size or a count
is the easiest way to make that code take memory without bound, and a range is the one check
that cannot be forgotten this way.

**A failure that a script should handle is a value.** A script cannot catch an error. A command
or an effect that can fail in a way that the script is to react to says so in its type, as
`review` does with `{:approved, text} | {:rejected, text}`, and the script uses `case`. A command
that raises ends the run, with an error that tells the script author no more than that:

```elixir
defmodule MyPrint.Broken do
  use Ampule.Dialect

  @doc "The number of pages of a document."
  defcommand pages(name :: text(max: 100)) :: integer do
    raise "no such document: #{name}"
  end
end

{:ok, program} = Ampule.compile(~S|pages("flyer") + 1|, MyPrint.Broken, file: "flow.amp")
{:error, error, _run} = Ampule.run(program)
Ampule.Report.format(error.report)
```

<!-- output -->
```text
** (script error) the command failed inside the host application
    flow.amp:1:1: in the main flow
```

What the command raised is kept for you, in `error.report.host`, and is not shown to the author
of the script. [Debugging scripts](debugging-scripts.md) has more about the two readers of a
report.

## Structs

`expose` shares a struct of your application with scripts. A script reads its fields and matches
on it, and your code is handed real structs of its own modules.

| Declaration | A script can |
|---|---|
| `expose MyPrint.Report` | read every field, and match on it |
| `expose MyPrint.Report, fields: [:errors]` | read that field only |
| `expose MyApp.URI, build: true, check: &MyApp.URI.validate/1` | also build and change one, and your function decides whether the result is valid |
| `expose MyApp.URI, text: &MyApp.URI.to_string/1` | also write one into a text with `#{}` |
| `expose MyPrint.Document, fields: []` | hold it, compare it and hand it back, and nothing else |

The last form is a **handle**. It is how a script refers to something that lives in your
application: a document, a call, a row of a database. The script above passes `@document` around
without ever seeing what is in it:

```elixir
{:ok, peek} = Ampule.compile("@document.id", MyPrint.Flow, file: "flow.amp")
{:error, error, _run} = Ampule.run(peek, context: context)
error.message
```

<!-- result -->
```text
"a script cannot look into a MyPrint.Document"
```

In a script a struct is not a map. `Map.put/3` does not take one, a pattern for a map does not
match one, and `:__struct__` is not a key that a script can write. So a struct that reaches your
code always has the shape of its `defstruct`, and where the dialect names a `check:`, it has
passed that function.

This dialect lets its scripts build an address. The fields, their defaults and the keys that must
be given are read from the `defstruct`, so nothing is written twice:

```elixir
defmodule MyApp.URI do
  @enforce_keys [:host]
  defstruct user: nil, host: nil, port: 5060

  def validate(%__MODULE__{user: user, host: host, port: port}) do
    cond do
      not (is_nil(user) or is_binary(user)) -> {:error, "user is a text or nil"}
      not is_binary(host) -> {:error, "host is a text"}
      port not in 1..65_535 -> {:error, "port is from 1 to 65535"}
      true -> :ok
    end
  end

  def to_string(uri), do: "sip:#{uri.user}@#{uri.host}:#{uri.port}"
end

defmodule MyApp.Phones do
  use Ampule.Dialect

  @doc "The address of a phone."
  expose MyApp.URI, build: true, check: &MyApp.URI.validate/1, text: &MyApp.URI.to_string/1

  context caller: MyApp.URI.t()

  @doc "Rings a phone, and says how that ended."
  defeffect ring(phone :: MyApp.URI.t()) :: :answered | :busy
end
```

```elixir
phones = ~S"""
desk = %MyApp.URI{user: "desk", host: @caller.host}

case ring(desk) do
  :answered -> "answered at #{desk}"
  :busy -> ring(%{desk | user: "voicemail"})
end
"""

{:ok, ringing} = Ampule.compile(phones, MyApp.Phones, file: "phones.amp")

{:waiting, request, _run} =
  Ampule.run(ringing, context: %{caller: %MyApp.URI{user: "ada", host: "example.com"}})

[address] = request.args
{address.__struct__, MyApp.URI.to_string(address)}
```

<!-- result -->
```text
{MyApp.URI, "sip:desk@example.com:5060"}
```

The host was handed a struct of its own module, and `validate/1` has accepted it. A script that
builds one which it does not accept is told why:

```elixir
{:ok, wrong} =
  Ampule.compile("ring(%{@caller | port: 0})", MyApp.Phones, file: "phones.amp")

{:error, error, _run} =
  Ampule.run(wrong, context: %{caller: %MyApp.URI{user: "ada", host: "example.com"}})

error.message
```

<!-- result -->
```text
"this is not a valid MyApp.URI: port is from 1 to 65535"
```

## Atoms and the vocabulary

A script author writes atoms wherever Elixir has them, and no name of a script ever becomes an
atom of the VM, whose table of atoms is never cleaned up. The atoms that your code uses are the
**vocabulary** of the dialect. Ampule collects them from the types of the signatures and the
fields of the structs, and `vocabulary [:published, :returned]` adds what appears in neither.

A name of the vocabulary is the Elixir atom when it reaches your code. Any other name is an
`Ampule.Symbol`:

```elixir
{:ok, program} = Ampule.compile("[:a4, :letter]", MyPrint.Flow)
{:done, value, _run} = Ampule.run(program, context: context)
value
```

<!-- result -->
```text
[:a4, %Ampule.Symbol{name: "letter"}]
```

`vocabulary` stands in the module like the other declarations. This command takes any atom, and
its code compares with two names that no signature shows:

```elixir
defmodule MyPrint.Shelf do
  use Ampule.Dialect

  vocabulary [:published, :returned]

  @doc "Whether a document in this state can be printed again."
  defcommand reprint?(state :: atom) :: boolean do
    state in [:published, :returned]
  end
end

Ampule.eval("{reprint?(:published), reprint?(:lost)}", dialect: MyPrint.Shelf)
```

<!-- result -->
```text
{:ok, {true, false}}
```

Without the declaration, `:published` of a script would reach the command as an `Ampule.Symbol`,
and the comparison would be false.

A script cannot tell the two apart. With `use Ampule.Dialect, atoms: :declared` a script can
write the atoms of the vocabulary only, and a name outside of it is a compile error with a
suggestion.

## Entries

A script of `MyPrint.Flow` is one flow from its first line to its last. A dialect that declares
an entry has scripts that are made of blocks instead, and your application says at which block a
run starts.

```elixir
defmodule MyPBX.Routes do
  use Ampule.Dialect

  entry route(name :: text)

  @doc "The caller hung up."
  defevent hangup(cause :: :caller_left | :network)

  @doc "Rings a phone, and says how that ended."
  defeffect ring(phone :: text(max: 32), opts :: [timeout: 1..120] \\ []) ::
              :answered | :busy | :no_answer

  @doc "Writes a line to the log of the call."
  defeffect log(line :: text(max: 200)) :: :ok, quota: 100
end

source = ~S"""
route "sales" do
  case ring "desk", timeout: 20 do
    :answered -> "answered"
    _ -> overflow()
  end
end

route "support" do
  ring "helpdesk"
end

def overflow do
  ring "reception"
end

on :hangup, cause do
  log "the caller is gone: #{cause}"
  "gone"
end
"""

{:ok, program} = Ampule.compile(source, MyPBX.Routes, file: "routes.amp")
Ampule.Program.entries(program)
```

<!-- result -->
```text
[route: "sales", route: "support"]
```

A call can be written without brackets, as `ring "desk", timeout: 20` is, which suits a language
of rules. Blocks cannot call each other. What two of them share goes into a function.

```elixir
{:waiting, request, run} = Ampule.run(program, entry: {:route, "sales"})
{request.effect, request.args}
```

<!-- result -->
```text
{:ring, ["desk", [timeout: 20]]}
```

## Events

`defevent` declares something that your application can tell a run while it waits. A script
reacts with a handler, `on :hangup, cause do ... end`. The handler takes the run over: the wait is
dropped, the rest of the block never runs, and what the handler does is what the run does from
there on.

```elixir
{:waiting, request, run} = Ampule.signal(run, :hangup, :caller_left)
{request.effect, request.args}
```

<!-- result -->
```text
{:log, ["the caller is gone: caller_left"]}
```

```elixir
{:done, value, _run} = Ampule.resume(run, :ok)
value
```

<!-- result -->
```text
"gone"
```

An event is taken only while a run waits, so no two pieces of a script ever run at the same
time, and a script author never thinks about that. A script without a handler for an event ends
with `nil` when the event comes.

## Features, library and limits

The options of `use Ampule.Dialect` choose how much of the base language a dialect has.

<!-- not run -->
```elixir
use Ampule.Dialect                                   # the default set
use Ampule.Dialect, enable: [:regex]                 # the default set and regular expressions
use Ampule.Dialect, features: [:if, :case, :pipe]    # exactly these
use Ampule.Dialect, library: [String, Map]           # these modules of the library only
use Ampule.Dialect, limits: [run_steps: 10_000]      # the limits of its runs
```

A dialect without `:fn`, `:def` and `:import` has no way to repeat anything, so every script in
it ends. That is worth having for a language of routing rules. The features and what each one
switches on are listed in `Ampule.Dialect`, the limits in `Ampule.Limits`, and
[Limits and safety](limits-and-safety.md) says what they are for.

## The reference for script authors

Your script authors need documentation of the dialect, and the declarations already hold it.
`Ampule.Dialect.reference/1` gives it as Markdown, and the same text is part of the
documentation of the module:

```elixir
Ampule.Dialect.reference(MyPBX.Routes)
```

<!-- output -->
```text
## Blocks

A script is made of blocks, and the host application starts a run at one of them. Functions and handlers stand beside the blocks.

### `route name do ... end`

`name` is a text, written out. A script can have many of these blocks, each with another `name`.

## Effects

A script calls an effect like a function. The script then waits until the host application has done it, and the call gives what the host answers.

### `ring(phone :: text(max: 32), opts :: [timeout: 1..120] \\ []) :: :answered | :busy | :no_answer`

Rings a phone, and says how that ended.

### `log(line :: text(max: 200)) :: :ok`

Writes a line to the log of the call.

One run of a script can ask for it 100 times.

## Events

An event is something that happens while a script waits for an effect. A handler at the top level of a script says what the script does then. The wait is given up and what the script was doing is not finished: the handler takes its place, and it does not see the variables of what it replaced. A script without a handler for an event ends when the event arrives.

### `on :hangup, cause do ... end`

The caller hung up.

`cause` is :caller_left or :network.

## Language

Values, variables, patterns, guards, ranges, the operators, the commands, the effects and the context are always there.

Functions of the language: `abs`, `byte_size`, `div`, `elem`, `hd`, `is_atom`, `is_binary`, `is_boolean`, `is_float`, `is_function`, `is_integer`, `is_list`, `is_map`, `is_map_key`, `is_nil`, `is_number`, `is_struct`, `is_tuple`, `length`, `map_size`, `rem`, `tl`, `tuple_size`.

Switched on: `if`, `unless`, `cond`, `case`, `with`, `|>`, `fn`, `&`, `def` and `defp`, script modules, `raise`.

Switched off: `~r`, `=~` and the module `Regex`, `<<>>`.

The host application knows the atoms `:answered`, `:busy`, `:caller_left`, `:hangup`, `:network`, `:no_answer`, `:timeout`. A script can make up others of its own.

## Library

A script calls the functions of the library by the names that they have in Elixir. `Ampule.Library` describes each of them.

Without a module: `ceil`, `floor`, `inspect`, `max`, `min`, `put_elem`, `round`, `then`, `to_string`, `trunc`.

Modules: `String`, `Integer`, `Float`, `List`, `Tuple`, `Map`, `Keyword`, `Enum`.

## Limits

| Limit | At most |
|---|---|
| The text of a script | 262144 bytes |
| The steps of a run | 1000000 |
| Calls inside calls | 10000 deep |
| A text | 1048576 bytes |
| A whole number | 1024 bits |
| The parts that one comparison looks at | 300000 |
| The parts of a value that goes to the host or comes from it | 100000 |
| The elements that one function of the library makes or copies | 65536 |
| The work of one function of the library | 562144 steps |
```

## The formatter

The declarations read best without brackets. Add Ampule to the `import_deps` of your
`.formatter.exs`, and `mix format` leaves them that way:

<!-- not run -->
```elixir
[
  import_deps: [:ampule],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
]
```

## What stays your part

Ampule checks what your code is handed and what it gives back. It cannot see what your code does
with a value. The section "What stays the part of the host" of `Ampule.Dialect` lists the points
that no library can take over. The three that matter most:

- Every argument of a command and of an effect was chosen by the author of a script. Putting one
  into an SQL statement, a shell command, a file path or a URL needs the same care as any input
  from outside.
- An effect can be asked for twice, when a run starts again from a stored state. Use the number
  of the request, `request.id`, to notice.
- An effect that costs money or reaches people has a quota.
