defmodule Ampule.Library.Internal do
  @moduledoc false
  # What the functions of the library that are written in the language of
  # scripts call, and a script cannot: a script writes these as a module named
  # Ampule, which it does not have.
  #
  # A stored program can name them all the same, so each of them checks what it
  # is given, like any function of the library.

  import Ampule.Walk, only: [is_entry_key: 1]

  alias Ampule.Library
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Walk

  @functions [
    {"list", 2},
    {"items", 2},
    {"some", 2},
    {"range?", 1},
    {"concat", 2},
    {"groups", 1},
    {"sort", 2},
    {"sort_keyed", 1},
    {"sort_keyed", 2},
    {"refuse", 3},
    {"string_replace", 3},
    {"string_split", 3}
  ]

  # The search for a regular expression in pieces, and what is made of what it
  # finds: Ampule.Library.Regex has them.
  @regex Library.Regex.__internal__()

  @functions @functions ++ for({name, arity} <- @regex, do: {Atom.to_string(name), arity})

  @regex_names Map.new(@regex, fn {name, _arity} -> {name, true} end)

  @doc false
  @spec __library__() :: %{functions: [{String.t(), non_neg_integer}]}
  def __library__, do: %{functions: @functions}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  # The list that a function of Enum walks through. The second argument is the
  # name of that function, for the message about something that is no list.
  def call(:list, [enumerable, name], limits) when is_binary(name),
    do: Tools.list(enumerable, name, limits)

  # The same for a function that makes something of every element: more
  # elements than a call can make are refused before the first of them is
  # worked on.
  def call(:items, [enumerable, name], limits) when is_binary(name) do
    with {:ok, list, _count, cost} <- Tools.items(enumerable, name, limits), do: {:ok, list, cost}
  end

  # The same for a function that needs one element at least.
  def call(:some, [enumerable, name], limits) when is_binary(name) do
    case Tools.list(enumerable, name, limits) do
      {:ok, [], _cost} ->
        needs = "a list, a map or a range that is not empty"
        {:error, :bad_argument, [name, needs, enumerable]}

      other ->
        other
    end
  end

  def call(:range?, [value], _limits), do: {:ok, is_struct(value, Range)}

  # What Enum.flat_map/2 gives: the lists that its function made, as one.
  def call(:concat, [lists, name], limits) when is_list(lists) and is_binary(name),
    do: Library.Enum.concat(lists, name, limits)

  # What Enum.group_by/3 gives. It hands over pairs of a key and a value with
  # the last element first, so every list comes out in the order of the elements.
  #
  # The long keys are gathered by putting them in order, which keeps the pairs
  # of one key in the order they came in: see Tools.long_keys/2.
  def call(:groups, [pairs], limits) when is_list(pairs) do
    with {:ok, count} <- Tools.count(pairs, "Enum.group_by", limits),
         {:ok, extra} <- group_keys(pairs, 0),
         {short, long, longs, bytes} = Tools.long_keys(pairs, :pairs),
         cost = 6 * count + extra + Tools.order_cost(longs, bytes),
         :ok <- Tools.work("Enum.group_by", cost, limits) do
      groups =
        :lists.foldl(
          fn {key, value}, groups -> Map.update(groups, key, [value], &[value | &1]) end,
          %{},
          short
        )

      sorted = :lists.keysort(1, long) |> Tools.gathered_runs() |> :maps.from_list()
      {:ok, :maps.merge(groups, sorted), cost}
    end
  end

  # Enum.sort/2 with something that is not a function.
  def call(:sort, [enumerable, order], limits) do
    case Tools.name(order) do
      "asc" ->
        Library.Enum.sort(enumerable, :asc, limits)

      "desc" ->
        Library.Enum.sort(enumerable, :desc, limits)

      _other ->
        needs = "a function with two parameters, :asc or :desc as its second argument"
        {:error, :bad_argument, ["Enum.sort", needs, order]}
    end
  end

  # What Enum.sort_by/3 gives. It hands over pairs of what its function made
  # and the element, with the last element first.
  def call(:sort_keyed, [pairs], limits) when is_list(pairs), do: sort_keyed(pairs, :asc, limits)

  def call(:sort_keyed, [pairs, order], limits) when is_list(pairs) do
    case Tools.name(order) do
      "asc" ->
        sort_keyed(pairs, :asc, limits)

      "desc" ->
        sort_keyed(pairs, :desc, limits)

      _other ->
        {:error, :bad_argument, ["Enum.sort_by", ":asc or :desc as its third argument", order]}
    end
  end

  # The error for a value that a function of the library cannot work on, when
  # the function finds that out in the middle of its work: what a function that
  # it was given gave back. The words are those of Tools.refuse/3.
  def call(:refuse, [name, needs, value], _limits) when is_binary(name) and is_binary(needs),
    do: {:error, :bad_argument, [name, needs, value]}

  # String.replace/3 and String.split/3 with a pattern that is a text.
  def call(:string_replace, arguments, limits),
    do: Library.String.call(:replace, arguments, limits)

  def call(:string_split, arguments, limits), do: Library.String.call(:split, arguments, limits)

  def call(name, arguments, limits) when is_map_key(@regex_names, name),
    do: Library.Regex.internal(name, arguments, limits)

  def call(name, arguments, _limits),
    do: {:error, :bad_argument, ["Ampule.#{name}", "other arguments than these", arguments]}

  defp group_keys([], cost), do: {:ok, cost}

  defp group_keys([{key, _value} | rest], cost) when is_entry_key(key),
    do: group_keys(rest, cost + Walk.key_cost(key))

  defp group_keys([{key, _value} | _rest], _cost), do: {:error, :not_a_key, [key]}

  defp group_keys([other | _rest], _cost),
    do: {:error, :bad_argument, ["Ampule.groups", "pairs of a key and a value", other]}

  # Elements of which the function made the same stay in their order, whichever
  # way the others go. Sorting by the first part of a pair keeps the order of
  # equal ones, so the pairs are turned around before it for one direction and
  # after it for the other.
  defp sort_keyed(pairs, order, limits) do
    with {:ok, count} <- Tools.count(pairs, "Enum.sort_by", limits),
         {:ok, keys} <- sort_keys(pairs, []),
         {:ok, bytes} <- Tools.ordered(keys),
         cost = count + Tools.order_cost(count, bytes),
         :ok <- Tools.work("Enum.sort_by", cost, limits) do
      sorted =
        case order do
          :asc -> :lists.keysort(1, :lists.reverse(pairs))
          :desc -> :lists.reverse(:lists.keysort(1, pairs))
        end

      {:ok, for({_key, element} <- sorted, do: element), cost}
    end
  end

  defp sort_keys([], keys), do: {:ok, keys}
  defp sort_keys([{key, _element} | rest], keys), do: sort_keys(rest, [key | keys])

  defp sort_keys([other | _rest], _keys),
    do: {:error, :bad_argument, ["Ampule.sort_keyed", "pairs of a key and an element", other]}
end
