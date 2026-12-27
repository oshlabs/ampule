defmodule Ampule.Compiler do
  @moduledoc false
  # From the forms of a script to a program: a table of numbered nodes in which
  # every name is resolved.
  #
  # One walk does all of it. A variable becomes a numbered slot, a function an
  # entry in the function table, and a call is marked when it stands in tail
  # position. The same walk notes the place in the text of every node it makes
  # and which variables can be seen there, for error reports.
  #
  # ## Nodes
  #
  #     {:lit, value}
  #     {:regex, source, modifiers}        ~r. When the program is linked it becomes
  #                                        {:lit, pattern}, with the pattern as a
  #                                        run holds it, and what the matcher walks
  #                                        goes into the patterns of the program
  #     {:atom, name}                      becomes {:lit, atom} when the program is linked
  #     {:var, slot}
  #     {:tuple, nodes}, {:list, nodes}
  #     {:cons, nodes}                     [a, b | tail]: the last node is the tail
  #     {:map, nodes}                      key, value, key, value, ...
  #     {:update, nodes}                   %{map | key => value}: the map, then as above
  #     {:struct, nodes, {name, fields}}   %Name{field: value}: the values of the
  #                                        fields, in the order of their names
  #     {:restruct, nodes, {name, fields}} %Name{struct | field: value}: the struct,
  #                                        then as above
  #     {:field, node, name}               map.name
  #     {:match, pattern, node}            pattern = node
  #     {:seq, nodes}                      nodes is a tuple of at least two
  #     {:if, condition, then, otherwise}
  #     {:case, subject, clauses}          a clause is {pattern, guard, body}
  #     {:op1, operator, node}
  #     {:op2, operator, left, right}
  #     {:and, left, right}, {:or, ...}    and, or: the left side must be true or false
  #     {:andalso, left, right}, {:orelse, ...}   && and ||
  #     {:interp, nodes}                   "a #{b} c"
  #     {:call, function, arguments, tail?}
  #     {:command, name, arguments}        a call of a command of the dialect. When
  #                                        the program is linked, the name becomes
  #                                        the number of the command in the commands
  #                                        of the program, which have what the
  #                                        machine needs to make the call
  #     {:effect, name, arguments}         a call of an effect of the dialect. When
  #                                        the program is linked, the name becomes
  #                                        the number of the effect in the effects
  #                                        of the program, which have what a run
  #                                        needs to make the request
  #     {:lib, name, arguments}            a call of a function of the library that
  #                                        is written in Elixir. When the program
  #                                        is linked, the name becomes the module
  #                                        and the function that the machine calls
  #     {:context, name}                   @name
  #     {:apply, node, arguments, tail?}   f.(x)
  #     {:fn, function, arity, kept}       makes a function value that keeps the
  #                                        variables in these slots
  #
  # ## Patterns
  #
  #     :pany                              _
  #     {:pvar, slot}                      binds a variable
  #     {:psame, slot}                     a variable that stands in the pattern before
  #     {:ppin, slot}                      ^name
  #     {:plit, value}                     a number, a text, true, false, nil
  #     {:patom, name}                     becomes {:plit, atom} or {:psym, name}
  #     {:ptuple, size, patterns}
  #     {:plist, patterns, tail}           the tail is a pattern, or nil for the end
  #     {:pmap, [{key, pattern}]}          a key is a value, {:atom, name} or {:pin, slot}
  #     {:pstruct, name, [{field, pattern}]}   %Name{field: pattern}
  #     {:pprefix, text, pattern}          "text" <> rest
  #     {:pboth, pattern, pattern}         pattern = pattern
  #
  # ## The library
  #
  # A function of the library that is written in the language of scripts is
  # compiled into the program that calls it, after the code of the script: its
  # functions follow those of the script in the table, and its nodes follow the
  # nodes of the script. The third part of the code says where the code of the
  # script ends, and has the names of the functions after it. A program
  # therefore runs with the library it was compiled with. A program that is
  # stored and loaded must bring the code that this version compiles for those
  # functions (see brought/3 and Ampule.Program.load/3): whoever wrote the
  # binary chose where the code of the script ends, and what stands behind that
  # is looked up in no dialect.
  #
  # ## Blocks and handlers
  #
  # The main flow is function 0. An entry block and a handler for an event are
  # functions as well, after those of def: a block takes nothing, and a handler
  # takes the value of its event, or nothing. The third part of the code lists
  # them: the blocks as {name, key, function}, with nil for a block without a
  # key and {:atom, name} for a key that is an atom, and the handlers as
  # {event, function}. A run starts at the main flow or at a block, and an
  # event puts the handler in the place of what the run was doing.
  #
  # ## Atoms
  #
  # What comes out of compile/3 has every atom of the script as its name, so it
  # is the same for every dialect and holds nothing but tuples, lists, numbers,
  # text and a fixed set of atoms. That form is what a program is known by.
  # link/2 gives every name its form in one dialect: the Elixir atom for a name
  # in the vocabulary, a script atom for any other.
  #
  # ## Variables
  #
  # Every function has its slots, and a function value shares the slots of the
  # function it is written in. A variable gets a slot of its own wherever it is
  # bound, with one exception: a statement that binds a name its own block has
  # bound before uses that slot again. So nothing has to be put back when a branch
  # or a block ends, and a call in tail position finds no frame in its way.
  #
  # A binding can be seen from the next statement on, and in the branches that
  # follow a condition. Bindings made in a branch, in a function value or on the
  # right of and, or, && and || end with it. That way a variable that can be read
  # was bound on every path that leads there.

  alias Ampule.Command
  alias Ampule.Dialect
  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Modules
  alias Ampule.Pattern
  alias Ampule.Render
  alias Ampule.Suggest
  alias Ampule.Symbol
  alias Ampule.Syntax
  alias Ampule.Type

  defstruct nodes: [],
            places: [],
            owners: [],
            next: 0,
            functions: %{},
            labels: %{},
            spaces: %{},
            table: %{},
            function_count: 0,
            # the functions that &name/2 has made, by name and number of arguments
            captures: %{},
            # the functions of the library that are written in the language of
            # scripts and that the program calls, each with its number in the
            # table. While the script is compiled that is {:later, place}: the
            # functions of the library come after all of those of the script.
            wanted: %{},
            # those of them that are still to be compiled
            queue: [],
            # the module and the name of the function of the library that is
            # being compiled, or nil in the code of the script
            library: nil,
            limits: nil,
            # of the dialect: its commands and its effects by name and number of
            # arguments, the names of its context, and its vocabulary by name
            # when a script cannot make up atoms
            commands: %{},
            effects: %{},
            vocabulary: nil,
            # the patterns that the script has written with ~r, each once, with
            # the number of instructions that they take together
            patterns: {%{}, 0},
            # more of the dialect: the features that are switched on, the
            # modules of the library that it has, the names of its context,
            # its entries and its events by name, each with the type of its
            # key or of its value, its whole vocabulary by name, and its
            # structs by the names that a script writes
            dialect: %{
              features: [],
              allowed: :all,
              context: %{},
              entries: %{},
              events: %{},
              names: %{},
              structs: %{}
            },
            # the script modules: the number and the name of the one that is
            # being compiled, with 0 and nil for the script itself, the
            # modules that it imports, the public functions of every module
            # by its name, and for every function the number of the module
            # that it is written in
            modules: %{unit: 0, name: nil, imports: [], tables: %{}, units: %{}},
            # the blocks and the handlers of the script so far, the blocks
            # by their name and key as well, and the functions that a run
            # starts at: the main flow and those two
            starts: %{blocks: [], handlers: [], keys: %{}, roots: %{0 => true}},
            # the variables that the function values of the script keep,
            # all together
            kept: 0,
            # of the function that is being compiled
            owner: 0,
            space: 0,
            next_slot: 0,
            scopes: [],
            visible: %{},
            pending: [],
            # the variables that the pattern being compiled has bound so far
            bound: %{},
            # the slots that were read, as a set: a function value keeps the
            # variables that its body reads and that were bound outside of it
            reads: %{},
            slots: %{}

  @typep state :: %__MODULE__{}
  @typep id :: non_neg_integer

  @arithmetic [:+, :-, :*, :/]
  @comparison [:==, :!=, :<, :<=, :>, :>=]

  @exact [:===, :!==]

  # Written as calls and compiled as operators. These are the functions that a
  # guard can call.
  @operator_calls %{
    {"div", 2} => :div,
    {"rem", 2} => :rem,
    {"abs", 1} => :abs,
    {"length", 1} => :length,
    {"hd", 1} => :hd,
    {"tl", 1} => :tl,
    {"elem", 2} => :elem,
    {"tuple_size", 1} => :tuple_size,
    {"map_size", 1} => :map_size,
    {"byte_size", 1} => :byte_size,
    {"is_map_key", 2} => :is_map_key,
    {"is_integer", 1} => :is_integer,
    {"is_float", 1} => :is_float,
    {"is_number", 1} => :is_number,
    {"is_binary", 1} => :is_binary,
    {"is_atom", 1} => :is_atom,
    {"is_boolean", 1} => :is_boolean,
    {"is_nil", 1} => :is_nil,
    {"is_list", 1} => :is_list,
    {"is_tuple", 1} => :is_tuple,
    {"is_map", 1} => :is_map,
    {"is_struct", 1} => :is_struct,
    {"is_struct", 2} => :is_struct,
    {"is_function", 1} => :is_function,
    {"is_function", 2} => :is_function
  }

  @operator_names @operator_calls |> Map.keys() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  @reserved ~w(if unless case cond with fn def defp import on raise and or not in when do end else true false nil) ++
              @operator_names ++ Library.words()

  # The functions without a module, which a script calls by their name alone.
  @kernel "Kernel"

  @left_out %{
    "spawn" => "spawn is not part of the language: a script has one flow and no processes",
    "spawn_link" =>
      "spawn_link is not part of the language: a script has one flow and no processes",
    "send" => "send is not part of the language: a script has no processes and no messages",
    "receive" =>
      "receive is not part of the language: a script has no messages, it waits by calling an effect of its dialect",
    "try" => "try is not part of the language: a script cannot catch an error",
    "throw" => "throw is not part of the language: a script cannot catch an error",
    "exit" => "exit is not part of the language: a script has no processes",
    "defmacro" => "defmacro is not part of the language: a script has no macros",
    "defmacrop" => "defmacrop is not part of the language: a script has no macros",
    "quote" => "quote is not part of the language: a script has no macros",
    "unquote" => "unquote is not part of the language: a script has no macros",
    "apply" =>
      "apply is not part of the language: call the function by its name, or call a function value with f.()",
    "use" => "use is not part of the language",
    "require" => "require is not part of the language",
    "alias" => "alias is not part of the language",
    "defmodule" => "defmodule is not part of the language: a script module is a file of its own",
    "defprotocol" => "defprotocol is not part of the language: a script has no protocols",
    "defimpl" => "defimpl is not part of the language: a script has no protocols",
    "defstruct" =>
      "defstruct is not part of the language: a script uses the structs of its dialect",
    "for" => "for is not part of the language: a script repeats itself by calling a function"
  }

  @doc ~S"""
  Compiles the forms of a script, and with them the script modules that it is
  built from, as `Ampule.Modules.load/4` gives them.

  Gives the code and the information for error reports, or the place, the message
  and the hint of the first thing that is wrong. For a mistake inside a module
  the name of the module comes last.
  """
  @spec compile([Syntax.form()], Dialect.t(), Limits.t(), [Modules.loaded()]) ::
          {:ok, %{code: tuple, debug: map}}
          | {:error, {Syntax.position() | nil, String.t(), String.t() | nil}}
          | {:error, {Syntax.position() | nil, String.t(), String.t() | nil, String.t()}}
  def compile(forms, %Dialect{} = dialect, %Limits{} = limits, modules \\ [])
      when is_list(forms) and is_list(modules) do
    st = %__MODULE__{
      limits: limits,
      commands: Dialect.calls(dialect),
      effects: Dialect.asks(dialect),
      vocabulary: if(dialect.atoms == :declared, do: Dialect.names(dialect)),
      dialect: %{
        structs: Map.new(dialect.structs, &{&1.name, &1}),
        features: dialect.features,
        allowed: dialect.library,
        context: Map.new(dialect.context, fn {name, _type} -> {Atom.to_string(name), true} end),
        entries: Dialect.entries(dialect),
        events: Dialect.events(dialect),
        names: Dialect.names(dialect)
      }
    }

    {:ok, script(forms, modules, st)}
  catch
    {:compile_error, at, message, hint} -> {:error, {at, message, hint}}
    {:compile_error_in, module, at, message, hint} -> {:error, {at, message, hint, module}}
  end

  @doc ~S"""
  Whether a name with that number of arguments is a word of the language, which
  a command cannot take.
  """
  @spec word?(String.t(), non_neg_integer) :: boolean
  def word?(name, arity) when is_binary(name) and is_integer(arity) and arity >= 0 do
    name in @reserved or is_map_key(@left_out, name)
  end

  @doc ~S"""
  The functions of the language that are written as calls, as `{name, arity}`,
  in the order of their names.
  """
  @spec functions() :: [{String.t(), non_neg_integer}]
  def functions, do: @operator_calls |> Map.keys() |> Enum.sort()

  @doc ~S"""
  Makes the code ready to run in one dialect.

  Every atom gets its form, from the names of the vocabulary, and every name of
  a struct becomes its module. What the dialect shares comes along with the
  code, for the values that the host hands to the script.

  Three tables come along as well, as the last part of the code: the patterns
  that the script writes with `~r`, as the matcher walks them, what the machine
  needs to call each command that the script calls, and what a run needs to
  make the request of each effect. Each of them is there once. The node of a
  call has the number of its command or its effect, and the node of a pattern
  has the pattern as a run holds it, which is how it is written.

  The tables are why a program weighs about the same in a copy as it does in
  memory. In version 0.1.0 every node held what it called, and all the nodes
  of one pattern held the one term of it. The BEAM copies a term without its
  sharing: a script of 253 KB that wrote one pattern 11,000 times was a program
  of 0.9 MB in memory and of 2.7 GB the moment it was sent to another process.
  """
  @spec link(
          tuple,
          Ampule.Exposed.shared(),
          %{{String.t(), non_neg_integer} => Dialect.command()},
          %{{String.t(), non_neg_integer} => tuple}
        ) :: tuple
  def link({nodes, functions, library}, names, commands, effects)
      when is_map(names) and is_map(commands) and is_map(effects) do
    list = Tuple.to_list(nodes)
    {command_numbers, commands} = called(list, :command, commands, &Command.spec/1)
    {effect_numbers, effects} = called(list, :effect, effects, & &1)
    patterns = Pattern.table(for {:regex, source, modifiers} <- list, do: {source, modifiers})

    # While the code is linked, the structs are found by the names that the
    # code has for them.
    shared = names

    names =
      for {module, %{name: name}} <- shared, is_atom(module), into: shared do
        {{:struct, name}, module}
      end

    nodes =
      list
      |> Enum.map(&(&1 |> link_call(command_numbers, effect_numbers) |> link_node(names)))
      |> List.to_tuple()

    functions =
      functions
      |> Tuple.to_list()
      |> Enum.map(fn {arity, clauses} -> {arity, Enum.map(clauses, &link_clause(&1, names))} end)
      |> List.to_tuple()

    {nodes, functions, library, shared, {patterns, commands, effects}}
  end

  # What the calls of one kind call, each once and in the order of the names:
  # the number of each, by its name and its number of arguments, and the table
  # of what each is described by. The names are those of the dialect.
  defp called(nodes, kind, known, described) do
    keys =
      for({^kind, name, arguments} <- nodes, do: {name, length(arguments)})
      |> Enum.sort()
      |> Enum.dedup()

    table = keys |> Enum.map(&described.(Map.fetch!(known, &1))) |> List.to_tuple()
    {keys |> Enum.with_index() |> Map.new(), table}
  end

  defp link_call({:lib, name, arguments}, _commands, _effects),
    do: {:lib, Library.native(name, length(arguments)), arguments}

  defp link_call({:command, name, arguments}, commands, _effects),
    do: {:command, Map.fetch!(commands, {name, length(arguments)}), arguments}

  defp link_call({:effect, name, arguments}, _commands, effects),
    do: {:effect, Map.fetch!(effects, {name, length(arguments)}), arguments}

  defp link_call(node, _commands, _effects), do: node

  defp link_node({:atom, name}, names), do: {:lit, atom(name, names)}

  defp link_node({:regex, source, modifiers}, _names),
    do: {:lit, %Pattern{source: source, modifiers: modifiers}}

  defp link_node({:field, node, name}, names), do: {:field, node, atom(name, names)}

  defp link_node({kind, ids, {name, fields}}, names) when kind in [:struct, :restruct] do
    {kind, ids, {Map.fetch!(names, {:struct, name}), Enum.map(fields, &Map.fetch!(names, &1))}}
  end

  defp link_node({:op1, {:is_struct, name}, operand}, names),
    do: {:op1, {:is_struct, Map.fetch!(names, {:struct, name})}, operand}

  defp link_node({:match, pattern, node}, names),
    do: {:match, link_pattern(pattern, names), node}

  defp link_node({:case, subject, clauses}, names),
    do: {:case, subject, Enum.map(clauses, &link_clause(&1, names))}

  defp link_node({:with, steps, body, clauses}, names) do
    steps = steps |> Tuple.to_list() |> Enum.map(&link_clause(&1, names)) |> List.to_tuple()
    {:with, steps, body, clauses && Enum.map(clauses, &link_clause(&1, names))}
  end

  defp link_node(node, _names), do: node

  defp link_clause({patterns, guard, body}, names) when is_list(patterns),
    do: {Enum.map(patterns, &link_pattern(&1, names)), link_guard(guard, names), body}

  defp link_clause({pattern, guard, body}, names),
    do: {link_pattern(pattern, names), link_guard(guard, names), body}

  defp link_guard({:atom, name}, names), do: {:lit, atom(name, names)}

  defp link_guard({kind, parts}, names) when kind in [:tuple, :list, :range],
    do: {kind, Enum.map(parts, &link_guard(&1, names))}

  defp link_guard({:op1, {:is_struct, name}, operand}, names),
    do: {:op1, {:is_struct, Map.fetch!(names, {:struct, name})}, link_guard(operand, names)}

  defp link_guard({:op1, operator, operand}, names),
    do: {:op1, operator, link_guard(operand, names)}

  defp link_guard({:field, operand, name}, names),
    do: {:field, link_guard(operand, names), atom(name, names)}

  defp link_guard({:op2, operator, left, right}, names),
    do: {:op2, operator, link_guard(left, names), link_guard(right, names)}

  defp link_guard({kind, left, right}, names) when kind in [:and, :or, :when],
    do: {kind, link_guard(left, names), link_guard(right, names)}

  defp link_guard(guard, _names), do: guard

  defp link_pattern({:patom, name}, names) do
    case atom(name, names) do
      %Symbol{} -> {:psym, name}
      atom -> {:plit, atom}
    end
  end

  defp link_pattern({:ptuple, size, patterns}, names),
    do: {:ptuple, size, Enum.map(patterns, &link_pattern(&1, names))}

  defp link_pattern({:plist, patterns, tail}, names) do
    {:plist, Enum.map(patterns, &link_pattern(&1, names)),
     if(tail, do: link_pattern(tail, names))}
  end

  defp link_pattern({:pmap, pairs}, names) do
    {:pmap,
     Enum.map(pairs, fn
       {{:atom, name}, pattern} -> {atom(name, names), link_pattern(pattern, names)}
       {key, pattern} -> {key, link_pattern(pattern, names)}
     end)}
  end

  defp link_pattern({:pstruct, name, pairs}, names) do
    {:pstruct, Map.fetch!(names, {:struct, name}),
     Enum.map(pairs, fn {field, pattern} ->
       {Map.fetch!(names, field), link_pattern(pattern, names)}
     end)}
  end

  defp link_pattern({:pprefix, text, pattern}, names),
    do: {:pprefix, text, link_pattern(pattern, names)}

  defp link_pattern({:pboth, one, other}, names),
    do: {:pboth, link_pattern(one, names), link_pattern(other, names)}

  defp link_pattern(pattern, _names), do: pattern

  defp atom(name, names) do
    case names do
      %{^name => atom} -> atom
      _script_atom -> %Symbol{name: name}
    end
  end

  @doc ~S"""
  The code as it was before it was linked: every atom as its name, and every
  command and effect as its name. This is the form in which a program is stored.
  """
  @spec unlink(tuple) :: tuple
  def unlink({nodes, functions, library, _names, {_patterns, commands, effects}}) do
    nodes =
      nodes
      |> Tuple.to_list()
      |> Enum.map(&unlink_node(&1, commands, effects))
      |> List.to_tuple()

    functions =
      functions
      |> Tuple.to_list()
      |> Enum.map(fn {arity, clauses} -> {arity, Enum.map(clauses, &unlink_clause/1)} end)
      |> List.to_tuple()

    {nodes, functions, library}
  end

  # nil, true and false are written out in the code as they are, so every other
  # atom in it was a name.
  defguardp is_named(atom) when is_atom(atom) and atom not in [nil, true, false]

  defp unlink_node({:command, number, arguments}, commands, _effects) do
    {_module, function, _params, _result, _cost, _label} = elem(commands, number)
    {:command, Atom.to_string(function), arguments}
  end

  defp unlink_node({:effect, number, arguments}, _commands, effects) do
    {name, _params, _defaults, _type, _savepoint, _label} = elem(effects, number)
    {:effect, Atom.to_string(name), arguments}
  end

  defp unlink_node(node, _commands, _effects), do: unlink_node(node)

  defp unlink_node({:lit, atom}) when is_named(atom), do: {:atom, Atom.to_string(atom)}
  defp unlink_node({:lit, %Symbol{name: name}}), do: {:atom, name}

  defp unlink_node({:lit, %Pattern{source: source, modifiers: modifiers}}),
    do: {:regex, source, modifiers}

  defp unlink_node({:field, node, key}), do: {:field, node, name(key)}

  defp unlink_node({kind, ids, {module, fields}}) when kind in [:struct, :restruct],
    do: {kind, ids, {inspect(module), Enum.map(fields, &Atom.to_string/1)}}

  defp unlink_node({:op1, {:is_struct, module}, operand}),
    do: {:op1, {:is_struct, inspect(module)}, operand}

  defp unlink_node({:match, pattern, node}), do: {:match, unlink_pattern(pattern), node}

  defp unlink_node({:case, subject, clauses}),
    do: {:case, subject, Enum.map(clauses, &unlink_clause/1)}

  defp unlink_node({:with, steps, body, clauses}) do
    steps = steps |> Tuple.to_list() |> Enum.map(&unlink_clause/1) |> List.to_tuple()
    {:with, steps, body, clauses && Enum.map(clauses, &unlink_clause/1)}
  end

  defp unlink_node({:lib, called, arguments}), do: {:lib, Library.name(called), arguments}

  defp unlink_node(node), do: node

  defp unlink_clause({patterns, guard, body}) when is_list(patterns),
    do: {Enum.map(patterns, &unlink_pattern/1), unlink_guard(guard), body}

  defp unlink_clause({pattern, guard, body}),
    do: {unlink_pattern(pattern), unlink_guard(guard), body}

  defp unlink_guard({:lit, atom}) when is_named(atom), do: {:atom, Atom.to_string(atom)}
  defp unlink_guard({:lit, %Symbol{name: name}}), do: {:atom, name}

  defp unlink_guard({kind, parts}) when kind in [:tuple, :list, :range],
    do: {kind, Enum.map(parts, &unlink_guard/1)}

  defp unlink_guard({:op1, {:is_struct, module}, operand}),
    do: {:op1, {:is_struct, inspect(module)}, unlink_guard(operand)}

  defp unlink_guard({:op1, operator, operand}), do: {:op1, operator, unlink_guard(operand)}
  defp unlink_guard({:field, operand, key}), do: {:field, unlink_guard(operand), name(key)}

  defp unlink_guard({:op2, operator, left, right}),
    do: {:op2, operator, unlink_guard(left), unlink_guard(right)}

  defp unlink_guard({kind, left, right}) when kind in [:and, :or, :when],
    do: {kind, unlink_guard(left), unlink_guard(right)}

  defp unlink_guard(guard), do: guard

  defp unlink_pattern({:plit, atom}) when is_named(atom), do: {:patom, Atom.to_string(atom)}
  defp unlink_pattern({:psym, name}), do: {:patom, name}

  defp unlink_pattern({:ptuple, size, patterns}),
    do: {:ptuple, size, Enum.map(patterns, &unlink_pattern/1)}

  defp unlink_pattern({:plist, patterns, tail}),
    do: {:plist, Enum.map(patterns, &unlink_pattern/1), if(tail, do: unlink_pattern(tail))}

  defp unlink_pattern({:pmap, pairs}) do
    {:pmap,
     Enum.map(pairs, fn
       {atom, pattern} when is_named(atom) ->
         {{:atom, Atom.to_string(atom)}, unlink_pattern(pattern)}

       {%Symbol{name: name}, pattern} ->
         {{:atom, name}, unlink_pattern(pattern)}

       {key, pattern} ->
         {key, unlink_pattern(pattern)}
     end)}
  end

  defp unlink_pattern({:pstruct, module, pairs}) do
    {:pstruct, inspect(module),
     Enum.map(pairs, fn {field, pattern} -> {Atom.to_string(field), unlink_pattern(pattern)} end)}
  end

  defp unlink_pattern({:pprefix, text, pattern}), do: {:pprefix, text, unlink_pattern(pattern)}

  defp unlink_pattern({:pboth, one, other}),
    do: {:pboth, unlink_pattern(one), unlink_pattern(other)}

  defp unlink_pattern(pattern), do: pattern

  defp name(%Symbol{name: name}), do: name
  defp name(atom) when is_atom(atom), do: Atom.to_string(atom)

  @spec fail(Syntax.position() | nil, String.t()) :: no_return
  defp fail(at, message), do: fail(at, message, nil)

  @spec fail(Syntax.position() | nil, String.t(), String.t() | nil) :: no_return
  defp fail(at, message, hint), do: throw({:compile_error, at, message, hint})

  # ------------------------------------------------------------ the script

  defp script(forms, modules, st) do
    {imports, rest} = Enum.split_with(forms, &match?({:call, _, "import", _, _}, &1))
    {definitions, rest} = Enum.split_with(rest, &match?({:def, _, _, _, _, _, _}, &1))
    {handlers, rest} = Enum.split_with(rest, &match?({:call, _, "on", _, _}, &1))
    {blocks, main} = Enum.split_with(rest, &block?(&1, st))
    functions = grouped(definitions)
    main_flow!(main, st)

    # Functions can be seen in the whole script, whatever the order. So all of
    # them get their number before anything is compiled: those of the script,
    # and then those of each module. The main flow is number 0.
    st = Enum.reduce(functions, %{st | function_count: 1}, &declare/2)
    table = st.table
    {units, st} = modules |> Enum.with_index(1) |> Enum.map_reduce(st, &declared/2)
    st = imported(imports, %{st | table: table})

    st =
      function(st, 0, "the main flow", fn st ->
        {id, st} = scoped(st, &block(main, {1, 1}, false, &1))
        {{0, [{[], nil, id}]}, st}
      end)

    st = Enum.reduce(functions, st, &definition/2)
    st = Enum.reduce(blocks, st, &entry_block/2)
    st = Enum.reduce(handlers, st, &handler/2)
    st = Enum.reduce(units, st, &unit/2)

    # Here the code of the script and of its modules ends. What follows are the
    # functions of the library that it calls.
    script_nodes = st.next
    script_functions = st.function_count
    st = library(st)

    count = st.function_count
    functions = for index <- 0..(count - 1), do: Map.fetch!(st.functions, index)
    names = for index <- script_functions..(count - 1)//1, do: Map.fetch!(st.labels, index)

    %{
      code:
        {st.nodes |> Enum.reverse() |> List.to_tuple(), List.to_tuple(functions),
         {script_nodes, script_functions, names, Enum.reverse(st.starts.blocks),
          for({event, index, _at} <- Enum.reverse(st.starts.handlers), do: {event, index}),
          for(unit <- units, do: {unit.first, unit.count})}},
      debug: %{
        places: st.places |> Enum.reverse() |> List.to_tuple(),
        owners: st.owners |> Enum.reverse() |> List.to_tuple(),
        labels: List.to_tuple(for index <- 0..(count - 1), do: Map.fetch!(st.labels, index)),
        spaces: List.to_tuple(for index <- 0..(count - 1), do: Map.fetch!(st.spaces, index)),
        units:
          List.to_tuple(for index <- 0..(count - 1), do: Map.fetch!(st.modules.units, index)),
        slots: st.slots
      }
    }
  end

  # ------------------------------------------------------------ script modules
  #
  # A module is compiled into the program of the script that names it: its
  # functions follow those of the script in the table, and are code of the
  # script like them. What differs is what a name means inside of it. A module
  # sees its own functions and those of the modules that it imports itself.

  # The functions of a module get their numbers, one after the other, and those
  # of def are what other code can call.
  defp declared({%{name: name, body: body}, number}, st) do
    within(name, fn ->
      {imports, definitions} = Enum.split_with(body, &match?({:call, _, "import", _, _}, &1))
      groups = grouped(definitions)
      first = st.function_count
      modules = %{st.modules | unit: number, name: name}
      st = Enum.reduce(groups, %{st | table: %{}, modules: modules}, &declare/2)
      public = Map.take(st.table, for({key, :def, _at, _clauses} <- groups, do: entry(key)))

      unit = %{
        name: name,
        number: number,
        table: st.table,
        groups: groups,
        imports: imports,
        first: first,
        count: st.function_count - first
      }

      tables = Map.put(st.modules.tables, name, public)
      {unit, %{st | modules: %{st.modules | unit: 0, name: nil, tables: tables}}}
    end)
  end

  # Compiles the functions of a module.
  defp unit(unit, st) do
    within(unit.name, fn ->
      modules = %{st.modules | unit: unit.number, name: unit.name}
      st = imported(unit.imports, %{st | table: unit.table, captures: %{}, modules: modules})
      Enum.reduce(unit.groups, st, &definition/2)
    end)
  end

  # A mistake inside a module is one of that module.
  defp within(module, compile) do
    compile.()
  catch
    {:compile_error, at, message, hint} ->
      throw({:compile_error_in, module, at, message, hint})
  end

  # The import lines of the script or of a module: from here on, a name that
  # is no function of its own is looked for in these modules.
  defp imported(imports, st) do
    names = imports |> Enum.map(&import!(&1, st)) |> Enum.uniq()
    %{st | modules: %{st.modules | imports: names}}
  end

  defp import!({:call, at, "import", args, blocks}, st) do
    feature(:import, "import", at, st)

    case {args, blocks} do
      {[{:other, _at, {:module, names}}], nil} ->
        import_named!(Enum.join(names, "."), at, st)

      {[{:other, _at, {:module, _names}} | _more], _blocks} ->
        fail(
          at,
          "import takes the name of a module and nothing else, as in import Routing",
          "a function of a module can also be called with the name of the module, " <>
            "as in Routing.target(number)"
        )

      _other ->
        fail(at, "import takes the name of a module, as in import Routing")
    end
  end

  defp import_named!(module, at, st) do
    cond do
      module == st.modules.name ->
        fail(at, "a module cannot import itself")

      module == @kernel ->
        fail(
          at,
          "import is for script modules, and Kernel is a module of the library",
          "its functions are called without the name of a module, as in round(2.5)"
        )

      module in Library.modules() ->
        fail(
          at,
          "import is for script modules, and #{module} is a module of the library",
          "its functions are called with the name of the module, as in #{module}.name(...)"
        )

      not is_map_key(st.modules.tables, module) ->
        unavailable(module, at, st)

      true ->
        module
    end
  end

  @spec unavailable(String.t(), Syntax.position() | nil, map) :: no_return
  defp unavailable(module, at, st) do
    known = Enum.sort(Library.modules() ++ Map.keys(st.modules.tables))
    best = Suggest.closest(module, known)
    fail(at, "module #{cut(module)} is not available", best && "did you mean #{best}?")
  end

  # The name of a function as reports and messages have it.
  defp function_label(name, arity, %{modules: %{name: nil}}), do: "#{cut(name)}/#{arity}"

  defp function_label(name, arity, %{modules: %{name: module}}),
    do: "#{module}.#{cut(name)}/#{arity}"

  # A call of a function of a module by the name of the module. Only what the
  # module defines with def can be called from outside of it.
  defp module_call(module, name, args, at, tail?, st) do
    arity = length(args)
    key = entry({name, arity})

    case st.modules.tables do
      %{^module => %{^key => index}} ->
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        {{:call, index, ids, tail? and not root?(st)}, st}

      %{^module => public} ->
        fail(
          at,
          "#{module}.#{cut(name)}/#{arity} is not defined or is private",
          module_hint(module, name, arity, listed(public))
        )
    end
  end

  defp module_hint(module, name, arity, public) do
    cond do
      nearest = nearest_arity(public, name, arity) ->
        "did you mean #{module}.#{cut(name)}/#{nearest}?"

      best = Suggest.closest(name, for({known, ^arity} <- public, do: known)) ->
        "did you mean #{module}.#{best}/#{arity}?"

      true ->
        nil
    end
  end

  # Whether a name is that of a script module of this program. The library is
  # compiled apart from them.
  defp script_module?(module, st),
    do: st.library == nil and is_map_key(st.modules.tables, module)

  # The modules that the code being compiled imports and that have a function
  # of this name for this number of arguments, each with the number of that
  # function.
  defp imported_from(key, st) do
    for module <- st.modules.imports,
        index = st.modules.tables[module][key],
        index != nil,
        do: {module, index}
  end

  # ------------------------------------------------------------ blocks and handlers

  # A call at the top level with the name of an entry of the dialect is a block.
  defp block?({:call, _at, name, _args, _blocks}, st), do: is_map_key(st.dialect.entries, name)
  defp block?(_form, _st), do: false

  # In a dialect with entries a script has no main flow.
  defp main_flow!([], _st), do: :ok

  defp main_flow!(_statements, %{dialect: %{entries: entries}}) when map_size(entries) == 0,
    do: :ok

  defp main_flow!([first | _rest], st) do
    {name, type} = st.dialect.entries |> Enum.sort() |> hd()
    example = if type, do: "#{name} ... do", else: "#{name} do"

    fail(
      elem(first, 1),
      "this stands outside of a block, and a script of this dialect has no main flow",
      "what a script does is written inside a block, as in #{example} ... end"
    )
  end

  # A function that a run starts at. Its calls leave their mark on the stack
  # like those of the main flow.
  defp root(st, label, parameters, body) do
    index = st.function_count
    starts = %{st.starts | roots: Map.put(st.starts.roots, index, true)}
    st = %{st | function_count: index + 1, starts: starts}

    st =
      function(st, index, label, fn st ->
        {clause, st} = scoped(st, &clause(parameters, nil, body, &1))
        {{length(parameters), [clause]}, st}
      end)

    {index, st}
  end

  # route "internal" do ... end
  defp entry_block({:call, at, name, args, blocks}, st) do
    key = block_key(Map.fetch!(st.dialect.entries, name), name, args, at, st)
    label = block_label(name, key)
    body = do_block(blocks, at, "a #{name} block")

    # A script writes the keys of its blocks, and can write them so that a map
    # cannot tell them apart by their hash. So the map has a block by the
    # SHA-256 of its name and key, which no script chooses.
    known = :crypto.hash(:sha256, :erlang.term_to_binary({name, key}))

    if is_map_key(st.starts.keys, known),
      do: fail(at, "the block #{label} is written twice")

    {index, st} = root(st, label, [], body)
    starts = st.starts

    %{
      st
      | starts: %{
          starts
          | blocks: [{name, key, index} | starts.blocks],
            keys: Map.put(starts.keys, known, true)
        }
    }
  end

  defp block_label(name, nil), do: name
  defp block_label(name, {:atom, key}), do: "#{name} #{written(key)}"
  defp block_label(name, key) when is_integer(key), do: "#{name} #{key}"
  defp block_label(name, key) when is_binary(key), do: "#{name} #{Render.text(key, 40)}"

  defp do_block([{"do", {:clauses, _clauses}}], at, what) do
    fail(
      at,
      "#{what} holds what the script does, and this one holds clauses with ->",
      "clauses with -> stand inside case, cond, with and fn"
    )
  end

  defp do_block([{"do", body}], _at, _what), do: body
  defp do_block(_other, at, what), do: fail(at, "#{what} is written with do ... end")

  # The key of a block, as it stands in the code: a text, a whole number, or
  # {:atom, name}. It is of the type that the entry declares.
  defp block_key(nil, _name, [], _at, _st), do: nil

  defp block_key(nil, name, _args, at, _st),
    do: fail(at, "a #{name} block has no key", "it is written as #{name} do ... end")

  defp block_key(type, name, [form], _at, st) do
    {key, value} = written_key(form, name, st)

    if not Type.check(type, value) do
      fail(
        elem(form, 1),
        "the key of a #{name} block is #{Type.words(type)}, " <>
          "and this is #{Render.text(value, 40, st.dialect.names)}"
      )
    end

    key
  end

  defp block_key(_type, name, [], at, _st) do
    fail(
      at,
      "a #{name} block has a key, which says which one it is",
      "it is written as #{name} ... do ... end"
    )
  end

  defp block_key(_type, name, _several, at, _st), do: fail(at, "a #{name} block has one key")

  # The key as the code holds it, and as a value.
  defp written_key({:literal, at, value}, _name, st) when is_binary(value) or is_integer(value) do
    value = literal(value, at, st)
    {value, value}
  end

  defp written_key({:unary, at, :-, {:literal, _, number}}, _name, st) when is_integer(number) do
    value = literal(-number, at, st)
    {value, value}
  end

  defp written_key({:atom, at, atom}, _name, st) when atom not in ["nil", "true", "false"] do
    atom = declared(atom, at, st)

    case st.dialect.names do
      %{^atom => known} -> {{:atom, atom}, known}
      _script_atom -> {{:atom, atom}, %Symbol{name: atom}}
    end
  end

  defp written_key(form, name, _st) do
    fail(
      elem(form, 1),
      "the key of a #{name} block is written out: a text, a whole number or an atom"
    )
  end

  # on :hangup, cause do ... end
  defp handler({:call, at, "on", args, blocks}, st) do
    if map_size(st.dialect.events) == 0,
      do: fail(at, "this dialect has no events, so a script has no handlers")

    {event, parameter} =
      case args do
        [{:atom, _at, event}] -> {event, nil}
        [{:atom, _at, event}, parameter] -> {event, parameter}
        _other -> fail(at, "a handler is written as on :event, value do ... end")
      end

    parameters = handler_parameters(event, parameter, at, st)
    body = do_block(blocks, at, "a handler")

    case List.keyfind(st.starts.handlers, event, 0) do
      {_event, _index, {line, _column}} ->
        fail(at, "there is a handler on #{written(event)} already, at line #{line}")

      nil ->
        {index, st} = root(st, "the handler on #{written(event)}", parameters, body)
        %{st | starts: %{st.starts | handlers: [{event, index, at} | st.starts.handlers]}}
    end
  end

  # What a handler takes: the value of its event in a variable, or nothing.
  defp handler_parameters(event, parameter, at, st) do
    case {st.dialect.events, parameter} do
      {%{^event => _type}, nil} ->
        []

      {%{^event => nil}, _parameter} ->
        fail(
          at,
          "the event #{written(event)} comes without a value",
          "its handler is written as on #{written(event)} do ... end"
        )

      {%{^event => _type}, {:variable, _at, _name}} ->
        [parameter]

      {%{^event => _type}, _pattern} ->
        fail(
          elem(parameter, 1),
          "a handler takes the value of its event in a variable, " <>
            "as in on #{written(event)}, value do ... end",
          "what the value is can be looked at inside the handler, with case"
        )

      _unknown ->
        best = Suggest.closest(event, st.dialect.events |> Map.keys() |> Enum.sort())

        fail(
          at,
          "event #{written(event)} is not part of this dialect",
          best && "did you mean #{written(best)}?"
        )
    end
  end

  # What is written like a call and is none: a word that the language leaves
  # out, and what stands at the top level of a script only.
  defp call!(name, blocks, at, st) do
    cond do
      is_map_key(@left_out, name) ->
        fail(at, Map.fetch!(@left_out, name))

      name == "on" ->
        fail(at, "a handler stands at the top level of a script, beside its functions")

      name == "import" ->
        fail(at, "import stands at the top level of a script, beside its functions")

      is_map_key(st.dialect.entries, name) and blocks != nil ->
        fail(at, "a #{name} block stands at the top level of a script, beside its functions")

      is_map_key(st.dialect.entries, name) ->
        fail(
          at,
          "#{name} is a block of this dialect, and a block cannot be called",
          "what two blocks share goes into a function"
        )

      blocks != nil ->
        not_part(at)

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------ the library
  #
  # The functions of the library that are written in the language of scripts
  # are compiled like those of a script, from the forms that Ampule.Library
  # holds. Every feature is there for them, whatever the dialect has, and they
  # see nothing of the dialect.

  defp library(%{wanted: wanted} = st) when map_size(wanted) == 0, do: st

  defp library(st) do
    first = st.function_count

    # The script named them before they had a number. They get their numbers
    # in the order in which the script named them.
    keys =
      st.wanted
      |> Enum.sort_by(fn {_key, {:later, place}} -> place end)
      |> Enum.map(&elem(&1, 0))

    wanted = keys |> Enum.with_index(first) |> Map.new()

    nodes =
      Enum.map(st.nodes, fn
        {:call, {:later, place}, arguments, tail?} -> {:call, first + place, arguments, tail?}
        node -> node
      end)

    compile_library(%{
      st
      | wanted: wanted,
        queue: keys,
        nodes: nodes,
        function_count: first + length(keys),
        dialect: %{
          st.dialect
          | features: Dialect.features(),
            allowed: :all,
            context: %{},
            entries: %{},
            events: %{}
        },
        modules: %{st.modules | unit: 0, name: nil, imports: [], tables: %{}},
        vocabulary: nil,
        commands: %{},
        effects: %{},
        captures: %{}
    })
  end

  defp compile_library(%{queue: []} = st), do: st

  defp compile_library(%{queue: [{module, name, arity} = key | queue]} = st) do
    clauses = Library.definition(module, name, arity)
    st = %{st | queue: queue, library: {module, name}}

    st =
      function(st, Map.fetch!(st.wanted, key), Library.label(module, name, arity), fn st ->
        {clauses, st} = Enum.map_reduce(clauses, st, &definition_clause/2)
        {{arity, clauses}, st}
      end)

    compile_library(st)
  end

  @doc ~S"""
  The functions of the library that a program brings along, as they are compiled
  behind a script whose own code has that many nodes and functions and names
  these functions of the library, in the order of their numbers.

  A stored program is held to this. What stands behind the code of its script is
  code of Ampule's own, which is written with every feature and is not looked up
  in a dialect, so it has to be the code that this function gives.
  """
  @spec brought([{String.t(), String.t(), non_neg_integer}], non_neg_integer, pos_integer) :: %{
          nodes: [tuple],
          places: [tuple],
          owners: [non_neg_integer],
          functions: [tuple],
          labels: [String.t()],
          spaces: [non_neg_integer],
          units: [non_neg_integer],
          slots: map
        }
  def brought(keys, script_nodes, script_functions)
      when is_list(keys) and is_integer(script_nodes) and is_integer(script_functions) do
    st =
      compile_library(%__MODULE__{
        limits: %Limits{},
        next: script_nodes,
        function_count: script_functions + length(keys),
        wanted: keys |> Enum.with_index(script_functions) |> Map.new(),
        queue: keys,
        dialect: %{%__MODULE__{}.dialect | features: Dialect.features()}
      })

    indexes = script_functions..(st.function_count - 1)//1

    %{
      nodes: Enum.reverse(st.nodes),
      places: Enum.reverse(st.places),
      owners: Enum.reverse(st.owners),
      functions: for(index <- indexes, do: Map.fetch!(st.functions, index)),
      labels: for(index <- indexes, do: Map.fetch!(st.labels, index)),
      spaces: for(index <- indexes, do: Map.fetch!(st.spaces, index)),
      units: for(index <- indexes, do: Map.fetch!(st.modules.units, index)),
      slots: st.slots
    }
  end

  # The number of a function of the library in the table of functions. The
  # first call of one puts it on the list of what is to be compiled.
  defp want(key, st) do
    case st.wanted do
      %{^key => number} ->
        {number, st}

      wanted when st.library == nil ->
        number = {:later, map_size(wanted)}
        {number, %{st | wanted: Map.put(wanted, key, number)}}

      wanted ->
        number = st.function_count

        {number,
         %{
           st
           | wanted: Map.put(wanted, key, number),
             queue: [key | st.queue],
             function_count: number + 1
         }}
    end
  end

  # The node for a call of a function of the library. What is called is looked
  # up before the arguments are compiled.
  defp library_call(module, name, args, at, tail?, st) do
    arity = length(args)

    found =
      if st.library == nil,
        do: Library.lookup(module, name, arity),
        else: Library.inside(module, name, arity)

    case found do
      {:native, key} ->
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        {{:lib, key, ids}, st}

      :script ->
        {number, st} = want({module, name, arity}, st)
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        {{:call, number, ids, library_tail?(module, name, tail?, st)}, st}

      :error ->
        fail(
          at,
          "#{cut(module)}.#{cut(name)}/#{arity} is not a function of the library",
          library_hint(module, name, arity)
        )
    end
  end

  # A call from a script takes the place of its caller like any other call. A
  # function of the library leaves a frame when it calls one of another name, so
  # that a report can say which function of the library the script called.
  defp library_tail?(_module, _name, tail?, %{library: nil} = st), do: tail? and not root?(st)
  defp library_tail?(module, name, tail?, st), do: tail? and st.library == {module, name}

  defp library_hint(module, name, arity) do
    names = module |> Library.functions() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    case Library.arities(module, name) do
      [] ->
        best = Suggest.closest(name, names)
        best && "did you mean #{module}.#{best}/#{nearest(Library.arities(module, best), arity)}?"

      arities ->
        "did you mean #{module}.#{name}/#{nearest(arities, arity)}?"
    end
  end

  defp nearest(arities, arity), do: Enum.min_by(arities, &{abs(&1 - arity), &1})

  # Whether a script can name this module, and the message when it cannot.
  defp module!(module, at, st) do
    cond do
      st.library != nil ->
        :ok

      module == @kernel ->
        fail(
          at,
          "module Kernel is not available",
          "its functions are called without the name of a module, as in round(2.5)"
        )

      module not in Library.modules() ->
        unavailable(module, at, st)

      module == "Regex" and :regex not in st.dialect.features ->
        fail(
          at,
          "the module Regex is switched off in this dialect",
          "it works on the patterns that ~r writes, which are switched off as well"
        )

      st.dialect.allowed != :all and module not in st.dialect.allowed ->
        fail(at, "the module #{module} of the library is switched off in this dialect")

      true ->
        :ok
    end
  end

  # Compiles a function of the script, with all of its clauses.
  defp definition({{name, arity} = key, _kind, _at, clauses}, st) do
    function(st, Map.fetch!(st.table, entry(key)), function_label(name, arity, st), fn st ->
      {clauses, st} = Enum.map_reduce(clauses, st, &definition_clause/2)
      {{arity, clauses}, st}
    end)
  end

  defp definition_clause({:def, _, _, _, parameters, guard, body}, st),
    do: scoped(st, &clause(parameters, guard, body, &1))

  # The functions of a script, in the order they are written, each with its
  # clauses. A function with several clauses is written as one def after the
  # other, all of them def or all of them defp.
  defp grouped(definitions) do
    {groups, _seen} =
      Enum.reduce(definitions, {[], %{}}, fn definition, {groups, seen} ->
        {:def, at, kind, name, parameters, _guard, _body} = definition
        key = {name, length(parameters)}
        entry = entry(key)

        case groups do
          [{^key, ^kind, first, clauses} | rest] ->
            {[{key, kind, first, [definition | clauses]} | rest], seen}

          [{^key, _other, _first, _clauses} | _rest] ->
            fail(at, "#{cut(name)}/#{length(parameters)} is defined with def and with defp")

          _other when is_map_key(seen, entry) ->
            fail(
              at,
              "the clauses of #{cut(name)}/#{length(parameters)} do not stand together",
              "a function with several clauses is written as one #{kind} after the other"
            )

          _other ->
            {[{key, kind, at, [definition]} | groups], Map.put(seen, entry, true)}
        end
      end)

    groups
    |> Enum.reverse()
    |> Enum.map(fn {key, kind, at, clauses} -> {key, kind, at, Enum.reverse(clauses)} end)
  end

  defp declare({{name, arity} = key, _kind, at, _clauses}, st) do
    cond do
      # A module is made of functions, so def is what a module is written with,
      # whatever the dialect lets a script do.
      :def not in st.dialect.features and st.modules.unit == 0 ->
        fail(at, "def is switched off in this dialect")

      name in @reserved or is_map_key(@left_out, name) ->
        fail(at, "a function cannot have the name #{cut(name)}, which is a word of the language")

      is_map_key(st.dialect.entries, name) ->
        fail(at, "a function cannot have the name #{name}, which is a block of this dialect")

      is_map_key(st.commands, key) ->
        fail(
          at,
          "#{cut(name)}/#{arity} is a command of this dialect, " <>
            "and a function of a script cannot have its name"
        )

      is_map_key(st.effects, key) ->
        fail(
          at,
          "#{cut(name)}/#{arity} is an effect of this dialect, " <>
            "and a function of a script cannot have its name"
        )

      true ->
        %{
          st
          | table: Map.put(st.table, entry(key), st.function_count),
            function_count: st.function_count + 1
        }
    end
  end

  # What the maps of functions have a function by. A script chooses the names
  # of its functions, and can choose them so that a map cannot tell the keys
  # {name, 0} apart by their hash: it keeps such keys in one row, and goes
  # through the row for each of them. So a key has the name as `key/1` makes
  # it as well, which is the SHA-256 of a long name, and its hash is not for
  # the script to choose.
  defp entry({name, arity}), do: {name, arity, key(name)}

  # Compiles one function with slots of its own: the main flow, or a def. What
  # compiles its clauses gives the number of its parameters and the clauses.
  defp function(st, index, label, clauses) do
    st = %{
      st
      | owner: index,
        space: index,
        next_slot: 0,
        pending: [],
        scopes: [],
        visible: %{},
        labels: Map.put(st.labels, index, label),
        spaces: Map.put(st.spaces, index, index),
        modules: %{st.modules | units: Map.put(st.modules.units, index, st.modules.unit)}
    }

    {function, st} = clauses.(st)
    %{st | functions: Map.put(st.functions, index, function)}
  end

  # The parameters, the guard and the body of a function, in the scope that is
  # open.
  defp clause(parameters, guard, body, st) do
    {patterns, st} = patterns(parameters, st)
    {guard, st} = guard(guard, commit(st))
    {id, st} = expression(body, true, st)
    {{patterns, guard, id}, st}
  end

  # The clauses of case, and of the else of with: one pattern each.
  defp branches(clauses, tail?, word, st) do
    Enum.map_reduce(clauses, st, fn
      {:clause, _at, [one], guard, body}, st ->
        scoped(st, fn st ->
          {pattern, st} = pattern(one, false, st)
          {guard, st} = guard(guard, commit(st))
          {body, st} = expression(body, tail?, st)
          {{pattern, guard, body}, st}
        end)

      {:clause, clause_at, _patterns, _guard, _body}, _st ->
        fail(clause_at, "a clause of #{word} has one pattern on the left of ->")
    end)
  end

  # ------------------------------------------------------------ guards
  #
  # A guard is a test on the values that the patterns of its clause have bound.
  # It is kept as a tree inside the clause, and is not made of nodes: the
  # machine works it out in one go while it looks for the clause, so it holds
  # only what ends by itself.

  defp guard(nil, st), do: {nil, st}

  defp guard({:when, _at, one, other}, st) do
    {one, st} = guard(one, st)
    {other, st} = guard(other, st)
    {{:when, one, other}, st}
  end

  defp guard(form, st), do: test(form, st)

  defp test({:literal, at, value}, st), do: {{:lit, literal(value, at, st)}, st}

  defp test({:atom, _at, name}, st) when name in ["nil", "true", "false"],
    do: {{:lit, String.to_existing_atom(name)}, st}

  defp test({:atom, at, name}, st), do: {{:atom, declared(name, at, st)}, st}

  defp test({:variable, at, "_"}, _st),
    do: fail(at, "_ stands for anything in a pattern, and has no value to read")

  defp test({:variable, at, name}, st) do
    case lookup(name, st) do
      nil -> fail(at, "undefined variable #{cut(name)}", variable_hint(name, st))
      slot -> {{:var, slot}, %{st | reads: Map.put(st.reads, slot, true)}}
    end
  end

  defp test({:context, at, name}, st), do: {{:context, context(name, at, st)}, st}

  defp test({kind, _at, elements}, st) when kind == :tuple, do: tests(:tuple, elements, st)
  defp test({:list, _at, elements, nil}, st), do: tests(:list, elements, st)
  defp test({:binary, _at, :.., first, last}, st), do: tests(:range, [first, last], st)
  defp test({:range, _at, first, last, step}, st), do: tests(:range, [first, last, step], st)

  defp test({:unary, at, operator, {:literal, _, number}}, st)
       when operator in [:-, :+] and is_number(number),
       do: {{:lit, literal(if(operator == :-, do: -number, else: number), at, st)}, st}

  defp test({:unary, _at, operator, operand}, st) when operator in [:-, :+, :not] do
    {operand, st} = test(operand, st)
    {{:op1, operator, operand}, st}
  end

  defp test({:binary, _at, operator, left, right}, st)
       when operator in @arithmetic or operator in @comparison or operator in @exact or
              operator == :in do
    {left, st} = test(left, st)
    {right, st} = test(right, st)
    {{:op2, operator, left, right}, st}
  end

  defp test({:binary, _at, operator, left, right}, st) when operator in [:and, :or] do
    {left, st} = test(left, st)
    {right, st} = test(right, st)
    {{operator, left, right}, st}
  end

  # is_struct(value, Name)
  defp test({:call, at, "is_struct", [value, module], nil}, st) do
    name = struct_named(module, at, st)
    {operand, st} = test(value, st)
    {{:op1, {:is_struct, name}, operand}, st}
  end

  defp test({:call, _at, name, arguments, nil}, st)
       when is_map_key(@operator_calls, {name, length(arguments)}) do
    operator = Map.fetch!(@operator_calls, {name, length(arguments)})

    case Enum.map_reduce(arguments, st, &test/2) do
      {[one], st} -> {{:op1, operator, one}, st}
      {[left, right], st} -> {{:op2, operator, left, right}, st}
    end
  end

  # map.name
  defp test({:remote, at, target, name, [], false}, st)
       when elem(target, 0) not in [:module, :atom] do
    {operand, st} = test(target, st)
    {{:field, operand, declared(name, at, st)}, st}
  end

  defp test({:call, at, name, arguments, _blocks}, _st) do
    fail(
      at,
      "#{cut(name)}/#{length(arguments)} cannot be called in a guard",
      "a guard can call " <> Enum.join(@operator_names |> Enum.sort(), ", ")
    )
  end

  defp test({:binary, at, operator, _left, _right}, _st) when operator in [:&&, :||] do
    word = if operator == :&&, do: "and", else: "or"
    fail(at, "#{operator} cannot stand in a guard, where it is written as #{word}")
  end

  defp test({:unary, at, :!, _operand}, _st),
    do: fail(at, "! cannot stand in a guard, where it is written as not")

  defp test({:invalid, at, message}, _st), do: fail(at, message)

  defp test(form, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: fail(elem(form, 1), "this cannot stand in a guard")

  defp tests(kind, forms, st) do
    {parts, st} = Enum.map_reduce(forms, st, &test/2)
    {{kind, parts}, st}
  end

  # ------------------------------------------------------------ scopes
  #
  # "visible" has the slot of every name that can be read at this point. A scope
  # has what was bound in it:
  #
  #   - the slot of each name, for the statement that binds a name again;
  #   - a list of {name, slot, from} for error reports: the name can be seen from
  #     node "from" on, until the scope is closed;
  #   - the names that could be read before the scope was opened, to go back to.
  #
  # Both are maps, so that a script with very many names compiles in time that
  # grows with its length and not with the square of it.
  #
  # A map of the BEAM keeps keys that hash the same in one row, and names can
  # be found that all do: 15,000 of them in one function took 2.7 seconds to
  # compile, where others take 24 ms. So these maps, and the one of the names
  # that a pattern has bound, have a name of more than 8 bytes by its SHA-256
  # (see key/1): names whose SHA-256 the BEAM takes for the same are not found.
  # A name of 8 bytes at most goes into the hash of the BEAM as one word, and
  # two of those never hash the same.

  defp open_scope(st), do: %{st | scopes: [{%{}, [], st.visible} | st.scopes]}

  defp close_scope(%{scopes: [{_own, entries, visible} | rest]} = st) do
    last = st.next - 1
    # The parameters of &name/2 have no name in the script, and are not shown.
    seen =
      for {name, slot, from} <- entries, not String.starts_with?(name, "&/") do
        {slot, name, from, last}
      end

    # The variables of the library are not those of a script, and no report
    # shows them.
    slots =
      if st.library == nil,
        do: Map.update(st.slots, st.space, seen, &(seen ++ &1)),
        else: st.slots

    %{st | scopes: rest, visible: visible, slots: slots}
  end

  # What a statement has bound can be seen from here on.
  defp commit(%{pending: []} = st), do: st

  defp commit(%{scopes: [{own, entries, before} | rest], pending: pending} = st) do
    {own, entries, visible} =
      Enum.reduce(Enum.reverse(pending), {own, entries, st.visible}, &bind(&1, &2, st.next))

    %{st | scopes: [{own, entries, before} | rest], visible: visible, pending: []}
  end

  defp bind({name, slot}, {own, entries, visible} = scope, from) do
    key = key(name)

    case own do
      # A statement that used the slot of its name again has nothing to add.
      %{^key => ^slot} ->
        scope

      _others ->
        {Map.put(own, key, slot), [{name, slot, from} | entries], Map.put(visible, key, slot)}
    end
  end

  defp lookup(name, st), do: Map.get(st.visible, key(name))

  # What the maps of the names of variables have a name by.
  defp key(name) when byte_size(name) <= 8, do: name
  defp key(name), do: :crypto.hash(:sha256, name)

  # The names that can be read, in a fixed order, as candidates for a
  # suggestion: what the scopes that are open have bound.
  defp visible(st) do
    :lists.usort(
      for {_own, entries, _before} <- st.scopes, {name, _slot, _from} <- entries, do: name
    )
  end

  # Compiles something whose bindings end with it.
  defp scoped(st, body) do
    {result, st} = body.(open_scope(%{st | pending: []}))
    {result, close_scope(%{st | pending: []})}
  end

  defp emit(node, at, st) do
    st = %{
      st
      | nodes: [node | st.nodes],
        places: [at | st.places],
        owners: [st.owner | st.owners],
        next: st.next + 1
    }

    {st.next - 1, st}
  end

  # ------------------------------------------------------------ statements

  # The statements of a block. What one statement binds, the next one can see.
  defp block([], at, _tail?, st), do: emit({:lit, nil}, at, st)

  defp block(forms, at, tail?, st) do
    last = length(forms) - 1

    {ids, st} =
      forms
      |> Enum.with_index()
      |> Enum.map_reduce(st, fn {form, index}, st ->
        {id, st} = expr(form, tail? and index == last, true, st)
        {id, commit(st)}
      end)

    case ids do
      [id] -> {id, st}
      ids -> emit({:seq, List.to_tuple(ids)}, at, st)
    end
  end

  # ------------------------------------------------------------ expressions

  @spec expression(Syntax.form(), boolean, state) :: {id, state}
  defp expression(form, tail?, st), do: expr(form, tail?, false, st)

  # The third argument says whether the form is a statement of a block. The
  # state has 31 fields and stays at that: with one more, the VM keeps it as a
  # map of another kind, which is slower to read and to change.

  defp expr({:literal, at, value}, _tail?, _statement?, st),
    do: emit({:lit, literal(value, at, st)}, at, st)

  # nil, true and false are the same values however they are written, as in
  # Elixir, where :nil is nil.
  defp expr({:atom, at, name}, _tail?, _statement?, st) when name in ["nil", "true", "false"],
    do: emit({:lit, String.to_existing_atom(name)}, at, st)

  defp expr({:atom, at, name}, _tail?, _statement?, st),
    do: emit({:atom, declared(name, at, st)}, at, st)

  defp expr({:context, at, name}, _tail?, _statement?, st),
    do: emit({:context, context(name, at, st)}, at, st)

  defp expr({:tuple, at, elements}, _tail?, _statement?, st) do
    {ids, st} = Enum.map_reduce(elements, st, &expression(&1, false, &2))
    emit({:tuple, ids}, at, st)
  end

  defp expr({:list, at, elements, nil}, _tail?, _statement?, st) do
    {ids, st} = Enum.map_reduce(elements, st, &expression(&1, false, &2))
    emit({:list, ids}, at, st)
  end

  defp expr({:list, at, elements, tail}, _tail?, _statement?, st) do
    {ids, st} = Enum.map_reduce(elements ++ [tail], st, &expression(&1, false, &2))
    emit({:cons, ids}, at, st)
  end

  defp expr({:map, at, pairs}, _tail?, _statement?, st) do
    {ids, st} = pairs(pairs, st)
    emit({:map, ids}, at, st)
  end

  defp expr({:map_update, at, map, pairs}, _tail?, _statement?, st) do
    {map, st} = expression(map, false, st)
    {ids, st} = pairs(pairs, st)
    emit({:update, [map | ids]}, at, st)
  end

  # %Name{field: value}
  defp expr({:struct, at, names, pairs}, _tail?, _statement?, st) do
    exposed = exposed(names, at, st)
    fields = built_fields(pairs, exposed, at)
    given = Enum.map(fields, &elem(&1, 0))

    case for key <- exposed.required, Atom.to_string(key) not in given, do: inspect(key) do
      [] ->
        :ok

      [one] ->
        fail(at, "a #{exposed.name} is built with its field #{one}")

      several ->
        fail(at, "a #{exposed.name} is built with its fields #{Enum.join(several, ", ")}")
    end

    {ids, st} =
      Enum.map_reduce(fields, st, fn {_field, value}, st -> expression(value, false, st) end)

    emit({:struct, ids, {exposed.name, given}}, at, st)
  end

  # %Name{struct | field: value}
  defp expr({:struct_update, at, names, struct, pairs}, _tail?, _statement?, st) do
    exposed = exposed(names, at, st)
    fields = built_fields(pairs, exposed, at)
    {struct, st} = expression(struct, false, st)

    {ids, st} =
      Enum.map_reduce(fields, st, fn {_field, value}, st -> expression(value, false, st) end)

    emit({:restruct, [struct | ids], {exposed.name, Enum.map(fields, &elem(&1, 0))}}, at, st)
  end

  defp expr({:pin, at, _pinned}, _tail?, _statement?, _st),
    do: fail(at, "^ pins a variable in a pattern, and cannot stand here")

  defp expr({:interpolation, at, parts}, _tail?, _statement?, st) do
    {ids, st} =
      Enum.map_reduce(parts, st, fn
        text, st when is_binary(text) -> emit({:lit, literal(text, at, st)}, at, st)
        form, st -> expression(form, false, st)
      end)

    emit({:interp, ids}, at, st)
  end

  defp expr({:variable, at, "_"}, _tail?, _statement?, _st),
    do: fail(at, "_ stands for anything in a pattern, and has no value to read")

  defp expr({:variable, at, name}, _tail?, _statement?, st) do
    case lookup(name, st) do
      nil -> fail(at, "undefined variable #{cut(name)}", variable_hint(name, st))
      slot -> emit({:var, slot}, at, %{st | reads: Map.put(st.reads, slot, true)})
    end
  end

  defp expr({:match, at, left, right}, _tail?, statement?, st) do
    {value, st} = expression(right, false, st)
    # A statement that binds one name its own block has bound before uses the
    # same slot again. Nothing else can still read the old value.
    reuse? = statement? and match?({:variable, _, _}, left)
    {pattern, st} = pattern(left, reuse?, st)
    emit({:match, pattern, value}, at, st)
  end

  defp expr({:block, at, forms}, tail?, _statement?, st), do: block(forms, at, tail?, st)

  defp expr({:unary, at, operator, {:literal, _, number}}, _tail?, _statement?, st)
       when operator in [:-, :+] and is_number(number) do
    emit({:lit, literal(if(operator == :-, do: -number, else: number), at, st)}, at, st)
  end

  defp expr({:unary, at, operator, operand}, _tail?, _statement?, st) do
    {id, st} = expression(operand, false, st)
    emit({:op1, operator, id}, at, st)
  end

  defp expr({:binary, at, operator, left, right}, _tail?, _statement?, st)
       when operator in @arithmetic or operator in @comparison or operator in @exact or
              operator in [:<>, :++, :--, :in] do
    {left, st} = expression(left, false, st)
    {right, st} = expression(right, false, st)
    emit({:op2, operator, left, right}, at, st)
  end

  # text =~ pattern. The work is that of a function of the library, since a
  # long match is many steps.
  defp expr({:binary, at, :=~, left, right}, tail?, _statement?, st) do
    feature(:regex, "=~", at, st)
    {number, st} = want({"Regex", "matches", 2}, st)
    {ids, st} = Enum.map_reduce([left, right], st, &expression(&1, false, &2))
    emit({:call, number, ids, library_tail?("Regex", "matches", tail?, st)}, at, st)
  end

  # ~r/pattern/modifiers
  defp expr({:regex, at, source, modifiers, origin}, _tail?, _statement?, st) do
    feature(:regex, "~r", at, st)
    # A script chooses the text of its patterns as it chooses its names: see
    # key/1.
    key = key(<<byte_size(modifiers)::32, modifiers::binary, source::binary>>)

    {written, instructions} = st.patterns

    st =
      if is_map_key(written, key) do
        st
      else
        count = sized({source, modifiers}, at, origin, instructions)
        %{st | patterns: {Map.put(written, key, true), instructions + count}}
      end

    emit({:regex, source, modifiers}, at, st)
  end

  # first..last and first..last//step
  defp expr({:binary, at, :.., first, last}, _tail?, _statement?, st) do
    {ids, st} = Enum.map_reduce([first, last], st, &expression(&1, false, &2))
    emit({:range, ids}, at, st)
  end

  defp expr({:range, at, first, last, step}, _tail?, _statement?, st) do
    {ids, st} = Enum.map_reduce([first, last, step], st, &expression(&1, false, &2))
    emit({:range, ids}, at, st)
  end

  # value[key]
  defp expr({:access, at, value, key}, _tail?, _statement?, st) do
    {value, st} = expression(value, false, st)
    {key, st} = expression(key, false, st)
    emit({:op2, :access, value, key}, at, st)
  end

  # The right side is worked on only for some values of the left side, so what
  # it binds ends with it.
  defp expr({:binary, at, operator, left, right}, tail?, _statement?, st)
       when operator in [:and, :or, :&&, :||] do
    {left, st} = expression(left, false, st)
    pending = st.pending
    {right, st} = scoped(st, &expression(right, tail?, &1))

    kind = %{and: :and, or: :or, &&: :andalso, ||: :orelse}[operator]
    emit({kind, left, right}, at, %{st | pending: pending})
  end

  defp expr({:binary, at, :|>, left, right}, tail?, _statement?, st) do
    feature(:pipe, "|>", at, st)

    case right do
      {:call, call_at, name, args, nil} ->
        expression({:call, call_at, name, [left | args], nil}, tail?, st)

      {:apply, apply_at, callee, args} ->
        expression({:apply, apply_at, callee, [left | args]}, tail?, st)

      # text |> String.upcase()
      {:remote, remote_at, {:module, _at, _names} = target, name, args, true} ->
        expression({:remote, remote_at, target, name, [left | args], true}, tail?, st)

      {:remote, remote_at, _target, _name, _args, true} ->
        not_part(remote_at)

      _other ->
        fail(at, "|> needs a call on its right, such as value |> double()")
    end
  end

  defp expr({:if, at, condition, then, otherwise}, tail?, _statement?, st) do
    feature(:if, "if", at, st)
    {condition, st} = expression(condition, false, st)
    st = commit(st)
    {then, st} = scoped(st, &expression(then, tail?, &1))

    {otherwise, st} =
      if otherwise,
        do: scoped(st, &expression(otherwise, tail?, &1)),
        else: emit({:lit, nil}, at, st)

    emit({:if, condition, then, otherwise}, at, st)
  end

  # unless is if with its two sides the other way round.
  defp expr({:unless, at, condition, then, otherwise}, tail?, _statement?, st) do
    feature(:if, "unless", at, st)
    {condition, st} = expression(condition, false, st)
    st = commit(st)

    {otherwise, st} =
      if otherwise,
        do: scoped(st, &expression(otherwise, tail?, &1)),
        else: emit({:lit, nil}, at, st)

    {then, st} = scoped(st, &expression(then, tail?, &1))
    emit({:if, condition, otherwise, then}, at, st)
  end

  # cond is one if inside the other, and the innermost else ends the run.
  defp expr({:cond, at, clauses}, tail?, _statement?, st) do
    feature(:if, "cond", at, st)
    pending = st.pending
    {id, st} = conditions(clauses, at, tail?, st)
    {id, %{st | pending: pending}}
  end

  defp expr({:case, at, subject, clauses}, tail?, _statement?, st) do
    feature(:case, "case", at, st)
    {subject, st} = expression(subject, false, st)
    {clauses, st} = branches(clauses, tail?, "case", commit(st))
    emit({:case, subject, clauses}, at, st)
  end

  defp expr({:with, at, steps, body, clauses}, tail?, _statement?, st) do
    feature(:with, "with", at, st)
    pending = st.pending

    {{steps, body}, st} =
      scoped(st, fn st ->
        {steps, st} = Enum.map_reduce(steps, st, &step/2)
        {body, st} = expression(body, tail?, st)
        {{steps, body}, st}
      end)

    {clauses, st} =
      if clauses, do: branches(clauses, tail?, "the else of with", st), else: {nil, st}

    st = %{st | pending: pending}

    # Without a step there is nothing that can fail to match.
    if steps == [],
      do: {body, st},
      else: emit({:with, List.to_tuple(steps), body, clauses}, at, st)
  end

  defp expr({:fn, at, clauses}, _tail?, _statement?, st) do
    feature(:fn, "fn", at, st)
    function_value(clauses, "a function in #{Map.fetch!(st.labels, st.space)}", at, st)
  end

  defp expr({:def, at, kind, _name, _parameters, _guard, _body}, _tail?, _statement?, _st),
    do: fail(at, "#{kind} can only stand at the top level of a script")

  # &name/2 is a function value that calls the function with that name. It keeps
  # no variable, so every &name/2 of a script is a value of the one function
  # that the first of them makes: a script cannot make the program grow by the
  # number of the arguments with every & that it writes.
  defp expr({:capture, at, {:local, name, arity}}, _tail?, _statement?, st) do
    feature(:fn, "&", at, st)

    captured({name, arity}, "&#{cut(name)}/#{arity}", at, st, fn parameters ->
      {:call, at, name, parameters, nil}
    end)
  end

  # &String.upcase/1 is the same for a function of the library.
  defp expr(
         {:capture, at, {:remote, {:module, module_at, names}, name, arity}},
         _tail?,
         _statement?,
         st
       ) do
    feature(:fn, "&", at, st)
    module = Enum.join(names, ".")
    if not script_module?(module, st), do: module!(module, at, st)

    captured({module <> "." <> name, arity}, "&#{module}.#{cut(name)}/#{arity}", at, st, fn
      parameters -> {:remote, at, {:module, module_at, names}, name, parameters, true}
    end)
  end

  defp expr({:capture, at, {:remote, _target, _name, _arity}}, _tail?, _statement?, _st),
    do: fail(at, "& takes the name of a function, as in &name/1")

  # &(&1 + 1) is a function value whose parameters are &1, &2 and so on.
  defp expr({:capture, at, {:body, body}}, _tail?, _statement?, st) do
    feature(:fn, "&", at, st)
    arity = places(body, at)
    parameters = for number <- 1..arity//1, do: {:variable, at, "&#{number}"}
    label = "a function in #{Map.fetch!(st.labels, st.space)}"
    function_value([{:clause, at, parameters, nil, named(body)}], label, at, st)
  end

  defp expr({:placeholder, at, number}, _tail?, _statement?, _st),
    do: fail(at, "&#{number} stands inside what & captures, as in &(&1 + 1)")

  defp expr({:call, at, name, args, blocks}, tail?, _statement?, st) do
    arity = length(args)
    call!(name, blocks, at, st)

    cond do
      name == "raise" ->
        raise_call(args, at, st)

      is_map_key(@operator_calls, {name, arity}) ->
        operator_call(Map.fetch!(@operator_calls, {name, arity}), args, at, st)

      Library.lookup(@kernel, name, arity) != :error ->
        {node, st} = library_call(@kernel, name, args, at, tail?, st)
        emit(node, at, st)

      st.library != nil ->
        {node, st} = library_call(elem(st.library, 0), name, args, at, tail?, st)
        emit(node, at, st)

      true ->
        {node, st} = called(name, args, at, tail?, st)
        emit(node, at, st)
    end
  end

  defp expr({:apply, at, callee, args}, tail?, _statement?, st) do
    {callee, st} = expression(callee, false, st)
    {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
    emit({:apply, callee, ids, tail? and not root?(st)}, at, st)
  end

  # map.name
  defp expr({:remote, at, target, name, [], false}, _tail?, _statement?, st)
       when elem(target, 0) not in [:module, :atom] do
    {id, st} = expression(target, false, st)
    emit({:field, id, declared(name, at, st)}, at, st)
  end

  defp expr({:remote, at, target, name, _args, true}, _tail?, _statement?, _st)
       when elem(target, 0) not in [:module, :atom] do
    fail(
      at,
      "#{cut(name)}() cannot be called on a value: " <>
        "a function is called by its name, and a function value with f.()"
    )
  end

  # String.upcase(text): a function of the library.
  defp expr(
         {:remote, at, {:module, _at, names}, name, args, _brackets?},
         tail?,
         _statement?,
         st
       ) do
    module = Enum.join(names, ".")

    {node, st} =
      if script_module?(module, st) do
        module_call(module, name, args, at, tail?, st)
      else
        module!(module, at, st)
        library_call(module, name, args, at, tail?, st)
      end

    emit(node, at, st)
  end

  defp expr(
         {:remote, at, {:atom, _at, module}, name, _args, _brackets?},
         _tail?,
         _statement?,
         _st
       ) do
    fail(
      at,
      ":#{cut(module)}.#{cut(name)} would be a call into a module of the host system, " <>
        "and a script can only call what its dialect offers"
    )
  end

  # <<...>>. The value of every segment is a part of the node, and so is a size
  # that is not written out as a number.
  defp expr({:bits, at, segments}, _tail?, _statement?, st) do
    feature(:bits, "<<>>", at, st)

    {parts, st} =
      Enum.map_reduce(segments, st, fn
        {:segment, segment_at, value, modifiers}, st ->
          {type, size, endian, _signed?} = segment(modifiers, value, segment_at)
          {value, st} = expression(value, false, st)

          case size do
            nil ->
              {{[value], {type, nil, endian}}, st}

            {:literal, size_at, number} when is_integer(number) ->
              {{[value], {type, literal(number, size_at, st), endian}}, st}

            form ->
              {size, st} = expression(form, false, st)
              {{[value, size], {type, :dynamic, endian}}, st}
          end

        {:invalid, invalid_at, message}, _st ->
          fail(invalid_at, message)
      end)

    case parts do
      [] ->
        emit({:lit, ""}, at, st)

      parts ->
        emit({:bits, Enum.flat_map(parts, &elem(&1, 0)), Enum.map(parts, &elem(&1, 1))}, at, st)
    end
  end

  defp expr({:dynamic_atom, at}, _tail?, _statement?, _st),
    do: fail(at, "an atom cannot be made from text in a script")

  defp expr({:invalid, at, message}, _tail?, _statement?, _st), do: fail(at, message)

  defp expr({:other, at, :charlist}, _tail?, _statement?, _st) do
    fail(
      at,
      "single quotes make a list of character numbers in Elixir, which a script does not have: " <>
        "a text is written in double quotes"
    )
  end

  # The name of a module where a value stands.
  defp expr({:other, at, {:module, names}}, _tail?, _statement?, st) do
    name = Enum.join(names, ".")

    fail(
      at,
      "#{cut(name)} is the name of a module, and a module is not a value",
      if(is_map_key(st.dialect.structs, name),
        do: "a struct is written with %, as in %#{name}{}"
      )
    )
  end

  # Clauses where a value stands.
  defp expr({:clauses, [{:clause, at, _parameters, _guard, _body} | _rest]}, _tail?, _s?, _st),
    do: fail(at, "clauses with -> stand inside case, cond, with and fn")

  defp expr(form, _tail?, _statement?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: not_part(elem(form, 1))

  # is_struct(value, Name)
  defp operator_call(:is_struct, [value, module], at, st) do
    name = struct_named(module, at, st)
    {value, st} = expression(value, false, st)
    emit({:op1, {:is_struct, name}, value}, at, st)
  end

  # An operator that is written as a call, such as rem(a, b).
  defp operator_call(operator, args, at, st) do
    case Enum.map_reduce(args, st, &expression(&1, false, &2)) do
      {[one], st} -> emit({:op1, operator, one}, at, st)
      {[left, right], st} -> emit({:op2, operator, left, right}, at, st)
    end
  end

  # raise "text" ends the run.
  defp raise_call([{:other, _at, {:module, _names}} | _rest], at, _st) do
    fail(
      at,
      "raise takes one text, as in raise \"no route\"",
      "a script has no kinds of errors with a name: the text says what went wrong"
    )
  end

  defp raise_call([text], at, st) do
    feature(:raise, "raise", at, st)
    {id, st} = expression(text, false, st)
    emit({:op1, :raise, id}, at, st)
  end

  defp raise_call(_arguments, at, _st),
    do: fail(at, "raise takes one text, as in raise \"no route\"")

  # The clauses of cond, from the first one on.
  defp conditions([], at, _tail?, st), do: emit({:fail, :no_cond_clause}, at, st)

  defp conditions([{:clause, clause_at, [condition], nil, body} | rest], at, tail?, st) do
    {{condition, then}, st} =
      scoped(st, fn st ->
        {condition, st} = expression(condition, false, st)
        {then, st} = expression(body, tail?, commit(st))
        {{condition, then}, st}
      end)

    {otherwise, st} = conditions(rest, at, tail?, st)
    emit({:if, condition, then, otherwise}, clause_at, st)
  end

  defp conditions([{:clause, clause_at, _conditions, _guard, _body} | _rest], _at, _tail?, _st),
    do: fail(clause_at, "a clause of cond has one condition on the left of ->, and no guard")

  # One step of with. What it binds, the steps after it and the body can see.
  defp step({:step, _at, pattern, guard, value}, st) do
    {value, st} = expression(value, false, st)
    {pattern, st} = pattern(pattern, false, commit(st))
    {guard, st} = guard(guard, commit(st))
    {{pattern, guard, value}, st}
  end

  defp step(form, st) do
    {value, st} = expression(form, false, st)
    {{:pany, nil, value}, commit(st)}
  end

  # The node for a call of a function of the script, of a command or of an
  # effect. What is called is looked up before the arguments are compiled, so
  # that a name that is not there is the first thing a script is told.
  defp called(name, args, at, tail?, st) do
    key = {name, length(args)}

    node =
      cond do
        is_map_key(st.commands, key) ->
          &{:command, name, &1}

        is_map_key(st.effects, key) ->
          &{:effect, name, &1}

        # A call of the main flow always leaves its mark on the stack, so that
        # a report can say where the main flow stood. The same holds for a
        # block and for a handler.
        true ->
          index = function!(key, at, st)
          &{:call, index, &1, tail? and not root?(st)}
      end

    {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
    {node.(ids), st}
  end

  # The number of the function that a name without a module means: a function
  # of the script or of the module that the call is written in, or one that a
  # module which it imports defines with def. It has to be one of them, and
  # one only.
  defp function!({name, arity} = key, at, st) do
    entry = entry(key)

    case {Map.get(st.table, entry), imported_from(entry, st)} do
      {nil, []} ->
        fail(at, "undefined function #{cut(name)}/#{arity}", call_hint(name, arity, st))

      {nil, [{_module, index}]} ->
        index

      {nil, [{first, _index}, {second, _other} | _more]} ->
        fail(
          at,
          "#{cut(name)}/#{arity} is imported from #{first} and from #{second}",
          "say which one is meant, as in #{first}.#{cut(name)}(...)"
        )

      {index, []} ->
        index

      {_index, [{module, _other} | _more]} ->
        fail(
          at,
          "#{cut(name)}/#{arity} is defined here and is imported from #{module} as well",
          "the one of the module is called as #{module}.#{cut(name)}(...)"
        )
    end
  end

  # The function value for &name/2. The first one of a name makes the function,
  # and every later one is a value of that function.
  defp captured({_name, arity} = named, label, at, st, body) do
    key = entry(named)

    case st.captures do
      %{^key => index} ->
        emit({:fn, index, arity, []}, at, st)

      _none ->
        index = st.function_count
        parameters = for number <- 1..arity//1, do: {:variable, at, "&/#{number}"}
        clause = {:clause, at, parameters, nil, body.(parameters)}
        {id, st} = function_value([clause], label, at, st)
        {id, %{st | captures: Map.put(st.captures, key, index)}}
    end
  end

  # A function value: a function of its own, which reads the variables around
  # it that it keeps.
  defp function_value(clauses, label, at, st) do
    arity = arity(clauses, at)
    index = st.function_count

    st = %{
      st
      | function_count: index + 1,
        labels: Map.put(st.labels, index, label),
        spaces: Map.put(st.spaces, index, st.space),
        modules: %{st.modules | units: Map.put(st.modules.units, index, st.modules.unit)}
    }

    owner = st.owner
    pending = st.pending
    reads = st.reads
    # Every slot from this one on is bound inside the function value.
    first_inside = st.next_slot

    {clauses, st} =
      Enum.map_reduce(clauses, %{st | owner: index, reads: %{}}, fn clause, st ->
        {:clause, _at, parameters, guard, body} = clause
        scoped(st, &clause(parameters, guard, body, &1))
      end)

    # What the clauses read from outside, the function value keeps. A function
    # value around this one has to keep the same, to hand it on.
    kept = st.reads |> Map.keys() |> Enum.filter(&(&1 < first_inside)) |> Enum.sort()
    reads = Enum.reduce(kept, reads, &Map.put(&2, &1, true))
    total = kept!(st.kept + length(kept), at, st)

    st = %{st | owner: owner, pending: pending, reads: reads, kept: total}
    st = %{st | functions: Map.put(st.functions, index, {arity, clauses})}
    emit({:fn, index, arity, kept}, at, st)
  end

  # A function value holds the list of the variables that it keeps, and one
  # that stands inside another makes the outer one keep what it keeps. So a
  # script of n variables and n function values inside each other would have a
  # program of n times n entries: 42 KB of text made 65 MB of code. A script
  # keeps no more variables than it has bytes, which no script comes near that
  # is written to be read. The code of the library is Ampule's own.
  defp kept!(total, _at, %{library: library}) when library != nil, do: total
  defp kept!(total, _at, %{limits: %{source_bytes: most}}) when total <= most, do: total

  defp kept!(_total, at, st) do
    fail(
      at,
      "the function values of this script keep more than #{st.limits.source_bytes} variables " <>
        "of the code around them, all together",
      "a function value keeps every variable that it reads, " <>
        "and those that a function value inside it reads"
    )
  end

  # The clauses of a function value take the same number of arguments.
  defp arity([{:clause, _at, parameters, _guard, _body} | rest], at) do
    arity = length(parameters)

    if Enum.all?(rest, fn {:clause, _, others, _, _} -> length(others) == arity end),
      do: arity,
      else: fail(at, "the clauses of a function value take the same number of arguments")
  end

  # The number of arguments of what & captures: the highest of &1, &2 and so on.
  defp places(body, at) do
    numbers = body |> placeholders([]) |> Enum.uniq() |> Enum.sort()

    cond do
      numbers == [] ->
        fail(
          at,
          "& needs a place for an argument in what it captures, as in &(&1 + 1)",
          "a function is captured with its name and the number of its arguments, as in &name/1"
        )

      numbers != Enum.to_list(1..length(numbers)) ->
        missing = Enum.find(1..length(numbers), &(&1 not in numbers))
        fail(at, "what & captures has &#{List.last(numbers)}, and no &#{missing}")

      true ->
        length(numbers)
    end
  end

  # A form is made of tuples and lists, and nothing a script writes out is one
  # of the two inside a form, so every part of it can be visited like this.
  defp placeholders({:placeholder, at, number}, _found) when number < 1 or number > 255,
    do: fail(at, "a place for an argument is counted from &1, up to &255")

  defp placeholders({:placeholder, _at, number}, found), do: [number | found]

  defp placeholders({:capture, at, _captured}, _found),
    do: fail(at, "& cannot stand inside what another & captures")

  defp placeholders(form, found) when is_tuple(form),
    do: form |> Tuple.to_list() |> placeholders(found)

  defp placeholders([first | rest], found), do: placeholders(rest, placeholders(first, found))
  defp placeholders(_other, found), do: found

  # The places for arguments as the variables that they are inside the function.
  defp named({:placeholder, at, number}), do: {:variable, at, "&#{number}"}
  defp named(form) when is_tuple(form), do: form |> Tuple.to_list() |> named() |> List.to_tuple()
  defp named([first | rest]), do: [named(first) | named(rest)]
  defp named(other), do: other

  @spec not_part(Syntax.position() | nil) :: no_return
  defp not_part(at), do: fail(at, "this piece of syntax is not part of the language")

  # Whether what is being compiled is written in the main flow, a block or a
  # handler itself, and not in a function value inside one of them.
  defp root?(st), do: is_map_key(st.starts.roots, st.owner)

  # ------------------------------------------------------------ <<...>>

  @segment_types %{
    "integer" => :integer,
    "binary" => :binary,
    "bytes" => :binary,
    "utf8" => :utf8
  }
  @segment_words "integer, binary, utf8, size(n), signed, unsigned, big and little"

  # What a segment is, from the words after "::": its type, its size as a form
  # or nil, the order of its bytes, and whether it has a sign.
  defp segment(modifiers, value, at) do
    empty = %{type: nil, size: nil, endian: nil, signed: nil}
    spec = Enum.reduce(modifiers, empty, &segment_word(&1, &2, at))
    type = segment_type(spec, match?({:literal, _, text} when is_binary(text), value), at)

    if type != :integer and (spec.endian != nil or spec.signed != nil),
      do: fail(at, "signed, unsigned, big and little are for integer segments")

    {type, spec.size, spec.endian || :big, spec.signed == :signed}
  end

  # The type of a segment, from the word for it and from whether its value is a
  # text that is written out. Such a text is a binary segment, and it is UTF-8
  # as it stands.
  defp segment_type(%{type: :integer}, true, at),
    do: fail(at, "a text in <<>> is a binary segment, and cannot be marked as integer")

  defp segment_type(%{type: :utf8, size: size}, _text?, at) when size != nil,
    do: fail(at, "a utf8 segment has no size")

  defp segment_type(%{type: nil}, text?, _at), do: if(text?, do: :binary, else: :integer)
  defp segment_type(%{type: :utf8}, true, _at), do: :binary
  defp segment_type(%{type: type}, _text?, _at), do: type

  defp segment_word({name, nil}, spec, at) when is_map_key(@segment_types, name),
    do: once(spec, :type, Map.fetch!(@segment_types, name), at)

  defp segment_word({"big", nil}, spec, at), do: once(spec, :endian, :big, at)
  defp segment_word({"little", nil}, spec, at), do: once(spec, :endian, :little, at)
  defp segment_word({"signed", nil}, spec, at), do: once(spec, :signed, :signed, at)
  defp segment_word({"unsigned", nil}, spec, at), do: once(spec, :signed, :unsigned, at)
  defp segment_word({"size", size}, spec, at) when size != nil, do: once(spec, :size, size, at)

  defp segment_word({name, _argument}, _spec, at)
       when name in ~w(float bits bitstring utf16 utf32 native unit) do
    fail(
      at,
      "#{name} is not part of <<>> in a script",
      "the words for a segment are " <> @segment_words
    )
  end

  defp segment_word({name, _argument}, _spec, at) do
    fail(
      at,
      "#{cut(name)} is not a word for a segment of <<>>",
      "the words for a segment are " <> @segment_words
    )
  end

  defp once(spec, key, value, at) do
    if Map.fetch!(spec, key) == nil,
      do: Map.put(spec, key, value),
      else: fail(at, "a segment of <<>> says the same thing twice")
  end

  # The size of a segment in a pattern is known when the pattern is matched: a
  # number, a variable that the pattern has bound before it, or a pinned one.
  defp segment_size(nil, _at, st), do: {nil, st}

  defp segment_size({:literal, at, number}, _at, st) when is_integer(number) and number >= 0,
    do: {literal(number, at, st), st}

  defp segment_size({:variable, _at, name}, segment_at, st) do
    case Map.fetch(st.bound, key(name)) do
      {:ok, slot} -> {{:slot, slot}, st}
      :error -> no_size(segment_at)
    end
  end

  defp segment_size({:pin, at, {:variable, _, name}}, _segment_at, st) do
    {slot, st} = pinned(name, at, st)
    {{:slot, slot}, st}
  end

  defp segment_size(_other, at, _st), do: no_size(at)

  @spec no_size(Syntax.position() | nil) :: no_return
  defp no_size(at) do
    fail(
      at,
      "in a pattern, the size of a segment is a number, a variable that the pattern " <>
        "has bound before it, or a pinned variable such as ^size"
    )
  end

  # What a segment holds in a pattern.
  defp segment_pattern({kind, _, _} = form, st) when kind in [:variable, :pin],
    do: pat(form, false, st)

  defp segment_pattern({:literal, _, value} = form, st)
       when is_integer(value) or is_binary(value),
       do: pat(form, false, st)

  defp segment_pattern({:unary, _, operator, {:literal, _, number}} = form, st)
       when operator in [:-, :+] and is_integer(number),
       do: pat(form, false, st)

  defp segment_pattern(form, _st) do
    fail(
      elem(form, 1),
      "in a pattern, a segment of <<>> is a variable, a pinned variable, " <>
        "or a number or a text that is written out"
    )
  end

  # A name of the context, which the dialect must have.
  defp context(name, at, st) do
    cond do
      is_map_key(st.dialect.context, name) ->
        name

      st.dialect.context == %{} ->
        fail(at, "this dialect has no context, so there is nothing to read with @#{cut(name)}")

      true ->
        hint = Suggest.closest(name, st.dialect.context |> Map.keys() |> Enum.sort())

        fail(
          at,
          "the context of this dialect has no @#{cut(name)}",
          hint && "did you mean @#{hint}?"
        )
    end
  end

  defp feature(feature, word, at, st) do
    if feature not in st.dialect.features, do: fail(at, "#{word} is switched off in this dialect")
  end

  # In a dialect whose scripts cannot make up atoms, an atom is one of the
  # vocabulary.
  defp declared(name, _at, %{vocabulary: nil}), do: name
  defp declared(name, _at, %{vocabulary: names}) when is_map_key(names, name), do: name

  defp declared(name, at, %{vocabulary: names}) do
    hint = Suggest.closest(name, names |> Map.keys() |> Enum.sort())

    fail(
      at,
      "the atom #{written(name)} is not part of this dialect, and a script cannot make up atoms in it",
      hint && "did you mean #{written(hint)}?"
    )
  end

  defp call_hint(name, arity, st) do
    known =
      listed(st.table) ++
        for(module <- st.modules.imports, key <- listed(st.modules.tables[module]), do: key) ++
        Map.keys(@operator_calls) ++
        Library.functions(@kernel) ++
        Enum.sort(Map.keys(st.commands)) ++ Enum.sort(Map.keys(st.effects))

    cond do
      lookup(name, st) != nil ->
        "#{cut(name)} is a variable here, and a function value is called with #{cut(name)}.()"

      nearest = nearest_arity(known, name, arity) ->
        "did you mean #{cut(name)}/#{nearest}?"

      best = Suggest.closest(name, for({known_name, ^arity} <- known, do: known_name)) ->
        "did you mean #{best}/#{arity}?"

      best = Suggest.closest(name, for({known_name, _arity} <- known, do: known_name)) ->
        {_name, other_arity} = Enum.find(known, &(elem(&1, 0) == best))
        "did you mean #{best}/#{other_arity}?"

      true ->
        nil
    end
  end

  # The functions of a table, each as its name and the number of its
  # arguments, in a fixed order.
  defp listed(table),
    do: Enum.sort(for({name, arity, _key} <- Map.keys(table), do: {name, arity}))

  # The number of arguments that this name can be called with and that is
  # closest to the number of the call.
  defp nearest_arity(known, name, arity) do
    case for({^name, other} <- known, other != arity, do: other) do
      [] -> nil
      others -> Enum.min_by(others, &{abs(&1 - arity), &1})
    end
  end

  # ------------------------------------------------------------ structs

  # The struct of the dialect that a script names.
  defp exposed(names, at, st) do
    name = Enum.join(names, ".")

    case st.dialect.structs do
      %{^name => exposed} ->
        exposed

      structs ->
        best = Suggest.closest(name, structs |> Map.keys() |> Enum.sort())

        fail(
          at,
          "struct #{cut(name)} is not part of this dialect",
          best && "did you mean #{best}?"
        )
    end
  end

  # The name of a struct, written as the second argument of is_struct.
  defp struct_named({:other, at, {:module, names}}, _call_at, st), do: exposed(names, at, st).name

  defp struct_named(_other, at, _st) do
    fail(
      at,
      "is_struct takes the name of a struct as its second argument, as in is_struct(value, Name)"
    )
  end

  # The fields that are written for a struct that a script builds or changes:
  # the dialect lets scripts do that, and each is a field of the struct that
  # stands once.
  defp built_fields(pairs, exposed, at) do
    if not exposed.build,
      do: fail(at, "a script cannot build or change a #{exposed.name} in this dialect")

    fields = fields(pairs, exposed)
    names = Enum.map(fields, &elem(&1, 0))

    case names -- Enum.uniq(names) do
      [] -> fields
      [twice | _] -> fail(at, "the field #{written(twice)} stands twice")
    end
  end

  # The fields that are written for a struct, each with what stands after it. A
  # script names the fields that its dialect lets it read, and no others.
  defp fields(pairs, exposed) do
    known = Enum.map(exposed.readable, &Atom.to_string/1)

    Enum.map(pairs, fn
      {{:atom, at, field}, value} ->
        cond do
          field in known ->
            {field, value}

          known == [] ->
            fail(at, "a script cannot look into a #{exposed.name}")

          true ->
            fail(at, "#{exposed.name} has no field #{written(field)}", field_hint(field, known))
        end

      {key, _value} ->
        fail(
          elem(key, 1),
          "a field of a struct is written as its name, as in %#{exposed.name}{name: value}"
        )
    end)
  end

  defp field_hint(field, known) do
    case Suggest.closest(field, known) do
      nil -> "its fields are " <> Enum.map_join(known, ", ", &written/1)
      best -> "did you mean #{written(best)}?"
    end
  end

  # The keys and values of a map, in the order they are written.
  defp pairs(pairs, st) do
    {ids, st} =
      Enum.map_reduce(pairs, st, fn {key, value}, st ->
        {key, st} = expression(key, false, st)
        {value, st} = expression(value, false, st)
        {[key, value], st}
      end)

    {Enum.concat(ids), st}
  end

  # A name of the script inside a message, cut to a size that is safe to show.
  # An atom as a script writes it, as in :busy and :"two words".
  defp written(name), do: Render.text(%Symbol{name: name}, 70)

  defp cut(name) when byte_size(name) <= 64, do: name
  defp cut(name), do: String.slice(name, 0, 64) <> "..."

  # For a name that is read as a variable and is not one.
  defp variable_hint(name, st) do
    named = fn known -> Enum.find(known, &(elem(&1, 0) == name)) end

    case {named.(listed(st.table)), named.(Enum.sort(Map.keys(st.commands)))} do
      {{_name, arity}, _command} -> callable_hint(name, arity, "function")
      {nil, {_name, arity}} -> callable_hint(name, arity, "command")
      {nil, nil} when is_map_key(st.dialect.context, name) -> "the context has @#{cut(name)}"
      {nil, nil} -> Suggest.hint(name, visible(st))
    end
  end

  defp callable_hint(name, 0, kind),
    do: "#{cut(name)}/0 is a #{kind}, and is called as #{cut(name)}()"

  defp callable_hint(name, arity, kind),
    do: "#{cut(name)}/#{arity} is a #{kind}, and is called as #{cut(name)}(...)"

  # ------------------------------------------------------------ values

  # The number of instructions that a pattern takes. A pattern that Ampule
  # cannot work with is an error of the script, at the place in the pattern
  # where it goes wrong. So are more patterns than a program can have: each of
  # them is kept in the program as the matcher walks it.
  defp sized({source, modifiers}, at, origin, total) do
    case Pattern.compile(source, modifiers) do
      {:ok, pattern} ->
        count = tuple_size(pattern.code)

        if total + count > Pattern.program_instructions() do
          fail(
            at,
            "the patterns of this script are too large together: they need more than " <>
              "#{Pattern.program_instructions()} instructions",
            "a count such as {100} repeats everything that it stands behind"
          )
        end

        count

      {:error, {offset, message, hint}} ->
        fail(inside(at, origin, source, offset), message, hint)
    end
  end

  # The place in the script of a byte of a pattern. Elixir has taken the
  # backslash out in front of every character that ends the pattern, so each of
  # those stands one column further in the script.
  defp inside(_at, {{line, column}, closing}, source, offset)
       when is_integer(offset) and offset <= byte_size(source) do
    before = binary_part(source, 0, offset)

    case :binary.matches(before, "\n") do
      [] ->
        {line, column + characters(before, closing)}

      breaks ->
        {last, 1} = List.last(breaks)
        rest = binary_part(before, last + 1, offset - last - 1)

        # Every line of a pattern between three quotes starts where the
        # pattern starts. The lines of any other pattern start at the first
        # column.
        start = if closing == nil, do: column, else: 1
        {line + length(breaks), start + characters(rest, closing)}
    end
  end

  defp inside(at, _origin, _source, _offset), do: at

  # The columns that a piece of a pattern takes in the script.
  defp characters(text, closing) do
    for <<byte <- text>>, reduce: 0 do
      count when byte == closing -> count + 2
      count when Bitwise.band(byte, 0xC0) == 0x80 -> count
      count -> count + 1
    end
  end

  defp literal(value, at, st) when is_integer(value) do
    limit = Bitwise.bsl(1, st.limits.integer_bits)

    if value < limit and value > -limit,
      do: value,
      else: fail(at, "this whole number has more than #{st.limits.integer_bits} bits")
  end

  defp literal(value, at, st) when is_binary(value) do
    if byte_size(value) <= st.limits.value_bytes,
      do: value,
      else:
        fail(
          at,
          "this text is longer than #{st.limits.value_bytes} bytes, the limit for one value"
        )
  end

  defp literal(value, _at, _st), do: value

  # ------------------------------------------------------------ patterns

  # The patterns of a parameter list. A name that stands in them more than once
  # must have the same value at each place.
  defp patterns(forms, st) do
    {patterns, st} = Enum.map_reduce(forms, %{st | bound: %{}}, &pat(&1, false, &2))
    {patterns, %{st | bound: %{}}}
  end

  # One pattern: the left side of =, or of a clause.
  defp pattern(form, reuse?, st) do
    {pattern, st} = pat(form, reuse?, %{st | bound: %{}})
    {pattern, %{st | bound: %{}}}
  end

  defp pat({:variable, _at, "_"}, _reuse?, st), do: {:pany, st}

  defp pat({:variable, _at, name}, reuse?, st) do
    key = key(name)

    case st.bound do
      %{^key => slot} ->
        {{:psame, slot}, st}

      bound ->
        reused = if reuse?, do: Map.get(elem(hd(st.scopes), 0), key)
        slot = reused || st.next_slot
        next_slot = if reused, do: st.next_slot, else: slot + 1

        st = %{
          st
          | next_slot: next_slot,
            pending: [{name, slot} | st.pending],
            bound: Map.put(bound, key, slot)
        }

        {{:pvar, slot}, st}
    end
  end

  defp pat({:literal, at, value}, _reuse?, st), do: {{:plit, literal(value, at, st)}, st}

  defp pat({:atom, _at, name}, _reuse?, st) when name in ["nil", "true", "false"],
    do: {{:plit, String.to_existing_atom(name)}, st}

  defp pat({:atom, at, name}, _reuse?, st), do: {{:patom, declared(name, at, st)}, st}

  defp pat({:unary, at, operator, {:literal, _, number}}, _reuse?, st)
       when operator in [:-, :+] and is_number(number),
       do: {{:plit, literal(if(operator == :-, do: -number, else: number), at, st)}, st}

  defp pat({:tuple, _at, elements}, _reuse?, st) do
    {patterns, st} = Enum.map_reduce(elements, st, &pat(&1, false, &2))
    {{:ptuple, length(patterns), patterns}, st}
  end

  defp pat({:list, _at, elements, tail}, _reuse?, st) do
    {patterns, st} = Enum.map_reduce(elements, st, &pat(&1, false, &2))

    {tail, st} =
      case tail do
        nil -> {nil, st}
        tail -> pat(tail, false, st)
      end

    {{:plist, patterns, tail}, st}
  end

  defp pat({:map, _at, pairs}, _reuse?, st) do
    {pairs, st} =
      Enum.map_reduce(pairs, st, fn {key, value}, st ->
        {key, st} = pattern_key(key, st)
        {pattern, st} = pat(value, false, st)
        {{key, pattern}, st}
      end)

    {{:pmap, pairs}, st}
  end

  # %Name{field: pattern}
  defp pat({:struct, at, names, pairs}, _reuse?, st) do
    exposed = exposed(names, at, st)

    {pairs, st} =
      Enum.map_reduce(fields(pairs, exposed), st, fn {field, value}, st ->
        {pattern, st} = pat(value, false, st)
        {{field, pattern}, st}
      end)

    {{:pstruct, exposed.name, pairs}, st}
  end

  defp pat({:struct_update, at, _names, _struct, _pairs}, _reuse?, _st),
    do: fail(at, "a pattern cannot change a struct")

  defp pat({:map_update, at, _map, _pairs}, _reuse?, _st),
    do: fail(at, "%{map | key => value} makes a map, and cannot stand in a pattern")

  # "text" <> rest
  defp pat({:binary, at, :<>, left, right}, _reuse?, st) do
    case left do
      {:literal, _, text} when is_binary(text) ->
        # Texts that follow each other are one text: "a" <> "b" <> rest starts
        # with "ab". A script can write tens of thousands of them, and the
        # machine would go through all of them at every match.
        {texts, last} = texts(right, [text])
        {rest, st} = rest_of_text(last, at, st)
        {{:pprefix, literal(IO.iodata_to_binary(Enum.reverse(texts)), at, st), rest}, st}

      _other ->
        fail(at, "in a pattern, the left side of <> is a text that is written out")
    end
  end

  defp pat({:pin, at, {:variable, _, name}}, _reuse?, st) do
    {slot, st} = pinned(name, at, st)
    {{:ppin, slot}, st}
  end

  defp pat({:pin, at, _other}, _reuse?, _st), do: fail(at, "^ pins a variable, as in ^name")

  # pattern = pattern
  defp pat({:match, _at, left, right}, _reuse?, st) do
    {one, st} = pat(left, false, st)
    {other, st} = pat(right, false, st)
    {{:pboth, one, other}, st}
  end

  # <<...>>
  defp pat({:bits, at, segments}, _reuse?, st) do
    feature(:bits, "<<>>", at, st)
    last = length(segments) - 1

    {segments, st} =
      segments
      |> Enum.with_index()
      |> Enum.map_reduce(st, fn
        {{:segment, segment_at, value, modifiers}, index}, st ->
          {type, size, endian, signed?} = segment(modifiers, value, segment_at)
          {size, st} = segment_size(size, segment_at, st)

          # A text that is written out takes as many bytes as it has.
          size =
            case value do
              {:literal, _, text} when is_binary(text) and size == nil -> byte_size(text)
              _other -> size
            end

          if type == :binary and size == nil and index != last do
            fail(
              segment_at,
              "a binary segment without a size takes all that is left, " <>
                "so it can only be the last segment of a pattern"
            )
          end

          {pattern, st} = segment_pattern(value, st)
          {{pattern, type, size, endian, signed?}, st}

        {{:invalid, invalid_at, message}, _index}, _st ->
          fail(invalid_at, message)
      end)

    {{:pbits, segments}, st}
  end

  defp pat({:interpolation, at, _parts}, _reuse?, _st),
    do: fail(at, "a text in a pattern cannot have \#{} in it")

  defp pat({:context, at, name}, _reuse?, _st) do
    fail(
      at,
      "@#{cut(name)} is a value of the context, which a script cannot change, " <>
        "so it cannot stand in a pattern"
    )
  end

  defp pat({:invalid, at, message}, _reuse?, _st), do: fail(at, message)

  defp pat({:binary, at, :.., _first, _last}, _reuse?, _st), do: range_pattern(at)
  defp pat({:range, at, _first, _last, _step}, _reuse?, _st), do: range_pattern(at)

  defp pat(form, _reuse?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: fail(elem(form, 1), "this cannot stand in a pattern")

  @spec range_pattern(Syntax.position() | nil) :: no_return
  defp range_pattern(at) do
    fail(
      at,
      "a range cannot stand in a pattern",
      "give the range a name, and read its parts as name.first, name.last and name.step"
    )
  end

  # The texts that are written out at the start of what stands after <>, the
  # last one first, and what follows them.
  defp texts({:binary, _at, :<>, {:literal, _, text}, right}, found) when is_binary(text),
    do: texts(right, [text | found])

  defp texts(last, found), do: {found, last}

  # What can stand after <> in a pattern: the rest of the text.
  defp rest_of_text({kind, _, _} = form, _at, st) when kind in [:variable, :literal, :pin],
    do: text_pattern(pat(form, false, st), form)

  defp rest_of_text({:binary, _, :<>, _, _} = form, _at, st), do: pat(form, false, st)

  defp rest_of_text(_form, at, _st),
    do: fail(at, "in a pattern, the right side of <> is a variable or a text")

  defp text_pattern({{:plit, value}, _st}, {:literal, at, _}) when not is_binary(value),
    do: fail(at, "in a pattern, the right side of <> is a variable or a text")

  defp text_pattern(result, _form), do: result

  # A key in a map pattern is written out, or is a pinned variable.
  defp pattern_key({:literal, at, value}, st), do: {literal(value, at, st), st}

  defp pattern_key({:atom, _at, name}, st) when name in ["nil", "true", "false"],
    do: {String.to_existing_atom(name), st}

  defp pattern_key({:atom, at, name}, st), do: {{:atom, declared(name, at, st)}, st}

  defp pattern_key({:unary, at, operator, {:literal, _, number}}, st)
       when operator in [:-, :+] and is_number(number),
       do: {literal(if(operator == :-, do: -number, else: number), at, st), st}

  defp pattern_key({:pin, at, {:variable, _, name}}, st) do
    {slot, st} = pinned(name, at, st)
    {{:pin, slot}, st}
  end

  defp pattern_key(form, _st) when is_tuple(form) and tuple_size(form) >= 2 do
    fail(
      elem(form, 1),
      "a key in a pattern is a number, an atom or a text that is written out, " <>
        "or a pinned variable such as ^key"
    )
  end

  # A pinned variable is read as it was before the pattern.
  defp pinned(name, at, st) do
    case lookup(name, st) do
      nil -> fail(at, "undefined variable #{cut(name)}", variable_hint(name, st))
      slot -> {slot, %{st | reads: Map.put(st.reads, slot, true)}}
    end
  end
end
