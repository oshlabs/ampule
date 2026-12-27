defmodule Ampule.Test.Mutate do
  @moduledoc ~S"""
  Changes to a term at random places, for tests that hand Ampule a stored run or a
  stored program that somebody has changed.

  A change names its place by a number. The parts of a term are counted from 0 in the
  order in which they are written: the term itself, and for a tuple or a list each of
  its elements with the parts in it. A map counts as one part. A number beyond the
  last part goes round and starts again at the first.

  - `{:put, at, value}` puts a value in the place of a part.
  - `{:copy, at, from}` puts another part of the term there.
  - `{:add, at, by}` adds to a whole number. Here the number counts the whole numbers
    in the term and nothing else.
  - `{:drop, at}` takes the last element from a tuple or a list, and `{:twice, at}`
    gives it its first element twice. Here the number counts the tuples and lists
    that have an element. A list that does not end in a list is one part and has no
    elements, so it is neither.

  ## Examples

      iex> Ampule.Test.Mutate.change({:a, [1, 2]}, [{:put, 3, :x}])
      {:a, [:x, 2]}

      iex> Ampule.Test.Mutate.change({:a, [1, 2]}, [{:add, 1, 10}, {:add, 2, 5}])
      {:a, [6, 12]}

      iex> Ampule.Test.Mutate.change({:a, [1, 2]}, [{:copy, 1, 2}, {:drop, 0}])
      {[1, 2]}

      iex> Ampule.Test.Mutate.change({:a, [1, 2]}, [{:twice, 1}])
      {:a, [1, 1, 2]}

      iex> Ampule.Test.Mutate.change({[1 | 2], [3]}, [{:drop, 1}])
      {[1 | 2], []}

  """

  import StreamData

  alias Ampule.Test.Generators

  @typedoc "One change, as described in the documentation of this module."
  @type change ::
          {:put, non_neg_integer, term}
          | {:copy, non_neg_integer, non_neg_integer}
          | {:add, non_neg_integer, integer}
          | {:drop, non_neg_integer}
          | {:twice, non_neg_integer}

  @doc """
  One to three changes.

  What is put in a place is a small number, a text, one of the atoms and tuples that
  Ampule writes into what it stores, or a term of `Ampule.Test.Generators.host_term/0`,
  which can be a process identifier or a function.
  """
  @spec changes() :: StreamData.t([change, ...])
  def changes do
    place = integer(0..5_000)

    change =
      one_of([
        map(fixed_list([place, junk()]), fn [at, value] -> {:put, at, value} end),
        map(fixed_list([place, place]), fn [at, from] -> {:copy, at, from} end),
        map(fixed_list([place, member_of([-2, -1, 1, 2, 7, 1_000_000])]), fn [at, by] ->
          {:add, at, by}
        end),
        map(place, &{:drop, &1}),
        map(place, &{:twice, &1})
      ])

    list_of(change, min_length: 1, max_length: 3)
  end

  defp junk do
    one_of([
      integer(-3..300),
      member_of([
        nil,
        true,
        false,
        :ok,
        :eval,
        :wait,
        :cont,
        :effect,
        :ret,
        :seq,
        :gold,
        1.5,
        "",
        "text",
        [],
        {},
        {:a, "gold"},
        {:a, "x"},
        {:t, []},
        {:m, []},
        {:m, [1, 2]},
        {:f, 1, 1, []},
        :pany,
        {:pvar, 0},
        {:lit, 1},
        {:var, 0},
        {:atom, "nil"},
        {1, 1},
        {"Alpha", nil, ""},
        "Alpha",
        Integer.pow(2, 80),
        -1
      ]),
      Generators.host_term()
    ])
  end

  @doc """
  The term after the changes, one after the other.
  """
  @spec change(term, [change]) :: term
  def change(term, changes) when is_list(changes), do: Enum.reduce(changes, term, &one/2)

  defp one({:put, at, value}, term), do: update(term, at, &any?/1, fn _old -> value end)

  defp one({:copy, at, from}, term) do
    copy = part(term, from)
    update(term, at, &any?/1, fn _old -> copy end)
  end

  defp one({:add, at, by}, term), do: update(term, at, &is_integer/1, &(&1 + by))

  defp one({:drop, at}, term) do
    update(term, at, &filled?/1, fn
      list when is_list(list) -> Enum.drop(list, -1)
      tuple -> Tuple.delete_at(tuple, tuple_size(tuple) - 1)
    end)
  end

  defp one({:twice, at}, term) do
    update(term, at, &filled?/1, fn
      [first | _rest] = list -> [first | list]
      tuple -> Tuple.insert_at(tuple, 0, elem(tuple, 0))
    end)
  end

  defp any?(_part), do: true

  defp filled?(part) when is_tuple(part), do: tuple_size(part) > 0
  defp filled?([_first | _rest] = part), do: proper?(part)
  defp filled?(_part), do: false

  @doc """
  How many parts a term has.

  ## Examples

      iex> Ampule.Test.Mutate.count({:a, [1, 2]})
      5

  """
  @spec count(term) :: non_neg_integer
  def count(term), do: count(term, &any?/1)

  defp count(term, pick?) do
    here = if pick?.(term), do: 1, else: 0
    Enum.reduce(elements(term), here, &(count(&1, pick?) + &2))
  end

  # The elements of a tuple or of a list. A list that does not end in a list
  # has none: it is one part.
  defp elements(term) when is_tuple(term), do: Tuple.to_list(term)
  defp elements([_first | _rest] = term), do: if(proper?(term), do: term, else: [])
  defp elements(_term), do: []

  defp proper?([]), do: true
  defp proper?([_first | rest]), do: proper?(rest)
  defp proper?(_other), do: false

  defp part(term, at) do
    throw_part(term, rem(at, count(term)))
  catch
    {:part, part} -> part
  end

  defp throw_part(term, 0), do: throw({:part, term})

  defp throw_part(term, at),
    do: Enum.reduce(elements(term), at - 1, fn element, at -> throw_part(element, at) + 0 end)

  # Changes the part with this number among the parts that pick? accepts.
  defp update(term, at, pick?, fun) do
    case count(term, pick?) do
      0 ->
        term

      count ->
        {changed, _left} = walk(term, rem(at, count), pick?, fun)
        changed
    end
  end

  # Gives the term and what is left of the number, which is below zero once the
  # change is made.
  defp walk(term, at, _pick?, _fun) when at < 0, do: {term, at}

  defp walk(term, at, pick?, fun) do
    cond do
      not pick?.(term) -> inside(term, at, pick?, fun)
      at == 0 -> {fun.(term), -1}
      true -> inside(term, at - 1, pick?, fun)
    end
  end

  defp inside(term, at, pick?, fun) do
    case elements(term) do
      [] ->
        {term, at}

      elements ->
        {changed, at} = Enum.map_reduce(elements, at, &walk(&1, &2, pick?, fun))
        {if(is_tuple(term), do: List.to_tuple(changed), else: changed), at}
    end
  end
end
