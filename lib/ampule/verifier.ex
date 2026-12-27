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
  # Four things the machine counts on are looked at as well, because whoever
  # wrote the binary chose them. The parts of a node come before it, and every
  # node stands in one place, so the code is the tree that the compiler makes
  # and no node is a part of itself. A call that takes the place of its caller
  # is the last thing its function does, so the depth of calls is counted. No
  # node and no function of the script is larger than the text of a script can
  # make it, so the patterns and guards of one choice are no more work than a
  # script can give the machine in one piece. And the code of the script names
  # nothing of the code behind it but the functions that it calls there: that
  # code is Ampule's own, and Ampule.Program holds it to what the compiler
  # makes.
  #
  # The code is the form in which the compiler gives it, with every atom as
  # its name. Nothing in here raises.

  import Bitwise, only: [bsl: 2, bsr: 2]

  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Modules
  alias Ampule.Pattern
  alias Ampule.Report
  alias Ampule.Symbol

  # The operators with one and with two operands. Those that a guard can use
  # are a part of them: a guard cannot join, take apart or raise.
  @functions1 [:abs, :length, :hd, :tl, :tuple_size, :map_size, :byte_size] ++
                [:is_integer, :is_float, :is_number, :is_binary, :is_atom, :is_boolean] ++
                [:is_nil, :is_list, :is_tuple, :is_map, :is_struct, :is_function]
  @tests1 [:-, :+, :not] ++ @functions1
  @operators1 [:!, :raise] ++ @tests1
  @tests2 [:+, :-, :*, :/, :div, :rem, :==, :!=, :===, :!==, :<, :<=, :>, :>=] ++
            [:in, :elem, :is_map_key, :is_function]
  @operators2 [:<>, :++, :--, :access] ++ @tests2
  @logic [:and, :or, :andalso, :orelse]
  @most bsl(1, 60)

  # Every atom that a stored program holds, by its name: nil, true and false,
  # the kinds of its nodes, of its tests and of its patterns, the operators,
  # the words of a segment of <<>>, and the names of what error reports need.
  # An atom of a script is not among them: the code has it as its name, a text.
  #
  # decode/1 refuses a binary that has any other atom. So a new kind of node,
  # of pattern or of operator is written here as well.
  @kinds [:lit, :atom, :regex, :var, :tuple, :list, :interp, :cons, :map, :update, :field] ++
           [:struct, :restruct, :match, :seq, :if, :case, :with, :fail, :no_cond_clause] ++
           [:bits, :range, :op1, :op2, :call, :apply, :command, :effect, :lib, :context, :fn]
  @pattern_kinds [:pany, :pvar, :psame, :ppin, :plit, :patom, :ptuple, :plist, :pmap] ++
                   [:pstruct, :pprefix, :pboth, :pbits, :pin, :slot, :when]
  @segment_words [:integer, :binary, :utf8, :big, :little, :dynamic]
  @report_names [:places, :owners, :labels, :spaces, :units, :slots]
  @names Map.new(
           [nil, true, false] ++
             @kinds ++
             @pattern_kinds ++
             @segment_words ++
             @report_names ++ @operators1 ++ @operators2 ++ @logic,
           &{Atom.to_string(&1), &1}
         )

  # A name has 255 characters at the most, of 4 bytes each. The name of a
  # function in a report has the name of its module in front, and a few words.
  @name 1020
  @label 2 * 1020 + 64

  @doc ~S"""
  Reads the term that a stored program holds, without making an atom.

  The term is read in this module because this module names every atom that
  the code of a program can hold. An Erlang VM that loads a module when it is
  first used knows those atoms once this function runs, and not before: read
  anywhere else, a stored program is refused by a VM that has not compiled or
  loaded a program yet.

  The VM is not asked whether a name is an atom. It would answer for any name
  that whoever wrote the binary chose, and the refusal, or the time that it
  takes, would tell which atoms the VM knows: the names of the modules of the
  host are among them. So the binary is gone through before the VM reads it.
  The name of an atom that no stored program holds is refused wherever it
  stands, with the same words whether the VM knows the name or not. What is
  not a number, a text, an atom, a tuple, a list or a map cannot be decoded: a
  process, a reference and a function have the name of a node or of a module
  in them.
  """
  @spec decode(binary) :: {:ok, term} | {:error, String.t()}
  def decode(<<131, 80, _rest::binary>>), do: {:error, "it is compressed"}

  def decode(<<131, term::binary>> = body) do
    with :ok <- names(term, 1), do: read(body)
  end

  def decode(body) when is_binary(body), do: {:error, "it cannot be decoded"}

  # What the VM makes of a binary whose atoms are those of a stored program.
  defp read(body) do
    case :erlang.binary_to_term(body, [:safe, :used]) do
      {term, used} when used == byte_size(body) -> {:ok, term}
      {_term, _used} -> {:error, "there are bytes after its end"}
    end
  rescue
    ArgumentError -> {:error, "it cannot be decoded"}
  end

  # Goes through the terms that a binary begins with, in the form in which the
  # VM writes a term, and gives :ok when they are made of what a stored program
  # is made of, with no atom but those of @names.
  #
  # `terms` is the number of terms that are still to come. A tuple, a list
  # and a map put their elements on it, so nothing is kept for how deep the
  # terms are inside each other. What comes after the last term is not looked
  # at: the VM does not read it. Every clause begins with the binary, so that
  # the VM goes through it in one piece and makes no binary for each step.
  defp names(<<_rest::binary>>, 0), do: :ok

  # A whole number: of one byte, of four bytes, and larger ones.
  defp names(<<97, _byte, rest::binary>>, terms), do: names(rest, terms - 1)
  defp names(<<98, _number::32, rest::binary>>, terms), do: names(rest, terms - 1)

  defp names(<<110, size, _sign, _digits::binary-size(size), rest::binary>>, terms),
    do: names(rest, terms - 1)

  defp names(<<111, size::32, _sign, _digits::binary-size(size), rest::binary>>, terms),
    do: names(rest, terms - 1)

  # A float.
  defp names(<<70, _float::64, rest::binary>>, terms), do: names(rest, terms - 1)

  # A binary, and a list of bytes, which is written like one.
  defp names(<<109, size::32, _bytes::binary-size(size), rest::binary>>, terms),
    do: names(rest, terms - 1)

  defp names(<<107, size::16, _bytes::binary-size(size), rest::binary>>, terms),
    do: names(rest, terms - 1)

  # A tuple, the empty list, a list with what follows its last element, and a
  # map with a key and a value for each entry.
  defp names(<<104, size, rest::binary>>, terms), do: names(rest, terms - 1 + size)
  defp names(<<105, size::32, rest::binary>>, terms), do: names(rest, terms - 1 + size)
  defp names(<<106, rest::binary>>, terms), do: names(rest, terms - 1)
  defp names(<<108, size::32, rest::binary>>, terms), do: names(rest, terms + size)
  defp names(<<116, size::32, rest::binary>>, terms), do: names(rest, terms - 1 + 2 * size)

  # An atom, with the length of its name in one byte or in two. Ampule writes
  # a name in UTF-8, and so does every VM that is asked for this form.
  defp names(<<119, size, name::binary-size(size), rest::binary>>, terms) do
    if is_map_key(@names, name),
      do: names(rest, terms - 1),
      else: {:error, "it has an atom that no program holds"}
  end

  defp names(<<118, size::16, name::binary-size(size), rest::binary>>, terms) do
    if is_map_key(@names, name),
      do: names(rest, terms - 1),
      else: {:error, "it has an atom that no program holds"}
  end

  defp names(_other, _terms), do: {:error, "it cannot be decoded"}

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
  def atoms({nodes, functions, {_nodes, _functions, _names, blocks, _handlers, _modules}}) do
    # The key of a block can be an atom.
    in_keys = for {_name, {:atom, key}, _index} <- blocks, do: key

    # What is found is put in front of one list and the list is turned around
    # at the end: a guard or a pattern can have very many parts, and joining
    # lists on the way back would copy them once for every part.
    in_nodes =
      nodes
      |> Tuple.to_list()
      |> Enum.reduce([], fn
        {:atom, name}, found ->
          [name | found]

        {:field, _node, name}, found ->
          [name | found]

        {:match, pattern, _node}, found ->
          pattern_atoms(pattern, found)

        {:case, _subject, clauses}, found ->
          Enum.reduce(clauses, found, &clause_atoms/2)

        {:with, steps, _body, clauses}, found ->
          Enum.reduce(Tuple.to_list(steps) ++ (clauses || []), found, &clause_atoms/2)

        _other, found ->
          found
      end)

    in_code =
      for {_arity, clauses} <- Tuple.to_list(functions), clause <- clauses, reduce: in_nodes do
        found -> clause_atoms(clause, found)
      end

    # Each name once, in the order in which the code has them. Sorted, the
    # doubles of a name stand behind it: see twice?/1 for why no map finds them.
    (Enum.reverse(in_code) ++ in_keys)
    |> Enum.with_index()
    |> Enum.sort()
    |> Enum.dedup_by(fn {name, _place} -> name end)
    |> List.keysort(1)
    |> Enum.map(fn {name, _place} -> name end)
  end

  defp clause_atoms({patterns, guard, _body}, found) when is_list(patterns),
    do: guard_atoms(guard, Enum.reduce(patterns, found, &pattern_atoms/2))

  defp clause_atoms({pattern, guard, _body}, found),
    do: guard_atoms(guard, pattern_atoms(pattern, found))

  defp guard_atoms({:atom, name}, found), do: [name | found]

  defp guard_atoms({kind, parts}, found) when kind in [:tuple, :list, :range],
    do: Enum.reduce(parts, found, &guard_atoms/2)

  defp guard_atoms({:op1, _operator, operand}, found), do: guard_atoms(operand, found)
  defp guard_atoms({:field, operand, name}, found), do: guard_atoms(operand, [name | found])

  defp guard_atoms({kind, left, right}, found) when kind in [:and, :or, :when],
    do: guard_atoms(right, guard_atoms(left, found))

  defp guard_atoms({:op2, _operator, left, right}, found),
    do: guard_atoms(right, guard_atoms(left, found))

  defp guard_atoms(_other, found), do: found

  defp pattern_atoms({:patom, name}, found), do: [name | found]

  defp pattern_atoms({:ptuple, _size, patterns}, found),
    do: Enum.reduce(patterns, found, &pattern_atoms/2)

  defp pattern_atoms({:plist, patterns, tail}, found) do
    found = Enum.reduce(patterns, found, &pattern_atoms/2)
    if tail, do: pattern_atoms(tail, found), else: found
  end

  defp pattern_atoms({:pmap, pairs}, found) do
    Enum.reduce(pairs, found, fn
      {{:atom, name}, pattern}, found -> pattern_atoms(pattern, [name | found])
      {_key, pattern}, found -> pattern_atoms(pattern, found)
    end)
  end

  defp pattern_atoms({:pprefix, _text, pattern}, found), do: pattern_atoms(pattern, found)

  defp pattern_atoms({:pboth, one, other}, found),
    do: pattern_atoms(other, pattern_atoms(one, found))

  defp pattern_atoms(_other, found), do: found

  @spec wrong(String.t()) :: no_return
  defp wrong(why), do: throw({:wrong, why})

  # ------------------------------------------------------------ the code

  defp code!({nodes, functions, library}, limits)
       when is_tuple(nodes) and is_tuple(functions) and tuple_size(functions) > 0 do
    library!(library, tuple_size(nodes), tuple_size(functions))
    arities = arities!(functions)
    {script_nodes, script_functions, _names, _blocks, _handlers, modules} = library

    v = %{
      nodes: tuple_size(nodes),
      arities: arities,
      whole: bsl(1, limits.integer_bits),
      bytes: limits.value_bytes,
      starts: %{0 => true},
      modules: modules,
      # where the code of the script ends
      script_nodes: script_nodes,
      script_functions: script_functions,
      # the nodes that what is being looked at can name: those before it
      below: tuple_size(nodes),
      # whether it is code of the script
      script?: true
    }

    :ok = functions!(functions, v)
    v = %{v | starts: starts!(library, functions, v)}
    modules!(v.modules, script_functions, v.starts)

    for {node, id} <- Enum.with_index(Tuple.to_list(nodes)) do
      node!(node, %{v | below: id, script?: id < script_nodes})
    end

    regexes!(Tuple.to_list(nodes))
    shape!(nodes, functions, v)
    sizes!(nodes, functions, v, limits)
    v
  end

  defp code!(_other, _limits), do: wrong("it is not code")

  defp arities!(functions) do
    functions
    |> Tuple.to_list()
    |> Enum.map(fn
      {arity, clauses} when is_integer(arity) and arity >= 0 and is_list(clauses) -> arity
      _other -> wrong("the table of functions has something that is not a function")
    end)
    |> List.to_tuple()
  end

  defp functions!(functions, v) do
    # The main flow is one clause without parameters.
    case elem(functions, 0) do
      {0, [{[], nil, _body}]} -> :ok
      _other -> wrong("the first function is not a main flow")
    end

    functions
    |> Tuple.to_list()
    |> Enum.with_index()
    |> Enum.each(fn {{arity, clauses}, index} ->
      below = if index < v.script_functions, do: v.script_nodes, else: v.nodes
      clauses!(clauses, arity, %{v | below: below})
    end)
  end

  # A function of the script is made of nodes of the script.
  defp clauses!([], _arity, _v), do: wrong("a function has no clause")

  defp clauses!(clauses, arity, %{below: below} = v) do
    outside? =
      &match?({_, _, body} when is_integer(body) and body >= below and body < v.nodes, &1)

    if Enum.any?(clauses, outside?),
      do: wrong("a function of the script is not made of the code of the script")

    Enum.each(clauses, &clause!(&1, arity, v))
  end

  # Every node stands in one place: it is a part of one node or the body of one
  # clause. And a call that takes the place of its caller is the last thing
  # that its function does. A run starts at the main flow, a block or a handler,
  # and the compiler lets no call take their place.
  defp shape!(nodes, functions, v) do
    bodies =
      for {{_arity, clauses}, index} <- Enum.with_index(Tuple.to_list(functions)),
          {_patterns, _guard, body} <- clauses,
          do: {index, body}

    named = Enum.flat_map(Tuple.to_list(nodes), &parts/1) ++ Enum.map(bodies, &elem(&1, 1))
    if length(Enum.uniq(named)) != length(named), do: wrong("a node stands in two places")

    last =
      lasts(for({index, body} <- bodies, not is_map_key(v.starts, index), do: body), nodes, %{})

    for {{kind, _called, _arguments, true}, id} <- Enum.with_index(Tuple.to_list(nodes)),
        kind in [:call, :apply],
        not is_map_key(last, id) do
      wrong("a call takes the place of its caller where the caller has more to do")
    end

    :ok
  end

  # No node and no function of the script is larger than the text of a script
  # can make it. The machine tries the clauses of a function, of a case and of
  # a with in one piece, between two steps at which a run can pause, and where
  # no value makes that more it costs a step for each of their parts at the
  # most. A script writes three parts in two bytes at the most, as <<a, b>>
  # does, and the function that the compiler makes for &name/255 has 513. The
  # code of the library is Ampule's own.
  defp sizes!(nodes, functions, v, limits) do
    most = 2 * limits.source_bytes + 1024

    script =
      Enum.take(Tuple.to_list(nodes), v.script_nodes) ++
        Enum.take(Tuple.to_list(functions), v.script_functions)

    if Enum.any?(script, &(weight(&1, 0) > most)),
      do: wrong("a node or a function is larger than a script can write it")
  end

  # The parts of a node or a function, after those that were counted: every
  # tuple in it, every element of a list, and one for every 64 bytes of a
  # text, which is what the machine takes for comparing it. The expressions of
  # a block are a tuple of numbers, and a part each.
  defp weight({:seq, ids}, parts) when is_tuple(ids), do: parts + 1 + tuple_size(ids)

  defp weight(term, parts) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.reduce(parts + 1, &weight/2)

  defp weight(list, parts) when is_list(list),
    do: Enum.reduce(list, parts, &weight(&1, &2 + 1))

  defp weight(text, parts) when is_binary(text), do: parts + bsr(byte_size(text), 6)
  defp weight(_leaf, parts), do: parts

  # The nodes that a node names. The code has passed node!/2.
  defp parts({kind, ids}) when kind in [:tuple, :list, :interp, :cons, :map, :update, :range],
    do: ids

  defp parts({:seq, ids}), do: Tuple.to_list(ids)
  defp parts({:field, id, _name}), do: [id]
  defp parts({:op1, _operator, id}), do: [id]
  defp parts({:match, _pattern, id}), do: [id]
  defp parts({kind, ids, _fields}) when kind in [:struct, :restruct, :bits], do: ids
  defp parts({kind, _name, ids}) when kind in [:command, :effect, :lib], do: ids
  defp parts({:if, condition, then, otherwise}), do: [condition, then, otherwise]
  defp parts({:case, subject, clauses}), do: [subject | bodies(clauses)]

  defp parts({:with, steps, body, clauses}),
    do: [body | bodies(Tuple.to_list(steps) ++ (clauses || []))]

  defp parts({:op2, _operator, left, right}), do: [left, right]
  defp parts({logic, left, right}) when logic in @logic, do: [left, right]
  defp parts({:call, _function, ids, _tail?}), do: ids
  defp parts({:apply, id, ids, _tail?}), do: [id | ids]
  defp parts(_leaf), do: []

  defp bodies(clauses), do: for({_pattern, _guard, body} <- clauses, do: body)

  # The nodes whose value is the value of their function, from the bodies of
  # its clauses on: the last of a block, the branches of if, case and with, and
  # the right side of and, or, && and ||.
  defp lasts([], _nodes, seen), do: seen

  defp lasts([id | rest], nodes, seen) do
    next =
      case elem(nodes, id) do
        {:seq, ids} -> [elem(ids, tuple_size(ids) - 1)]
        {:if, _condition, then, otherwise} -> [then, otherwise]
        {:case, _subject, clauses} -> bodies(clauses)
        {:with, _steps, body, clauses} -> [body | bodies(clauses || [])]
        {logic, _left, right} when logic in @logic -> [right]
        _other -> []
      end

    lasts(next ++ rest, nodes, Map.put(seen, id, true))
  end

  # The patterns of ~r: each is one that the matcher of Ampule can work with,
  # and together they are within what one program can have. The count stops at
  # the first pattern that is over, so no more is compiled than a program can
  # hold.
  #
  # A pattern that is written twice is counted once, as the program keeps it
  # once. Those are found by putting the patterns in order: whoever wrote the
  # stored program chose their texts, and can choose them so that a map takes
  # them all for the same until it has compared them one by one.
  defp regexes!(nodes) do
    most = Pattern.program_instructions()

    for({:regex, _source, _modifiers} = node <- nodes, do: node)
    |> Enum.sort()
    |> Enum.dedup()
    |> Enum.reduce(0, fn {:regex, source, modifiers}, total ->
      total = total + regex!(source, modifiers)
      if total > most, do: wrong("its patterns are too large together"), else: total
    end)
  end

  defp regex!(source, modifiers) when is_binary(source) and is_binary(modifiers) do
    case Pattern.compile(source, modifiers) do
      {:ok, pattern} -> tuple_size(pattern.code)
      {:error, _problem} -> wrong("it has a pattern that Ampule cannot work with")
    end
  end

  defp regex!(_source, _modifiers), do: wrong("a pattern is not a text with its modifiers")

  # Where the code of the script ends and the functions of the library that it
  # brings along begin, and the names of those functions.
  defp library!(
         {script_nodes, script_functions, names, blocks, handlers, modules},
         nodes,
         functions
       )
       when is_list(names) and is_list(blocks) and is_list(handlers) and is_list(modules) do
    if not (within?(script_nodes, 0, nodes) and within?(script_functions, 1, functions)),
      do: wrong("it does not say where the code of the script ends")

    if length(names) != functions - script_functions,
      do: wrong("the functions of the library do not have a name each")

    Enum.each(names, &library_name!/1)
  end

  defp library!(_other, _nodes, _functions),
    do: wrong("it does not say where the code of the script ends")

  defp within?(number, least, most),
    do: is_integer(number) and number >= least and number <= most

  # The blocks and the handlers of a script. Each is a function of the script
  # that a run can start at: one clause, which takes nothing, or for a handler
  # the value of its event in a variable. No block and no handler is there twice.
  #
  # Gives the functions that a run starts at, the main flow among them. No call
  # and no function value names one of them.
  defp starts!({_nodes, script_functions, _names, blocks, handlers, _modules}, functions, v) do
    Enum.each(blocks, fn
      {name, key, index} ->
        name!(name)
        key!(key, v)
        start!(index, script_functions, functions, false)

      _other ->
        wrong("a block is not a name, a key and a function")
    end)

    Enum.each(handlers, fn
      {event, index} ->
        name!(event)
        start!(index, script_functions, functions, true)

      _other ->
        wrong("a handler is not an event and a function")
    end)

    keys = for {name, key, _index} <- blocks, do: {name, key}
    events = for {event, _index} <- handlers, do: event

    indexes =
      for({_name, _key, index} <- blocks, do: index) ++ for {_e, index} <- handlers, do: index

    if twice?(keys), do: wrong("a block is there twice")
    if twice?(events), do: wrong("an event has two handlers")
    if indexes != Enum.uniq(indexes), do: wrong("two blocks or handlers are one function")
    Map.new([0 | indexes], &{&1, true})
  end

  # The functions of the script modules: for each module the first of its
  # functions and their number. They are functions of the script, the modules
  # follow each other, and no run starts at a function of a module.
  defp modules!(modules, script_functions, starts) do
    if length(modules) > Modules.most(), do: wrong("it has too many script modules")

    last =
      Enum.reduce(modules, 1, fn
        {first, count}, least
        when is_integer(first) and is_integer(count) and first >= least and count >= 0 and
               first + count <= script_functions ->
          first + count

        _other, _least ->
          wrong("the functions of a script module are not functions of the script")
      end)

    _ = last

    for {first, count} <- modules, index <- first..(first + count - 1)//1 do
      if is_map_key(starts, index), do: wrong("a block or a handler is in a script module")
    end

    :ok
  end

  # Whether a list has something twice. The list is sorted for that and not
  # put into a map: whoever wrote the binary chose what is in it, and names can
  # be made that a map cannot tell apart by their hash, so that it compares
  # each of them with all the others.
  defp twice?(list) do
    sorted = Enum.sort(list)
    sorted != Enum.dedup(sorted)
  end

  defp start!(index, script_functions, functions, value?) do
    if not (is_integer(index) and index >= 1 and index < script_functions),
      do: wrong("a block or a handler is not a function of the script")

    case elem(functions, index) do
      {0, [{[], nil, _body}]} -> :ok
      {1, [{[:pany], nil, _body}]} when value? -> :ok
      {1, [{[{:pvar, _slot}], nil, _body}]} when value? -> :ok
      _other -> wrong("a block or a handler is not a function that a run can start at")
    end
  end

  # The key of a block: none, a text, a whole number or an atom.
  defp key!(nil, _v), do: :ok
  defp key!({:atom, name}, _v), do: atom!(name)
  defp key!(key, v) when is_binary(key) or is_integer(key), do: literal!(key, v)
  defp key!(_other, _v), do: wrong("the key of a block is not a text, a whole number or an atom")

  defp library_name!(name) do
    if not (is_binary(name) and byte_size(name) <= 255 and String.valid?(name)),
      do: wrong("a function of the library has a name that is not one")
  end

  defp clause!({patterns, guard, body}, arity, v) when is_list(patterns) do
    if length(patterns) != arity, do: wrong("a clause has the wrong number of parameters")
    Enum.each(patterns, &pattern!(&1, v))
    guard!(guard, v)
    id!(body, v)
  end

  defp clause!(_other, _arity, _v), do: wrong("a function has something that is not a clause")

  # A node names nodes that come before it, as the compiler numbers them: a
  # node is never a part of itself.
  defp id!(id, v) when is_integer(id) and id >= 0 and id < v.below, do: :ok

  defp id!(id, v) when is_integer(id) and id >= 0 and id < v.nodes,
    do: wrong("a node names a node that does not come before it")

  defp id!(_other, _v), do: wrong("a node names a node that is not there")

  defp ids!(ids, v) when is_list(ids), do: Enum.each(ids, &id!(&1, v))
  defp ids!(_other, _v), do: wrong("the parts of a node are not a list of nodes")

  defp slot!(slot) when is_integer(slot) and slot >= 0 and slot < @most, do: :ok
  defp slot!(_other), do: wrong("a variable is not a number")

  defp name!(name) do
    if Symbol.name?(name), do: :ok, else: wrong("a name is not a name")
  end

  # The name of a struct is written like the name of a module: SIP.URI.
  defp struct_name!(name) do
    name!(name)

    if not Enum.all?(String.split(name, "."), &module_part?/1),
      do: wrong("the name of a struct is not one")
  end

  defp module_part?(<<first, rest::binary>>) when first in ?A..?Z do
    for <<char <- rest>>, reduce: true do
      plain? -> plain? and (char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char == ?_)
    end
  end

  defp module_part?(_other), do: false

  # nil, true and false are values that are written out, and the compiler never
  # gives them as the name of an atom. With one form for each, the code can be
  # stored again exactly as it was read.
  defp atom!(name) do
    name!(name)
    if name in ["nil", "true", "false"], do: wrong("nil, true or false is written as a name")
  end

  # A function that a call or a function value names. The main flow is not one,
  # and neither is a block or a handler: a run starts at those, and the calls
  # of a report end there.
  defp function!(index, arity, v)
       when is_integer(index) and index > 0 and index < tuple_size(v.arities) do
    if is_map_key(v.starts, index), do: wrong("a call names a block or a handler")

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
  # What a pattern of ~r is made of is looked at once for all of them: regexes!/1.
  defp node!({:regex, _source, _modifiers}, _v), do: :ok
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

  # %Name{field: value} and %Name{struct | field: value}: every field stands
  # once and has a value.
  defp node!({kind, ids, {name, fields}}, v) when kind in [:struct, :restruct] do
    ids!(ids, v)
    struct_name!(name)
    if not is_list(fields), do: wrong("the fields of a struct are not a list")
    Enum.each(fields, &atom!/1)
    if twice?(fields), do: wrong("a struct has a field twice")
    values = if kind == :struct, do: length(ids), else: length(ids) - 1
    if values != length(fields), do: wrong("a struct has a field without a value")
  end

  defp node!({:op1, {:is_struct, name}, id}, v) do
    struct_name!(name)
    id!(id, v)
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
    Enum.each(clauses, &branch!(&1, v))
  end

  # The steps of with are clauses whose body is the value that is matched.
  defp node!({:with, steps, body, clauses}, v)
       when is_tuple(steps) and tuple_size(steps) > 0 and
              (is_nil(clauses) or (is_list(clauses) and clauses != [])) do
    id!(body, v)
    Enum.each(Tuple.to_list(steps) ++ (clauses || []), &branch!(&1, v))
  end

  defp node!({:fail, :no_cond_clause}, _v), do: :ok

  # <<...>>: every segment has its value among the parts, and a size that is
  # not written out as well.
  defp node!({:bits, ids, segments}, v) when is_list(segments) and segments != [] do
    ids!(ids, v)
    needed = segments |> Enum.map(&segment!(&1, v)) |> Enum.sum()
    if needed != length(ids), do: wrong("the segments of <<>> do not fit its parts")
  end

  defp node!({:range, ids}, v) do
    ids!(ids, v)
    if length(ids) not in [2, 3], do: wrong("a range is not two or three whole numbers")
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

  # The code of a script names the functions that a script can call. The
  # others are for the code of the library, which hands them what they count on.
  defp node!({:lib, name, ids}, v) do
    ids!(ids, v)

    known? =
      if v.script?,
        do: Library.open?(name, length(ids)),
        else: is_binary(name) and Library.native(name, length(ids)) != nil

    if not known?, do: wrong("a call names a function of the library that is not there")
  end

  defp node!({:context, name}, _v), do: name!(name)

  # The variables that a function value keeps, each once.
  defp node!({:fn, function, arity, kept}, v) when is_list(kept) do
    function!(function, arity, v)
    Enum.each(kept, &slot!/1)
    if kept != Enum.uniq(kept), do: wrong("a function value keeps a variable twice")

    # A script calls a function of the library, and makes a value of its own.
    if v.script? and function >= v.script_functions,
      do: wrong("a function value of the script is a function of the library")
  end

  defp node!(_other, _v), do: wrong("it has something that is not a node")

  # Gives the number of parts that the segment takes.
  defp segment!({type, size, endian}, v)
       when type in [:integer, :binary, :utf8] and endian in [:big, :little] do
    cond do
      size == nil ->
        1

      type == :utf8 ->
        wrong("a segment of <<>> is not one")

      size == :dynamic ->
        2

      is_integer(size) and size >= 0 ->
        literal!(size, v)
        1

      true ->
        wrong("a segment of <<>> is not one")
    end
  end

  defp segment!(_other, _v), do: wrong("a segment of <<>> is not one")

  defp branch!({pattern, guard, body}, v) do
    pattern!(pattern, v)
    guard!(guard, v)
    id!(body, v)
  end

  defp branch!(_other, _v), do: wrong("it has something that is not a clause")

  # A guard is a tree of tests, and holds no node.
  defp guard!(nil, _v), do: :ok

  defp guard!({:when, one, other}, v) do
    guard!(one, v)
    guard!(other, v)
  end

  defp guard!(test, v), do: test!(test, v)

  defp test!({:lit, value}, v), do: literal!(value, v)
  defp test!({:atom, name}, _v), do: atom!(name)
  defp test!({:var, slot}, _v), do: slot!(slot)
  defp test!({:context, name}, _v), do: name!(name)

  defp test!({kind, parts}, v) when kind in [:tuple, :list] and is_list(parts),
    do: Enum.each(parts, &test!(&1, v))

  defp test!({:range, parts}, v) when is_list(parts) and length(parts) in [2, 3],
    do: Enum.each(parts, &test!(&1, v))

  defp test!({:op1, operator, operand}, v) when operator in @tests1, do: test!(operand, v)

  defp test!({:op1, {:is_struct, name}, operand}, v) do
    struct_name!(name)
    test!(operand, v)
  end

  defp test!({:field, operand, name}, v) do
    atom!(name)
    test!(operand, v)
  end

  defp test!({:op2, operator, left, right}, v) when operator in @tests2 do
    test!(left, v)
    test!(right, v)
  end

  defp test!({logic, left, right}, v) when logic in [:and, :or] do
    test!(left, v)
    test!(right, v)
  end

  defp test!(_other, _v), do: wrong("a guard has something that is not a test")

  defp pattern!(:pany, _v), do: :ok
  defp pattern!({kind, slot}, _v) when kind in [:pvar, :psame, :ppin], do: slot!(slot)
  defp pattern!({:plit, value}, v), do: literal!(value, v)
  defp pattern!({:patom, name}, _v), do: atom!(name)

  defp pattern!({:ptuple, size, patterns}, v) when is_list(patterns) and length(patterns) == size,
    do: Enum.each(patterns, &pattern!(&1, v))

  # [first | rest] has an element in front of its rest. The compiler makes no
  # pattern of a rest alone, and the machine would go through one without a
  # step, however many of them stand inside each other.
  defp pattern!({:plist, [], tail}, _v) when tail != nil,
    do: wrong("a pattern of a list has a rest and no element")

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

  defp pattern!({:pstruct, name, pairs}, v) when is_list(pairs) do
    struct_name!(name)

    Enum.each(pairs, fn
      {field, pattern} ->
        atom!(field)
        pattern!(pattern, v)

      _other ->
        wrong("a pattern of a struct has something that is not a field")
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

  defp pattern!({:pbits, segments}, v) when is_list(segments) do
    Enum.each(segments, fn
      {pattern, type, size, endian, signed?}
      when type in [:integer, :binary, :utf8] and endian in [:big, :little] and
             is_boolean(signed?) ->
        segment_pattern!(pattern, v)
        segment_size!(size, v)

      _other ->
        wrong("a segment of <<>> is not one")
    end)
  end

  defp pattern!(_other, _v), do: wrong("it has something that is not a pattern")

  # What a segment holds in a pattern: a variable, a pinned variable, or a
  # number or a text that is written out.
  defp segment_pattern!(:pany, _v), do: :ok

  defp segment_pattern!({kind, slot}, _v) when kind in [:pvar, :psame, :ppin], do: slot!(slot)

  defp segment_pattern!({:plit, value}, v) when is_integer(value) or is_binary(value),
    do: literal!(value, v)

  defp segment_pattern!(_other, _v), do: wrong("a segment of <<>> is not one")

  defp segment_size!(nil, _v), do: :ok
  defp segment_size!({:slot, slot}, _v), do: slot!(slot)
  defp segment_size!(size, v) when is_integer(size) and size >= 0, do: literal!(size, v)
  defp segment_size!(_other, _v), do: wrong("a segment of <<>> is not one")

  # ------------------------------------------------------------ for error reports

  # The place of every node and the function it is in, the name of every
  # function, the function whose variables it sees and the module that it is
  # written in, and the names of the variables.
  defp debug!(debug, v) do
    with %{places: _, owners: _, labels: _, spaces: _, units: _, slots: slots}
         when map_size(debug) == 6 <- debug,
         tuples = Enum.map([:places, :owners, :labels, :spaces, :units], &Map.fetch!(debug, &1)),
         true <- Enum.all?(tuples, &is_tuple/1) and is_map(slots) do
      [places, owners, labels, spaces, units] = tuples
      functions = tuple_size(v.arities)

      if Enum.map(tuples, &tuple_size/1) != [v.nodes, v.nodes, functions, functions, functions],
        do: wrong("what error reports need does not fit the code")

      Enum.each(Tuple.to_list(places), &place!/1)
      Enum.each(Tuple.to_list(owners) ++ Tuple.to_list(spaces), &function!(&1, functions))

      # A node of the script is in a function of the script, and a function
      # of the script sees the variables of one.
      mixed? =
        owners
        |> Tuple.to_list()
        |> Enum.take(v.script_nodes)
        |> Enum.any?(&(&1 >= v.script_functions)) or
          spaces
          |> Tuple.to_list()
          |> Enum.take(v.script_functions)
          |> Enum.any?(&(&1 >= v.script_functions))

      if mixed?, do: wrong("the code of the script is said to be in a function of the library")
      Enum.each(Tuple.to_list(labels), &shown!(&1, @label))
      Enum.each(slots, &named!(&1, functions))
      units!(units, v)
    else
      _other -> wrong("it has not what error reports need")
    end
  end

  # The module that every function is written in, by its number, with 0 for
  # the script itself. The functions that a module defines are written in it.
  defp units!(units, v) do
    count = length(v.modules)

    if not Enum.all?(Tuple.to_list(units), &(is_integer(&1) and &1 >= 0 and &1 <= count)),
      do: wrong("a function is in a script module that is not there")

    for {{first, size}, number} <- Enum.with_index(v.modules, 1),
        index <- first..(first + size - 1)//1 do
      if elem(units, index) != number,
        do: wrong("a function of a script module is not written in that module")
    end

    if Enum.any?(v.starts, fn {index, true} -> elem(units, index) != 0 end),
      do: wrong("a block or a handler is in a script module")
  end

  defp place!({line, column})
       when is_integer(line) and line > 0 and line < @most and is_integer(column) and column > 0 and
              column < @most,
       do: :ok

  defp place!(_other), do: wrong("a place is not a line and a column")

  defp function!(index, functions) when is_integer(index) and index >= 0 and index < functions,
    do: :ok

  defp function!(_other, _functions), do: wrong("a node is in a function that is not there")

  # The names of the variables that a function sees. A variable has one name:
  # the compiler gives every name that a script binds a variable of its own.
  defp named!({space, entries}, functions)
       when is_integer(space) and space >= 0 and space < functions and is_list(entries) do
    Enum.each(entries, &variable!/1)

    if twice?(for {slot, _name, _from, _to} <- entries, do: slot),
      do: wrong("a variable has two names")
  end

  defp named!(_other, _functions), do: wrong("the names of the variables are not by function")

  defp variable!({slot, name, from, to}) when is_integer(from) and is_integer(to) do
    slot!(slot)
    shown!(name, @name)
  end

  defp variable!(_other), do: wrong("a variable has no name")

  # A name that reports show: text of the length that the compiler gives a
  # name at the most, without a character that does something to a terminal
  # or to a log. Ampule.Report.control?/1 says which characters those are.
  defp shown!(text, most) do
    if is_binary(text) and byte_size(text) <= most and Report.plain?(text),
      do: :ok,
      else: wrong("a name is not text that a report can show")
  end
end
