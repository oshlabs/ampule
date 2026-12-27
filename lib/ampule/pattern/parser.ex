defmodule Ampule.Pattern.Parser do
  @moduledoc false
  # Reads the text of a pattern into a tree.
  #
  # What is read is the part of the syntax of PCRE, the engine of the BEAM,
  # that a matcher which never goes back can do, with the meaning that it has
  # there. Whatever is outside of that part is refused with a message: a
  # pattern never means something else here than it does in Elixir.
  #
  # Without the modifier u a pattern is read byte by byte, as PCRE reads it:
  # a character outside of ASCII is then several bytes, each one by itself.
  #
  # ## The tree
  #
  #     :empty
  #     {:char, c}                      a byte, or a character with u
  #     {:set, mask, wide}              a set of characters
  #     :any, :all                      . without and with the modifier s
  #     {:assert, kind}                 ^ $ \A \z \Z \b \B
  #     {:group, index, tree}           a group that keeps what it matched
  #     {:cat, trees}, {:alt, trees}
  #     {:repeat, min, max, greedy?, tree}
  #
  # ## Sets
  #
  # The mask of a set has a bit for each byte, or with u for each character of
  # ASCII. For the characters beyond ASCII a set with u has its ranges, or, when
  # it takes what Unicode knows (which characters are letters, which are the
  # same letter in another case), a question for the engine of the BEAM: a
  # pattern that Ampule writes from the numbers of the characters, never the
  # text of the script, and that is asked about one character.

  import Bitwise

  @typedoc "What the modifiers of a pattern switch on."
  @type flags :: %{
          caseless: boolean,
          multiline: boolean,
          dotall: boolean,
          extended: boolean,
          utf: boolean
        }

  # With the modifier s, Elixir asks the engine for more than a dot that takes
  # a newline: a line then ends at a carriage return, at a line feed, or at the
  # two together. So the places ^, $ and \Z of such a pattern look for those.

  @type wide ::
          nil
          | {:ranges, boolean, [{non_neg_integer, non_neg_integer}], pos_integer}
          | {:ask, binary, boolean, pos_integer}

  @type tree ::
          :empty
          | :any
          | :all
          | {:char, non_neg_integer}
          | {:set, non_neg_integer, wide}
          | {:assert, atom}
          | {:group, pos_integer, tree}
          | {:cat, [tree]}
          | {:alt, [tree]}
          | {:repeat, non_neg_integer, non_neg_integer | :inf, boolean, tree}

  # The most that a count can be, as in a{1000}.
  @count 1_000

  @digits Enum.reduce(?0..?9, 0, &bor(bsl(1, &1), &2))
  @upper Enum.reduce(?A..?Z, 0, &bor(bsl(1, &1), &2))
  @lower Enum.reduce(?a..?z, 0, &bor(bsl(1, &1), &2))
  @word @digits |> bor(@upper) |> bor(@lower) |> bor(bsl(1, ?_))
  @space Enum.reduce([?\s, ?\t, ?\n, ?\v, ?\f, ?\r], 0, &bor(bsl(1, &1), &2))

  # The two characters beyond ASCII that are a letter of ASCII in another
  # case: the Kelvin sign is a k, and the long s is an s.
  @kelvin 0x212A
  @long_s 0x017F

  @doc false
  # The mask of the characters of ASCII that are part of a word.
  @spec word_mask() :: non_neg_integer
  def word_mask, do: @word

  @doc false
  @spec parse(binary, flags) ::
          {:ok, tree, non_neg_integer, [{String.t(), pos_integer}], boolean}
          | {:error, {non_neg_integer | nil, String.t(), String.t() | nil}}
  def parse(source, flags) when is_binary(source) do
    st = %{flags: flags, size: byte_size(source), groups: 0, names: [], breaks: false}

    case alternation(source, st) do
      # The last part says whether the pattern names a carriage return or a
      # line feed, which the search of the matcher needs to know.
      {tree, <<>>, st} -> {:ok, tree, st.groups, :lists.reverse(st.names), st.breaks}
      {_tree, rest, st} -> fail(rest, st, "there is a ) without its (")
    end
  catch
    {:pattern, offset, message, hint} -> {:error, {offset, message, hint}}
  end

  @spec fail(binary, map, String.t()) :: no_return
  defp fail(rest, st, message), do: fail(rest, st, message, nil)

  @spec fail(binary, map, String.t(), String.t() | nil) :: no_return
  defp fail(rest, st, message, hint),
    do: throw({:pattern, st.size - byte_size(rest), message, hint})

  # ------------------------------------------------------------ the shape

  defp alternation(rest, st) do
    {tree, rest, st} = sequence(rest, st, [])

    case rest do
      <<?|, rest::binary>> ->
        case alternation(rest, st) do
          {{:alt, trees}, rest, st} -> {{:alt, [tree | trees]}, rest, st}
          {other, rest, st} -> {{:alt, [tree, other]}, rest, st}
        end

      _end_or_bracket ->
        {tree, rest, st}
    end
  end

  defp sequence(rest, st, trees) do
    case skipped(rest, st) do
      <<>> = rest -> {cat(trees), rest, st}
      <<?|, _::binary>> = rest -> {cat(trees), rest, st}
      <<?), _::binary>> = rest -> {cat(trees), rest, st}
      rest -> repeated(rest, st, trees)
    end
  end

  defp cat([]), do: :empty
  defp cat([tree]), do: tree
  defp cat(trees), do: {:cat, :lists.reverse(trees)}

  # With the modifier x, the blanks of a pattern and what follows a # on its
  # line are not part of it.
  # With u, the blanks are those of Unicode for a pattern as well.
  defp skipped(rest, %{flags: %{extended: true, utf: utf?, dotall: any?}} = st) do
    case rest do
      <<c, rest::binary>> when c in [?\s, ?\t, ?\n, ?\v, ?\f, ?\r] ->
        skipped(rest, st)

      <<c::utf8, rest::binary>> when utf? and c in [0x85, 0x200E, 0x200F, 0x2028, 0x2029] ->
        skipped(rest, st)

      # Without u a pattern is made of bytes, and the engine of the BEAM takes
      # the byte 0x85 for a blank. It is the second byte of Å, of х and of
      # other letters, and what is left of such a letter is no text.
      <<0x85, _::binary>> when not utf? ->
        fail(
          rest,
          st,
          "with the modifier x and without u, a part of this character counts as a blank",
          "with the modifier u as well, a pattern is made of characters"
        )

      <<?#, rest::binary>> ->
        rest |> comment(any?) |> skipped(st)

      rest ->
        rest
    end
  end

  defp skipped(rest, _st), do: rest

  defp comment(<<?\n, rest::binary>>, _any?), do: rest
  defp comment(<<?\r, rest::binary>>, true), do: rest
  defp comment(<<_, rest::binary>>, any?), do: comment(rest, any?)
  defp comment(<<>>, _any?), do: <<>>

  # One piece of a pattern with the count behind it.
  defp repeated(rest, st, trees) do
    {tree, behind, st} = piece(rest, st)

    case count(skipped(behind, st), st) do
      nil ->
        sequence(behind, st, [tree | trees])

      {min, max, at, behind} ->
        {greedy?, behind} = greedy(behind, st)
        repeatable!(tree, min, max, at, rest, st)
        second!(skipped(behind, st), st)
        sequence(behind, st, [{:repeat, min, max, greedy?, tree} | trees])
    end
  end

  # The count behind a piece: nil, or the fewest and the most times, the text
  # at the count and the text behind it.
  defp count(<<?*, rest::binary>> = at, _st), do: {0, :inf, at, rest}
  defp count(<<?+, rest::binary>> = at, _st), do: {1, :inf, at, rest}
  defp count(<<??, rest::binary>> = at, _st), do: {0, 1, at, rest}

  defp count(<<?{, rest::binary>> = at, st) do
    with {min, <<next, rest::binary>>} when next in [?,, ?}] <- number(rest, st),
         {max, rest} <- most(next, min, rest, st) do
      if max != :inf and max < min,
        do: fail(at, st, "the numbers of the count {#{min},#{max}} are out of order")

      {min, max, at, rest}
    else
      _other ->
        fail(
          at,
          st,
          "a count is written as {3}, {3,} or {3,5}",
          "the character is written as \\{"
        )
    end
  end

  defp count(_rest, _st), do: nil

  defp most(?}, min, rest, _st), do: {min, rest}
  defp most(?,, _min, <<?}, rest::binary>>, _st), do: {:inf, rest}

  defp most(?,, _min, rest, st) do
    case number(rest, st) do
      {max, <<?}, rest::binary>>} -> {max, rest}
      _other -> nil
    end
  end

  # A number of up to four digits. A count is 1000 at the most.
  defp number(rest, st), do: number(rest, st, rest, nil, 0)

  defp number(<<d, rest::binary>>, st, at, number, digits) when d in ?0..?9 and digits < 4,
    do: number(rest, st, at, (number || 0) * 10 + d - ?0, digits + 1)

  defp number(<<d, _::binary>>, st, at, _number, _digits) when d in ?0..?9, do: too_often(at, st)
  defp number(_rest, _st, _at, nil, _digits), do: nil
  defp number(_rest, st, at, number, _digits) when number > @count, do: too_often(at, st)
  defp number(rest, _st, _at, number, _digits), do: {number, rest}

  @spec too_often(binary, map) :: no_return
  defp too_often(at, st), do: fail(at, st, "a count is #{@count} at the most")

  defp greedy(<<??, rest::binary>>, _st), do: {false, rest}

  defp greedy(<<?+, _::binary>> = at, st) do
    fail(
      at,
      st,
      "a count that keeps what it has taken, as in a++, is not supported",
      "a pattern of a script never goes back, so there is nothing to keep it from"
    )
  end

  defp greedy(rest, _st), do: {true, rest}

  defp repeatable!({:assert, _kind}, _min, _max, at, _rest, st),
    do: fail(at, st, "a place such as ^, $ or \\b cannot have a count")

  defp repeatable!(tree, _min, max, _at, rest, st) do
    if max == :inf and nullable?(tree) do
      fail(
        rest,
        st,
        "a count around something that can match nothing is not supported, as in (a*)*",
        "what is counted has to take a character at least, as in (a+)*"
      )
    end
  end

  defp second!(<<c, _::binary>> = at, st) when c in [?*, ?+, ??] do
    fail(at, st, "a count cannot have a count", "a group can, as in (?:a{2})+")
  end

  defp second!(<<?{, d, _::binary>> = at, st) when d in ?0..?9 do
    fail(at, st, "a count cannot have a count", "a group can, as in (?:a{2}){3}")
  end

  defp second!(_rest, _st), do: :ok

  # Whether a tree can match without taking a character.
  defp nullable?(:empty), do: true
  defp nullable?({:assert, _kind}), do: true
  defp nullable?({:cat, trees}), do: Enum.all?(trees, &nullable?/1)
  defp nullable?({:alt, trees}), do: Enum.any?(trees, &nullable?/1)
  defp nullable?({:group, _index, tree}), do: nullable?(tree)
  defp nullable?({:repeat, min, _max, _greedy?, tree}), do: min == 0 or nullable?(tree)
  defp nullable?(_one), do: false

  # ------------------------------------------------------------ pieces

  defp piece(<<?(, rest::binary>> = at, st), do: group(rest, at, st)
  defp piece(<<?[, rest::binary>> = at, st), do: set(rest, at, st)
  defp piece(<<?\\, rest::binary>> = at, st), do: escape(rest, at, st)
  defp piece(<<?., rest::binary>>, st), do: {if(st.flags.dotall, do: :all, else: :any), rest, st}

  defp piece(<<?^, rest::binary>>, st), do: {{:assert, place(?^, st.flags)}, rest, st}
  defp piece(<<?$, rest::binary>>, st), do: {{:assert, place(?$, st.flags)}, rest, st}

  defp piece(<<c, _::binary>> = at, st) when c in [?*, ?+, ??],
    do: fail(at, st, "there is nothing in front of #{<<c>>} for it to count")

  defp piece(<<?{, _::binary>> = at, st) do
    fail(at, st, "there is nothing in front of { for it to count", "the character is \\{")
  end

  defp piece(rest, st) do
    {c, rest} = character(rest, st)
    {literal(c, st), rest, noted(st, c)}
  end

  # The place that ^, $ or \Z stands for, by the modifiers m and s.
  defp place(?^, %{multiline: false}), do: :bos
  defp place(?^, %{dotall: false}), do: :bol
  defp place(?^, _flags), do: :bol_any
  defp place(?$, %{multiline: true, dotall: false}), do: :eol
  defp place(?$, %{multiline: true}), do: :eol_any
  defp place(_end, %{dotall: false}), do: :eosz
  defp place(_end, _flags), do: :eosz_any

  # Notes a carriage return or a line feed that the pattern names.
  defp noted(st, c) when c == ?\r or c == ?\n, do: %{st | breaks: true}
  defp noted(st, _c), do: st

  # The next byte, or with u the next character.
  defp character(<<c::utf8, rest::binary>>, %{flags: %{utf: true}}), do: {c, rest}
  defp character(<<c, rest::binary>>, _st), do: {c, rest}

  # A character as a piece: itself, or with the modifier i a set of the forms
  # that it has.
  defp literal(c, %{flags: %{caseless: false}}), do: {:char, c}
  defp literal(c, st), do: one_of([{c, c}], [], false, st)

  # ------------------------------------------------------------ groups

  defp group(<<??, ?:, rest::binary>>, at, st), do: grouped(rest, at, nil, st)

  defp group(<<??, ?<, c, _::binary>> = rest, at, st) when c not in [?=, ?!] do
    <<_::binary-size(2), rest::binary>> = rest
    named(rest, ?>, at, st)
  end

  defp group(<<??, ?P, ?<, rest::binary>>, at, st), do: named(rest, ?>, at, st)
  defp group(<<??, ?', rest::binary>>, at, st), do: named(rest, ?', at, st)

  defp group(<<??, c, _::binary>>, at, st) when c in [?=, ?!],
    do: fail(at, st, "looking ahead is not supported", lookaround())

  defp group(<<??, ?<, _::binary>>, at, st),
    do: fail(at, st, "looking behind is not supported", lookaround())

  defp group(<<??, _::binary>>, at, st) do
    fail(
      at,
      st,
      "this kind of group is not supported",
      "there are (...), (?:...) and (?<name>...), and the modifiers stand behind the pattern, as in ~r/a/i"
    )
  end

  defp group(<<?*, _::binary>>, at, st), do: fail(at, st, "this kind of group is not supported")

  defp group(rest, at, st) do
    index = st.groups + 1
    grouped(rest, at, index, %{st | groups: index})
  end

  defp lookaround,
    do: "a pattern of a script goes through the text once, and never looks at a place twice"

  defp named(rest, closing, at, st) do
    {name, rest} = name(rest, closing, <<>>, at, st)

    cond do
      name == "" or byte_size(name) > 32 ->
        fail(at, st, "the name of a group is 1 to 32 letters, digits and underscores")

      List.keymember?(st.names, name, 0) ->
        fail(at, st, "two groups have the name #{name}")

      true ->
        index = st.groups + 1
        grouped(rest, at, index, %{st | groups: index, names: [{name, index} | st.names]})
    end
  end

  defp name(<<closing, rest::binary>>, closing, name, _at, _st), do: {name, rest}

  defp name(<<c, rest::binary>>, closing, <<>>, at, st)
       when c in ?a..?z or c in ?A..?Z or c == ?_,
       do: name(rest, closing, <<c>>, at, st)

  defp name(<<c, rest::binary>>, closing, name, at, st)
       when name != <<>> and (c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_),
       do: name(rest, closing, <<name::binary, c>>, at, st)

  defp name(_rest, _closing, _name, at, st) do
    fail(
      at,
      st,
      "the name of a group is made of letters, digits and underscores, and starts with no digit"
    )
  end

  defp grouped(rest, at, index, st) do
    case alternation(rest, st) do
      {tree, <<?), rest::binary>>, st} when is_nil(index) -> {tree, rest, st}
      {tree, <<?), rest::binary>>, st} -> {{:group, index, tree}, rest, st}
      {_tree, _end, st} -> fail(at, st, "this ( has no )")
    end
  end

  # ------------------------------------------------------------ escapes

  defp escape(<<c, rest::binary>>, _at, st) when c in [?d, ?D, ?w, ?W, ?s, ?S],
    do: {one_of([], [c], false, st), rest, st}

  defp escape(<<?b, rest::binary>>, _at, st), do: {{:assert, :wordb}, rest, st}
  defp escape(<<?B, rest::binary>>, _at, st), do: {{:assert, :nwordb}, rest, st}
  defp escape(<<?A, rest::binary>>, _at, st), do: {{:assert, :bos}, rest, st}
  defp escape(<<?z, rest::binary>>, _at, st), do: {{:assert, :eos}, rest, st}
  defp escape(<<?Z, rest::binary>>, _at, st), do: {{:assert, place(?Z, st.flags)}, rest, st}

  defp escape(<<d, _::binary>>, at, st) when d in ?1..?9 do
    fail(
      at,
      st,
      "asking for what a group matched, as in \\1, is not supported",
      "a pattern of a script never goes back, so it cannot ask for the same text again"
    )
  end

  defp escape(<<c, _::binary>>, at, st) when c in [?g, ?k] do
    fail(
      at,
      st,
      "asking for what a group matched, as in \\#{<<c>>}, is not supported",
      "a pattern of a script never goes back, so it cannot ask for the same text again"
    )
  end

  defp escape(<<?C, _::binary>>, at, st) do
    fail(at, st, "\\C is not supported", "it takes one byte, which can be half of a character")
  end

  defp escape(rest, at, st) do
    {c, rest} = escaped(rest, at, st)
    {literal(c, st), rest, noted(st, c)}
  end

  # The character that an escape stands for, outside of a set and inside of one.
  defp escaped(<<?n, rest::binary>>, _at, _st), do: {?\n, rest}
  defp escaped(<<?r, rest::binary>>, _at, _st), do: {?\r, rest}
  defp escaped(<<?t, rest::binary>>, _at, _st), do: {?\t, rest}
  defp escaped(<<?f, rest::binary>>, _at, _st), do: {?\f, rest}
  defp escaped(<<?e, rest::binary>>, _at, _st), do: {?\e, rest}
  defp escaped(<<?a, rest::binary>>, _at, _st), do: {?\a, rest}

  defp escaped(<<?x, ?{, rest::binary>>, at, st) do
    case hex(rest, 0, 0) do
      {c, digits, <<?}, rest::binary>>} when digits > 0 -> {code!(c, at, st), rest}
      _other -> fail(at, st, "a character by its number is written as \\x41 or \\x{20AC}")
    end
  end

  defp escaped(<<?x, a, b, rest::binary>>, at, st) do
    case hex(<<a, b>>, 0, 0) do
      {c, 2, <<>>} -> {c, rest}
      _other -> fail(at, st, "a character by its number is written as \\x41 or \\x{20AC}")
    end
  end

  defp escaped(<<?x, _::binary>>, at, st),
    do: fail(at, st, "a character by its number is written as \\x41 or \\x{20AC}")

  defp escaped(<<c, _::binary>>, at, st)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 do
    fail(at, st, "\\#{<<c>>} is not supported in a pattern of a script")
  end

  defp escaped(<<>>, at, st), do: fail(at, st, "there is nothing behind this \\")
  defp escaped(rest, _at, st), do: character(rest, st)

  defp hex(<<d, rest::binary>>, c, digits) when d in ?0..?9 and digits < 6,
    do: hex(rest, c * 16 + d - ?0, digits + 1)

  defp hex(<<d, rest::binary>>, c, digits) when d in ?a..?f and digits < 6,
    do: hex(rest, c * 16 + d - ?a + 10, digits + 1)

  defp hex(<<d, rest::binary>>, c, digits) when d in ?A..?F and digits < 6,
    do: hex(rest, c * 16 + d - ?A + 10, digits + 1)

  defp hex(rest, c, digits), do: {c, digits, rest}

  defp code!(c, at, %{flags: %{utf: false}} = st) when c > 0xFF do
    fail(
      at,
      st,
      "a pattern without the modifier u works on bytes, and \\x{...} is a byte, up to \\x{FF}",
      "with the modifier u a pattern works on characters, as in ~r/\\x{20AC}/u"
    )
  end

  defp code!(c, at, st) when c > 0x10FFFF or c in 0xD800..0xDFFF,
    do: fail(at, st, "there is no character with this number")

  defp code!(c, _at, _st), do: c

  # ------------------------------------------------------------ sets

  defp set(<<?^, rest::binary>>, at, st), do: set_items(rest, at, st, true)

  # [:alpha:], [.a.] and [=a=] are how a named set is written inside a set.
  # The engine of the BEAM refuses one that stands by itself.
  defp set(<<c, rest::binary>> = all, at, st) when c in [?:, ?., ?=] do
    if named?(rest, c) do
      fail(
        at,
        st,
        "a named set such as [:alpha:] is not supported",
        "the characters are written out, as in [A-Za-z]"
      )
    end

    set_items(all, at, st, false)
  end

  defp set(rest, at, st), do: set_items(rest, at, st, false)

  # Whether what stands behind [: goes on to :], as the engine looks for it:
  # up to the first ] that has no backslash.
  defp named?(<<?\\, c, rest::binary>>, mark) when c in [?], ?\\], do: named?(rest, mark)
  defp named?(<<?[, c, _::binary>>, mark) when c == mark, do: false
  defp named?(<<?], _::binary>>, _mark), do: false
  defp named?(<<c, ?], _::binary>>, mark) when c == mark, do: true
  defp named?(<<_, rest::binary>>, mark), do: named?(rest, mark)
  defp named?(<<>>, _mark), do: false

  # A ] that stands first is a character of the set, and can be the start of
  # a range, as in []-a].
  defp set_items(<<?], rest::binary>> = from, at, st, negated?),
    do: ranged(?], rest, from, at, st, {[], []}, negated?)

  defp set_items(rest, at, st, negated?), do: items(rest, at, st, [], [], negated?)

  defp items(<<?], rest::binary>>, _at, st, ranges, classes, negated?) do
    st = if breaks?(ranges, classes, negated?), do: %{st | breaks: true}, else: st
    {one_of(ranges, classes, negated?, st), rest, st}
  end

  defp items(<<>>, at, st, _ranges, _classes, _negated?), do: fail(at, st, "this [ has no ]")

  defp items(<<?[, c, _::binary>> = rest, _at, st, _ranges, _classes, _negated?)
       when c in [?:, ?., ?=] do
    fail(
      rest,
      st,
      "a named set such as [:alpha:] is not supported",
      "the characters are written out, as in [A-Za-z]"
    )
  end

  defp items(<<?\\, c, rest::binary>>, at, st, ranges, classes, negated?)
       when c in [?d, ?D, ?w, ?W, ?s, ?S] do
    case rest do
      <<?-, next, _::binary>> when next != ?] ->
        fail(rest, st, "a range cannot start at \\#{<<c>>}")

      _other ->
        items(rest, at, st, ranges, [c | classes], negated?)
    end
  end

  defp items(rest, at, st, ranges, classes, negated?) do
    {low, behind} = member(rest, st)
    ranged(low, behind, rest, at, st, {ranges, classes}, negated?)
  end

  # A character of a set that was read from "from", and the range that it
  # starts when a - and another character follow.
  defp ranged(low, behind, from, at, st, {ranges, classes}, negated?) do
    case behind do
      <<?-, next, _::binary>> when next != ?] ->
        <<?-, behind::binary>> = behind
        {high, behind} = member(behind, st)

        if high < low,
          do: fail(from, st, "the two ends of a range are out of order, as in [z-a]")

        items(behind, at, st, [{low, high} | ranges], classes, negated?)

      _other ->
        items(behind, at, st, [{low, low} | ranges], classes, negated?)
    end
  end

  # Whether a set counts as naming a carriage return or a line feed, for the
  # search of a pattern with the modifier s. This is what the engine of the
  # BEAM was seen to do, set by set: a set of one character is that character,
  # and a set that leaves one character out names nothing. Any other set
  # names one when it is written in it, or when the set takes one of the two
  # and not the other.
  defp breaks?([{c, c}], [], negated?), do: not negated? and (c == ?\r or c == ?\n)

  defp breaks?(ranges, classes, _negated?) do
    written? = Enum.any?(ranges, fn {low, high} -> low in ~c"\r\n" or high in ~c"\r\n" end)
    blank? = Enum.any?(classes, &(&1 in ~c"sDW"))

    within? = fn c ->
      blank? or Enum.any?(ranges, fn {low, high} -> c >= low and c <= high end)
    end

    written? or within?.(?\r) != within?.(?\n)
  end

  # One character of a set.
  defp member(<<?\\, c, _::binary>> = at, st) when c in [?d, ?D, ?w, ?W, ?s, ?S],
    do: fail(at, st, "a range cannot end at \\#{<<c>>}")

  defp member(<<?\\, ?b, rest::binary>>, _st), do: {?\b, rest}
  defp member(<<?\\, rest::binary>> = at, st), do: escaped(rest, at, st)
  defp member(rest, st), do: character(rest, st)

  # ------------------------------------------------------------ what a set takes

  # A set from its ranges and from the letters of its classes, as in \d.
  defp one_of(ranges, classes, negated?, %{flags: %{utf: false, caseless: caseless?}}) do
    mask =
      ranges
      |> Enum.reduce(0, fn {low, high}, mask -> bor(mask, bits(low, high)) end)
      |> cased(caseless?)
      |> with_classes(classes, 255)

    {:set, if(negated?, do: bxor(mask, bits(0, 255)), else: mask), nil}
  end

  defp one_of(ranges, classes, negated?, %{flags: %{utf: true, caseless: caseless?}}) do
    # A letter that is written twice says nothing new, and the engine would
    # read it again every time it is asked.
    classes = Enum.uniq(classes)

    mask =
      ranges
      |> Enum.reduce(0, fn {low, high}, mask -> bor(mask, bits(low, min(high, 127))) end)
      |> cased(caseless?)
      |> beyond(ranges, caseless?)
      |> with_classes(classes, 127)

    wide = for {low, high} <- ranges, high > 127, do: {max(low, 128), high}

    cond do
      # What is a letter, a digit or a blank beyond ASCII, and what is the same
      # letter in another case, is for the engine of the BEAM to say.
      classes != [] or (caseless? and (wide != [] or other_forms?(mask))) ->
        {:set, if(negated?, do: bxor(mask, bits(0, 127)), else: mask),
         {:ask, question(ranges, classes, negated?), caseless?,
          ask_price(ranges, caseless?) + 24 * max(length(classes) - 1, 0)}}

      negated? ->
        {:set, bxor(mask, bits(0, 127)), {:ranges, true, wide, price(wide)}}

      true ->
        {:set, mask, {:ranges, false, wide, price(wide)}}
    end
  end

  # What it costs the matcher to look for a character in ranges: they are a
  # list that it goes through.
  defp price(ranges), do: 1 + bsr(length(ranges), 3)

  # What a question to the engine of the BEAM costs the matcher, in
  # instructions: it takes about as long as that many. The engine reads the
  # question every time it is asked, which takes it 1 to 2 µs, a little more
  # for every range, and 0.8 µs more for every letter such as \w after the
  # first. With the modifier i it also looks for the other form
  # of every letter in each range: up to 15 µs for a range that spans all of
  # Unicode, and less for a shorter one by what it spans.
  defp ask_price(ranges, false), do: 32 + length(ranges)

  defp ask_price(ranges, true) do
    Enum.reduce(ranges, 32, fn {low, high}, price -> price + min(1 + bsr(high - low, 4), 300) end)
  end

  # The bits from low to high.
  defp bits(low, high) when low > high, do: 0
  defp bits(low, high), do: bsl(bsl(1, high - low + 1) - 1, low)

  # With the modifier i a letter of ASCII stands for both of its forms.
  defp cased(mask, false), do: mask

  defp cased(mask, true) do
    upper = band(mask, @upper)
    lower = band(mask, @lower)
    mask |> bor(bsl(upper, 32)) |> bor(bsr(lower, 32))
  end

  # With the modifiers i and u, a set with the Kelvin sign takes a k, and one
  # with the long s takes an s.
  defp beyond(mask, _ranges, false), do: mask

  defp beyond(mask, ranges, true) do
    Enum.reduce([{@kelvin, ?k}, {@long_s, ?s}], mask, fn {far, letter}, mask ->
      if reached?(ranges, far),
        do: mask |> bor(bsl(1, letter)) |> bor(bsl(1, letter - 32)),
        else: mask
    end)
  end

  defp reached?(ranges, far), do: Enum.any?(ranges, fn {low, high} -> far in low..high end)

  # Whether a set of ASCII has a letter with a form beyond ASCII: k or s.
  defp other_forms?(mask), do: band(mask, bor(bsl(1, ?k), bsl(1, ?s))) != 0

  defp with_classes(mask, classes, top) do
    Enum.reduce(classes, mask, fn class, mask ->
      case class do
        ?d -> bor(mask, @digits)
        ?w -> bor(mask, @word)
        ?s -> bor(mask, @space)
        ?D -> bor(mask, bxor(@digits, bits(0, top)))
        ?W -> bor(mask, bxor(@word, bits(0, top)))
        ?S -> bor(mask, bxor(@space, bits(0, top)))
      end
    end)
  end

  # The pattern that the engine of the BEAM is asked about one character. It is
  # made of numbers and of the letters d, w and s, so nothing of the text of a
  # script is in it.
  defp question(ranges, classes, negated?) do
    ranges =
      for {low, high} <- :lists.reverse(ranges), into: <<>> do
        if low == high,
          do: "\\x{#{Integer.to_string(low, 16)}}",
          else: "\\x{#{Integer.to_string(low, 16)}}-\\x{#{Integer.to_string(high, 16)}}"
      end

    classes = for class <- :lists.reverse(classes), into: <<>>, do: <<?\\, class>>
    "^[" <> if(negated?, do: "^", else: "") <> ranges <> classes <> "]$"
  end
end
