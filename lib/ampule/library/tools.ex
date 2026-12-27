defmodule Ampule.Library.Tools do
  @moduledoc false
  # What the functions of the library have in common: the limits on one call,
  # and the ways in which a call ends.
  #
  # A function of the library is one step of a run, and a run cannot pause in
  # the middle of it. So each of them knows what its work costs at most before
  # it starts, and refuses work that is more than one step may be. What it makes
  # is checked against the limits before it is made.

  import Bitwise, only: [band: 2, bsl: 2, bsr: 2]
  import Ampule.Walk, only: [is_plain_map: 1]

  alias Ampule.Function
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Symbol
  alias Ampule.Walk

  @typedoc ~S"""
  How a call ends: with a value, or with the reason of a script error and the
  values that its message shows. The last part is what the call costs beyond the
  step of its node.
  """
  @type result ::
          {:ok, term}
          | {:ok, term, non_neg_integer}
          | {:error, atom, [term]}
          | {:error, atom, [term], non_neg_integer}

  @typedoc "A call that ends with an error before it did work that costs."
  @type refusal :: {:error, atom, [term]}

  @typedoc "A call that ends with an error after work of the cost that it names."
  @type charged_refusal :: {:error, atom, [term], non_neg_integer}

  @doc "The most that one call may cost: what one choice of a clause may cost."
  @spec step(Limits.t()) :: pos_integer
  def step(%Limits{compare_parts: parts, source_bytes: bytes})
      when is_integer(parts) and is_integer(bytes),
      do: parts + bytes

  @doc "The most elements of a list, a tuple or a map that one call makes."
  @spec most(Limits.t()) :: non_neg_integer
  def most(%Limits{} = limits), do: bsr(limits.value_bytes, 4)

  @doc ~S"""
  Says whether work of that cost fits into one step. A function asks this before
  it starts on the work.
  """
  @spec work(String.t(), non_neg_integer, Limits.t()) :: :ok | refusal
  def work(name, cost, %Limits{} = limits) when is_binary(name) and is_integer(cost) do
    if cost <= step(limits),
      do: :ok,
      else: {:error, :too_much_work, [name, cost, step(limits)]}
  end

  @doc ~S"""
  Does work of a cost that is known before, when that fits into one step, and
  gives what it made with that cost.
  """
  @spec priced(String.t(), non_neg_integer, Limits.t(), (-> term)) ::
          {:ok, term, non_neg_integer} | refusal
  def priced(name, cost, %Limits{} = limits, make) when is_function(make, 0) do
    with :ok <- work(name, cost, limits), do: {:ok, make.(), cost}
  end

  @doc "Says whether a text of that size can be made."
  @spec fits(non_neg_integer, Limits.t()) :: :ok | refusal
  def fits(size, %Limits{} = limits) when is_integer(size) do
    if size <= limits.value_bytes,
      do: :ok,
      else: {:error, :value_too_large, [size, limits.value_bytes]}
  end

  @doc ~S"""
  A text that was made, when its size could not be known before: the result of
  the call, or the error for a text over the limit.
  """
  @spec text(binary, non_neg_integer, Limits.t()) ::
          {:ok, binary, non_neg_integer} | charged_refusal
  def text(text, cost, %Limits{} = limits) when is_binary(text) do
    if byte_size(text) <= limits.value_bytes,
      do: {:ok, text, cost},
      else: {:error, :value_too_large, [byte_size(text), limits.value_bytes], cost}
  end

  @doc "A whole number that was made, held to the limit for whole numbers."
  @spec whole(integer, Limits.t()) :: {:ok, integer} | refusal
  def whole(number, %Limits{} = limits) when is_integer(number) do
    limit = bsl(1, limits.integer_bits)

    if number < limit and number > -limit,
      do: {:ok, number},
      else: {:error, :number_too_large, []}
  end

  @doc ~S"""
  The number of elements of a list that a call is going to copy or to make a
  value of: no more than one call may make.
  """
  @spec count(term, String.t(), Limits.t()) :: {:ok, non_neg_integer} | refusal
  def count(list, name, %Limits{} = limits) do
    case Walk.count(list, most(limits)) do
      {:ok, count} -> {:ok, count}
      :over -> {:error, :list_too_large, [most(limits), name]}
    end
  end

  @doc "Says whether a call can make that many elements."
  @spec room(integer, String.t(), Limits.t()) :: :ok | refusal
  def room(count, name, %Limits{} = limits) when is_integer(count) do
    if count <= most(limits), do: :ok, else: {:error, :list_too_large, [most(limits), name]}
  end

  @doc "The error for a comparison that went over its limit, charged in full."
  @spec over(Limits.t()) :: charged_refusal
  def over(%Limits{compare_parts: parts}), do: {:error, :comparison_too_large, [parts], parts}

  @doc "The name of an atom in either of its forms, or nil for anything else."
  @spec name(term) :: String.t() | nil
  def name(%Symbol{name: name}) when is_binary(name), do: name

  def name(atom) when is_atom(atom) and not is_boolean(atom) and not is_nil(atom),
    do: Atom.to_string(atom)

  def name(_other), do: nil

  @doc ~S"""
  The entries of a map as a list of pairs, in the order of their keys: whole
  numbers, floats, atoms by their names, texts, each kind from the smallest up.
  That order is the same in every VM, which the order a map hands its entries
  out in is not: a small map has its atoms in the order in which the VM came to
  know them.

  Gives the pairs and what putting them in order cost.
  """
  @spec pairs(map, String.t(), Limits.t()) :: {:ok, [{term, term}], non_neg_integer} | refusal
  def pairs(map, name, %Limits{} = limits) when is_plain_map(map) do
    cost = keys_cost(map)

    with :ok <- room(map_size(map), name, limits),
         :ok <- work(name, cost, limits) do
      {:ok, :maps.to_list(:maps.iterator(map, :ordered)), cost}
    end
  end

  # Putting n keys in order compares each of them about log2(n) times, and a
  # comparison of two texts looks at the bytes that they share.
  defp keys_cost(map) do
    count = map_size(map)
    bytes = :maps.fold(fn key, _value, sum -> sum + Walk.key_cost(key) end, 0, map)
    (count + bytes) * rounds(count)
  end

  @doc "How often each element is compared when that many are put in order."
  @spec rounds(non_neg_integer) :: pos_integer
  def rounds(count) when count < 2, do: 1
  def rounds(count), do: 1 + rounds(bsr(count, 1))

  @doc ~S"""
  A list for what a function of Enum is given: the list itself, the entries of a
  map as pairs in the order of their keys, or the numbers of a range.
  """
  @spec list(term, String.t(), Limits.t()) :: {:ok, list, non_neg_integer} | refusal
  def list(list, _name, _limits) when is_list(list), do: {:ok, list, 0}
  def list(map, name, limits) when is_plain_map(map), do: pairs(map, name, limits)

  def list(%Range{first: first, last: last, step: step} = range, name, limits)
      when is_integer(first) and is_integer(last) and is_integer(step) and step != 0 do
    count = Range.size(range)

    with :ok <- room(count, name, limits) do
      {:ok, Enum.to_list(range), bsr(count, 2)}
    end
  end

  def list(other, name, _limits),
    do: {:error, :bad_argument, [name, "a list, a map or a range", other]}

  @doc ~S"""
  The same for a function that copies the elements or makes something of each:
  the list, the number of its elements, which is no more than one call may make,
  and what getting there cost.
  """
  @spec items(term, String.t(), Limits.t()) ::
          {:ok, list, non_neg_integer, non_neg_integer} | refusal
  def items(enumerable, name, limits) do
    with {:ok, list, cost} <- list(enumerable, name, limits),
         {:ok, count} <- count(list, name, limits) do
      {:ok, list, count, cost + bsr(count, 3)}
    end
  end

  @doc ~S"""
  Says whether the elements of a list can be put in order: they are all numbers,
  or all texts. Gives the bytes of the texts, which is what comparing them costs.
  """
  @spec ordered(list) :: {:ok, non_neg_integer} | refusal
  def ordered([]), do: {:ok, 0}
  def ordered([_one]), do: {:ok, 0}
  def ordered([first | rest]) when is_number(first), do: numbers(rest, first)
  def ordered([first | rest]) when is_binary(first), do: texts(rest, first, byte_size(first))
  def ordered([first, second | _rest]), do: {:error, :not_ordered, [first, second]}

  defp numbers([], _first), do: {:ok, 0}
  defp numbers([number | rest], first) when is_number(number), do: numbers(rest, first)
  defp numbers([other | _rest], first), do: {:error, :not_ordered, [first, other]}

  defp texts([], _first, bytes), do: {:ok, bytes}

  defp texts([text | rest], first, bytes) when is_binary(text),
    do: texts(rest, first, bytes + byte_size(text))

  defp texts([other | _rest], first, _bytes), do: {:error, :not_ordered, [first, other]}

  @doc ~S"""
  What putting that many elements in order costs, when the texts among them have
  that many bytes together.
  """
  @spec order_cost(non_neg_integer, non_neg_integer) :: non_neg_integer
  def order_cost(count, bytes), do: (bsr(count, 2) + bsr(bytes, 6)) * rounds(count)

  # ------------------------------------------------------------ characters

  # A character of a text is what a reader takes for one: a letter with its
  # accents, a family of four faces. Elixir finds where a character ends with
  # some 50 bytes of memory for each of its bytes, and a script can make one
  # that is as long as a text may be. So the library goes through no text that
  # has a character of this many bytes or more. Where Elixir needs far more
  # memory than a text has bytes, it is given a text in pieces of this size.
  @character 4_096

  @doc ~S"""
  Says whether the characters of a text can be gone through: each of them has
  less than 4,096 bytes. Gives a place in the last 4,096 bytes of the text at
  which a character starts.

  Two ASCII characters next to each other are two characters, unless they are a
  carriage return and a line feed. Most text has such a pair every few bytes,
  and then nothing else is looked at. Where 4,096 bytes have none, Elixir looks
  for the last character in them.
  """
  @spec characters(binary, String.t()) :: {:ok, non_neg_integer} | refusal
  def characters(text, name) when is_binary(text) and is_binary(name),
    do: characters(text, 0, byte_size(text), name)

  defp characters(_text, from, size, _name) when size - from < @character, do: {:ok, from}

  defp characters(text, from, size, name) do
    case pair(binary_part(text, from, @character), from, 255, nil) do
      nil -> walked(text, from, size, name)
      next -> characters(text, next, size, name)
    end
  end

  # The last place in a piece of a text at which two ASCII characters meet.
  defp pair(<<byte, rest::binary>>, at, before, _found)
       when byte < 128 and before < 128 and not (before == ?\r and byte == ?\n),
       do: pair(rest, at + 1, byte, at)

  defp pair(<<byte, rest::binary>>, at, _before, found), do: pair(rest, at + 1, byte, found)
  defp pair(<<>>, _at, _before, found), do: found

  # The start of the last character that Elixir finds in the next piece. A piece
  # that is one character all through has a character that is too long.
  defp walked(text, from, size, name) do
    stop = boundary(text, from + @character)
    last = byte_size(String.last(binary_part(text, from, stop - from)))

    if last == stop - from,
      do: too_long(name, text),
      else: characters(text, stop - last, size, name)
  end

  @doc ~S"""
  The bytes of the first character of a text, which are less than 4,096, or 0
  for an empty text.
  """
  @spec first(binary, String.t()) :: {:ok, non_neg_integer} | refusal
  def first(text, name) when is_binary(text) and is_binary(name) do
    start = binary_part(text, 0, boundary(text, min(byte_size(text), @character)))

    case String.next_grapheme_size(start) do
      nil -> {:ok, 0}
      {size, _rest} when size < @character -> {:ok, size}
      _long -> too_long(name, text)
    end
  end

  @doc ~S"""
  The end of a piece of a text that starts at a place: 4,096 bytes on, or as
  many more as it takes to end between two code points, or the end of the text.
  """
  @spec piece(binary, non_neg_integer) :: non_neg_integer
  def piece(text, from) when is_binary(text) and is_integer(from),
    do: boundary(text, from + @character)

  # The first place of a text, from a place on, at which a code point starts.
  defp boundary(text, at) when at >= byte_size(text), do: byte_size(text)

  defp boundary(text, at) do
    if band(:binary.at(text, at), 0xC0) == 0x80, do: boundary(text, at + 1), else: at
  end

  defp too_long(name, text) do
    needs = "a text in which no character has #{@character} bytes or more"
    {:error, :bad_argument, [name, needs, text]}
  end

  # ------------------------------------------------------------ wrong arguments

  # What a parameter takes, by its name in the signature of its function.
  @kinds %{
    "text" => :text,
    "replacement" => :text,
    "padding" => :text,
    "joiner" => :text,
    "pattern" => :pattern,
    "prefix" => :pattern,
    "suffix" => :pattern,
    "list" => :list,
    "lists" => :list,
    "keywords" => :list,
    "options" => :list,
    "keys" => :list,
    "tuple" => :tuple,
    "map" => :map,
    "number" => :number,
    "float" => :float,
    "integer" => :integer,
    "amount" => :integer,
    "index" => :integer,
    "start" => :integer,
    "offset" => :integer,
    "count" => :count,
    "length" => :count,
    "precision" => :precision,
    "range" => :range,
    "enumerable" => :enumerable,
    "enumerables" => :list,
    "function" => :function,
    "regex" => :regex
  }

  @doc ~S"""
  The error for a call that no clause of a function takes. It names the first
  argument that is not of the kind that its parameter says, and the place of
  that argument when the function has more than one.
  """
  @spec refuse(String.t(), [String.t()], [term]) :: {:error, :bad_argument, [term]}
  def refuse(name, parameters, arguments)
      when is_binary(name) and is_list(parameters) and is_list(arguments) do
    case wrong(name, parameters, arguments) do
      nil -> {:error, :bad_argument, [name, "other arguments than these", arguments]}
      {:error, :bad_argument, _values} = error -> error
    end
  end

  @doc ~S"""
  The same, or `nil` when every argument is of the kind that its parameter says.
  """
  @spec wrong(String.t(), [String.t()], [term]) :: {:error, :bad_argument, [term]} | nil
  def wrong(name, parameters, arguments) do
    found =
      parameters
      |> Enum.zip(arguments)
      |> Enum.with_index(1)
      |> Enum.find(fn {{parameter, argument}, _place} -> not kind?(kind(parameter), argument) end)

    case found do
      {{parameter, argument}, place} ->
        needs = needed(kind(parameter)) <> where(place, length(parameters))
        {:error, :bad_argument, [name, needs, argument]}

      nil ->
        nil
    end
  end

  # A parameter can end in a number, as map1 and map2 do.
  defp kind(parameter), do: Map.get(@kinds, String.replace(parameter, ~r/\d$/, ""), :any)

  @doc ~S"""
  The error for a call that needs a function with that many parameters at a
  place among its arguments, and is given something else there.
  """
  @spec no_function(String.t(), pos_integer, pos_integer, non_neg_integer, term) ::
          {:error, :bad_argument, [term]}
  def no_function(name, place, arguments, parameters, value) do
    needs = "a function with " <> parameters(parameters) <> where(place, arguments)
    {:error, :bad_argument, [name, needs, value]}
  end

  defp parameters(1), do: "one parameter"
  defp parameters(2), do: "two parameters"
  defp parameters(3), do: "three parameters"
  defp parameters(count), do: "#{count} parameters"

  defp kind?(:any, _value), do: true
  defp kind?(:text, value), do: is_binary(value)
  defp kind?(:pattern, value), do: is_binary(value) or is_list(value)
  defp kind?(:list, value), do: is_list(value)
  defp kind?(:tuple, value), do: is_tuple(value)
  defp kind?(:map, value), do: is_plain_map(value)
  defp kind?(:number, value), do: is_number(value)
  defp kind?(:float, value), do: is_float(value)
  defp kind?(:integer, value), do: is_integer(value)
  defp kind?(:count, value), do: is_integer(value) and value >= 0
  defp kind?(:precision, value), do: is_integer(value) and value >= 0 and value <= 15
  defp kind?(:range, value), do: is_struct(value, Range)
  defp kind?(:function, value), do: is_struct(value, Function)
  defp kind?(:regex, value), do: is_struct(value, Pattern)

  defp kind?(:enumerable, value),
    do: is_list(value) or is_plain_map(value) or is_struct(value, Range)

  defp needed(:regex), do: "a regular expression"
  defp needed(:text), do: "a text"
  defp needed(:pattern), do: "a text or a list of texts"
  defp needed(:list), do: "a list"
  defp needed(:tuple), do: "a tuple"
  defp needed(:map), do: "a map"
  defp needed(:number), do: "a number"
  defp needed(:float), do: "a float"
  defp needed(:integer), do: "a whole number"
  defp needed(:count), do: "a whole number that is not negative"
  defp needed(:precision), do: "a whole number from 0 to 15"
  defp needed(:range), do: "a range"
  defp needed(:function), do: "a function"
  defp needed(:enumerable), do: "a list, a map or a range"

  defp where(_place, 1), do: ""
  defp where(place, _of), do: " as its #{ordinal(place)} argument"

  defp ordinal(1), do: "first"
  defp ordinal(2), do: "second"
  defp ordinal(3), do: "third"
  defp ordinal(4), do: "fourth"
  defp ordinal(place), do: "#{place}th"
end
