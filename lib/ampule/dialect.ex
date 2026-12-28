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
  | `expose/2` | a struct of the host that scripts can see |
  | `defevent/1` | something the host can tell a script while the script waits |
  | `entry/1` | a kind of block that scripts consist of, of which the host starts one |
  | `vocabulary/1` | atoms of the host that appear in none of the above |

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
  | `Module.t()` | a struct that the dialect exposes |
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

  ## Structs

  A dialect shares structs of the host with `expose/2`:

      expose SIP.URI, build: true, check: &SIP.URI.validate/1, text: &SIP.URI.to_string/1
      expose SIP.URI.Params, build: true, check: &SIP.URI.Params.validate/1
      expose MyPBX.Call, fields: []

  A script of that dialect reads the fields of a struct, matches on it, and, where
  the dialect says `build: true`, builds one and changes one:

      %SIP.URI{host: host, params: %SIP.URI.Params{transport: transport}} = uri
      secure = %{uri | scheme: :sips, port: 5061}
      voicemail = %SIP.URI{user: "voicemail", host: host}

  The host is handed real structs of its own modules, usable by its code as they
  are. What makes that safe:

  - **In a script a struct is not a map.** Only the fields that the dialect lets a
    script read exist for it. `Map.put/3` and the other functions for maps do not
    take a struct, a pattern for a map does not match one, and `:__struct__` is not a
    key that a script can write. So a struct always has the shape of its `defstruct`.
  - **The content is checked by the host's own rule.** A struct of the right shape
    can still hold a port that is a text. The function named with `check:` runs
    wherever a struct comes into being or comes in: when a script builds or changes
    one, when the host hands one to a script, and when a stored run is loaded.
  - **Only plain data is inside.** A struct that holds a process identifier, a
    reference or a function is refused, like any other value that holds one.

  **A handle** is a struct with `fields: []` and without `build`. A script can
  receive one, keep it, compare it and hand it back, and can neither look into it
  nor make one. That is how a script refers to something that lives in the host,
  such as a call, a document or a row of a database.

  The names of the fields that a script can read are atoms of the vocabulary, and so
  are the atoms among the defaults. An atom that a check compares with, such as
  `:tls` in `transport in [:udp, :tcp, :tls]`, is listed with `vocabulary/1`: without
  that it reaches the check as an `Ampule.Symbol`. The name of a field that the
  dialect keeps to itself is not in the vocabulary, unless it is there for another
  reason.

  **Inside a struct, every atom is one of the vocabulary.** When the host hands a
  struct to a script, an atom in it that the vocabulary does not have would become a
  script atom, and the struct would come back with an `Ampule.Symbol` where the code
  of the host expects an atom. Such a struct is refused instead, and the message for
  the host developer names the atom, which is then listed with `vocabulary/1`.

  A type of a signature names a struct as a typespec does, with `SIP.URI.t()`.

  ## Vocabulary

  The vocabulary is the list of the atoms that the host code of a dialect uses. A name
  in it is the Elixir atom inside a script and when it comes out of one. Any other
  name is a script atom, which the host sees as an `Ampule.Symbol`. Every vocabulary
  has `nil`, `true`, `false`, `:ok` and `:error`.

  The vocabulary is derived, so that nothing is typed twice: it has the atoms that are
  written in the types of the commands, the effects and the context, the names of the
  fields of the structs and the atoms among their defaults, and those that the
  dialect lists with `vocabulary/1`.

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
  | `:regex` | `~r`, `=~` and the module `Regex` | off |
  | `:bits` | `<<...>>`, as a value and as a pattern | off |

  Values, variables, `=`, patterns and guards, the operators, ranges, calls of commands
  and effects and the context are always there. So are the functions of the language,
  which a guard can use as well: `abs`, `div`, `rem`, `length`, `hd`, `tl`, `elem`,
  `tuple_size`, `map_size`, `byte_size`, `is_map_key`, and the tests `is_integer`,
  `is_float`, `is_number`, `is_binary`, `is_atom`, `is_boolean`, `is_nil`, `is_list`,
  `is_tuple`, `is_map`, `is_struct` and `is_function`. A command cannot have one of their names.

  `:regex` gives a script regular expressions: patterns that it writes with `~r`, the
  operator `=~`, and the module `Regex` of the library, which `Ampule.Library.Regex`
  describes together with what such a pattern can have. Ampule looks for them with a
  matcher of its own, so a pattern of a script never reaches the engine of the BEAM.

  `:import` is for script modules, which `Ampule.compile/3` describes. Without it a
  script cannot use one, and the loader of the host is not asked. A module can define
  functions in a dialect that has `:def` switched off: such a dialect gives its script
  authors the functions of its modules, and lets them write none of their own.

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
  alias Ampule.Exposed
  alias Ampule.Library
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Render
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
    regex: "`~r`, `=~` and the module `Regex`",
    bits: "`<<>>`"
  }

  defstruct module: nil,
            features: @default_features,
            library: :all,
            atoms: :any,
            limits: %Limits{},
            vocabulary: [],
            context: [],
            structs: [],
            commands: [],
            effects: [],
            events: [],
            entries: []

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
  A struct that scripts can see: its module, its name as a script writes it, its
  fields with their defaults in the order of `defstruct`, the fields that must be
  given when one is built, the fields that a script can read, whether a script can
  build and change one, the functions of the host that check one, give its text form
  and bring a stored one up to date, and its `@doc`.
  """
  @type exposed :: %{
          module: module,
          name: String.t(),
          fields: [{atom, term}],
          required: [atom],
          readable: [atom],
          build: boolean,
          check: (term -> term) | nil,
          text: (term -> term) | nil,
          upgrade: (term -> term) | nil,
          doc: String.t() | nil
        }

  @typedoc ~S"""
  An event: its name, the name and the type of the value that comes with it, or `nil`
  for an event without a value, and its `@doc`.
  """
  @type event :: %{name: atom, value: {atom, type} | nil, doc: String.t() | nil}

  @typedoc ~S"""
  An entry: the name of a kind of block, the name and the type of the key that a
  script writes after it, or `nil` for a block without a key, and its `@doc`.
  """
  @type entry :: %{name: atom, key: {atom, type} | nil, doc: String.t() | nil}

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
  - `:structs`: the structs of the host that a script can see.
  - `:commands`: the functions of the host that a script can call.
  - `:effects`: what the host does for a script while the script waits.
  - `:events`: what the host can tell a script while the script waits.
  - `:entries`: the kinds of blocks that a script consists of. A dialect without any
    has scripts with a main flow.
  """
  @type t :: %__MODULE__{
          module: module | nil,
          features: [feature],
          library: :all | [String.t()],
          atoms: :any | :declared,
          limits: Limits.t(),
          vocabulary: [atom],
          context: [{atom, type}],
          structs: [exposed],
          commands: [command],
          effects: [effect],
          events: [event],
          entries: [entry]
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
          defevent: 1,
          context: 1,
          entry: 1,
          expose: 1,
          expose: 2,
          vocabulary: 1
        ]

      Module.register_attribute(__MODULE__, :ampule_commands, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_effects, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_context, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_structs, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_vocabulary, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_events, accumulate: true)
      Module.register_attribute(__MODULE__, :ampule_entries, accumulate: true)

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

  @doc ~S"""
  Shares a struct of the host with scripts.

      expose SIP.URI, build: true, check: &SIP.URI.validate/1, text: &SIP.URI.to_string/1
      expose MyPBX.Call, fields: []

  The fields, their defaults and the keys that must be given are read from the
  `defstruct` of the module, so nothing is written twice. A script names the struct
  as Elixir code does, and the host is handed real structs of its own module.

  Without options, a script can read the fields of such a struct and match on it,
  and cannot make one. The section Structs of the module documentation says what a
  struct is in a script.

  ## Options

  - `:build`: `true` lets scripts build the struct with `%SIP.URI{host: "example.com"}`
    and change one with `%{uri | port: 5061}`. It needs `:check`.
  - `:check`: a function of the host that is given a struct and says `:ok` or
    `{:error, message}`. It runs when a script builds or changes the struct, and also
    when the host hands one to a script. The message is shown to the author of the
    script. The struct that the function is given has the fields of its `defstruct`,
    holds plain data, and is of limited size. What is in the fields is for the
    function to judge.
  - `:fields`: the fields that a script can read, match on and set. Without the
    option, all of them. `fields: []` makes a handle. A field that is not listed is
    never shown to a script, not by `inspect/1` and not in a report either, and its
    default is what a script builds the struct with. A field that must be given, by
    `@enforce_keys`, is listed when scripts build the struct.
  - `:text`: a function of the host that gives the text form of the struct, for
    `"#{uri}"` and `to_string(uri)`.
  - `:upgrade`: a function of the host that brings a stored struct of an older shape
    up to date. See `Ampule.load/3`.

  The functions are written as `&Module.name/1`. They are code of the host: what
  they raise ends the run, and is kept for the host developer in the `:host` part
  of the `Ampule.Report`.

  ## Examples

  Elixir's own `Date` is a struct with the fields `year`, `month`, `day` and
  `calendar`, of which the first three must be given. This dialect shares it, and
  keeps the calendar to itself:

      iex> defmodule MyApp.Agenda do
      ...>   use Ampule.Dialect
      ...>
      ...>   expose Date, build: true, check: &MyApp.Agenda.real/1, fields: [:year, :month, :day]
      ...>
      ...>   def real(%Date{year: year, month: month, day: day}) do
      ...>     if is_integer(year) and is_integer(month) and is_integer(day) and
      ...>          Calendar.ISO.valid_date?(year, month, day),
      ...>        do: :ok,
      ...>        else: {:error, "there is no such day"}
      ...>   end
      ...> end
      iex> script = "day = %Date{year: 2026, month: 2, day: 27}\n%{day | day: day.day + 1}"
      iex> Ampule.eval(script, dialect: MyApp.Agenda)
      {:ok, ~D[2026-02-28]}
      iex> {:error, error} = Ampule.eval("%Date{year: 2026, month: 2, day: 30}", dialect: MyApp.Agenda)
      iex> error.message
      "this is not a valid Date: there is no such day"
      iex> {:error, [diagnostic]} = Ampule.eval("%Date{year: 2026, month: 2}", dialect: MyApp.Agenda)
      iex> diagnostic.message
      "a Date is built with its field :day"
      iex> script = "%Date{year: 2026, month: 2, day: 27}.calendar"
      iex> {:error, error} = Ampule.eval(script, dialect: MyApp.Agenda)
      iex> error.message
      "Date has no field :calendar"
      iex> error.report.hint
      "its fields are :year, :month, :day"

  """
  defmacro expose(module, options \\ []) do
    quote do
      # The dialect is compiled anew when the struct changes.
      require unquote(module)

      @ampule_structs {unquote(module), unquote(options), Ampule.Dialect.__doc__(__MODULE__),
                       unquote(__CALLER__.line)}

      Module.delete_attribute(__MODULE__, :doc)
    end
  end

  @doc ~S"""
  Declares an event: something the host can tell a script while the script waits.

      @doc "The caller hung up."
      defevent hangup(cause :: atom)

  A script reacts to an event with a handler at its top level:

      on :hangup, cause do
        log("the caller left: #{cause}")
      end

  The host delivers an event with `Ampule.signal/4` to a run that waits. The wait is
  dropped, the rest of what the script was doing never runs, and the handler becomes
  what the script does. It gets the value that came with the event, and it cannot see
  the variables of what it replaced. A script without a handler for an event ends when
  that event arrives, with `nil`.

  The value that comes with an event is taken into the script like the answer to an
  effect, and is checked against the type that the event declares. `defevent
  deadline()` declares an event without a value, whose handler is written as
  `on :deadline do ... end`.

  The name of an event is an atom of the vocabulary.

  ## Examples

      iex> defmodule MyApp.Calls do
      ...>   use Ampule.Dialect
      ...>
      ...>   @doc "The caller hung up."
      ...>   defevent hangup(cause :: atom)
      ...>
      ...>   @doc "Rings a phone."
      ...>   defeffect ring(number :: text(max: 32)) :: :answered | :busy
      ...> end
      iex> source = ~S\"""
      ...> ring("201")
      ...> "the phone was answered"
      ...>
      ...> on :hangup, cause do
      ...>   "the caller left: #{cause}"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Calls)
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:done, "the caller left: gave_up", _run} = Ampule.signal(run, :hangup, :gave_up)
      iex> {:done, "the phone was answered", _run} = Ampule.resume(run, :answered)

  """
  defmacro defevent(signature) do
    {name, value} = single!(signature, :event, __CALLER__)

    quote do
      @ampule_events {unquote(name), unquote(Macro.escape(value)),
                      Ampule.Dialect.__doc__(__MODULE__), unquote(__CALLER__.line)}

      # An event leaves no function behind that would take the @doc.
      Module.delete_attribute(__MODULE__, :doc)
    end
  end

  @doc ~S"""
  Declares an entry: a kind of block that the scripts of the dialect consist of.

      @doc "What happens to a call that comes in for a kind of number."
      entry route(name :: text(max: 64))

  A dialect without an entry has scripts with a main flow: the statements of a script
  run from top to bottom. With an entry, a script has no main flow. It is made of
  blocks, and the host says at which one a run starts:

      route "internal" do
        ring(@destination)
      end

      route "support" do
        queue("support")
      end

  The value after the name is the key of the block. It is written out in the script,
  as a text, a whole number or an atom, and it is of the type that the entry declares.
  Each key is used once. `Ampule.run/2` takes the block to start at with its option
  `:entry`, as `entry: {:route, "internal"}`, and `Ampule.Program.entries/1` lists the
  blocks that a program has.

  `entry main()` declares a block without a key. A script writes it as `main do ... end`,
  once, and the host starts it with `entry: :main`.

  A dialect can declare several entries. A block cannot call another block: what two
  blocks share goes into a function of the script. Functions and handlers stand
  beside the blocks, at the top level.

  ## Examples

      iex> defmodule MyApp.Routes do
      ...>   use Ampule.Dialect
      ...>   entry route(name :: text(max: 64))
      ...> end
      iex> source = ~S\"""
      ...> route "internal" do
      ...>   greet("desk")
      ...> end
      ...>
      ...> route "support" do
      ...>   greet("support")
      ...> end
      ...>
      ...> def greet(who), do: "hello #{who}"
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, MyApp.Routes)
      iex> Ampule.Program.entries(program)
      [route: "internal", route: "support"]
      iex> {:done, "hello support", _run} = Ampule.run(program, entry: {:route, "support"})

  """
  defmacro entry(signature) do
    {name, key} = single!(signature, :entry, __CALLER__)

    quote do
      @ampule_entries {unquote(name), unquote(Macro.escape(key)),
                       Ampule.Dialect.__doc__(__MODULE__), unquote(__CALLER__.line)}

      # An entry leaves no function behind that would take the @doc.
      Module.delete_attribute(__MODULE__, :doc)
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    module = env.module

    declared = fn attribute -> module |> Module.get_attribute(attribute) |> Enum.reverse() end

    dialect =
      build!(
        module,
        Module.get_attribute(module, :ampule_options),
        %{
          commands: declared.(:ampule_commands),
          effects: declared.(:ampule_effects),
          context: Enum.concat(declared.(:ampule_context)),
          structs: declared.(:ampule_structs),
          vocabulary: declared.(:ampule_vocabulary),
          events: declared.(:ampule_events),
          entries: declared.(:ampule_entries)
        },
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

  # name(parameter :: type), or name() for one that comes without a value: an
  # event with its value, or an entry with its key.
  defp single!({:"::", _meta, _sides}, kind, env), do: fail!(env, no_answer(kind))

  defp single!({name, _meta, params}, kind, env) when is_atom(name) and is_list(params) do
    name!(name, kind, env)
    {name, single_parameter!(params, name, kind, env)}
  end

  defp single!({name, _meta, context}, kind, env) when is_atom(name) and is_atom(context),
    do: single!({name, [], []}, kind, env)

  defp single!(_other, kind, env), do: fail!(env, no_answer(kind))

  defp single_parameter!([], _name, _kind, _env), do: nil

  defp single_parameter!([{:"::", _, [{param, _, context}, type]}], name, kind, env)
       when is_atom(param) and is_atom(context),
       do: {param, single_type!(type, kind, "#{name}: #{param}", env)}

  defp single_parameter!([{param, _, context}], name, _kind, env)
       when is_atom(param) and is_atom(context),
       do: fail!(env, "#{name}: give #{param} a type, as in #{param} :: text")

  defp single_parameter!([_one], name, _kind, env),
    do: fail!(env, "#{name}: a parameter is written as name :: type")

  defp single_parameter!(_several, name, kind, env),
    do: fail!(env, "#{name}: " <> one_at_most(kind))

  defp no_answer(:event) do
    "an event is declared with its name and the type of the value that comes with it, " <>
      "as in defevent hangup(cause :: atom)"
  end

  defp no_answer(:entry) do
    "an entry is declared with its name and the type of its key, " <>
      "as in entry route(name :: text)"
  end

  defp one_at_most(:event),
    do: "an event comes with one value at the most. Several values go into a tuple or a map"

  defp one_at_most(:entry), do: "an entry has one key at the most"

  defp name!(name, :event, env) do
    if name in [nil, true, false, :__struct__],
      do: fail!(env, "an event cannot have the name #{inspect(name)}")
  end

  defp name!(name, :entry, env) do
    text = Atom.to_string(name)

    cond do
      Compiler.word?(text, 1) ->
        fail!(env, "an entry cannot have the name #{name}, which is a word of the language")

      not block_name?(text) ->
        fail!(
          env,
          "#{inspect(name)} cannot be the name of an entry: a script writes it " <>
            "before a block, so it is written like the name of a function"
        )

      true ->
        :ok
    end
  end

  # A script writes the name of an entry before a block, where it could write
  # a call: so it is written like the name of a function, and is no word of
  # the language.
  defp block_name?(text) do
    readable?(text) and not String.ends_with?(text, ["?", "!"]) and not Compiler.word?(text, 1)
  end

  defp single_type!(quoted, :event, what, env), do: type!(quoted, what, env)

  defp single_type!(quoted, :entry, what, env) do
    type = type!(quoted, what, env)

    if not key_type?(type) do
      fail!(
        env,
        "#{what}: the key of a block is written out in a script, so its type is text, " <>
          "a range of whole numbers, atom, or some atoms such as :inbound | :outbound"
      )
    end

    type
  end

  # The types of a value that a script can write out as the key of a block.
  defp key_type?({:text, _max}), do: true
  defp key_type?(:integer), do: true
  defp key_type?({:integer, _from, _to}), do: true
  defp key_type?(:atom), do: true
  defp key_type?({:literal, atom}), do: atom not in [nil, true, false]
  defp key_type?({:union, types}), do: Enum.all?(types, &key_type?/1)
  defp key_type?(_other), do: false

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
    case Type.parse(quoted, env) do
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
  # The description of a dialect module, from what its declarations left
  # behind: each kind of them in the order in which the module has them.
  @spec build!(
          module,
          term,
          %{
            commands: [tuple],
            effects: [tuple],
            context: [{atom, type}],
            structs: [tuple],
            vocabulary: [term],
            events: [tuple],
            entries: [tuple]
          },
          Macro.Env.t()
        ) :: t
  def build!(module, options, declared, %Macro.Env{} = env) do
    %{commands: commands, effects: effects, context: context, structs: structs} = declared
    %{vocabulary: vocabulary, events: events, entries: entries} = declared
    options = options!(options, env)
    once!(commands, effects, context, env)
    starts!(events, entries, commands, effects, env)
    listed = listed!(vocabulary, env)
    structs = Enum.map(structs, &exposed!(&1, env))

    twice!(for({exposed, line} <- structs, do: {exposed.name, line}), env, fn name ->
      "the struct #{name} is exposed twice"
    end)

    dialect = %__MODULE__{
      module: module,
      features: options.features,
      library: options.library,
      atoms: options.atoms,
      limits: options.limits,
      context: context,
      structs: Enum.map(structs, &elem(&1, 0)),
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
        end,
      events: for({name, value, doc, _line} <- events, do: %{name: name, value: value, doc: doc}),
      entries: for({name, key, doc, _line} <- entries, do: %{name: name, key: key, doc: doc})
    }

    known = Enum.uniq(listed ++ type_atoms(dialect) ++ struct_atoms(dialect)) -- @base_vocabulary
    dialect = %{dialect | vocabulary: Enum.sort(known)}

    case problem(dialect) do
      nil -> :ok
      message -> fail!(env, message)
    end

    defaults!(effects, dialect, env)
    dialect
  end

  # ------------------------------------------------------------ structs

  @struct_options [:build, :check, :fields, :text, :upgrade]

  # What an expose declaration says, as the description of the struct.
  defp exposed!({module, options, doc, line}, env) do
    case exposed(module, options, doc) do
      {:ok, exposed} -> {exposed, line}
      {:error, message} -> fail!(env.file, line, message)
    end
  end

  defp exposed(module, options, doc) do
    with {:ok, name} <- struct_name(module),
         {:ok, fields, required} <- shape(module, name),
         :ok <- struct_options(options, name),
         {:ok, readable} <- readable(Keyword.fetch(options, :fields), fields, name) do
      exposed = %{
        module: module,
        name: name,
        fields: fields,
        required: required,
        readable: readable,
        build: Keyword.get(options, :build, false),
        check: Keyword.get(options, :check),
        text: Keyword.get(options, :text),
        upgrade: Keyword.get(options, :upgrade),
        doc: doc
      }

      with :ok <- buildable(exposed), do: {:ok, exposed}
    end
  end

  # A script writes the name of a struct as Elixir writes the name of a module.
  defp struct_name(module) when is_atom(module) and module not in [nil, true, false] do
    name = inspect(module)

    if Enum.all?(String.split(name, "."), &module_part?/1),
      do: {:ok, name},
      else: {:error, "expose takes a struct with a name like SIP.URI, got: #{name}"}
  end

  defp struct_name(other),
    do:
      {:error, "expose takes the module of a struct, as in expose SIP.URI, got: #{short(other)}"}

  defp module_part?(<<first, rest::binary>>) when first in ?A..?Z do
    for <<char <- rest>>, reduce: true do
      plain? -> plain? and (char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char == ?_)
    end
  end

  defp module_part?(_other), do: false

  # The fields of a struct with their defaults, and the keys that must be given,
  # as its defstruct has them.
  defp shape(module, name) do
    fields =
      Code.ensure_loaded?(module) and function_exported?(module, :__info__, 1) and
        module.__info__(:struct)

    if is_list(fields) do
      {:ok, for(%{field: field, default: default} <- fields, do: {field, default}),
       for(%{field: field, required: true} <- fields, do: field)}
    else
      {:error, "#{name} is not a struct: the module has no defstruct"}
    end
  end

  defp struct_options(options, name) do
    cond do
      not Keyword.keyword?(options) ->
        {:error, "#{name}: the options of expose are a keyword list, as in build: true"}

      Keyword.keys(options) -- @struct_options != [] ->
        [unknown | _] = Keyword.keys(options) -- @struct_options

        {:error,
         "#{name}: expose has no option #{inspect(unknown)}. " <>
           "Its options are :build, :check, :fields, :text and :upgrade"}

      not is_boolean(Keyword.get(options, :build, false)) ->
        {:error, "#{name}: build: takes true or false"}

      true ->
        function_options(options, name)
    end
  end

  # check:, text: and upgrade: each take a function of a module.
  defp function_options(options, name) do
    Enum.find_value([:check, :text, :upgrade], :ok, fn option ->
      function = Keyword.get(options, option)

      if not (is_nil(function) or host_function?(function)) do
        {:error,
         "#{name}: #{option}: takes a function of a module with one parameter, " <>
           "as in #{option}: &#{name}.#{example(option)}/1"}
      end
    end)
  end

  defp example(:check), do: "validate"
  defp example(:text), do: "to_string"
  defp example(:upgrade), do: "upgrade"

  # &Module.name/1. Such a function can be written into the code of a module, and
  # it is the same function after its module is loaded anew.
  defp host_function?(function),
    do: is_function(function, 1) and Function.info(function, :type) == {:type, :external}

  defp readable(:error, fields, _name), do: {:ok, Keyword.keys(fields)}

  defp readable({:ok, listed}, fields, name) do
    cond do
      not (is_list(listed) and Enum.all?(listed, &is_atom/1)) ->
        {:error, "#{name}: fields: takes a list of the fields that a script can read"}

      listed -- Keyword.keys(fields) != [] ->
        [unknown | _] = listed -- Keyword.keys(fields)
        {:error, "#{name}: fields: lists #{inspect(unknown)}, which is no field of the struct"}

      true ->
        {:ok, for({field, _default} <- fields, field in listed, do: field)}
    end
  end

  defp buildable(%{build: false}), do: :ok

  defp buildable(%{check: nil, name: name}) do
    {:error,
     "#{name}: a struct that scripts can build needs check:, a function of the host that " <>
       "says whether a struct is valid, as in check: &#{name}.validate/1"}
  end

  defp buildable(%{required: required, readable: readable, name: name}) do
    case required -- readable do
      [] ->
        :ok

      [hidden | _] ->
        {:error,
         "#{name}: a script could not build one, because #{inspect(hidden)} must be given " <>
           "and is not among fields:"}
    end
  end

  # What is wrong with the structs of a description and with the types that
  # name a struct, in words, or nil.
  defp problem(%__MODULE__{structs: structs} = dialect) do
    modules = Enum.map(structs, & &1.module)

    case Enum.find(type_structs(dialect), &(&1 not in modules)) do
      nil -> default_atom_problem(dialect) || default_problem(dialect)
      module -> "#{inspect(module)}.t() is a struct that this dialect does not expose"
    end
  end

  # :__struct__ is the one atom that no vocabulary can have, and a vocabulary
  # is more than its list: the atoms of the types and those among the defaults
  # of the structs are in it as well (names/1). No type can name the atom. A
  # default could hold it: a struct with the default kind: :__struct__ gave its
  # scripts the map %{__struct__: :id}, which the host takes for a struct.
  defp default_atom_problem(dialect) do
    if :__struct__ in struct_atoms(dialect) do
      "the atom :__struct__ cannot be in a vocabulary, " <>
        "and the default of a field of a struct holds it"
    end
  end

  # A default is a value of the host that goes into a script.
  defp default_problem(%__MODULE__{structs: structs} = dialect) do
    shared =
      for exposed <- structs, into: names(dialect), do: {exposed.module, entry(exposed, nil)}

    defaults =
      for exposed <- structs, {field, default} <- exposed.fields do
        {exposed.name, field, default}
      end

    Enum.find_value(defaults, fn {name, field, default} ->
      case Door.admit(default, shared, dialect.limits, name) do
        {:ok, _value, _parts} ->
          nil

        {:error, refusal} ->
          "the default of #{name}.#{field} cannot be handed to a script: " <> Door.words(refusal)
      end
    end)
  end

  defp type_structs(%__MODULE__{context: context, commands: commands, effects: effects} = dialect) do
    Enum.flat_map(context, fn {_name, type} -> Type.structs(type) end) ++
      Enum.flat_map(commands ++ effects, fn called ->
        Type.structs(called.result) ++
          Enum.flat_map(called.params, fn {_name, type} -> Type.structs(type) end)
      end) ++ Enum.flat_map(start_types(dialect), &Type.structs/1)
  end

  # The atoms that the structs bring into the vocabulary: the names of the
  # fields that a script can read, and the atoms among the defaults. With
  # :readable, only what a script gets to see: the reference lists those.
  defp struct_atoms(%__MODULE__{structs: structs}, which \\ :all) do
    for %{fields: fields, readable: readable} <- structs,
        {field, default} <- fields,
        reduce: [] do
      atoms ->
        cond do
          field in readable -> default_atoms(default, [field | atoms], 1_000) |> elem(0)
          which == :all -> default_atoms(default, atoms, 1_000) |> elem(0)
          true -> atoms
        end
    end
  end

  # No more of a default is looked at than a thousand parts.
  defp default_atoms(_term, atoms, 0), do: {atoms, 0}

  defp default_atoms(term, atoms, left) when is_atom(term), do: {[term | atoms], left - 1}

  defp default_atoms([head | tail], atoms, left) do
    {atoms, left} = default_atoms(head, atoms, left - 1)
    default_atoms(tail, atoms, left)
  end

  defp default_atoms(term, atoms, left) when is_tuple(term),
    do: default_atoms(Tuple.to_list(term), atoms, left)

  # The name of a struct inside a default is the name of a module, and no atom
  # of a script. Its fields are in the vocabulary where its own dialect exposes
  # them.
  defp default_atoms(term, atoms, left) when is_map(term) and is_map_key(term, :__struct__),
    do: term |> Map.delete(:__struct__) |> Map.values() |> default_atoms(atoms, left)

  defp default_atoms(term, atoms, left) when is_map(term),
    do: term |> Map.to_list() |> default_atoms(atoms, left)

  defp default_atoms(_term, atoms, left), do: {atoms, left - 1}

  # What a run knows about a struct. The template is the struct with its
  # defaults, in the form a script holds them in.
  defp entry(exposed, template) do
    %{
      module: exposed.module,
      name: exposed.name,
      keys: Keyword.keys(exposed.fields),
      readable: exposed.readable,
      required: exposed.required,
      template: template,
      build: exposed.build,
      check: exposed.check,
      text: exposed.text,
      upgrade: exposed.upgrade
    }
  end

  defp short(term), do: inspect(term, limit: 5, printable_limit: 40)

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

  # An event and an entry are declared once. A script writes the name of an
  # entry where it could write a call, so no command and no effect has it.
  defp starts!(events, entries, commands, effects, env) do
    twice!(for({name, _value, _doc, line} <- events, do: {name, line}), env, fn name ->
      "the event #{name} is declared twice"
    end)

    twice!(for({name, _key, _doc, line} <- entries, do: {name, line}), env, fn name ->
      "the entry #{name} is declared twice"
    end)

    called =
      for({name, _params, _result, _cost, _doc, _line} <- commands, do: {name, "a command"}) ++
        for {name, _params, _defaults, _result, _quota, _savepoint, _doc, _line} <- effects,
            do: {name, "an effect"}

    for {name, _key, _doc, line} <- entries, {^name, what} <- called do
      fail!(env.file, line, "#{name} is declared as an entry and as #{what}")
    end

    :ok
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
    names = shared(dialect)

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

  defp type_atoms(%__MODULE__{context: context, commands: commands, effects: effects} = dialect) do
    Enum.flat_map(context, fn {_name, type} -> Type.atoms(type) end) ++
      Enum.flat_map(commands ++ effects, fn called ->
        Type.atoms(called.result) ++
          Enum.flat_map(called.params, fn {_name, type} -> Type.atoms(type) end)
      end) ++ Enum.flat_map(start_types(dialect), &Type.atoms/1) ++ event_names(dialect)
  end

  # The types of the values of the events and of the keys of the entries.
  defp start_types(%__MODULE__{events: events, entries: entries}) do
    for(%{value: {_name, type}} <- events, do: type) ++
      for %{key: {_name, type}} <- entries, do: type
  end

  # The name of an event is an atom of the vocabulary.
  defp event_names(%__MODULE__{events: events}), do: for(%{name: name} <- events, do: name)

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
    structs!(dialect.structs)
    starts!(dialect.events, dialect.entries)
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

  # The structs of a description are held against their modules as those are
  # now: a struct that got another field since the dialect was compiled is no
  # longer what the description says.
  defp structs!(structs) do
    if not (is_list(structs) and Enum.all?(structs, &exposed?/1)) do
      raise ArgumentError, "structs: is a list of structs, as the declaration expose makes them"
    end

    Enum.each(structs, &current!/1)
    names = Enum.map(structs, & &1.name)

    case names -- Enum.uniq(names) do
      [] -> :ok
      [name | _] -> raise ArgumentError, "the struct #{name} is exposed twice"
    end
  end

  defp exposed?(%{
         module: module,
         name: name,
         fields: fields,
         required: required,
         readable: readable,
         build: _,
         check: _,
         text: _,
         upgrade: _
       }) do
    is_atom(module) and is_binary(name) and Keyword.keyword?(fields) and is_list(required) and
      is_list(readable)
  end

  defp exposed?(_other), do: false

  defp current!(exposed) do
    options =
      Enum.reject(
        [
          build: exposed.build,
          check: exposed.check,
          text: exposed.text,
          upgrade: exposed.upgrade,
          fields: exposed.readable
        ],
        fn {_option, value} -> is_nil(value) end
      )

    case exposed(exposed.module, options, nil) do
      {:ok, now} ->
        cond do
          now.fields != exposed.fields or now.required != exposed.required ->
            raise ArgumentError,
                  "the struct #{exposed.name} is not what it was when its dialect was " <>
                    "compiled. Compile the dialect again"

          Map.delete(now, :doc) != Map.delete(exposed, :doc) ->
            raise ArgumentError,
                  "#{exposed.name}: this is not a struct as the declaration expose makes it"

          true ->
            Enum.each([:check, :text, :upgrade], &defined!(exposed, &1))
        end

      {:error, message} ->
        raise ArgumentError, message
    end
  end

  # A function that a struct names exists.
  defp defined!(exposed, option) do
    with function when function != nil <- Map.fetch!(exposed, option),
         {:module, module} = Function.info(function, :module),
         {:name, name} = Function.info(function, :name),
         false <- Code.ensure_loaded?(module) and function_exported?(module, name, 1) do
      raise ArgumentError,
            "#{exposed.name}: #{option}: names #{inspect(function)}, and there is no such function"
    end

    :ok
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

    ranged!(commands)
  end

  # A whole number that a script hands over has a range, in a description that
  # was written by hand as in one that defcommand and defeffect make: a command
  # is trusted code with the arguments of a stranger, and without a range that
  # is any number of up to integer_bits bits.
  defp ranged!(called) do
    for %{name: name, params: params} <- called, {param, type} <- params, Type.unranged?(type) do
      raise ArgumentError,
            "#{name}/#{length(params)}: give a range for #{param}, for example 0..10_000"
    end

    :ok
  end

  defp context?({name, type}), do: is_atom(name) and Type.valid?(type)
  defp context?(_other), do: false

  defp starts!(events, entries) do
    if not (is_list(events) and Enum.all?(events, &event?/1)) do
      raise ArgumentError, "events: is a list of events, as the declaration defevent makes them"
    end

    if not (is_list(entries) and Enum.all?(entries, &entry?/1)) do
      raise ArgumentError, "entries: is a list of entries, as the declaration entry makes them"
    end

    :ok
  end

  defp event?(%{name: name, value: value}) do
    is_atom(name) and name not in [nil, true, false, :__struct__] and
      (is_nil(value) or context?(value))
  end

  defp event?(_other), do: false

  defp entry?(%{name: name, key: key}) do
    is_atom(name) and block_name?(Atom.to_string(name)) and
      (is_nil(key) or (context?(key) and key_type?(elem(key, 1))))
  end

  defp entry?(_other), do: false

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

    ranged!(effects)

    # Every declaration has its shape now, so the types and the defaults of the
    # structs can be looked at.
    case problem(dialect) do
      nil -> :ok
      message -> raise ArgumentError, message
    end

    names = shared(dialect)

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
  # the ones that are written in its types, and the ones that its structs bring:
  # the names of their fields and the atoms among their defaults.
  @spec names(t) :: %{String.t() => atom}
  def names(%__MODULE__{vocabulary: vocabulary} = dialect) do
    Map.new(
      @base_vocabulary ++ vocabulary ++ type_atoms(dialect) ++ struct_atoms(dialect),
      &{Atom.to_string(&1), &1}
    )
  end

  @doc false
  # What a dialect shares with its scripts: its vocabulary by name, as names/1
  # gives it, and its structs by their modules. A name is a text and a module is
  # an atom, so one map holds both. Everything that takes a value of the host
  # into a script works with this.
  @spec shared(t) :: Exposed.shared()
  def shared(%__MODULE__{structs: []} = dialect), do: names(dialect)

  def shared(%__MODULE__{structs: structs, limits: limits} = dialect) do
    plain =
      for exposed <- structs, into: names(dialect), do: {exposed.module, entry(exposed, nil)}

    for exposed <- structs, into: plain do
      defaults =
        for {field, default} <- exposed.fields do
          {:ok, value, _parts} = Door.admit(default, plain, limits, exposed.name)
          {field, value}
        end

      {exposed.module,
       entry(exposed, :maps.from_list([{:__struct__, exposed.module} | defaults]))}
    end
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
    names = shared(dialect)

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
  # The events of a dialect by their names: the type of the value that comes
  # with each, or nil for an event without a value.
  @spec events(t) :: %{String.t() => type | nil}
  def events(%__MODULE__{events: events}) do
    Map.new(events, fn
      %{name: name, value: {_param, type}} -> {Atom.to_string(name), type}
      %{name: name, value: nil} -> {Atom.to_string(name), nil}
    end)
  end

  @doc false
  # The entries of a dialect by their names: the type of the key of each, or
  # nil for a block without a key.
  @spec entries(t) :: %{String.t() => type | nil}
  def entries(%__MODULE__{entries: entries}) do
    Map.new(entries, fn
      %{name: name, key: {_param, type}} -> {Atom.to_string(name), type}
      %{name: name, key: nil} -> {Atom.to_string(name), nil}
    end)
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

  A block and a handler are written without brackets as well, so a dialect with
  entries or events has their names, with the `do` block counted as an argument:

      iex> defmodule MyApp.Blocks do
      ...>   use Ampule.Dialect
      ...>   entry route(name :: text)
      ...>   defevent hangup(cause :: atom)
      ...> end
      iex> Ampule.Dialect.locals_without_parens(MyApp.Blocks)
      [route: 2, on: 2, on: 3]

  """
  @spec locals_without_parens(module | t) :: [{atom, non_neg_integer}]
  def locals_without_parens(dialect) do
    %__MODULE__{commands: commands, effects: effects, entries: entries, events: events} =
      fetch!(dialect)

    Enum.uniq(
      for(command <- commands, do: {command.name, length(command.params)}) ++
        for(
          effect <- effects,
          arity <- (length(effect.params) - length(effect.defaults))..length(effect.params),
          do: {effect.name, arity}
        ) ++
        for(entry <- entries, do: {entry.name, if(entry.key, do: 2, else: 1)}) ++
        if(events == [], do: [], else: [on: 2, on: 3])
    )
  end

  # ------------------------------------------------------------ the reference

  @doc ~S"""
  A reference of a dialect for the people who write scripts in it, as Markdown.

  It lists the blocks that a script consists of, the context, the structs, the commands,
  the effects and the events with their types and their `@doc`, the parts of the base
  language that are switched on, the atoms of the host, the modules of the library, and
  the limits. A dialect module has the same text
  in its documentation.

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
      entries_section(dialect, level),
      context_section(dialect, level),
      structs_section(dialect, level),
      commands_section(dialect, level),
      effects_section(dialect, level),
      events_section(dialect, level),
      language_section(dialect, level),
      library_section(dialect, level),
      limits_section(dialect, level)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp heading(level, text), do: String.duplicate("#", level) <> " " <> text

  defp entries_section(%__MODULE__{entries: []}, _level), do: nil

  defp entries_section(%__MODULE__{entries: entries}, level) do
    Enum.join(
      [
        heading(level, "Blocks"),
        "A script is made of blocks, and the host application starts a run at one of them. " <>
          "Functions and handlers stand beside the blocks."
        | Enum.map(entries, &entry_entry(&1, level + 1))
      ],
      "\n\n"
    )
  end

  defp entry_entry(%{name: name, key: nil, doc: doc}, level) do
    [
      heading(level, "`#{name} do ... end`"),
      doc && String.trim(doc),
      "A script has this block once."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp entry_entry(%{name: name, key: {param, type}, doc: doc}, level) do
    [
      heading(level, "`#{name} #{param} do ... end`"),
      doc && String.trim(doc),
      "`#{param}` is #{Type.words(type)}, written out. " <>
        "A script can have many of these blocks, each with another `#{param}`."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp events_section(%__MODULE__{events: []}, _level), do: nil

  defp events_section(%__MODULE__{events: events}, level) do
    Enum.join(
      [
        heading(level, "Events"),
        "An event is something that happens while a script waits for an effect. " <>
          "A handler at the top level of a script says what the script does then. " <>
          "The wait is given up and what the script was doing is not finished: the " <>
          "handler takes its place, and it does not see the variables of what it " <>
          "replaced. A script without a handler for an event ends when the event arrives."
        | Enum.map(events, &event_entry(&1, level + 1))
      ],
      "\n\n"
    )
  end

  defp event_entry(%{name: name, value: nil, doc: doc}, level) do
    [heading(level, "`on #{inspect(name)} do ... end`"), doc && String.trim(doc)]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp event_entry(%{name: name, value: {param, type}, doc: doc}, level) do
    [
      heading(level, "`on #{inspect(name)}, #{param} do ... end`"),
      doc && String.trim(doc),
      "`#{param}` is #{Type.words(type)}."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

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

  defp structs_section(%__MODULE__{structs: []}, _level), do: nil

  defp structs_section(%__MODULE__{structs: structs} = dialect, level) do
    shared = shared(dialect)

    Enum.join(
      [heading(level, "Structs") | Enum.map(structs, &struct_entry(&1, shared, level + 1))],
      "\n\n"
    )
  end

  defp struct_entry(exposed, shared, level) do
    fields = struct_fields(exposed, shared)

    [
      heading(level, "`%#{exposed.name}{}`"),
      exposed.doc && String.trim(exposed.doc),
      struct_use(exposed.name, fields != [], exposed.build),
      fields != [] && Enum.join(fields, "\n"),
      exposed.text && "It has a text form, for `\"\#{value}\"` and `to_string/1`."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  # The fields that a script can read, each with its default as a script sees it.
  defp struct_fields(exposed, shared) do
    %{template: template} = Map.fetch!(shared, exposed.module)

    for field <- exposed.readable do
      default = Map.fetch!(template, field)

      cond do
        field in exposed.required -> "- `#{field}`, which must be given"
        is_nil(default) -> "- `#{field}`"
        true -> "- `#{field}`, by default `#{Render.text(default, 60, shared)}`"
      end
    end
  end

  # What a script can do with a struct: by whether it reads fields, and whether
  # it builds one.
  defp struct_use(_name, false, false),
    do: "A script can keep one, compare it and hand it on, and cannot look into it or make one."

  defp struct_use(name, false, true),
    do: "A script can build one with `%#{name}{}`, and cannot look into it."

  defp struct_use(_name, true, false),
    do: "A script can read its fields and match on it, and cannot make or change one."

  defp struct_use(name, true, true) do
    "A script can read its fields, match on it, build one with " <>
      "`%#{name}{field: value}` and change one with `%{value | field: value}`."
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

    # Where a script can make up atoms, the list is of those that mean something
    # to it: not of those inside what the dialect keeps to itself.
    shown = dialect.vocabulary ++ type_atoms(dialect) ++ struct_atoms(dialect, :readable)

    atoms =
      case {dialect.atoms, Enum.uniq(shown) -- @base_vocabulary} do
        {:any, []} ->
          "A script can make up atoms of its own."

        {:any, known} ->
          "The host application knows the atoms #{atom_list(known)}. " <>
            "A script can make up others of its own."

        {:declared, _known} ->
          known = Map.values(names(dialect)) -- @base_vocabulary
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
  defp library_section(%__MODULE__{library: library, features: features}, level) do
    # The module Regex comes with the feature that it belongs to.
    modules = if :regex in features, do: Library.modules(), else: Library.modules() -- ["Regex"]
    {there, missing} = Enum.split_with(modules, &(library == :all or &1 in library))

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
