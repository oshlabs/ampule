defmodule Ampule.Library.Map do
  import Bitwise, only: [bsr: 2]
  import Ampule.Walk, only: [is_plain_map: 1, is_key: 1]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Walk

  @table [
    {:native, "new()", "An empty map.", [{"Map.new()", "%{}"}], "1"},
    {:native, "new(enumerable)",
     "A map of the pairs of a key and a value that a list has. Of two pairs with the same key the later one counts.",
     [{~S|Map.new([{"a", 1}, {"b", 2}, {"a", 3}])|, ~S|%{"a" => 3, "b" => 2}|}],
     "5 for every pair"},
    {:script, "new(enumerable, function)",
     "A map of the pairs of a key and a value that a function makes of the elements.",
     [
       {~S|Map.new(["a", "bb"], fn text -> {text, String.length(text)} end)|,
        ~S|%{"a" => 1, "bb" => 2}|}
     ]},
    {:native, "get(map, key, default \\\\ nil)",
     "The value that a map has for a key, or a default when it does not have the key.",
     [
       {~S|Map.get(%{"a" => 1}, "a")|, "1"},
       {~S|Map.get(%{"a" => 1}, "b")|, "nil"},
       {~S|Map.get(%{"a" => 1}, "b", 0)|, "0"}
     ], "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "fetch(map, key)",
     "`{:ok, value}` with the value that a map has for a key, or `:error` when it does not have the key. It tells a key that is not there from one whose value is `nil`.",
     [
       {~S|Map.fetch(%{"a" => nil}, "a")|, "{:ok, nil}"},
       {~S|Map.fetch(%{"a" => nil}, "b")|, ":error"}
     ], "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "fetch!(map, key)",
     "The value that a map has for a key. A key that is not there is an error.",
     [
       {~S|Map.fetch!(%{"a" => 1}, "a")|, "1"},
       {~S|Map.fetch!(%{"a" => 1}, "b")|, :error, ~S|the map %{"a" => 1} has no key "b"|}
     ], "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "has_key?(map, key)", "Whether a map has a key.",
     [{~S|Map.has_key?(%{"a" => 1}, "a")|, "true"}],
     "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "put(map, key, value)",
     "The map with a value for a key, whether it had the key or not.",
     [{~S|Map.put(%{"a" => 1}, "b", 2)|, ~S|%{"a" => 1, "b" => 2}|}],
     "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "put_new(map, key, value)",
     "The map with a value for a key that it did not have. A key that is there keeps its value.",
     [{~S|Map.put_new(%{"a" => 1}, "a", 2)|, ~S|%{"a" => 1}|}],
     "1, and 1 for every 16 bytes of a key that is a text"},
    {:native, "delete(map, key)", "The map without a key.",
     [{~S|Map.delete(%{"a" => 1, "b" => 2}, "a")|, ~S|%{"b" => 2}|}],
     "1, and 1 for every 16 bytes of a key that is a text"},
    {:script, "update(map, key, default, function)",
     "The map with what a function makes of the value of a key. A key that is not there gets the default, and the function is not called.",
     [
       {~S|Map.update(%{"hits" => 1}, "hits", 1, fn count -> count + 1 end)|, ~S|%{"hits" => 2}|},
       {~S|Map.update(%{}, "hits", 1, fn count -> count + 1 end)|, ~S|%{"hits" => 1}|}
     ]},
    {:script, "update!(map, key, function)",
     "The map with what a function makes of the value of a key. A key that is not there is an error.",
     [{~S|Map.update!(%{"hits" => 1}, "hits", fn count -> count + 1 end)|, ~S|%{"hits" => 2}|}]},
    {:native, "keys(map)", "The keys of a map as a list, in their order.",
     [{~S|Map.keys(%{"b" => 1, "a" => 2})|, ~S|["a", "b"]|}],
     "what putting the keys in order costs: about 1 for every key, times the number of times that the number of keys can be halved"},
    {:native, "values(map)", "The values of a map as a list, in the order of their keys.",
     [{~S|Map.values(%{"b" => 1, "a" => 2})|, "[2, 1]"}], "as `Map.keys/1`"},
    {:native, "to_list(map)",
     "The entries of a map as a list of pairs of a key and a value, in the order of the keys.",
     [{~S|Map.to_list(%{"b" => 1, "a" => 2})|, ~S|[{"a", 2}, {"b", 1}]|}], "as `Map.keys/1`"},
    {:native, "merge(map1, map2)",
     "The entries of two maps as one map. For a key that both have, the value of the second counts.",
     [{~S|Map.merge(%{"a" => 1, "b" => 2}, %{"b" => 3})|, ~S|%{"a" => 1, "b" => 3}|}],
     "1 for every 2 entries of both"},
    {:script, "merge(map1, map2, function)",
     "The entries of two maps as one map. For a key that both have, a function is called with the key and both values, and what it gives is the value.",
     [
       {~S|Map.merge(%{"a" => 1, "b" => 2}, %{"b" => 3}, fn _key, one, other -> one + other end)|,
        ~S|%{"a" => 1, "b" => 5}|}
     ]},
    {:native, "take(map, keys)", "A map with those entries of a map whose key is in a list.",
     [{~S|Map.take(%{"a" => 1, "b" => 2}, ["a", "c"])|, ~S|%{"a" => 1}|}],
     "5 for every key of the list"},
    {:native, "drop(map, keys)", "The map without the entries whose key is in a list.",
     [{~S|Map.drop(%{"a" => 1, "b" => 2}, ["a", "c"])|, ~S|%{"b" => 2}|}],
     "5 for every key of the list"}
  ]

  @script ~S"""
  def new(enumerable, function) when is_function(function, 1),
    do: Map.new(Enum.map(enumerable, function))

  def update(map, key, default, function) when is_map(map) and is_function(function, 1) do
    if is_map_key(map, key),
      do: Map.put(map, key, function.(Map.fetch!(map, key))),
      else: Map.put(map, key, default)
  end

  def update!(map, key, function) when is_map(map) and is_function(function, 1),
    do: Map.put(map, key, function.(Map.fetch!(map, key)))

  def merge(map, other, function) when is_map(map) and is_map(other) and is_function(function, 3),
    do: merge_each(Map.to_list(other), map, function)

  defp merge_each([], map, _function), do: map

  defp merge_each([{key, value} | rest], map, function) do
    if is_map_key(map, key),
      do: merge_each(rest, Map.put(map, key, function.(key, Map.fetch!(map, key), value)), function),
      else: merge_each(rest, Map.put(map, key, value), function)
  end
  """

  @moduledoc Docs.page(
               "Map",
               """
               The functions of the library that work on maps.

               A key of a map is a number, an atom or a text. Where the entries of a map come
               out as a list, they come in the order of their keys: whole numbers from the
               smallest up, then floats, then atoms by their names, then texts. Putting the
               keys in order is work, so one call lists a map of about 35,000 entries at most,
               and of fewer when its keys are long texts.

               The language itself reads a map with `map.key` and `map[key]`, makes one with
               `%{key => value}` and changes one with `%{map | key => value}`.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: @script}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:new, [], _limits), do: {:ok, %{}}
  def call(:new, [map], _limits) when is_plain_map(map), do: {:ok, map}

  def call(:new, [enumerable], limits) do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Map.new", limits),
         {:ok, extra} <- pairs(list, 0) do
      {:ok, :maps.from_list(list), cost + 5 * count + extra}
    end
  end

  def call(:get, [map, key], limits), do: call(:get, [map, key, nil], limits)

  # Something that cannot be a key is in no map. It is not looked up, because
  # looking it up would walk through all of it.
  def call(:get, [map, key, default], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, Map.get(map, key, default), Walk.key_cost(key)}

  def call(:get, [map, _key, default], _limits) when is_plain_map(map), do: {:ok, default}

  def call(:fetch, [map, key], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, Map.fetch(map, key), Walk.key_cost(key)}

  def call(:fetch, [map, _key], _limits) when is_plain_map(map), do: {:ok, :error}

  def call(:fetch!, [map, key], _limits) when is_plain_map(map) and is_key(key) do
    case map do
      %{^key => value} -> {:ok, value, Walk.key_cost(key)}
      _missing -> {:error, :no_key, [key, map]}
    end
  end

  def call(:fetch!, [map, key], _limits) when is_plain_map(map), do: {:error, :no_key, [key, map]}

  def call(:has_key?, [map, key], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, is_map_key(map, key), Walk.key_cost(key)}

  def call(:has_key?, [map, _key], _limits) when is_plain_map(map), do: {:ok, false}

  def call(:put, [map, key, value], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, Map.put(map, key, value), Walk.key_cost(key)}

  def call(:put_new, [map, key, value], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, Map.put_new(map, key, value), Walk.key_cost(key)}

  def call(function, [map, key, _value], _limits)
      when function in [:put, :put_new] and is_plain_map(map),
      do: {:error, :not_a_key, [key]}

  def call(:delete, [map, key], _limits) when is_plain_map(map) and is_key(key),
    do: {:ok, Map.delete(map, key), Walk.key_cost(key)}

  def call(:delete, [map, _key], _limits) when is_plain_map(map), do: {:ok, map}

  def call(:keys, [map], limits) when is_plain_map(map) do
    with {:ok, pairs, cost} <- Tools.pairs(map, "Map.keys", limits),
         do: {:ok, for({key, _value} <- pairs, do: key), cost + bsr(map_size(map), 2)}
  end

  def call(:values, [map], limits) when is_plain_map(map) do
    with {:ok, pairs, cost} <- Tools.pairs(map, "Map.values", limits),
         do: {:ok, for({_key, value} <- pairs, do: value), cost + bsr(map_size(map), 2)}
  end

  def call(:to_list, [map], limits) when is_plain_map(map),
    do: Tools.pairs(map, "Map.to_list", limits)

  def call(:merge, [map, other], limits) when is_plain_map(map) and is_plain_map(other) do
    count = map_size(map) + map_size(other)

    with :ok <- Tools.room(count, "Map.merge", limits),
         do: {:ok, Map.merge(map, other), bsr(count, 1)}
  end

  def call(function, [map, keys], limits)
      when function in [:take, :drop] and is_plain_map(map) and is_list(keys) do
    with {:ok, count} <- Tools.count(keys, "Map.#{function}", limits) do
      # What cannot be a key is not in the map, so it need not be looked up.
      keys = for key when is_key(key) <- keys, do: key
      extra = Enum.reduce(keys, 0, &(Walk.key_cost(&1) + &2))
      {:ok, apply(Map, function, [map, keys]), 5 * count + extra}
    end
  end

  def call(function, arguments, _limits), do: Library.refuse("Map", function, arguments)

  # Every element is a pair of a key and a value. Gives what the keys cost.
  defp pairs([], cost), do: {:ok, cost}

  defp pairs([{key, _value} | rest], cost) when is_key(key),
    do: pairs(rest, cost + Walk.key_cost(key))

  defp pairs([{key, _value} | _rest], _cost), do: {:error, :not_a_key, [key]}

  defp pairs([other | _rest], _cost),
    do: {:error, :bad_argument, ["Map.new", "pairs of a key and a value", other]}
end
