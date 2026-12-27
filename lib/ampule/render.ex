defmodule Ampule.Render do
  @moduledoc false
  # Text for a value of a script, for a person to read.
  #
  # The text is never much longer than the budget, and making it never costs
  # more than about that many steps, whatever the value is. Reports use nothing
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
  alias Ampule.Symbol

  @doc ~S"""
  The value as text of about `budget` characters at most. `shared` is what the
  dialect shares with its scripts, as `Ampule.Dialect.shared/1` gives it.
  """
  @spec text(term, pos_integer, Exposed.shared()) :: String.t()
  def text(value, budget \\ 80, shared \\ %{})
      when is_integer(budget) and budget > 0 and is_map(shared) do
    {iodata, _left} = render(value, budget, shared)
    IO.iodata_to_binary(iodata)
  end

  # The second part of what comes back is the room that is left. -1 says that
  # the text was cut.
  defp render(value, left, _shared) when is_integer(value),
    do: cut(Integer.to_string(value), left)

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

  defp render(value, left, shared) when is_list(value) do
    if keywords?(value, left),
      do: sequence("[", value, "]", left, &entry(&1, &2, shared)),
      else: sequence("[", value, "]", left, &render(&1, &2, shared))
  end

  defp render(value, left, shared) when is_tuple(value) do
    # No more elements are taken out than there is room to show.
    shown = min(tuple_size(value), left)
    elements = for index <- 1..shown//1, do: :erlang.element(index, value)
    more = if shown < tuple_size(value), do: [:more], else: []
    sequence("{", elements ++ more, "}", left, &render(&1, &2, shared))
  end

  defp render(value, left, shared) when is_plain_map(value) do
    # A small map is shown in the order of its keys. A large one is not put in
    # order for that: only its first entries are shown, as the map hands them out.
    iterator =
      if map_size(value) <= 32,
        do: :maps.iterator(value, :ordered),
        else: :maps.iterator(value)

    {pairs, more} = first_entries(:maps.next(iterator), left, [])
    sequence("%{", pairs ++ more, "}", left, &entry(&1, &2, shared))
  end

  # A struct of the host, with the fields that a script can read.
  defp render(value, left, shared) when is_exposed(value) do
    module = :erlang.map_get(:__struct__, value)
    name = if is_atom(module), do: inspect(module), else: "?"

    case Exposed.entry(shared, value) do
      %{readable: readable} ->
        pairs =
          for key <- readable, is_map_key(value, key), do: {key, :erlang.map_get(key, value)}

        sequence("%" <> name <> "{", pairs, "}", left, &entry(&1, &2, shared))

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
       do: cut("#{first}..#{last}", left)

  defp render(%Range{first: first, last: last, step: step}, left, _shared)
       when is_integer(first) and is_integer(last) and is_integer(step),
       do: cut("#{first}..#{last}//#{step}", left)

  defp render(_value, left, _shared), do: cut("#Value", left)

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
      {text, -1} -> {join([text | shown]), -1}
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

        if left == -1,
          do: {key_text, -1},
          else: after_key([key_text, " => "], value, left - 4, shared)

      name ->
        after_key([name, ": "], value, left - byte_size(name) - 2, shared)
    end
  end

  defp entry(other, left, shared), do: render(other, left, shared)

  defp after_key(key_text, _value, left, _shared) when left <= 0, do: {[key_text, "..."], -1}

  defp after_key(key_text, value, left, shared) do
    {text, left} = render(value, left, shared)
    {[key_text, text], left}
  end

  defp key_text(key) when is_atom(key) and not is_boolean(key) and not is_nil(key),
    do: plain_name(Atom.to_string(key))

  defp key_text(%Symbol{name: name}) when is_binary(name), do: plain_name(name)
  defp key_text(_key), do: nil

  defp plain_name(name), do: if(plain?(name), do: name)

  # A list of pairs whose first parts are names is shown as [name: value]. Only
  # the start of the list is looked at: as much of it as could be shown.
  defp keywords?(list, room), do: keywords?(list, div(room, 4) + 1, true)

  defp keywords?([{key, _value} | rest], room, _first?) when room > 0,
    do: key_text(key) != nil and keywords?(rest, room - 1, false)

  defp keywords?([], _room, first?), do: not first?
  defp keywords?(_rest, room, _first?), do: room <= 0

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
