defmodule Ampule.Verifier do
  @moduledoc false
  # Whether code that was read from a stored program is code that the compiler
  # could have made.
  #
  # A stored program is text from a stranger, like a script. A script goes
  # through the compiler, which lets nothing through that the machine cannot
  # work on. A stored program does not, so everything the compiler guarantees
  # about the form of the code is looked at here: every node is one of the
  # nodes of the language, every number of a node, a function or a variable is
  # one, every pattern is a pattern, and every value that is written out is one
  # that a script can hold.
  #
  # What the code means is not looked at, and need not be: whatever it does, it
  # does in steps that are counted, on values that are checked, like the code of
  # any script.
  #
  # The code is the form in which the compiler gives it, with every atom as
  # its name. Nothing in here raises.

  import Bitwise, only: [bsl: 2]

  alias Ampule.Limits
  alias Ampule.Symbol

  @operators1 [:-, :+, :not, :!]
  @operators2 [:+, :-, :*, :/, :div, :rem, :<>, :==, :!=, :<, :<=, :>, :>=, :++]
  @logic [:and, :or, :andalso, :orelse]
  @most bsl(1, 60)

  @doc ~S"""
  Reads the term that a stored program holds, without making an atom.

  The term is read in this module because this module names every atom that
  the code of a program can hold. An Erlang VM that loads a module when it is
  first used knows those atoms once this function runs, and not before: read
  anywhere else, a stored program is refused by a VM that has not compiled or
  loaded a program yet.
  """
  @spec decode(binary) :: {:ok, term} | {:error, String.t()}
  def decode(<<131, 80, _rest::binary>>), do: {:error, "it is compressed"}

  def decode(body) when is_binary(body) do
    case :erlang.binary_to_term(body, [:safe, :used]) do
      {term, used} when used == byte_size(body) -> {:ok, term}
      {_term, _used} -> {:error, "there are bytes after its end"}
    end
  rescue
    ArgumentError -> {:error, "it cannot be decoded"}
  end

  @doc ~S"""
  Looks at the code and at what error reports need. Gives `:ok`, or what is wrong
  in a few words.
  """
  @spec check(term, term, Limits.t()) :: :ok | {:error, String.t()}
  def check(code, debug, %Limits{} = limits) do
    v = code!(code, limits)
    debug!(debug, v)
    :ok
  catch
    {:wrong, why} -> {:error, why}
  end

  @doc ~S"""
  The names of all atoms that the code writes out, for a dialect whose scripts
  cannot make up atoms. The code has passed `check/3`.
  """
  @spec atoms(tuple) :: [String.t()]
  def atoms({nodes, functions, _main}) do
    in_nodes =
      nodes
      |> Tuple.to_list()
      |> Enum.flat_map(fn
        {:atom, name} -> [name]
        {:field, _node, name} -> [name]
        {:match, pattern, _node} -> pattern_atoms(pattern)
        {:case, _subject, clauses} -> Enum.flat_map(clauses, &pattern_atoms(elem(&1, 0)))
        _other -> []
      end)

    in_functions =
      for {_arity, clauses} <- Tuple.to_list(functions),
          {patterns, _guard, _body} <- clauses,
          pattern <- patterns,
          name <- pattern_atoms(pattern),
          do: name

    Enum.uniq(in_nodes ++ in_functions)
  end

  defp pattern_atoms({:patom, name}), do: [name]
  defp pattern_atoms({:ptuple, _size, patterns}), do: Enum.flat_map(patterns, &pattern_atoms/1)

  defp pattern_atoms({:plist, patterns, tail}),
    do: Enum.flat_map(patterns, &pattern_atoms/1) ++ if(tail, do: pattern_atoms(tail), else: [])

  defp pattern_atoms({:pmap, pairs}) do
    Enum.flat_map(pairs, fn
      {{:atom, name}, pattern} -> [name | pattern_atoms(pattern)]
      {_key, pattern} -> pattern_atoms(pattern)
    end)
  end

  defp pattern_atoms({:pprefix, _text, pattern}), do: pattern_atoms(pattern)
  defp pattern_atoms({:pboth, one, other}), do: pattern_atoms(one) ++ pattern_atoms(other)
  defp pattern_atoms(_other), do: []

  @spec wrong(String.t()) :: no_return
  defp wrong(why), do: throw({:wrong, why})

  # ------------------------------------------------------------ the code

  defp code!({nodes, functions, 0}, limits)
       when is_tuple(nodes) and is_tuple(functions) and tuple_size(functions) > 0 do
    arities =
      functions
      |> Tuple.to_list()
      |> Enum.map(fn
        {arity, clauses} when is_integer(arity) and arity >= 0 and is_list(clauses) -> arity
        _other -> wrong("the table of functions has something that is not a function")
      end)
      |> List.to_tuple()

    v = %{
      nodes: tuple_size(nodes),
      arities: arities,
      whole: bsl(1, limits.integer_bits),
      bytes: limits.value_bytes
    }

    # The main flow is one clause without parameters.
    case elem(functions, 0) do
      {0, [{[], nil, _body}]} -> :ok
      _other -> wrong("the first function is not a main flow")
    end

    for {arity, clauses} <- Tuple.to_list(functions) do
      if clauses == [], do: wrong("a function has no clause")
      Enum.each(clauses, &clause!(&1, arity, v))
    end

    nodes |> Tuple.to_list() |> Enum.each(&node!(&1, v))
    v
  end

  defp code!(_other, _limits), do: wrong("it is not code")

  defp clause!({patterns, nil, body}, arity, v) when is_list(patterns) do
    if length(patterns) != arity, do: wrong("a clause has the wrong number of parameters")
    Enum.each(patterns, &pattern!(&1, v))
    id!(body, v)
  end

  defp clause!(_other, _arity, _v), do: wrong("a function has something that is not a clause")

  defp id!(id, v) when is_integer(id) and id >= 0 and id < v.nodes, do: :ok
  defp id!(_other, _v), do: wrong("a node names a node that is not there")

  defp ids!(ids, v) when is_list(ids), do: Enum.each(ids, &id!(&1, v))
  defp ids!(_other, _v), do: wrong("the parts of a node are not a list of nodes")

  defp slot!(slot) when is_integer(slot) and slot >= 0 and slot < @most, do: :ok
  defp slot!(_other), do: wrong("a variable is not a number")

  defp name!(name) do
    if Symbol.name?(name), do: :ok, else: wrong("a name is not a name")
  end

  # nil, true and false are values that are written out, and the compiler never
  # gives them as the name of an atom. With one form for each, the code can be
  # stored again exactly as it was read.
  defp atom!(name) do
    name!(name)
    if name in ["nil", "true", "false"], do: wrong("nil, true or false is written as a name")
  end

  # A function that a call or a function value names. The main flow is not one.
  defp function!(index, arity, v)
       when is_integer(index) and index > 0 and index < tuple_size(v.arities) do
    if elem(v.arities, index) == arity,
      do: :ok,
      else: wrong("a call has the wrong number of arguments")
  end

  defp function!(_index, _arity, _v), do: wrong("a call names a function that is not there")

  # A value that is written out: a number, a text, nil, true or false.
  defp literal!(value, v) when is_integer(value) do
    if value < v.whole and value > -v.whole,
      do: :ok,
      else: wrong("a whole number is over the limit")
  end

  defp literal!(value, _v) when is_float(value), do: :ok

  defp literal!(value, v) when is_binary(value) do
    if byte_size(value) <= v.bytes, do: :ok, else: wrong("a text is over the limit")
  end

  defp literal!(value, _v) when value == nil or value == true or value == false, do: :ok
  defp literal!(_other, _v), do: wrong("a value that is written out is not a number or a text")

  defp node!({:lit, value}, v), do: literal!(value, v)
  defp node!({:atom, name}, _v), do: atom!(name)
  defp node!({:var, slot}, _v), do: slot!(slot)
  defp node!({kind, ids}, v) when kind in [:tuple, :list, :interp], do: ids!(ids, v)

  defp node!({:cons, ids}, v) do
    ids!(ids, v)
    if length(ids) < 2, do: wrong("a list with a tail has no element")
  end

  defp node!({:map, ids}, v) do
    ids!(ids, v)
    if rem(length(ids), 2) != 0, do: wrong("a map has a key without a value")
  end

  defp node!({:update, ids}, v) do
    ids!(ids, v)
    if length(ids) < 3 or rem(length(ids), 2) != 1, do: wrong("a changed map has no entries")
  end

  defp node!({:field, id, name}, v) do
    id!(id, v)
    name!(name)
  end

  defp node!({:match, pattern, id}, v) do
    pattern!(pattern, v)
    id!(id, v)
  end

  defp node!({:seq, ids}, v) when is_tuple(ids) and tuple_size(ids) >= 2,
    do: ids |> Tuple.to_list() |> ids!(v)

  defp node!({:if, condition, then, otherwise}, v), do: ids!([condition, then, otherwise], v)

  defp node!({:case, subject, clauses}, v) when is_list(clauses) and clauses != [] do
    id!(subject, v)

    Enum.each(clauses, fn
      {pattern, nil, body} ->
        pattern!(pattern, v)
        id!(body, v)

      _other ->
        wrong("a case has something that is not a clause")
    end)
  end

  defp node!({:op1, operator, id}, v) when operator in @operators1, do: id!(id, v)

  defp node!({:op2, operator, left, right}, v) when operator in @operators2,
    do: ids!([left, right], v)

  defp node!({logic, left, right}, v) when logic in @logic, do: ids!([left, right], v)

  defp node!({:call, function, ids, tail?}, v) when is_boolean(tail?) do
    ids!(ids, v)
    function!(function, length(ids), v)
  end

  defp node!({:apply, id, ids, tail?}, v) when is_boolean(tail?) do
    id!(id, v)
    ids!(ids, v)
  end

  defp node!({kind, name, ids}, v) when kind in [:command, :effect] do
    name!(name)
    ids!(ids, v)
  end

  defp node!({:context, name}, _v), do: name!(name)

  # The variables that a function value keeps, each once.
  defp node!({:fn, function, arity, kept}, v) when is_list(kept) do
    function!(function, arity, v)
    Enum.each(kept, &slot!/1)
    if kept != Enum.uniq(kept), do: wrong("a function value keeps a variable twice")
  end

  defp node!(_other, _v), do: wrong("it has something that is not a node")

  defp pattern!(:pany, _v), do: :ok
  defp pattern!({kind, slot}, _v) when kind in [:pvar, :psame, :ppin], do: slot!(slot)
  defp pattern!({:plit, value}, v), do: literal!(value, v)
  defp pattern!({:patom, name}, _v), do: atom!(name)

  defp pattern!({:ptuple, size, patterns}, v) when is_list(patterns) and length(patterns) == size,
    do: Enum.each(patterns, &pattern!(&1, v))

  defp pattern!({:plist, patterns, tail}, v) when is_list(patterns) do
    Enum.each(patterns, &pattern!(&1, v))
    if tail != nil, do: pattern!(tail, v)
  end

  defp pattern!({:pmap, pairs}, v) when is_list(pairs) do
    Enum.each(pairs, fn
      {{:atom, name}, pattern} ->
        atom!(name)
        pattern!(pattern, v)

      {{:pin, slot}, pattern} ->
        slot!(slot)
        pattern!(pattern, v)

      {key, pattern} ->
        literal!(key, v)
        pattern!(pattern, v)

      _other ->
        wrong("a pattern of a map has something that is not an entry")
    end)
  end

  defp pattern!({:pprefix, text, pattern}, v) when is_binary(text) do
    literal!(text, v)
    pattern!(pattern, v)
  end

  defp pattern!({:pboth, one, other}, v) do
    pattern!(one, v)
    pattern!(other, v)
  end

  defp pattern!(_other, _v), do: wrong("it has something that is not a pattern")

  # ------------------------------------------------------------ for error reports

  # The place of every node and the function it is in, the name of every
  # function and the function whose variables it sees, and the names of the
  # variables.
  defp debug!(debug, v) do
    with %{places: places, owners: owners, labels: labels, spaces: spaces, slots: slots}
         when map_size(debug) == 5 <- debug,
         true <- Enum.all?([places, owners, labels, spaces], &is_tuple/1) and is_map(slots) do
      functions = tuple_size(v.arities)
      sizes = Enum.map([places, owners, labels, spaces], &tuple_size/1)

      if sizes != [v.nodes, v.nodes, functions, functions],
        do: wrong("what error reports need does not fit the code")

      Enum.each(Tuple.to_list(places), &place!/1)
      Enum.each(Tuple.to_list(owners) ++ Tuple.to_list(spaces), &function!(&1, functions))
      Enum.each(Tuple.to_list(labels), &text!/1)
      Enum.each(slots, &named!(&1, functions))
    else
      _other -> wrong("it has not what error reports need")
    end
  end

  defp place!({line, column})
       when is_integer(line) and line > 0 and line < @most and is_integer(column) and column > 0 and
              column < @most,
       do: :ok

  defp place!(_other), do: wrong("a place is not a line and a column")

  defp function!(index, functions) when is_integer(index) and index >= 0 and index < functions,
    do: :ok

  defp function!(_other, _functions), do: wrong("a node is in a function that is not there")

  # The names of the variables that a function sees.
  defp named!({space, entries}, functions)
       when is_integer(space) and space >= 0 and space < functions and is_list(entries),
       do: Enum.each(entries, &variable!/1)

  defp named!(_other, _functions), do: wrong("the names of the variables are not by function")

  defp variable!({slot, name, from, to}) when is_integer(from) and is_integer(to) do
    slot!(slot)
    text!(name)
  end

  defp variable!(_other), do: wrong("a variable has no name")

  defp text!(text) do
    if is_binary(text) and String.valid?(text), do: :ok, else: wrong("a name is not text")
  end
end
