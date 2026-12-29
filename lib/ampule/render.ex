defmodule Ampule.Render do
  @moduledoc false
  # Text for a value of a script, for a person to read.
  #
  # The text is never much longer than the budget, and making it never costs
  # more than about that many steps, whatever the value is: what is looked at
  # without being shown is a number of parts at each level, and there are 16
  # levels at the most. Reports use nothing
  # else to show a value: Elixir's inspect is bounded by default as well, but one
  # option makes it walk through everything, and a report must not depend on
  # nobody ever passing that option.
  #
  # A value is shown the way a script writes it. Both forms of an atom look the
  # same, because a script cannot tell them apart. A struct of the host is shown
  # with the fields that its dialect lets a script read, and with none of its
  # fields when the text is made without what the dialect shares.

  import Ampule.Walk, only: [is_exposed: 1, is_plain_map: 1]

  alias Ampule.Exposed
  alias Ampule.Function
  alias Ampule.Pattern
  alias Ampule.Run.Details.Mark
  alias Ampule.Symbol
  alias Ampule.Walk

  # How deep the parts of a value are shown: "..." stands for what is deeper.
  # Every level has work that makes no text, such as putting the keys of a
  # small map in order, so the levels have a number.
  @deep 16

  @doc ~S"""
  The value as text of about `budget` characters at most. `shared` is what the
  dialect shares with its scripts, as `Ampule.Dialect.shared/1` gives it.
  """
  @spec text(term, pos_integer, Exposed.shared()) :: String.t()
  def text(value, budget \\ 80, shared \\ %{})
      when is_integer(budget) and budget > 0 and is_map(shared),
      do: elem(measured(value, budget, shared), 0)

  @doc ~S"""
  The same, with the room that the value took: the characters of the text, and
  what a look into a large map takes (see below). It is `budget` for a text that
  was cut, and more than that when the cut is in a whole number of more than
  1,024 bits: finding the first digits of one takes room as well (see below). A
  caller that charges for the text charges by this.
  """
  @spec measured(term, pos_integer, Exposed.shared()) :: {String.t(), non_neg_integer}
  def measured(value, budget, shared)
      when is_integer(budget) and budget > 0 and is_map(shared) do
    {iodata, left} = render(value, budget, {shared, @deep})
    {IO.iodata_to_binary(iodata), if(left < 0, do: budget - 1 - left, else: budget - left)}
  end

  @doc ~S"""
  A value out of the details of a run as text of about `budget` characters at
  most. A struct is shown with every field that it has, because a field that a
  script cannot read has a mark in the place of its value, and a mark is shown
  as its text.
  """
  @spec shown(term, pos_integer) :: String.t()
  def shown(value, budget) when is_integer(budget) and budget > 0 do
    {iodata, _left} = render(value, budget, {:every_field, @deep})
    IO.iodata_to_binary(iodata)
  end

  # The second part of what comes back is the room that is left. -1 says that
  # the text was cut, and a number below it that the cut took that much room
  # besides. The third argument is what the dialect shares, and how many
  # levels of parts can still be shown.
  defp render(value, left, _shared) when is_integer(value), do: numbers([value], left)

  defp render(value, left, _shared) when is_float(value), do: cut(float(value), left)

  defp render(value, left, _shared) when is_boolean(value) or is_nil(value),
    do: cut(Atom.to_string(value), left)

  defp render(value, left, _shared) when is_atom(value),
    do: cut(atom(Atom.to_string(value)), left)

  defp render(%Symbol{name: name}, left, _shared) when is_binary(name),
    do: cut(atom(name), left)

  defp render(value, left, _shared) when is_binary(value) do
    shown = min(byte_size(value), max(left - 2, 1))
    start = binary_part(value, 0, shown)

    if shown < byte_size(value) do
      {[inspect(whole_characters(start, start, 3)), "... (#{byte_size(value)} bytes)"], -1}
    else
      text = inspect(start)
      {text, max(left - byte_size(text), 0)}
    end
  end

  defp render([], left, _shared), do: cut("[]", left)
  defp render({}, left, _shared), do: cut("{}", left)

  defp render(value, left, _shared) when is_plain_map(value) and map_size(value) == 0,
    do: cut("%{}", left)

  defp render(value, left, {shared, deep}) when is_list(value) and deep > 0 do
    within = {shared, deep - 1}

    if keywords?(value, left),
      do: sequence("[", value, "]", left, &pair(&1, &2, within)),
      else: sequence("[", value, "]", left, &render(&1, &2, within))
  end

  defp render(value, left, {shared, deep}) when is_tuple(value) and deep > 0 do
    # No more elements are taken out than there is room to show: each of them
    # takes three characters at the least.
    shown = min(tuple_size(value), div(left, 3) + 1)
    elements = for index <- 1..shown//1, do: :erlang.element(index, value)
    more = if shown < tuple_size(value), do: [:more], else: []
    sequence("{", elements ++ more, "}", left, &render(&1, &2, {shared, deep - 1}))
  end

  # A small map is shown in the order of its keys.
  defp render(value, left, {shared, deep})
       when is_plain_map(value) and deep > 0 and map_size(value) <= 32 do
    pairs = value |> :maps.to_list() |> in_order()
    sequence("%{", pairs, "}", left, &entry(&1, &2, {shared, deep - 1}))
  end

  # A large one is not put in order for that: only its first entries are
  # shown, as the map hands them out.
  #
  # The BEAM hands out the keys that hash the same all at once, so the first
  # look into a large map can be work for every one of its entries: 1.6 ms for
  # 65,536 of them. That work takes room as if it were text, a character for
  # every four entries, and a map that there is no room to look into is shown
  # as %{...}. So what showing a value costs is bounded by the room, however
  # many large maps the value holds.
  defp render(value, left, {shared, deep}) when is_plain_map(value) and deep > 0 do
    room = left - div(map_size(value), 4)

    if room < 6 do
      {"%{...}", -1}
    else
      {pairs, more} = first_entries(:maps.next(:maps.iterator(value)), room, [])
      sequence("%{", pairs ++ more, "}", room, &entry(&1, &2, {shared, deep - 1}))
    end
  end

  # A function value in the details of a run says where it was written, and what
  # it holds: #Function<fn/1 at bill.amp:2:7 with rate = 21>.
  # Where there is no room for what it holds, it is shown without, and cut
  # like any text. The name of a variable is cut as well.
  defp render(%Mark{text: text, variables: [_ | _] = variables}, left, {shared, deep})
       when deep > 0 and byte_size(text) + 6 < left do
    open = binary_part(text, 0, byte_size(text) - 1) <> " with "

    sequence(open, variables, ">", left, fn %{name: name, value: value}, left ->
      case cut(name, left - 3) do
        {name, left} when left >= 0 -> after_key([name, " = "], value, left, {shared, deep - 1})
        short -> short
      end
    end)
  end

  defp render(%Mark{text: text}, left, _shared), do: cut(text, left)

  # A struct in the details of a run, with all of its fields.
  defp render(value, left, {:every_field, deep}) when is_exposed(value) and deep > 0 do
    pairs = value |> :maps.to_list() |> List.keydelete(:__struct__, 0) |> in_order()
    name = inspect(:erlang.map_get(:__struct__, value))
    sequence("%" <> name <> "{", pairs, "}", left, &entry(&1, &2, {:every_field, deep - 1}))
  end

  # A struct of the host, with the fields that a script can read.
  defp render(value, left, {shared, deep}) when is_exposed(value) and deep > 0 do
    module = :erlang.map_get(:__struct__, value)
    name = if is_atom(module), do: inspect(module), else: "?"

    case Exposed.entry(shared, value) do
      %{readable: readable} ->
        pairs =
          for key <- readable, is_map_key(value, key), do: {key, :erlang.map_get(key, value)}

        sequence("%" <> name <> "{", pairs, "}", left, &entry(&1, &2, {shared, deep - 1}))

      # Without what its dialect says about it, a struct shows its name.
      nil ->
        case name do
          <<first, _rest::binary>> when first in ?A..?Z -> cut("%" <> name <> "{...}", left)
          _other -> cut("#Value", left)
        end
    end
  end

  defp render(%Function{arity: arity}, left, _shared) when is_integer(arity),
    do: cut("#Function<fn/#{arity}>", left)

  # As a script writes it.
  defp render(%Pattern{} = pattern, left, _shared), do: cut(Pattern.written(pattern), left)

  # As Elixir shows it: an empty range that counts up says so with its step.
  defp render(%Range{first: first, last: last, step: 1}, left, _shared)
       when is_integer(first) and is_integer(last) and first <= last,
       do: numbers([first, "..", last], left)

  defp render(%Range{first: first, last: last, step: step}, left, _shared)
       when is_integer(first) and is_integer(last) and is_integer(step),
       do: numbers([first, "..", last, "//", step], left)

  # Parts that are too deep in a value to be shown.
  defp render(value, left, {_shared, 0}) when is_list(value) or is_tuple(value) or is_map(value),
    do: cut("...", left)

  defp render(_value, left, _shared), do: cut("#Value", left)

  # Whole numbers, and the texts that stand between them. What comes after
  # the place of the cut is not made into text at all.
  defp numbers(parts, left) do
    {texts, _size, work} =
      Enum.reduce(parts, {[], 0, 0}, fn
        _part, {_texts, size, _work} = done when size > left ->
          done

        part, {texts, size, work} when is_binary(part) ->
          {[part | texts], size + byte_size(part), work}

        part, {texts, size, work} ->
          {text, more} = digits(part, left)
          {[text | texts], size + byte_size(text), work + more}
      end)

    {shown, left} = cut(IO.iodata_to_binary(:lists.reverse(texts)), left)
    {shown, left - work}
  end

  # The digits of a whole number, and the room that making them took beyond
  # their own.
  #
  # Writing a number out is work for the square of its digits: 1.6 ms for a
  # number of 65,536 bits, of which a report shows 60 digits. So a number of
  # more than 1,024 bits that there is no room for is not written out. Its first
  # digits are what is left of it when it is divided by a power of ten, which
  # is 0.2 ms at the most. That work takes room as if it were text: a character
  # for every 2 bytes of the number.
  defp digits(value, left) do
    bytes = Walk.whole_bytes(value)
    # The number has 2 digits more than this at the least: a byte is 2.408 digits.
    skip = div((bytes - 1) * 24_082, 10_000) - max(left, 1) - 1

    if bytes > 128 and skip > 0 do
      first = Integer.to_string(div(abs(value), Integer.pow(10, skip)))
      {if(value < 0, do: "-" <> first, else: first), div(bytes, 2)}
    else
      {Integer.to_string(value), 0}
    end
  end

  defp cut(text, left) when byte_size(text) <= left, do: {text, left - byte_size(text)}

  defp cut(text, left) do
    start = binary_part(text, 0, max(left, 1))
    {[whole_characters(start, start, 3), "..."], -1}
  end

  # ------------------------------------------------------------ values with parts

  # The parts between two brackets, for as long as there is room. What does not
  # fit is shown as "...".
  defp sequence(open, items, close, left, show) do
    {inner, left} = items(items, left - byte_size(open) - byte_size(close), show, [])
    {[open, inner, close], left}
  end

  defp items([], left, _show, shown), do: {join(shown), left}
  defp items(_items, left, _show, shown) when left <= 0, do: {join(["..." | shown]), -1}
  defp items([:more | _rest], _left, _show, shown), do: {join(["..." | shown]), -1}

  defp items([item | rest], left, show, shown) do
    case show.(item, left) do
      # What was cut says so itself, and nothing after it is shown.
      {text, left} when left < 0 -> {join([text | shown]), left}
      {text, left} -> items(rest, max(left - 2, 0), show, [text | shown])
    end
  end

  defp items(_not_a_list, _left, _show, shown), do: {join(["..." | shown]), -1}

  defp join(shown), do: shown |> Enum.reverse() |> Enum.intersperse(", ")

  # key: value for a key that is a plain name, and key => value for any other.
  defp entry({key, value}, left, shared) do
    case key_text(key) do
      nil ->
        {key_text, left} = render(key, left, shared)

        if left < 0,
          do: {key_text, left},
          else: after_key([key_text, " => "], value, left - 4, shared)

      name ->
        named(name, value, left, shared)
    end
  end

  defp entry(other, left, shared), do: render(other, left, shared)

  # name: value in a list of pairs, with a name that is not a plain one in
  # quotes, as Elixir shows it.
  defp pair({key, value} = pair, left, shared) do
    case name(key) do
      nil ->
        render(pair, left, shared)

      name ->
        named(if(plain?(name), do: name, else: inspect(name)), value, left, shared)
    end
  end

  defp pair(other, left, shared), do: render(other, left, shared)

  # A short name is shown whole, also where the room has just run out: a name
  # that is cut says little. A name can be a thousand bytes long, though, and a
  # long one that there is no room for is cut like a text, with nothing after it.
  @whole_name 64

  defp named(name, value, left, shared) when byte_size(name) <= @whole_name,
    do: after_key([name, ": "], value, left - byte_size(name) - 2, shared)

  defp named(name, value, left, shared) do
    case cut(name, max(left, @whole_name)) do
      {cut, -1} -> {cut, -1}
      {name, _left} -> after_key([name, ": "], value, left - byte_size(name) - 2, shared)
    end
  end

  defp after_key(key_text, _value, left, _shared) when left <= 0, do: {[key_text, "..."], -1}

  defp after_key(key_text, value, left, shared) do
    {text, left} = render(value, left, shared)
    {[key_text, text], left}
  end

  defp key_text(key) do
    case name(key) do
      nil -> nil
      name -> if plain?(name), do: name
    end
  end

  # The name of an atom, in either of its forms. true, false and nil are not
  # names here: they are shown as themselves.
  defp name(key) when is_atom(key) and not is_boolean(key) and not is_nil(key),
    do: Atom.to_string(key)

  defp name(%Symbol{name: name}) when is_binary(name), do: name
  defp name(_key), do: nil

  # A list of pairs whose first parts are atoms is shown as [name: value]. Only
  # the start of the list is looked at, as much of it as could be shown, and
  # the names are not read for it: every level of a value is looked at like
  # this, whether there is room to show it or not.
  defp keywords?(list, room), do: keywords?(list, div(room, 4) + 1, true)

  defp keywords?([{key, _value} | rest], room, _first?) when room > 0,
    do: named?(key) and keywords?(rest, room - 1, false)

  defp keywords?([], _room, first?), do: not first?
  defp keywords?(_rest, room, _first?), do: room <= 0

  defp named?(key) when is_atom(key), do: not is_boolean(key) and not is_nil(key)
  defp named?(%Symbol{name: name}), do: is_binary(name)
  defp named?(_key), do: false

  # The entries of a small map come in the order of their keys, but for the
  # atoms among the keys. Those of the BEAM come in the order in which the
  # BEAM came to know them, which is not the same from one day to the next,
  # and all of them come before the script atoms. For a script an atom is its
  # name, so the atoms of both kinds are put in the order of their names, in
  # the places that atoms have. Nothing but atoms is compared for that, and
  # comparing two of them costs little: the BEAM would compare two long texts
  # in full.
  defp in_order(entries) do
    case for {key, _value} = entry <- entries, name = atom_name(key), do: {name, entry} do
      [_first, _second | _more] = named ->
        refill(entries, for({_name, entry} <- :lists.keysort(1, named), do: entry))

      _one_or_none ->
        entries
    end
  end

  defp atom_name(key) when is_atom(key), do: Atom.to_string(key)
  defp atom_name(%Symbol{name: name}) when is_binary(name), do: name
  defp atom_name(_key), do: nil

  defp refill([{key, _value} | rest], [next | sorted])
       when is_atom(key) or is_struct(key, Symbol),
       do: [next | refill(rest, sorted)]

  defp refill([entry | rest], sorted), do: [entry | refill(rest, sorted)]
  defp refill([], _sorted), do: []

  defp first_entries(:none, _room, pairs), do: {Enum.reverse(pairs), []}
  defp first_entries(_next, room, pairs) when room <= 0, do: {Enum.reverse(pairs), [:more]}

  defp first_entries({key, value, iterator}, room, pairs),
    do: first_entries(:maps.next(iterator), room - 4, [{key, value} | pairs])

  # ------------------------------------------------------------ floats

  # As Elixir's inspect writes a float: a whole number below 1.0e16 with all its
  # digits, and any other with the fewest digits that say which float it is.
  defp float(value) when abs(value) >= 1.0 and abs(value) < 1.0e16 and trunc(value) == value,
    do: Integer.to_string(trunc(value)) <> ".0"

  defp float(value), do: Float.to_string(value)

  # ------------------------------------------------------------ atoms

  # :name, or :"any other name". A name is 255 characters at most.
  defp atom(name), do: if(plain?(name), do: ":" <> name, else: ":" <> inspect(name))

  defp plain?(<<first, rest::binary>>) when first in ?a..?z or first in ?A..?Z or first == ?_,
    do: plain_rest?(rest)

  defp plain?(_name), do: false

  defp plain_rest?(<<>>), do: true
  defp plain_rest?(<<last>>) when last in [??, ?!], do: true

  defp plain_rest?(<<character, rest::binary>>)
       when character in ?a..?z or character in ?A..?Z or character in ?0..?9 or
              character in [?_, ?@],
       do: plain_rest?(rest)

  defp plain_rest?(_rest), do: false

  # A cut can fall inside a character of more than one byte. Step back, three
  # bytes at most, until the text is whole again. A text that is not whole then
  # was not text before the cut, and is shown as it is.
  defp whole_characters(start, shorter, steps_back) do
    cond do
      String.valid?(shorter) ->
        shorter

      steps_back == 0 or byte_size(shorter) == 0 ->
        start

      true ->
        whole_characters(start, binary_part(shorter, 0, byte_size(shorter) - 1), steps_back - 1)
    end
  end
end
