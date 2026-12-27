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
  # structs that the dialect does not expose. On the way it
  #
  #   - puts every atom into its one form: the Elixir atom for a name in the
  #     vocabulary, a script atom for any other name, whichever of the two the
  #     host wrote;
  #   - copies a text that is a slice of a larger binary, which would stay in
  #     memory for as long as the script holds the slice;
  #   - counts the parts, and refuses a value of more parts than the limit;
  #   - holds every struct against what the dialect says about it: it has the
  #     fields of its defstruct and no other, everything in it passes the door,
  #     and the check of the host accepts it. A struct that host code made is
  #     checked like one that a script made, so that a wrong one cannot pass
  #     through a script and come back to host code as if it were valid.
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

  import Ampule.Walk, only: [is_entry_key: 1]
  import Bitwise, only: [bsl: 2, bsr: 2]

  alias Ampule.Exposed
  alias Ampule.Limits
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Walk

  @typedoc "Why a value of the host cannot go into a script."
  @type refusal ::
          :too_large
          | :whole_number_too_large
          | :bitstring
          | :improper_list
          | :map_key
          | :long_map_key
          | :same_name_twice
          | :invalid_symbol
          | :invalid_range
          | {:struct, name :: String.t() | nil}
          | :process_identifier
          | :reference
          | :port
          | :function
          | :other
          | {:invalid_struct, name :: String.t(), what :: String.t()}
          | {:check_failed, name :: String.t(), Report.host()}
          | {:unknown_atom, name :: String.t(), atom :: String.t() | nil}

  @doc ~S"""
  Lets a value of the host into a script.

  Gives the value in the form a script holds it in, and the number of its parts,
  or the reason why it cannot go in. `names` is what the dialect shares with its
  scripts, as `Ampule.Dialect.shared/1` gives it: the vocabulary by name and the
  structs by module.

  An atom of the host that the vocabulary does not have becomes a script atom.
  Inside a struct it is refused instead: the host gets its structs back as it
  made them, and a struct with a script atom where the host wrote an atom would
  not be that. `inside` is the name of a struct that the value is a part of,
  for a value that is admitted on its own, such as the default of a field.
  """
  @spec admit(term, Exposed.shared(), Limits.t(), String.t() | nil) ::
          {:ok, term, non_neg_integer} | {:error, refusal}
  def admit(term, names, %Limits{} = limits, inside \\ nil) when is_map(names) do
    cap = limits.value_parts
    lim = {names, bsl(1, limits.integer_bits), limits.value_bytes, inside}
    {value, left} = enter(term, cap, lim)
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
  def words({:struct, nil}), do: "it holds a struct"

  def words({:struct, name}) when is_binary(name),
    do: "it holds a struct #{name}, which the dialect does not expose"

  def words(:invalid_range),
    do: "it holds a range that is not whole numbers within the limit with a step that is not 0"

  def words(:process_identifier), do: "it holds a process identifier"
  def words(:reference), do: "it holds a reference"
  def words(:port), do: "it holds a port"
  def words(:function), do: "it holds a function"
  def words(:other), do: "it holds something that is not data"

  def words(:map_key),
    do: "it holds a map with a key that is not a number, an atom or a text"

  def words(:long_map_key),
    do: "it holds a map with a key of more than #{Walk.key_bytes()} bytes"

  def words({:invalid_struct, name, what}) when is_binary(name) and is_binary(what),
    do: "it holds a #{name} #{what}"

  def words({:check_failed, name, _host}) when is_binary(name),
    do: "it holds a #{name} whose check failed inside the host application"

  def words({:unknown_atom, name, atom}) when is_binary(name) and is_binary(atom) do
    "it holds a #{name} with the atom #{atom}, which the vocabulary of the dialect does not have"
  end

  def words({:unknown_atom, name, nil}) when is_binary(name) do
    "it holds a #{name} with an atom that the vocabulary of the dialect does not have, " <>
      "in a field that scripts do not see"
  end

  @doc ~S"""
  A refusal for the developer of the host: what was refused, why, and, when
  code of the host failed over it, what that code raised.
  """
  @spec host(refusal, String.t()) :: Report.host()
  def host({:check_failed, _name, %{message: message, stack: stack}} = refusal, what),
    do: %{message: "#{what}: #{words(refusal)}: #{message}", stack: stack}

  def host(refusal, what), do: %{message: "#{what}: #{words(refusal)}", stack: []}

  @spec refuse(refusal) :: no_return
  defp refuse(reason), do: throw({:refused, reason})

  # Gives the value and what is left of the count. The count can go below zero
  # with the last part.
  defp enter(_term, left, _lim) when left <= 0, do: refuse(:too_large)

  defp enter(term, left, {_names, limit, _bytes, _inside}) when is_integer(term) do
    if term < limit and term > -limit,
      do: {term, left - Walk.whole_parts(term)},
      else: refuse(:whole_number_too_large)
  end

  defp enter(term, left, _lim) when is_float(term), do: {term, left - 1}

  defp enter(term, left, {_names, _limit, bytes, _inside}) when is_binary(term) do
    if byte_size(term) <= bytes,
      do: {whole(term), left - 1 - bsr(byte_size(term), 3)},
      else: refuse(:too_large)
  end

  defp enter(term, _left, _lim) when is_bitstring(term), do: refuse(:bitstring)

  defp enter(term, left, {names, _limit, _bytes, inside}) when is_atom(term) do
    name = Atom.to_string(term)

    case names do
      %{^name => atom} ->
        {atom, left - 1}

      _unknown when is_binary(inside) ->
        refuse({:unknown_atom, inside, inspect(term, limit: 5, printable_limit: 60)})

      # Nothing of a field that scripts do not see is shown, in a message
      # either.
      _unknown when is_tuple(inside) ->
        refuse({:unknown_atom, elem(inside, 1), nil})

      _script_atom ->
        {%Symbol{name: name}, left - 1 - bsr(byte_size(name), 3)}
    end
  end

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

  defp enter(%Symbol{name: name} = symbol, left, {names, _limit, _bytes, _inside}) do
    if map_size(symbol) == 2 and Symbol.name?(name),
      do: named(name, left, names),
      else: refuse(:invalid_symbol)
  end

  defp enter(%{__struct__: Symbol}, _left, _lim), do: refuse(:invalid_symbol)

  # A range is the one struct of Elixir that a script has.
  defp enter(
         %Range{first: first, last: last, step: step} = range,
         left,
         {_names, limit, _bytes, _inside}
       ) do
    whole? = fn number -> is_integer(number) and number < limit and number > -limit end

    if map_size(range) == 4 and whole?.(first) and whole?.(last) and whole?.(step) and step != 0,
      do: {range, left - Walk.range_parts(range)},
      else: refuse(:invalid_range)
  end

  defp enter(%{__struct__: Range}, _left, _lim), do: refuse(:invalid_range)

  defp enter(term, left, {names, _limit, _bytes, _inside} = lim)
       when is_map(term) and is_map_key(term, :__struct__) do
    case Exposed.find(names, :erlang.map_get(:__struct__, term)) do
      nil -> refuse({:struct, struct_name(:erlang.map_get(:__struct__, term))})
      entry -> exposed(term, entry, left, lim)
    end
  end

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

  # The name of a struct, for the developer of the host, where it has one that
  # is written like the name of a module.
  defp struct_name(module) when is_atom(module) do
    case inspect(module) do
      <<first, _rest::binary>> = name when first in ?A..?Z and byte_size(name) <= 100 -> name
      _other -> nil
    end
  end

  defp struct_name(_other), do: nil

  # A struct that the dialect exposes. It counts as the map that it is.
  defp exposed(term, %{module: module, keys: keys, name: name} = entry, left, lim) do
    if 2 * map_size(term) >= left, do: refuse(:too_large)

    if map_size(term) > length(keys) + 1,
      do: refuse({:invalid_struct, name, other_field(:maps.next(:maps.iterator(term)), keys)})

    # What is inside the struct is what the host made, or it is refused.
    {fields, left} = fields(keys, term, entry, left - 3, lim, [])
    struct = :maps.from_list([{:__struct__, module} | fields])

    case Exposed.check(entry, struct) do
      :ok ->
        {struct, left}

      {:refused, message} ->
        refuse({:invalid_struct, name, "that its check refuses: " <> message})

      {:failed, host} ->
        refuse({:check_failed, name, host})
    end
  end

  defp fields([], _term, _entry, left, _lim, done), do: {done, left}

  defp fields([key | keys], term, entry, left, lim, done) do
    case term do
      %{^key => value} ->
        {value, left} = enter(value, left - 1, within(lim, key, entry))
        fields(keys, term, entry, left, lim, [{key, value} | done])

      _missing ->
        refuse({:invalid_struct, entry.name, missing(key, within(lim, key, entry))})
    end
  end

  # What is inside a struct is named with the struct in a message. What is
  # inside a field that scripts do not see is not shown at all, and neither is
  # the name of the field, however deep inside that field something is.
  defp within(lim, _key, _entry) when is_tuple(elem(lim, 3)), do: lim

  defp within(lim, key, %{name: name, readable: readable}) do
    if key in readable,
      do: put_elem(lim, 3, name),
      else: put_elem(lim, 3, {:hidden, name})
  end

  defp missing(key, lim) when is_binary(elem(lim, 3)), do: "without its field #{inspect(key)}"
  defp missing(_key, _lim), do: "without one of its fields"

  # The first key that is no field of the struct.
  defp other_field({key, _value, iterator}, keys) do
    if key == :__struct__ or key in keys,
      do: other_field(:maps.next(iterator), keys),
      else:
        "with a field #{inspect(key, limit: 5, printable_limit: 40)} that the struct does not have"
  end

  defp other_field(:none, _keys), do: "with a field that the struct does not have"

  # A name in its one form.
  defp named(name, left, names) do
    case names do
      %{^name => atom} -> {atom, left - 1}
      # The name is a text like any other: a slice is copied.
      _script_atom -> {%Symbol{name: whole(name)}, left - 1 - bsr(byte_size(name), 3)}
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
    # A map of a script has no key that is longer than this (see
    # Walk.is_entry_key/1).
    if not is_entry_key(key), do: refuse(:long_map_key)
    {value, left} = enter(value, left, lim)
    entries(:maps.next(iterator), left, lim, [{key, value} | pairs])
  end

  @doc ~S"""
  A value that leaves a script, with its texts made its own.

  A text that a script cut out of a larger one is a slice of it, and keeps all
  of the larger one in memory for as long as somebody holds the slice: a result
  of 65 bytes kept a megabyte in the host. So a text that is less than half of
  what it keeps is copied on the way out, and what the host holds of a run is
  no more than twice what it was handed.

  The value is one that `out/2` has measured, or that was measured as an
  argument: this goes through all of it.
  """
  @spec leave(term) :: term
  def leave(value), do: if(sliced?(value), do: own(value), else: value)

  defp sliced?(text) when is_binary(text),
    do: :binary.referenced_byte_size(text) > 2 * byte_size(text)

  defp sliced?([head | tail]), do: sliced?(head) or sliced?(tail)

  defp sliced?(tuple) when is_tuple(tuple),
    do: sliced_elements?(tuple, 1, tuple_size(tuple))

  # A script atom, a range and a struct of the host are maps as well.
  defp sliced?(map) when is_map(map), do: sliced_entries?(:maps.next(:maps.iterator(map)))
  defp sliced?(_other), do: false

  defp sliced_elements?(_tuple, index, size) when index > size, do: false

  defp sliced_elements?(tuple, index, size),
    do: sliced?(:erlang.element(index, tuple)) or sliced_elements?(tuple, index + 1, size)

  defp sliced_entries?(:none), do: false

  defp sliced_entries?({key, value, iterator}),
    do: sliced?(key) or sliced?(value) or sliced_entries?(:maps.next(iterator))

  defp own(text) when is_binary(text),
    do: if(sliced?(text), do: :binary.copy(text), else: text)

  defp own([head | tail]), do: [own(head) | own(tail)]
  defp own(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> own() |> List.to_tuple()
  defp own(map) when is_map(map), do: map |> :maps.to_list() |> own() |> :maps.from_list()
  defp own(other), do: other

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
