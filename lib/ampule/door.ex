defmodule Ampule.Door do
  @moduledoc false
  # The door: the one place through which a value passes on its way into a
  # script or out of one.
  #
  # ## In
  #
  # What the host hands to a script is data of the host, and a script may hold
  # plain data only. admit/3 lets through numbers, text, atoms, lists, tuples and
  # maps whose keys are numbers, atoms or text, and it refuses everything else:
  # process identifiers, references, ports, functions, lists that do not end in a
  # list, whole numbers over the limit, bitstrings that are not whole bytes, and
  # structs. On the way it
  #
  #   - puts every atom into its one form: the Elixir atom for a name in the
  #     vocabulary, a script atom for any other name, whichever of the two the
  #     host wrote;
  #   - copies a text that is a slice of a larger binary, which would stay in
  #     memory for as long as the script holds the slice;
  #   - counts the parts, and refuses a value of more parts than the limit.
  #
  # It makes the value anew as it goes, so what a script holds shares nothing
  # with what the host handed over except whole binaries.
  #
  # ## Out
  #
  # What a script hands to the host is measured by the counted walk before the
  # host sees it. A script can make a value that takes little memory and is huge
  # for whoever walks through all of it, and the host will: it compares the
  # value, sends it, stores it. out/2 refuses a value of more parts than the
  # limit, and one that holds a function value, which has no meaning outside of
  # its run. A script atom leaves as the %Ampule.Symbol{} that it is.
  #
  # Nothing in here raises, whatever it is given.

  import Bitwise, only: [bsl: 2, bsr: 2]

  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Walk

  @typedoc "Why a value of the host cannot go into a script."
  @type refusal ::
          :too_large
          | :whole_number_too_large
          | :bitstring
          | :improper_list
          | :map_key
          | :same_name_twice
          | :invalid_symbol
          | :invalid_range
          | :struct
          | :process_identifier
          | :reference
          | :port
          | :function
          | :other

  @doc ~S"""
  Lets a value of the host into a script.

  Gives the value in the form a script holds it in, and the number of its parts,
  or the reason why it cannot go in. `names` is the vocabulary by name, as
  `Ampule.Dialect.names/1` gives it.
  """
  @spec admit(term, %{String.t() => atom}, Limits.t()) ::
          {:ok, term, non_neg_integer} | {:error, refusal}
  def admit(term, names, %Limits{} = limits) when is_map(names) do
    cap = limits.value_parts
    {value, left} = enter(term, cap, {names, bsl(1, limits.integer_bits), limits.value_bytes})
    if left >= 0, do: {:ok, value, cap - left}, else: {:error, :too_large}
  catch
    {:refused, reason} -> {:error, reason}
  end

  @doc ~S"""
  A refusal in words, to follow "... cannot be handed to a script: ".
  """
  @spec words(refusal) :: String.t()
  def words(:too_large), do: "it is larger than the limits allow"
  def words(:whole_number_too_large), do: "it holds a whole number over the limit"
  def words(:bitstring), do: "it holds bits that are not whole bytes"
  def words(:improper_list), do: "it holds a list that does not end in a list"
  def words(:same_name_twice), do: "it holds a map in which one name is two keys"
  def words(:invalid_symbol), do: "it holds an Ampule.Symbol that is not a name"
  def words(:struct), do: "it holds a struct"

  def words(:invalid_range),
    do: "it holds a range that is not whole numbers within the limit with a step that is not 0"

  def words(:process_identifier), do: "it holds a process identifier"
  def words(:reference), do: "it holds a reference"
  def words(:port), do: "it holds a port"
  def words(:function), do: "it holds a function"
  def words(:other), do: "it holds something that is not data"

  def words(:map_key),
    do: "it holds a map with a key that is not a number, an atom or a text"

  @spec refuse(refusal) :: no_return
  defp refuse(reason), do: throw({:refused, reason})

  # Gives the value and what is left of the count. The count can go below zero
  # with the last part.
  defp enter(_term, left, _lim) when left <= 0, do: refuse(:too_large)

  defp enter(term, left, {_names, limit, _bytes}) when is_integer(term) do
    if term < limit and term > -limit,
      do: {term, left - 1},
      else: refuse(:whole_number_too_large)
  end

  defp enter(term, left, _lim) when is_float(term), do: {term, left - 1}

  defp enter(term, left, {_names, _limit, bytes}) when is_binary(term) do
    if byte_size(term) <= bytes,
      do: {whole(term), left - 1 - bsr(byte_size(term), 3)},
      else: refuse(:too_large)
  end

  defp enter(term, _left, _lim) when is_bitstring(term), do: refuse(:bitstring)

  defp enter(term, left, {names, _limit, _bytes}) when is_atom(term),
    do: named(Atom.to_string(term), left, names)

  defp enter([], left, _lim), do: {[], left - 1}

  defp enter([head | tail], left, lim) when is_list(tail) do
    {head, left} = enter(head, left - 1, lim)
    {tail, left} = enter(tail, left, lim)
    {[head | tail], left}
  end

  defp enter([_head | _tail], _left, _lim), do: refuse(:improper_list)

  defp enter(term, left, lim) when is_tuple(term) do
    # Every element is a part at least, so a tuple with more elements than are
    # left is refused before anything is made of it.
    if tuple_size(term) >= left, do: refuse(:too_large)
    {elements, left} = elements(term, 1, tuple_size(term), left - 1, lim)
    {:erlang.list_to_tuple(elements), left}
  end

  defp enter(%Symbol{name: name} = symbol, left, {names, _limit, _bytes}) do
    if map_size(symbol) == 2 and Symbol.name?(name),
      do: named(name, left, names),
      else: refuse(:invalid_symbol)
  end

  defp enter(%{__struct__: Symbol}, _left, _lim), do: refuse(:invalid_symbol)

  # A range is the one struct of Elixir that a script has.
  defp enter(%Range{first: first, last: last, step: step} = range, left, {_names, limit, _bytes}) do
    whole? = fn number -> is_integer(number) and number < limit and number > -limit end

    if map_size(range) == 4 and whole?.(first) and whole?.(last) and whole?.(step) and step != 0,
      do: {range, left - 4},
      else: refuse(:invalid_range)
  end

  defp enter(%{__struct__: Range}, _left, _lim), do: refuse(:invalid_range)

  defp enter(term, _left, _lim) when is_map(term) and is_map_key(term, :__struct__),
    do: refuse(:struct)

  defp enter(term, left, lim) when is_map(term) do
    if 2 * map_size(term) >= left, do: refuse(:too_large)
    {pairs, left} = entries(:maps.next(:maps.iterator(term)), left - 1, lim, [])
    map = :maps.from_list(pairs)

    # The atom :x and the script atom x are two keys for the host, and one name
    # for a script.
    if map_size(map) == map_size(term), do: {map, left}, else: refuse(:same_name_twice)
  end

  defp enter(term, _left, _lim) when is_pid(term), do: refuse(:process_identifier)
  defp enter(term, _left, _lim) when is_reference(term), do: refuse(:reference)
  defp enter(term, _left, _lim) when is_port(term), do: refuse(:port)
  defp enter(term, _left, _lim) when is_function(term), do: refuse(:function)
  defp enter(_term, _left, _lim), do: refuse(:other)

  # A name in its one form.
  defp named(name, left, names) do
    case names do
      %{^name => atom} -> {atom, left - 1}
      _script_atom -> {%Symbol{name: name}, left - 1 - bsr(byte_size(name), 3)}
    end
  end

  defp elements(_tuple, index, size, left, _lim) when index > size, do: {[], left}

  defp elements(tuple, index, size, left, lim) do
    {element, left} = enter(:erlang.element(index, tuple), left, lim)
    {rest, left} = elements(tuple, index + 1, size, left, lim)
    {[element | rest], left}
  end

  defp entries(:none, left, _lim, pairs), do: {pairs, left}

  defp entries({key, value, iterator}, left, lim, pairs) do
    if not (is_number(key) or is_bitstring(key) or is_atom(key) or is_struct(key, Symbol)),
      do: refuse(:map_key)

    {key, left} = enter(key, left, lim)
    {value, left} = enter(value, left, lim)
    entries(:maps.next(iterator), left, lim, [{key, value} | pairs])
  end

  # A text that is a slice of a larger binary keeps all of that binary in
  # memory. The script gets a copy of the slice.
  defp whole(text) do
    if :binary.referenced_byte_size(text) > byte_size(text),
      do: :binary.copy(text),
      else: text
  end

  @doc ~S"""
  Measures a value that a script hands to the host.

  Gives the number of its parts. Refuses a value of more than `cap` parts with
  `:too_large`, and one that holds a function value with `:sealed`.
  """
  @spec out(term, non_neg_integer) :: {:ok, non_neg_integer} | {:error, :too_large | :sealed}
  def out(value, cap) when is_integer(cap) and cap >= 0 do
    case Walk.size(value, cap) do
      {:ok, parts} -> {:ok, parts}
      :over -> {:error, :too_large}
      :sealed -> {:error, :sealed}
    end
  end
end
