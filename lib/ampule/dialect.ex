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
  | `context/1` | the values a script can read with `@name` |
  | `vocabulary/1` | atoms of the host that appear in none of the above |

  Effects, events, entries and structs are not built yet.

  ## Types

  The parameters and the result of a command and the values of the context have types.
  Ampule checks every value against its type on the way into the host and on the way
  out of it, so the code of a command is handed what its signature says.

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
  written in the types of the commands and the context, and those that the dialect
  lists with `vocabulary/1`.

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
  | `:if` | `if` | on |
  | `:case` | `case` | on |
  | `:with` | `with` | on |
  | `:pipe` | `\|>` | on |
  | `:fn` | `fn` | on |
  | `:def` | `def` and `defp` | on |
  | `:import` | script modules | on |
  | `:raise` | `raise` | on |
  | `:regex` | `~r` and `=~` | off |
  | `:bits` | `<<value::size(n)>>` | off |

  Values, variables, `=`, the operators, calls of commands and the context are always
  there. Of the features in the table, `:with`, `:import`, `:raise`, `:regex` and
  `:bits` have nothing behind them yet.

  A dialect without `:fn` and `:def` has no way to repeat anything, so every script
  in it ends.

  With `atoms: :declared` a script cannot make up atoms: an atom that is not in the
  vocabulary is refused when the script is compiled.

  ## What the module gets

  - Each command is an ordinary function of the module, with its `@doc` and a `@spec`
    made from its signature, so it can be called and tested from Elixir.
  - `reference/1` gives a reference of the dialect for script authors. The same text is
    added to the documentation of the module.
  - `locals_without_parens/1` gives the names for the formatter.

  ## What stays the part of a command

  Ampule checks what a command is handed and what it gives back. It cannot see what the
  code of a command does with a value, so these points stay with whoever writes one:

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
  alias Ampule.Limits
  alias Ampule.Type

  @default_features [:if, :case, :with, :pipe, :fn, :def, :import, :raise]
  @features @default_features ++ [:regex, :bits]

  @base_vocabulary [nil, true, false, :ok, :error]

  @constructs %{
    if: "`if`",
    case: "`case`",
    with: "`with`",
    pipe: "`|>`",
    fn: "`fn`",
    def: "`def` and `defp`",
    import: "script modules",
    raise: "`raise`",
    regex: "`~r` and `=~`",
    bits: "`<<value::size(n)>>`"
  }

  defstruct module: nil,
            features: @default_features,
            atoms: :any,
            limits: %Limits{},
            vocabulary: [],
            context: [],
            commands: []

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
  The description of a dialect.

  - `:module`: the module that declares it, or `nil` for a description written by hand.
  - `:features`: the parts of the base language that are switched on.
  - `:atoms`: `:any` when a script can make up atoms, `:declared` when it can use only
    those of the vocabulary.
  - `:limits`: the limits of its scripts and their runs.
  - `:vocabulary`: the atoms of the host. A dialect module lists all of them here, those
    of its types included.
  - `:context`: the names a script can read with `@name`, each with its type.
  - `:commands`: the functions of the host that a script can call.
  """
  @type t :: %__MODULE__{
          module: module | nil,
          features: [feature],
          atoms: :any | :declared,
          limits: Limits.t(),
          vocabulary: [atom],
          context: [{atom, type}],
          commands: [command]
        }

  # ------------------------------------------------------------ the declarations

  @doc ~S"""
  Makes a module a dialect.

  See the section Options of the module documentation.
  """
  defmacro __using__(options) do
    quote do
      import Ampule.Dialect, only: [defcommand: 2, defcommand: 3, context: 1, vocabulary: 1]

      Module.register_attribute(__MODULE__, :ampule_commands, accumulate: true)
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
    {name, params, result} = signature!(signature, __CALLER__)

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

    typed = for {param, type, _variable} <- params, do: {param, type}
    variables = for {_param, _type, variable} <- params, do: variable
    specs = for {_param, type, _variable} <- params, do: Type.spec(type, :from_script)

    quote do
      @ampule_commands {unquote(name), unquote(Macro.escape(typed)),
                        unquote(Macro.escape(result)), unquote(cost),
                        Ampule.Dialect.__doc__(__MODULE__), unquote(__CALLER__.line)}

      @spec unquote(name)(unquote_splicing(specs)) :: unquote(Type.spec(result, :from_host))
      def unquote(name)(unquote_splicing(variables)), unquote(body)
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
  defp signature!({:"::", _meta, [{name, _, params}, result]}, env)
       when is_atom(name) and (is_list(params) or is_atom(params)) do
    params = if is_list(params), do: params, else: []
    label = "#{name}/#{length(params)}"

    if Compiler.word?(Atom.to_string(name), length(params)),
      do: fail!(env, "a command cannot have the name #{name}, which is a word of the language")

    params = Enum.map(params, &param!(&1, label, env))
    names = for {param, _type, _variable} <- params, do: param

    if names != Enum.uniq(names),
      do: fail!(env, "#{label}: two parameters have the same name")

    {name, params, type!(result, "#{label}: the result", env)}
  end

  defp signature!({name, _meta, params}, env)
       when is_atom(name) and (is_list(params) or is_atom(params)) do
    arity = if is_list(params), do: length(params), else: 0

    fail!(
      env,
      "#{name}/#{arity}: a command says what it gives, as in defcommand #{name}(...) :: text do"
    )
  end

  defp signature!(_other, env) do
    fail!(
      env,
      "a command is declared with its name, its parameters and its result, as in " <>
        "defcommand repeat(piece :: text, times :: 0..100) :: text do"
    )
  end

  defp param!({:"::", _meta, [{param, _, context} = variable, type]}, label, env)
       when is_atom(param) and is_atom(context) do
    type = type!(type, "#{label}: #{param}", env)

    if Type.unranged?(type),
      do: fail!(env, "#{label}: give a range for #{param}, for example 0..10_000")

    {param, type, variable}
  end

  defp param!({:\\, _meta, _}, label, env),
    do: fail!(env, "#{label}: a parameter of a command has no default")

  defp param!({param, _meta, context}, label, env) when is_atom(param) and is_atom(context) do
    fail!(
      env,
      "#{label}: give #{param} a type, as in #{param} :: text. " <>
        "A parameter that takes anything says so with any"
    )
  end

  defp param!(_other, label, env),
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
  @spec build!(module, term, [tuple], [{atom, type}], [term], Macro.Env.t()) :: t
  def build!(module, options, commands, context, vocabulary, %Macro.Env{} = env) do
    options = options!(options, env)

    twice!(
      for(
        {name, params, _result, _cost, _doc, line} <- commands,
        do: {{name, length(params)}, line}
      ),
      env,
      fn {name, arity} -> "the command #{name}/#{arity} is declared twice" end
    )

    twice!(for({name, _type} <- context, do: {name, env.line}), env, fn name ->
      "the context has #{inspect(name)} twice"
    end)

    listed = List.flatten(vocabulary)

    case Enum.find(listed, &(not is_atom(&1) or &1 == :__struct__)) do
      nil -> :ok
      :__struct__ -> fail!(env, "the atom :__struct__ cannot be in a vocabulary")
      other -> fail!(env, "a vocabulary is a list of atoms, got: #{inspect(other, limit: 5)}")
    end

    dialect = %__MODULE__{
      module: module,
      features: options.features,
      atoms: options.atoms,
      limits: options.limits,
      context: context,
      commands:
        for {name, params, result, cost, doc, _line} <- commands do
          %{name: name, params: params, result: result, cost: cost, doc: doc, module: module}
        end
    }

    known = Enum.uniq(listed ++ type_atoms(dialect)) -- @base_vocabulary
    %{dialect | vocabulary: Enum.sort(known)}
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

    case Keyword.keys(options) -- [:features, :enable, :limits, :atoms] do
      [] ->
        :ok

      [unknown | _] ->
        fail!(
          env,
          "use Ampule.Dialect has no option #{inspect(unknown)}. " <>
            "Its options are :features, :enable, :limits and :atoms"
        )
    end

    %{
      features: features!(options, env),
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

  defp type_atoms(%__MODULE__{context: context, commands: commands}) do
    Enum.flat_map(context, fn {_name, type} -> Type.atoms(type) end) ++
      Enum.flat_map(commands, fn command ->
        Type.atoms(command.result) ++
          Enum.flat_map(command.params, fn {_name, type} -> Type.atoms(type) end)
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
    settings!(dialect.atoms, dialect.limits)
    vocabulary!(dialect.vocabulary)
    declarations!(dialect.context, dialect.commands)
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

  defp settings!(atoms, limits) do
    if atoms not in [:any, :declared] do
      raise ArgumentError, "atoms: is :any or :declared, got: #{inspect(atoms, limit: 5)}"
    end

    if not is_struct(limits, Limits) do
      raise ArgumentError, "limits: is an %Ampule.Limits{}, got: #{inspect(limits, limit: 5)}"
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
    %__MODULE__{commands: commands} = fetch!(dialect)
    Enum.uniq(for command <- commands, do: {command.name, length(command.params)})
  end

  # ------------------------------------------------------------ the reference

  @doc ~S"""
  A reference of a dialect for the people who write scripts in it, as Markdown.

  It lists the context, the commands with their types and their `@doc`, the parts of
  the base language that are switched on, the atoms of the host, and the limits. A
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
      language_section(dialect, level),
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
      "Values, variables, patterns, the operators, the commands and the context are always there.",
      on != [] && "Switched on: #{Enum.join(on, ", ")}.",
      off != [] && "Switched off: #{Enum.join(off, ", ")}.",
      atoms
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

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
      {"The parts of a value that goes to the host or comes from it", "#{limits.value_parts}"}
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
