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
  #   - a whole number that fills more than a word of the machine: 1, and 1 for
  #     every 8 bytes
  #   - a text, a script atom: 1, and 1 for every 8 bytes
  #   - a list: 1 for every element and 1 for its end, and the parts of the elements
  #   - a tuple: 1, and the parts of its elements
  #   - a map: 1, and the parts of its keys and its values
  #   - a function value: 1, and the parts of the variables it keeps
  #   - a regular expression: 1, and 1 for every 8 bytes of its pattern
  #   - a range: 1, and the parts of its three whole numbers, which is 4 unless
  #     one of them fills more than a word of the machine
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

  # The longest key that a map can have: a text of that many bytes, and a whole
  # number of eight times as many bits. The longest name of an atom has 1,020
  # bytes.
  @key_bytes 1_024
  @key_top Bitwise.bsl(1, 8 * @key_bytes) - 1

  @doc ~S"""
  Whether a value can be put into a map as its key: a key (see `is_key/1`) of
  1,024 bytes at the most.

  When the BEAM puts a new key into a large map, and the place for it holds one
  other key, it hashes that other key again, whatever its size. Beside a text of
  a megabyte every such key took 195 µs to put, and nothing of that shows in
  the key that is put. So a map has no such key: a look for one finds nothing,
  and putting one there is the error `:not_a_key`.
  """
  defguard is_entry_key(value)
           when is_float(value) or is_atom(value) or
                  (is_integer(value) and value <= @key_top and value >= -@key_top) or
                  (is_binary(value) and byte_size(value) <= @key_bytes) or
                  (is_map(value) and is_map_key(value, :__struct__) and
                     :erlang.map_get(:__struct__, value) == Symbol)

  @doc "The bytes that a key of a map has at the most."
  @spec key_bytes() :: pos_integer
  def key_bytes, do: @key_bytes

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

  # The largest whole number of one word of the machine.
  @word 0xFFFFFFFFFFFFFFFF

  @doc ~S"""
  The parts of a whole number: 1, and 1 for every 8 bytes of one that fills more
  than a word of the machine.

  A number of 1,024 bits has 128 bytes. Counted as one part, 98,000 of them
  were a stored run of 12.8 MB, and with the largest numbers that a dialect
  can allow it would have been 64 times that.
  """
  @spec whole_parts(integer) :: pos_integer
  def whole_parts(number) when is_integer(number) and number <= @word and number >= -@word,
    do: 1

  def whole_parts(number) when is_integer(number) do
    # The BEAM knows the size of a number written out without counting: its
    # bytes and 4 more, or 7 more for one of over 255 bytes.
    case :erlang.external_size(number) do
      size when size <= 259 -> 1 + bsr(size - 4, 3)
      size -> 1 + bsr(size - 7, 3)
    end
  end

  # The largest whole number that the BEAM keeps in the place of a value.
  @small 0x7FFFFFFFFFFFFFF

  @doc ~S"""
  Whether a whole number is small: one of fewer than 60 bits, which the BEAM
  keeps in the place of a value. Work on such a number is no work on memory,
  and a guard asks nothing about a number sooner than this.
  """
  defguard is_small(number) when is_integer(number) and number <= @small and number >= -@small

  @doc ~S"""
  The bytes of a whole number: 8 for one that fits in a word of the machine,
  and its own bytes for a larger one. The BEAM knows them without counting.
  """
  @spec whole_bytes(integer) :: pos_integer
  def whole_bytes(number) when is_small(number), do: 8

  def whole_bytes(number) when is_integer(number) do
    # Written out, a number has its bytes and 4 more, or 7 more when it has
    # over 255 bytes. The BEAM knows that size without counting: asking for it
    # takes 10 ns, which is what comparing two such numbers takes.
    case :erlang.external_size(number) do
      size when size <= 12 -> 8
      size when size <= 259 -> size - 4
      size -> size - 7
    end
  end

  # The bytes of a whole number of 1,024 bits. Work on a number of that size
  # or less costs nothing beyond its step, whatever the limit for numbers is.
  @plain 128

  @doc ~S"""
  What work that goes through a whole number once costs beyond a step, as
  taking its sign away does: a step for every 128 bytes of a number of more
  than 1,024 bits, and nothing for a smaller one.

  The limit `:integer_bits` can be 64 times what it is by default, and work on
  a number takes the time that its size says. A number of 65,536 bits has 8 KB:
  the BEAM adds two of them in a microsecond, multiplies two of half that size
  in 62 µs, and divides one by a number of 9 bytes in 950 µs. At a step each,
  a run did such work at 15 µs a step. Measured, the costs here keep it under
  0.15 µs a step for numbers of every size.

  A script that only has numbers of 1,024 bits or fewer pays nothing of this,
  with any limit.
  """
  @spec length_cost(integer) :: non_neg_integer
  def length_cost(number) when is_integer(number), do: long(whole_bytes(number))

  @doc "The same for `+` and `-`, by the longer of the two numbers."
  @spec sum_cost(integer, integer) :: non_neg_integer
  def sum_cost(a, b) when is_integer(a) and is_integer(b),
    do: long(max(whole_bytes(a), whole_bytes(b)))

  defp long(bytes) when bytes <= @plain, do: 0
  defp long(bytes), do: bsr(bytes, 7)

  @doc ~S"""
  What multiplying two whole numbers costs beyond a step, when one of them has
  more than 1,024 bits: what `length_cost/1` says for the longer one, and a
  step for every 8,192 in the product of their sizes in bytes.

  The BEAM takes 0.02 ns for each of those at the most, which is with a long
  number and a short one. Two long ones take it less.
  """
  @spec product_cost(integer, integer) :: non_neg_integer
  def product_cost(a, b) when is_integer(a) and is_integer(b) do
    one = whole_bytes(a)
    other = whole_bytes(b)

    case long(max(one, other)) do
      0 -> 0
      length -> length + bsr(one * other, 13)
    end
  end

  @doc ~S"""
  What `div` and `rem` cost beyond a step, when the number that is divided
  has more than 1,024 bits: what `length_cost/1` says for it, and a step for
  every 4,096 in the product of its size and the size of the quotient, both in
  bytes. The quotient has the bytes that the first number has more than the
  second, and one.

  The BEAM takes up to 0.04 ns for each of those. That is with a second number
  that is nearly as long as the first. A second number of 2 to 7 words takes
  it 0.014 ns, however short the number is: the time follows the square of the
  first number then. The BEAM divides faster by a second number between those,
  of 8 words and more, and that costs the same here: one cost holds for all
  of them, and the slowest sets it. Only a second number of one word is divided
  by in one go through the first, and costs by its length alone.
  """
  @spec quotient_cost(integer, integer) :: non_neg_integer
  def quotient_cost(a, b) when is_small(a) and is_integer(b), do: 0

  def quotient_cost(a, b) when is_integer(a) and is_integer(b),
    do: quotient(whole_bytes(a), whole_bytes(b))

  @doc ~S"""
  What counting the numbers of a range costs beyond a step, and asking whether
  a number is one of them. Both divide the length of the range by its step, so
  it is what `quotient_cost/2` says for the longer end of the range and the
  step.
  """
  @spec range_cost(integer, integer, integer) :: non_neg_integer
  def range_cost(first, last, step) when is_small(first) and is_small(last) and is_integer(step),
    do: 0

  def range_cost(first, last, step) when is_integer(first) and is_integer(last),
    do: quotient(max(whole_bytes(first), whole_bytes(last)), whole_bytes(step))

  defp quotient(bytes, _other) when bytes <= @plain, do: 0
  defp quotient(bytes, 8), do: bsr(bytes, 7)

  defp quotient(bytes, other),
    do: bsr(bytes, 7) + 1 + bsr(bytes * (max(bytes - other, 0) + 1), 12)

  @doc ~S"""
  The parts of a range: 1, and the parts of its three whole numbers. That is 4
  for a range of numbers that each fill no more than a word of the machine.

  A range was 4 parts whatever its numbers were. With numbers of 32,768 bits,
  which a dialect can allow, 19,000 ranges in a list were 95,517 parts, and a
  run that waited with them was 151 MB as a copy and 149 MB written out.
  """
  @spec range_parts(Range.t()) :: pos_integer
  def range_parts(%Range{first: first, last: last, step: step}),
    do: 1 + whole_parts(first) + whole_parts(last) + whole_parts(step)

  @doc ~S"""
  Whether a key is one that a map can be made slow with.

  A map of the BEAM finds a key in a few moves as long as its keys hash
  differently. Its hash is the same in every VM and has no secret in it, and
  texts can be written that all hash the same, as many as somebody wants: sixteen
  bytes are enough to steer both halves of what the hash works with. A map keeps
  such keys in one row, and looks through that row for each of them.

  That needs a key that fills more than one word of the machine. A whole number
  of 64 bits, a float, an atom and a text of 8 bytes at most go into the hash as
  one word, and for those only a search through 2^64 values finds keys that
  hash the same.
  """
  defguard is_long_key(key)
           when (is_binary(key) and byte_size(key) > 8) or
                  (is_integer(key) and (key > @word or key < -@word)) or
                  (is_map(key) and is_map_key(key, :__struct__) and
                     :erlang.map_get(:__struct__, key) == Symbol and
                     is_binary(:erlang.map_get(:name, key)) and
                     byte_size(:erlang.map_get(:name, key)) > 8)

  @doc ~S"""
  What looking a key up in a map of that many entries costs beyond a step, and
  what putting it there or taking it out costs.

  It is `key_cost/1` for a key that fits in a word of the machine, and in a map
  of less than 64 entries. A longer key in a larger map costs what the map has
  to do when all of its keys hash the same (see `is_long_key/1`): it compares the
  key with each of them. That is a step for every 16 entries, and as much again
  for every 512 bytes of the key, since two texts are compared as far as they
  are the same. Measured, a map compares a key of 16 bytes with 16 others in
  about 130 ns, and one of a kilobyte with 16 others that start the same in
  about 520 ns.
  """
  @spec key_cost(term, non_neg_integer) :: non_neg_integer
  def key_cost(key, entries) when is_integer(entries) and entries < 64, do: key_cost(key)

  def key_cost(key, entries) when is_binary(key) and byte_size(key) > 8,
    do: bsr(byte_size(key), 4) + crowd(entries, byte_size(key))

  def key_cost(%Symbol{name: name}, entries) when is_binary(name) and byte_size(name) > 8,
    do: bsr(byte_size(name), 4) + crowd(entries, byte_size(name))

  def key_cost(key, entries) when is_integer(key) and (key > @word or key < -@word),
    do: crowd(entries, 0)

  def key_cost(key, _entries), do: key_cost(key)

  defp crowd(entries, bytes), do: bsr(entries, 4) + bsr(entries * bytes, 13)

  @doc ~S"""
  What putting a key into a map costs beyond a step, whether the map has the
  key or not: what `key_cost/2` says for the bytes of the key, twice what it
  says for the entries of the map, and more for the 33rd key of a map.

  A map that is changed is looked through as for a look, and the keys that
  were looked through are copied: measured, that takes twice as long.

  The BEAM keeps a map of up to 32 entries as a row of keys in their order, and
  a larger one as a tree by the hashes of its keys. So with its 33rd key a map
  is made anew, for which every key is hashed, and that costs what
  `remake_cost/1` says.
  """
  @spec put_cost(term, map) :: non_neg_integer
  def put_cost(key, map) when map_size(map) == 32 and not is_map_key(map, key),
    do: key_cost(key) + remake_cost(map)

  def put_cost(key, map) when is_map(map), do: change_cost(key, map_size(map))

  @doc ~S"""
  What taking a key out of a map costs beyond a step: what putting it there
  costs (see `put_cost/2`), and more when the map has 33 entries and goes back
  to 32. Then the BEAM makes it anew as a row, for which it compares the keys
  with each other.
  """
  @spec delete_cost(term, map) :: non_neg_integer
  def delete_cost(key, map) when map_size(map) == 33 and is_map_key(map, key),
    do: key_cost(key) + remake_cost(map)

  def delete_cost(key, map) when is_map(map), do: change_cost(key, map_size(map))

  defp change_cost(key, entries), do: 2 * key_cost(key, entries) - key_cost(key)

  @doc ~S"""
  What it costs when the BEAM makes a map anew in its other form: a step for
  every key, and what `key_cost/1` says for each of them. It goes through the
  keys of the map, so it is for a map of few entries, or for one that the
  caller goes through anyway.
  """
  @spec remake_cost(map) :: non_neg_integer
  def remake_cost(map) when is_map(map),
    do: :maps.fold(fn key, _value, cost -> cost + 1 + key_cost(key) end, 0, map)

  @doc ~S"""
  Compares two values, looking at `parts` parts at most.

  Gives whether they are equal and how many parts are left, or `:over` when the
  count was used up before the answer was known. With `:loose` a whole number
  equals the float of the same value, as with `==`. With `:strict` it does not.
  """
  @spec equal(term, term, integer, mode) :: {boolean, integer} | :over
  def equal(_a, _b, left, _mode) when left <= 0, do: :over

  def equal(a, b, left, _mode)
      when is_integer(a) and is_integer(b) and (a > @word or a < -@word),
      do: {a == b, left - whole_parts(a)}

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
      do: equal_entries(first_entry(a.env), first_entry(b.env), left - 1, mode, 0),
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
        %Range{first: first, last: last, step: step} = range,
        %Range{first: other_first, last: other_last, step: other_step},
        left,
        _mode
      ),
      do:
        {first == other_first and last == other_last and step == other_step,
         left - range_parts(range) + 3}

  # Two structs of the host are equal when they are of the same struct and
  # their fields are equal: the name of the struct is one of the entries.
  def equal(a, b, left, mode)
      when (is_plain_map(a) and is_plain_map(b)) or (is_exposed(a) and is_exposed(b)) do
    if map_size(a) == map_size(b),
      do: equal_entries(first_entry(a), first_entry(b), left - 1, mode, row_fee(a)),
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

  # The entries of two maps of the same size, side by side. Two maps with the
  # same keys hand their entries out in the same order: the BEAM keeps a map in
  # one form for the keys that it has, whichever way it came to have them, and
  # its own == goes by that. So no key is looked up in the other map, which a
  # map with keys that hash the same would make slow (see is_long_key/1). A key
  # is compared as it is: 1 and 1.0 are two keys, as in Elixir.
  #
  # The BEAM hands out the keys of a large map that hash the same all at once:
  # the look that comes to such a row is work for every key of it, which took
  # 1.6 ms for a row of 65,536 where it takes under a microsecond otherwise.
  # Only long keys can be made to hash the same (see is_long_key/1). So a walk
  # through two large maps pays for the rows when it comes to the first long
  # key: fee is a part for every eight entries, and is paid once.
  defp first_entry(map), do: :maps.next(:maps.iterator(map))

  defp row_fee(map) when map_size(map) > 32, do: bsr(map_size(map), 3)
  defp row_fee(_map), do: 0

  defp equal_entries(:none, :none, left, _mode, _fee), do: {true, left}
  defp equal_entries(_next, _other, left, _mode, _fee) when left <= 0, do: :over

  defp equal_entries({key, _, _} = next, {other_key, _, _} = other, left, mode, fee)
       when fee > 0 and (is_long_key(key) or is_long_key(other_key)),
       do: equal_entries(next, other, left - fee, mode, 0)

  defp equal_entries({key, value, iterator}, {other_key, other_value, other}, left, mode, fee) do
    with {true, left} <- equal(key, other_key, left, :strict),
         {true, left} <- equal(value, other_value, left, mode) do
      equal_entries(:maps.next(iterator), :maps.next(other), left, mode, fee)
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

  defp measure(%Range{} = range, left), do: left - range_parts(range)

  defp measure(value, left) when is_plain_map(value) or is_exposed(value),
    do: measure_entries(:maps.next(:maps.iterator(value)), left - 1)

  defp measure(value, _left) when is_map(value), do: :sealed

  defp measure(value, left) when is_integer(value) and (value > @word or value < -@word),
    do: left - whole_parts(value)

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
