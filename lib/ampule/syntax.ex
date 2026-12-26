defmodule Ampule.Syntax do
  @moduledoc false
  # From the text of a script to a tree of Ampule's own.
  #
  # The text is parsed by Elixir's parser, which is told to hand every name in the
  # text over as a piece of text instead of making an atom of it. This is the only
  # module that knows the shape of what that parser returns. Everything after it
  # works on the forms described below, so a change of Elixir's syntax tree is a
  # change in this file.
  #
  # The parser is a border. It is the first thing that touches untrusted text, and
  # it can raise: for text that is not UTF-8, and while it puts some syntax errors
  # into words. So the text is checked first, the parser runs inside a rescue, and
  # a second pass gives the error and its place when the first one raised.

  alias Ampule.Limits

  @typedoc "A place in the text: line and column, both counted from 1."
  @type position :: {pos_integer, pos_integer}

  @typedoc ~S"""
  A piece of a script.

  - `{:literal, position, value}`: a number, a text, `true`, `false` or `nil`
  - `{:interpolation, position, parts}`: a text with `#{}` in it. A part is a piece
    of text or a form.
  - `{:atom, position, name}` and `{:dynamic_atom, position}` (`:"a#{b}"`)
  - `{:list, position, elements, tail}`: `[a, b]`, and `[a, b | tail]`. The tail is
    `nil` for a list that is written out.
  - `{:tuple, position, elements}`
  - `{:map, position, pairs}` and `{:map_update, position, map, pairs}`:
    `%{key => value}` and `%{map | key => value}`. A pair is `{key, value}`.
  - `{:pin, position, form}`: `^name`
  - `{:variable, position, name}`
  - `{:context, position, name}`: `@name`
  - `{:call, position, name, arguments, blocks}`: `f(x)`. The blocks are `nil`, or a
    list of `{"do", form}` and the like for a call that ends in `do ... end`.
  - `{:apply, position, function, arguments}`: `f.(x)`
  - `{:remote, position, target, name, arguments, brackets?}`: `a.b` and `A.b(x)`.
    The target is a form or `{:module, position, names}`.
  - `{:unary, position, operator, form}` and `{:binary, position, operator, left, right}`
  - `{:match, position, left, right}`: `left = right`
  - `{:block, position, forms}`
  - `{:if, position, condition, then, otherwise}`, with `nil` for a missing `else`
  - `{:case, position, subject, clauses}` and `{:fn, position, clauses}`. A clause
    is `{:clause, position, patterns, guard, body}`, with `nil` for no guard.
  - `{:def, position, :def | :defp, name, parameters, guard, body}`
  - `{:other, position, kind}`: something Elixir can parse that is no part of the
    language, with a word for what it is
  - `{:invalid, position, message}`: a construct of the language in a wrong shape
  """
  @type form :: tuple

  @unary [:-, :+, :not, :!]
  @binary [:+, :-, :*, :/, :==, :!=, :===, :!==, :<, :<=, :>, :>=] ++
            [:and, :or, :&&, :||, :<>, :++, :--, :in, :|>, :.., :=~]
  @block_words ["do", "else", "after", "rescue", "catch"]
  @block_atoms [:do, :else, :after, :rescue, :catch]

  @doc ~S"""
  Parses the text of a script.

  Gives the forms at the top level of the script, or the place, the message and
  the hint of what is wrong with the text. It does not raise, whatever the text is.
  """
  @spec parse(binary, Limits.t()) ::
          {:ok, [form]} | {:error, {position | nil, String.t(), String.t() | nil}}
  def parse(source, %Limits{} = limits) when is_binary(source) do
    cond do
      byte_size(source) > limits.source_bytes ->
        {:error, {nil, "the script is larger than #{limits.source_bytes} bytes", nil}}

      not String.valid?(source) ->
        {:error, {first_invalid(source), "the script is not valid UTF-8 text", nil}}

      true ->
        with {:ok, quoted} <- quoted(source), do: {:ok, top(quoted)}
    end
  end

  # The place of the first byte that is not text.
  defp first_invalid(source) do
    good =
      case :unicode.characters_to_binary(source) do
        {_error_or_incomplete, good, _rest} when is_binary(good) -> good
        _other -> ""
      end

    case :binary.matches(good, "\n") do
      [] ->
        {1, String.length(good) + 1}

      newlines ->
        {last, 1} = List.last(newlines)
        rest = binary_part(good, last + 1, byte_size(good) - last - 1)
        {length(newlines) + 1, String.length(rest) + 1}
    end
  end

  defp quoted(source) do
    with :raised <- elixir_parser(source, fn name, _meta -> {:ok, {:"$a", name}} end) do
      for_the_error(source)
    end
  end

  # The parser raised while it worded an error. In this second pass every name
  # becomes one and the same atom. That is of no use for compiling, and it is
  # enough to get the error and its place.
  defp for_the_error(source) do
    case elixir_parser(source, fn _name, _meta -> {:ok, :"$name"} end) do
      {:error, _reason} = error -> error
      _other -> {:error, {nil, "syntax error", nil}}
    end
  end

  defp elixir_parser(source, encoder) do
    options = [
      static_atoms_encoder: encoder,
      literal_encoder: &literal/2,
      token_metadata: true,
      columns: true,
      emit_warnings: false
    ]

    case Code.string_to_quoted(source, options) do
      {:ok, quoted} ->
        {:ok, quoted}

      {:error, {meta, info, token}} ->
        {message, hint} = words(info, token)
        {:error, {position(meta, nil), message, hint}}
    end
  rescue
    _exception -> :raised
  catch
    _kind, _reason -> :raised
  end

  # The parser gives no place for a value that is written out: a number, a text,
  # an atom, a list, a tuple of two. It hands each of them to this function with
  # its place, and what this function returns takes the place of the value in
  # the tree. So every such value is wrapped, to keep its place.
  #
  # One kind stays as it is, because the parser and this module look for it in
  # the tree: the words of a block that is written with do and end. A name that
  # is written as "name:" is wrapped like any other atom, so that a mistake in
  # it is shown where it stands.
  #
  # 'abc' is a list of numbers in Elixir, and comes as one. What tells it from a
  # list in brackets is the quote it was written with, so it is marked here.
  defp literal(list, meta) when is_list(list) and is_list(meta) do
    if List.keymember?(meta, :delimiter, 0),
      do: {:ok, {:"$charlist", meta, []}},
      else: {:ok, {:"$lit", meta, [list]}}
  end

  defp literal(word, _meta) when word in @block_atoms, do: {:ok, word}

  defp literal({:"$a", _name} = name, meta) when is_list(meta),
    do: {:ok, {:"$lit", meta, [name]}}

  defp literal(value, meta), do: {:ok, {:"$lit", meta, [value]}}

  # The message of the parser, and the hint when it has one.
  #
  # The parser words its messages for Elixir, with names as this module handed
  # them to it. They are put back into the words of a script here, and a message
  # that still shows the inner notation after that is replaced as a whole.
  defp words(info, token) do
    text =
      case info do
        {before, later} -> text(before) <> token(token) <> text(later)
        before -> text(before) <> token(token)
      end

    {message, hint} =
      case :binary.split(text, "\nhint: ") do
        [message, hint] -> {message, hint |> one_line() |> presentable(nil)}
        [message] -> {message, nil}
      end

    message =
      case one_line(message) do
        "syntax error before:" ->
          "syntax error: the text ends where more is expected"

        "atom length must be less than system limit" <> _ ->
          "a name is longer than 255 characters"

        trimmed ->
          trimmed |> first_sentence() |> presentable("syntax error")
      end

    {message, hint}
  end

  defp one_line(text) do
    if String.valid?(text) do
      text
      |> names()
      |> String.replace(["\r\n", "\n", "\r"], " ")
      |> String.trim()
      |> String.slice(0, 200)
    else
      ""
    end
  end

  defp presentable(text, otherwise) do
    if text == "" or String.contains?(text, ["$a", "$name", "<<\"", "{atom,"]),
      do: otherwise,
      else: text
  end

  # The parser shows some tokens in the notation of Erlang: a text as [<<"b">>],
  # a character as $a, an atom as a tuple.
  defp token("[<<" <> rest) do
    case :binary.split(rest, ">>]") do
      [inner, ""] -> inner
      _other -> "text"
    end
  end

  defp token("$" <> character), do: "?" <> character
  defp token("{sigil," <> _rest), do: "a sigil"

  defp token("{atom," <> rest) do
    case :binary.split(rest, "{'$a',<<\"") do
      [_start, name] -> ":" <> (name |> name_and_rest() |> String.trim_trailing("}"))
      [_no_name] -> "an atom"
    end
  end

  defp token(token) when is_binary(token), do: token

  # A name comes back from the parser as this module gave it: as {'$a',<<"x">>}
  # from the first pass, and as $name from the second.
  defp names(text) do
    text =
      case :binary.split(text, "{'$a',<<\"", [:global]) do
        [plain] -> plain
        [first | names] -> first <> Enum.map_join(names, &name_and_rest/1)
      end

    String.replace(text, ["alias $name", "'$name:'", "'$name'", "$name"], fn
      "alias $name" -> "the name of a module"
      "'$name:'" -> "a keyword"
      _name -> "a name"
    end)
  end

  defp name_and_rest(text) do
    Enum.find_value(["\"/utf8>>}", "\">>}"], text, fn ending ->
      case :binary.split(text, ending) do
        [name, rest] -> name <> rest
        [_no_ending] -> nil
      end
    end)
  end

  # Some messages of the parser go on with advice about Elixir. The first sentence
  # says what is wrong.
  defp first_sentence(text) when byte_size(text) <= 120, do: text

  defp first_sentence(text) do
    case :binary.split(text, ". ") do
      [first, _rest] when byte_size(first) >= 12 -> first
      _other -> text
    end
  end

  defp text(text) when is_binary(text), do: text

  defp position(meta, inherited) when is_list(meta) do
    case {meta[:line], meta[:column]} do
      {line, column} when is_integer(line) and is_integer(column) and line > 0 and column > 0 ->
        {line, column}

      _other ->
        inherited
    end
  end

  defp position(_meta, inherited), do: inherited

  # ------------------------------------------------------------ the top level

  defp top({:__block__, _meta, forms}) when is_list(forms), do: Enum.map(forms, &form(&1, {1, 1}))
  defp top(quoted), do: [form(quoted, {1, 1})]

  # ------------------------------------------------------------ forms
  #
  # The second argument is the place of whatever the piece is part of. A piece
  # that has no place of its own takes that one.

  # a value that is written out, with its place
  defp form({:"$lit", meta, [value]}, at), do: form(value, position(meta, at))

  defp form(value, at) when is_integer(value) or is_float(value) or is_binary(value),
    do: {:literal, at, value}

  defp form(value, at) when is_boolean(value) or is_nil(value), do: {:literal, at, value}

  # The parser has atoms of its own for the names of operators, as in :+, and
  # does not hand those over as text.
  defp form(value, at) when is_atom(value), do: {:atom, at, Atom.to_string(value)}

  defp form({:"$a", name}, at) when is_binary(name), do: {:atom, at, name}

  defp form({:"$charlist", meta, []}, at), do: {:other, position(meta, at), :charlist}

  # a variable
  defp form({{:"$a", name}, meta, nil}, at) when is_binary(name),
    do: {:variable, position(meta, at), name}

  # the constructs with a shape of their own
  defp form({{:"$a", "if"}, meta, args}, at) when is_list(args),
    do: if_form(args, position(meta, at))

  defp form({{:"$a", "case"}, meta, args}, at) when is_list(args),
    do: case_form(args, position(meta, at))

  defp form({{:"$a", kind}, meta, args}, at) when kind in ["def", "defp"] and is_list(args),
    do: def_form(kind, args, position(meta, at))

  # a sigil of more than one letter looks like a call
  defp form({{:"$a", "sigil_" <> _letters}, meta, [{:<<>>, _, _}, _modifiers]}, at),
    do: {:other, position(meta, at), :sigil}

  # f(x), f x, and f(x) do ... end
  defp form({{:"$a", name}, meta, args}, at) when is_binary(name) and is_list(args) do
    at = position(meta, at)
    {args, blocks} = split_blocks(args)

    blocks =
      if blocks, do: Enum.map(blocks, fn {word, body} -> {word, block_body(body, at)} end)

    {:call, at, name, forms(args, at), blocks}
  end

  # f.(x)
  defp form({{:., meta, [callee]}, _call_meta, args}, at) when is_list(args) do
    at = position(meta, at)
    {:apply, at, form(callee, at), forms(args, at)}
  end

  # x[key]
  defp form({{:., meta, [Access, :get]}, _call_meta, args}, at) when is_list(args),
    do: {:other, position(meta, at), :access}

  # :"a#{b}"
  defp form({{:., meta, [:erlang, :binary_to_atom]}, _call_meta, _args}, at),
    do: {:dynamic_atom, position(meta, at)}

  # 'a#{b}'
  defp form({{:., meta, [List, :to_charlist]}, _call_meta, _args}, at),
    do: {:other, position(meta, at), :charlist}

  # a.b, a.b(x), A.b(x) and :a.b(x)
  defp form({{:., meta, [target, {:"$a", name}]}, call_meta, args}, at)
       when is_binary(name) and is_list(args) do
    at = position(call_meta, position(meta, at))
    brackets? = is_list(call_meta) and call_meta[:no_parens] != true
    {:remote, at, target(target, at), name, forms(args, at), brackets?}
  end

  defp form({:__aliases__, meta, _segments} = module, at),
    do: {:other, position(meta, at), {:module, module_names(module)}}

  defp form({:=, meta, [left, right]}, at) do
    at = position(meta, at)
    {:match, at, form(left, at), form(right, at)}
  end

  defp form({operator, meta, [operand]}, at) when operator in @unary do
    at = position(meta, at)
    {:unary, at, operator, form(operand, at)}
  end

  defp form({operator, meta, [left, right]}, at) when operator in @binary do
    at = position(meta, at)
    {:binary, at, operator, form(left, at), form(right, at)}
  end

  defp form({:__block__, meta, forms}, at) when is_list(forms) do
    at = position(meta, at)
    {:block, at, forms(forms, at)}
  end

  defp form({:fn, meta, clauses}, at) when is_list(clauses) do
    at = position(meta, at)
    {:fn, at, Enum.map(clauses, &clause(&1, at))}
  end

  # "a #{b} c"
  defp form({:<<>>, meta, parts}, at) when is_list(parts) do
    at = position(meta, at)

    # A text with values in it has at least one part that is not text. Without one,
    # this is <<...>> as a script wrote it.
    if Enum.all?(parts, &text_part?/1) and not Enum.all?(parts, &is_binary/1) do
      {:interpolation, at, Enum.map(parts, &text_part(&1, at))}
    else
      {:other, at, :bits}
    end
  end

  defp form({sigil, meta, [{:<<>>, _, _}, _modifiers]}, at) when is_atom(sigil),
    do: {:other, position(meta, at), :sigil}

  # @name
  defp form({:@, meta, [{{:"$a", name}, _name_meta, nil}]}, at) when is_binary(name),
    do: {:context, position(meta, at), name}

  defp form({:@, meta, _}, at),
    do: {:invalid, position(meta, at), "@ reads a value of the context, as in @name"}

  defp form({:&, meta, _}, at), do: {:other, position(meta, at), :capture}

  defp form({:^, meta, [pinned]}, at) do
    at = position(meta, at)
    {:pin, at, form(pinned, at)}
  end

  defp form({:%{}, meta, [{:|, _, [map, pairs]}]}, at) when is_list(pairs) do
    at = position(meta, at)

    if Enum.all?(pairs, &match?({_key, _value}, &1)),
      do: {:map_update, at, form(map, at), pairs(pairs, at)},
      else: {:invalid, at, "a map is changed with %{map | key => value}"}
  end

  defp form({:%{}, meta, pairs}, at) when is_list(pairs) do
    at = position(meta, at)

    if Enum.all?(pairs, &match?({_key, _value}, &1)),
      do: {:map, at, pairs(pairs, at)},
      else: {:invalid, at, "a map is written as %{key => value}"}
  end

  defp form({:%, meta, _}, at), do: {:other, position(meta, at), :struct}

  defp form({:{}, meta, elements}, at) when is_list(elements) do
    at = position(meta, at)
    {:tuple, at, forms(elements, at)}
  end

  # | anywhere else than before the last part of a list or the changes of a map
  defp form({:|, meta, _}, at) do
    {:invalid, position(meta, at),
     "| stands before the rest of a list, as in [first | rest], " <>
       "or before the changes of a map, as in %{map | key => value}"}
  end

  defp form({:when, meta, _}, at), do: {:other, position(meta, at), :guard}
  defp form({:->, meta, _}, at), do: {:other, position(meta, at), :arrow}
  defp form({first, second}, at), do: {:tuple, at, [form(first, at), form(second, at)]}
  defp form(list, at) when is_list(list), do: list_form(Enum.reverse(list), at)

  # anything else that Elixir can parse
  defp form({_name, meta, _args}, at), do: {:other, position(meta, at), :unknown}
  defp form(_other, at), do: {:other, at, :unknown}

  defp forms(list, at), do: Enum.map(list, &form(&1, at))

  defp pairs(pairs, at),
    do: Enum.map(pairs, fn {key, value} -> {form(key, at), form(value, at)} end)

  # A list, given from its last element on. [a, b | tail] has the tail inside its
  # last element.
  defp list_form([{:|, meta, [last, tail]} | before], at) do
    at = position(meta, at)
    {:list, at, forms(Enum.reverse(before, [last]), at), form(tail, at)}
  end

  defp list_form(reversed, at), do: {:list, at, forms(Enum.reverse(reversed), at), nil}

  defp target({:__aliases__, meta, _segments} = module, at),
    do: {:module, position(meta, at), module_names(module)}

  defp target(other, at), do: form(other, at)

  defp module_names({:__aliases__, _meta, segments}) do
    Enum.map(segments, fn
      {:"$a", name} when is_binary(name) -> name
      _other -> "?"
    end)
  end

  defp text_part?(part) when is_binary(part), do: true

  defp text_part?(
         {:"::", _, [{{:., _, [Kernel, :to_string]}, _, [_expression]}, {:binary, _, nil}]}
       ),
       do: true

  defp text_part?(_other), do: false

  defp text_part(part, _at) when is_binary(part), do: part

  defp text_part({:"::", meta, [{{:., _, [Kernel, :to_string]}, _, [expression]}, _binary]}, at),
    do: form(expression, position(meta, at))

  # ------------------------------------------------------------ do ... end
  #
  # A call that ends in "do ... end" has a keyword list as its last argument. The
  # keys are atoms when the block is written with do and end, and names when it is
  # written as ", do: ...".

  defp split_blocks(args) do
    case List.last(args) do
      [_ | _] = last ->
        blocks = Enum.map(last, &block_entry/1)

        if Enum.all?(blocks) and List.keymember?(blocks, "do", 0),
          do: {Enum.drop(args, -1), blocks},
          else: {args, nil}

      _other ->
        {args, nil}
    end
  end

  defp block_entry({word, body}) when word in @block_atoms, do: {Atom.to_string(word), body}

  defp block_entry({{:"$lit", _meta, [{:"$a", word}]}, body}) when word in @block_words,
    do: {word, body}

  defp block_entry(_other), do: nil

  # What stands between do and end: an expression, or clauses with ->.
  defp block_body([{:->, _, _} | _] = clauses, at),
    do: {:clauses, Enum.map(clauses, &clause(&1, at))}

  defp block_body(body, at), do: form(body, at)

  defp clause({:->, meta, [left, body]}, at) when is_list(left) do
    at = position(meta, at)

    {patterns, guard} =
      case left do
        [{:when, _, parts}] when is_list(parts) and parts != [] ->
          {patterns, [guard]} = Enum.split(parts, -1)
          {patterns, form(guard, at)}

        patterns ->
          {patterns, nil}
      end

    {:clause, first_position(patterns, at), forms(patterns, at), guard, form(body, at)}
  end

  defp clause(_other, at),
    do: {:clause, at, [], nil, {:invalid, at, "a clause is written as pattern -> result"}}

  # A clause starts where its first pattern starts, when that has a place.
  defp first_position([{_name, meta, _args} | _], at), do: position(meta, at)
  defp first_position(_patterns, at), do: at

  defp if_form(args, at) do
    case split_blocks(args) do
      {[condition], blocks} when is_list(blocks) ->
        case blocks |> Enum.map(&elem(&1, 0)) |> Enum.sort() do
          ["do"] ->
            {:if, at, form(condition, at), block_form(blocks, "do", at), nil}

          ["do", "else"] ->
            {:if, at, form(condition, at), block_form(blocks, "do", at),
             block_form(blocks, "else", at)}

          _other ->
            {:invalid, at, "if takes a do block and at most one else block"}
        end

      _other ->
        {:invalid, at, "if needs a condition and a do block"}
    end
  end

  defp block_form(blocks, word, at) do
    case List.keyfind(blocks, word, 0) do
      {^word, [{:->, _, _} | _]} -> {:invalid, at, "-> cannot be used in this block"}
      {^word, body} -> form(body, at)
    end
  end

  defp case_form(args, at) do
    case split_blocks(args) do
      {[subject], [{"do", [{:->, _, _} | _] = clauses}]} ->
        {:case, at, form(subject, at), Enum.map(clauses, &clause(&1, at))}

      {[_subject], [{"do", _body}]} ->
        {:invalid, at, "case needs clauses written as pattern -> result"}

      _other ->
        {:invalid, at, "case needs a value and a do block with clauses"}
    end
  end

  defp def_form(kind, args, at) do
    kind = if kind == "def", do: :def, else: :defp

    case split_blocks(args) do
      {[head], [{"do", [{:->, _, _} | _]}]} when is_tuple(head) ->
        {:invalid, at, "-> cannot be used in the body of a function"}

      {[head], [{"do", body}]} ->
        def_head(kind, head, body, at)

      {[_head], blocks} when is_list(blocks) ->
        {:invalid, at, "#{kind} takes a do block and nothing else"}

      _other ->
        {:invalid, at, "#{kind} needs a name and a do block"}
    end
  end

  defp def_head(kind, {:when, _, [head, guard]}, body, at) do
    case def_head(kind, head, body, at) do
      {:def, at, kind, name, parameters, nil, body} ->
        {:def, at, kind, name, parameters, form(guard, at), body}

      invalid ->
        invalid
    end
  end

  defp def_head(kind, {{:"$a", name}, _meta, parameters}, body, at)
       when is_binary(name) and (is_list(parameters) or is_nil(parameters)) do
    {:def, at, kind, name, forms(parameters || [], at), nil, form(body, at)}
  end

  defp def_head(kind, _head, _body, at),
    do: {:invalid, at, "#{kind} needs the name of the function and its parameters"}
end
