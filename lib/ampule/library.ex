defmodule Ampule.Library do
  @moduledoc ~S"""
  The library: the functions that every script can call.

  A script calls them by the names that they have in Elixir, `String.upcase/1`,
  `Enum.map/2`, `Map.get/3`, and they give what the function of that name gives
  in Elixir. The modules are:

  | Module | What it works on |
  |---|---|
  | `Ampule.Library.Kernel` | the functions without a module, such as `round/1` and `inspect/1` |
  | `Ampule.Library.String` | text |
  | `Ampule.Library.Integer`, `Ampule.Library.Float` | numbers |
  | `Ampule.Library.List`, `Ampule.Library.Tuple` | lists and tuples |
  | `Ampule.Library.Map`, `Ampule.Library.Keyword` | maps and lists of options |
  | `Ampule.Library.Enum` | lists, maps and ranges, element by element |
  | `Ampule.Library.Regex` | text, with the regular expressions of a script |

  Each of those pages lists the functions of one module, with examples that are
  run as tests. None of these modules is called by a host: they describe what a
  script can call.

      iex> Ampule.eval(~S/"ampule" |> String.upcase() |> String.duplicate(2)/)
      {:ok, "AMPULEAMPULE"}
      iex> Ampule.eval("Enum.map(1..3, fn n -> n * n end)")
      {:ok, [1, 4, 9]}

  A dialect gives its scripts the whole library, or the modules that it names:
  `use Ampule.Dialect, library: [String, Map]`. The functions without a module
  are part of the language and always there. `Regex` is there in a dialect that
  has switched regular expressions on, with `enable: [:regex]`.

  ## What holds for all of them

  **The name of Elixir means the behaviour of Elixir.** On the values that both
  can work on, a function gives what Elixir gives. A function that cannot be
  offered safely is not there, and none is there with another meaning. What
  Ampule does not have is not in the library either: atoms made from text,
  processes, files, the clock, random numbers. A dialect that wants its scripts to
  know the time gives them a command for it.

  **Every call is counted.** A function costs steps by the size of what it works
  on, as its page says. A function that takes a function, such as `Enum.map/2`,
  is written in the language of scripts: it is counted step by step like the code
  of a script, a run can pause in the middle of it, and the function it is given
  can call an effect and wait.

  **One call does a limited amount of work.** A run cannot pause inside a function
  that is written in Elixir, so each of them refuses work that is more than a
  single step may be: with the default limits, the work of 562,144 steps. It ends
  the run with the error `:too_much_work` before it starts.

  **What a call makes is within the limits.** A text is checked against the limit
  `:value_bytes` before it is made. A list, a tuple or a map that one call makes
  has 65,536 elements at most with the default limits, one for every 16 bytes of
  that limit, and more is the error `:list_too_large`. Whole numbers of more
  than 64 bits that a call makes out of a range count with their own bytes
  besides: one call makes 6,898 numbers of 1,024 bits at most, and they cost a
  step for every 64 bytes.

  **A whole number of more than 1,024 bits costs by its size.** A dialect can
  allow whole numbers of up to 65,536 bits with the limit `:integer_bits`, and
  work on such a number takes the time that its size says. So a function that
  is given one costs a step more for every 128 bytes of it. A function that is
  given a range of such numbers divides the length of the range by its step, to
  count the numbers or to find one by its place: it costs twice what `div` costs
  a script for the longer end of the range and the step, as `Ampule.Limits`
  says. Numbers of 1,024 bits or fewer cost what the page of a function says
  and no more, whatever the limit is.

  **Nothing raises.** A function that is given something it cannot work on ends
  the run with a script error that says what it needs, at the place of the call.

  **The order of a map is the order of its keys.** Where the entries of a map
  come out as a list, as with `Map.keys/1` or when `Enum` walks through a map,
  they come in the order of their keys: whole numbers from the smallest up, then
  floats, then atoms by their names, then texts. For numbers and texts that is
  the order Elixir has in a map of up to 32 keys. Elixir promises no order, and
  the one it has for a larger map and for atoms differs from one VM to the next.
  A run that is stored and goes on in another VM must not see another order.

  **Ordering is for numbers and for text.** `Enum.sort/1`, `Enum.min/1`,
  `Enum.sort_by/2` and `max/2` put numbers in order with numbers and text with
  text, as `<` does in a script. Anything else is the error `:not_ordered`. Other
  values are put in order with a function that says how, as in
  `Enum.sort(list, fn a, b -> a.rank <= b.rank end)`.

  **A function takes what its page says.** Elixir takes more in places: a list of
  numbers as a text, a range that counts down for a slice, an order for any two
  values. A script that hands over something else gets the error
  `:bad_argument`, which names the function and what it needs.

  **A process that runs scripts needs room for a call.** With the default limits,
  one call of the library can need 28 MB of memory for a moment, so a limit on
  the memory of that process should be 64 MB or more. The elements that a call
  makes follow from the limit `:value_bytes`, and so does the room it needs.
  """

  alias Ampule.Function
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Syntax

  # The functions without a module come first. A script does not write their
  # module, and a dialect cannot leave them out.
  @kernel "Kernel"

  @modules [
    {"Kernel", Ampule.Library.Kernel},
    {"String", Ampule.Library.String},
    {"Integer", Ampule.Library.Integer},
    {"Float", Ampule.Library.Float},
    {"List", Ampule.Library.List},
    {"Tuple", Ampule.Library.Tuple},
    {"Map", Ampule.Library.Map},
    {"Keyword", Ampule.Library.Keyword},
    {"Enum", Ampule.Library.Enum},
    {"Regex", Ampule.Library.Regex}
  ]

  # What only the code of the library itself can call.
  @internal "Ampule"

  libraries = for {name, module} <- @modules, do: {name, module, module.__library__()}

  @entries for {name, _module, library} <- libraries, into: %{}, do: {name, library.functions}

  @public (for {module, _implementation, library} <- libraries,
               entry <- library.functions,
               arity <- entry.arities,
               into: %{} do
             {{module, entry.name, arity}, entry.kind}
           end)

  @parameters (for {module, _implementation, library} <- libraries,
                   entry <- library.functions,
                   arity <- entry.arities,
                   into: %{} do
                 {{module, entry.name, arity}, Enum.take(entry.parameters, arity)}
               end)

  @natives (for {module, implementation, library} <- libraries,
                entry <- library.functions,
                entry.kind == :native,
                arity <- entry.arities,
                into: %{} do
              {{module <> "." <> entry.name, arity}, {implementation, String.to_atom(entry.name)}}
            end)
           |> Map.merge(
             # What the search for a regular expression calls is in the module of
             # the regular expressions, which the machine calls with the patterns
             # of the program.
             for {name, arity} <- Ampule.Library.Internal.__library__().functions, into: %{} do
               module =
                 if {String.to_atom(name), arity} in Ampule.Library.Regex.__internal__(),
                   do: Ampule.Library.Regex,
                   else: Ampule.Library.Internal

               {{@internal <> "." <> name, arity}, {module, String.to_atom(name)}}
             end
           )

  # The functions that are written in the language of scripts: the clauses of
  # each, as the forms that the compiler works on. A function with def is one
  # that a script can call, and has a row in the table of its module.
  @scripts (for {module, _implementation, library} <- libraries, reduce: %{} do
              scripts ->
                forms =
                  case Syntax.parse(library.script, %Limits{source_bytes: 1_000_000}) do
                    {:ok, forms} ->
                      forms

                    {:error, {at, message, _hint}} ->
                      raise CompileError,
                        description: "the script of #{module}, at #{inspect(at)}: #{message}"
                  end

                Enum.reduce(forms, scripts, fn
                  {:def, _at, kind, name, parameters, _guard, _body} = clause, scripts ->
                    key = {module, name, length(parameters)}
                    documented = Map.get(@public, key)

                    cond do
                      kind == :def and documented != :script ->
                        raise CompileError,
                          description:
                            "#{module}.#{name}/#{length(parameters)} has no row in its table"

                      kind == :defp and documented != nil ->
                        raise CompileError,
                          description:
                            "#{module}.#{name}/#{length(parameters)} is in the table, and private"

                      true ->
                        Map.update(scripts, key, [clause], &(&1 ++ [clause]))
                    end

                  other, _scripts ->
                    raise CompileError,
                      description:
                        "the script of #{module} has something that is not a function: #{inspect(elem(other, 0))}"
                end)
            end)

  # The functions that a function of the library needs among its arguments. They
  # are read off the guard of its first clause: a call without them is one that
  # no clause takes.
  @callbacks (for {key, [{:def, _at, :def, _name, parameters, guard, _body} | _rest]} <- @scripts,
                  into: %{} do
                {key, Docs.callbacks(parameters, guard)}
              end)

  for {{module, name, arity} = key, :script} <- @public, not is_map_key(@scripts, key) do
    raise CompileError, description: "#{module}.#{name}/#{arity} is in the table, and not written"
  end

  @doc ~S"""
  The modules of the library that a dialect can name, as a script writes them.

  ## Examples

      iex> "Enum" in Ampule.Library.modules()
      true
  """
  @spec modules() :: [String.t(), ...]
  def modules, do: for({name, _module} <- @modules, name != @kernel, do: name)

  @doc ~S"""
  The functions of a module that a script can call, as `{name, arity}` in the
  order of their names. `"Kernel"` gives the functions without a module.

  ## Examples

      iex> {"upcase", 1} in Ampule.Library.functions("String")
      true
      iex> Ampule.Library.functions("File")
      []
  """
  @spec functions(String.t()) :: [{String.t(), non_neg_integer}]
  def functions(module) when is_binary(module) do
    Enum.sort(for {{^module, name, arity}, _kind} <- @public, do: {name, arity})
  end

  @doc false
  # The rows of the table of a module, for the reference of a dialect.
  @spec entries(String.t()) :: [Docs.entry()]
  def entries(module) when is_binary(module), do: Map.get(@entries, module, [])

  @doc false
  # What a call of a script names: a function that is written in Elixir, with
  # the name its node has, one that is written in the language of scripts, or
  # nothing.
  @spec lookup(String.t(), String.t(), non_neg_integer) ::
          {:native, String.t()} | :script | :error
  def lookup(module, name, arity) do
    case @public do
      %{{^module, ^name, ^arity} => :native} -> {:native, module <> "." <> name}
      %{{^module, ^name, ^arity} => :script} -> :script
      _none -> :error
    end
  end

  @doc false
  # What a call inside the library names. It can also name a function that only
  # the library has.
  @spec inside(String.t(), String.t(), non_neg_integer) ::
          {:native, String.t()} | :script | :error
  def inside(@internal, name, arity) do
    if is_map_key(@natives, {@internal <> "." <> name, arity}),
      do: {:native, @internal <> "." <> name},
      else: :error
  end

  def inside(module, name, arity) do
    if is_map_key(@scripts, {module, name, arity}), do: :script, else: lookup(module, name, arity)
  end

  @doc false
  # The clauses of a function that is written in the language of scripts.
  @spec definition(String.t(), String.t(), non_neg_integer) :: [Syntax.form(), ...]
  def definition(module, name, arity), do: Map.fetch!(@scripts, {module, name, arity})

  @doc false
  # The name that a program has for a function that is written in the language
  # of scripts, as its reports show it.
  @spec label(String.t(), String.t(), non_neg_integer) :: String.t()
  def label(@kernel, name, arity), do: "#{name}/#{arity}"
  def label(module, name, arity), do: "#{module}.#{name}/#{arity}"

  @labels (for {module, name, arity} = key <- Map.keys(@scripts), into: %{} do
             if module == @kernel,
               do: {"#{name}/#{arity}", key},
               else: {"#{module}.#{name}/#{arity}", key}
           end)

  @doc false
  # The function that is written in the language of scripts and has that name
  # in a program, or nil. A stored program names the functions that it brings
  # along, and whoever wrote the binary chose those names.
  @spec written(term) :: {String.t(), String.t(), non_neg_integer} | nil
  def written(label), do: Map.get(@labels, label)

  @open (for {{module, name, arity}, :native} <- @public, into: %{} do
           {{module <> "." <> name, arity}, true}
         end)

  @doc false
  # Whether the code of a script can name that function, which is written in
  # Elixir. The others are for the code of the library alone: they count on
  # what that code hands them.
  @spec open?(term, non_neg_integer) :: boolean
  def open?(name, arity), do: is_map_key(@open, {name, arity})

  @doc false
  # What is wrong with a call that no clause of a function of the library takes:
  # the error that names the argument which is not what the function needs. That
  # is a function with the right number of parameters, or what the name of the
  # parameter says. Nil when no argument is found to be wrong. The label is the
  # one of the function, such as "Enum.map/2".
  @spec no_clause(String.t(), [term]) :: {:error, :bad_argument, [term]} | nil
  def no_clause(label, arguments) when is_binary(label) and is_list(arguments) do
    # The label is one of this library, or the call is none of its calls.
    case written(label) do
      {module, name, _arity} ->
        key = {module, name, length(arguments)}
        called = shown(module <> "." <> name)

        no_function(key, called, arguments) ||
          Tools.wrong(called, Map.get(@parameters, key, []), arguments)

      nil ->
        nil
    end
  end

  defp no_function(key, called, arguments) do
    @callbacks
    |> Map.get(key, [])
    |> Enum.find_value(fn {place, parameters} ->
      case Enum.at(arguments, place - 1) do
        %Function{arity: ^parameters} -> nil
        other -> Tools.no_function(called, place, length(arguments), parameters, other)
      end
    end)
  end

  @doc false
  # The module and the name by which the machine calls a function that is
  # written in Elixir, or nil when there is none of that name.
  @spec native(term, non_neg_integer) :: {module, atom} | nil
  def native(name, arity), do: Map.get(@natives, {name, arity})

  @names Map.new(@natives, fn {{name, _arity}, called} -> {called, name} end)

  @doc false
  # The name that the node of a call has in a program that is not linked.
  @spec name({module, atom}) :: String.t()
  def name(called), do: Map.fetch!(@names, called)

  @doc false
  # The numbers of arguments that a function of this name can be called with.
  @spec arities(String.t(), String.t()) :: [non_neg_integer]
  def arities(module, name) do
    Enum.sort(for {{^module, ^name, arity}, _kind} <- @public, do: arity)
  end

  @doc false
  # The names of the functions without a module. They are words of the
  # language: a script and a dialect cannot give them another meaning.
  @spec words() :: [String.t()]
  def words do
    Enum.uniq(for {{@kernel, name, _arity}, _kind} <- @public, do: name)
  end

  @doc false
  # The name of a function as a message shows it.
  @spec shown(String.t()) :: String.t()
  def shown(@kernel <> "." <> name), do: name
  def shown(name), do: name

  @doc false
  # The error for arguments that a function of the library cannot work on.
  @spec refuse(String.t(), atom, [term]) :: {:error, :bad_argument, [term]}
  def refuse(module, name, arguments) when is_atom(name) and is_list(arguments) do
    name = Atom.to_string(name)
    parameters = Map.get(@parameters, {module, name, length(arguments)}, [])
    Tools.refuse(shown(module <> "." <> name), parameters, arguments)
  end
end
