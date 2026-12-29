defmodule Ampule do
  @moduledoc ~S"""
  Runs scripts written by people an application does not trust.

  An application defines a small language for its own domain, called a dialect, on top of a
  base language that looks like Elixir. A script in that dialect can use only what the
  dialect offers, gets exact limits on processor time and memory, and can be stopped
  wherever it waits, stored, and continued later.

  > #### Under construction {: .warning}
  >
  > The [design](design.md) describes the whole library, and the [plan](plan.md) says how
  > far the work is. What exists is the base language, dialects, effects and stored
  > runs: a script of numbers, text, atoms, lists, tuples, maps, ranges, variables,
  > patterns and guards, with `if`, `cond`, `case`, `with`, `def`, `fn` and `&`, can be
  > compiled and run, paused after any number of steps and continued, and every error
  > says where in the script it happened. An application can declare the commands, the
  > effects and the context of its own dialect, and a run that waits for the host can
  > be stored and finished later, in another VM. A script has a library under the names
  > of Elixir, `String`, `Enum`, `Map` and others, which `Ampule.Library` describes.
  > A dialect can share structs of the host with its scripts, say that its scripts are
  > made of blocks, and declare events that the host tells a waiting run. A script can be
  > built from script modules, which the host keeps under their names: see `compile/3`.

  ## Compiling and running

  A script is compiled once, for a dialect, and the program can then be run any number
  of times. `%Ampule.Dialect{}` is the bare language.

      iex> source = ~S\"""
      ...> def total(n, sum) do
      ...>   if n == 0, do: sum, else: total(n - 1, sum + n)
      ...> end
      ...>
      ...> "the sum is #{total(100, 0)}"
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      iex> {:done, "the sum is 5050", run} = Ampule.run(program)
      iex> run.steps
      1213

  ## Steps

  The interpreter counts its steps, so the processor time of a script is bounded
  exactly, and the same script uses the same number of steps every time. A call that is
  given a number of steps hands the run back when they are used up, with nothing lost:

      iex> source = ~S\"""
      ...> def forever(n), do: forever(n + 1)
      ...> forever(0)
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 1_000)
      iex> {:paused, :slice, run} = Ampule.continue(run, steps: 1_000)
      iex> run.steps
      2000

  Besides the steps of one call there is a budget for the whole life of a run, the limit
  `:run_steps` of `Ampule.Limits`. A run that has used it up pauses as well, and the host
  decides whether to add steps with `grant/2` or to give the run up:

      iex> {:ok, program} = Ampule.compile("def forever(n), do: forever(n + 1)\nforever(0)", %Ampule.Dialect{})
      iex> {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 5_000])
      iex> {:paused, :budget, run} = run |> Ampule.grant(steps: 5_000) |> Ampule.continue()
      iex> run.steps
      10000

  ## Values

  A script holds numbers, text, atoms, lists, tuples, maps and function values, and
  takes them apart with patterns, as Elixir does:

      iex> source = ~S\"""
      ...> def route(call) do
      ...>   case call do
      ...>     %{to: "+31" <> _rest, status: :open} -> {:ok, :amsterdam}
      ...>     %{status: status} -> {:error, status}
      ...>   end
      ...> end
      ...>
      ...> [route(%{to: "+31201234567", status: :open}), route(%{to: "+1555", status: :closed})]
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      iex> {:done, result, _run} = Ampule.run(program)
      iex> result
      [ok: %Ampule.Symbol{name: "amsterdam"}, error: %Ampule.Symbol{name: "closed"}]

  `:ok` and `:error` came out as the atoms of Elixir, because every dialect has them
  in its vocabulary. `:amsterdam` and `:closed` are names that this script made up, and
  those are script atoms: an `Ampule.Symbol`, which holds the name as text. Atoms of
  the VM are never freed and their table is shared by everything that runs on it, so no
  name that a script writer chooses ever becomes one.

  What a script gives back is measured before the host gets it. A result of more parts
  than the limit `:value_parts` of `Ampule.Limits`, or one with a function value in it,
  ends the run with an error. So the result of a run that is done can be compared, sent
  and stored like any other term of its size.

  ## Branches and functions

  The base language has what a script author who knows Elixir expects: `if`, `unless`,
  `cond`, `case` and `with`, guards, functions with several clauses, `fn` and `&`,
  ranges, and `raise`. A loop is a function that calls itself, and a call that is the
  last thing a function does goes on for as long as the run has steps, in constant
  memory.

      iex> source = ~S\"""
      ...> def price(%{kind: :letter, grams: grams}) when grams <= 20, do: 115
      ...> def price(%{kind: :letter, grams: grams}) when grams in 21..50, do: 230
      ...> def price(%{kind: :parcel} = item), do: 695 + surcharge(item[:insured])
      ...>
      ...> defp surcharge(nil), do: 0
      ...> defp surcharge(value) when is_integer(value), do: div(value, 100)
      ...>
      ...> def total(items), do: sum(items, &price/1, 0)
      ...>
      ...> defp sum([], _price, total), do: total
      ...> defp sum([item | rest], price, total), do: sum(rest, price, total + price.(item))
      ...>
      ...> with [_ | _] = items <- @items,
      ...>      cents when cents < 10_000 <- total(items) do
      ...>   {:ok, cents}
      ...> else
      ...>   [] -> {:error, :nothing_to_send}
      ...>   cents -> raise "#{cents} cents is more than a script may spend"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{context: [items: :any]})
      iex> items = [%{kind: :letter, grams: 20}, %{kind: :parcel, insured: 25_000}]
      iex> {:done, result, _run} = Ampule.run(program, context: %{items: items})
      iex> result
      {:ok, 1060}
      iex> {:done, result, _run} = Ampule.run(program, context: %{items: []})
      iex> result
      {:error, %Ampule.Symbol{name: "nothing_to_send"}}
      iex> {:error, error, _run} = Ampule.run(program, context: %{items: [%{kind: :letter, grams: 70}]})
      iex> error.message
      "no clause of price/1 matches the argument %{grams: 70, kind: :letter}"

  There is no `try`: nothing in a script catches an error. A failure that a script
  should handle is a value, such as `{:error, reason}`, and `raise` ends the run with
  its text as the message. A dialect can switch each of these constructs off, and can
  switch on the bit syntax, `<<...>>`, for scripts that take bytes apart: see
  `Ampule.Dialect`.

  ## Dialects

  A dialect is a module that uses `Ampule.Dialect`. It declares the commands that its
  scripts can call, which are functions of the module, and the context: the values that
  the host gives a run when it starts, which a script reads with `@name`.

      iex> defmodule MyApp.Dialplan do
      ...>   use Ampule.Dialect
      ...>
      ...>   context caller: text(max: 32), attempts: 0..10
      ...>
      ...>   @doc "The country of a number, by its prefix."
      ...>   defcommand country(number :: text(max: 32)) :: :nl | :be | :unknown do
      ...>     case number do
      ...>       "+31" <> _rest -> :nl
      ...>       "+32" <> _rest -> :be
      ...>       _other -> :unknown
      ...>     end
      ...>   end
      ...> end
      iex> source = ~S\"""
      ...> case country(@caller) do
      ...>   :nl -> "welcome"
      ...>   _ -> "the office is closed"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Dialplan)
      iex> {:done, "welcome", _run} = Ampule.run(program, context: %{caller: "+31201234567", attempts: 0})
      iex> {:done, "the office is closed", _run} = Ampule.run(program, context: %{caller: "+1555", attempts: 0})
      iex> {:error, error} = Ampule.eval("country(1555)", dialect: MyApp.Dialplan, context: %{caller: "", attempts: 0})
      iex> error.message
      "country/1: number must be a text of at most 32 bytes, but this is 1555"

  The last script calls the command with a number. The signature of a command is checked
  on every call, before the body of the command runs, and its result is checked on the
  way back. So the code of a command is handed what it declares, whatever a script does.

  `eval/2`, which the last lines use, compiles a script and runs it to its end in one
  call. `Ampule.Dialect` describes the declarations, the types and the options of a
  dialect.

  A dialect can share structs of the host with its scripts as well. A script reads the
  fields of such a struct and matches on it, and builds and changes one where the
  dialect allows that. The host is handed real structs of its own modules, and its own
  rule is asked about every struct that a script makes:

      iex> defmodule MyApp.Diary do
      ...>   use Ampule.Dialect
      ...>
      ...>   expose Date, build: true, check: &MyApp.Diary.real/1, fields: [:year, :month, :day]
      ...>
      ...>   def real(%Date{year: year, month: month, day: day})
      ...>       when is_integer(year) and is_integer(month) and is_integer(day) do
      ...>     if Calendar.ISO.valid_date?(year, month, day),
      ...>       do: :ok,
      ...>       else: {:error, "there is no such day"}
      ...>   end
      ...>
      ...>   def real(_date), do: {:error, "year, month and day are whole numbers"}
      ...> end
      iex> source = ~S\"""
      ...> christmas = %Date{year: 2026, month: 12, day: 25}
      ...> %{christmas | day: christmas.day + 1}
      ...> \"""
      iex> Ampule.eval(source, dialect: MyApp.Diary)
      {:ok, ~D[2026-12-26]}
      iex> {:error, error} = Ampule.eval("%Date{year: 2026, month: 2, day: 30}", dialect: MyApp.Diary)
      iex> error.message
      "this is not a valid Date: there is no such day"

  The section Structs of `Ampule.Dialect` says what a struct is in a script, and what
  keeps a script from handing the host one that its code could not use.

  ## Effects

  A command is worked off inside the interpreter. An effect is not: a dialect declares
  it without a body, and a script that calls it stops and hands the host a request. The
  host does what is asked, in whatever way and for however long it takes, and gives the
  answer to `resume/3`. The script goes on with the answer as the value of the call.

      iex> defmodule MyApp.Reviews do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "Asks a group of people to review a document."
      ...>   defeffect review(title :: text(max: 200), group :: text(max: 64)) :: :approved | :rejected,
      ...>     savepoint: true
      ...>
      ...>   @doc "Sends a message to somebody."
      ...>   defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 50
      ...> end
      iex> source = ~S\"""
      ...> verdict = review("The plan", "editors")
      ...> notify("ada@example.com", "The plan was #{verdict}")
      ...> verdict
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Reviews)
      iex> {:waiting, request, run} = Ampule.run(program)
      iex> {request.id, request.effect, request.args, request.savepoint}
      {1, :review, ["The plan", "editors"], true}
      iex> {:waiting, request, run} = Ampule.resume(run, :approved)
      iex> {request.id, request.effect, request.args}
      {2, :notify, ["ada@example.com", "The plan was approved"]}
      iex> {:done, :approved, _run} = Ampule.resume(run, :ok)

  The arguments of a call are checked against the signature of the effect before the
  request leaves the interpreter, and the answer is checked on its way in, so a script
  never holds what its dialect does not declare. A quota says how often one run can ask
  for an effect: a run that asks more often pauses, and the host adds to the quota with
  `grant/2` or gives the run up. `drive/3` answers requests with a function, for tests
  and simple hosts.

  ## Storing a run

  A run that waits is plain data, and `dump/2` writes it out as a small binary: the
  values that the script holds and where it stands, with the hash of the program in
  place of the program. `load/3` reads it back, in this VM or in another one, an hour
  or a month later. A run can therefore outlive the process, the node and the release
  that started it.

      iex> defmodule MyApp.Doorbell do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "Waits until somebody rings, and gives their name."
      ...>   defeffect ring() :: text(max: 100)
      ...> end
      iex> source = ~S\"""
      ...> greeting = "hello"
      ...> "#{greeting} #{ring()}"
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Doorbell)
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:ok, snapshot} = Ampule.dump(run, sign: "a key of the host")
      iex> byte_size(snapshot) < 300
      true
      iex> {:ok, run} = Ampule.load(snapshot, program, verify: "a key of the host")
      iex> {:done, "hello ada", _run} = Ampule.resume(run, "ada")
      iex> Ampule.load(snapshot <> "?", program, verify: "a key of the host")
      {:error, :bad_signature}

  The host keeps the program as well: as the text of the script, which compiles to the
  same program again, or as what `Ampule.Program.dump/1` makes of it.

  A snapshot comes back from wherever the host kept it, and somebody else may have
  written there. `load/3` therefore checks all of it and refuses what is damaged with a
  reason, without raising. A snapshot that was signed cannot be changed unnoticed.

  ## Blocks and events

  A dialect that declares entries has scripts that are made of blocks, and the host says
  at which block a run starts. A dialect that declares events lets the host tell a run
  that waits what has happened meanwhile, with `signal/4`. A script reacts with a handler,
  which takes the run over: the wait is dropped, the rest of the block never runs, and
  what the handler does is what the run does from there on.

      iex> defmodule MyApp.Switchboard do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "What is done with a call for one department."
      ...>   entry route(department :: text(max: 32))
      ...>
      ...>   @doc "The caller hung up."
      ...>   defevent hangup(cause :: :caller_left | :network)
      ...>
      ...>   @doc "Rings a phone, and says how that ended."
      ...>   defeffect ring(phone :: text(max: 32)) :: :answered | :busy
      ...>
      ...>   @doc "Writes a line to the log of the call."
      ...>   defeffect log(line :: text(max: 200)) :: :ok
      ...> end
      iex> source = ~S\"""
      ...> route "sales" do
      ...>   case ring("desk") do
      ...>     :answered -> "answered"
      ...>     :busy -> "busy"
      ...>   end
      ...> end
      ...>
      ...> route "support" do
      ...>   ring "helpdesk"
      ...> end
      ...>
      ...> on :hangup, cause do
      ...>   log "the call ended: #{cause}"
      ...>   "gone"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Switchboard)
      iex> Ampule.Program.entries(program)
      [route: "sales", route: "support"]
      iex> {:waiting, request, run} = Ampule.run(program, entry: {:route, "sales"})
      iex> {request.effect, request.args}
      {:ring, ["desk"]}
      iex> {:waiting, request, run} = Ampule.signal(run, :hangup, :caller_left)
      iex> {request.effect, request.args}
      {:log, ["the call ended: caller_left"]}
      iex> {:done, "gone", _run} = Ampule.resume(run, :ok)

  An event is taken only while a run waits, so no two pieces of a script ever run at the
  same time. The value that comes with it is checked like the answer of an effect. A
  script without a handler for an event ends with `nil` when the event arrives.

  ## Errors

  A mistake in the text of a script is found by `compile/3` and comes back as a list of
  `Ampule.Diagnostic`. A mistake that shows only while the script runs ends the run with
  an `Ampule.Error`, whose report says where it happened, which calls led there and what
  the variables held. `where/1` gives the same kind of report for a run that is paused
  or waits, and `details/2` gives all that such a run holds, with the values themselves.

  A command that raises ends the run with an error too. What it raised is kept in the
  report for the host developer, apart from what the author of the script is shown: see
  `Ampule.Report`.

  No function of this module raises because of something a script does. They raise
  `ArgumentError` for a mistake of the host: an option that does not exist, continuing a
  run that has ended, or answering a run that does not wait.
  """

  import Bitwise, only: [bsr: 2]

  alias Ampule.Command
  alias Ampule.Compiler
  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Error
  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Machine
  alias Ampule.Modules
  alias Ampule.Program
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Reader
  alias Ampule.Snapshot
  alias Ampule.Syntax
  alias Ampule.Type

  @typedoc "A dialect: a module that uses `Ampule.Dialect`, or its description."
  @type dialect :: module | Dialect.t()

  @typedoc "The text of a script."
  @type source :: String.t()

  @typedoc ~S"""
  The function of the host that gives the text of a script module by its name.

  It gives `{:ok, text}`, or `:error` for a name that it does not have. With
  `{:ok, text, file: "routing.amp"}` it also says what diagnostics and reports call
  the text; without that they call it by the name of the module.

  The name comes from the text of a script. It is written like the name of a module,
  as `Routing` or `Billing.Rates` are, and it is 255 bytes long at the most, and
  that is all that is known about it: a script can name `System` or `File` as well.
  So a loader treats the name as a key to look up and as nothing else. It is also the
  place where the host decides which script may use which module.
  """
  @type loader ::
          (name :: String.t() -> {:ok, source} | {:ok, source, [file: String.t()]} | :error)

  @typedoc ~S"""
  What a call that runs a script returns. The run always comes along.

  - `{:done, value, run}`: the script has ended, and this is its result.
  - `{:waiting, request, run}`: the script asks for an effect. The host does what the
    request says, and `resume/3` goes on with the answer.
  - `{:paused, :slice, run}`: the steps given to this call with `steps:` are used up.
    `continue/2` goes on.
  - `{:paused, :budget, run}`: the steps for the whole life of the run are used up.
    `grant/2` adds steps, and `continue/2` goes on.
  - `{:paused, {:quota, effect}, run}`: the run asks for this effect more often than
    its quota allows. `grant/2` raises the quota, and `continue/2` goes on.
  - `{:error, error, run}`: the run ended with an error and cannot go on.

  Budgets pause and caps fail. A run that has used up its steps or a quota still has
  its whole state, so the host can look where it stands and let it go on. A run that
  reaches a cap on size or depth has asked for something that cannot be done.
  """
  @type outcome ::
          {:done, term, Run.t()}
          | {:waiting, Request.t(), Run.t()}
          | {:paused, :slice | :budget | {:quota, effect :: atom}, Run.t()}
          | {:error, Error.t(), Run.t()}

  @typedoc ~S"""
  Why `load/3` refuses a binary.

  - `:not_a_snapshot`: it is not what `dump/2` makes.
  - `{:format, version}`: it was written in a version of the form that this version of
    Ampule does not read.
  - `:bad_signature`: `load/3` was given a key, and the binary is not signed with it.
  - `{:unknown_program, hash}`: it is a run of the program with this hash, which is not
    the program that was given, or which the function that was given does not have.
  - `{:damaged, why}`: what is inside is not the state of a run of that program. The
    text says what is wrong, for the host developer.
  - `{:invalid_struct, why}`: the run holds a struct of the host that is not one that
    the host has now: the dialect does not expose it, it was stored with other fields
    and the dialect names no function to bring it up to date, or the check of the
    host refuses it. The text names the struct and says what is wrong, for the host
    developer.
  """
  @type load_error ::
          :not_a_snapshot
          | {:format, non_neg_integer}
          | :bad_signature
          | {:unknown_program, binary}
          | {:damaged, String.t()}
          | {:invalid_struct, String.t()}

  @doc ~S"""
  Compiles the text of a script for a dialect.

  Returns the program, or what is wrong with the script as a list of diagnostics. For
  now the list has one entry, the first mistake.

  The text is read in a process of its own, which is started for it and has a limit on
  its memory and on its time, both in proportion to the size of the text. Reading a text
  takes many times its size in memory, and a text that needs more than a text of its
  size can need is refused with a diagnostic. Reading can take as long as its limit
  allows, which is ten seconds for a text of the largest size. Whatever becomes of the
  process that calls this function, the reading ends with it.

  The process that calls this function pays for what was read and for the program
  that is made of it. That is a few times the size of the text for a script that is
  written to be read. A text that is made to be costly, one operator a quarter of a
  million times, takes that process up to 256 MB. A host that compiles the scripts of
  strangers does so in a process that may be lost, with a limit on its memory.

  ## Options

  - `:file`: the name that diagnostics and reports show for the script.
  - `:loader`: the function that gives the text of a script module by its name, see
    `t:loader/0`. Without it a script has no modules to use.
  - `:limits`: limits that differ from those of the dialect, as for `Ampule.Limits.new/1`.
    They become the limits of the program.

  ## Examples

      iex> {:ok, program} = Ampule.compile("x = 6\nx * 7", %Ampule.Dialect{})
      iex> {:done, 42, _run} = Ampule.run(program)

      iex> {:error, [diagnostic]} = Ampule.compile("spawn(fn -> 1 end)", %Ampule.Dialect{})
      iex> diagnostic.message
      "spawn is not part of the language: a script has one flow and no processes"

  ## Script modules

  A script module is a text of its own that holds functions, and the host keeps it
  under its name. A script uses its functions with `import`, or calls them with the
  name of the module. The loader is asked for every module that the script names, and
  for those that they name, while the script is compiled. What comes out is one
  program, which holds the code of its modules:

      iex> modules = %{
      ...>   "Prices" => ~S\"""
      ...>   defmodule Prices do
      ...>     def with_tax(price), do: round(price * rate())
      ...>     defp rate, do: 1.21
      ...>   end
      ...>   \"""
      ...> }
      iex> loader = &Map.fetch(modules, &1)
      iex> source = "import Prices\nwith_tax(100) + Prices.with_tax(200)"
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, loader: loader)
      iex> {:done, 363, _run} = Ampule.run(program)
      iex> for module <- program.modules, do: module.name
      ["Prices"]

  So a run that waits finishes with the modules that its script was compiled with,
  whatever is edited in the meantime. A script that is compiled after a module was
  edited is another program, with another hash. `program.modules` has the digest of
  the text of every module, by which the host can tell which programs were built from
  a text that has changed.

  A mistake in a module is reported like one in a script, with the place in the
  module:

      iex> loader = fn "Prices" -> {:ok, "defmodule Prices do\n  def double(n), do: m * 2\nend"} end
      iex> {:error, [diagnostic]} = Ampule.compile("Prices.double(4)", %Ampule.Dialect{}, loader: loader)
      iex> {diagnostic.message, diagnostic.module, diagnostic.line, diagnostic.excerpt}
      {"undefined variable m", "Prices", 2, "  def double(n), do: m * 2"}

  """
  @spec compile(source, dialect, keyword) :: {:ok, Program.t()} | {:error, [Diagnostic.t(), ...]}
  def compile(source, dialect, opts \\ []) when is_binary(source) and is_list(opts) do
    opts = Keyword.validate!(opts, file: nil, limits: [], loader: nil)
    dialect = Dialect.fetch!(dialect)
    dialect = %{dialect | limits: Limits.merge(dialect.limits, opts[:limits])}
    file = file!(opts[:file])
    loader = loader!(opts[:loader])

    # A dialect without import has no script modules, and its loader is not asked.
    loader = if :import in dialect.features, do: loader

    case built(source, dialect, loader) do
      {:ok, code, debug, modules} ->
        modules = for module <- modules, do: Map.take(module, [:name, :file, :digest])
        {:ok, Program.new(dialect, file, code, debug, modules)}

      {:error, {at, message, hint, nil}} ->
        {:error, [diagnostic(at, message, hint, {file, nil}, source)]}

      {:error, {at, message, hint, module}} ->
        {:error, [diagnostic(at, message, hint, {module.file, module.name}, module.source)]}
    end
  end

  defp file!(file) when is_nil(file) or is_binary(file), do: file

  defp file!(file),
    do: raise(ArgumentError, "the option :file takes a name as text, got: #{inspect(file)}")

  defp loader!(loader) when is_nil(loader) or is_function(loader, 1), do: loader

  defp loader!(loader) do
    raise ArgumentError,
          "the option :loader takes a function of one argument, the name of a module, " <>
            "got: #{inspect(loader, limit: 5, printable_limit: 60)}"
  end

  # The code of a script and of its modules, or the first mistake with the
  # module that it is in, which is nil for the script itself.
  defp built(source, dialect, loader) do
    limits = dialect.limits

    with {:ok, forms} <- Syntax.read(source, limits),
         {:ok, modules} <- Modules.load(forms, loader, byte_size(source), limits) do
      case Compiler.compile(forms, dialect, limits, modules) do
        {:ok, %{code: code, debug: debug}} ->
          {:ok, code, debug, modules}

        {:error, {at, message, hint}} ->
          {:error, {at, message, hint, nil}}

        {:error, {at, message, hint, name}} ->
          {:error, {at, message, hint, Enum.find(modules, &(&1.name == name))}}
      end
    else
      {:error, {at, message, hint}} -> {:error, {at, message, hint, nil}}
      {:error, {_at, _message, _hint, _module}} = error -> error
    end
  end

  # The message and the hint can hold what the script wrote, as the parser
  # does with a character that it does not know. Like the excerpt, they have a
  # space for every character that does something to a terminal or to a log.
  defp diagnostic({line, column}, message, hint, {file, module}, source)
       when is_integer(line) and is_integer(column) do
    %Diagnostic{
      message: Report.plain(message),
      hint: hint && Report.plain(hint),
      file: file,
      module: module,
      line: line,
      column: column,
      excerpt: Report.excerpt(source, line)
    }
  end

  # A mistake without a place. Whatever else the compiler should ever name as
  # the place of one is none either: compile/3 does not raise for a script.
  defp diagnostic(_none, message, hint, {file, module}, _source) do
    %Diagnostic{
      message: Report.plain(message),
      hint: hint && Report.plain(hint),
      file: file,
      module: module
    }
  end

  @doc ~S"""
  Starts a run of a program and runs it.

  ## Options

  - `:steps`: the most steps this call may take. Without it the call runs until the
    script ends, asks for an effect, or has used up the budget of the run.
  - `:limits`: limits for this run that differ from those of the program.
  - `:context`: the values that the script reads with `@name`, as a map or a keyword
    list. It has a value for every name that the dialect declares with
    `Ampule.Dialect.context/1`, and no others.
  - `:entry`: the block at which the run starts, in a dialect whose scripts are made
    of blocks (`Ampule.Dialect.entry/1`): `{name, key}`, or the name alone for a block
    without a key. `Ampule.Program.entries/1` lists the blocks of a program.
  - `:keep_failed`: `true` to keep what the run holds when it fails, so that
    `details/2` can look into it and `dump/2` can store it. The run remembers it for
    as long as it lives, also in its snapshots. A step costs what it costs without it,
    and a run that fails is counted and written once. A failed run then has the values
    of its script, with whatever personal data is in them. Without it, which is
    `false`, only the report of the error is left. Writing it takes
    memory in the process that calls, for a moment: next to nothing for a simple script,
    and 16 to 24 MB for one that holds nearly as much as the limit `:value_parts` allows
    by default. A run in an `Ampule.Runner` is not kept.

  Raises `ArgumentError` for a context with a name that the dialect does not have, or
  without one that it has, and for an entry that the program does not have. A host
  that takes the key of a block from outside looks it up in
  `Ampule.Program.entries/1` first. A value that is not what the dialect declares for its name
  is no reason to raise, since it may well depend on what the host was sent: the run
  ends with an error before it has taken a step.

  ## Examples

      iex> {:ok, program} = Ampule.compile(~S("#{6 * 7} is the answer"), %Ampule.Dialect{})
      iex> {:done, "42 is the answer", _run} = Ampule.run(program)

      iex> {:ok, program} = Ampule.compile("1 + 2 + 3", %Ampule.Dialect{})
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 2)
      iex> run.status
      :paused

      iex> dialect = %Ampule.Dialect{context: [price: {:integer, 0, 1_000}]}
      iex> {:ok, program} = Ampule.compile("@price * 2", dialect)
      iex> {:done, 84, _run} = Ampule.run(program, context: %{price: 42})
      iex> {:error, error, _run} = Ampule.run(program, context: %{price: "42"})
      iex> error.message
      ~S(the run cannot start: @price must be a whole number from 0 to 1000, and the host gave "42")

  """
  @spec run(Program.t(), keyword) :: outcome
  def run(%Program{} = program, opts \\ []) when is_list(opts) do
    opts =
      Keyword.validate!(opts,
        steps: nil,
        limits: [],
        context: %{},
        entry: nil,
        keep_failed: false
      )

    steps = steps!(opts[:steps])

    case start(program, Keyword.delete(opts, :steps)) do
      {:ok, run} -> advance(run, steps)
      {:error, %Error{}, %Run{}} = failed -> failed
    end
  end

  @doc false
  # A run that has not taken a step of its script: the options are checked and the
  # context is taken in, and that is all. The runner makes a run in the process
  # that starts it, where a mistake of the host can be raised, and lets it go on
  # in another one. A context that the dialect does not take gives the outcome of
  # a run that cannot start.
  @spec start(Program.t(), keyword) :: {:ok, Run.t()} | {:error, Error.t(), Run.t()}
  def start(%Program{} = program, opts) when is_list(opts) do
    opts = Keyword.validate!(opts, limits: [], context: %{}, entry: nil, keep_failed: false)
    keep_failed = keep_failed!(opts[:keep_failed])
    limits = Limits.merge(program.dialect.limits, opts[:limits])
    given = given!(program.dialect, opts[:context])
    start = start!(program, opts[:entry])
    names = elem(Program.code(program), 3)

    case context(program.dialect.context, given, names, limits, %{}, 0) do
      {:ok, values, parts} ->
        {:ok, %{Run.new(program, limits, values, parts, start) | keep_failed: keep_failed}}

      {:error, message} ->
        report = %Report{kind: :error, message: message}
        error = %Error{reason: :bad_context, message: message, report: report}
        run = %{Run.new(program, limits, %{}, 0) | keep_failed: keep_failed}
        {:error, error, ended(run, report, nil, [], 0)}
    end
  end

  defp keep_failed!(keep) when is_boolean(keep), do: keep

  defp keep_failed!(other) do
    raise ArgumentError,
          "the option :keep_failed takes true or false, got: #{inspect(other, limit: 5)}"
  end

  # The function at which a run starts: the main flow, or the block that the
  # host names. Naming a block that is not there is a mistake in the code of
  # the host.
  defp start!(%Program{dialect: %{entries: []}}, nil), do: 0

  defp start!(%Program{dialect: %{entries: []}}, _entry) do
    raise ArgumentError,
          "the scripts of this dialect have a main flow and no blocks, " <>
            "so a run takes no option :entry"
  end

  defp start!(%Program{} = program, nil) do
    raise ArgumentError,
          "the scripts of this dialect are made of blocks, so a run is started with " <>
            "the option :entry. " <> blocks_of(program)
  end

  defp start!(%Program{} = program, entry) do
    case Program.start(program, entry) do
      {:ok, index} ->
        index

      :error ->
        raise ArgumentError,
              "this program has no block #{inspect(entry, limit: 5, printable_limit: 60)}. " <>
                blocks_of(program)
    end
  end

  defp blocks_of(program) do
    case Program.entries(program) do
      [] ->
        "This program has no blocks"

      entries ->
        shown = entries |> Enum.take(5) |> Enum.map_join(", ", &inspect(&1, printable_limit: 60))
        more = if length(entries) > 5, do: " and #{length(entries) - 5} more", else: ""
        "This program has #{shown}#{more}"
    end
  end

  # The context as the host gave it, by name. A name that the dialect does not
  # have, or a missing one, is a mistake in the code of the host.
  defp given!(dialect, given) when (is_map(given) and not is_struct(given)) or is_list(given) do
    given =
      if is_list(given) and not Keyword.keyword?(given),
        do: raise(ArgumentError, "the option :context takes a map or a keyword list"),
        else: Map.new(given)

    declared = Keyword.keys(dialect.context)
    listed = Enum.map_join(declared, ", ", &inspect/1)

    case {Map.keys(given) -- declared, declared -- Map.keys(given)} do
      {[], []} ->
        given

      {[unknown | _], _missing} when declared == [] ->
        raise ArgumentError,
              "this dialect has no context, and the option :context has #{show_name(unknown)}"

      {[unknown | _], _missing} ->
        raise ArgumentError,
              "the context of this dialect has no #{show_name(unknown)}. It has #{listed}"

      {[], [missing | _]} ->
        raise ArgumentError,
              "the context needs a value for #{inspect(missing)}. The dialect declares #{listed}"
    end
  end

  defp given!(_dialect, _other),
    do: raise(ArgumentError, "the option :context takes a map or a keyword list")

  defp show_name(name), do: inspect(name, limit: 5, printable_limit: 60)

  # Every value of the context passes the door and is checked against its type,
  # in the order of the declaration. What comes out is the context by name, as
  # the script reads it, and the parts that were taken in.
  defp context([], _given, _names, _limits, values, parts), do: {:ok, values, parts}

  defp context([{name, type} | rest], given, names, limits, values, parts) do
    case Door.admit(Map.fetch!(given, name), names, limits) do
      {:ok, value, more} ->
        if Type.check(type, value) do
          values = Map.put(values, Atom.to_string(name), value)
          context(rest, given, names, limits, values, parts + more)
        else
          {:error,
           "the run cannot start: @#{name} must be #{Type.words(type)}, " <>
             "and the host gave #{Render.text(value, 60, names)}"}
        end

      {:error, refusal} ->
        {:error,
         "the run cannot start: @#{name} cannot be handed to a script: #{Door.words(refusal)}"}
    end
  end

  @doc ~S"""
  Compiles a script and runs it to its end, in one call.

  This is the shortest way from a text to its value: for a formula that a user typed,
  for a test, for trying the language. It gives the result of the script, or what is
  wrong: the diagnostics of the compiler, or the error that ended the run.

  Without a dialect the script is in the bare language, and reads the values of the
  option `:context` with `@name`. A script that uses up the steps of its run ends with
  an error here, since nothing of the run is kept that could go on, and so does a
  script that asks for an effect, since nobody is there to answer.

  ## Options

  - `:context`: the values that the script reads with `@name`, as for `run/2`.
  - `:dialect`: the dialect of the script. Its context then says which names there are.
  - `:enable`: features of the language beyond the default ones, for a script without a
    dialect, as in `enable: [:regex]`. A dialect says itself which features it has.
  - `:entry`: the block to start at, in a dialect whose scripts are made of blocks, as
    for `run/2`.
  - `:limits`: limits that differ from those of the dialect.
  - `:file`: the name that diagnostics and reports show for the script.
  - `:loader`: the function that gives the text of a script module, as for `compile/3`.

  ## Examples

      iex> Ampule.eval("@price * 1.21", context: %{price: 100})
      {:ok, 121.0}

      iex> {:error, error} = Ampule.eval("@price * 1.21", context: %{price: "100"})
      iex> error.message
      ~S(arithmetic needs numbers, but this is "100" and 1.21)

      iex> {:error, [diagnostic]} = Ampule.eval("@price *", context: %{price: 100})
      iex> diagnostic.message
      "syntax error: the text ends where more is expected"

      iex> {:error, error} = Ampule.eval("def loop(n), do: loop(n + 1)\nloop(0)", limits: [run_steps: 500])
      iex> {error.reason, error.message}
      {:out_of_steps, "the script used up the 500 steps of its run"}

      iex> Ampule.eval(~S|Regex.run(~r/^(\d+)-(\d+)$/, "020-1234567")|, enable: [:regex])
      {:ok, ["020-1234567", "020", "1234567"]}

  """
  @spec eval(source, keyword) :: {:ok, term} | {:error, Error.t() | [Diagnostic.t(), ...]}
  def eval(source, opts \\ []) when is_binary(source) and is_list(opts) do
    opts =
      Keyword.validate!(opts,
        context: %{},
        dialect: nil,
        enable: [],
        entry: nil,
        limits: [],
        file: nil,
        loader: nil
      )

    dialect = dialect_for(opts[:dialect], opts[:context], opts[:enable])

    with {:ok, program} <- compile(source, dialect, Keyword.take(opts, [:file, :limits, :loader])),
         do: evaluated(run(program, context: opts[:context], entry: opts[:entry]))
  end

  # Without a dialect, a script can read whatever the context holds.
  defp dialect_for(nil, context, enable) when is_list(enable) do
    bare = %Dialect{context: for({name, _value} <- pairs!(context), do: {name, :any})}
    %{bare | features: Enum.uniq(bare.features ++ enable)}
  end

  defp dialect_for(nil, _context, enable) do
    raise ArgumentError,
          "the option :enable takes a list of features, as in enable: [:regex], " <>
            "got: #{inspect(enable, limit: 5)}"
  end

  defp dialect_for(dialect, _context, []), do: dialect

  defp dialect_for(_dialect, _context, _enable) do
    raise ArgumentError,
          "the option :enable is for a script without a dialect: a dialect says itself " <>
            "which features it has"
  end

  defp evaluated({:done, value, _run}), do: {:ok, value}
  defp evaluated({:error, error, _run}), do: {:error, error}
  defp evaluated({:waiting, _request, run}), do: {:error, nobody_answers(run)}
  defp evaluated({:paused, {:quota, _effect}, run}), do: {:error, nobody_answers(run)}
  defp evaluated({:paused, _why, run}), do: {:error, out_of_steps(run)}

  defp pairs!(context) do
    pairs =
      cond do
        is_map(context) -> Map.to_list(context)
        Keyword.keyword?(context) -> context
        true -> raise ArgumentError, "the option :context takes a map or a keyword list"
      end

    case Enum.find(pairs, fn {name, _value} -> not is_atom(name) end) do
      nil ->
        pairs

      {name, _value} ->
        raise ArgumentError,
              "the names of the context are atoms, as in %{price: 5}, got: #{show_name(name)}"
    end
  end

  defp out_of_steps(run) do
    message = "the script used up the #{run.limits.run_steps} steps of its run"

    %Error{
      reason: :out_of_steps,
      message: message,
      report: %{where(run) | kind: :error, message: message}
    }
  end

  defp nobody_answers(run) do
    {machine, _debt} = Run.kept(run)
    {_name, label} = effect(run.program, elem(machine, 1))
    message = "the script asks for the effect #{label}, and eval/2 has nobody who answers"

    %Error{
      reason: :no_host,
      message: message,
      report: %{where(run) | kind: :error, message: message}
    }
  end

  @doc ~S"""
  Lets a paused run go on.

  Raises `ArgumentError` for a run that has ended, and for one that waits: that one
  goes on with `resume/3`.

  ## Options

  - `:steps`: the most steps this call may take, as for `run/2`.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2 + 3", %Ampule.Dialect{})
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 2)
      iex> {:done, 6, _run} = Ampule.continue(run)

  A run gives the same result and uses the same number of steps, whether it runs in one
  call or in many small ones:

      iex> {:ok, program} = Ampule.compile("1 + 2 + 3", %Ampule.Dialect{})
      iex> {:done, 6, whole} = Ampule.run(program)
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 1)
      iex> {:paused, :slice, run} = Ampule.continue(run, steps: 3)
      iex> {:done, 6, pieces} = Ampule.continue(run, steps: 100)
      iex> whole.steps == pieces.steps
      true

  """
  @spec continue(Run.t(), keyword) :: outcome
  def continue(%Run{} = run, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    advance(paused!(run, "continue"), steps!(opts[:steps]))
  end

  @doc ~S"""
  Answers the request of a run that waits, and lets the run go on.

  The answer becomes the value of the call of the effect in the script. It is taken
  into the script like the result of a command: only plain data gets through, and it
  is checked against the type that the effect declares. An answer that is refused ends
  the run with an error at the place where the script waits. The run that was handed
  in is still what it was, as every value in Elixir is: a host that keeps it, or a
  snapshot of it, can answer again.

  Raises `ArgumentError` for a run that does not wait.

  ## Options

  - `:steps`: the most steps this call may take, as for `run/2`.

  ## Examples

      iex> defmodule MyApp.Ask do
      ...>   use Ampule.Dialect
      ...>   defeffect ask(question :: text(max: 100)) :: text(max: 100)
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|"hello " <> ask("your name?")|, MyApp.Ask)
      iex> {:waiting, request, run} = Ampule.run(program)
      iex> {request.effect, request.args}
      {:ask, ["your name?"]}
      iex> {:done, "hello ada", _run} = Ampule.resume(run, "ada")
      iex> {:error, error, _run} = Ampule.resume(run, 42)
      iex> error.message
      "the host answered ask/1 with a value that is not what the dialect declares"

  """
  @spec resume(Run.t(), term, keyword) :: outcome
  def resume(%Run{} = run, answer, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    slice = steps!(opts[:steps])
    answered(waiting!(run, "resume"), admit(run.program, run.limits, answer), slice)
  end

  @typedoc false
  @type door :: {names :: map, Dialect.t()}

  @doc false
  # What the door makes of a value of the host, for a run of this program with
  # these limits: the value as a script holds it and the number of its parts, or
  # why it is refused. The runner asks this in the process that has the value, so
  # that a value of any size is measured before it is sent to another process.
  @spec admit(Program.t() | door, Limits.t(), term) ::
          {:ok, term, non_neg_integer} | {:error, Door.refusal()}
  def admit(%Program{} = program, %Limits{} = limits, value),
    do: Door.admit(value, elem(Program.code(program), 3), limits)

  def admit({names, %Dialect{}}, %Limits{} = limits, value) when is_map(names),
    do: Door.admit(value, names, limits)

  @doc false
  # What admit/3 and declared!/2 need of a program: what its dialect shares, and
  # the dialect. A runner whose program is not in the shared storage hands this
  # to a process that has an answer or an event. The program would be copied
  # for every answer, and can be megabytes: 8.3 ms an answer for one of 20 MB.
  @spec door(Program.t()) :: door
  def door(%Program{dialect: dialect} = program), do: {elem(Program.code(program), 3), dialect}

  @doc false
  # resume/3 with an answer that admit/3 has seen already.
  @spec resume_admitted(
          Run.t(),
          {:ok, term, non_neg_integer} | {:error, Door.refusal()},
          keyword
        ) :: outcome
  def resume_admitted(%Run{} = run, admitted, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    answered(waiting!(run, "resume"), admitted, steps!(opts[:steps]))
  end

  defp waiting!(%Run{status: :waiting} = run, _what), do: run

  defp waiting!(%Run{} = run, what) do
    raise ArgumentError,
          "#{what} is for a run that waits for an answer, and this run " <> status_words(run)
  end

  defp answered(run, admitted, slice) do
    {{:wait, id, env, k, depth}, debt} = Run.kept(run)
    names = elem(Program.code(run.program), 3)
    {_name, _params, _defaults, type, _savepoint, label} = Program.effect(run.program, id)

    case admitted do
      {:ok, value, parts} ->
        if Type.check(type, value) do
          machine = {:cont, id, value, env, k, depth}
          advance(Run.keep(run, :paused, {machine, debt}, run.steps + parts), slice)
        else
          host = %{
            message:
              "#{label} is declared to be answered with #{Type.format(type)}, " <>
                "and the host answered #{Render.text(value, 100, names)}",
            stack: []
          }

          failed(:bad_answer, [label, :type, host], {id, env, k}, run, run.steps + parts)
        end

      {:error, refusal} ->
        host = Door.host(refusal, "the answer to #{label} is a value that a script cannot hold")

        walked = if refusal == :too_large, do: run.limits.value_parts, else: 0
        failed(:bad_answer, [label, refusal, host], {id, env, k}, run, run.steps + walked)
    end
  end

  @doc ~S"""
  Tells a run that waits that something has happened, and lets the run go on.

  The event is one that the dialect declares with `Ampule.Dialect.defevent/1`. The
  request that the run waits for is given up: the host does not answer it. What the
  script was doing is not finished, and the handler that the script has for the event
  becomes what the script does, with the value that came with the event:

      on :hangup, cause do
        log("the caller left: #{cause}")
      end

  A script without a handler for the event ends, and its result is `nil`.

  The value is taken into the script like an answer: only plain data gets through, and
  it is checked against the type that the event declares. A value that is refused
  ends the run with an error at the place where the script waits. An event that is
  declared without a value comes with `nil`.

  An event reaches a run only while the run waits. A host whose events arrive at any
  time keeps them until the run waits, and gives each to `signal/4` then. The run that
  was handed in is still what it was: a host that keeps it can answer its request
  after all.

  Raises `ArgumentError` for a run that does not wait, and for an event that the
  dialect does not have.

  ## Options

  - `:steps`: the most steps this call may take, as for `run/2`.

  ## Examples

      iex> defmodule MyApp.Phone do
      ...>   use Ampule.Dialect
      ...>   defevent hangup(cause :: atom)
      ...>   defevent deadline()
      ...>   defeffect ring(number :: text(max: 32)) :: :answered | :busy
      ...>   defeffect log(line :: text(max: 200)) :: :ok
      ...> end
      iex> source = ~S\"""
      ...> ring("201")
      ...>
      ...> on :hangup, cause do
      ...>   log("the caller left: #{cause}")
      ...>   "gone"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Phone)
      iex> {:waiting, %Ampule.Request{effect: :ring}, run} = Ampule.run(program)
      iex> {:waiting, request, handling} = Ampule.signal(run, :hangup, :gave_up)
      iex> {request.effect, request.args}
      {:log, ["the caller left: gave_up"]}
      iex> {:done, "gone", _run} = Ampule.resume(handling, :ok)
      iex> {:done, nil, _run} = Ampule.signal(run, :deadline)
      iex> {:error, error, _run} = Ampule.signal(run, :hangup, "gave up")
      iex> error.message
      "the host sent the event :hangup with a value that is not what the dialect declares"

  """
  @spec signal(Run.t(), atom, term, keyword) :: outcome
  def signal(%Run{} = run, event, value \\ nil, opts \\ [])
      when is_atom(event) and is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    slice = steps!(opts[:steps])
    run = waiting!(run, "signal")
    type = event!(run.program.dialect, event)
    signalled(run, event, type, admit(run.program, run.limits, value), slice)
  end

  @doc false
  # Raises for an event that the dialect of the program does not have, as
  # signal/4 does. The runner asks this in the process that sends the event.
  @spec declared!(Program.t() | door, atom) :: :ok
  def declared!(%Program{dialect: dialect}, event) when is_atom(event),
    do: declared!({%{}, dialect}, event)

  def declared!({_names, %Dialect{} = dialect}, event) when is_atom(event) do
    _type = event!(dialect, event)
    :ok
  end

  @doc false
  # signal/4 with a value that admit/3 has seen already.
  @spec signal_admitted(
          Run.t(),
          atom,
          {:ok, term, non_neg_integer} | {:error, Door.refusal()},
          keyword
        ) :: outcome
  def signal_admitted(%Run{} = run, event, admitted, opts \\ [])
      when is_atom(event) and is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    slice = steps!(opts[:steps])
    run = waiting!(run, "signal")
    signalled(run, event, event!(run.program.dialect, event), admitted, slice)
  end

  defp signalled(run, event, type, admitted, slice) do
    {{:wait, id, env, k, _depth}, debt} = Run.kept(run)
    names = elem(Program.code(run.program), 3)
    label = "the event #{inspect(event)}"

    case admitted do
      {:ok, value, parts} ->
        if comes_with?(type, value) do
          handled(run, event, value, {id, k}, debt, run.steps + parts, slice)
        else
          host = %{
            message:
              "#{label} is declared to come #{event_words(type)}, " <>
                "and the host sent #{Render.text(value, 100, names)}",
            stack: []
          }

          failed(:bad_event, [label, :type, host], {id, env, k}, run, run.steps + parts)
        end

      {:error, refusal} ->
        host = Door.host(refusal, "the value of #{label} is a value that a script cannot hold")
        walked = if refusal == :too_large, do: run.limits.value_parts, else: 0
        failed(:bad_event, [label, refusal, host], {id, env, k}, run, run.steps + walked)
    end
  end

  # The type of the value of an event, or nil for an event without one.
  defp event!(dialect, event) do
    events = Dialect.events(dialect)

    case Map.fetch(events, Atom.to_string(event)) do
      {:ok, type} ->
        type

      :error when map_size(events) == 0 ->
        raise ArgumentError, "this dialect has no events, and signal was given #{inspect(event)}"

      :error ->
        listed = Enum.map_join(dialect.events, ", ", &inspect(&1.name))
        raise ArgumentError, "this dialect has no event #{inspect(event)}. It has #{listed}"
    end
  end

  defp comes_with?(nil, value), do: is_nil(value)
  defp comes_with?(type, value), do: Type.check(type, value)

  defp event_words(nil), do: "without a value"
  defp event_words(type), do: "with #{Type.format(type)}"

  # The handler takes the place of what the run was doing. A script without a
  # handler for the event ends.
  defp handled(run, event, value, {wait, k}, debt, steps, slice) do
    code = Program.code(run.program)

    case Program.handler(run.program, Atom.to_string(event)) do
      nil ->
        {:done, nil, Run.keep(run, :done, {:done}, steps)}

      index ->
        took = Report.took(index, wait, k, elem(elem(code, 2), 0))
        machine = Machine.handle(code, value, took)
        advance(Run.keep(run, :paused, {machine, debt}, steps), slice)
    end
  end

  @doc ~S"""
  Answers the requests of a run with a function, for as long as the function has an
  answer.

  It takes an outcome and gives an outcome, so it stands behind `run/2`, `resume/3` or
  `continue/2` in a pipe. For an outcome that waits, the function is given the request.
  `{:reply, answer}` answers it, and the run goes on, to its next request perhaps.
  `:park` leaves the run waiting. Every other outcome comes back as it is.

  With a function that knows its dialect, this is the whole of a host for tests,
  notebooks and simple applications.

  Raises `ArgumentError` when the function gives something else.

  ## Options

  - `:steps`: the most steps that each answer may take, as for `resume/3`. A run that
    uses them up comes back as `{:paused, :slice, run}`.

  ## Examples

      iex> defmodule MyApp.Quiz do
      ...>   use Ampule.Dialect
      ...>   defeffect ask(question :: text(max: 100)) :: integer
      ...>   defeffect review(total :: 0..100) :: boolean
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|review(ask("2 + 2?") + ask("3 + 3?"))|, MyApp.Quiz)
      iex> answers = %{"2 + 2?" => 4, "3 + 3?" => 6}
      iex> {:waiting, request, run} =
      ...>   program
      ...>   |> Ampule.run()
      ...>   |> Ampule.drive(fn
      ...>     %Ampule.Request{effect: :ask, args: [question]} -> {:reply, answers[question]}
      ...>     %Ampule.Request{effect: :review} -> :park
      ...>   end)
      iex> {request.id, request.effect, request.args}
      {3, :review, [10]}
      iex> {:done, true, _run} = Ampule.resume(run, true)

  """
  @spec drive(outcome, (Request.t() -> {:reply, term} | :park), keyword) :: outcome
  def drive(outcome, answer, opts \\ []) when is_function(answer, 1) and is_list(opts) do
    opts = Keyword.validate!(opts, steps: nil)
    _checked = steps!(opts[:steps])
    driven(outcome, answer, opts)
  end

  defp driven({:waiting, %Request{} = request, %Run{} = run} = outcome, answer, opts) do
    case answer.(request) do
      {:reply, value} ->
        driven(resume(run, value, opts), answer, opts)

      :park ->
        outcome

      other ->
        raise ArgumentError,
              "the function of drive/3 gives {:reply, answer} or :park, " <>
                "got: #{inspect(other, limit: 5)}"
    end
  end

  defp driven({kind, _what, %Run{}} = outcome, _answer, _opts)
       when kind in [:done, :paused, :error],
       do: outcome

  defp driven(other, _answer, _opts) do
    raise ArgumentError,
          "drive/3 takes what run/2, resume/3 or continue/2 returned, " <>
            "got: #{inspect(other, limit: 5)}"
  end

  @doc ~S"""
  Adds to the budget of a run: steps, or requests of an effect that has a quota.

  It changes the limit `:run_steps` of this run or its quotas, and nothing else:
  `continue/2` lets a paused run go on. Raises `ArgumentError` for a run that has
  ended, and for an effect that has no quota.

  A grant has an end. The steps of a run and a quota are 1,000,000,000,000,000 at the
  most, and an effect without a quota is asked for as often as a run can count
  (`t:Ampule.Run.t/0`). A run that is paused at such an end cannot be given more, and
  `grant/2` raises `ArgumentError` for it. In practice only a snapshot that somebody
  changed brings a run there. So a host that grants at every pause counts what it has
  given, and gives the run up at a number of its own.

  ## Options

  - `:steps`: the number of steps to add.
  - `:quota`: the number of requests to add, by the name of the effect, as in
    `quota: [notify: 10]`.

  ## Examples

      iex> {:ok, program} = Ampule.compile("def loop(n), do: loop(n + 1)\nloop(0)", %Ampule.Dialect{})
      iex> {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 100])
      iex> run = Ampule.grant(run, steps: 50)
      iex> run.limits.run_steps
      150
      iex> {:paused, :budget, run} = Ampule.continue(run)
      iex> run.steps
      150

  A run that has asked for an effect as often as its quota allows pauses before the
  next request:

      iex> defmodule MyApp.Alerts do
      ...>   use Ampule.Dialect
      ...>   defeffect alert(text :: text(max: 100)) :: :ok, quota: 1
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|[alert("one"), alert("two")]|, MyApp.Alerts)
      iex> always = fn _request -> {:reply, :ok} end
      iex> {:paused, {:quota, :alert}, run} = program |> Ampule.run() |> Ampule.drive(always)
      iex> {run.effects, run.quotas}
      {%{alert: 1}, %{alert: 1}}
      iex> run = Ampule.grant(run, quota: [alert: 5])
      iex> {:done, [:ok, :ok], _run} = run |> Ampule.continue() |> Ampule.drive(always)

  """
  @spec grant(Run.t(), keyword) :: Run.t()
  def grant(%Run{} = run, opts) when is_list(opts) do
    opts = Keyword.validate!(opts, [:steps, :quota])

    if run.status not in [:paused, :waiting] do
      raise ArgumentError,
            "grant is for a run that can go on, and this run " <> status_words(run)
    end

    if opts == [] do
      raise ArgumentError,
            "grant/2 needs steps: with a whole number above 0, " <>
              "or quota: with a number for an effect, as in quota: [notify: 10]"
    end

    Enum.reduce(opts, run, fn
      {:steps, steps}, run when is_integer(steps) and steps > 0 ->
        %{run | limits: Limits.merge(run.limits, run_steps: run.limits.run_steps + steps)}

      {:steps, other}, _run ->
        raise ArgumentError,
              "grant/2 needs steps: with a whole number above 0, got: #{inspect(other)}"

      {:quota, quota}, run ->
        if not (Keyword.keyword?(quota) and quota != []) do
          raise ArgumentError,
                "grant/2 needs quota: with a number for an effect, as in quota: [notify: 10], " <>
                  "got: #{inspect(quota, limit: 5)}"
        end

        Enum.reduce(quota, run, &more/2)
    end)
  end

  defp more({effect, count}, run) do
    cond do
      not is_map_key(run.quotas, effect) and
          Enum.any?(run.program.dialect.effects, &(&1.name == effect)) ->
        raise ArgumentError,
              "the effect #{inspect(effect)} has no quota, so there is nothing to add to"

      not is_map_key(run.quotas, effect) ->
        raise ArgumentError, "this dialect has no effect #{inspect(effect)}"

      not (is_integer(count) and count > 0) ->
        raise ArgumentError,
              "grant/2 adds a whole number above 0 to the quota of #{inspect(effect)}, " <>
                "got: #{inspect(count, limit: 5)}"

      Map.fetch!(run.quotas, effect) + count > Limits.ceiling(:run_steps) ->
        raise ArgumentError,
              "the quota of #{inspect(effect)} is at most #{Limits.ceiling(:run_steps)}"

      true ->
        %{run | quotas: Map.update!(run.quotas, effect, &(&1 + count))}
    end
  end

  @doc ~S"""
  Turns a run into a binary, which `load/3` turns back into the run.

  The binary holds where the run stands, its context, its limits and its counters. It
  does not hold the program. It names the program by its hash, and the host keeps
  programs, with `Ampule.Program.dump/1` or as the text they were compiled from.

  A run that waits can always be written. A run that is paused holds what its script
  was working on at that moment, and a script can hold more than may be written out.
  Then the result is an error with the reason `:state_too_large`, the run is as it
  was, and the host can let it go on to a place where it waits.

  A run that **failed** can be written when it was started with `keep_failed: true`. The
  snapshot then holds where the run stood when it failed, with the report of its error,
  so that somebody can look into it later. It cannot go on. When it held more than may
  be written out, the result is the same error, `:state_too_large`.

  Raises `ArgumentError` for a run that has ended with a value, and for one that failed
  and was not to be kept: nothing is left of them.

  ## Options

  - `:sign`: a key, as a binary. The snapshot then carries a signature (HMAC with
    SHA-256), and `load/3` with `verify:` and the same key refuses a snapshot that
    somebody else made or changed.

  ## Examples

      iex> defmodule MyApp.Desk do
      ...>   use Ampule.Dialect
      ...>   defeffect review(text :: text(max: 1_000)) :: :approved | :rejected, savepoint: true
      ...> end
      iex> source = ~S\"""
      ...> draft = "the plan"
      ...> {draft, review(draft)}
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Desk)
      iex> {:waiting, %Ampule.Request{savepoint: true}, run} = Ampule.run(program)
      iex> {:ok, snapshot} = Ampule.dump(run)
      iex> is_binary(snapshot)
      true
      iex> {:ok, run} = Ampule.load(snapshot, program)
      iex> {:done, {"the plan", :approved}, _run} = Ampule.resume(run, :approved)

      iex> {:ok, program} = Ampule.compile("price = 0\n100 / price", %Ampule.Dialect{})
      iex> {:error, error, run} = Ampule.run(program, keep_failed: true)
      iex> {:ok, snapshot} = Ampule.dump(run)
      iex> {:ok, run} = Ampule.load(snapshot, program)
      iex> run.status
      :failed
      iex> Ampule.where(run) == error.report
      true

  """
  @spec dump(Run.t(), keyword) :: {:ok, binary} | {:error, Error.t()}
  def dump(%Run{} = run, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, sign: nil)

    case Run.kept(run) do
      {:done} ->
        raise ArgumentError,
              "dump is for a run that can go on, or one that failed, and this run has ended"

      {:failed, _report, :not_kept} ->
        raise ArgumentError,
              "dump is for a run that can go on, or one that failed and was started with " <>
                "keep_failed: true, and this run has failed without that"

      _there_is_something ->
        :ok
    end

    case Snapshot.dump(run, key!(opts[:sign], :sign)) do
      {:ok, snapshot} -> {:ok, snapshot}
      :over -> {:error, cannot_be_stored(run)}
    end
  end

  # The report says where the run stands, and has what is wrong with storing it
  # in the place of what is said about the run.
  defp cannot_be_stored(run) do
    parts = run.limits.value_parts

    message =
      if run.status == :failed,
        do: "the run held more than #{parts} parts where it failed, so it cannot be stored",
        else: "the run holds more than #{parts} parts where it stands, so it cannot be stored now"

    report = %{where(run) | kind: :error, message: message, hint: nil, host: nil}
    %Error{reason: :state_too_large, message: message, report: report}
  end

  @doc ~S"""
  Turns a binary that `dump/2` made back into a run.

  The second argument is the program of the run, or a function that is given the hash
  of the program and returns the program or `nil`, for a host that keeps several
  versions of its scripts.

  The run is as it was: it waits for the same request, which is in `run.request`, or
  it is paused at the same place, with the same limits and counters. A run that had
  failed has the status `:failed`. It cannot go on: `where/1` gives the report of its
  error, and `details/2` what it held.

  **Loading is a border.** Whatever the binary holds, `load/3` does not raise and
  makes no atom. Everything is checked before it is used: the form and its version,
  that the program is the one the snapshot was made for, that every place it names
  exists in the program and is of the right kind, that every value is one that a
  script can hold, and that the whole is within its limits.

  What cannot be checked is whether the snapshot is the one that the host stored.
  Whoever can change a stored snapshot can change its values, within those rules, and
  its counters: the steps and the requests that the run has used and may still use.
  A host that keeps snapshots where others can write signs them.

  **The limits of the run** come back as they were stored when the signature of the
  snapshot was checked with `:verify`. Without that, none of the limits on sizes is
  taken above the limits of the program, or those given here as `:limits`: they are
  what protects the memory of the VM, and a snapshot that nobody signed could name
  any. The limit `:run_steps` is a counter of the run, which `grant/2` raises, and
  comes back as it was stored.

  **A struct of the host** is stored by the name of its module and the names of its
  fields, and is loaded as the struct that the host has now. The dialect must still
  expose it, and the function that the dialect names as its `:check` is asked again,
  because the rules of the host may have changed while the run was stored. A struct
  that was stored with other fields than its `defstruct` has now is handed to the
  function that the dialect names as `:upgrade`, as a map of the fields that were
  stored. What that function gives must be the struct as it is now, and goes to the
  script like any value that the host hands over. Without such a function, and for a
  struct that the host does not take, `load/3` gives `{:error, {:invalid_struct, why}}`.
  The name of a field that was stored becomes an atom only when the VM has that atom
  already, so a snapshot cannot make atoms with the names of fields. A struct with a
  stored field of another name is not handed to that function. It is refused in the
  words for any field that the struct does not have now, which do not say whether the
  VM has an atom of that name.

  Raises `ArgumentError` for a mistake of the host, such as a function that returns
  something other than a program or `nil`.

  ## Options

  - `:verify`: the key that the snapshot was signed with. A snapshot without that
    signature is refused with `:bad_signature`, before anything of it is decoded.
  - `:limits`: limits that a run of this program can have and that are above those of
    the program, as for `run/2`. A host that starts runs with `limits:` of their own
    and does not sign its snapshots names the same limits here.
  - `:keep_failed`: `true` to keep what the run holds when it fails, as for `run/2`,
    for a run that was started without that. A run that was started with it has it
    already.

  ## Examples

      iex> defmodule MyApp.Vault do
      ...>   use Ampule.Dialect
      ...>   defeffect wait_for(what :: text(max: 100)) :: text(max: 100)
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|"got " <> wait_for("the key")|, MyApp.Vault)
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:ok, snapshot} = Ampule.dump(run, sign: "a secret of the host")
      iex> programs = fn hash -> if hash == program.hash, do: program end
      iex> {:ok, run} = Ampule.load(snapshot, programs, verify: "a secret of the host")
      iex> run.request.args
      ["the key"]
      iex> {:done, "got it", _run} = Ampule.resume(run, "it")
      iex> Ampule.load(snapshot, program, verify: "another key")
      {:error, :bad_signature}
      iex> Ampule.load("something else", program)
      {:error, :not_a_snapshot}

  """
  @spec load(binary, Program.t() | (binary -> Program.t() | nil), keyword) ::
          {:ok, Run.t()} | {:error, load_error}
  def load(snapshot, program, opts \\ [])
      when is_binary(snapshot) and (is_struct(program, Program) or is_function(program, 1)) and
             is_list(opts) do
    opts = Keyword.validate!(opts, verify: nil, limits: [], keep_failed: false)
    # A mistake in the options is one of the host, whatever the binary holds.
    _checked = Limits.new(opts[:limits])
    keep_failed = keep_failed!(opts[:keep_failed])

    with {:ok, run} <-
           Snapshot.load(snapshot, program, key!(opts[:verify], :verify), opts[:limits]),
         do: {:ok, %{run | keep_failed: run.keep_failed or keep_failed}}
  end

  defp key!(nil, _option), do: nil
  defp key!(key, _option) when is_binary(key) and byte_size(key) > 0, do: key

  defp key!(_other, option),
    do:
      raise(
        ArgumentError,
        "the option #{inspect(option)} takes a key, as a binary that is not empty"
      )

  defp status_words(%Run{status: :paused}), do: "is paused"
  defp status_words(%Run{status: :waiting}), do: "waits for an answer"
  defp status_words(%Run{status: :done}), do: "has ended"
  defp status_words(%Run{status: :failed}), do: "has failed"

  @doc ~S"""
  Says where a run stands.

  For a run that is paused or waits, the report has the place in the script where it
  will go on, the calls that led there and the variables. It is the same kind of report
  as the one in an `Ampule.Error`, and it is the same for a run that was loaded from a
  snapshot. For a run that failed it is the report of its error.

  ## Examples

      iex> source = ~S\"""
      ...> def count(n, limit) do
      ...>   if n < limit, do: count(n + 1, limit), else: n
      ...> end
      ...>
      ...> count(0, 1_000_000)
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, file: "count.amp")
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 3_000)
      iex> report = Ampule.where(run)
      iex> {report.kind, report.at}
      {:paused, %{file: "count.amp", module: nil, line: 2, column: 3, in: "count/2"}}
      iex> report.variables
      [{"n", "333"}, {"limit", "1000000"}]

  `Ampule.Report.format(report, source: source)` gives this text for it:

  ```text
  paused: the steps of this call are used up
      count.amp:2:3: in count/2
        |
      2 |   if n < limit, do: count(n + 1, limit), else: n
        |   ^
      called from the main flow, count.amp:5
      variables there: n = 333, limit = 1000000
  ```
  """
  @spec where(Run.t()) :: Report.t()
  def where(%Run{} = run), do: where(run, Run.kept(run))

  defp where(run, {{:eval, id, env, k, _depth}, _debt}) do
    message =
      if run.steps >= run.limits.run_steps,
        do: "the steps of this run are used up",
        else: "the steps of this call are used up"

    Report.made(run.program, :paused, message, nil, {id, env, k})
  end

  defp where(run, {{:effect, id, _values, env, k, _depth}, _debt}) do
    {name, label} = effect(run.program, id)

    message =
      cond do
        run.steps >= run.limits.run_steps -> "the steps of this run are used up"
        used_up?(run, name) -> "the quota of #{label} is used up"
        true -> "the steps of this call are used up"
      end

    Report.made(run.program, :paused, message, nil, {id, env, k})
  end

  defp where(run, {{state, id, _value, env, k, _depth}, _debt}) when state in [:cont, :back] do
    message =
      if run.steps >= run.limits.run_steps,
        do: "the steps of this run are used up",
        else: "the steps of this call are used up"

    Report.made(run.program, :paused, message, nil, {id, env, k})
  end

  defp where(run, {{:wait, id, env, k, _depth}, _debt}) do
    {_name, label} = effect(run.program, id)

    Report.made(
      run.program,
      :waiting,
      "waiting for the host to answer #{label}",
      nil,
      {id, env, k}
    )
  end

  defp where(_run, {:failed, %Report{} = report, _kept}), do: report
  defp where(_run, {:done}), do: %Report{kind: :done, message: "the run has ended"}

  @doc ~S"""
  Looks into a run: every call that has not returned, with the values of its variables.

  It takes a run that waits or is paused, and one that failed after it was started with
  `keep_failed: true`. The run can come from `Ampule` or be loaded from a snapshot, and
  nothing about it changes. Where `where/1` gives a report, which is small and made to be
  logged, this gives the values themselves. See `Ampule.Run.Details` for what is in them,
  and `Ampule.Run.Details.format/2` for a text of them.

  Gives `{:error, why}` for a run of which nothing is left to look into:

  - `:ended`: it has ended with a value.
  - `:not_kept`: it failed, and was started without `keep_failed: true`. The report of
    its error is all there is.
  - `:too_large`: it failed, and held more parts at that moment than its limit
    `:value_parts` allows, so it could not be kept.

  ## How much there can be

  The values are counted before they are given. Together they have as many parts as the
  limit `:value_parts` of the run allows, from the nearest call outwards, and the
  context can have as many again. A value that does not fit has an
  `Ampule.Run.Details.Mark` in its place, and the others are there as they are. So the
  details can be sent to another process, also those of a paused run that is too large
  for `dump/2`.

  ## Options

  - `:calls`: the most calls to give, 50 when it is not given. `:more_calls` of the
    details says how many there are beyond those.
  - `:hidden`: `true` to give the fields of structs that scripts cannot read as well.
    Without it such a field has a mark in the place of its value.

  ## Examples

      iex> source = ~S\"""
      ...> def count(n, limit) do
      ...>   if n < limit, do: count(n + 1, limit), else: n
      ...> end
      ...>
      ...> names = ["Ada", "Grace"]
      ...> {names, count(0, 1_000_000)}
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, file: "count.amp")
      iex> {:paused, :slice, run} = Ampule.run(program, steps: 3_000)
      iex> {:ok, details} = Ampule.details(run)
      iex> [nearest, main] = details.calls
      iex> {nearest.in, nearest.line, nearest.variables}
      {"count/2", 2, [%{name: "n", value: 332, visible: true}, %{name: "limit", value: 1_000_000, visible: true}]}
      iex> {main.in, main.line, main.variables}
      {"the main flow", 6, [%{name: "names", value: ["Ada", "Grace"], visible: true}]}

      iex> {:ok, program} = Ampule.compile("rate = 21\nrate + nil", %Ampule.Dialect{})
      iex> {:error, _error, run} = Ampule.run(program, keep_failed: true)
      iex> {:ok, details} = Ampule.details(run)
      iex> details.failed_on
      [21, nil]
      iex> {:error, _error, run} = Ampule.run(program)
      iex> Ampule.details(run)
      {:error, :not_kept}

  """
  @spec details(Run.t(), keyword) ::
          {:ok, Details.t()} | {:error, :not_kept | :too_large | :ended}
  def details(%Run{} = run, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, calls: 50, hidden: false)
    most = calls!(opts[:calls])
    hidden = hidden!(opts[:hidden])

    with {:ok, place, failed_on} <- stood(run, Run.kept(run)),
         do: {:ok, Reader.read(run, place, failed_on, where(run), most, hidden)}
  end

  # Where a run stands or stood, and what it failed on.
  defp stood(_run, {:done}), do: {:error, :ended}
  defp stood(_run, {:failed, _report, why}) when is_atom(why), do: {:error, why}

  defp stood(run, {:failed, _report, _state}) do
    # What was kept was written here, or was checked when it was loaded. Should
    # it not be a state all the same, there is nothing to look into.
    with :error <- Snapshot.stood(run), do: {:error, :not_kept}
  end

  defp stood(run, _goes_on), do: {:ok, Run.place(run), []}

  defp calls!(calls) when is_integer(calls) and calls > 0, do: calls

  defp calls!(other) do
    raise ArgumentError,
          "the option :calls takes a whole number above 0, got: #{inspect(other)}"
  end

  defp hidden!(hidden) when is_boolean(hidden), do: hidden

  defp hidden!(other),
    do: raise(ArgumentError, "the option :hidden takes true or false, got: #{inspect(other)}")

  # ------------------------------------------------------------ running

  defp steps!(nil), do: nil
  defp steps!(steps) when is_integer(steps) and steps > 0, do: steps

  defp steps!(other),
    do:
      raise(
        ArgumentError,
        "the option :steps takes a whole number above 0, got: #{inspect(other)}"
      )

  defp paused!(%Run{status: :paused} = run, _what), do: run

  defp paused!(%Run{} = run, what) do
    raise ArgumentError, "#{what} is for a run that is paused, and this run " <> status_words(run)
  end

  # The name of the effect that is called at a node, and its name for messages.
  defp effect(program, id) do
    {name, _params, _defaults, _type, _savepoint, label} = Program.effect(program, id)
    {name, label}
  end

  # Whether a run has asked for an effect as often as it can. Without a quota
  # that is as often as a run can count, which no run comes to by itself.
  defp used_up?(run, name),
    do: Map.get(run.effects, name, 0) >= Map.get(run.quotas, name, Run.most())

  # Two counts bound a call. The steps of the call say when the host gets its
  # process back, and what the last call took beyond them is paid first. The
  # budget is what the run may still use in its whole life.
  defp advance(run, slice) do
    {machine, debt} = Run.kept(run)
    budget = run.limits.run_steps - run.steps
    call = if slice, do: slice - debt, else: budget

    cond do
      budget <= 0 ->
        {:paused, :budget, run}

      call <= 0 ->
        {:paused, :slice, Run.keep(run, :paused, {machine, debt - slice}, run.steps)}

      true ->
        granted = min(call, budget)
        run |> machine(machine, granted) |> finish(run, run.steps + granted)
    end
  end

  defp machine(run, machine, steps) do
    code = Program.code(run.program)
    written = run.program.dialect.limits
    Machine.run(code, run.limits, Run.context(run), machine, steps, written)
  end

  # What a call of the machine gave, with the steps the run has used if the call
  # used all it was given. What the call has left of them is taken off again, and
  # is below zero when its last operation cost more than was left.
  #
  # The result of a script passes the door before the host sees it. Measuring it
  # costs a step for each of its parts.
  defp finish({:done, value, left}, run, steps) do
    steps = steps - left

    case Door.out(value, run.limits.value_parts) do
      {:ok, parts} ->
        {:done, Door.leave(value), Run.keep(run, :done, {:done}, steps + parts)}

      {:error, :sealed} ->
        failed(:result_cannot_leave, [value], last_statement(run), run, steps)

      {:error, :too_large} ->
        parts = run.limits.value_parts
        failed(:result_too_large, [parts], last_statement(run), run, steps + parts)
    end
  end

  # A call that was given fewer steps than the run has left can end at exactly
  # the last step of the run, with a value that has come back for a node. The
  # call is past its own steps there, so the machine started no work with the
  # value. A run that is given all of its steps in one call is not past them at
  # that place, and does the work: it is free, or it is the one operation that
  # takes the run past its steps. So the call goes on with no steps, which is
  # as far as the run in one call comes, and the run stands where that one
  # stands and owes what that one owes. A run ends at the same place whether
  # its steps are given at once or in small calls.
  #
  # The call that goes on is not past the steps of the run when it starts, so
  # it does not come here a second time.
  defp finish({:paused, {:back, _id, _value, _env, _k, _depth} = machine, left}, run, steps)
       when left < 0 and steps - left == run.limits.run_steps,
       do: run |> machine(machine, 0) |> finish(run, steps - left)

  defp finish({:paused, machine, left}, run, steps) do
    run = Run.keep(run, :paused, {machine, -left}, steps - left)
    {:paused, if(run.steps >= run.limits.run_steps, do: :budget, else: :slice), run}
  end

  defp finish({:error, reason, values, place, left}, run, steps),
    do: failed(reason, values, place, run, steps - left)

  # The script calls an effect, and the values of its arguments are there. This
  # is where the request is made, in four steps, and each of them can end it:
  #
  #   1. The quota. A run that has asked as often as it may is paused where it
  #      stands, with the arguments, so that nothing is worked on twice when it
  #      goes on.
  #   2. The arguments are measured and checked against their types, as for a
  #      command, after the defaults of the parameters that the call left out.
  #   3. What the run holds is measured, as large as it is when written out. A
  #      run that waits can be stored and sent, so it must not be larger than
  #      the limit.
  #   4. The request gets the next number of the run.
  #
  # The measuring is charged: a step for every part of the arguments, which are
  # checked against their types as well, and a step for every 4 parts of what
  # the run holds, which are only counted.
  #
  # At a savepoint the run is written out, with its context. The context is the
  # host's, and the script paid nothing for it: with a context of 790 KB a
  # script came to 10,125 savepoints in 200,000 steps, and 7.6 GB were written
  # out. So at a savepoint the context counts as what the run holds, a step for
  # every 4 parts of it.
  defp finish({:effect, id, values, env, k, depth, left}, run, steps) do
    {name, params, defaults, _type, savepoint, label} = Program.effect(run.program, id)
    cap = run.limits.value_parts
    place = {id, env, k}

    if used_up?(run, name) do
      machine = {:effect, id, values, env, k, depth}
      {:paused, {:quota, name}, Run.keep(run, :paused, {machine, max(-left, 0)}, steps - left)}
    else
      arguments = values ++ defaults

      with {:ok, cap_left} <- Command.arguments(params, arguments, cap),
           left = left - (cap - cap_left),
           {:ok, parts} <- Snapshot.measure(env, k, cap) do
        left = left - bsr(parts + written_with(run, savepoint), 2)
        kept = {{:wait, id, env, k, depth}, max(-left, 0)}
        run = Run.wait(run, kept, steps - left, name, Door.leave(arguments), savepoint)
        {:waiting, run.request, run}
      else
        {:error, reason, about, cap_left} ->
          failed(reason, [label | about] ++ [:effect], place, run, steps - left + cap - cap_left)

        :over ->
          failed(:state_too_large, [cap], place, run, steps - left + cap)
      end
    end
  end

  # The parts that a savepoint writes out beside what the run holds.
  defp written_with(run, true), do: run |> Run.context() |> Snapshot.context_parts()
  defp written_with(_run, false), do: 0

  defp failed(reason, values, place, run, steps) do
    {reason, values} = named(reason, values, run.program, place)
    shared = elem(Program.code(run.program), 3)
    message = words(reason, values, run.limits, shared)
    report = Report.made(run.program, :error, message, hint(reason, values, shared), place)
    report = %{report | host: Report.host(reason, values)}
    error = %Error{reason: reason, message: message, report: report}
    {:error, error, ended(run, report, place, Report.failed_on(reason, values), steps)}
  end

  # The run after it failed. Its state is dropped, unless the host asked for it:
  # then it is written out now, and never kept as it is (design 10.9).
  defp ended(run, report, place, failed_on, steps) do
    run = Run.keep(run, :failed, {:failed, report, :not_kept}, steps)

    case run.keep_failed do
      false -> run
      true -> written(run, report, place, failed_on)
      :later -> Run.keep(run, :failed, {:failed, report, {:held, place, failed_on}}, run.steps)
    end
  end

  defp written(run, report, place, failed_on) do
    kept = Snapshot.keep(run, report, place, failed_on)
    Run.keep(run, :failed, {:failed, report, kept}, run.steps)
  end

  @doc false
  # Writes a run that failed and was to be kept later, for the worker of a runner,
  # which has told the error by then. What comes back holds no state any more.
  @spec keep_now(Run.t()) :: Run.t()
  def keep_now(%Run{status: :failed, keep_failed: :later} = run) do
    {:failed, report, {:held, place, failed_on}} = Run.kept(run)
    written(%{run | keep_failed: true}, report, place, failed_on)
  end

  # A call that no clause takes names its function. When that is a function of
  # the library, and the call did not give it a function that it needs, the
  # error says that instead.
  defp named(:no_function_clause, values, program, place) do
    {label, library?} = callee(program, place)

    case library? && Library.no_clause(label, values) do
      {:error, reason, values} -> {reason, values}
      _none -> {:no_function_clause, [label | values]}
    end
  end

  defp named(reason, values, _program, _place), do: {reason, values}

  # The name of the function that a call names, and whether it is a function of
  # the library. A function value has no name.
  defp callee(program, {id, _env, _k}) do
    {nodes, _functions, layout, _vocabulary, _tables} = Program.code(program)
    script_functions = elem(layout, 1)

    case elem(nodes, id) do
      {:call, index, _arguments, _tail?} ->
        {elem(Program.debug(program).labels, index), index >= script_functions}

      _other ->
        {nil, false}
    end
  rescue
    _exception -> {nil, false}
  end

  defp callee(_program, _place), do: {nil, false}

  defp words(reason, values, limits, shared) do
    Report.words(reason, values, limits, shared)
  rescue
    _exception -> Report.words(:internal, [], limits)
  catch
    _kind, _reason -> Report.words(:internal, [], limits)
  end

  defp hint(reason, values, shared) do
    Report.hint(reason, values, shared)
  rescue
    _exception -> nil
  catch
    _kind, _reason -> nil
  end

  # Where a script stands when it has ended: at the last statement of what the
  # run started at, which is the main flow, a block, or the handler that took
  # over. The last frame of the continuation says which, and it is the same
  # frame for as long as a call of the machine lasts.
  defp last_statement(run) do
    {nodes, functions, _library, _names, _tables} = Program.code(run.program)

    {index, k} =
      case List.last(continuation(Run.kept(run))) do
        {:block, index} = frame -> {index, [frame]}
        {:took, index, _wait, _calls, _more} = frame -> {index, [frame]}
        _none -> {0, []}
      end

    {_arity, [{_parameters, nil, body}]} = elem(functions, index)

    case elem(nodes, body) do
      {:seq, ids} -> {elem(ids, tuple_size(ids) - 1), %{}, k}
      _single -> {body, %{}, k}
    end
  end

  defp continuation({{:eval, _id, _env, k, _depth}, _debt}), do: k
  defp continuation({{:wait, _id, _env, k, _depth}, _debt}), do: k
  defp continuation({{:effect, _id, _values, _env, k, _depth}, _debt}), do: k

  defp continuation({{state, _id, _value, _env, k, _depth}, _debt}) when state in [:cont, :back],
    do: k
end
