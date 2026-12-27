defmodule Ampule.Library.Enum do
  import Bitwise, only: [bsr: 2]
  import Ampule.Walk, only: [is_entry_key: 1, is_key: 1, is_long_key: 1, is_plain_map: 1]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Walk

  @table [
    {:native, "all?(enumerable)", "Whether none of the elements is `nil` or `false`.",
     [{"Enum.all?([1, true, \"\"])", "true"}, {"Enum.all?([1, nil])", "false"}],
     "1 for every 8 elements"},
    {:script, "all?(enumerable, function)",
     "Whether a function gives something other than `nil` and `false` for every element. It stops at the first element for which it does not.",
     [{"Enum.all?([2, 4, 6], fn n -> rem(n, 2) == 0 end)", "true"}]},
    {:native, "any?(enumerable)", "Whether one of the elements is neither `nil` nor `false`.",
     [{"Enum.any?([nil, false, 0])", "true"}, {"Enum.any?([])", "false"}],
     "1 for every 8 elements"},
    {:script, "any?(enumerable, function)",
     "Whether a function gives something other than `nil` and `false` for one of the elements. It stops at the first element for which it does.",
     [{"Enum.any?([1, 2, 3], fn n -> n > 2 end)", "true"}]},
    {:native, "at(enumerable, index, default \\\\ nil)",
     "The element at a place, counted from 0, or a default when there is none. A negative place counts from the end.",
     [
       {~S|Enum.at(["a", "b", "c"], 1)|, ~S|"b"|},
       {~S|Enum.at(["a", "b", "c"], -1)|, ~S|"c"|},
       {~S|Enum.at(["a"], 5, "none")|, ~S|"none"|}
     ], "1 for every 4 elements"},
    {:native, "chunk_every(enumerable, count)",
     "The elements in lists of that many each. The last list has what is left.",
     [{"Enum.chunk_every([1, 2, 3, 4, 5], 2)", "[[1, 2], [3, 4], [5]]"}], "2 for every element"},
    {:native, "concat(enumerables)", "The elements of the lists of a list as one list.",
     [{"Enum.concat([[1, 2], 3..4, [5]])", "[1, 2, 3, 4, 5]"}], "1 for every 4 elements"},
    {:native, "concat(enumerable1, enumerable2)",
     "The elements of two lists as one list, as `++` gives it.",
     [{"Enum.concat(1..2, [3])", "[1, 2, 3]"}], "1 for every 4 elements of the first"},
    {:native, "count(enumerable)", "The number of elements.",
     [{"Enum.count([1, 2, 3])", "3"}, {"Enum.count(1..10//3)", "4"}],
     "1 for every 8 elements of a list, and 1 for a map or a range"},
    {:script, "count(enumerable, function)",
     "The number of elements for which a function gives something other than `nil` and `false`.",
     [{"Enum.count(1..10, fn n -> rem(n, 3) == 0 end)", "3"}]},
    {:native, "drop(enumerable, amount)",
     "The elements without the first so many. With a negative number, without the last so many.",
     [
       {"Enum.drop([1, 2, 3, 4], 1)", "[2, 3, 4]"},
       {"Enum.drop([1, 2, 3, 4], -1)", "[1, 2, 3]"},
       {"Enum.drop(1..1000000, 999998)", "[999999, 1000000]"}
     ],
     "1 for every 4 elements, and 1 for every 2 that are left when the last ones are dropped. For a range 1 for every 4 numbers that are left"},
    {:script, "drop_while(enumerable, function)",
     "The elements from the first one on for which a function gives `nil` or `false`.",
     [{"Enum.drop_while([1, 2, 5, 1], fn n -> n < 3 end)", "[5, 1]"}]},
    {:script, "each(enumerable, function)",
     "Calls a function with every element, for what the function does, and gives `:ok`. A range is walked through number by number, so it can be as long as the steps of a run allow.",
     [{"Enum.each([1, 2, 3], fn n -> n * 2 end)", ":ok"}]},
    {:native, "empty?(enumerable)", "Whether there is no element.",
     [{"Enum.empty?([])", "true"}, {"Enum.empty?(%{\"a\" => 1})", "false"}], "1"},
    {:script, "filter(enumerable, function)",
     "The elements for which a function gives something other than `nil` and `false`.",
     [{"Enum.filter(1..6, fn n -> rem(n, 2) == 0 end)", "[2, 4, 6]"}]},
    {:script, "find(enumerable, function)",
     "The first element for which a function gives something other than `nil` and `false`, or `nil` when there is none.",
     [
       {"Enum.find([1, 4, 9], fn n -> n > 3 end)", "4"},
       {"Enum.find([1, 4, 9], fn n -> n > 10 end)", "nil"}
     ]},
    {:script, "find(enumerable, default, function)",
     "The same, with a default for when there is none.",
     [{"Enum.find([1, 4, 9], 0, fn n -> n > 10 end)", "0"}]},
    {:script, "find_index(enumerable, function)",
     "The place, counted from 0, of the first element for which a function gives something other than `nil` and `false`, or `nil` when there is none.",
     [{~S|Enum.find_index(["a", "b", "c"], fn text -> text == "b" end)|, "1"}]},
    {:script, "flat_map(enumerable, function)",
     "The elements of the lists that a function makes of the elements, as one list.",
     [{"Enum.flat_map([1, 2, 3], fn n -> [n, n * 10] end)", "[1, 10, 2, 20, 3, 30]"}]},
    {:native, "frequencies(enumerable)",
     "A map that says how often each element is there. The elements are keys of that map, so they are numbers, atoms and texts.",
     [{~S|Enum.frequencies(["a", "b", "a"])|, ~S|%{"a" => 2, "b" => 1}|}],
     "6 for every element, 1 for every 16 bytes of an element that is a text, and for elements that are long keys (see `Ampule.Library.Map`) what putting them in order costs"},
    {:script, "group_by(enumerable, key_function)",
     "A map of lists: the elements for which a function gives the same key, under that key, in their order.",
     [
       {~S|Enum.group_by(["ant", "bee", "cow", "bat"], fn text -> String.first(text) end)|,
        ~S|%{"a" => ["ant"], "b" => ["bee", "bat"], "c" => ["cow"]}|}
     ]},
    {:script, "group_by(enumerable, key_function, value_function)",
     "The same, with what a second function makes of each element in the lists.",
     [
       {~S|Enum.group_by([1, 2, 3, 4], fn n -> rem(n, 2) end, fn n -> n * 10 end)|,
        "%{0 => [20, 40], 1 => [10, 30]}"}
     ]},
    {:native, "join(enumerable, joiner \\\\ \"\")",
     "The elements as one text, with a joiner between them. An element is a text, a number or an atom, and becomes text as `to_string/1` makes it.",
     [{~S|Enum.join(["a", "b", "c"], ", ")|, ~S|"a, b, c"|}, {"Enum.join([1, 2, 3])", ~S|"123"|}],
     "2 for every element, and 1 for every 16 bytes of the result"},
    {:script, "map(enumerable, function)", "What a function makes of every element, as a list.",
     [
       {"Enum.map([1, 2, 3], fn n -> n * 2 end)", "[2, 4, 6]"},
       {~S|Enum.map(%{"a" => 1, "b" => 2}, fn {key, value} -> key <> to_string(value) end)|,
        ~S|["a1", "b2"]|}
     ]},
    {:script, "map_join(enumerable, function)",
     "What a function makes of every element, as one text.",
     [{"Enum.map_join([1, 2, 3], fn n -> n * 2 end)", ~S|"246"|}]},
    {:script, "map_join(enumerable, joiner, function)",
     "The same, with a joiner between the elements.",
     [{~S|Enum.map_join([1, 2, 3], "-", fn n -> n * 2 end)|, ~S|"2-4-6"|}]},
    {:native, "max(enumerable)",
     "The largest of the elements, which are all numbers or all texts. Of two that are equal it gives the first. Nothing is the largest of no elements: that is an error.",
     [{"Enum.max([1, 3, 2])", "3"}, {~S|Enum.max(["pear", "apple"])|, ~S|"pear"|}],
     "1 for every 2 elements, and 1 for every 8 bytes of text"},
    {:script, "max_by(enumerable, function)",
     "The element of which a function makes the largest number or text. Of two that are equal it gives the first.",
     [{~S|Enum.max_by(["aa", "a", "aaa"], fn text -> String.length(text) end)|, ~S|"aaa"|}]},
    {:native, "member?(enumerable, element)",
     "Whether one of the elements is equal to a value. Numbers are compared as a pattern compares them: 1 is not 1.0.",
     [{"Enum.member?([1, 2, 3], 2)", "true"}, {"Enum.member?(1..10, 11)", "false"}],
     "1 for every part that is compared, and 1 for a range. For a map, what a look into it costs as well"},
    {:native, "min(enumerable)",
     "The smallest of the elements, which are all numbers or all texts. Of two that are equal it gives the first.",
     [{"Enum.min([3, 1, 2])", "1"}], "1 for every 2 elements, and 1 for every 8 bytes of text"},
    {:script, "min_by(enumerable, function)",
     "The element of which a function makes the smallest number or text. Of two that are equal it gives the first.",
     [{~S|Enum.min_by(["aa", "a", "aaa"], fn text -> String.length(text) end)|, ~S|"a"|}]},
    {:script, "reduce(enumerable, function)",
     "Folds the elements into one value. The function is called with the second element and the first, then with each further element and what the call before gave. No elements cannot be folded: that is an error.",
     [{"Enum.reduce([1, 2, 3, 4], fn n, sum -> sum + n end)", "10"}]},
    {:script, "reduce(enumerable, acc, function)",
     "Folds the elements into one value, from a value to start with. The function is called with each element and what the call before gave. A range is walked through number by number, so it can be as long as the steps of a run allow.",
     [
       {"Enum.reduce([1, 2, 3], 10, fn n, sum -> sum + n end)", "16"},
       {"Enum.reduce(1..10000, 0, fn n, sum -> sum + n end)", "50005000"}
     ]},
    {:script, "reject(enumerable, function)",
     "The elements for which a function gives `nil` or `false`.",
     [{"Enum.reject(1..6, fn n -> rem(n, 2) == 0 end)", "[1, 3, 5]"}]},
    {:native, "reverse(enumerable)", "The elements from the last to the first.",
     [{"Enum.reverse([1, 2, 3])", "[3, 2, 1]"}], "1 for every 4 elements"},
    {:native, "reverse(enumerable, tail)",
     "The elements from the last to the first, and after them those of a second list.",
     [{"Enum.reverse([1, 2, 3], [4, 5])", "[3, 2, 1, 4, 5]"}], "1 for every 4 elements"},
    {:native, "sort(enumerable)",
     "The elements from the smallest to the largest. They are all numbers or all texts.",
     [
       {"Enum.sort([3, 1, 2])", "[1, 2, 3]"},
       {~S|Enum.sort(["b", "c", "a"])|, ~S|["a", "b", "c"]|}
     ],
     "about 1 for every 4 elements, times the number of times that their number can be halved, and more for long texts"},
    {:script, "sort(enumerable, sorter)",
     "The elements in an order: `:asc` from the smallest to the largest, `:desc` from the largest to the smallest, or the order of a function that says whether its first argument comes before its second. A function that says so for two equal elements as well keeps them in their order.",
     [
       {"Enum.sort([3, 1, 2], :desc)", "[3, 2, 1]"},
       {~S|Enum.sort(["bb", "a", "ccc"], fn one, other -> String.length(one) >= String.length(other) end)|,
        ~S|["ccc", "bb", "a"]|}
     ]},
    {:script, "sort_by(enumerable, function)",
     "The elements in the order of what a function makes of them, from the smallest to the largest. That is all numbers or all texts. Elements of which it makes the same keep their order.",
     [
       {~S|Enum.sort_by(["bb", "a", "ccc"], fn text -> String.length(text) end)|,
        ~S|["a", "bb", "ccc"]|}
     ]},
    {:script, "sort_by(enumerable, function, order)",
     "The same in an order that is `:asc` or `:desc`.",
     [
       {~S|Enum.sort_by(["bb", "a", "ccc"], fn text -> String.length(text) end, :desc)|,
        ~S|["ccc", "bb", "a"]|}
     ]},
    {:script, "split_with(enumerable, function)",
     "Two lists in a tuple: the elements for which a function gives something other than `nil` and `false`, and the others.",
     [{"Enum.split_with(1..6, fn n -> rem(n, 2) == 0 end)", "{[2, 4, 6], [1, 3, 5]}"}]},
    {:native, "sum(enumerable)", "The sum of the elements, which are numbers.",
     [{"Enum.sum([1, 2, 3.5])", "6.5"}, {"Enum.sum(1..100)", "5050"}],
     "1 for every 2 elements of a list, and 1 for a range"},
    {:native, "take(enumerable, amount)",
     "The first so many elements. With a negative number, the last so many.",
     [
       {"Enum.take([1, 2, 3, 4], 2)", "[1, 2]"},
       {"Enum.take([1, 2, 3, 4], -1)", "[4]"},
       {"Enum.take(1..1000000, 3)", "[1, 2, 3]"}
     ],
     "1 for every 4 elements, and 1 for every 2 that are taken from the start. For a range 1 for every 4 numbers that are taken"},
    {:script, "take_while(enumerable, function)",
     "The elements before the first one for which a function gives `nil` or `false`.",
     [{"Enum.take_while([1, 2, 5, 1], fn n -> n < 3 end)", "[1, 2]"}]},
    {:native, "to_list(enumerable)",
     "The elements as a list: the numbers of a range, or the entries of a map as pairs.",
     [{"Enum.to_list(1..4)", "[1, 2, 3, 4]"}], "1 for every 4 elements"},
    {:native, "uniq(enumerable)",
     "The elements without those that were there before. Numbers are compared as a pattern compares them: 1 is not 1.0.",
     [{"Enum.uniq([1, 2, 1, 3, 2])", "[1, 2, 3]"}],
     "8 for every element, and for elements that are lists, tuples or maps 1 for every part that is compared. For elements that are long keys (see `Ampule.Library.Map`), what putting them in order costs as well"},
    {:native, "with_index(enumerable, offset \\\\ 0)",
     "Every element in a tuple with its place, counted from 0 or from another number.",
     [
       {~S|Enum.with_index(["a", "b"])|, ~S|[{"a", 0}, {"b", 1}]|},
       {~S|Enum.with_index(["a", "b"], 1)|, ~S|[{"a", 1}, {"b", 2}]|}
     ], "1 for every element"},
    {:native, "zip(enumerables)",
     "Tuples of the elements that are at the same place in each of the lists of a list, as many as the shortest of them has. All the tuples together hold at most twice the elements that one list can have.",
     [
       {~S|Enum.zip([[1, 2, 3], ["a", "b", "c"], [true, false]])|,
        ~S|[{1, "a", true}, {2, "b", false}]|}
     ],
     "1 for every element that goes into a tuple, and 1 for every 4 elements of each list, up to the length of the shortest before it"},
    {:native, "zip(enumerable1, enumerable2)",
     "Tuples of the elements that are at the same place in two lists, as many as the shorter one has.",
     [
       {~S|Enum.zip([1, 2, 3], ["a", "b"])|, ~S|[{1, "a"}, {2, "b"}]|},
       {~S|Enum.zip(1..1000000, ["a", "b"])|, ~S|[{1, "a"}, {2, "b"}]|}
     ],
     "1 for every element that goes into a tuple, and 1 for every 4 elements of each list, up to the length of the shortest before it"}
  ]

  @script ~S"""
  def all?(enumerable, function) when is_function(function, 1),
    do: all_of(Ampule.list(enumerable, "Enum.all?"), function)

  defp all_of([], _function), do: true

  defp all_of([element | rest], function) do
    if function.(element), do: all_of(rest, function), else: false
  end

  def any?(enumerable, function) when is_function(function, 1),
    do: any_of(Ampule.list(enumerable, "Enum.any?"), function)

  defp any_of([], _function), do: false

  defp any_of([element | rest], function) do
    if function.(element), do: true, else: any_of(rest, function)
  end

  def count(enumerable, function) when is_function(function, 1),
    do: count_of(Ampule.list(enumerable, "Enum.count"), function, 0)

  defp count_of([], _function, count), do: count

  defp count_of([element | rest], function, count) do
    if function.(element),
      do: count_of(rest, function, count + 1),
      else: count_of(rest, function, count)
  end

  def drop_while(enumerable, function) when is_function(function, 1),
    do: drop_from(Ampule.list(enumerable, "Enum.drop_while"), function)

  defp drop_from([], _function), do: []

  defp drop_from([element | rest], function) do
    if function.(element), do: drop_from(rest, function), else: [element | rest]
  end

  def each(enumerable, function) when is_function(function, 1) do
    if Ampule.range?(enumerable),
      do: each_number(enumerable.first, enumerable.step, Enum.count(enumerable), function),
      else: each_of(Ampule.list(enumerable, "Enum.each"), function)
  end

  defp each_of([], _function), do: :ok

  defp each_of([element | rest], function) do
    function.(element)
    each_of(rest, function)
  end

  defp each_number(_number, _step, 0, _function), do: :ok

  defp each_number(number, _step, 1, function) do
    function.(number)
    :ok
  end

  defp each_number(number, step, left, function) do
    function.(number)
    each_number(number + step, step, left - 1, function)
  end

  def filter(enumerable, function) when is_function(function, 1),
    do: filter_of(Ampule.list(enumerable, "Enum.filter"), function, [])

  defp filter_of([], _function, kept), do: Enum.reverse(kept)

  defp filter_of([element | rest], function, kept) do
    if function.(element),
      do: filter_of(rest, function, [element | kept]),
      else: filter_of(rest, function, kept)
  end

  def reject(enumerable, function) when is_function(function, 1),
    do: reject_of(Ampule.list(enumerable, "Enum.reject"), function, [])

  defp reject_of([], _function, kept), do: Enum.reverse(kept)

  defp reject_of([element | rest], function, kept) do
    if function.(element),
      do: reject_of(rest, function, kept),
      else: reject_of(rest, function, [element | kept])
  end

  def find(enumerable, function) when is_function(function, 1),
    do: find_of(Ampule.list(enumerable, "Enum.find"), nil, function)

  def find(enumerable, default, function) when is_function(function, 1),
    do: find_of(Ampule.list(enumerable, "Enum.find"), default, function)

  defp find_of([], default, _function), do: default

  defp find_of([element | rest], default, function) do
    if function.(element), do: element, else: find_of(rest, default, function)
  end

  def find_index(enumerable, function) when is_function(function, 1),
    do: index_of(Ampule.list(enumerable, "Enum.find_index"), function, 0)

  defp index_of([], _function, _index), do: nil

  defp index_of([element | rest], function, index) do
    if function.(element), do: index, else: index_of(rest, function, index + 1)
  end

  def flat_map(enumerable, function) when is_function(function, 1),
    do: flat_of(Ampule.list(enumerable, "Enum.flat_map"), function, [])

  defp flat_of([], _function, made), do: Ampule.concat(Enum.reverse(made), "Enum.flat_map")

  defp flat_of([element | rest], function, made),
    do: flat_of(rest, function, [function.(element) | made])

  def group_by(enumerable, key_function) when is_function(key_function, 1),
    do: group_of(Ampule.list(enumerable, "Enum.group_by"), key_function, [])

  def group_by(enumerable, key_function, value_function)
      when is_function(key_function, 1) and is_function(value_function, 1),
      do: group_of(Ampule.list(enumerable, "Enum.group_by"), key_function, value_function, [])

  defp group_of([], _key_function, pairs), do: Ampule.groups(pairs)

  defp group_of([element | rest], key_function, pairs),
    do: group_of(rest, key_function, [{key_function.(element), element} | pairs])

  defp group_of([], _key_function, _value_function, pairs), do: Ampule.groups(pairs)

  defp group_of([element | rest], key_function, value_function, pairs) do
    pair = {key_function.(element), value_function.(element)}
    group_of(rest, key_function, value_function, [pair | pairs])
  end

  def map(enumerable, function) when is_function(function, 1),
    do: Enum.reverse(map_of(Ampule.items(enumerable, "Enum.map"), function, []))

  defp map_of([], _function, made), do: made
  defp map_of([element | rest], function, made), do: map_of(rest, function, [function.(element) | made])

  def map_join(enumerable, function) when is_function(function, 1),
    do: Enum.join(Enum.reverse(map_of(Ampule.items(enumerable, "Enum.map_join"), function, [])))

  def map_join(enumerable, joiner, function) when is_binary(joiner) and is_function(function, 1),
    do: Enum.join(Enum.reverse(map_of(Ampule.items(enumerable, "Enum.map_join"), function, [])), joiner)

  def max_by(enumerable, function) when is_function(function, 1),
    do: max_of(Ampule.some(enumerable, "Enum.max_by"), function)

  defp max_of([element | rest], function), do: max_of(rest, function, element, function.(element))

  defp max_of([], _function, best, _key), do: best

  defp max_of([element | rest], function, best, key) do
    other = function.(element)

    if other > key,
      do: max_of(rest, function, element, other),
      else: max_of(rest, function, best, key)
  end

  def min_by(enumerable, function) when is_function(function, 1),
    do: min_of(Ampule.some(enumerable, "Enum.min_by"), function)

  defp min_of([element | rest], function), do: min_of(rest, function, element, function.(element))

  defp min_of([], _function, best, _key), do: best

  defp min_of([element | rest], function, best, key) do
    other = function.(element)

    if other < key,
      do: min_of(rest, function, element, other),
      else: min_of(rest, function, best, key)
  end

  def reduce(enumerable, function) when is_function(function, 2),
    do: reduce_first(Ampule.some(enumerable, "Enum.reduce"), function)

  defp reduce_first([first | rest], function), do: reduce_of(rest, first, function)

  def reduce(enumerable, acc, function) when is_function(function, 2) do
    if Ampule.range?(enumerable),
      do: reduce_numbers(enumerable.first, enumerable.step, Enum.count(enumerable), acc, function),
      else: reduce_of(Ampule.list(enumerable, "Enum.reduce"), acc, function)
  end

  defp reduce_of([], acc, _function), do: acc
  defp reduce_of([element | rest], acc, function), do: reduce_of(rest, function.(element, acc), function)

  defp reduce_numbers(_number, _step, 0, acc, _function), do: acc
  defp reduce_numbers(number, _step, 1, acc, function), do: function.(number, acc)

  defp reduce_numbers(number, step, left, acc, function),
    do: reduce_numbers(number + step, step, left - 1, function.(number, acc), function)

  def sort(enumerable, sorter) when is_function(sorter, 2),
    do: merge_all(runs(Ampule.items(enumerable, "Enum.sort"), []), sorter)

  def sort(enumerable, order), do: Ampule.sort(enumerable, order)

  # Every element as a list of its own, and those lists merged two by two until
  # one is left.
  defp runs([], made), do: Enum.reverse(made)
  defp runs([element | rest], made), do: runs(rest, [[element] | made])

  defp merge_all([], _sorter), do: []
  defp merge_all([sorted], _sorter), do: sorted
  defp merge_all(runs, sorter), do: merge_all(merge_pairs(runs, sorter, []), sorter)

  defp merge_pairs([], _sorter, made), do: Enum.reverse(made)
  defp merge_pairs([last], _sorter, made), do: Enum.reverse([last | made])

  defp merge_pairs([one, other | rest], sorter, made),
    do: merge_pairs(rest, sorter, [merge(one, other, sorter, []) | made])

  defp merge([], right, _sorter, made), do: Enum.reverse(made, right)
  defp merge(left, [], _sorter, made), do: Enum.reverse(made, left)

  # Elixir takes true and false from a sorter and nothing else.
  defp merge([one | left], [other | right], sorter, made) do
    case sorter.(one, other) do
      true -> merge(left, [other | right], sorter, [one | made])
      false -> merge([one | left], right, sorter, [other | made])
      answer -> Ampule.refuse("Enum.sort", "true or false from its function", answer)
    end
  end

  def sort_by(enumerable, function) when is_function(function, 1),
    do: Ampule.sort_keyed(keyed(Ampule.items(enumerable, "Enum.sort_by"), function, []))

  def sort_by(enumerable, function, order) when is_function(function, 1),
    do: Ampule.sort_keyed(keyed(Ampule.items(enumerable, "Enum.sort_by"), function, []), order)

  defp keyed([], _function, pairs), do: pairs

  defp keyed([element | rest], function, pairs),
    do: keyed(rest, function, [{function.(element), element} | pairs])

  def split_with(enumerable, function) when is_function(function, 1),
    do: split_of(Ampule.list(enumerable, "Enum.split_with"), function, [], [])

  defp split_of([], _function, yes, no), do: {Enum.reverse(yes), Enum.reverse(no)}

  defp split_of([element | rest], function, yes, no) do
    if function.(element),
      do: split_of(rest, function, [element | yes], no),
      else: split_of(rest, function, yes, [element | no])
  end

  def take_while(enumerable, function) when is_function(function, 1),
    do: take_of(Ampule.list(enumerable, "Enum.take_while"), function, [])

  defp take_of([], _function, taken), do: Enum.reverse(taken)

  defp take_of([element | rest], function, taken) do
    if function.(element), do: take_of(rest, function, [element | taken]), else: Enum.reverse(taken)
  end
  """

  @moduledoc Docs.page(
               "Enum",
               """
               The functions of the library that go through something element by element.

               What they go through is a list, a map or a range. A map is gone through as pairs
               of a key and a value, in the order of the keys. Each of them gives a list, a
               value or a map, and never something lazy: there are no streams.

               The functions that take a function are written in the language of scripts. They
               cost what their steps cost, a run can pause in the middle of one, and the
               function that they are given can do all that a script can do, calling an effect
               included. A function that makes a list has all of it at once, so it makes as many
               elements as a call can make. `Enum.each/2` and `Enum.reduce/3` make no list, and
               go through a range of any length.

               The numbers of a range that do not fit in 64 bits take room of their own. A
               list of them costs a step for every 64 bytes of the numbers besides, and one
               call makes no more of them than the limit `:value_bytes` has room for: 6,898
               numbers of 1,024 bits with the default limits.

               Counting a range, or finding one of its numbers by its place, is a division
               of its length by its step. With numbers of more than 1,024 bits that costs
               by their sizes, as every function of the library does that is given such
               numbers: `Ampule.Library` has the costs. `Enum.sum/1` multiplies the number
               of numbers by the sum of the first and the last besides, which costs a step
               for every 8,192 in the product of the bytes of the two.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: @script}

  # A range of a script, which has whole numbers and a step that is not 0.
  defguardp is_range(value)
            when is_struct(value, Range) and is_integer(:erlang.map_get(:first, value)) and
                   is_integer(:erlang.map_get(:last, value)) and
                   is_integer(:erlang.map_get(:step, value)) and
                   :erlang.map_get(:step, value) != 0

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:all?, [list], limits) when is_list(list), do: all(list, 0, limits)
  def call(:all?, [other], _limits) when is_plain_map(other) or is_range(other), do: {:ok, true}

  def call(:any?, [list], limits) when is_list(list), do: any(list, 0, limits)
  def call(:any?, [map], _limits) when is_plain_map(map), do: {:ok, map_size(map) > 0}
  def call(:any?, [range], _limits) when is_range(range), do: {:ok, Range.size(range) > 0}

  def call(:at, [enumerable, index], limits), do: call(:at, [enumerable, index, nil], limits)

  def call(:at, [list, index, default], limits) when is_list(list) and is_integer(index) do
    with {:ok, count} <- Tools.walked(list, "Enum.at", limits),
         do: {:ok, Enum.at(list, index, default), bsr(count, 2)}
  end

  def call(:at, [range, index, default], _limits) when is_range(range) and is_integer(index),
    do: {:ok, Enum.at(range, index, default), 1}

  def call(:at, [map, index, default], limits) when is_plain_map(map) and is_integer(index) do
    with {:ok, pairs, cost} <- Tools.pairs(map, "Enum.at", limits),
         do: {:ok, Enum.at(pairs, index, default), cost + bsr(map_size(map), 2)}
  end

  def call(:chunk_every, [enumerable, count], limits) when is_integer(count) and count > 0 do
    with {:ok, list, size, cost} <- Tools.items(enumerable, "Enum.chunk_every", limits),
         do: {:ok, Enum.chunk_every(list, count), cost + 2 * size}
  end

  def call(:chunk_every, [_enumerable, count], _limits) when is_integer(count) do
    needs = "a whole number above 0 as its second argument"
    {:error, :bad_argument, ["Enum.chunk_every", needs, count]}
  end

  def call(:concat, [enumerables], limits) when is_list(enumerables),
    do: concat(enumerables, "Enum.concat", limits)

  def call(:concat, [left, right], limits) do
    with {:ok, left, count, cost} <- Tools.items(left, "Enum.concat", limits),
         {:ok, right, more} <- Tools.list(right, "Enum.concat", limits) do
      {:ok, left ++ right, cost + more + bsr(count, 2)}
    end
  end

  def call(:count, [list], limits) when is_list(list) do
    with {:ok, count} <- Tools.walked(list, "Enum.count", limits), do: {:ok, count, bsr(count, 3)}
  end

  def call(:count, [map], _limits) when is_plain_map(map), do: {:ok, map_size(map)}

  # A range between the two largest numbers has more numbers than a whole
  # number may be large.
  def call(:count, [range], limits) when is_range(range),
    do: Tools.whole(Range.size(range), limits)

  def call(:drop, [range, amount], limits) when is_range(range) and is_integer(amount) do
    size = Range.size(range)

    if amount >= 0,
      do: part(range, min(amount, size), max(size - amount, 0), "Enum.drop", limits),
      else: part(range, 0, max(size + amount, 0), "Enum.drop", limits)
  end

  def call(:drop, [enumerable, amount], limits) when is_integer(amount) do
    with {:ok, list, cost} <- Tools.list(enumerable, "Enum.drop", limits),
         {:ok, count} <- Tools.walked(list, "Enum.drop", limits),
         # Without the last so many, the others are copied.
         copied = if(amount < 0, do: max(count + amount, 0), else: 0),
         :ok <- Tools.room(copied, "Enum.drop", limits) do
      {:ok, Enum.drop(list, amount), cost + bsr(count, 2) + bsr(copied, 1)}
    end
  end

  def call(:empty?, [list], _limits) when is_list(list), do: {:ok, list == []}
  def call(:empty?, [map], _limits) when is_plain_map(map), do: {:ok, map_size(map) == 0}
  def call(:empty?, [range], _limits) when is_range(range), do: {:ok, Range.size(range) == 0}

  # The long keys are counted by putting them in order: see Tools.long_keys/2.
  def call(:frequencies, [enumerable], limits) do
    name = "Enum.frequencies"

    with {:ok, list, cost} <- Tools.list(enumerable, name, limits),
         {:ok, walked} <- Tools.walked(list, name, limits),
         # Counting an element costs 6. A list that is too long for one call
         # is refused before anything is made of it, and pays for the walk
         # that found that out.
         early = Tools.work(name, cost + 6 * walked, limits),
         :ok <- Tools.charged(early, cost + bsr(walked, 3)),
         {:ok, count, extra} <- keys(list, 0, 0),
         {short, long, longs, bytes} = Tools.long_keys(list, :keys),
         cost = cost + 6 * count + extra + Tools.order_cost(longs, bytes),
         :ok <-
           Tools.charged(Tools.work(name, cost, limits), cost - Tools.order_cost(longs, bytes)),
         sorted = long |> :lists.sort() |> Tools.counted_runs() |> :maps.from_list(),
         counted = :maps.merge(Enum.frequencies(short), sorted),
         :ok <- Tools.charged(Tools.room(map_size(counted), name, limits), cost) do
      {:ok, counted, cost}
    end
  end

  def call(:join, [enumerable], limits), do: call(:join, [enumerable, ""], limits)

  def call(:join, [enumerable, joiner], limits) when is_binary(joiner) do
    with {:ok, list, cost} <- Tools.list(enumerable, "Enum.join", limits),
         do: join(list, joiner, [], 0, Tools.step(limits) - cost, limits)
  end

  def call(function, [range], _limits) when function in [:max, :min] and is_range(range) do
    case Range.size(range) do
      0 -> nothing(function, range)
      size -> {:ok, apply(Kernel, function, [range.first, range.first + (size - 1) * range.step])}
    end
  end

  def call(function, [enumerable], limits) when function in [:max, :min] do
    name = "Enum.#{function}"

    with {:ok, [_first | _rest] = list, cost} <- Tools.list(enumerable, name, limits),
         {:ok, count} <- Tools.walked(list, name, limits),
         {:ok, bytes} <- Tools.ordered(list),
         cost = cost + bsr(count, 1) + bsr(bytes, 3),
         :ok <- Tools.work(name, cost, limits) do
      {:ok, apply(:lists, function, [list]), cost}
    else
      {:ok, [], _cost} -> nothing(function, enumerable)
      error -> error
    end
  end

  def call(:member?, [list, element], limits) when is_list(list),
    do: member(list, element, limits.compare_parts, limits)

  def call(:member?, [range, element], _limits) when is_range(range),
    do: {:ok, is_integer(element) and Enum.member?(range, element)}

  def call(:member?, [map, {key, value}], limits) when is_plain_map(map) and is_key(key) do
    look = Walk.key_cost(key, map_size(map))

    case map do
      %{^key => found} ->
        case member([found], value, limits.compare_parts, limits) do
          {:ok, same?, cost} -> {:ok, same?, cost + look}
          {:error, reason, values, cost} -> {:error, reason, values, cost + look}
        end

      _missing ->
        {:ok, false, look}
    end
  end

  def call(:member?, [map, _element], _limits) when is_plain_map(map), do: {:ok, false}

  def call(:reverse, [enumerable], limits) do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Enum.reverse", limits),
         do: {:ok, :lists.reverse(list), cost + bsr(count, 2)}
  end

  def call(:reverse, [enumerable, tail], limits) do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Enum.reverse", limits),
         {:ok, tail, more} <- Tools.list(tail, "Enum.reverse", limits) do
      {:ok, :lists.reverse(list, tail), cost + more + bsr(count, 2)}
    end
  end

  def call(:sort, [enumerable], limits), do: sort(enumerable, :asc, limits)

  def call(:sum, [range], limits) when is_range(range) do
    size = Range.size(range)
    ends = 2 * range.first + (size - 1) * range.step
    product = size * ends
    # The count of the numbers is multiplied by the sum of the first and the
    # last, and halved. With numbers of more than 1,024 bits that costs what
    # `*` and `div` cost a script: see Walk.product_cost/2.
    cost = Walk.product_cost(size, ends) + Walk.quotient_cost(product, 2)

    with {:ok, sum} <- Tools.whole(div(product, 2), limits), do: {:ok, sum, cost}
  end

  def call(:sum, [enumerable], limits) do
    with {:ok, list, cost} <- Tools.list(enumerable, "Enum.sum", limits),
         {:ok, count} <- Tools.walked(list, "Enum.sum", limits),
         # Adding two whole numbers costs by their size, and they can be as
         # large as the limit says.
         cost = cost + bsr(count * (1 + bsr(limits.integer_bits, 10)), 2),
         # The walk that counted the numbers is paid for when they are too many.
         :ok <- Tools.charged(Tools.work("Enum.sum", cost, limits), bsr(count, 3)),
         {:ok, sum} <- total(list),
         {:ok, sum} <- whole(sum, limits) do
      {:ok, sum, cost}
    end
  end

  def call(:take, [range, amount], limits) when is_range(range) and is_integer(amount) do
    size = Range.size(range)

    if amount >= 0,
      do: part(range, 0, min(amount, size), "Enum.take", limits),
      else: part(range, max(size + amount, 0), min(-amount, size), "Enum.take", limits)
  end

  def call(:take, [enumerable, amount], limits) when is_integer(amount) do
    with {:ok, list, cost} <- Tools.list(enumerable, "Enum.take", limits),
         {:ok, count} <- Tools.walked(list, "Enum.take", limits),
         # The first so many are copied.
         copied = if(amount > 0, do: min(amount, count), else: 0),
         :ok <- Tools.room(copied, "Enum.take", limits) do
      {:ok, Enum.take(list, amount), cost + bsr(count, 2) + bsr(copied, 1)}
    end
  end

  def call(:to_list, [enumerable], limits), do: Tools.list(enumerable, "Enum.to_list", limits)

  def call(:uniq, [enumerable], limits) do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Enum.uniq", limits),
         {long, longs, bytes} = long_places(list, 0, [], 0, 0),
         cost = cost + 8 * count + Tools.order_cost(longs, bytes),
         :ok <- Tools.work("Enum.uniq", cost, limits) do
      again = long |> :lists.sort() |> repeated(%{})

      case uniq(list, 0, again, %{}, [], [], limits.compare_parts) do
        {:ok, kept, left} -> {:ok, kept, cost + limits.compare_parts - left}
        :over -> Tools.over(limits)
      end
    end
  end

  def call(:with_index, [enumerable], limits), do: call(:with_index, [enumerable, 0], limits)

  def call(:with_index, [enumerable, offset], limits) when is_integer(offset) do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Enum.with_index", limits),
         {:ok, last} <- Tools.whole(offset + count, limits),
         {:ok, more} <- Tools.numbers(count, offset, last, "Enum.with_index", limits) do
      {:ok, Enum.with_index(list, offset), cost + count + more}
    end
  end

  def call(:zip, [enumerables], limits) when is_list(enumerables), do: zip(enumerables, limits)
  def call(:zip, [enumerable, other], limits), do: zip([enumerable, other], limits)

  def call(function, arguments, _limits), do: Library.refuse("Enum", function, arguments)

  # ------------------------------------------------------------ for the library itself

  @doc false
  # The elements in order, for Enum.sort/1 and for Enum.sort/2 with :asc or
  # :desc. Elixir puts the largest first by turning the other order around.
  @spec sort(term, :asc | :desc, Limits.t()) :: Tools.result()
  def sort(enumerable, order, limits) when order in [:asc, :desc] do
    with {:ok, list, count, cost} <- Tools.items(enumerable, "Enum.sort", limits),
         {:ok, bytes} <- Tools.ordered(list),
         cost = cost + Tools.order_cost(count, bytes),
         :ok <- Tools.work("Enum.sort", cost, limits) do
      sorted = :lists.sort(list)
      {:ok, if(order == :asc, do: sorted, else: :lists.reverse(sorted)), cost}
    end
  end

  @doc false
  # The elements of the lists of a list as one list, for Enum.concat/1 and for
  # what Enum.flat_map/2 has made. All but the last of them are copied.
  @spec concat(list, String.t(), Limits.t()) :: Tools.result()
  def concat(enumerables, name, limits) when is_list(enumerables) do
    with {:ok, _count} <- Tools.count(enumerables, name, limits),
         {:ok, lists, total, cost} <- lists(enumerables, [], 0, 0, name, limits) do
      {:ok, :lists.append(lists), cost + bsr(total, 2)}
    end
  end

  defp lists([], done, total, cost, _name, _limits), do: {:ok, :lists.reverse(done), total, cost}

  # Listing a map costs by its keys, and each of the maps is held to one step
  # by itself. So what they cost together is looked at before each of them:
  # 21,845 maps of three long keys were listed in one call, which took 692 ms
  # and the steps of 8,590 runs.
  defp lists([enumerable | rest], done, total, cost, name, limits) do
    with :ok <- worked(cost, name, limits),
         {:ok, list, more} <- Tools.list(enumerable, name, limits),
         {:ok, count} <- Tools.count(list, name, limits),
         :ok <- Tools.room(total + count, name, limits) do
      lists(rest, [list | done], total + count, cost + more + 1, name, limits)
    end
  end

  # ------------------------------------------------------------ walking through a list

  # A walk that looks at every element costs a step for every 8 of them, and
  # ends where one step may walk no further.
  defp all([], count, _limits), do: {:ok, true, bsr(count, 3)}

  defp all([element | rest], count, limits) when element not in [nil, false] do
    if count < 8 * Tools.step(limits),
      do: all(rest, count + 1, limits),
      else: Tools.too_far("Enum.all?", limits)
  end

  defp all(_list, count, _limits), do: {:ok, false, bsr(count, 3)}

  defp any([], count, _limits), do: {:ok, false, bsr(count, 3)}

  defp any([element | rest], count, limits) when element in [nil, false] do
    if count < 8 * Tools.step(limits),
      do: any(rest, count + 1, limits),
      else: Tools.too_far("Enum.any?", limits)
  end

  defp any(_list, count, _limits), do: {:ok, true, bsr(count, 3)}

  # The elements of a list are all keys of a map. Gives their number and what
  # hashing them costs.
  defp keys([], count, cost), do: {:ok, count, cost}

  defp keys([element | rest], count, cost) when is_entry_key(element),
    do: keys(rest, count + 1, cost + Walk.key_cost(element))

  defp keys([element | _rest], _count, _cost), do: {:error, :not_a_key, [element]}

  defp nothing(function, enumerable) do
    needs = "a list, a map or a range that is not empty"
    {:error, :bad_argument, ["Enum.#{function}", needs, enumerable]}
  end

  # The pieces are gathered with their size, so a text that would be too large
  # is never made, and the work has an end however long the list is.
  defp join([], _joiner, pieces, size, left, limits) do
    cost = Tools.step(limits) - left + bsr(size, 4)
    {:ok, pieces |> :lists.reverse() |> IO.iodata_to_binary(), cost}
  end

  # The work that was done up to here is charged, like the walk of a comparison
  # that goes over its limit.
  defp join(_list, _joiner, _pieces, _size, left, limits) when left < 0 do
    step = Tools.step(limits)
    {:error, :too_much_work, ["Enum.join", step + 1, step], step}
  end

  defp join([element | rest], joiner, pieces, size, left, limits) do
    with {:ok, text, cost} <- piece(element, limits),
         {pieces, size} = joined(pieces, joiner, text, size),
         # A text that would be too large pays for the pieces that were gathered.
         :ok <- Tools.charged(Tools.fits(size, limits), Tools.step(limits) - left) do
      join(rest, joiner, pieces, size, left - 2 - cost, limits)
    end
  end

  defp joined([], _joiner, text, _size), do: {[text], byte_size(text)}

  defp joined(pieces, joiner, text, size),
    do: {[text, joiner | pieces], size + byte_size(joiner) + byte_size(text)}

  defp piece(text, _limits) when is_binary(text), do: {:ok, text, 0}
  defp piece(nil, _limits), do: {:ok, "", 0}
  defp piece(float, _limits) when is_float(float), do: {:ok, Float.to_string(float), 2}
  defp piece(boolean, _limits) when is_boolean(boolean), do: {:ok, Atom.to_string(boolean), 0}

  defp piece(integer, limits) when is_integer(integer),
    do: Library.Integer.text(integer, "Enum.join", limits)

  defp piece(other, _limits) do
    case Tools.name(other) do
      nil -> {:error, :bad_argument, ["Enum.join", "texts, numbers and atoms to join", other]}
      name -> {:ok, name, 0}
    end
  end

  defp member([], _element, left, limits), do: {:ok, false, limits.compare_parts - left}

  defp member([first | rest], element, left, limits) do
    case Walk.equal(first, element, left, :strict) do
      {true, left} -> {:ok, true, limits.compare_parts - left}
      {false, left} -> member(rest, element, left, limits)
      :over -> Tools.over(limits)
    end
  end

  # Adding raises when the sum is too large for a float, and when a whole
  # number is too large to become one.
  defp total(list) do
    sum(list, 0)
  rescue
    ArithmeticError -> {:error, :float_overflow, []}
  end

  defp sum([], sum), do: {:ok, sum}
  defp sum([number | rest], sum) when is_number(number), do: sum(rest, sum + number)

  defp sum([other | _rest], _sum),
    do: {:error, :bad_argument, ["Enum.sum", "numbers to add", other]}

  defp whole(sum, limits) when is_integer(sum), do: Tools.whole(sum, limits)
  defp whole(sum, _limits), do: {:ok, sum}

  # A number, an atom or a short text is looked up in a map of those that were
  # there before. A long key is not: the ones that were there before are found
  # by putting them all in order with their places (see Tools.long_keys/2), and
  # that gives the places of the ones to leave out. A list, a tuple or a map is
  # compared with each of its kind that was, part by part, and all of that is
  # one comparison with one limit.
  defp uniq([], _place, _again, _seen, _others, kept, left), do: {:ok, :lists.reverse(kept), left}

  defp uniq([element | rest], place, again, seen, others, kept, left) when is_long_key(element) do
    if is_map_key(again, place),
      do: uniq(rest, place + 1, again, seen, others, kept, left),
      else: uniq(rest, place + 1, again, seen, others, [element | kept], left)
  end

  defp uniq([element | rest], place, again, seen, others, kept, left) when is_key(element) do
    if is_map_key(seen, element),
      do: uniq(rest, place + 1, again, seen, others, kept, left),
      else:
        uniq(rest, place + 1, again, Map.put(seen, element, true), others, [element | kept], left)
  end

  defp uniq([element | rest], place, again, seen, others, kept, left) do
    case known(others, element, left) do
      {true, left} ->
        uniq(rest, place + 1, again, seen, others, kept, left)

      {false, left} ->
        uniq(rest, place + 1, again, seen, [element | others], [element | kept], left)

      :over ->
        :over
    end
  end

  # The long keys of a list with their places, their number, and the bytes that
  # comparing them looks at.
  defp long_places([], _place, long, count, bytes), do: {long, count, bytes}

  defp long_places([element | rest], place, long, count, bytes) when is_long_key(element) do
    bytes = bytes + Tools.long_bytes(element)
    long_places(rest, place + 1, [{element, place} | long], count + 1, bytes)
  end

  defp long_places([_other | rest], place, long, count, bytes),
    do: long_places(rest, place + 1, long, count, bytes)

  # The places of the keys that are there for the second time or later, from
  # the keys in order, each with its place: the first of equal ones has the
  # lowest place and comes first.
  defp repeated([{key, _first}, {key, place} | rest], again),
    do: repeated([{key, place} | rest], Map.put(again, place, true))

  defp repeated([_only | rest], again), do: repeated(rest, again)
  defp repeated([], again), do: again

  defp known([], _element, left), do: {false, left}

  defp known([other | rest], element, left) do
    case Walk.equal(other, element, left, :strict) do
      {true, left} -> {true, left}
      {false, left} -> known(rest, element, left)
      :over -> :over
    end
  end

  defp zip(enumerables, limits) do
    with {:ok, width} <- Tools.count(enumerables, "Enum.zip", limits),
         {:ok, columns, rows, cost} <- columns(enumerables, [], nil, bsr(width, 2), limits),
         :ok <- Tools.room(rows, "Enum.zip", limits),
         # Two lists of the most elements that a list can have make as many
         # pairs, as Enum.with_index/1 does. More parts than that is too much.
         :ok <- Tools.room(bsr(width * rows, 1), "Enum.zip", limits),
         {:ok, more} <- numbers(columns, rows, limits) do
      lists = Enum.map(columns, &if(is_range(&1), do: part(&1, 0, rows), else: &1))
      {:ok, Enum.zip(lists), cost + width * rows + width + more}
    end
  end

  # What the numbers of the ranges cost beyond their elements when they do not
  # fit in a word of the machine. The numbers of all such ranges are held to
  # one limit together, as those of the largest: see Tools.numbers/5.
  defp numbers(columns, rows, limits) do
    large =
      for range <- columns, is_range(range), rows > 0 do
        {from, to} = ends(range, 0, rows)
        if is_long_key(from) or is_long_key(to), do: [from, to], else: []
      end

    case Enum.concat(large) do
      [] ->
        {:ok, 0}

      numbers ->
        count = rows * Enum.count(large, &(&1 != []))
        Tools.numbers(count, Enum.max(numbers), Enum.min(numbers), "Enum.zip", limits)
    end
  end

  # What is zipped, and the number of elements of the shortest. A list or a map
  # is a list here. A range stays what it is, since only as many of its numbers
  # are made as the shortest has elements.
  #
  # Finding the shortest is a walk through each of them, and a script decides
  # how many there are. So each is walked no further than the shortest before
  # it, the walks are counted, and they end where one step may walk no further.
  defp columns([], done, rows, cost, _limits), do: {:ok, :lists.reverse(done), rows || 0, cost}

  defp columns([range | rest], done, rows, cost, limits) when is_range(range) do
    # Counting a range is a division of its numbers: see Walk.range_cost/3.
    cost = cost + Walk.range_cost(range.first, range.last, range.step)

    with :ok <- worked(cost, "Enum.zip", limits) do
      count = min(Range.size(range), Tools.most(limits) + 1)
      columns(rest, [range | done], min(rows || count, count), cost, limits)
    end
  end

  defp columns([enumerable | rest], done, rows, cost, limits) do
    with :ok <- worked(cost, "Enum.zip", limits),
         {:ok, list, more} <- Tools.list(enumerable, "Enum.zip", limits) do
      count = capped(list, rows || Tools.most(limits) + 1)
      columns(rest, [list | done], count, cost + more + 1 + bsr(count, 2), limits)
    end
  end

  # Whether a call that works through several lists can go on to the next. The
  # work that was done up to here is charged.
  defp worked(cost, name, limits) do
    step = Tools.step(limits)
    if cost <= step, do: :ok, else: {:error, :too_much_work, [name, cost, step], cost}
  end

  # The numbers of a range from a place on, that many of them. The others are
  # not made.
  defp part(_range, _start, 0), do: []

  defp part(%Range{step: step} = range, start, count) do
    {from, to} = ends(range, start, count)
    Enum.to_list(Range.new(from, to, step))
  end

  defp part(range, start, count, name, limits) do
    {from, to} = ends(range, start, count)

    with :ok <- Tools.room(count, name, limits),
         {:ok, more} <- Tools.numbers(count, from, to, name, limits),
         do: {:ok, part(range, start, count), bsr(count, 2) + more}
  end

  # The first and the last of those numbers.
  defp ends(%Range{first: first, step: step}, start, count) do
    from = first + start * step
    {from, from + (count - 1) * step}
  end

  # The number of elements of a list, or the cap for a list of that many or
  # more: the walk goes no further.
  defp capped(_list, 0), do: 0

  defp capped(list, cap) do
    case Walk.count(list, cap - 1) do
      {:ok, count} -> count
      :over -> cap
    end
  end
end
