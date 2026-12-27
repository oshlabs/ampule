defmodule Ampule.Library.Keyword do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Walk

  @table [
    {:native, "get(keywords, key, default \\\\ nil)",
     "The value of the first entry that has a key, or a default when there is none.",
     [
       {~S|Keyword.get([retries: 3, delay: 10], :delay)|, "10"},
       {~S|Keyword.get([retries: 3], :delay, 5)|, "5"}
     ], "1 for every 4 entries"},
    {:native, "fetch(keywords, key)",
     "`{:ok, value}` with the value of the first entry that has a key, or `:error` when there is none.",
     [
       {~S|Keyword.fetch([retries: 3], :retries)|, "{:ok, 3}"},
       {~S|Keyword.fetch([retries: 3], :delay)|, ":error"}
     ], "1 for every 4 entries"},
    {:native, "has_key?(keywords, key)", "Whether an entry has a key.",
     [{~S|Keyword.has_key?([retries: 3], :retries)|, "true"}], "1 for every 4 entries"},
    {:native, "put(keywords, key, value)",
     "The list with one entry for a key, at its start. The entries that had the key are taken out.",
     [{~S|inspect(Keyword.put([a: 1, b: 2, a: 3], :a, 0))|, ~S|"[a: 0, b: 2]"|}],
     "1 for every entry"},
    {:native, "delete(keywords, key)", "The list without the entries that have a key.",
     [{~S|inspect(Keyword.delete([a: 1, b: 2, a: 3], :a))|, ~S|"[b: 2]"|}], "1 for every entry"},
    {:native, "keys(keywords)",
     "The keys of the entries in their order. A key that two entries have is there twice.",
     [{~S|inspect(Keyword.keys([a: 1, b: 2, a: 3]))|, ~S|"[:a, :b, :a]"|}], "1 for every entry"},
    {:native, "values(keywords)", "The values of the entries in their order.",
     [{~S|Keyword.values([a: 1, b: 2, a: 3])|, "[1, 2, 3]"}], "1 for every entry"},
    {:native, "merge(keywords1, keywords2)",
     "The entries of two lists as one: those of the first whose key the second does not have, and after them those of the second.",
     [{~S|inspect(Keyword.merge([a: 1, b: 2], [a: 3, c: 4]))|, ~S|"[b: 2, a: 3, c: 4]"|}],
     "2 for every entry of both"}
  ]

  @moduledoc Docs.page(
               "Keyword",
               """
               The functions of the library for lists of options.

               A keyword list is a list of pairs of an atom and a value, written
               `[retries: 3, delay: 10]`. It keeps its order, and a key can be there more than
               once: the first entry of a key is the one that counts. A map is the better
               choice when a script looks things up by key and none of that matters.
               """,
               @table
             )

  defguardp is_name(key) when is_atom(key) or is_struct(key, Symbol)

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: ""}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:get, [keywords, key], limits), do: call(:get, [keywords, key, nil], limits)

  def call(:get, [keywords, key, default], limits) when is_list(keywords) and is_name(key) do
    case find(keywords, key, 0, far(limits)) do
      {:ok, value, cost} -> {:ok, value, cost}
      {:none, cost} -> {:ok, default, cost}
      :far -> Tools.too_far("Keyword.get", limits)
    end
  end

  def call(:fetch, [keywords, key], limits) when is_list(keywords) and is_name(key) do
    case find(keywords, key, 0, far(limits)) do
      {:ok, value, cost} -> {:ok, {:ok, value}, cost}
      {:none, cost} -> {:ok, :error, cost}
      :far -> Tools.too_far("Keyword.fetch", limits)
    end
  end

  def call(:has_key?, [keywords, key], limits) when is_list(keywords) and is_name(key) do
    case find(keywords, key, 0, far(limits)) do
      {:ok, _value, cost} -> {:ok, true, cost}
      {:none, cost} -> {:ok, false, cost}
      :far -> Tools.too_far("Keyword.has_key?", limits)
    end
  end

  def call(:put, [keywords, key, value], limits) when is_list(keywords) and is_name(key) do
    with {:ok, count} <- entries(keywords, "Keyword.put", limits),
         do: {:ok, [{key, value} | without(keywords, key)], count}
  end

  def call(:delete, [keywords, key], limits) when is_list(keywords) and is_name(key) do
    with {:ok, count} <- entries(keywords, "Keyword.delete", limits),
         do: {:ok, without(keywords, key), count}
  end

  def call(:keys, [keywords], limits) when is_list(keywords) do
    with {:ok, count} <- entries(keywords, "Keyword.keys", limits),
         do: {:ok, for({key, _value} <- keywords, do: key), count}
  end

  def call(:values, [keywords], limits) when is_list(keywords) do
    with {:ok, count} <- entries(keywords, "Keyword.values", limits),
         do: {:ok, for({_key, value} <- keywords, do: value), count}
  end

  def call(:merge, [keywords, other], limits) when is_list(keywords) and is_list(other) do
    with {:ok, count} <- entries(keywords, "Keyword.merge", limits),
         {:ok, more} <- entries(other, "Keyword.merge", limits),
         # A key in either of its forms is a small value, so it can be the key of
         # a map of Elixir. A script atom with a long name costs as a long key
         # of a map does (see Walk.is_long_key/1), and no atom of the VM does.
         cost = 2 * (count + more) + looks(keywords, more, 0) + looks(other, more, 0),
         :ok <- Tools.work("Keyword.merge", cost, limits) do
      taken = for {key, _value} <- other, into: %{}, do: {key, true}
      kept = for {key, _value} = entry <- keywords, not is_map_key(taken, key), do: entry
      {:ok, kept ++ other, cost}
    end
  end

  def call(function, [keywords, key | _rest] = arguments, _limits)
      when function in [:get, :fetch, :has_key?, :put, :delete] and is_list(keywords) and
             not is_name(key) do
    needs = "an atom as its second argument"
    {:error, :bad_argument, ["Keyword.#{function}", needs, Enum.at(arguments, 1)]}
  end

  def call(function, arguments, _limits), do: Library.refuse("Keyword", function, arguments)

  # The value of the first entry with the key. Something in the list that is no
  # entry is passed over, as in Elixir.
  # A list that is longer than one call goes through is not gone through to
  # its end.
  defp find([], _key, count, _far), do: {:none, bsr(count, 2)}
  defp find([{key, value} | _rest], key, count, _far), do: {:ok, value, bsr(count, 2)}
  defp find(_keywords, _key, count, far) when count >= far, do: :far
  defp find([_other | rest], key, count, far), do: find(rest, key, count + 1, far)

  # As many elements as a function of Enum goes through in one call.
  defp far(limits), do: 4 * Tools.step(limits)

  # What looking the keys of a list of options up in a map of that many
  # entries costs.
  defp looks([], _entries, cost), do: cost

  defp looks([{key, _value} | rest], entries, cost),
    do: looks(rest, entries, cost + Walk.key_cost(key, entries))

  defp without(keywords, key),
    do: for({other, _value} = entry <- keywords, other != key, do: entry)

  # The number of entries of a list of which every element is one, and which a
  # call can copy.
  defp entries(keywords, name, limits) do
    with {:ok, count} <- Tools.count(keywords, name, limits) do
      if Enum.all?(keywords, &entry?/1),
        do: {:ok, count},
        else: {:error, :bad_argument, [name, "a list of pairs of an atom and a value", keywords]}
    end
  end

  defp entry?({key, _value}) when is_name(key), do: true
  defp entry?(_other), do: false
end
