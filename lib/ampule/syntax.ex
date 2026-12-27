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
  - `{:struct, position, names, pairs}` and
    `{:struct_update, position, names, struct, pairs}`: `%Name{field: value}` and
    `%Name{struct | field: value}`. The names are the parts of the name of the struct.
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
  - `{:if, position, condition, then, otherwise}` and
    `{:unless, position, condition, then, otherwise}`, with `nil` for a missing `else`
  - `{:case, position, subject, clauses}`, `{:cond, position, clauses}` and
    `{:fn, position, clauses}`. A clause is `{:clause, position, patterns, guard, body}`,
    with `nil` for no guard. A guard is a form, or `{:when, position, guard, guard}`
    for `when a when b`.
  - `{:with, position, steps, body, clauses}`. A step is a form, or
    `{:step, position, pattern, guard, form}` for `pattern <- form`. The clauses are
    those of `else`, or `nil`.
  - `{:def, position, :def | :defp, name, parameters, guard, body}`
  - `{:access, position, form, key}`: `value[key]`
  - `{:range, position, first, last, step}`: `first..last//step`. `first..last` is a
    `:binary` form.
  - `{:capture, position, what}`: `&`. What it captures is `{:local, name, arity}`,
    `{:remote, target, name, arity}` or `{:body, form}`, and `&1` inside it is
    `{:placeholder, position, number}`.
  - `{:bits, position, segments}`: `<<...>>`. A segment is
    `{:segment, position, form, modifiers}`, and a modifier is `{name, form}` or
    `{name, nil}`.
  - `{:regex, position, source, modifiers, origin}`: `~r/source/modifiers`. The origin
    says where the text of the pattern starts and which character ends it, or is `nil`
    when the places in the pattern cannot be told.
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
  Parses the text of a script, or of a script module.

  Gives the forms at the top level of the text, or the place, the message and
  the hint of what is wrong with it. It does not raise, whatever the text is.
  `what` is the word that the messages have for the text: "script" or "module".
  """
  @spec parse(binary, Limits.t(), String.t()) ::
          {:ok, [form]} | {:error, {position | nil, String.t(), String.t() | nil}}
  def parse(source, %Limits{} = limits, what \\ "script") when is_binary(source) do
    cond do
      byte_size(source) > limits.source_bytes ->
        {:error, {nil, "the #{what} is larger than #{limits.source_bytes} bytes", nil}}

      not String.valid?(source) ->
        {:error, {first_invalid(source), "the #{what} is not valid UTF-8 text", nil}}

      true ->
        with {:ok, quoted} <- quoted(source), do: {:ok, top(quoted)}
    end
  end

  # Elixir's parser takes memory that is many times the size of the text. Measured
  # with the limit below as the memory of a process, the worst text that parses
  # needed 896 bytes for each of its bytes, and the worst that does not, a row of
  # one operator such as "-" or "^", 1,920.
  #
  # The time of most texts is small: 394 ms was the most among the texts that
  # were tried for memory, at 262,144 bytes. The parser takes time with the
  # square of the size for names with dots between them, as in A.A.A: 1.4
  # seconds for 80,000 bytes and 5.3 for 160,000, and a text of the largest
  # size of that kind runs into the limit below after 10.2 seconds. So the
  # limit is what bounds the time of reading, and a text can be written that
  # takes all of it.
  @read_base_bytes 16 * 1024 * 1024
  @read_bytes_for_a_byte 1_536
  @read_base_ms 5_000
  @read_bytes_for_a_ms 50
  @read_grace_ms 5_000

  @doc ~S"""
  Parses like `parse/3`, in a process of its own.

  That process has a limit on its memory, which follows from the size of the
  text, and a limit on its time. A text that needs more than either is refused
  with a message, like a text with a mistake in it. So the process that compiles
  a script does not get the memory that parsing takes, and no text can make it
  take more than the limit says.

  The two limits can be given, as `bytes: n` and `ms: n`. That is for the tests,
  which could not reach them otherwise without a text of the largest size.
  """
  @spec read(binary, Limits.t(), String.t(), bytes: pos_integer, ms: non_neg_integer) ::
          {:ok, [form]} | {:error, {position | nil, String.t(), String.t() | nil}}
  def read(source, %Limits{} = limits, what \\ "script", room \\ [])
      when is_binary(source) and is_list(room) do
    if byte_size(source) > limits.source_bytes do
      parse(source, limits, what)
    else
      bytes = @read_base_bytes + @read_bytes_for_a_byte * byte_size(source)
      ms = @read_base_ms + div(byte_size(source), @read_bytes_for_a_ms)
      apart(source, limits, what, Keyword.get(room, :bytes, bytes), Keyword.get(room, :ms, ms))
    end
  end

  defp apart(source, limits, what, bytes, ms) do
    reply_to = Process.alias()
    asking = self()
    _watching = spawn(fn -> watched(asking, reply_to, source, limits, what, bytes, ms) end)

    result =
      receive do
        {^reply_to, result} -> result
      after
        ms + @read_grace_ms -> unreadable(what)
      end

    # After this, an answer that is still on its way is dropped by the VM. One
    # that arrived between the first answer and this line is taken out of the
    # mailbox: at the time limit the reader and its watcher can both have sent one.
    _ = Process.unalias(reply_to)

    receive do
      {^reply_to, _late} -> result
    after
      0 -> result
    end
  end

  # Starts the process that reads the text, and watches it. The reader answers
  # the process that asked by itself, so what it read is copied once. The
  # watcher ends the reader when the reading takes too long, and when the
  # process that asked is gone: a compile leaves nothing behind that works on,
  # whatever becomes of its caller. It holds the text by reference and nothing
  # of what is read.
  defp watched(asking, reply_to, source, limits, what, bytes, ms) do
    Process.flag(:trap_exit, true)
    asked = Process.monitor(asking)

    reader =
      :erlang.spawn_opt(fn -> send(reply_to, {reply_to, parsed(source, limits, what)}) end, [
        :link,
        max_heap_size: %{
          size: div(bytes, :erlang.system_info(:wordsize)),
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        }
      ])

    receive do
      {:EXIT, ^reader, :normal} ->
        :ok

      {:EXIT, ^reader, :killed} ->
        memory = "the #{what} needs more memory to be read than its size allows"
        send(reply_to, {reply_to, {:error, {nil, memory, nil}}})

      {:EXIT, ^reader, _reason} ->
        send(reply_to, {reply_to, unreadable(what)})

      {:DOWN, ^asked, :process, ^asking, _reason} ->
        Process.exit(reader, :kill)
    after
      ms ->
        Process.exit(reader, :kill)
        send(reply_to, {reply_to, {:error, {nil, "the #{what} takes too long to read", nil}}})
    end
  end

  # parse/3 does not raise. Should it ever, what it raised could hold a large
  # piece of the text, and must not become the reason that this process ends with.
  defp parsed(source, limits, what) do
    parse(source, limits, what)
  catch
    _kind, _reason -> unreadable(what)
  end

  defp unreadable(what), do: {:error, {nil, "the #{what} could not be read", nil}}

  # The place of the first byte that is not text.
  defp first_invalid(source) do
    good =
      case :unicode.characters_to_binary(source) do
        {_error_or_incomplete, good, _rest} when is_binary(good) -> good
        _other -> ""
      end

    case :binary.matches(good, "\n") do
      [] ->
        {1, points(good) + 1}

      newlines ->
        {last, 1} = List.last(newlines)
        rest = binary_part(good, last + 1, byte_size(good) - last - 1)
        {length(newlines) + 1, points(rest) + 1}
    end
  end

  # A column counts code points, as the columns do that Elixir's parser gives.
  defp points(text) do
    for <<byte <- text>>, byte < 0x80 or byte > 0xBF, reduce: 0 do
      count -> count + 1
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
      |> start(1_600)
      |> String.slice(0, 200)
    else
      ""
    end
  end

  # The first bytes of a text. Elixir finds the characters of a text with far
  # more memory than the text has bytes, and one character can be as long as a
  # script is, so no more goes to it than a message shows.
  defp start(text, bytes) when byte_size(text) <= bytes, do: text

  defp start(text, bytes) do
    case :unicode.characters_to_binary(binary_part(text, 0, bytes)) do
      {:incomplete, whole, _rest} -> whole
      _other -> binary_part(text, 0, bytes)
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

  # The letters behind a pattern.
  defp modifiers(letters),
    do: for(letter <- letters, is_integer(letter), into: "", do: <<letter>>)

  # Where the text of a pattern starts: behind ~r and the character that opens
  # it, or on the next line for one that is written between three quotes.
  defp origin(meta, inner, {line, column}) when is_list(inner) do
    case Keyword.get(meta, :delimiter) do
      <<quote, quote, quote>> ->
        {{line + 1, Keyword.get(inner, :indentation, 0) + 1}, nil}

      <<opens>> ->
        {{line, column + 3}, Map.get(%{?( => ?), ?[ => ?], ?{ => ?}, ?< => ?>}, opens, opens)}

      _other ->
        nil
    end
  end

  defp origin(_meta, _inner, _nowhere), do: nil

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
  defp form({{:"$a", word}, meta, args}, at) when word in ["if", "unless"] and is_list(args),
    do: if_form(word, args, position(meta, at))

  defp form({{:"$a", "cond"}, meta, args}, at) when is_list(args),
    do: cond_form(args, position(meta, at))

  defp form({{:"$a", "with"}, meta, args}, at) when is_list(args),
    do: with_form(args, position(meta, at))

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
  defp form({{:., meta, [Access, :get]}, _call_meta, [value, key]}, at) do
    at = position(meta, at)
    {:access, at, form(value, at), form(key, at)}
  end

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

  # first..last//step
  defp form({:..//, meta, [first, last, step]}, at) do
    at = position(meta, at)
    {:range, at, form(first, at), form(last, at), form(step, at)}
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
      {:bits, at, Enum.map(parts, &segment(&1, at))}
    end
  end

  # ~r/pattern/modifiers. Elixir hands the text over as it was written, with
  # only the backslash in front of the character that ends the pattern taken
  # out.
  defp form({:sigil_r, meta, [{:<<>>, inner, parts}, modifiers]}, at) when is_list(modifiers) do
    at = position(meta, at)

    case parts do
      [source] when is_binary(source) ->
        {:regex, at, source, modifiers(modifiers), origin(meta, inner, at)}

      _values_in_it ->
        {:invalid, at, "a pattern is written out: ~r cannot have \#{} in it"}
    end
  end

  defp form({sigil, meta, [{:<<>>, _, _}, _modifiers]}, at) when is_atom(sigil),
    do: {:other, position(meta, at), :sigil}

  # @name
  defp form({:@, meta, [{{:"$a", name}, _name_meta, nil}]}, at) when is_binary(name),
    do: {:context, position(meta, at), name}

  defp form({:@, meta, _}, at),
    do: {:invalid, position(meta, at), "@ reads a value of the context, as in @name"}

  defp form({:&, meta, [captured]}, at), do: capture(captured, position(meta, at))
  defp form({:&, meta, _}, at), do: {:other, position(meta, at), :capture}

  defp form({:<-, meta, _}, at) do
    {:invalid, position(meta, at),
     "<- stands in a clause of with, as in: with {:ok, value} <- lookup() do"}
  end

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

  # %Name{struct | field: value}
  defp form(
         {:%, meta, [{:__aliases__, _, _} = module, {:%{}, _, [{:|, _, [struct, pairs]}]}]},
         at
       )
       when is_list(pairs) do
    at = position(meta, at)

    if Enum.all?(pairs, &match?({_key, _value}, &1)),
      do: {:struct_update, at, module_names(module), form(struct, at), pairs(pairs, at)},
      else: {:invalid, at, "a struct is changed with %Name{struct | field: value}"}
  end

  # %Name{field: value}
  defp form({:%, meta, [{:__aliases__, _, _} = module, {:%{}, _, pairs}]}, at)
       when is_list(pairs) do
    at = position(meta, at)

    if Enum.all?(pairs, &match?({_key, _value}, &1)),
      do: {:struct, at, module_names(module), pairs(pairs, at)},
      else: {:invalid, at, "a struct is written as %Name{field: value}"}
  end

  defp form({:%, meta, _}, at) do
    {:invalid, position(meta, at), "a struct is written with its name, as in %Name{field: value}"}
  end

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

  # ------------------------------------------------------------ &
  #
  # &1 is a place for an argument. &name/2 is the function with that name, and
  # so is &(name / 2), which the parser hands over in the same shape. Anything
  # else is an expression with places for its arguments in it.

  defp capture({:"$lit", _meta, [number]}, at) when is_integer(number),
    do: {:placeholder, at, number}

  defp capture(number, at) when is_integer(number), do: {:placeholder, at, number}

  defp capture({:/, _meta, [{{:"$a", name}, _name_meta, context}, arity]} = captured, at)
       when is_binary(name) and (is_nil(context) or context == []) do
    case count(arity) do
      {:ok, arity} -> {:capture, at, {:local, name, arity}}
      :error -> {:capture, at, {:body, form(captured, at)}}
    end
  end

  defp capture(
         {:/, _meta, [{{:., _dot_meta, [target, {:"$a", name}]}, _call_meta, []}, arity]} =
           captured,
         at
       )
       when is_binary(name) do
    case count(arity) do
      {:ok, arity} -> {:capture, at, {:remote, target(target, at), name, arity}}
      :error -> {:capture, at, {:body, form(captured, at)}}
    end
  end

  defp capture(captured, at), do: {:capture, at, {:body, form(captured, at)}}

  defp count({:"$lit", _meta, [number]}), do: count(number)
  defp count(number) when is_integer(number) and number >= 0 and number <= 255, do: {:ok, number}
  defp count(_other), do: :error

  # ------------------------------------------------------------ <<...>>
  #
  # A segment is a value, or a value with what it is after "::". What it is can
  # be several words with - between them, each a name, a name with one argument,
  # or a number, which is a size.

  defp segment({:"::", meta, [value, written]}, at) do
    at = position(meta, at)

    case modifiers(written, at, []) do
      modifiers when is_list(modifiers) ->
        {:segment, first_position([value], at), form(value, at), Enum.reverse(modifiers)}

      :error ->
        {:invalid, at,
         "what stands after :: is written as words with - between them, as in integer-size(16)"}
    end
  end

  defp segment(value, at), do: {:segment, first_position([value], at), form(value, at), []}

  # The words after ::, the last one first, before those that were found. A
  # script can write very many of them, and joining lists on the way back would
  # copy them once for every word.
  defp modifiers({:-, _meta, [left, right]}, at, found) do
    case modifiers(left, at, found) do
      :error -> :error
      found -> modifiers(right, at, found)
    end
  end

  defp modifiers({:"$lit", meta, [size]}, at, found) when is_integer(size),
    do: [{"size", {:literal, position(meta, at), size}} | found]

  defp modifiers({{:"$a", name}, _meta, arguments}, _at, found)
       when is_binary(name) and (is_nil(arguments) or arguments == []),
       do: [{name, nil} | found]

  defp modifiers({{:"$a", name}, _meta, [argument]}, at, found) when is_binary(name),
    do: [{name, form(argument, at)} | found]

  defp modifiers(_other, _at, _found), do: :error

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
    do: {word, clauses(body)}

  defp block_entry(_other), do: nil

  # Clauses that are written after "do:" or "else:" stand in brackets, and the
  # parser hands them over as one value that is written out.
  defp clauses({:"$lit", _meta, [[{:->, _, _} | _] = clauses]}), do: clauses
  defp clauses(body), do: body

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
          {patterns, guard(guard, at)}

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

  # The guard of a clause. "when a when b" holds when one of the two does.
  defp guard({:when, meta, [one, other]}, at) do
    at = position(meta, at)
    {:when, at, guard(one, at), guard(other, at)}
  end

  defp guard(guard, at), do: form(guard, at)

  defp if_form(word, args, at) do
    kind = if word == "if", do: :if, else: :unless

    case split_blocks(args) do
      {[condition], blocks} when is_list(blocks) ->
        case blocks |> Enum.map(&elem(&1, 0)) |> Enum.sort() do
          ["do"] ->
            {kind, at, form(condition, at), block_form(blocks, "do", at), nil}

          ["do", "else"] ->
            {kind, at, form(condition, at), block_form(blocks, "do", at),
             block_form(blocks, "else", at)}

          _other ->
            {:invalid, at, "#{word} takes a do block and at most one else block"}
        end

      _other ->
        {:invalid, at, "#{word} needs a condition and a do block"}
    end
  end

  defp cond_form(args, at) do
    case split_blocks(args) do
      {[], [{"do", [{:->, _, _} | _] = clauses}]} ->
        {:cond, at, Enum.map(clauses, &clause(&1, at))}

      _other ->
        {:invalid, at, "cond needs a do block with clauses written as condition -> result"}
    end
  end

  # with pattern <- value, other <- value do ... else ... end
  defp with_form(args, at) do
    case split_blocks(args) do
      {steps, blocks} when is_list(blocks) ->
        case blocks |> Enum.map(&elem(&1, 0)) |> Enum.sort() do
          ["do"] ->
            {:with, at, Enum.map(steps, &step(&1, at)), block_form(blocks, "do", at), nil}

          ["do", "else"] ->
            with_else(steps, blocks, at)

          _other ->
            {:invalid, at, "with takes a do block and at most one else block"}
        end

      _other ->
        {:invalid, at, "with needs a do block"}
    end
  end

  defp with_else(steps, blocks, at) do
    case List.keyfind(blocks, "else", 0) do
      {"else", [{:->, _, _} | _] = clauses} ->
        {:with, at, Enum.map(steps, &step(&1, at)), block_form(blocks, "do", at),
         Enum.map(clauses, &clause(&1, at))}

      _other ->
        {:invalid, at, "the else of with has clauses written as pattern -> result"}
    end
  end

  defp step({:<-, meta, [left, value]}, at) do
    at = position(meta, at)

    case left do
      {:when, _, [pattern, guard]} ->
        {:step, at, form(pattern, at), guard(guard, at), form(value, at)}

      pattern ->
        {:step, at, form(pattern, at), nil, form(value, at)}
    end
  end

  defp step(other, at), do: form(other, at)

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
        {:def, at, kind, name, parameters, guard(guard, at), body}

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
