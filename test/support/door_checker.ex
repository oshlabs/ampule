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

  @typedoc """
  A reason for which a term cannot go into a script, as `Ampule.Door` names it.

  For a struct that is not a valid one the checker gives the name of the struct, and
  leaves out what the door says about it in words.
  """
  @type reason ::
          Ampule.Door.refusal() | {:invalid_struct, String.t()} | {:check_failed, String.t()}

  @typedoc """
  The structs that a dialect exposes, each with the function of the host that says
  whether one is valid, or `nil` for a struct without such a function.
  """
  @type structs :: %{module => (term -> term) | nil}

  @typedoc """
  The fields of each struct that scripts do not see. Of what is wrong inside such a
  field, the door names nothing: not an atom, and not a struct that is inside it.
  """
  @type hidden :: %{module => [atom]}

  @doc ~S"""
  What the door must do with a term.

  Gives `{:ok, value, parts}` for a term that can go in: the value as a script holds
  it, and the number of its parts. Gives `{:refused, reasons}` for a term that cannot,
  with every reason there is, in order and each once. The door gives one of them.

  `names` is the vocabulary by name, and `structs` are the structs that the dialect
  exposes. Such a struct goes in when it has the fields of its `defstruct` and no
  others, when the vocabulary has every atom in it, and when the host says that it is
  valid. `hidden` are the fields of each struct that scripts do not see.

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

      iex> limits = Ampule.Limits.new()
      iex> Ampule.Test.DoorChecker.check(~D[2026-12-26], %{}, limits)
      {:refused, [{:struct, "Date"}]}
      iex> Ampule.Test.DoorChecker.check(~D[2026-12-26], %{}, limits, %{Date => nil})
      {:refused, [{:unknown_atom, "Date", "Calendar.ISO"}]}
      iex> names = %{"Elixir.Calendar.ISO" => Calendar.ISO}
      iex> Ampule.Test.DoorChecker.check(~D[2026-12-26], names, limits, %{Date => nil})
      {:ok, ~D[2026-12-26], 11}
      iex> never = fn _date -> {:error, "no day is a good day"} end
      iex> Ampule.Test.DoorChecker.check(~D[2026-12-26], names, limits, %{Date => never})
      {:refused, [{:invalid_struct, "Date"}]}

  """
  @spec check(term, %{String.t() => atom}, Limits.t(), structs, hidden) ::
          {:ok, value :: term, parts :: pos_integer} | {:refused, [reason, ...]}
  def check(term, names, %Limits{} = limits, structs \\ %{}, hidden \\ %{})
      when is_map(names) and is_map(structs) and is_map(hidden) do
    rules = %{limits: limits, names: names, structs: structs, inside: nil, hidden: hidden}
    too_large = if weight(term, rules) > limits.value_parts, do: [:too_large], else: []

    case Enum.sort(Enum.uniq(too_large ++ wrong(term, rules))) do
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

  # A whole number that fills more than a word of the machine counts by its
  # bytes, as a text does.
  def parts(number) when is_integer(number) and abs(number) > 0xFFFFFFFFFFFFFFFF,
    do: 1 + div(byte_size(:binary.encode_unsigned(abs(number))), 8)

  def parts(_number_or_atom), do: 1

  defp parts_of_all([]), do: 0
  defp parts_of_all([value | values]), do: parts(value) + parts_of_all(values)

  defp sum(values, count), do: values |> Enum.map(count) |> Enum.sum()

  # ------------------------------------------------------------ what is wrong

  defp wrong(term, rules) when is_integer(term), do: number(term, rules.limits)

  defp wrong(term, _rules) when is_float(term), do: []

  # Inside a struct of the dialect every atom is one of the vocabulary: a
  # script could not have put another one there.
  #
  # Nothing of a field that scripts do not see is named: not the atom, and not
  # a struct that is inside the field.
  defp wrong(term, %{inside: inside, names: names}) when is_atom(term) do
    cond do
      inside == nil or is_map_key(names, Atom.to_string(term)) -> []
      is_binary(inside) -> [{:unknown_atom, inside, inspect(term)}]
      true -> [{:unknown_atom, elem(inside, 1), nil}]
    end
  end

  defp wrong(term, rules) when is_binary(term),
    do: if(byte_size(term) > rules.limits.value_bytes, do: [:too_large], else: [])

  defp wrong(term, _rules) when is_bitstring(term), do: [:bitstring]

  defp wrong(term, rules) when is_list(term) do
    {elements, tail} = apart(term, [])
    tail = if tail == [], do: [], else: [:improper_list]
    tail ++ Enum.flat_map(elements, &wrong(&1, rules))
  end

  defp wrong(term, rules) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.flat_map(&wrong(&1, rules))

  defp wrong(%{__struct__: Symbol} = term, _rules),
    do: if(symbol?(term), do: [], else: [:invalid_symbol])

  defp wrong(%{__struct__: Range} = term, rules),
    do: if(range?(term, rules.limits), do: [], else: [:invalid_range])

  defp wrong(%{__struct__: module} = term, rules) do
    case rules.structs do
      %{^module => check} -> exposed(term, module, check, rules)
      _others -> [{:struct, alias_name(module)}]
    end
  end

  defp wrong(term, rules) when is_map(term) do
    of_entries =
      Enum.flat_map(term, fn {key, value} ->
        of_key = if key?(key), do: wrong(key, rules), else: [:map_key]
        of_key ++ long(key) ++ wrong(value, rules)
      end)

    # An atom and a script atom of one name are two keys for the host, and one
    # for a script.
    names = for key <- Map.keys(term), key?(key), name = name(key), name != nil, do: name
    twice = if Enum.uniq(names) == names, do: [], else: [:same_name_twice]

    twice ++ of_entries
  end

  defp wrong(term, _rules) when is_pid(term), do: [:process_identifier]
  defp wrong(term, _rules) when is_reference(term), do: [:reference]
  defp wrong(term, _rules) when is_port(term), do: [:port]
  defp wrong(term, _rules) when is_function(term), do: [:function]

  defp number(term, limits) do
    if abs(term) < Integer.pow(2, limits.integer_bits),
      do: [],
      else: [:whole_number_too_large]
  end

  # A struct that the dialect exposes has the fields of its defstruct and no
  # others, holds what a script can hold, and passes the check of the host,
  # which is asked about a struct with nothing else wrong with it.
  defp exposed(term, module, check, rules) do
    name = inspect(module)
    fields = Map.delete(term, :__struct__)
    expected = Enum.sort(Map.keys(struct(module)) -- [:__struct__])
    shape = if Enum.sort(Map.keys(fields)) == expected, do: [], else: [{:invalid_struct, name}]
    hidden = Map.get(rules.hidden, module, [])

    within =
      Enum.flat_map(fields, fn {field, value} ->
        inside =
          cond do
            is_tuple(rules.inside) -> rules.inside
            field in hidden -> {:hidden, name}
            true -> name
          end

        wrong(value, %{rules | inside: inside})
      end)

    case shape ++ within do
      [] -> checked(check, value(term, rules.names), name)
      reasons -> reasons
    end
  end

  defp checked(nil, _struct, _name), do: []

  defp checked(check, struct, name) do
    case check.(struct) do
      :ok -> []
      {:error, message} when is_binary(message) -> [{:invalid_struct, name}]
      _other -> [{:check_failed, name}]
    end
  catch
    _kind, _reason -> [{:check_failed, name}]
  end

  # The name of a struct, when it is written as the name of a module is.
  defp alias_name(module) when is_atom(module) do
    name = inspect(module)
    if String.match?(name, ~r/\A[A-Z]/) and byte_size(name) <= 100, do: name
  end

  defp alias_name(_module), do: nil

  # The elements of a list, and what stands after the last of them.
  defp apart([head | tail], elements), do: apart(tail, [head | elements])
  defp apart(tail, elements), do: {Enum.reverse(elements), tail}

  defp key?(key),
    do: is_number(key) or is_bitstring(key) or is_atom(key) or match?(%{__struct__: Symbol}, key)

  # A key of a map is a text of 1,024 bytes at the most, and a whole number of
  # as many bytes.
  defp long(key) when is_binary(key) and byte_size(key) > 1_024, do: [:long_map_key]

  defp long(key) when is_integer(key),
    do: if(abs(key) < Integer.pow(2, 8_192), do: [], else: [:long_map_key])

  defp long(_key), do: []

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
      Enum.all?(numbers, &(is_integer(&1) and (limits == nil or number(&1, limits) == []))) and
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

  defp weight(term, rules) when is_atom(term),
    do: parts(named(Atom.to_string(term), rules.names))

  defp weight(term, _rules) when is_binary(term), do: parts(term)

  defp weight(term, rules) when is_list(term) do
    {elements, _tail} = apart(term, [])
    1 + length(elements) + sum(elements, &weight(&1, rules))
  end

  defp weight(term, rules) when is_tuple(term),
    do: 1 + sum(Tuple.to_list(term), &weight(&1, rules))

  defp weight(%{__struct__: Symbol} = term, rules),
    do: if(symbol?(term), do: parts(named(term.name, rules.names)), else: 1)

  defp weight(%{__struct__: Range} = term, _rules),
    do: if(range?(term, nil), do: 4, else: 1)

  # A struct of the dialect counts as the map that it is, with every field
  # that it has.
  defp weight(%{__struct__: module} = term, rules) when is_map_key(rules.structs, module) do
    fields = Map.delete(term, :__struct__)
    3 + map_size(fields) + sum(Map.values(fields), &weight(&1, rules))
  end

  defp weight(%{__struct__: _any}, _rules), do: 1

  defp weight(term, rules) when is_map(term) do
    1 + sum(Map.keys(term), &weight(&1, rules)) + sum(Map.values(term), &weight(&1, rules))
  end

  defp weight(term, _rules) when is_integer(term), do: parts(term)
  defp weight(_term, _rules), do: 1

  # ------------------------------------------------------------ the value

  defp value(term, names) when is_atom(term), do: named(Atom.to_string(term), names)
  defp value(%{__struct__: Symbol, name: name}, names), do: named(name, names)
  defp value(%{__struct__: Range} = term, _names), do: term

  # A struct of the dialect keeps its fields, with their values as a script
  # has them.
  defp value(%{__struct__: module} = term, names) do
    term
    |> Map.to_list()
    |> Map.new(fn
      {:__struct__, ^module} -> {:__struct__, module}
      {field, value} -> {field, value(value, names)}
    end)
  end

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
