defmodule Ampule.Walk do
  @moduledoc false
  # The counted walk: work on a whole value, done part by part.
  #
  # A script can build a value that takes little memory and is huge when somebody
  # walks through all of it. x = {x, x}, sixty times over, occupies 180 words and
  # has 2^60 parts. The BEAM's own ==, its ordering, its hashing of a map key and
  # its copying when a value is sent all walk through everything, and cannot be
  # interrupted. So no such operation is ever applied to a value of a script.
  # What has to look at a whole value does it here, counts every part it looks
  # at, and gives up when the count is used up.
  #
  # The parts of a value:
  #
  #   - a number, an atom: 1
  #   - a text, a script atom: 1, and 1 for every 8 bytes
  #   - a list: 1 for every element and 1 for its end, and the parts of the elements
  #   - a tuple: 1, and the parts of its elements
  #   - a map: 1, and the parts of its keys and its values
  #   - a function value: 1, and the parts of the variables it keeps
  #   - a regular expression: 1, and 1 for every 8 bytes of its pattern
  #   - a range: 4
  #   - a struct of the host: what the map has that it is, which is 3 and, for
  #     every field, 1 and the parts of its value

  import Bitwise, only: [bsr: 2]

  alias Ampule.Function
  alias Ampule.Pattern
  alias Ampule.Symbol

  @typedoc "How numbers are compared: `:loose` as `==` does, `:strict` as a pattern does."
  @type mode :: :loose | :strict

  @doc ~S"""
  Whether a value can be a key of a map: a number, an atom or a text.
  """
  defguard is_key(value)
           when is_number(value) or is_binary(value) or is_atom(value) or
                  (is_map(value) and is_map_key(value, :__struct__) and
                     :erlang.map_get(:__struct__, value) == Symbol)

  @doc ~S"""
  Whether a value is a map of a script, and not one of the sealed values that are
  maps underneath.
  """
  defguard is_plain_map(value) when is_map(value) and not is_map_key(value, :__struct__)

  @doc ~S"""
  Whether a value is a struct of the host that a dialect shares with its scripts.

  A script holds five kinds of maps that have the key `:__struct__`: a script
  atom, a range, a function value, a regular expression, and the structs of the
  host. Only the door and the struct syntax make one of the last kind, and both
  make it of a struct that the dialect exposes.
  """
  defguard is_exposed(value)
           when is_map(value) and is_map_key(value, :__struct__) and
                  :erlang.map_get(:__struct__, value) != Symbol and
                  :erlang.map_get(:__struct__, value) != Range and
                  :erlang.map_get(:__struct__, value) != Function and
                  :erlang.map_get(:__struct__, value) != Pattern

  @doc ~S"""
  What looking a key up in a map costs beyond a step: the map compares or hashes
  the bytes of a text.
  """
  @spec key_cost(term) :: non_neg_integer
  def key_cost(key) when is_binary(key), do: bsr(byte_size(key), 4)
  def key_cost(%Symbol{name: name}) when is_binary(name), do: bsr(byte_size(name), 4)
  def key_cost(_key), do: 0

  @doc ~S"""
  Compares two values, looking at `parts` parts at most.

  Gives whether they are equal and how many parts are left, or `:over` when the
  count was used up before the answer was known. With `:loose` a whole number
  equals the float of the same value, as with `==`. With `:strict` it does not.
  """
  @spec equal(term, term, integer, mode) :: {boolean, integer} | :over
  def equal(_a, _b, left, _mode) when left <= 0, do: :over

  def equal(a, b, left, :loose) when is_number(a) and is_number(b), do: {a == b, left - 1}
  def equal(a, b, left, :strict) when is_number(a) and is_number(b), do: {a === b, left - 1}

  def equal(a, b, left, _mode) when is_binary(a) and is_binary(b), do: same_bytes(a, b, left)

  def equal([], [], left, _mode), do: {true, left - 1}

  def equal([a | as], [b | bs], left, mode) do
    case equal(a, b, left - 1, mode) do
      {true, left} -> equal(as, bs, left, mode)
      stop -> stop
    end
  end

  def equal(a, b, left, mode) when is_tuple(a) and is_tuple(b) do
    if tuple_size(a) == tuple_size(b),
      do: equal_elements(a, b, 1, tuple_size(a), left - 1, mode),
      else: {false, left - 1}
  end

  def equal(%Symbol{name: a}, %Symbol{name: b}, left, _mode) when is_binary(a) and is_binary(b),
    do: same_bytes(a, b, left)

  # Two function values are equal when the same fn made them and they keep
  # equal variables.
  def equal(%Function{} = a, %Function{} = b, left, mode) do
    if a.index == b.index and map_size(a.env) == map_size(b.env),
      do: equal_entries(:maps.next(:maps.iterator(a.env)), b.env, left - 1, mode),
      else: {false, left - 1}
  end

  # Two regular expressions are equal when they are written in the same way.
  def equal(%Pattern{} = a, %Pattern{} = b, left, _mode) do
    case same_bytes(a.source, b.source, left) do
      {true, left} -> {a.modifiers == b.modifiers, left}
      stop -> stop
    end
  end

  def equal(
        %Range{first: first, last: last, step: step},
        %Range{first: other_first, last: other_last, step: other_step},
        left,
        _mode
      ),
      do: {first == other_first and last == other_last and step == other_step, left - 1}

  # Two structs of the host are equal when they are of the same struct and
  # their fields are equal: the name of the struct is one of the entries.
  def equal(a, b, left, mode)
      when (is_plain_map(a) and is_plain_map(b)) or (is_exposed(a) and is_exposed(b)) do
    if map_size(a) == map_size(b),
      do: equal_entries(:maps.next(:maps.iterator(a)), b, left - 1, mode),
      else: {false, left - 1}
  end

  def equal(a, b, left, _mode) when is_atom(a) and is_atom(b), do: {a === b, left - 1}

  # Two values of different kinds.
  def equal(_a, _b, left, _mode), do: {false, left - 1}

  # Two texts of different sizes are different without a look at their bytes.
  defp same_bytes(a, b, left) do
    after_it = left - 1 - bsr(byte_size(a), 3)

    cond do
      byte_size(a) != byte_size(b) -> {false, left - 1}
      after_it < 0 -> :over
      true -> {a == b, after_it}
    end
  end

  defp equal_elements(_a, _b, index, size, left, _mode) when index > size, do: {true, left}

  defp equal_elements(a, b, index, size, left, mode) do
    case equal(:erlang.element(index, a), :erlang.element(index, b), left, mode) do
      {true, left} -> equal_elements(a, b, index + 1, size, left, mode)
      stop -> stop
    end
  end

  # The entries of one map against another map of the same size. A key is looked
  # up as it is: 1 and 1.0 are two keys, as in Elixir.
  defp equal_entries(:none, _other, left, _mode), do: {true, left}
  defp equal_entries(_next, _other, left, _mode) when left <= 0, do: :over

  defp equal_entries({key, value, iterator}, other, left, mode) do
    case other do
      %{^key => other_value} ->
        case equal(value, other_value, left - 1 - key_cost(key), mode) do
          {true, left} -> equal_entries(:maps.next(iterator), other, left, mode)
          stop -> stop
        end

      _missing ->
        {false, left - 1}
    end
  end

  @doc ~S"""
  Counts the parts of a value, up to `cap`.

  Gives `:over` for a value of more parts, without walking further than that, and
  `:sealed` for a value with a function value or a regular expression in it,
  which have no meaning outside of their run.
  """
  @spec size(term, non_neg_integer) :: {:ok, non_neg_integer} | :over | :sealed
  def size(value, cap) when is_integer(cap) and cap >= 0 do
    case measure(value, cap) do
      left when is_integer(left) and left >= 0 -> {:ok, cap - left}
      left when is_integer(left) -> :over
      stop -> stop
    end
  end

  # Gives what is left of the count, which is below zero when the last part was
  # larger than what was left.
  defp measure(_value, left) when left <= 0, do: :over
  defp measure(value, left) when is_binary(value), do: left - 1 - bsr(byte_size(value), 3)
  defp measure([], left), do: left - 1

  defp measure([head | tail], left) do
    case measure(head, left - 1) do
      left when is_integer(left) -> measure(tail, left)
      stop -> stop
    end
  end

  defp measure(value, left) when is_tuple(value),
    do: measure_elements(value, 1, tuple_size(value), left - 1)

  defp measure(%Symbol{name: name}, left) when is_binary(name),
    do: left - 1 - bsr(byte_size(name), 3)

  defp measure(%Range{}, left), do: left - 4

  defp measure(value, left) when is_plain_map(value) or is_exposed(value),
    do: measure_entries(:maps.next(:maps.iterator(value)), left - 1)

  defp measure(value, _left) when is_map(value), do: :sealed
  defp measure(_value, left), do: left - 1

  defp measure_elements(_tuple, index, size, left) when index > size, do: left

  defp measure_elements(tuple, index, size, left) do
    case measure(:erlang.element(index, tuple), left) do
      left when is_integer(left) -> measure_elements(tuple, index + 1, size, left)
      stop -> stop
    end
  end

  defp measure_entries(:none, left), do: left

  defp measure_entries({key, value, iterator}, left) do
    with left when is_integer(left) <- measure(key, left),
         left when is_integer(left) <- measure(value, left) do
      measure_entries(:maps.next(iterator), left)
    end
  end

  @doc ~S"""
  The number of elements of a list, counted up to `cap`. Gives `:over` for a
  longer list, and for something that is not a list.
  """
  @spec count(term, non_neg_integer) :: {:ok, non_neg_integer} | :over
  def count(list, cap) when is_integer(cap) and cap >= 0, do: count(list, cap, 0)

  defp count([], _cap, count), do: {:ok, count}
  defp count([_head | tail], cap, count) when count < cap, do: count(tail, cap, count + 1)
  defp count(_other, _cap, _count), do: :over
end
