defmodule Ampule.LibraryLoadTest do
  @moduledoc false
  # A function of the library that is written in Elixir is one step of a run,
  # and a run cannot pause inside it. So each of them must be done in the time
  # that the steps it charges stand for, and with memory that is not far above
  # what it is given and what it makes.
  #
  # Here every one of them is called with the largest and the most awkward
  # values that the limits allow: a megabyte of text of several kinds, lists
  # and tuples of 65,536 elements, maps of 30,000 and of 65,536 entries. A
  # function that takes several values gets them from one of a few sets, so
  # that every function meets every kind. Every call is made in a process of
  # its own, which has what the call is given and nothing else, under the limit
  # on memory that a process of a run should have at the least (design 9.3).
  #
  # Time is measured against the script language on the same machine: a step of
  # a native function may take as long as a few steps of a script, and no call
  # longer than the most that one step may cost.
  use ExUnit.Case, async: false

  alias Ampule.Library
  alias Ampule.Library.Internal
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Test.Colliding
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Script

  @memory 32 * 1024 * 1024

  # How many steps of a script one charged step of the library may take, and
  # what a call may take besides.
  @times 8
  @slack_micros 3_000

  # The same in a run that holds much. Garbage is collected more often there,
  # and at some sizes of what is held every collection copies all of it. A text
  # of letters with accents or of Korean takes more than the others, which is
  # known (threat model, section 6, item 1).
  @times_holding 16
  @times_known 40

  @modules ["Kernel" | Library.modules()]

  # Which value of a set a parameter gets, by its name.
  @values %{
    "text" => :text,
    "pattern" => :pattern,
    "prefix" => :pattern,
    "suffix" => :pattern,
    "replacement" => :joiner,
    "joiner" => :joiner,
    "padding" => :padding,
    "list" => :list,
    "tail" => :list,
    "keys" => :list,
    "enumerable" => :enumerable,
    "enumerables" => :enumerables,
    "map" => :map,
    "key" => :key,
    "keywords" => :keywords,
    "tuple" => :tuple,
    "index" => :place,
    "start" => :place,
    "amount" => :place,
    "offset" => :place,
    "count" => :count,
    "length" => :count,
    "precision" => :precision,
    "number" => :float,
    "float" => :float,
    "integer" => :integer,
    "value" => :value,
    "element" => :value,
    "default" => :value,
    "first" => :text,
    "second" => :value,
    "range" => :range,
    "options" => :options,
    "regex" => :regex
  }

  # A regular expression of this file, as a script holds it.
  defp regex(source, modifiers), do: %Pattern{source: source, modifiers: modifiers}

  # The patterns of a program that writes the regular expressions among these
  # values: what a function of the library that works with one is called with.
  defp patterns(values) do
    Pattern.table(
      for %Pattern{source: source, modifiers: modifiers} <- values, do: {source, modifiers}
    )
  end

  # What the matcher walks for a regular expression.
  defp compiled(regex), do: Pattern.find(patterns([regex]), regex)

  # A call of a function of the library that is written in Elixir, as the
  # machine makes it.
  defp native(Library.Regex, function, arguments, limits, patterns),
    do: Library.Regex.call(function, arguments, limits, patterns)

  defp native(module, function, arguments, limits, _patterns),
    do: module.call(function, arguments, limits)

  defp sets do
    [
      plain: fn ->
        list = Enum.to_list(1..65_536)

        %{
          text: String.duplicate("aB", 500_000),
          pattern: " ",
          joiner: "-",
          padding: " ",
          list: list,
          enumerable: list,
          enumerables: [list, list],
          map: Map.new(1..30_000, &{&1, &1}),
          key: 5,
          keywords: List.duplicate({:a, 1}, 30_000),
          tuple: List.to_tuple(list),
          place: -1,
          count: 1,
          precision: 0,
          float: 1.5,
          integer: Integer.pow(10, 300),
          value: 0,
          range: 2..-2//1,
          options: [],
          regex: regex("(a|b)*c", "")
        }
      end,
      words: fn ->
        texts = Enum.map(Enum.shuffle(1..65_536), &Integer.to_string/1)
        map = Map.new(1..30_000, &{Integer.to_string(&1), &1})

        %{
          text: String.duplicate("a ", 500_000),
          pattern: [" ", "a", "é", "\r\n"],
          joiner: ", ",
          padding: "é",
          list: texts,
          enumerable: map,
          enumerables: Enum.map(1..30_000, &[&1]),
          map: map,
          key: "nope",
          keywords: Enum.map(1..30_000, &{if(rem(&1, 2) == 0, do: :a, else: :b), &1}),
          tuple: List.to_tuple(texts),
          place: 60_000,
          count: 65_536,
          precision: 15,
          float: 1.0e-300,
          integer: -Integer.pow(10, 300),
          value: String.duplicate("語", 300_000),
          range: 0..-1//2,
          options: [trim: true],
          regex: regex("(\\w+) (\\w+)", "u")
        }
      end,
      wide: fn ->
        floats = Enum.map(Enum.shuffle(1..65_536), &(&1 * 1.5))

        %{
          text: String.duplicate("語", 300_000),
          pattern: "",
          joiner: "",
          padding: "äö€",
          list: floats,
          enumerable: 1..65_536,
          enumerables: [1..65_536, floats],
          map: Map.new(1..65_536, &{&1, &1}),
          key: 65_536,
          keywords: List.duplicate({:b, "b"}, 30_000),
          tuple: List.to_tuple(floats),
          place: 0,
          count: 7,
          precision: 3,
          float: 1.0e300,
          integer: 7,
          value: 1.0e300,
          range: -5..-1//1,
          options: [parts: 60_000],
          regex: regex("\\w+$", "iu")
        }
      end,
      marks: fn ->
        mixed = Enum.map(Enum.shuffle(1..65_536), &if(rem(&1, 2) == 0, do: &1 * 1.0, else: &1))
        long = Enum.shuffle(Enum.map(1..4_000, &(String.duplicate("a", 200) <> to_string(&1))))

        %{
          text: String.duplicate("e" <> String.duplicate("\u{301}", 1_500), 300),
          pattern: "\u{301}",
          joiner: "\u{301}",
          padding: "e\u{301}",
          list: mixed,
          enumerable: long,
          enumerables: [long, mixed, long],
          map: Map.new(long, &{&1, 1}),
          key: 1.5,
          keywords: Enum.map(mixed, &{:c, &1}) |> Enum.take(30_000),
          tuple: {},
          place: -60_000,
          count: 1_000_000,
          precision: 15,
          float: -0.5,
          integer: 0,
          value: mixed,
          range: 1..-1//3,
          options: [trim: true, parts: 2],
          regex: regex("e(.*)x|\\b", "su")
        }
      end,
      spaces: fn ->
        pairs = Enum.map(1..20_000, &{&1, [&1, &1]})

        %{
          text: String.duplicate(" ", 1_000_000),
          pattern: ["\t", "  "],
          joiner: String.duplicate("-", 16),
          padding: "-",
          list: List.duplicate(7, 65_536),
          enumerable: pairs,
          enumerables: [pairs, pairs],
          map: Map.new(pairs),
          key: 20_000,
          keywords: pairs,
          tuple: List.to_tuple(pairs),
          place: 19_999,
          count: 0,
          precision: 1,
          float: 123_456.789,
          integer: Integer.pow(2, 1_023),
          value: {1, [1, 1]},
          range: 0..1_000_000//1,
          options: [parts: 2],
          regex: regex("^( +)+$", "")
        }
      end,
      hangul: fn ->
        list = Enum.to_list(1..65_536)

        %{
          text: String.duplicate("한국어 ", 100_000),
          pattern: "어",
          joiner: "한",
          padding: "한국",
          list: Enum.reverse(list),
          enumerable: Map.new(list, &{&1, &1}),
          enumerables: [list],
          map: Map.new(list, &{Integer.to_string(&1), 1}),
          key: "1",
          keywords: [],
          tuple: {1, "a"},
          place: 65_535,
          count: 400_000,
          precision: 2,
          float: 0.1,
          integer: -1,
          value: "한",
          range: -3..-1//1,
          options: [trim: false],
          regex: regex("[가-힣]+(?<last>어)? ", "u")
        }
      end
    ]
  end

  # Calls that the sets do not make: the worst that was found for a function.
  defp others do
    nested = Enum.reduce(1..60_000, [1], fn _number, list -> [list] end)
    giant = "a" <> String.duplicate("\u{301}", 300_000)
    digits = String.duplicate("9", 250_000)
    same = Enum.map(1..3_000, &{1, [1, &1]})
    pairs = Enum.map(Enum.shuffle(1..65_536), &{&1, &1})
    texts = Enum.map(pairs, fn {key, _value} -> {Integer.to_string(key), 1} end)

    [
      {Library.List, :flatten, [nested]},
      {Library.Kernel, :inspect, [nested]},
      {Library.Enum, :uniq, [same]},
      {Library.Enum, :member?, [same, {1, [1, 0]}]},
      {Library.List, :delete, [same, {1, [1, 0]}]},
      {Library.Integer, :parse, [String.duplicate("0", 1_000_000)]},
      {Library.Integer, :parse, [String.duplicate("7", 1_000_000)]},
      {Library.String, :to_integer, [String.duplicate("7", 308)]},
      {Library.Float, :parse, ["0." <> digits]},
      {Library.Float, :parse, ["1." <> String.duplicate("0", 1_000) <> "e5"]},
      {Library.Float, :parse, [String.duplicate("9", 300) <> "." <> String.duplicate("1", 700)]},
      {Library.String, :to_float, ["1." <> digits]},
      {Library.String, :duplicate, ["ab", 500_000]},
      {Library.String, :contains?,
       [String.duplicate("a", 1_000_000), String.duplicate("a", 999) <> "b"]},
      {Library.String, :reverse, [String.duplicate("語", 40_000)]},
      {Library.String, :reverse, [String.duplicate("👨‍👩‍👧‍👦", 5_000)]},
      {Library.String, :pad_leading, [String.duplicate("é", 100_000), 300_000, "é"]},
      {Library.String, :pad_trailing, ["a", 1_000_000, " "]},
      {Library.String, :replace,
       [String.duplicate("a,", 32_000), ",", String.duplicate("b", 15)]},
      {Library.String, :split, [String.duplicate("é", 60_000), "", []]},
      {Internal, :groups, [pairs]},
      {Internal, :groups, [texts]},
      {Internal, :groups, [Enum.map(pairs, fn {key, value} -> {rem(key, 10), value} end)]},
      {Internal, :sort_keyed, [pairs]},
      {Internal, :sort_keyed, [texts, :desc]},
      {Internal, :concat, [Enum.map(1..30_000, &[&1]), "Enum.flat_map"]},
      {Internal, :items, [Map.new(Enum.take(pairs, 30_000)), "Enum.map"]}
    ] ++
      for(
        function <- ~w(length first last capitalize reverse)a,
        do: {Library.String, function, [giant]}
      ) ++ searches() ++ matches() ++ rows() ++ audited()
  end

  # Keys that all have the same hash, which a map keeps in one row and goes
  # through for each of them (see Ampule.Test.Colliding): as many as the maps
  # of texts above have, and fewer that are long and the same for most of their
  # bytes.
  defp rows do
    for keys <- [Colliding.texts(30_000), Colliding.texts(4_096, String.duplicate("p", 1_024))],
        call <- rows(keys) do
      call
    end
  end

  defp rows(keys) do
    {some, rest} = Enum.split(keys, div(length(keys), 2))
    pairs = Enum.map(keys, &{&1, 1})
    map = Map.new(pairs)
    half = Map.new(some, &{&1, 1})
    other = Map.new(rest, &{&1, 2})
    last = List.last(Enum.sort(keys))
    last_of_half = List.last(Enum.sort(some))

    [
      {Library.Map, :new, [pairs]},
      {Library.Map, :get, [map, last]},
      {Library.Map, :fetch, [map, last]},
      {Library.Map, :has_key?, [map, last]},
      {Library.Map, :put, [map, last, 2]},
      {Library.Map, :put, [half, last, 2]},
      {Library.Map, :put_new, [half, last, 2]},
      {Library.Map, :delete, [map, last]},
      {Library.Map, :take, [map, some]},
      {Library.Map, :take, [half, keys]},
      {Library.Map, :drop, [map, some]},
      {Library.Map, :drop, [half, keys]},
      {Library.Map, :merge, [half, other]},
      {Library.Map, :merge, [map, half]},
      {Library.Map, :keys, [map]},
      {Library.Map, :values, [map]},
      {Library.Map, :to_list, [map]},
      {Library.Enum, :member?, [map, {last, 1}]},
      {Library.Enum, :member?, [half, {last_of_half, 2}]},
      {Library.Enum, :uniq, [keys]},
      {Library.Enum, :uniq, [some ++ some]},
      {Library.Enum, :frequencies, [keys]},
      {Library.Enum, :frequencies, [some ++ some]},
      {Library.Enum, :sort, [keys]},
      {Library.Enum, :zip, [[keys, map]]},
      {Library.Kernel, :==, [map, Map.new(Enum.reverse(pairs))]},
      {Library.Kernel, :inspect, [map]},
      {Internal, :groups, [pairs]},
      {Internal, :groups, [Enum.map(some ++ some, &{&1, 1})]},
      {Internal, :items, [map, "Enum.map"]}
    ]
  end

  # The worst that the check of every function against the rules of design 9.8
  # found (milestone 14). Where a value has one part many times, as a script
  # can make it for a few steps, the call has a function that makes it: sent to
  # the process of the call, it would be there as many times.
  defp audited do
    list = Enum.to_list(1..65_536)
    mixed = Enum.map(Enum.shuffle(list), &if(rem(&1, 2) == 0, do: &1 * 1.0, else: &1))
    column = fn -> Enum.to_list(1..60_000) end
    big = String.duplicate("a", 1_000_000)
    follows = String.duplicate(<<0x80>>, 1_000_000)
    # As long as a text that is no UTF-8 may be for these functions.
    stray = String.duplicate(<<0x80>>, 281_000)
    wide = for number <- 1..32, do: String.duplicate("k", 30_000) <> to_string(100 + number)
    long = for number <- 1..3_000, do: String.duplicate("k", 300) <> to_string(number)
    look_for = for number <- 1..64, do: String.duplicate(<<number>>, 16)

    [
      {Library.Enum, :zip, fn -> [List.duplicate(column.(), 40)] end},
      {Library.Enum, :zip, fn -> [List.duplicate(column.(), 30) ++ [[1, 2]]] end},
      {Library.Enum, :zip, [[list, list]]},
      {Library.Enum, :max, [mixed]},
      {Library.Enum, :min, [mixed]},
      {Library.Enum, :sum, [mixed]},
      {Library.Enum, :take, [list, 65_535]},
      {Library.Enum, :take, [list, -65_535]},
      {Library.Enum, :drop, [list, -65_535]},
      {Library.Enum, :at, [list, 65_535]},
      {Library.Enum, :count, [list]},
      {Library.Enum, :all?, [list]},
      {Library.Enum, :any?, [List.duplicate(nil, 65_536)]},
      {Library.List, :last, [list]},
      {Library.List, :insert_at, [list, 65_535, 0]},
      {Library.List, :delete_at, [list, 65_535]},
      {Library.List, :replace_at, [list, 65_535, 0]},
      {Library.Keyword, :get, [Enum.map(list, &{:a, &1}), :b]},
      {Library.Keyword, :merge, [Enum.map(long, &{%Ampule.Symbol{name: &1}, 1}), [a: 1]]},
      {Library.String, :first, [follows]},
      {Library.String, :last, [stray]},
      {Library.String, :length, [stray]},
      {Library.String, :at, [stray, 1_000_000]},
      {Library.String, :slice, [stray, 0, 1_000_000]},
      {Library.String, :pad_leading, [stray, 9, " "]},
      {Library.String, :upcase, [follows]},
      {Library.String, :downcase, [follows]},
      {Library.String, :capitalize, [follows]},
      {Library.String, :reverse, [String.duplicate(<<0xFF>>, 138_000)]},
      {Library.String, :reverse, [String.duplicate(<<?a, 0xFF>>, 69_000)]},
      {Library.String, :reverse, [String.duplicate(<<"ab", 0xE2, 0x82>>, 34_000)]},
      {Library.String, :starts_with?,
       fn ->
         text = String.duplicate("a", 1_000_000)
         [text, List.duplicate(text, 65_536)]
       end},
      {Library.String, :ends_with?, [big, [big, big, big, big]]},
      {Library.String, :split, [big, look_for]},
      {Library.String, :contains?, [big, look_for]},
      {Library.String, :replace, [big, look_for, "-"]},
      {Library.String, :split, [big, [big, big, big, big, big]]},
      {Library.Map, :put, [Map.new(wide, &{&1, 1}), "one more", 1]},
      {Library.Map, :delete, [Map.new(["one more" | wide], &{&1, 1}), "one more"]},
      {Library.Map, :merge, [Map.new(long, &{&1, 1}), Map.new(long, &{&1, 2})]},
      {Library.Map, :new, [Enum.map(long, &{&1, 1})]},
      {Library.Kernel, :inspect, [Enum.reduce(1..195, [], fn _, inner -> [{:k, inner}] end)]},
      {Library.Kernel, :inspect,
       fn ->
         [Enum.reduce(1..498, [], fn _, x -> [{:k, x} | List.duplicate({:k, 1}, 1_000)] end)]
       end},
      {Library.Kernel, :inspect, [Map.new(Enum.take(wide, 32), &{&1, 1})]},
      {Library.Kernel, :inspect,
       fn -> [List.to_tuple(List.duplicate(List.to_tuple(Enum.to_list(1..65_536)), 1_000))] end}
    ]
  end

  # A search for a regular expression is made of calls that each do a piece of
  # it. Here are the patterns that make a piece as slow as it gets: many ways
  # to match, many groups, long counts, sets of characters that are not of
  # ASCII, and questions about such characters. Each is called at the start of
  # a text and from where the call before it stopped.
  defp searches do
    letters = String.duplicate("ab", 500_000)
    wide = String.duplicate("語", 300_000)

    cases = [
      {"^(a+)+$", "", String.duplicate("a", 1_000_000) <> "b"},
      {"(a|b)*c", "", letters},
      {"a{500}b", "", String.duplicate("a", 1_000_000)},
      {"(?:a?){200}a{200}", "", String.duplicate("a", 1_000_000)},
      {"(?:a|b|ab|ba|aba|bab)*c", "i", letters},
      {String.duplicate("(", 40) <> ".*" <> String.duplicate(")", 40), "s", letters},
      {String.duplicate("(a)?", 60) <> "c", "", letters},
      {"needle", "i", letters},
      {"", "", letters},
      {"\\w+$", "u", wide},
      {"\\bé\\b|\\B語{3}x", "iu", wide},
      {"[ĀĂĄĆĈĊČĎĐĒĔĖĘĚĜĞĠĢĤĦĨĪĬĮİĲĴĶĹĻĽĿŁŃŅŇŊŌŎŐ]+x", "u", wide},
      {"[^ĀĂĄĆĈĊČĎĐĒĔĖĘĚĜĞĠĢĤĦĨĪĬĮİĲĴĶĹĻĽĿŁŃŅŇŊŌŎŐ]+x", "iu", wide},
      {"(?:é|É|e)+$", "iu", String.duplicate("éÉe", 200_000)}
    ]

    for {source, modifiers, text} <- cases,
        pattern = regex(source, modifiers),
        function <- [:regex_first, :regex_all],
        state <- [nil, later(function, pattern, text)],
        do: {Library.Regex, function, [pattern, text, "Regex.scan", state]}
  end

  # Where a search stands after its first piece, or nil when that was all of it.
  defp later(function, pattern, text) do
    arguments = [pattern, text, "Regex.scan", nil]

    case Library.Regex.call(function, arguments, Limits.new(), patterns(arguments)) do
      {:ok, {state}, _cost} -> state
      _done -> nil
    end
  end

  # What is made of the matches that a search found: as many of them as one
  # call takes, with as many groups as a pattern can have.
  defp matches do
    commas = String.duplicate("a,", 32_768)
    comma = regex("(,)", "")
    {:ok, found} = Pattern.scan(compiled(comma), commas)

    nested = regex(String.duplicate("(", 60) <> "a*" <> String.duplicate(")", 60), "")
    letters = String.duplicate("a", 16_000) <> "b"
    {:ok, runs} = Pattern.scan(compiled(nested), String.duplicate("ab", 4_000))
    {:ok, [whole | _rest]} = Pattern.scan(compiled(nested), letters)
    function = %Ampule.Function{index: 1, arity: 8, env: %{}}

    [
      {Library.Regex, :regex_scan, [comma, commas, found, "Regex.scan"]},
      {Library.Regex, :regex_scan, [nested, String.duplicate("ab", 4_000), runs, "Regex.scan"]},
      {Library.Regex, :regex_split, [comma, commas, found, {0, false}, "Regex.split"]},
      {Library.Regex, :regex_split, [comma, commas, found, {0, true}, "Regex.split"]},
      {Library.Regex, :regex_replace, [comma, commas, found, "\\1\\1--\\0", "Regex.replace"]},
      {Library.Regex, :regex_replace,
       [comma, commas, found, String.duplicate("\\1", 5), "Regex.replace"]},
      {Library.Regex, :regex_replace,
       [comma, "a,", Enum.take(found, 1), String.duplicate("\\1x", 250_000), "Regex.replace"]},
      {Library.Regex, :regex_replace,
       [comma, "a,", Enum.take(found, 1), String.duplicate("\\", 1_000_000), "Regex.replace"]},
      {Library.Regex, :regex_arguments, [comma, commas, found, function, "Regex.replace"]},
      {Library.Regex, :regex_arguments,
       [nested, String.duplicate("ab", 4_000), runs, function, "Regex.replace"]},
      {Library.Regex, :regex_put,
       [comma, commas, found, List.duplicate("xyz", 32_768), "Regex.replace"]},
      {Library.Regex, :regex_captures, [nested, letters, whole, "Regex.run"]},
      {Library.Regex, :regex_named, [nested, letters, whole, "Regex.named_captures"]},
      {Library.Regex, :regex_split_options, [[trim: true, parts: 2], "Regex.split"]},
      {Library.Regex, :regex_replace_options, [[global: false], function, "Regex.replace"]}
    ]
  end

  test "no call takes longer than its steps stand for, or more memory than a run has" do
    unit = Script.nanoseconds_of_a_step()
    limits = Limits.new()
    most = time(Tools.step(limits), unit)

    groups =
      [{:others, fn -> others() end} | Enum.map(sets(), fn {name, values} -> {name, values} end)]

    found =
      groups
      |> Task.async_stream(&group(&1, limits, unit, most),
        max_concurrency: max(div(System.schedulers_online(), 4), 1),
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, found} -> found end)

    assert found == []
  end

  # A call that leaves much garbage takes longer in a run that holds much, and
  # how much longer goes up and down with the size of what is held: with 480,000
  # elements of a list a call took five times what it took with 510,000. So
  # each call is made with many sizes, and the worst one counts.
  test "a run that holds much does not make a charged step many times as long" do
    unit = Script.nanoseconds_of_a_step()
    limits = Limits.new()

    calls =
      for {times, calls} <- [{@times_holding, garbage()}, {@times_known, wide_garbage()}],
          call <- calls,
          held <- held(),
          do: {call, held, times * unit}

    found =
      calls
      |> Task.async_stream(
        fn {call, held, nanoseconds} -> slow(call, held, nanoseconds, limits, 3) end,
        max_concurrency: max(div(System.schedulers_online(), 8), 1),
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, slow} -> List.wrap(slow) end)

    assert found == []
  end

  test "every function that is written in Elixir is called" do
    for module <- @modules, entry <- Library.entries(module), entry.kind == :native do
      for parameter <- entry.parameters do
        assert is_map_key(@values, String.replace(parameter, ~r/\d$/, "")),
               "#{module}.#{entry.name}: no value for the parameter #{parameter}"
      end
    end

    for {name, values} <- sets() do
      assert Enum.sort(Map.keys(values.())) == Enum.sort(Enum.uniq(Map.values(@values))),
             "the values of the set #{name}"
    end
  end

  # The calls of one group, made from a process that holds their values. Gives
  # what is wrong with them in a few words each: nothing that is large leaves
  # that process.
  defp group({name, values}, limits, unit, most) do
    outcome =
      Fuzz.guarded(
        fn ->
          calls = calls(name, values.())
          for call <- calls, wrong = wrong(call, limits, unit, most, 3), do: wrong
        end,
        max_heap_bytes: 1024 * 1024 * 1024,
        timeout: 300_000
      )

    case outcome do
      {:ok, found, _micros} -> found
      other -> ["the calls of #{name} ended with #{inspect(other)}"]
    end
  end

  defp calls(:others, calls), do: calls

  defp calls(_name, values) do
    natives =
      for module <- @modules,
          entry <- Library.entries(module),
          entry.kind == :native,
          arity <- entry.arities do
        arguments =
          entry.parameters
          |> Enum.take(arity)
          |> Enum.map(&Map.fetch!(values, Map.fetch!(@values, String.replace(&1, ~r/\d$/, ""))))

        {Module.safe_concat(Library, module), String.to_existing_atom(entry.name), arguments}
      end

    # What is written in Elixir behind a function that is written in the
    # language of scripts: String.split/3 and String.replace/3 with a pattern
    # that is a text, and the first piece of a search for a regular expression.
    natives ++
      [
        {Internal, :string_split, [values.text, values.pattern, values.options]},
        {Internal, :string_replace, [values.text, values.pattern, values.joiner]},
        {Library.Regex, :regex_first, [values.regex, values.text, "Regex.run", nil]},
        {Library.Regex, :regex_all, [values.regex, values.text, "Regex.scan", nil]}
      ]
  end

  # Nil, or what is wrong with a call. A call that is too slow is made again:
  # one that is slow once was held up by something else.
  defp wrong({module, function, arguments} = call, limits, unit, most, tries) do
    measured =
      Fuzz.guarded(
        fn ->
          arguments = if is_function(arguments, 0), do: arguments.(), else: arguments
          patterns = patterns(arguments)

          {micros, result} =
            :timer.tc(fn -> native(module, function, arguments, limits, patterns) end)

          {micros, allowed(result, unit, most)}
        end,
        max_heap_bytes: @memory,
        timeout: 60_000
      )

    case measured do
      {:ok, {micros, allowed}, _micros} when micros <= allowed ->
        nil

      {:ok, {_micros, _allowed}, _all} when tries > 1 ->
        wrong(call, limits, unit, most, tries - 1)

      {:ok, {micros, allowed}, _all} ->
        "#{inspect(module)}.#{function} took #{micros} µs, and may take #{allowed}"

      other ->
        "#{inspect(module)}.#{function} ended with #{inspect(other)}"
    end
  end

  # The calls that leave the most garbage for what they charge.
  defp garbage do
    stray = String.duplicate(<<0xFF>>, 281_000)
    second = String.duplicate(<<?a, 0xFF>>, 140_000)
    # Half of that, where a place is counted from the end.
    half = binary_part(stray, 0, 140_500)
    spaces = String.duplicate(" ", 1_000_000)

    [
      {:length, [stray]},
      {:length, [second]},
      {:last, [stray]},
      {:at, [stray, 1_000_000]},
      {:at, [half, -1]},
      {:slice, [stray, 0, 1_000_000]},
      {:slice, [half, 1..-1//1]},
      {:pad_leading, [stray, 9]},
      {:split, [spaces]},
      {:split, [String.duplicate("\r\n", 500_000)]},
      {:split, [spaces, " ", [trim: true]]}
    ]
  end

  defp wide_garbage do
    [
      {:length, [String.duplicate("한국어 ", 100_000)]},
      {:length, [String.duplicate("e\u{301}", 333_000)]},
      {:length, [String.duplicate("\r\n", 500_000)]}
    ]
  end

  # What a run holds, by its size: elements of a list, and texts that the VM
  # keeps outside the heap.
  defp held do
    for(count <- 500_000..780_000//40_000, do: {:elements, count}) ++
      for count <- 20_000..40_000//5_000, do: {:texts, count}
  end

  defp hold({:elements, count}), do: Enum.to_list(1..count)
  defp hold({:texts, count}), do: Enum.map(1..count, fn _ -> String.duplicate("a", 65) end)

  # Nil, or what is wrong with a call of a function of String in a process that
  # holds something. A charged step may take so many nanoseconds.
  defp slow({function, arguments} = call, held, nanoseconds, limits, tries) do
    measured =
      Fuzz.guarded(
        fn ->
          kept = hold(held)

          {micros, {:ok, _value, cost}} =
            :timer.tc(fn -> Library.String.call(function, arguments, limits) end)

          # Asked for after the call, so that the process holds it until then.
          {micros, @slack_micros + div(nanoseconds * cost, 1_000), length(kept)}
        end,
        max_heap_bytes: 128 * 1024 * 1024,
        timeout: 60_000
      )

    case measured do
      {:ok, {micros, allowed, _count}, _all} when micros <= allowed ->
        nil

      {:ok, _measured, _all} when tries > 1 ->
        slow(call, held, nanoseconds, limits, tries - 1)

      {:ok, {micros, allowed, _count}, _all} ->
        "String.#{function} of #{inspect(hd(arguments), limit: 4, printable_limit: 8)} with " <>
          "#{inspect(held)} took #{micros} µs, and may take #{allowed}"

      other ->
        "String.#{function} with #{inspect(held)} ended with #{inspect(other)}"
    end
  end

  # The time that a call may take, in microseconds, by what it charged. A call
  # that is refused ends the run, so it may take what the largest step may.
  defp allowed({:ok, _value, cost}, unit, most), do: min(time(cost, unit), most)
  defp allowed({:ok, _value}, unit, _most), do: time(1, unit)
  defp allowed({:error, _reason, _values, cost}, unit, most), do: min(time(cost, unit), most)
  defp allowed({:error, _reason, _values}, _unit, most), do: most

  defp time(steps, unit), do: @slack_micros + div(@times * unit * steps, 1_000)
end
