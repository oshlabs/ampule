defmodule Ampule.Dialect do
  @moduledoc ~S"""
  A dialect: what scripts written in it can say.

  A dialect is a module that says `use Ampule.Dialect` and then declares its parts.
  That module is all a host writes to get a language of its own:

      iex> defmodule MyShop.Pricing do
      ...>   use Ampule.Dialect
      ...>
      ...>   context price: 0..1_000_000, customer: text
      ...>
      ...>   @doc "The amount with tax, in cents."
      ...>   defcommand with_tax(amount :: 0..1_000_000, rate :: 0..100) :: integer do
      ...>     amount + div(amount * rate, 100)
      ...>   end
      ...> end
      iex> source = ~S\"""
      ...> total = with_tax(@price, 21)
      ...> "#{@customer} pays #{total}"
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyShop.Pricing)
      iex> {:done, text, _run} = Ampule.run(program, context: %{price: 1_000, customer: "ada"})
      iex> text
      "ada pays 1210"

  A script of this dialect can read `@price` and `@customer`, call `with_tax`, and use
  the base language. Nothing else exists for it.

  ## Declarations

  | Declaration | Says |
  |---|---|
  | `defcommand/3` | a function of the host that scripts can call |
  | `defeffect/2` | something the host does for a script while the script waits |
  | `context/1` | the values a script can read with `@name` |
  | `vocabulary/1` | atoms of the host that appear in none of the above |

  Events, entries and structs are not built yet.

  A command and an effect look alike in a script: both are called like a function.
  They differ in who does the work. A command is a function that runs inside the
  interpreter and gives its result at once. An effect has no code in the dialect: the
  run stops, the host is handed a request, and the run goes on when the host answers
  it, be that a millisecond or a month later.

  ## Types

  The parameters and the result of a command, the parameters and the answer of an
  effect and the values of the context have types. Ampule checks every value against
  its type on the way into the host and on the way out of it, so the code of the host
  is handed what a signature says.

  | Type | Accepts |
  |---|---|
  | `any` | any value that a script can hold, except a function |
  | `lo..hi` | a whole number in that range |
  | `integer` | any whole number. For results and the context, not for parameters. |
  | `float` | a float |
  | `boolean`, `nil`, `:name` | these atoms |
  | `atom` | any atom: one of the vocabulary, or one that the script made up |
  | `text`, `text(max: n)` | a text, of at most `n` bytes. As in Elixir, a text is a binary. |
  | `[type]` | a list of values of that type |
  | `[name: type, ...]` | options: a keyword list with only these keys, each at most once, each optional |
  | `{type, type}` | a tuple |
  | `map`, `%{name: type}` | any map, or a map that has at least these keys |
  | `a \| b` | a value that either type accepts |

  A list written with names, such as `[retry: 0..5]`, is always read as options. Elixir
  reads `[{:retry, 0..5}]` as the same text, so that is options as well.

  **A parameter that is a whole number gives its range.** `integer` without a range is
  refused when the dialect is compiled. A number from a script that reaches host code
  as a size or a count is the easiest way to make that code allocate without bound,
  and the range is the one check that cannot be forgotten this way. The rule covers the
  numbers that a signature shows. A whole number inside `any`, `map` or `[any]` has no
  range, and a command that uses such a number as a size has to check it itself.

  A value of type `atom` reaches host code as an Elixir atom when its name is in the
  vocabulary, and as an `Ampule.Symbol` when the script made the name up.

  ## Vocabulary

  The vocabulary is the list of the atoms that the host code of a dialect uses. A name
  in it is the Elixir atom inside a script and when it comes out of one. Any other
  name is a script atom, which the host sees as an `Ampule.Symbol`. Every vocabulary
  has `nil`, `true`, `false`, `:ok` and `:error`.

  The vocabulary is derived, so that nothing is typed twice: it has the atoms that are
  written in the types of the commands, the effects and the context, and those that
  the dialect lists with `vocabulary/1`.

  ## Options

  The options of `use Ampule.Dialect` choose the parts of the base language and the
  limits.

      use Ampule.Dialect                                   # the default set
      use Ampule.Dialect, enable: [:regex]                 # the default set and more
      use Ampule.Dialect, features: [:if, :case, :pipe]    # exactly these
      use Ampule.Dialect, limits: [run_steps: 10_000]      # limits of its runs
      use Ampule.Dialect, atoms: :declared                 # only atoms of the vocabulary

  | Feature | Constructs | By default |
  |---|---|---|
  | `:if` | `if`, `unless` and `cond` | on |
  | `:case` | `case` | on |
  | `:with` | `with` | on |
  | `:pipe` | `\|>` | on |
  | `:fn` | `fn` and `&` | on |
  | `:def` | `def` and `defp` | on |
  | `:import` | script modules | on |
  | `:raise` | `raise` | on |
  | `:regex` | `~r` and `=~` | off |
  | `:bits` | `<<...>>`, as a value and as a pattern | off |

  Values, variables, `=`, patterns and guards, the operators, ranges, calls of commands
  and effects and the context are always there. So are the functions of the language,
  which a guard can use as well: `abs`, `div`, `rem`, `length`, `hd`, `tl`, `elem`,
  `tuple_size`, `map_size`, `byte_size`, `is_map_key`, and the tests `is_integer`,
  `is_float`, `is_number`, `is_binary`, `is_atom`, `is_boolean`, `is_nil`, `is_list`,
  `is_tuple`, `is_map` and `is_function`. A command cannot have one of their names. Of
  the features in the table, `:import` and `:regex` have nothing behind them yet.

  The bit syntax is for dialects whose scripts take bytes apart, such as the frames of
  a protocol. It is off unless a dialect asks for it, because most scripts have no use
  for it. Switched on, it stays inside the limits like everything else: the size of
  what `<<...>>` makes is known and checked before a byte of it is made.

  A dialect without `:fn` and `:def` has no way to repeat anything, so every script
  in it ends.

  With `atoms: :declared` a script cannot make up atoms: an atom that is not in the
  vocabulary is refused when the script is compiled.

  ## What the module gets

  - Each command is an ordinary function of the module, with its `@doc` and a `@spec`
    made from its signature, so it can be called and tested from Elixir.
  - An effect leaves no function behind: the host answers it where it runs the script.
  - `reference/1` gives a reference of the dialect for script authors. The same text is
    added to the documentation of the module.
  - `locals_without_parens/1` gives the names for the formatter.

  ## What stays the part of the host

  Ampule checks what the code of the host is handed and what it gives back. It cannot
  see what that code does with a value, so these points stay with whoever writes a
  dialect and the host around it:

  - **Every argument was chosen by the author of the script.** Putting one into an SQL
    statement, a shell command, a file path or a URL needs the same care as any input
    from outside.
  - **A command is quick and does not wait.** It runs inside the call of `Ampule.run/2`,
    between two steps of the script, and nothing can stop it. A command that does heavy
    work says so with `cost:`.
  - **A name that a script made up is never turned into an atom.** `String.to_atom/1` on
    the name of an `Ampule.Symbol` brings back what script atoms are there to prevent.
  - **Nothing that grows with the values of scripts is kept without a bound,** such as
    a cache or a table with a key that came from a script.
  - **A command that raises ends the run.** A failure that a script should be able to
    handle is a result, such as `{:error, reason}`.
  - **An effect can be asked for twice.** A run that starts again from a stored state
    repeats the requests it made after that state was stored. The host uses the number
    of the request to notice, or performs effects that do no harm when repeated. An
    effect that must not happen twice is declared with `savepoint: true`.
  - **An effect that costs money or reaches people has a quota.**

  ## The description

  The declarations make an `%Ampule.Dialect{}`, which the module returns from
  `__dialect__/0`. `Ampule.compile/3` takes the module or the description. The bare
  language is `%Ampule.Dialect{}` with nothing changed, and a description can be
  written by hand:

      iex> dialect = %Ampule.Dialect{features: [:if, :case], vocabulary: [:busy]}
      iex> {:ok, program} = Ampule.compile("if true, do: [:busy, :later]", dialect)
      iex> {:done, value, _run} = Ampule.run(program)
      iex> value
      [:busy, %Ampule.Symbol{name: "later"}]
      iex> {:error, [diagnostic]} = Ampule.compile("double = fn x -> x * 2 end", dialect)
      iex> diagnostic.message
      "fn is switched off in this dialect"

  """

  alias Ampule.Compiler
  alias Ampule.Door
  alias Ampule.Library
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Type

  @default_features [:if, :case, :with, :pipe, :fn, :def, :import, :raise]
  @features @default_features ++ [:regex, :bits]

  @base_vocabulary [nil, true, false, :ok, :error]

  @constructs %{
    if: "`if`, `unless`, `cond`",
    case: "`case`",
    with: "`with`",
    pipe: "`|>`",
    fn: "`fn`, `&`",
    def: "`def` and `defp`",
    import: "script modules",
    raise: "`raise`",
    regex: "`~r` and `=~`",
    bits: "`<<>>`"
  }

  defstruct module: nil,
            features: @default_features,
            library: :all,
            atoms: :any,
            limits: %Limits{},
            vocabulary: [],
            context: [],
            commands: [],
            effects: []

  @typedoc "A part of the base language that a dialect can switch on or off."
  @type feature :: :if | :case | :with | :pipe | :fn | :def | :import | :raise | :regex | :bits

  @typedoc ~S"""
  A type of a signature, in the form the declarations give it.

  A host must not rely on that form. `reference/1` shows every type as it is written.
  """
  @type type :: atom | tuple

  @typedoc ~S"""
  A command: its name, its parameters with their types, the type of its result, the
  steps a call costs on top of the size of its arguments and its result, its `@doc`,
  and the module that has the function.
  """
  @type command :: %{
          name: atom,
          params: [{atom, type}],
          result: type,
          cost: non_neg_integer,
          doc: String.t() | nil,
          module: module
        }

  @typedoc ~S"""
  An effect: its name, its parameters with their types, the values of the parameters
  that have a default, the type of the answer, how often one run can ask for it
  (`nil` for no limit), whether a run is stored when it waits there, and its `@doc`.
  """
  @type effect :: %{
          name: atom,
          params: [{atom, type}],
          defaults: keyword,
          result: type,
          quota: pos_integer | nil,
          savepoint: boolean,
          doc: String.t() | nil
        }

  @typedoc ~S"""
  The description of a dialect.

  - `:module`: the module that declares it, or `nil` for a description written by hand.
  - `:features`: the parts of the base language that are switched on.
  - `:library`: `:all` when a script can call the whole library, or the names of the
    modules of `Ampule.Library` that it can call, as a script writes them.
  - `:atoms`: `:any` when a script can make up atoms, `:declared` when it can use only
    those of the vocabulary.
  - `:limits`: the limits of its scripts and their runs.
  - `:vocabulary`: the atoms of the host. A dialect module lists all of them here, those
    of its types included.
  - `:context`: the names a script can read with `@name`, each with its type.
  - `:commands`: the functions of the host that a script can call.
  - `:effects`: what the host does for a script while the script waits.
  """
  @type t :: %__MODULE__{
          module: module | nil,
          features: [feature],
          library: :all | [String.t()],
          atoms: :any | :declared,
          limits: Limits.t(),
          vocabulary: [atom],
          context: [{atom, type}],
          commands: [command],
          effects: [effect]
        }

  # ------------------------------------------------------------ the declarations

  @doc ~S"""
  Makes a module a dialect.

  See the section Options of the module documentation.
  """
  defmacro __using__(options) do
    quote do
      import Ampule.Dialect,
        only: [
          defcommand: 2,
          defcommand: 3,
          defeffect: 1,
          defeffect: 2,
          context: 1,
          vocabulary: 1
        ]

      Module.register_attribute(__MODULE__, :ampule_commands, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_effects, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_context, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_vocabulary, accumulate: true)

      @ampule_options unquote(options)
      @before_compile Ampule.Dialect
    end
  end

  @doc ~S"""
  Declares a command: a function of the host that scripts can call.

      @doc "Repeats a text."
      defcommand repeat(piece :: text(max: 1_000), times :: 0..100) :: text do
        String.duplicate(piece, times)
      end

  A command computes a result from its arguments. It runs inside the interpreter,
  between two steps of the script, so it must be quick and must not wait.

  What Ampule does around the body:

  - **Before the body runs,** every argument is measured and checked against its type.
    An argument that is refused is an error of the script at the place of the call, and
    the body does not run.
  - **After the body,** the result is taken into the script: only plain data gets
    through, sizes and whole numbers are checked, every atom is put into its form, and
    the result is checked against its type.
  - **A command that raises, throws or exits** ends the run with `the command failed
    inside the host application`. What was raised is kept for the host developer only,
    in the `:host` part of the `Ampule.Report`.
  - **A call costs steps:** one, and one for every part of the arguments and of the
    result. A command that does heavy work says so with `cost:`.

  Every parameter has a type, and a parameter that is a whole number gives its range.
  The types are listed in the module documentation.

  ## Options

  - `:cost`: steps that every call costs on top. A whole number, 0 by default.

  ## Examples

      iex> defmodule MyApp.Texts do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "Repeats a text."
      ...>   defcommand repeat(piece :: text(max: 1_000), times :: 0..100) :: text, cost: 10 do
      ...>     String.duplicate(piece, times)
      ...>   end
      ...> end
      iex> MyApp.Texts.repeat("ab", 2)
      "abab"
      iex> Ampule.eval(~S|repeat("ab", 3)|, dialect: MyApp.Texts)
      {:ok, "ababab"}
      iex> {:error, error} = Ampule.eval(~S|repeat("ab", 300)|, dialect: MyApp.Texts)
      iex> error.message
      "repeat/2: times must be a whole number from 0 to 100, but this is 300"

  """
  defmacro defcommand(signature, options \\ [], body) do
    {name, params, result} = signature!(signature, :command, __CALLER__)

    # With do: after a comma, the options and the body arrive as one list.
    {body, options} =
      if Keyword.keyword?(body) and Keyword.keyword?(options) do
        {body, more} = Keyword.split(body, [:do, :rescue, :catch, :else, :after])
        {body, options ++ more}
      else
        {body, options}
      end

    cost = cost!(options, name, params, __CALLER__)

    if not (Keyword.keyword?(body) and Keyword.has_key?(body, :do)) do
      fail!(__CALLER__, "#{name}/#{length(params)}: a command has a body, as in do ... end")
    end

    typed = for {param, type, _variable, _default} <- params, do: {param, type}
    variables = for {_param, _type, variable, _default} <- params, do: variable
    specs = for {_param, type, _variable, _default} <- params, do: Type.spec(type, :from_script)

    quote do
      @ampule_commands {unquote(name), unquote(Macro.escape(typed)),
                        unquote(Macro.escape(result)), unquote(cost),
                        Ampule.Dialect.__doc__(__MODULE__), unquote(__CALLER__.line)}

      @spec unquote(name)(unquote_splicing(specs)) :: unquote(Type.spec(result, :from_host))
      def unquote(name)(unquote_splicing(variables)), unquote(body)
    end
  end

  @doc ~S"""
  Declares an effect: something the host does for a script while the script waits.

      @doc "Sends a message to somebody."
      defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 50

  An effect has no body. When a script calls one, its run stops, and the host is handed
  an `Ampule.Request` with the name of the effect and the arguments. The host does
  what the effect stands for, in whatever way it likes, and gives the answer to
  `Ampule.resume/3`. The call in the script then has that answer as its value. So the
  same dialect can be run by a production host, by a test with fixed answers, and by
  a notebook in which a person clicks the answers.

  What Ampule does around it:

  - **Before the request is made,** every argument is measured and checked against its
    type, as for a command.
  - **When the host answers,** the answer is taken into the script like the result of a
    command, and is checked against the type that the effect declares. An answer
    that is refused ends the run.
  - **A parameter can have a default,** written with `\\` as in Elixir. The parameters
    with a default are the last ones, and the request always has every argument.

  ## Options

  - `:quota`: how often one run can ask for this effect. A run that asks once more
    pauses with `{:quota, name}`, and `Ampule.grant/2` can raise the quota of that run.
    Without the option, only the steps of the run limit it.
  - `:savepoint`: `true` says that a run is to be stored when it waits here, before
    the host does what the effect stands for. The request carries the word, and the
    host does the storing, with `Ampule.dump/2`. `false` by default.

  ## Examples

      iex> defmodule MyApp.Mail do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "Sends a message to somebody."
      ...>   defeffect notify(to :: text(max: 200), message :: text(max: 2_000) \\ "hello") :: :ok,
      ...>     quota: 50
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|notify("ada")|, MyApp.Mail)
      iex> {:waiting, request, run} = Ampule.run(program)
      iex> request
      %Ampule.Request{id: 1, effect: :notify, args: ["ada", "hello"], savepoint: false}
      iex> {:done, :ok, _run} = Ampule.resume(run, :ok)

  """
  defmacro defeffect(signature, options \\ []) do
    {name, params, result} = signature!(signature, :effect, __CALLER__)
    {quota, savepoint} = effect_options!(options, name, params, __CALLER__)

    typed = for {param, type, _variable, _default} <- params, do: {param, type}
    defaults = for {param, _type, _variable, {:default, value}} <- params, do: {param, value}

    quote do
      @ampule_effects {unquote(name), unquote(Macro.escape(typed)),
                       unquote(Macro.escape(defaults)), unquote(Macro.escape(result)),
                       unquote(quota), unquote(savepoint), Ampule.Dialect.__doc__(__MODULE__),
                       unquote(__CALLER__.line)}

      # An effect leaves no function behind that would take the @doc.
      Module.delete_attribute(__MODULE__, :doc)
    end
  end

  @doc ~S"""
  Declares the context: the values that the host gives a run when it starts.

      context caller: text, destination: text(max: 64), attempts: 0..10

  A script reads them with `@caller`. They are checked against their types when the run
  starts, a script cannot change them, and they are part of the state of the run.
  `Ampule.run/2` takes them with its option `:context`, and needs a value for every
  name.

  ## Examples

      iex> defmodule MyApp.Greeting do
      ...>   use Ampule.Dialect
      ...>   context name: text(max: 40), visits: 0..1_000
      ...> end
      iex> Ampule.eval(~S|"hello #{@name}, visit #{@visits + 1}"|,
      ...>   dialect: MyApp.Greeting,
      ...>   context: %{name: "ada", visits: 2}
      ...> )
      {:ok, "hello ada, visit 3"}
      iex> {:error, [diagnostic]} = Ampule.eval("@nmae", dialect: MyApp.Greeting)
      iex> {diagnostic.message, diagnostic.hint}
      {"the context of this dialect has no @nmae", "did you mean @name?"}

  """
  defmacro context(values) do
    values = context!(values, __CALLER__)

    quote do
      @ampule_context unquote(Macro.escape(values))
    end
  end

  @doc ~S"""
  Lists atoms of the host that appear in no type of the dialect.

      vocabulary [:udp, :tcp, :tls]

  The atoms that are written in the types of the commands and of the context are in
  the vocabulary already. This declaration is for the others that host code compares
  with: an atom inside a value of type `any` or `atom`, for instance.

  A host atom that is missing from the vocabulary does not break anything that Ampule
  promises, and it gives a confusing error: the atom comes back from a script as an
  `Ampule.Symbol`, and host code that compares it with the Elixir atom finds no match.

  ## Examples

      iex> defmodule MyApp.Transport do
      ...>   use Ampule.Dialect
      ...>   vocabulary [:udp, :tcp]
      ...>
      ...>   defcommand secure?(transport :: atom) :: boolean do
      ...>     transport == :tls
      ...>   end
      ...> end
      iex> Ampule.eval("[:tcp, :tls]", dialect: MyApp.Transport)
      {:ok, [:tcp, %Ampule.Symbol{name: "tls"}]}
      iex> Ampule.eval("secure?(:tls)", dialect: MyApp.Transport)
      {:ok, false}

  `:tls` is not in the vocabulary, so the command was handed a script atom, and its
  comparison with the Elixir atom was false.
  """
  defmacro vocabulary(atoms) do
    quote do
      @ampule_vocabulary unquote(atoms)
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    module = env.module

    dialect =
      build!(
        module,
        Module.get_attribute(module, :ampule_options),
        module |> Module.get_attribute(:ampule_commands) |> Enum.reverse(),
        module |> Module.get_attribute(:ampule_effects) |> Enum.reverse(),
        module |> Module.get_attribute(:ampule_context) |> Enum.reverse() |> Enum.concat(),
        module |> Module.get_attribute(:ampule_vocabulary) |> Enum.reverse(),
        env
      )

    document(module, dialect, env)

    quote do
      @doc false
      @spec __dialect__() :: Ampule.Dialect.t()
      def __dialect__, do: unquote(Macro.escape(dialect))
    end
  end

  @doc false
  # The text of the @doc that stands before a declaration.
  @spec __doc__(module) :: String.t() | nil
  def __doc__(module) do
    case Module.get_attribute(module, :doc) do
      {_line, text} when is_binary(text) -> text
      _none -> nil
    end
  end

  # ------------------------------------------------------------ signatures

  @spec fail!(Macro.Env.t(), String.t()) :: no_return
  defp fail!(env, message), do: fail!(env.file, env.line, message)

  @spec fail!(String.t(), non_neg_integer, String.t()) :: no_return
  defp fail!(file, line, message),
    do: raise(CompileError, file: file, line: line, description: message)

  # name(parameter :: type, ...) :: type
  defp signature!({:"::", _meta, [{name, _, params}, result]}, kind, env)
       when is_atom(name) and (is_list(params) or is_atom(params)) do
    params = if is_list(params), do: params, else: []
    label = "#{name}/#{length(params)}"

    if Compiler.word?(Atom.to_string(name), length(params)) do
      fail!(env, "#{a(kind)} cannot have the name #{name}, which is a word of the language")
    end

    params = Enum.map(params, &param!(&1, kind, label, env))
    names = for {param, _type, _variable, _default} <- params, do: param

    if names != Enum.uniq(names),
      do: fail!(env, "#{label}: two parameters have the same name")

    # A call with fewer arguments leaves out the last parameters, so those are
    # the ones that can have a default.
    {_required, optional} = Enum.split_while(params, &(elem(&1, 3) == :none))

    if Enum.any?(optional, &(elem(&1, 3) == :none)) do
      fail!(env, "#{label}: the parameters with a default are the last ones")
    end

    result_name = if kind == :command, do: "the result", else: "the answer"
    {name, params, type!(result, "#{label}: #{result_name}", env)}
  end

  defp signature!({name, _meta, params}, kind, env)
       when is_atom(name) and (is_list(params) or is_atom(params)) do
    arity = if is_list(params), do: length(params), else: 0

    fail!(
      env,
      case kind do
        :command ->
          "#{name}/#{arity}: a command says what it gives, " <>
            "as in defcommand #{name}(...) :: text do"

        :effect ->
          "#{name}/#{arity}: an effect says what the host answers, " <>
            "as in defeffect #{name}(...) :: :ok"
      end
    )
  end

  defp signature!(_other, :command, env) do
    fail!(
      env,
      "a command is declared with its name, its parameters and its result, as in " <>
        "defcommand repeat(piece :: text, times :: 0..100) :: text do"
    )
  end

  defp signature!(_other, :effect, env) do
    fail!(
      env,
      "an effect is declared with its name, its parameters and the answer of the host, " <>
        "as in defeffect notify(to :: text, message :: text) :: :ok"
    )
  end

  defp a(:command), do: "a command"
  defp a(:effect), do: "an effect"

  defp param!({:"::", _meta, [{param, _, context} = variable, type]}, _kind, label, env)
       when is_atom(param) and is_atom(context) do
    type = type!(type, "#{label}: #{param}", env)

    if Type.unranged?(type),
      do: fail!(env, "#{label}: give a range for #{param}, for example 0..10_000")

    {param, type, variable, :none}
  end

  defp param!({:\\, _meta, _}, :command, label, env),
    do: fail!(env, "#{label}: a parameter of a command has no default")

  # name :: type \\ value. The value is one that is written out, and is checked
  # against the type when the vocabulary of the dialect is known.
  defp param!({:\\, _meta, [typed, default]}, :effect, label, env) do
    {param, type, variable, :none} = param!(typed, :effect, label, env)

    if not Macro.quoted_literal?(default) do
      fail!(
        env,
        "#{label}: the default of #{param} is a value that is written out, as in #{param} :: text \\\\ \"\""
      )
    end

    {value, _binding} = Code.eval_quoted(default, [], env)
    {param, type, variable, {:default, value}}
  end

  defp param!({param, _meta, context}, _kind, label, env)
       when is_atom(param) and is_atom(context) do
    fail!(
      env,
      "#{label}: give #{param} a type, as in #{param} :: text. " <>
        "A parameter that takes anything says so with any"
    )
  end

  defp param!(_other, _kind, label, env),
    do: fail!(env, "#{label}: a parameter is written as name :: type")

  defp type!(quoted, what, env) do
    case Type.parse(quoted) do
      {:ok, type} -> type
      {:error, message} -> fail!(env, "#{what}: #{message}")
    end
  end

  defp cost!(options, name, params, env) do
    case options do
      [] ->
        0

      [cost: cost] when is_integer(cost) and cost >= 0 ->
        cost

      _other ->
        fail!(
          env,
          "#{name}/#{length(params)}: the one option of a command is cost: " <>
            "with a whole number of steps, as in cost: 50"
        )
    end
  end

  defp effect_options!(options, name, params, env) do
    label = "#{name}/#{length(params)}"

    if not (Keyword.keyword?(options) and Keyword.keys(options) -- [:quota, :savepoint] == []) do
      fail!(
        env,
        "#{label}: the options of an effect are quota: with a whole number above 0 " <>
          "and savepoint: with true or false"
      )
    end

    quota = Keyword.get(options, :quota)
    savepoint = Keyword.get(options, :savepoint, false)

    if not (is_nil(quota) or
              (is_integer(quota) and quota > 0 and quota <= Limits.ceiling(:run_steps))) do
      fail!(env, "#{label}: quota: takes a whole number above 0, as in quota: 50")
    end

    if not is_boolean(savepoint),
      do: fail!(env, "#{label}: savepoint: takes true or false")

    {quota, savepoint}
  end

  defp context!(values, env) do
    if not (is_list(values) and values != [] and Keyword.keyword?(values)) do
      fail!(env, "the context is declared as names with types, as in context caller: text")
    end

    for {name, type} <- values do
      if not readable?(Atom.to_string(name)) do
        fail!(
          env,
          "#{inspect(name)} cannot be a name of the context: a script reads it as @name, " <>
            "so it is written like a variable"
        )
      end

      {name, type!(type, "context #{name}", env)}
    end
  end

  # A name that a script can write after @.
  defp readable?(<<first, rest::binary>>) when first in ?a..?z or first == ?_,
    do: readable_rest?(rest)

  defp readable?(_name), do: false

  defp readable_rest?(<<>>), do: true
  defp readable_rest?(<<last>>) when last in [??, ?!], do: true

  defp readable_rest?(<<character, rest::binary>>)
       when character in ?a..?z or character in ?A..?Z or character in ?0..?9 or
              character == ?_,
       do: readable_rest?(rest)

  defp readable_rest?(_rest), do: false

  # ------------------------------------------------------------ the description

  @doc false
  # The description of a dialect module, from what its declarations left behind.
  @spec build!(module, term, [tuple], [tuple], [{atom, type}], [term], Macro.Env.t()) :: t
  def build!(module, options, commands, effects, context, vocabulary, %Macro.Env{} = env) do
    options = options!(options, env)
    once!(commands, effects, context, env)
    listed = listed!(vocabulary, env)

    dialect = %__MODULE__{
      module: module,
      features: options.features,
      library: options.library,
      atoms: options.atoms,
      limits: options.limits,
      context: context,
      commands:
        for {name, params, result, cost, doc, _line} <- commands do
          %{name: name, params: params, result: result, cost: cost, doc: doc, module: module}
        end,
      effects:
        for {name, params, defaults, result, quota, savepoint, doc, _line} <- effects do
          %{
            name: name,
            params: params,
            defaults: defaults,
            result: result,
            quota: quota,
            savepoint: savepoint,
            doc: doc
          }
        end
    }

    known = Enum.uniq(listed ++ type_atoms(dialect)) -- @base_vocabulary
    dialect = %{dialect | vocabulary: Enum.sort(known)}
    defaults!(effects, dialect, env)
    dialect
  end

  # Every command, effect and name of the context is declared once.
  defp once!(commands, effects, context, env) do
    called =
      for {name, params, _result, _cost, _doc, line} <- commands,
          do: {{name, length(params)}, line}

    twice!(called, env, fn {name, arity} -> "the command #{name}/#{arity} is declared twice" end)

    # An effect with a default can be called with fewer arguments, so it takes
    # its name with each of those numbers.
    asked =
      for {name, params, defaults, _result, _quota, _savepoint, _doc, line} <- effects,
          arity <- (length(params) - length(defaults))..length(params),
          do: {{name, arity}, line}

    twice!(asked, env, fn {name, arity} -> "the effect #{name}/#{arity} is declared twice" end)

    twice!(Enum.sort_by(called ++ asked, &elem(&1, 1)), env, fn {name, arity} ->
      "#{name}/#{arity} is declared as a command and as an effect"
    end)

    twice!(for({name, _type} <- context, do: {name, env.line}), env, fn name ->
      "the context has #{inspect(name)} twice"
    end)
  end

  # The atoms that the vocabulary declarations list.
  defp listed!(vocabulary, env) do
    listed = List.flatten(vocabulary)

    case Enum.find(listed, &(not is_atom(&1) or &1 == :__struct__)) do
      nil -> listed
      :__struct__ -> fail!(env, "the atom :__struct__ cannot be in a vocabulary")
      other -> fail!(env, "a vocabulary is a list of atoms, got: #{inspect(other, limit: 5)}")
    end
  end

  # A default is a value of the host that goes into a script, like an answer.
  defp defaults!(effects, dialect, env) do
    names = names(dialect)

    for {name, params, defaults, _result, _quota, _savepoint, _doc, line} <- effects,
        {param, value} <- defaults do
      case default(value, Keyword.fetch!(params, param), names, dialect.limits) do
        :ok -> :ok
        {:error, why} -> fail!(env.file, line, "#{name}/#{length(params)}: #{param} #{why}")
      end
    end

    :ok
  end

  # Whether a value can be the default of a parameter of that type.
  defp default(value, type, names, limits) do
    case Door.admit(value, names, limits) do
      {:ok, admitted, _parts} ->
        if Type.check(type, admitted),
          do: :ok,
          else:
            {:error,
             "must be #{Type.words(type)}, and its default is #{inspect(value, limit: 5)}"}

      {:error, refusal} ->
        {:error, "has a default that cannot be handed to a script: #{Door.words(refusal)}"}
    end
  end

  defp twice!(named, env, words) do
    names = Enum.map(named, &elem(&1, 0))

    case names -- Enum.uniq(names) do
      [] ->
        :ok

      [name | _] ->
        {_name, line} = named |> Enum.filter(&(elem(&1, 0) == name)) |> List.last()
        fail!(env.file, line, words.(name))
    end
  end

  defp options!(options, env) do
    if not Keyword.keyword?(options),
      do: fail!(env, "the options of use Ampule.Dialect are a keyword list")

    case Keyword.keys(options) -- [:features, :enable, :library, :limits, :atoms] do
      [] ->
        :ok

      [unknown | _] ->
        fail!(
          env,
          "use Ampule.Dialect has no option #{inspect(unknown)}. " <>
            "Its options are :features, :enable, :library, :limits and :atoms"
        )
    end

    %{
      features: features!(options, env),
      library: library!(Keyword.get(options, :library, :all), env),
      atoms: atoms!(Keyword.get(options, :atoms, :any), env),
      limits: limits!(Keyword.get(options, :limits, []), env)
    }
  end

  defp features!(options, env) do
    features =
      case {Keyword.fetch(options, :features), Keyword.fetch(options, :enable)} do
        {:error, :error} ->
          @default_features

        {:error, {:ok, more}} when is_list(more) ->
          Enum.uniq(@default_features ++ more)

        {{:ok, features}, :error} when is_list(features) ->
          features

        {{:ok, _features}, {:ok, _more}} ->
          fail!(
            env,
            "give :features for exactly these features, or :enable for the default set " <>
              "and more, and not both"
          )

        _other ->
          fail!(env, "features are given as a list, as in enable: [:regex]")
      end

    case features -- @features do
      [] -> features
      [unknown | _] -> fail!(env, not_a_feature(unknown))
    end
  end

  # The modules of the library, written as in Elixir: library: [String, Map].
  defp library!(:all, _env), do: :all

  defp library!(modules, env) when is_list(modules) do
    names =
      Enum.map(modules, fn module ->
        name = is_atom(module) and String.replace_prefix(Atom.to_string(module), "Elixir.", "")
        if name in Library.modules(), do: name, else: fail!(env, not_a_library(module))
      end)

    Enum.uniq(names)
  end

  defp library!(_other, env) do
    fail!(
      env,
      "the option :library is :all or a list of modules of the library, " <>
        "as in library: [String, Map]"
    )
  end

  defp not_a_library(unknown) do
    "#{inspect(unknown, limit: 5)} is not a module of the library. Its modules are " <>
      Enum.join(Library.modules(), ", ")
  end

  defp atoms!(atoms, _env) when atoms in [:any, :declared], do: atoms

  defp atoms!(atoms, env),
    do: fail!(env, "the option :atoms is :any or :declared, got: #{inspect(atoms, limit: 5)}")

  defp limits!(limits, env) do
    Limits.new(limits)
  rescue
    error in ArgumentError -> fail!(env, error.message)
  end

  defp not_a_feature(unknown) do
    "#{inspect(unknown, limit: 5)} is not a feature. The features are " <>
      Enum.map_join(@features, ", ", &inspect/1)
  end

  defp type_atoms(%__MODULE__{context: context, commands: commands, effects: effects}) do
    Enum.flat_map(context, fn {_name, type} -> Type.atoms(type) end) ++
      Enum.flat_map(commands ++ effects, fn called ->
        Type.atoms(called.result) ++
          Enum.flat_map(called.params, fn {_name, type} -> Type.atoms(type) end)
      end)
  end

  @doc ~S"""
  Every feature there is, in the order of the table in the module documentation.

  ## Examples

      iex> Ampule.Dialect.features()
      [:if, :case, :with, :pipe, :fn, :def, :import, :raise, :regex, :bits]

  """
  @spec features() :: [feature, ...]
  def features, do: @features

  @doc false
  # The description behind what Ampule.compile/3 is given: a description, or a module
  # that has one. A description that somebody wrote by hand can have any shape,
  # so it is looked at before it is used.
  @spec fetch!(module | t) :: t
  def fetch!(%__MODULE__{} = dialect) do
    features!(dialect.features)
    library!(dialect.library)
    settings!(dialect.atoms, dialect.limits)
    vocabulary!(dialect.vocabulary)
    declarations!(dialect.context, dialect.commands)
    effects!(dialect)
    dialect
  end

  def fetch!(module) when is_atom(module) and not is_nil(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__dialect__, 0) do
      fetch!(module.__dialect__())
    else
      raise ArgumentError, "#{inspect(module)} is not a dialect: it has no __dialect__/0"
    end
  end

  def fetch!(other) do
    raise ArgumentError,
          "a dialect is a module that uses Ampule.Dialect or an %Ampule.Dialect{}, " <>
            "got: #{inspect(other, limit: 5)}"
  end

  defp features!(features) when is_list(features) do
    case features -- @features do
      [] -> :ok
      [unknown | _] -> raise ArgumentError, not_a_feature(unknown)
    end
  end

  defp features!(other), do: raise(ArgumentError, not_a_feature(other))

  defp library!(:all), do: :ok

  defp library!(names) when is_list(names) do
    case names -- Library.modules() do
      [] -> :ok
      [unknown | _] -> raise ArgumentError, not_a_library(unknown)
    end
  end

  defp library!(other) do
    raise ArgumentError,
          "library: is :all or a list of the names of modules of the library, " <>
            "such as [\"String\", \"Map\"], got: #{inspect(other, limit: 5)}"
  end

  defp settings!(atoms, limits) do
    if atoms not in [:any, :declared] do
      raise ArgumentError, "atoms: is :any or :declared, got: #{inspect(atoms, limit: 5)}"
    end

    if not Limits.valid?(limits) do
      raise ArgumentError,
            "limits: is an %Ampule.Limits{} as Ampule.Limits.new/1 makes it, " <>
              "got: #{inspect(limits, limit: 5)}"
    end

    :ok
  end

  # :__struct__ is the one atom that no vocabulary can have. With it, a script
  # could write a map that the host takes for a struct.
  defp vocabulary!(vocabulary) when is_list(vocabulary) do
    cond do
      :__struct__ in vocabulary ->
        raise ArgumentError, "the atom :__struct__ cannot be in a vocabulary"

      Enum.all?(vocabulary, &is_atom/1) ->
        :ok

      true ->
        other = Enum.find(vocabulary, &(not is_atom(&1)))
        raise ArgumentError, "a vocabulary is a list of atoms, got: #{inspect(other, limit: 5)}"
    end
  end

  defp vocabulary!(other) do
    raise ArgumentError, "a vocabulary is a list of atoms, got: #{inspect(other, limit: 5)}"
  end

  defp declarations!(context, commands) do
    if not (is_list(context) and Enum.all?(context, &context?/1)) do
      raise ArgumentError,
            "context: is a list of names with their types, as the declaration context makes it"
    end

    if not (is_list(commands) and Enum.all?(commands, &command?/1)) do
      raise ArgumentError,
            "commands: is a list of commands, as the declaration defcommand makes them"
    end

    :ok
  end

  defp context?({name, type}), do: is_atom(name) and Type.valid?(type)
  defp context?(_other), do: false

  defp command?(%{name: name, params: params, result: result, cost: cost, module: module}) do
    is_atom(name) and is_atom(module) and is_integer(cost) and cost >= 0 and
      Type.valid?(result) and is_list(params) and Enum.all?(params, &context?/1)
  end

  defp command?(_other), do: false

  defp effects!(%__MODULE__{effects: effects} = dialect) do
    if not (is_list(effects) and Enum.all?(effects, &effect?/1)) do
      raise ArgumentError,
            "effects: is a list of effects, as the declaration defeffect makes them"
    end

    names = names(dialect)

    for effect <- effects, {param, value} <- effect.defaults do
      case default(value, Keyword.fetch!(effect.params, param), names, dialect.limits) do
        :ok ->
          :ok

        {:error, why} ->
          raise ArgumentError, "#{effect.name}/#{length(effect.params)}: #{param} #{why}"
      end
    end

    :ok
  end

  defp effect?(%{
         name: name,
         params: params,
         defaults: defaults,
         result: result,
         quota: quota,
         savepoint: savepoint
       }) do
    is_atom(name) and is_boolean(savepoint) and quota?(quota) and Type.valid?(result) and
      is_list(params) and Enum.all?(params, &context?/1) and defaults?(defaults, params)
  end

  defp effect?(_other), do: false

  defp quota?(nil), do: true

  defp quota?(quota),
    do: is_integer(quota) and quota > 0 and quota <= Limits.ceiling(:run_steps)

  # Defaults are for the last parameters, in their order.
  defp defaults?(defaults, params) do
    Keyword.keyword?(defaults) and length(defaults) <= length(params) and
      Keyword.keys(defaults) == params |> Enum.take(-length(defaults)) |> Enum.map(&elem(&1, 0))
  end

  @doc false
  # The vocabulary by name: the Elixir atom for every name that has one in this
  # dialect. Those are the atoms of every vocabulary, the ones the dialect lists,
  # and the ones that are written in its types.
  @spec names(t) :: %{String.t() => atom}
  def names(%__MODULE__{vocabulary: vocabulary} = dialect) do
    Map.new(@base_vocabulary ++ vocabulary ++ type_atoms(dialect), &{Atom.to_string(&1), &1})
  end

  @doc false
  # The commands by what a script calls them with: the name and the number of
  # arguments.
  @spec calls(t) :: %{{String.t(), non_neg_integer} => command}
  def calls(%__MODULE__{commands: commands}) do
    Map.new(commands, &{{Atom.to_string(&1.name), length(&1.params)}, &1})
  end

  @doc false
  # The effects by what a script asks for them with: the name and the number of
  # arguments. An effect whose last parameters have a default is there once for
  # every number of arguments that a call can have, with the values that such a
  # call leaves out, in the form a script holds them in.
  #
  # What is given for each is what a run needs to make the request: the name,
  # the parameters with their types, those values, the type of the answer,
  # whether a run is stored there, and the name for messages, as in "notify/2".
  @spec asks(t) :: %{
          {String.t(), non_neg_integer} =>
            {atom, [{atom, type}], [term], type, boolean, String.t()}
        }
  def asks(%__MODULE__{effects: []}), do: %{}

  def asks(%__MODULE__{effects: effects} = dialect) do
    names = names(dialect)

    for effect <- effects, left_out <- 0..length(effect.defaults), into: %{} do
      values =
        effect.defaults
        |> Enum.take(-left_out)
        |> Enum.map(fn {_param, value} ->
          {:ok, admitted, _parts} = Door.admit(value, names, dialect.limits)
          admitted
        end)

      label = "#{effect.name}/#{length(effect.params)}"

      {{Atom.to_string(effect.name), length(effect.params) - left_out},
       {effect.name, effect.params, values, effect.result, effect.savepoint, label}}
    end
  end

  @doc false
  # How often a run can ask for each effect that has a quota.
  @spec quotas(t) :: %{atom => pos_integer}
  def quotas(%__MODULE__{effects: effects}),
    do: for(%{name: name, quota: quota} <- effects, quota != nil, into: %{}, do: {name, quota})

  @doc ~S"""
  The names of a dialect that a script can call without brackets, as the formatter of
  Elixir takes them.

  A file of scripts is formatted like Elixir code when `.formatter.exs` lists these
  names under `locals_without_parens`.

  ## Examples

      iex> defmodule MyApp.Lines do
      ...>   use Ampule.Dialect
      ...>   defcommand shout(line :: text) :: text, do: String.upcase(line)
      ...>   defcommand join(left :: text, right :: text) :: text, do: left <> right
      ...> end
      iex> Ampule.Dialect.locals_without_parens(MyApp.Lines)
      [shout: 1, join: 2]

  """
  @spec locals_without_parens(module | t) :: [{atom, non_neg_integer}]
  def locals_without_parens(dialect) do
    %__MODULE__{commands: commands, effects: effects} = fetch!(dialect)

    Enum.uniq(
      for(command <- commands, do: {command.name, length(command.params)}) ++
        for(
          effect <- effects,
          arity <- (length(effect.params) - length(effect.defaults))..length(effect.params),
          do: {effect.name, arity}
        )
    )
  end

  # ------------------------------------------------------------ the reference

  @doc ~S"""
  A reference of a dialect for the people who write scripts in it, as Markdown.

  It lists the context, the commands with their types and their `@doc`, the parts of
  the base language that are switched on, the atoms of the host, the modules of the
  library, and the limits. A
  dialect module has the same text in its documentation.

  ## Examples

      iex> defmodule MyApp.Dates do
      ...>   use Ampule.Dialect, features: [:if, :case]
      ...>   context today: text
      ...>
      ...>   @doc "The number of the weekday, 1 for Monday."
      ...>   defcommand weekday(date :: text(max: 10)) :: 1..7 do
      ...>     date |> Date.from_iso8601!() |> Date.day_of_week()
      ...>   end
      ...> end
      iex> reference = Ampule.Dialect.reference(MyApp.Dates)
      iex> reference |> String.split("\n") |> Enum.take(9)
      [
        "## Context",
        "",
        "A script reads these values with `@name`.",
        "",
        "- `@today :: text`",
        "",
        "## Commands",
        "",
        "### `weekday(date :: text(max: 10)) :: 1..7`"
      ]

  """
  @spec reference(module | t) :: String.t()
  def reference(dialect), do: dialect |> fetch!() |> reference(2)

  defp reference(%__MODULE__{} = dialect, level) do
    [
      context_section(dialect, level),
      commands_section(dialect, level),
      effects_section(dialect, level),
      language_section(dialect, level),
      library_section(dialect, level),
      limits_section(dialect, level)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp heading(level, text), do: String.duplicate("#", level) <> " " <> text

  defp context_section(%__MODULE__{context: []}, _level), do: nil

  defp context_section(%__MODULE__{context: context}, level) do
    lines = for {name, type} <- context, do: "- `@#{name} :: #{Type.format(type)}`"

    Enum.join(
      [
        heading(level, "Context"),
        "A script reads these values with `@name`.",
        Enum.join(lines, "\n")
      ],
      "\n\n"
    )
  end

  defp commands_section(%__MODULE__{commands: []}, _level), do: nil

  defp commands_section(%__MODULE__{commands: commands}, level) do
    Enum.join(
      [heading(level, "Commands") | Enum.map(commands, &command_entry(&1, level + 1))],
      "\n\n"
    )
  end

  defp command_entry(command, level) do
    params =
      Enum.map_join(command.params, ", ", fn {name, type} -> "#{name} :: #{Type.format(type)}" end)

    open = for {name, type} <- command.params, Type.open?(type), do: "`#{name}`"

    [
      heading(level, "`#{command.name}(#{params}) :: #{Type.format(command.result)}`"),
      command.doc && String.trim(command.doc),
      command.cost > 0 &&
        "A call costs #{command.cost} steps on top of the size of what is handed over.",
      open != [] && "A whole number inside #{and_list(open)} has no range."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp effects_section(%__MODULE__{effects: []}, _level), do: nil

  defp effects_section(%__MODULE__{effects: effects}, level) do
    Enum.join(
      [
        heading(level, "Effects"),
        "A script calls an effect like a function. The script then waits until the host " <>
          "application has done it, and the call gives what the host answers."
        | Enum.map(effects, &effect_entry(&1, level + 1))
      ],
      "\n\n"
    )
  end

  defp effect_entry(effect, level) do
    params =
      Enum.map_join(effect.params, ", ", fn {name, type} ->
        case Keyword.fetch(effect.defaults, name) do
          {:ok, value} -> "#{name} :: #{Type.format(type)} \\\\ #{inspect(value, limit: 20)}"
          :error -> "#{name} :: #{Type.format(type)}"
        end
      end)

    open = for {name, type} <- effect.params, Type.open?(type), do: "`#{name}`"

    [
      heading(level, "`#{effect.name}(#{params}) :: #{Type.format(effect.result)}`"),
      effect.doc && String.trim(effect.doc),
      effect.quota && "One run of a script can ask for it #{times(effect.quota)}.",
      open != [] && "A whole number inside #{and_list(open)} has no range."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp times(1), do: "once"
  defp times(count), do: "#{count} times"

  defp and_list([one]), do: one

  defp and_list(several) do
    {last, first} = List.pop_at(several, -1)
    Enum.join(first, ", ") <> " and " <> last
  end

  defp language_section(%__MODULE__{} = dialect, level) do
    on =
      for feature <- @features, feature in dialect.features, do: Map.fetch!(@constructs, feature)

    off =
      for feature <- @features,
          feature not in dialect.features,
          do: Map.fetch!(@constructs, feature)

    atoms =
      case {dialect.atoms, Map.values(names(dialect)) -- @base_vocabulary} do
        {:any, []} ->
          "A script can make up atoms of its own."

        {:any, known} ->
          "The host application knows the atoms #{atom_list(known)}. " <>
            "A script can make up others of its own."

        {:declared, known} ->
          "A script can use the atoms #{atom_list(@base_vocabulary ++ known)}, and no others."
      end

    [
      heading(level, "Language"),
      "Values, variables, patterns, guards, ranges, the operators, the commands, the effects " <>
        "and the context are always there.",
      "Functions of the language: #{functions()}.",
      on != [] && "Switched on: #{Enum.join(on, ", ")}.",
      off != [] && "Switched off: #{Enum.join(off, ", ")}.",
      atoms
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  # The functions of the language, each name once.
  defp functions do
    Compiler.functions()
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.map_join(", ", &"`#{&1}`")
  end

  # The library: the functions without a module, which are always there, and
  # the modules that the dialect gives its scripts.
  defp library_section(%__MODULE__{library: library}, level) do
    {there, missing} = Enum.split_with(Library.modules(), &(library == :all or &1 in library))

    [
      heading(level, "Library"),
      "A script calls the functions of the library by the names that they have in Elixir. " <>
        "`Ampule.Library` describes each of them.",
      "Without a module: #{code_list(Enum.sort(Library.words()))}.",
      there != [] && "Modules: #{code_list(there)}.",
      missing != [] && "Not there: #{code_list(missing)}."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp code_list(names), do: Enum.map_join(names, ", ", &"`#{&1}`")

  defp atom_list(atoms),
    do: atoms |> Enum.sort() |> Enum.uniq() |> Enum.map_join(", ", &"`#{inspect(&1)}`")

  defp limits_section(%__MODULE__{limits: limits}, level) do
    rows = [
      {"The text of a script", "#{limits.source_bytes} bytes"},
      {"The steps of a run", "#{limits.run_steps}"},
      {"Calls inside calls", "#{limits.call_depth} deep"},
      {"A text", "#{limits.value_bytes} bytes"},
      {"A whole number", "#{limits.integer_bits} bits"},
      {"The parts that one comparison looks at", "#{limits.compare_parts}"},
      {"The parts of a value that goes to the host or comes from it", "#{limits.value_parts}"},
      {"The elements that one function of the library makes or copies", "#{Tools.most(limits)}"},
      {"The work of one function of the library", "#{Tools.step(limits)} steps"}
    ]

    table = [
      "| Limit | At most |",
      "|---|---|" | for({what, most} <- rows, do: "| #{what} | #{most} |")
    ]

    Enum.join([heading(level, "Limits"), Enum.join(table, "\n")], "\n\n")
  end

  # The reference goes into the documentation of the module, after what the
  # module says about itself. A module that hides its documentation keeps it hidden.
  defp document(module, dialect, env) do
    text = "## Reference for script authors\n\n" <> reference(dialect, 3)

    case Module.get_attribute(module, :moduledoc) do
      {line, doc} when is_binary(doc) ->
        Module.put_attribute(
          module,
          :moduledoc,
          {line, String.trim_trailing(doc) <> "\n\n" <> text}
        )

      nil ->
        Module.put_attribute(module, :moduledoc, {env.line, text})

      _hidden ->
        :ok
    end
  end
end
