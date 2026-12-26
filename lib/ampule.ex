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
  > far the work is. What exists is the core, its values and dialects: a script of
  > numbers, text, atoms, lists, tuples, maps, variables, patterns, `if`, `case`, `def`
  > and `fn` can be compiled and run, paused after any number of steps and continued,
  > and every error says where in the script it happened. An application can declare
  > the commands and the context of its own dialect. Effects, stored runs, the library
  > and script modules come with the next milestones.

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

  ## Errors

  A mistake in the text of a script is found by `compile/3` and comes back as a list of
  `Ampule.Diagnostic`. A mistake that shows only while the script runs ends the run with
  an `Ampule.Error`, whose report says where it happened, which calls led there and what
  the variables held. `where/1` gives the same kind of report for a run that is paused.

  A command that raises ends the run with an error too. What it raised is kept in the
  report for the host developer, apart from what the author of the script is shown: see
  `Ampule.Report`.

  No function of this module raises because of something a script does. They raise
  `ArgumentError` for a mistake of the host: an option that does not exist, or
  continuing a run that has ended.
  """

  alias Ampule.Compiler
  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Error
  alias Ampule.Limits
  alias Ampule.Machine
  alias Ampule.Program
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Run
  alias Ampule.Syntax
  alias Ampule.Type

  @typedoc "A dialect: a module that uses `Ampule.Dialect`, or its description."
  @type dialect :: module | Dialect.t()

  @typedoc "The text of a script."
  @type source :: String.t()

  @typedoc ~S"""
  What a call that runs a script returns. The run always comes along.

  - `{:done, value, run}`: the script has ended, and this is its result.
  - `{:paused, :slice, run}`: the steps given to this call with `steps:` are used up.
    `continue/2` goes on.
  - `{:paused, :budget, run}`: the steps for the whole life of the run are used up.
    `grant/2` adds steps, and `continue/2` goes on.
  - `{:error, error, run}`: the run ended with an error and cannot go on.
  """
  @type outcome ::
          {:done, term, Run.t()}
          | {:paused, :slice | :budget, Run.t()}
          | {:error, Error.t(), Run.t()}

  @doc ~S"""
  Compiles the text of a script for a dialect.

  Returns the program, or what is wrong with the script as a list of diagnostics. For
  now the list has one entry, the first mistake.

  ## Options

  - `:file`: the name that diagnostics and reports show for the script.
  - `:limits`: limits that differ from those of the dialect, as for `Ampule.Limits.new/1`.
    They become the limits of the program.

  ## Examples

      iex> {:ok, program} = Ampule.compile("x = 6\nx * 7", %Ampule.Dialect{})
      iex> {:done, 42, _run} = Ampule.run(program)

      iex> {:error, [diagnostic]} = Ampule.compile("spawn(fn -> 1 end)", %Ampule.Dialect{})
      iex> diagnostic.message
      "spawn is not part of the language: a script has one flow and no processes"

  """
  @spec compile(source, dialect, keyword) :: {:ok, Program.t()} | {:error, [Diagnostic.t(), ...]}
  def compile(source, dialect, opts \\ []) when is_binary(source) and is_list(opts) do
    opts = Keyword.validate!(opts, file: nil, limits: [])
    dialect = Dialect.fetch!(dialect)
    dialect = %{dialect | limits: Limits.merge(dialect.limits, opts[:limits])}
    file = opts[:file]

    if not (is_nil(file) or is_binary(file)),
      do: raise(ArgumentError, "the option :file takes a name as text, got: #{inspect(file)}")

    with {:ok, forms} <- Syntax.parse(source, dialect.limits),
         {:ok, %{code: code, debug: debug}} <- Compiler.compile(forms, dialect, dialect.limits) do
      {:ok, Program.new(dialect, file, code, debug)}
    else
      {:error, {at, message, hint}} -> {:error, [diagnostic(at, message, hint, file, source)]}
    end
  end

  defp diagnostic(nil, message, hint, file, _source),
    do: %Diagnostic{message: message, hint: hint, file: file}

  defp diagnostic({line, column}, message, hint, file, source) do
    %Diagnostic{
      message: message,
      hint: hint,
      file: file,
      line: line,
      column: column,
      excerpt: Report.excerpt(source, line)
    }
  end

  @doc ~S"""
  Starts a run of a program and runs it.

  ## Options

  - `:steps`: the most steps this call may take. Without it the call runs until the
    script ends or the budget of the run is used up.
  - `:limits`: limits for this run that differ from those of the program.
  - `:context`: the values that the script reads with `@name`, as a map or a keyword
    list. It has a value for every name that the dialect declares with
    `Ampule.Dialect.context/1`, and no others.

  Raises `ArgumentError` for a context with a name that the dialect does not have, or
  without one that it has. A value that is not what the dialect declares for its name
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
    opts = Keyword.validate!(opts, steps: nil, limits: [], context: %{})
    limits = Limits.merge(program.dialect.limits, opts[:limits])
    steps = steps!(opts[:steps])
    given = given!(program.dialect, opts[:context])
    names = elem(Program.code(program), 3)

    case context(program.dialect.context, given, names, limits, %{}, 0) do
      {:ok, values, parts} ->
        advance(Run.new(program, limits, values, parts), steps)

      {:error, message} ->
        report = %Report{kind: :error, message: message}
        error = %Error{reason: :bad_context, message: message, report: report}
        run = Run.new(program, limits, %{}, 0)
        {:error, error, Run.keep(run, :failed, {:failed, report}, 0)}
    end
  end

  # The context as the host gave it, by name. A name that the dialect does not
  # have, or a missing one, is a mistake in the code of the host.
  defp given!(dialect, given) when is_map(given) or is_list(given) do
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
             "and the host gave #{Render.text(value, 60)}"}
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
  an error here, since nothing of the run is kept that could go on.

  ## Options

  - `:context`: the values that the script reads with `@name`, as for `run/2`.
  - `:dialect`: the dialect of the script. Its context then says which names there are.
  - `:limits`: limits that differ from those of the dialect.
  - `:file`: the name that diagnostics and reports show for the script.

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

  """
  @spec eval(source, keyword) :: {:ok, term} | {:error, Error.t() | [Diagnostic.t(), ...]}
  def eval(source, opts \\ []) when is_binary(source) and is_list(opts) do
    opts = Keyword.validate!(opts, context: %{}, dialect: nil, limits: [], file: nil)

    dialect =
      case opts[:dialect] do
        nil -> %Dialect{context: for({name, _value} <- pairs!(opts[:context]), do: {name, :any})}
        dialect -> dialect
      end

    with {:ok, program} <- compile(source, dialect, file: opts[:file], limits: opts[:limits]) do
      case run(program, context: opts[:context]) do
        {:done, value, _run} -> {:ok, value}
        {:error, error, _run} -> {:error, error}
        {:paused, _why, run} -> {:error, out_of_steps(run)}
      end
    end
  end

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

  @doc ~S"""
  Lets a paused run go on.

  Raises `ArgumentError` for a run that has ended.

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
  Adds steps to the budget of a paused run.

  It changes the limit `:run_steps` of this run and nothing else: `continue/2` lets the
  run go on. Raises `ArgumentError` for a run that has ended.

  ## Options

  - `:steps`: the number of steps to add. Required.

  ## Examples

      iex> {:ok, program} = Ampule.compile("def loop(n), do: loop(n + 1)\nloop(0)", %Ampule.Dialect{})
      iex> {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 100])
      iex> run = Ampule.grant(run, steps: 50)
      iex> run.limits.run_steps
      150
      iex> {:paused, :budget, run} = Ampule.continue(run)
      iex> run.steps
      150

  """
  @spec grant(Run.t(), keyword) :: Run.t()
  def grant(%Run{} = run, opts) when is_list(opts) do
    opts = Keyword.validate!(opts, [:steps])
    run = paused!(run, "grant")

    case opts[:steps] do
      steps when is_integer(steps) and steps > 0 ->
        %{run | limits: %{run.limits | run_steps: run.limits.run_steps + steps}}

      other ->
        raise ArgumentError,
              "grant/2 needs steps: with a whole number above 0, got: #{inspect(other)}"
    end
  end

  @doc ~S"""
  Says where a run stands.

  For a paused run the report has the place in the script where it will go on, the calls
  that led there and the variables. It is the same kind of report as the one in an
  `Ampule.Error`. For a run that failed it is the report of its error.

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
      {:paused, %{file: "count.amp", line: 2, column: 3, in: "count/2"}}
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

    report(run.program, :paused, message, nil, {id, env, k})
  end

  defp where(_run, {:failed, %Report{} = report}), do: report
  defp where(_run, {:done}), do: %Report{kind: :done, message: "the run has ended"}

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

  defp paused!(%Run{status: status}, what) do
    raise ArgumentError,
          "#{what} is for a run that is paused, and this run has " <>
            if(status == :done, do: "ended", else: "failed")
  end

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
        code = Program.code(run.program)
        result = Machine.run(code, run.limits, Run.context(run), machine, granted)
        finish(result, run, run.steps + granted)
    end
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
        {:done, value, Run.keep(run, :done, {:done}, steps + parts)}

      {:error, :sealed} ->
        failed(:result_cannot_leave, [value], last_statement(run.program), run, steps)

      {:error, :too_large} ->
        parts = run.limits.value_parts
        failed(:result_too_large, [parts], last_statement(run.program), run, steps + parts)
    end
  end

  defp finish({:paused, machine, left}, run, steps) do
    run = Run.keep(run, :paused, {machine, -left}, steps - left)
    {:paused, if(run.steps >= run.limits.run_steps, do: :budget, else: :slice), run}
  end

  defp finish({:error, reason, values, place, left}, run, steps),
    do: failed(reason, values, place, run, steps - left)

  defp failed(reason, values, place, run, steps) do
    message = words(reason, values, run.limits)
    report = report(run.program, :error, message, hint(reason, values), place)
    report = %{report | host: Report.host(reason, values)}
    error = %Error{reason: reason, message: message, report: report}
    {:error, error, Run.keep(run, :failed, {:failed, report}, steps)}
  end

  # A report is made from what a script left behind. Should making it fail, the
  # failure stays in here, because an exception would carry values of the script
  # with it in its stack trace. The report then has no place.
  defp report(program, kind, message, hint, place) do
    Report.build(program, kind, message, hint, place)
  rescue
    _exception -> %Report{kind: kind, message: message}
  catch
    _kind, _reason -> %Report{kind: kind, message: message}
  end

  defp words(reason, values, limits) do
    Report.words(reason, values, limits)
  rescue
    _exception -> Report.words(:internal, [], limits)
  catch
    _kind, _reason -> Report.words(:internal, [], limits)
  end

  defp hint(reason, values) do
    Report.hint(reason, values)
  rescue
    _exception -> nil
  catch
    _kind, _reason -> nil
  end

  # Where a script stands when it has ended: at its last statement.
  defp last_statement(program) do
    {nodes, functions, main, _names} = Program.code(program)
    {0, [{[], nil, body}]} = elem(functions, main)

    case elem(nodes, body) do
      {:seq, ids} -> {elem(ids, tuple_size(ids) - 1), %{}, []}
      _single -> {body, %{}, []}
    end
  end
end
