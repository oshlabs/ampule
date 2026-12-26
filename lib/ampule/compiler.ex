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
  #     {:atom, name}                      becomes {:lit, atom} when the program is linked
  #     {:var, slot}
  #     {:tuple, nodes}, {:list, nodes}
  #     {:cons, nodes}                     [a, b | tail]: the last node is the tail
  #     {:map, nodes}                      key, value, key, value, ...
  #     {:update, nodes}                   %{map | key => value}: the map, then as above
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
  #                                        what the machine needs to make the call
  #     {:effect, name, arguments}         a call of an effect of the dialect. When
  #                                        the program is linked, the name becomes
  #                                        what a run needs to make the request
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
  #     {:pprefix, text, pattern}          "text" <> rest
  #     {:pboth, pattern, pattern}         pattern = pattern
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
  alias Ampule.Limits
  alias Ampule.Render
  alias Ampule.Suggest
  alias Ampule.Symbol
  alias Ampule.Syntax

  defstruct nodes: [],
            places: [],
            owners: [],
            next: 0,
            functions: %{},
            labels: %{},
            spaces: %{},
            table: %{},
            function_count: 0,
            features: [],
            limits: nil,
            # of the dialect: its commands and its effects by name and number of
            # arguments, the names of its context, and its vocabulary by name
            # when a script cannot make up atoms
            commands: %{},
            effects: %{},
            context: %{},
            vocabulary: nil,
            # of the function that is being compiled
            owner: 0,
            space: 0,
            next_slot: 0,
            scopes: [],
            visible: %{},
            pending: [],
            # the variables that the pattern being compiled has bound so far
            bound: %{},
            statement?: false,
            # the slots that were read, as a set: a function value keeps the
            # variables that its body reads and that were bound outside of it
            reads: %{},
            slots: %{}

  @typep state :: %__MODULE__{}
  @typep id :: non_neg_integer

  @arithmetic [:+, :-, :*, :/]
  @comparison [:==, :!=, :<, :<=, :>, :>=]

  # Written as calls and compiled as operators.
  @operator_calls %{{"div", 2} => :div, {"rem", 2} => :rem}

  @reserved ~w(if unless case cond with fn def defp import on raise div rem and or not in when do end else true false nil)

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
  Compiles the forms of a script.

  Gives the code and the information for error reports, or the place, the message
  and the hint of the first thing that is wrong.
  """
  @spec compile([Syntax.form()], Dialect.t(), Limits.t()) ::
          {:ok, %{code: tuple, debug: map}}
          | {:error, {Syntax.position() | nil, String.t(), String.t() | nil}}
  def compile(forms, %Dialect{} = dialect, %Limits{} = limits) when is_list(forms) do
    st = %__MODULE__{
      features: dialect.features,
      limits: limits,
      commands: Dialect.calls(dialect),
      effects: Dialect.asks(dialect),
      context: Map.new(dialect.context, fn {name, _type} -> {Atom.to_string(name), true} end),
      vocabulary: if(dialect.atoms == :declared, do: Dialect.names(dialect))
    }

    {:ok, script(forms, st)}
  catch
    {:compile_error, at, message, hint} -> {:error, {at, message, hint}}
  end

  @doc ~S"""
  Whether a name with that number of arguments is a word of the language, which
  a command cannot take.
  """
  @spec word?(String.t(), non_neg_integer) :: boolean
  def word?(name, arity) when is_binary(name) and is_integer(arity) do
    name in @reserved or is_map_key(@left_out, name) or is_map_key(@operator_calls, {name, arity})
  end

  @doc ~S"""
  Makes the code ready to run in one dialect.

  Every atom gets its form, from the names of the vocabulary, every call of a
  command gets what the machine needs to make it, and every call of an effect
  what a run needs to make the request. The vocabulary comes along with the
  code, for the values that the host hands to the script.
  """
  @spec link(
          tuple,
          %{String.t() => atom},
          %{{String.t(), non_neg_integer} => Dialect.command()},
          %{{String.t(), non_neg_integer} => tuple}
        ) :: tuple
  def link({nodes, functions, main}, names, commands, effects)
      when is_map(names) and is_map(commands) and is_map(effects) do
    nodes =
      nodes
      |> Tuple.to_list()
      |> Enum.map(&(&1 |> link_call(commands, effects) |> link_node(names)))
      |> List.to_tuple()

    functions =
      functions
      |> Tuple.to_list()
      |> Enum.map(fn {arity, clauses} -> {arity, Enum.map(clauses, &link_clause(&1, names))} end)
      |> List.to_tuple()

    {nodes, functions, main, names}
  end

  defp link_call({:command, name, arguments}, commands, _effects) do
    command = Map.fetch!(commands, {name, length(arguments)})
    {:command, Command.spec(command), arguments}
  end

  defp link_call({:effect, name, arguments}, _commands, effects),
    do: {:effect, Map.fetch!(effects, {name, length(arguments)}), arguments}

  defp link_call(node, _commands, _effects), do: node

  defp link_node({:atom, name}, names), do: {:lit, atom(name, names)}
  defp link_node({:field, node, name}, names), do: {:field, node, atom(name, names)}

  defp link_node({:match, pattern, node}, names),
    do: {:match, link_pattern(pattern, names), node}

  defp link_node({:case, subject, clauses}, names),
    do: {:case, subject, Enum.map(clauses, &link_clause(&1, names))}

  defp link_node(node, _names), do: node

  defp link_clause({patterns, guard, body}, names) when is_list(patterns),
    do: {Enum.map(patterns, &link_pattern(&1, names)), guard, body}

  defp link_clause({pattern, guard, body}, names),
    do: {link_pattern(pattern, names), guard, body}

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
  def unlink({nodes, functions, main, _names}) do
    nodes = nodes |> Tuple.to_list() |> Enum.map(&unlink_node/1) |> List.to_tuple()

    functions =
      functions
      |> Tuple.to_list()
      |> Enum.map(fn {arity, clauses} -> {arity, Enum.map(clauses, &unlink_clause/1)} end)
      |> List.to_tuple()

    {nodes, functions, main}
  end

  # nil, true and false are written out in the code as they are, so every other
  # atom in it was a name.
  defguardp is_named(atom) when is_atom(atom) and atom not in [nil, true, false]

  defp unlink_node({:lit, atom}) when is_named(atom), do: {:atom, Atom.to_string(atom)}
  defp unlink_node({:lit, %Symbol{name: name}}), do: {:atom, name}
  defp unlink_node({:field, node, key}), do: {:field, node, name(key)}
  defp unlink_node({:match, pattern, node}), do: {:match, unlink_pattern(pattern), node}

  defp unlink_node({:case, subject, clauses}),
    do: {:case, subject, Enum.map(clauses, &unlink_clause/1)}

  defp unlink_node({:command, {_module, function, _params, _result, _cost, _label}, arguments}),
    do: {:command, Atom.to_string(function), arguments}

  defp unlink_node({:effect, {name, _params, _defaults, _type, _savepoint, _label}, arguments}),
    do: {:effect, Atom.to_string(name), arguments}

  defp unlink_node(node), do: node

  defp unlink_clause({patterns, guard, body}) when is_list(patterns),
    do: {Enum.map(patterns, &unlink_pattern/1), guard, body}

  defp unlink_clause({pattern, guard, body}), do: {unlink_pattern(pattern), guard, body}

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

  defp script(forms, st) do
    {definitions, main} = Enum.split_with(forms, &match?({:def, _, _, _, _, _, _}, &1))

    # Functions can be seen in the whole script, whatever the order. So all of
    # them get their number before anything is compiled. The main flow is number 0.
    st = Enum.reduce(definitions, %{st | function_count: 1}, &declare/2)

    st = function(st, 0, "the main flow", fn st -> block(main, {1, 1}, false, st) end)

    st =
      Enum.reduce(definitions, st, fn {:def, _at, _kind, name, parameters, guard, body}, st ->
        index = Map.fetch!(st.table, {name, length(parameters)})
        label = "#{cut(name)}/#{length(parameters)}"

        function(st, index, label, fn st ->
          clause(parameters, guard, body, st)
        end)
      end)

    count = st.function_count
    functions = for index <- 0..(count - 1), do: Map.fetch!(st.functions, index)

    %{
      code: {st.nodes |> Enum.reverse() |> List.to_tuple(), List.to_tuple(functions), 0},
      debug: %{
        places: st.places |> Enum.reverse() |> List.to_tuple(),
        owners: st.owners |> Enum.reverse() |> List.to_tuple(),
        labels: List.to_tuple(for index <- 0..(count - 1), do: Map.fetch!(st.labels, index)),
        spaces: List.to_tuple(for index <- 0..(count - 1), do: Map.fetch!(st.spaces, index)),
        slots: st.slots
      }
    }
  end

  defp declare({:def, at, _kind, name, parameters, _guard, _body}, st) do
    key = {name, length(parameters)}

    cond do
      :def not in st.features ->
        fail(at, "def is switched off in this dialect")

      name in @reserved or is_map_key(@left_out, name) ->
        fail(at, "a function cannot have the name #{cut(name)}, which is a word of the language")

      is_map_key(st.table, key) ->
        fail(at, "#{cut(name)}/#{length(parameters)} is defined more than once")

      is_map_key(st.commands, key) ->
        fail(
          at,
          "#{cut(name)}/#{length(parameters)} is a command of this dialect, " <>
            "and a function of a script cannot have its name"
        )

      is_map_key(st.effects, key) ->
        fail(
          at,
          "#{cut(name)}/#{length(parameters)} is an effect of this dialect, " <>
            "and a function of a script cannot have its name"
        )

      true ->
        %{
          st
          | table: Map.put(st.table, key, st.function_count),
            function_count: st.function_count + 1
        }
    end
  end

  # Compiles one function with slots of its own: the main flow, or a def.
  defp function(st, index, label, body) do
    st = %{st | owner: index, space: index, next_slot: 0, pending: []}
    st = open_scope(%{st | scopes: [], visible: %{}})

    st = %{
      st
      | labels: Map.put(st.labels, index, label),
        spaces: Map.put(st.spaces, index, index)
    }

    case body.(st) do
      {:clause, clause, st} ->
        st = close_scope(st)
        %{st | functions: Map.put(st.functions, index, {length(elem(clause, 0)), [clause]})}

      {id, st} ->
        st = close_scope(st)
        %{st | functions: Map.put(st.functions, index, {0, [{[], nil, id}]})}
    end
  end

  # The parameters and the body of a function, in the scope that is open.
  defp clause(parameters, guard, body, st) do
    if guard, do: not_part(elem(guard, 1))
    {patterns, st} = patterns(parameters, st)
    st = commit(st)
    {id, st} = expression(body, true, st)
    {:clause, {patterns, nil, id}, st}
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

  defp open_scope(st), do: %{st | scopes: [{%{}, [], st.visible} | st.scopes]}

  defp close_scope(%{scopes: [{_own, entries, visible} | rest]} = st) do
    last = st.next - 1
    seen = for {name, slot, from} <- entries, do: {slot, name, from, last}
    slots = Map.update(st.slots, st.space, seen, &(seen ++ &1))
    %{st | scopes: rest, visible: visible, slots: slots}
  end

  # What a statement has bound can be seen from here on.
  defp commit(%{pending: []} = st), do: st

  defp commit(%{scopes: [{own, entries, before} | rest], pending: pending} = st) do
    {own, entries, visible} =
      Enum.reduce(Enum.reverse(pending), {own, entries, st.visible}, &bind(&1, &2, st.next))

    %{st | scopes: [{own, entries, before} | rest], visible: visible, pending: []}
  end

  # A statement that used the slot of its name again has nothing to add.
  defp bind({name, slot}, {own, _entries, _visible} = scope, _from)
       when :erlang.map_get(name, own) == slot,
       do: scope

  defp bind({name, slot}, {own, entries, visible}, from),
    do: {Map.put(own, name, slot), [{name, slot, from} | entries], Map.put(visible, name, slot)}

  defp lookup(name, st), do: Map.get(st.visible, name)

  # The names that can be read, in a fixed order, as candidates for a suggestion.
  defp visible(st), do: st.visible |> Map.keys() |> Enum.sort()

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
        {id, st} = expression(form, tail? and index == last, %{st | statement?: true})
        {id, commit(st)}
      end)

    case ids do
      [id] -> {id, st}
      ids -> emit({:seq, List.to_tuple(ids)}, at, st)
    end
  end

  # ------------------------------------------------------------ expressions

  @spec expression(Syntax.form(), boolean, state) :: {id, state}
  defp expression(form, tail?, st) do
    statement? = st.statement?
    expr(form, tail?, statement?, %{st | statement?: false})
  end

  defp expr({:literal, at, value}, _tail?, _statement?, st),
    do: emit({:lit, literal(value, at, st)}, at, st)

  # nil, true and false are the same values however they are written, as in
  # Elixir, where :nil is nil.
  defp expr({:atom, at, name}, _tail?, _statement?, st) when name in ["nil", "true", "false"],
    do: emit({:lit, String.to_existing_atom(name)}, at, st)

  defp expr({:atom, at, name}, _tail?, _statement?, st),
    do: emit({:atom, declared(name, at, st)}, at, st)

  defp expr({:context, at, name}, _tail?, _statement?, st) do
    cond do
      is_map_key(st.context, name) ->
        emit({:context, name}, at, st)

      st.context == %{} ->
        fail(at, "this dialect has no context, so there is nothing to read with @#{cut(name)}")

      true ->
        hint = Suggest.closest(name, st.context |> Map.keys() |> Enum.sort())

        fail(
          at,
          "the context of this dialect has no @#{cut(name)}",
          hint && "did you mean @#{hint}?"
        )
    end
  end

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
       when operator in @arithmetic or operator in @comparison or operator in [:<>, :++] do
    {left, st} = expression(left, false, st)
    {right, st} = expression(right, false, st)
    emit({:op2, operator, left, right}, at, st)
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

  defp expr({:case, at, subject, clauses}, tail?, _statement?, st) do
    feature(:case, "case", at, st)
    {subject, st} = expression(subject, false, st)
    st = commit(st)

    {clauses, st} =
      Enum.map_reduce(clauses, st, fn
        {:clause, _at, [one], nil, body}, st ->
          scoped(st, fn st ->
            {pattern, st} = pattern(one, false, st)
            {body, st} = expression(body, tail?, commit(st))
            {{pattern, nil, body}, st}
          end)

        {:clause, clause_at, [_one], _guard, _body}, _st ->
          not_part(clause_at)

        {:clause, clause_at, _patterns, _guard, _body}, _st ->
          fail(clause_at, "a clause of case has one pattern on the left of ->")
      end)

    emit({:case, subject, clauses}, at, st)
  end

  defp expr({:fn, at, clauses}, _tail?, _statement?, st) do
    feature(:fn, "fn", at, st)

    case clauses do
      [{:clause, _at, parameters, nil, body}] ->
        index = st.function_count
        label = "a function in #{Map.fetch!(st.labels, st.space)}"

        st = %{
          st
          | function_count: index + 1,
            labels: Map.put(st.labels, index, label),
            spaces: Map.put(st.spaces, index, st.space)
        }

        owner = st.owner
        pending = st.pending
        reads = st.reads
        # Every slot from this one on is bound inside the function value.
        first_inside = st.next_slot

        {{:clause, clause, _st}, st} =
          scoped(%{st | owner: index, reads: %{}}, fn st ->
            {:clause, clause, st} = clause(parameters, nil, body, st)
            {{:clause, clause, st}, st}
          end)

        # What the body reads from outside, the function value keeps. A function
        # value around this one has to keep the same, to hand it on.
        kept = st.reads |> Map.keys() |> Enum.filter(&(&1 < first_inside)) |> Enum.sort()
        reads = Enum.reduce(kept, reads, &Map.put(&2, &1, true))

        st = %{st | owner: owner, pending: pending, reads: reads}
        st = %{st | functions: Map.put(st.functions, index, {length(parameters), [clause]})}
        emit({:fn, index, length(parameters), kept}, at, st)

      _other ->
        not_part(at)
    end
  end

  defp expr({:def, at, kind, _name, _parameters, _guard, _body}, _tail?, _statement?, _st),
    do: fail(at, "#{kind} can only stand at the top level of a script")

  defp expr({:call, at, name, args, blocks}, tail?, _statement?, st) do
    arity = length(args)

    cond do
      is_map_key(@left_out, name) ->
        fail(at, Map.fetch!(@left_out, name))

      blocks != nil ->
        not_part(at)

      is_map_key(@operator_calls, {name, arity}) ->
        [left, right] = args
        {left, st} = expression(left, false, st)
        {right, st} = expression(right, false, st)
        emit({:op2, Map.fetch!(@operator_calls, {name, arity}), left, right}, at, st)

      is_map_key(st.table, {name, arity}) ->
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        # A call of the main flow always leaves its mark on the stack, so that
        # a report can say where the main flow stood.
        emit({:call, Map.fetch!(st.table, {name, arity}), ids, tail? and st.space != 0}, at, st)

      is_map_key(st.commands, {name, arity}) ->
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        emit({:command, name, ids}, at, st)

      is_map_key(st.effects, {name, arity}) ->
        {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
        emit({:effect, name, ids}, at, st)

      true ->
        fail(at, "undefined function #{cut(name)}/#{arity}", call_hint(name, arity, st))
    end
  end

  defp expr({:apply, at, callee, args}, tail?, _statement?, st) do
    {callee, st} = expression(callee, false, st)
    {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
    emit({:apply, callee, ids, tail? and st.space != 0}, at, st)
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

  defp expr(
         {:remote, at, {:module, _at, names}, _name, _args, _brackets?},
         _tail?,
         _statement?,
         _st
       ),
       do: fail(at, "module #{cut(Enum.join(names, "."))} is not available")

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

  defp expr(form, _tail?, _statement?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: not_part(elem(form, 1))

  @spec not_part(Syntax.position() | nil) :: no_return
  defp not_part(at), do: fail(at, "this piece of syntax is not part of the language")

  defp feature(feature, word, at, st) do
    if feature not in st.features, do: fail(at, "#{word} is switched off in this dialect")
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
      Map.keys(st.table) ++
        Map.keys(@operator_calls) ++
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

  # The number of arguments that this name can be called with and that is
  # closest to the number of the call.
  defp nearest_arity(known, name, arity) do
    case for({^name, other} <- known, other != arity, do: other) do
      [] -> nil
      others -> Enum.min_by(others, &{abs(&1 - arity), &1})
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
    named = fn table -> Enum.find(Enum.sort(Map.keys(table)), &(elem(&1, 0) == name)) end

    case {named.(st.table), named.(st.commands)} do
      {{_name, arity}, _command} -> callable_hint(name, arity, "function")
      {nil, {_name, arity}} -> callable_hint(name, arity, "command")
      {nil, nil} when is_map_key(st.context, name) -> "the context has @#{cut(name)}"
      {nil, nil} -> Suggest.hint(name, visible(st))
    end
  end

  defp callable_hint(name, 0, kind),
    do: "#{cut(name)}/0 is a #{kind}, and is called as #{cut(name)}()"

  defp callable_hint(name, arity, kind),
    do: "#{cut(name)}/#{arity} is a #{kind}, and is called as #{cut(name)}(...)"

  # ------------------------------------------------------------ values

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
    case st.bound do
      %{^name => slot} ->
        {{:psame, slot}, st}

      bound ->
        reused = if reuse?, do: Map.get(elem(hd(st.scopes), 0), name)
        slot = reused || st.next_slot
        next_slot = if reused, do: st.next_slot, else: slot + 1

        st = %{
          st
          | next_slot: next_slot,
            pending: [{name, slot} | st.pending],
            bound: Map.put(bound, name, slot)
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

  defp pat({:map_update, at, _map, _pairs}, _reuse?, _st),
    do: fail(at, "%{map | key => value} makes a map, and cannot stand in a pattern")

  # "text" <> rest
  defp pat({:binary, at, :<>, left, right}, _reuse?, st) do
    case left do
      {:literal, _, text} when is_binary(text) ->
        {rest, st} = rest_of_text(right, at, st)
        {{:pprefix, literal(text, at, st), rest}, st}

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

  defp pat(form, _reuse?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: fail(elem(form, 1), "this cannot stand in a pattern")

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
