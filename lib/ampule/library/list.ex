defmodule Ampule.Library.List do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Walk

  @table [
    {:native, "first(list, default \\\\ nil)",
     "The first element of a list, or a default for an empty list.",
     [{"List.first([1, 2, 3])", "1"}, {~S|List.first([], "none")|, ~S|"none"|}], "1"},
    {:native, "last(list, default \\\\ nil)",
     "The last element of a list, or a default for an empty list.",
     [{"List.last([1, 2, 3])", "3"}, {"List.last([])", "nil"}], "1 for every 8 elements"},
    {:native, "flatten(list)",
     "The elements of a list and of the lists in it, however deep, as one list.",
     [{"List.flatten([1, [2, [3, []], 4]])", "[1, 2, 3, 4]"}],
     "1 for every element and for every list that is in the list"},
    {:native, "wrap(value)",
     "A list for a value: the value itself when it is a list, an empty list for `nil`, and a list of that one element for anything else.",
     [{"List.wrap(1)", "[1]"}, {"List.wrap([1, 2])", "[1, 2]"}, {"List.wrap(nil)", "[]"}], "1"},
    {:native, "delete(list, element)",
     "The list without the first of its elements that is equal to a value. Numbers are compared as a pattern compares them: 1 is not 1.0.",
     [{"List.delete([1, 2, 1], 1)", "[2, 1]"}, {~S|List.delete(["a"], "b")|, ~S|["a"]|}],
     "1 for every 8 elements, and 1 for every part that is compared"},
    {:native, "delete_at(list, index)",
     "The list without the element at a place, counted from 0. A negative place counts from the end, and a place that the list does not have changes nothing.",
     [{"List.delete_at([1, 2, 3], 0)", "[2, 3]"}, {"List.delete_at([1, 2, 3], -1)", "[1, 2]"}],
     "1 for every 4 elements"},
    {:native, "insert_at(list, index, value)",
     "The list with a value put in at a place, counted from 0. A negative place counts from the end: -1 puts the value last.",
     [
       {"List.insert_at([1, 2, 3], 1, 0)", "[1, 0, 2, 3]"},
       {"List.insert_at([1, 2, 3], -1, 0)", "[1, 2, 3, 0]"}
     ], "1 for every 4 elements"},
    {:native, "replace_at(list, index, value)",
     "The list with another value at a place, counted from 0. A place that the list does not have changes nothing.",
     [{"List.replace_at([1, 2, 3], 1, 0)", "[1, 0, 3]"}], "1 for every 4 elements"},
    {:native, "duplicate(value, count)", "A list with a value that many times.",
     [{~S|List.duplicate("ab", 3)|, ~S|["ab", "ab", "ab"]|}], "1 for every 4 elements"},
    {:native, "to_tuple(list)", "A tuple of the elements of a list.",
     [{"List.to_tuple([1, 2, 3])", "{1, 2, 3}"}], "1 for every 4 elements"}
  ]

  @moduledoc Docs.page(
               "List",
               """
               The functions of the library that work on lists alone.

               Most of what a script does with a list is in `Ampule.Library.Enum`. The functions
               of the language `length/1`, `hd/1` and `tl/1` and the operators `++`, `--` and
               `in` work on lists as well.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: ""}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:first, [list], limits), do: call(:first, [list, nil], limits)
  def call(:first, [[], default], _limits), do: {:ok, default}
  def call(:first, [[first | _rest], _default], _limits), do: {:ok, first}

  def call(:last, [list], limits), do: call(:last, [list, nil], limits)
  def call(:last, [[], default], _limits), do: {:ok, default}
  def call(:last, [[_first | _rest] = list, _default], _limits), do: last(list, 1)

  def call(:flatten, [list], limits) when is_list(list) do
    step = Tools.step(limits)

    case flat(list, [], [], Tools.most(limits), step) do
      {:ok, reversed, left} ->
        {:ok, :lists.reverse(reversed), step - left}

      {:many, left} ->
        {:error, :list_too_large, [Tools.most(limits), "List.flatten"], step - left}

      # Going through the list is how its size is found, so that work was done.
      :work ->
        {:error, :too_much_work, ["List.flatten", step + 1, step], step}
    end
  end

  def call(:wrap, [nil], _limits), do: {:ok, []}
  def call(:wrap, [list], _limits) when is_list(list), do: {:ok, list}
  def call(:wrap, [value], _limits), do: {:ok, [value]}

  def call(:delete, [list, element], limits) when is_list(list) do
    with {:ok, count} <- Tools.count(list, "List.delete", limits) do
      case delete(list, element, limits.compare_parts, []) do
        {:ok, without, left} -> {:ok, without, bsr(count, 3) + limits.compare_parts - left}
        {:none, left} -> {:ok, list, bsr(count, 3) + limits.compare_parts - left}
        :over -> Tools.over(limits)
      end
    end
  end

  def call(:delete_at, [list, index], limits) when is_list(list) and is_integer(index) do
    with {:ok, count} <- Tools.count(list, "List.delete_at", limits),
         do: {:ok, List.delete_at(list, index), bsr(count, 2)}
  end

  def call(:insert_at, [list, index, value], limits) when is_list(list) and is_integer(index) do
    with {:ok, count} <- Tools.count(list, "List.insert_at", limits),
         do: {:ok, List.insert_at(list, index, value), bsr(count, 2)}
  end

  def call(:replace_at, [list, index, value], limits) when is_list(list) and is_integer(index) do
    with {:ok, count} <- Tools.count(list, "List.replace_at", limits),
         do: {:ok, List.replace_at(list, index, value), bsr(count, 2)}
  end

  def call(:duplicate, [value, count], limits) when is_integer(count) and count >= 0 do
    with :ok <- Tools.room(count, "List.duplicate", limits),
         do: {:ok, List.duplicate(value, count), bsr(count, 2)}
  end

  def call(:to_tuple, [list], limits) when is_list(list) do
    with {:ok, count} <- Tools.count(list, "List.to_tuple", limits),
         do: {:ok, List.to_tuple(list), bsr(count, 2)}
  end

  def call(function, arguments, _limits), do: Library.refuse("List", function, arguments)

  defp last([last], count), do: {:ok, last, bsr(count, 3)}
  defp last([_first | rest], count), do: last(rest, count + 1)

  # The elements in reverse, with the room for elements and the work that are
  # left. The lists that are still to be gone through wait in a stack, so the
  # depth of the list costs no depth here.
  defp flat([], [], done, _room, left), do: {:ok, done, left}
  defp flat([], [next | stack], done, room, left), do: flat(next, stack, done, room, left - 1)

  defp flat([head | tail], stack, done, room, left) when left > 0 and is_list(head),
    do: flat(head, [tail | stack], done, room, left - 1)

  defp flat([_head | _tail], _stack, _done, 0, left) when left > 0, do: {:many, left}

  defp flat([head | tail], stack, done, room, left) when left > 0,
    do: flat(tail, stack, [head | done], room - 1, left - 1)

  defp flat(_list, _stack, _done, _room, _left), do: :work

  defp delete([], _element, left, _done), do: {:none, left}

  defp delete([first | rest], element, left, done) do
    case Walk.equal(first, element, left, :strict) do
      {true, left} -> {:ok, :lists.reverse(done, rest), left}
      {false, left} -> delete(rest, element, left, [first | done])
      :over -> :over
    end
  end
end
