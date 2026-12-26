defmodule Ampule.Test.DoorChecker do
  @moduledoc ~S"""
  A second opinion on what goes through the door into a script.

  `Ampule.Door` makes the value for the script in one walk that stops at the first
  thing it cannot let in. This module was written apart from it and works in another
  way: it looks at the whole term three times, once for everything that is wrong with
  it, once to count it, and once to make the value. So a mistake in the one is not
  likely to be in the other, and a fuzz test can hold the door to this answer.

  It is for test data only. It walks through all of a term without counting, which is
  what the door exists to avoid.

  ## Examples

      iex> names = %{"ok" => :ok}
      iex> Ampule.Test.DoorChecker.check({:ok, :ringing}, names, Ampule.Limits.new())
      {:ok, {:ok, %Ampule.Symbol{name: "ringing"}}, 3}

      iex> Ampule.Test.DoorChecker.check([self(), 1.5, {make_ref()}], %{}, Ampule.Limits.new())
      {:refused, [:process_identifier, :reference]}

  """

  alias Ampule.Limits
  alias Ampule.Symbol

  @typedoc "A reason for which a term cannot go into a script, as `Ampule.Door` names it."
  @type reason :: Ampule.Door.refusal()

  @doc ~S"""
  What the door must do with a term.

  Gives `{:ok, value, parts}` for a term that can go in: the value as a script holds
  it, and the number of its parts. Gives `{:refused, reasons}` for a term that cannot,
  with every reason there is, in order and each once. The door gives one of them.

  `names` is the vocabulary by name.

  ## Examples

      iex> limits = Ampule.Limits.new(value_parts: 4)
      iex> Ampule.Test.DoorChecker.check([1, 2], %{}, limits)
      {:refused, [:too_large]}
      iex> Ampule.Test.DoorChecker.check([1], %{}, limits)
      {:ok, [1], 3}

      iex> names = %{"busy" => :busy}
      iex> symbol = %Ampule.Symbol{name: "busy"}
      iex> Ampule.Test.DoorChecker.check(%{symbol => 1}, names, Ampule.Limits.new())
      {:ok, %{busy: 1}, 3}
      iex> Ampule.Test.DoorChecker.check(%{symbol => 1, :busy => 2}, names, Ampule.Limits.new())
      {:refused, [:same_name_twice]}

  """
  @spec check(term, %{String.t() => atom}, Limits.t()) ::
          {:ok, value :: term, parts :: pos_integer} | {:refused, [reason, ...]}
  def check(term, names, %Limits{} = limits) when is_map(names) do
    too_large = if weight(term, names) > limits.value_parts, do: [:too_large], else: []

    case Enum.sort(Enum.uniq(too_large ++ wrong(term, limits))) do
      [] ->
        value = value(term, names)
        {:ok, value, parts(value)}

      reasons ->
        {:refused, reasons}
    end
  end

  @doc ~S"""
  The parts of a value that a script holds.

  ## Examples

      iex> Ampule.Test.DoorChecker.parts([1, "12345678", {:ok, %{1 => 2}}])
      12

  """
  @spec parts(term) :: pos_integer
  def parts(value) when is_binary(value), do: 1 + div(byte_size(value), 8)
  def parts(%Symbol{name: name}), do: 1 + div(byte_size(name), 8)
  def parts(value) when is_list(value), do: 1 + length(value) + parts_of_all(value)
  def parts(value) when is_tuple(value), do: 1 + parts_of_all(Tuple.to_list(value))

  def parts(%Range{}), do: 4

  def parts(value) when is_map(value),
    do: 1 + parts_of_all(Map.keys(value)) + parts_of_all(Map.values(value))

  def parts(_number_or_atom), do: 1

  defp parts_of_all([]), do: 0
  defp parts_of_all([value | values]), do: parts(value) + parts_of_all(values)

  defp sum(values, count), do: values |> Enum.map(count) |> Enum.sum()

  # ------------------------------------------------------------ what is wrong

  defp wrong(term, limits) when is_integer(term) do
    if abs(term) < Integer.pow(2, limits.integer_bits),
      do: [],
      else: [:whole_number_too_large]
  end

  defp wrong(term, _limits) when is_float(term) or is_atom(term), do: []

  defp wrong(term, limits) when is_binary(term),
    do: if(byte_size(term) > limits.value_bytes, do: [:too_large], else: [])

  defp wrong(term, _limits) when is_bitstring(term), do: [:bitstring]

  defp wrong(term, limits) when is_list(term) do
    {elements, tail} = apart(term, [])
    tail = if tail == [], do: [], else: [:improper_list]
    tail ++ Enum.flat_map(elements, &wrong(&1, limits))
  end

  defp wrong(term, limits) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.flat_map(&wrong(&1, limits))

  defp wrong(%{__struct__: Symbol} = term, _limits),
    do: if(symbol?(term), do: [], else: [:invalid_symbol])

  defp wrong(%{__struct__: Range} = term, limits),
    do: if(range?(term, limits), do: [], else: [:invalid_range])

  defp wrong(%{__struct__: _any}, _limits), do: [:struct]

  defp wrong(term, limits) when is_map(term) do
    of_entries =
      Enum.flat_map(term, fn {key, value} ->
        of_key = if key?(key), do: wrong(key, limits), else: [:map_key]
        of_key ++ wrong(value, limits)
      end)

    # An atom and a script atom of one name are two keys for the host, and one
    # for a script.
    names = for key <- Map.keys(term), key?(key), name = name(key), name != nil, do: name
    twice = if Enum.uniq(names) == names, do: [], else: [:same_name_twice]

    twice ++ of_entries
  end

  defp wrong(term, _limits) when is_pid(term), do: [:process_identifier]
  defp wrong(term, _limits) when is_reference(term), do: [:reference]
  defp wrong(term, _limits) when is_port(term), do: [:port]
  defp wrong(term, _limits) when is_function(term), do: [:function]

  # The elements of a list, and what stands after the last of them.
  defp apart([head | tail], elements), do: apart(tail, [head | elements])
  defp apart(tail, elements), do: {Enum.reverse(elements), tail}

  defp key?(key),
    do: is_number(key) or is_bitstring(key) or is_atom(key) or match?(%{__struct__: Symbol}, key)

  defp symbol?(%{name: name} = symbol) when is_binary(name) do
    Enum.sort(Map.keys(symbol)) == [:__struct__, :name] and String.valid?(name) and
      length(String.codepoints(name)) <= 255
  end

  defp symbol?(_symbol), do: false

  # A range has three whole numbers within the limit, and its step is not 0.
  # Without limits, this is about its shape alone.
  defp range?(range, limits) do
    numbers = for key <- [:first, :last, :step], do: Map.get(range, key)

    Enum.sort(Map.keys(range)) == [:__struct__, :first, :last, :step] and
      Enum.all?(numbers, &(is_integer(&1) and (limits == nil or wrong(&1, limits) == []))) and
      range.step != 0
  end

  defp name(key) when is_atom(key), do: Atom.to_string(key)
  defp name(%{__struct__: Symbol} = key), do: if(symbol?(key), do: key.name)
  defp name(_key), do: nil

  # ------------------------------------------------------------ how much there is
  #
  # The parts of a term that is not yet in the form of a script. What cannot go
  # in counts for one. The door never counts more than this before it stops, so
  # when it says that a term is too large, this is over the limit.

  defp weight(term, names) when is_atom(term), do: parts(named(Atom.to_string(term), names))

  defp weight(term, _names) when is_binary(term), do: parts(term)

  defp weight(term, names) when is_list(term) do
    {elements, _tail} = apart(term, [])
    1 + length(elements) + sum(elements, &weight(&1, names))
  end

  defp weight(term, names) when is_tuple(term),
    do: 1 + sum(Tuple.to_list(term), &weight(&1, names))

  defp weight(%{__struct__: Symbol} = term, names),
    do: if(symbol?(term), do: parts(named(term.name, names)), else: 1)

  defp weight(%{__struct__: Range} = term, _names),
    do: if(range?(term, nil), do: 4, else: 1)

  defp weight(%{__struct__: _any}, _names), do: 1

  defp weight(term, names) when is_map(term) do
    1 + sum(Map.keys(term), &weight(&1, names)) + sum(Map.values(term), &weight(&1, names))
  end

  defp weight(_term, _names), do: 1

  # ------------------------------------------------------------ the value

  defp value(term, names) when is_atom(term), do: named(Atom.to_string(term), names)
  defp value(%{__struct__: Symbol, name: name}, names), do: named(name, names)
  defp value(%{__struct__: Range} = term, _names), do: term
  defp value(term, names) when is_list(term), do: Enum.map(term, &value(&1, names))

  defp value(term, names) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&value(&1, names)) |> List.to_tuple()

  defp value(term, names) when is_map(term),
    do: Map.new(term, fn {key, value} -> {value(key, names), value(value, names)} end)

  defp value(term, _names), do: term

  defp named(name, names) do
    if Map.has_key?(names, name), do: Map.fetch!(names, name), else: %Symbol{name: name}
  end
end
