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
  #     {:var, slot}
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
  #     {:apply, node, arguments, tail?}   f.(x)
  #     {:fn, function, arity, kept}       makes a function value that keeps the
  #                                        variables in these slots
  #
  # A pattern is :pany, {:pvar, slot} or {:plit, value}.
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

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Suggest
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
            # of the function that is being compiled
            owner: 0,
            space: 0,
            next_slot: 0,
            scopes: [],
            visible: %{},
            pending: [],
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
    {:ok, script(forms, %__MODULE__{features: dialect.features, limits: limits})}
  catch
    {:compile_error, at, message, hint} -> {:error, {at, message, hint}}
  end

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
    {pattern, st} = pattern(left, statement?, st)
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
       when operator in @arithmetic or operator in @comparison or operator == :<> do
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

      true ->
        fail(at, "undefined function #{cut(name)}/#{arity}", call_hint(name, arity, st))
    end
  end

  defp expr({:apply, at, callee, args}, tail?, _statement?, st) do
    {callee, st} = expression(callee, false, st)
    {ids, st} = Enum.map_reduce(args, st, &expression(&1, false, &2))
    emit({:apply, callee, ids, tail? and st.space != 0}, at, st)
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

  defp expr(form, _tail?, _statement?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: not_part(elem(form, 1))

  @spec not_part(Syntax.position() | nil) :: no_return
  defp not_part(at), do: fail(at, "this piece of syntax is not part of the language")

  defp feature(feature, word, at, st) do
    if feature not in st.features, do: fail(at, "#{word} is switched off in this dialect")
  end

  defp call_hint(name, arity, st) do
    known = Map.keys(st.table) ++ Map.keys(@operator_calls)

    cond do
      lookup(name, st) != nil ->
        "#{cut(name)} is a variable here, and a function value is called with #{cut(name)}.()"

      other =
          Enum.find(known, fn {known_name, known_arity} ->
            known_name == name and known_arity != arity
          end) ->
        "did you mean #{cut(name)}/#{elem(other, 1)}?"

      best = Suggest.closest(name, for({known_name, ^arity} <- known, do: known_name)) ->
        "did you mean #{best}/#{arity}?"

      best = Suggest.closest(name, for({known_name, _arity} <- known, do: known_name)) ->
        {_name, other_arity} = Enum.find(known, &(elem(&1, 0) == best))
        "did you mean #{best}/#{other_arity}?"

      true ->
        nil
    end
  end

  # A name of the script inside a message, cut to a size that is safe to show.
  defp cut(name) when byte_size(name) <= 64, do: name
  defp cut(name), do: String.slice(name, 0, 64) <> "..."

  # For a name that is read as a variable and is not one.
  defp variable_hint(name, st) do
    case Enum.find(Map.keys(st.table), fn {known, _arity} -> known == name end) do
      {_name, 0} ->
        "#{cut(name)}/0 is a function, and is called as #{cut(name)}()"

      {_name, arity} ->
        "#{cut(name)}/#{arity} is a function, and is called as #{cut(name)}(...)"

      nil ->
        Suggest.hint(name, visible(st))
    end
  end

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

  # The patterns of a parameter list. A name can stand in them once.
  defp patterns(forms, st) do
    {patterns, st} = Enum.map_reduce(forms, st, &pattern(&1, false, &2))

    names = for {name, _slot} <- st.pending, do: name

    case names -- Enum.uniq(names) do
      [] ->
        {patterns, st}

      [name | _] ->
        fail(elem(hd(forms), 1), "the variable #{cut(name)} stands twice in these parameters")
    end
  end

  defp pattern({:variable, _at, "_"}, _statement?, st), do: {:pany, st}

  defp pattern({:variable, _at, name}, statement?, st) do
    # A statement that binds a name its own block has bound before uses the
    # same slot again. Nothing else can still read the old value.
    reused = if statement?, do: Map.get(elem(hd(st.scopes), 0), name)

    case reused do
      nil ->
        slot = st.next_slot
        {{:pvar, slot}, %{st | next_slot: slot + 1, pending: [{name, slot} | st.pending]}}

      slot ->
        {{:pvar, slot}, %{st | pending: [{name, slot} | st.pending]}}
    end
  end

  defp pattern({:literal, at, value}, _statement?, st), do: {{:plit, literal(value, at, st)}, st}

  defp pattern({:unary, at, operator, {:literal, _, number}}, _statement?, st)
       when operator in [:-, :+] and is_number(number),
       do: {{:plit, literal(if(operator == :-, do: -number, else: number), at, st)}, st}

  defp pattern({:interpolation, at, _parts}, _statement?, _st),
    do: fail(at, "a text in a pattern cannot have \#{} in it")

  defp pattern({:invalid, at, message}, _statement?, _st), do: fail(at, message)

  defp pattern(form, _statement?, _st) when is_tuple(form) and tuple_size(form) >= 2,
    do: fail(elem(form, 1), "this cannot stand in a pattern")
end
