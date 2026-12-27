defmodule Ampule.LibraryFuzzTest do
  @moduledoc false
  # A function of the library has the name of a function of Elixir, so it must
  # give what that function gives. Here every one of them is called with random
  # arguments of the kinds that it takes, and now and then of other kinds, and
  # Elixir is called with the same text.
  #
  # Where a script gets a value, Elixir must give the same value. Where Elixir
  # raises, a script must get an error. A script may get an error where Elixir
  # gives a value: the library leaves out what it cannot do safely, such as an
  # order between a number and a text. That must stay rare, and the reasons
  # are a short list.
  #
  # Elixir evaluates the calls here. That is safe because the test makes them:
  # nothing that a script writer wrote ever reaches Elixir's evaluator. A call
  # can still ask Elixir for more than the machine has, so Elixir is asked in a
  # process with a limit on its memory and its time, and only about a call
  # that a script was not refused for a limit.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Library
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Test.Fuzz

  @moduletag :fuzz
  @moduletag timeout: :infinity

  @modules ["Kernel" | Library.modules()]

  # The calls of one function at the base size of the fuzz tests.
  @calls_of_a_function 12

  # Why a script may get an error where Elixir gives a value.
  @left_out [
    # Elixir has an order for any two values. A script has one for two numbers
    # and for two texts.
    :not_ordered,
    # Elixir takes a list of numbers for a text, a range that counts down for
    # a slice, and more of that kind. The library takes what its pages say.
    :bad_argument,
    # A range that counts down is written with its step.
    :range_without_step,
    # A key of a map is a number, an atom or a text.
    :not_a_key
  ]

  # What a script can still have where Elixir gives a value of any size.
  @limits [
    :list_too_large,
    :value_too_large,
    :number_too_large,
    :too_much_work,
    :result_too_large
  ]

  # The keys of the maps of the calls: of one kind in a map.
  @ordered_keys [~w("a" "b" "k" "é"), ~w(1 2 3 40)]
  @keys [~w(:a :b :c :d) | @ordered_keys]

  for seed <- Fuzz.seeds(), module <- @modules do
    property "a function of #{module} gives what Elixir gives (seed #{seed})" do
      module = unquote(module)
      functions = for entry <- Library.entries(module), arity <- entry.arities, do: {entry, arity}
      Process.put(:verdicts, %{})

      check all {entry, arity} <- member_of(functions),
                kind <- kind(),
                arguments <- arguments(module, entry, arity, kind),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(@calls_of_a_function * length(functions)) do
        source = call(module, entry.name, arguments)
        verdict = verdict(source)
        Process.put(:verdicts, Map.update(Process.get(:verdicts), verdict, 1, &(&1 + 1)))

        assert verdict in [:same, :both_fail, :left_out, :over_a_limit],
               "#{source}\n#{inspect(verdict, limit: 20, printable_limit: 200)}"
      end

      verdicts = Process.get(:verdicts)
      same = Map.get(verdicts, :same, 0)
      left_out = Map.get(verdicts, :left_out, 0) + Map.get(verdicts, :over_a_limit, 0)

      # The calls must be good enough to tell: most of them give a value in
      # both, and few are refused here alone. A module with few functions gets
      # few calls, and a few more of them can be refused by chance: that is
      # what the 40 are for, which count for nothing in a long run.
      assert same * 2 >= Enum.sum(Map.values(verdicts)), inspect(verdicts)
      assert left_out * 10 <= same + 40, inspect(verdicts)
    end
  end

  # The random calls above have short texts. A long text is gone through in
  # pieces of 4,096 bytes, for its characters and for its case, and the pieces
  # must add up to what Elixir gives for the whole. The pieces of text here are
  # those that such a cut can go wrong on: letters whose other case is longer,
  # characters of several code points, and one of nearly 4,096 bytes.
  @pieces [
            [
              "a",
              "Z",
              " ",
              "\t",
              "\n",
              "\r\n",
              "\r",
              "é",
              "ß",
              "ǆ",
              "İ",
              "Σ",
              "σ",
              "ς",
              "ﬁ",
              "ŉ",
              "ΐ"
            ],
            ["語", "한", "\u{1100}\u{1161}\u{11A8}", "e\u{301}", "\u{600}1", "🇳🇱", "👨‍👩‍👧‍👦", "😀"],
            ["a" <> String.duplicate("\u{301}", 40), "o" <> String.duplicate("\u{308}", 2_040)]
          ]
          |> Enum.concat()

  @long_bytes 60_000

  for seed <- Fuzz.seeds() do
    property "a long text gives what Elixir gives (seed #{seed})" do
      limits = Limits.new()

      check all text <- long_text(),
                places <- list_of(integer(-40..40), length: 4),
                near_the_end <- boolean(),
                step <- integer(1..3),
                padding <- member_of(Enum.filter(@pieces, &(byte_size(&1) <= 256))),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(25) do
        graphemes = String.graphemes(text)
        count = length(graphemes)

        # Where the last piece starts is the start of a character.
        assert {:ok, place} = Tools.characters(text, "String.length")
        assert byte_size(text) - place < 4_096
        <<before::binary-size(^place), rest::binary>> = text
        assert String.graphemes(before) ++ String.graphemes(rest) == graphemes

        for function <- [:length, :upcase, :downcase, :capitalize, :reverse, :first, :last] do
          assert {:ok, value, _cost} = Library.String.call(function, [text], limits)
          assert value == apply(String, function, [text]), "String.#{function}"
        end

        [first, last, start, amount] =
          if near_the_end, do: Enum.map(places, &(&1 + count - 20)), else: places

        calls = [
          at: [first],
          at: [last - count],
          slice: [first..last//step],
          slice: [first..(last - count)//step],
          slice: [start, max(amount, 0)],
          pad_leading: [count + rem(abs(first), 9), padding],
          pad_trailing: [count + rem(abs(last), 9), padding],
          split: [""],
          replace: ["", "-"]
        ]

        for {function, more} <- calls do
          assert {:ok, value, _cost} = Library.String.call(function, [text | more], limits)

          assert value == apply(String, function, [text | more]),
                 "String.#{function} with #{inspect(more, limit: 5, printable_limit: 40)}"
        end
      end
    end
  end

  # A text of some thousands of pieces of a few kinds, so that there are texts
  # without a letter of one byte in them, and texts of one kind of piece.
  defp long_text do
    bind(list_of(member_of(@pieces), min_length: 1, max_length: 4), fn kinds ->
      bind(integer(1_500..6_000), fn count ->
        map(list_of(member_of(kinds), length: count), &within(&1, @long_bytes, []))
      end)
    end)
  end

  defp within([], _left, taken), do: IO.iodata_to_binary(taken)

  defp within([piece | _rest], left, taken) when byte_size(piece) > left,
    do: within([], left, taken)

  defp within([piece | rest], left, taken),
    do: within(rest, left - byte_size(piece), [taken, piece])

  defp call("Kernel", name, arguments), do: "#{name}(#{Enum.join(arguments, ", ")})"
  defp call(module, name, arguments), do: "#{module}.#{name}(#{Enum.join(arguments, ", ")})"

  # The memory that asking Elixir may take. Elixir does what a call says with
  # a number of any size, as in List.duplicate(0, n), so it is asked in a
  # process with a limit, and never about a call that a script is refused for
  # a limit.
  @elixir_memory 256 * 1024 * 1024

  # How a call ends in a script and in Elixir. Both are asked in a process of
  # their own, and the test process gets the verdict, which is small.
  defp verdict(source) do
    case Fuzz.guarded(fn -> compare(source) end, max_heap_bytes: @elixir_memory, timeout: 20_000) do
      {:ok, verdict, _micros} -> verdict
      stopped when stopped in [:memory_limit, :timeout] -> stopped(source, stopped)
      other -> {:not_finished, other}
    end
  end

  # Elixir could not do it within the limits of the test. Then a script must
  # not have got a value either.
  defp stopped(source, how) do
    case Fuzz.guarded(fn -> match?({:error, _error}, eval(source)) end) do
      {:ok, true, _micros} -> :both_fail
      _other -> {:too_much_for_elixir, how}
    end
  end

  # The calls are in the bare language with its regular expressions.
  defp eval(source), do: Ampule.eval(source, enable: [:regex])

  defp compare(source) do
    case eval(source) do
      {:error, %Ampule.Error{reason: reason}} when reason in @limits -> :over_a_limit
      given -> compare(given, elixir(source))
    end
  end

  defp compare({:ok, given}, {:ok, expected}) do
    if plain(given) === expected,
      do: :same,
      else: {:different, brief(plain(given)), brief(expected)}
  end

  defp compare({:ok, given}, :raises), do: {:elixir_raises, brief(given)}
  defp compare({:error, %Ampule.Error{reason: :internal}}, _elixir), do: :internal
  defp compare({:error, %Ampule.Error{}}, :raises), do: :both_fail

  defp compare({:error, %Ampule.Error{reason: reason}}, {:ok, expected}),
    do: refused(reason, expected)

  defp compare({:error, diagnostics}, _elixir), do: {:not_compiled, length(diagnostics)}

  defp refused(reason, _expected) when reason in @left_out, do: :left_out
  defp refused(reason, expected), do: {:refused, reason, brief(expected)}

  defp brief(value), do: inspect(value, limit: 20, printable_limit: 200)

  defp elixir(source) do
    {result, _diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          {:ok, source |> Code.eval_string() |> elem(0)}
        rescue
          _exception -> :raises
        catch
          _kind, _reason -> :raises
        end
      end)

    result
  end

  # A value of a script with its atoms as Elixir has them. The names are those
  # that this file wrote.
  defp plain(%Symbol{name: name}), do: String.to_existing_atom(name)
  defp plain(%Range{} = range), do: range
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)

  defp plain(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> plain() |> List.to_tuple()

  defp plain(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {plain(key), plain(value)} end)

  defp plain(other), do: other

  # ------------------------------------------------------------ arguments

  # What the elements of a call are: a call is mostly about one kind of value.
  defp kind, do: frequency([{4, constant(:int)}, {3, constant(:text)}, {1, constant(:float)}])

  # The arguments of a call as texts. A function with an argument that goes
  # with another has them made together.
  defp arguments(module, entry, arity, kind) do
    case together(module, entry.name, arity, kind) do
      nil -> entry.parameters |> Enum.take(arity) |> separately(module, entry, kind)
      generator -> generator
    end
  end

  defp separately(parameters, module, entry, kind) do
    parameters
    |> Enum.map(&frequency([{9, argument(&1, module, entry.name, kind)}, {1, anything()}]))
    |> fixed_list()
  end

  defp together("Enum", "reduce", 3, kind) do
    bind(folds(kind), fn {start, function} ->
      fixed_list([enumerable(kind), constant(start), constant(function)])
    end)
  end

  defp together("Enum", "find", 3, kind),
    do: fixed_list([enumerable(kind), scalar(kind), callback("Enum", "find", kind)])

  # Elixir writes a list of small whole numbers as a text between ~c"". A
  # script has no such text, so the lists here have no whole numbers in them.
  defp together("Kernel", "inspect", 1, _kind) do
    listed =
      map(
        list_of(one_of([text(), a_float(), an_atom()]), max_length: 5),
        &"[#{Enum.join(&1, ", ")}]"
      )

    fixed_list([one_of([any_scalar(), listed, a_tuple(:int), a_map(@ordered_keys)])])
  end

  # What Regex.replace/4 puts in the place of a match: a text, in which \\1
  # stands for a group, or a function. Its only option is global:.
  defp together("Regex", "replace", arity, _kind) do
    replacement =
      member_of(
        [~S|""|, ~S|"-"|, ~S|"\\0\\0"|, ~S|"[\\1]"|, ~S|"\\g{2}!\\9"|, ~S|"a\\\\b"|] ++
          ["fn x -> x <> x end", "fn a, b -> b <> a end", "fn _a, _b, c -> c end"] ++
          ["fn _x -> 1 end", "1"]
      )

    options = member_of(["[]", "[global: false]", "[global: true]"])
    fixed_list(Enum.take([a_regex(), text(), replacement, options], arity))
  end

  defp together(_module, _name, _arity, _kind), do: nil

  defp folds(:int) do
    member_of([
      {"0", "fn x, acc -> x + acc end"},
      {"1", "fn x, acc -> x * acc end"},
      {"[]", "fn x, acc -> [x | acc] end"},
      {"%{}", "fn x, acc -> Map.put(acc, x, true) end"}
    ])
  end

  defp folds(_kind) do
    member_of([
      {~S|""|, "fn x, acc -> acc <> to_string(x) end"},
      {"[]", "fn x, acc -> [x | acc] end"},
      {"0", "fn _x, acc -> acc + 1 end"},
      {"nil", "fn x, _acc -> x end"}
    ])
  end

  defp argument(parameter, module, name, kind) do
    parameter = String.replace(parameter, ~r/\d$/, "")

    cond do
      parameter in ["function", "key_function", "value_function", "sorter"] ->
        callback(module, name, kind)

      parameter == "text" and name in ["parse", "to_integer", "to_float"] ->
        frequency([{4, number_text()}, {1, text()}])

      true ->
        by_name(parameter, {module, name}, kind)
    end
  end

  defp by_name("text", _function, _kind), do: text()
  defp by_name("regex", _function, _kind), do: a_regex()
  defp by_name("number", _function, _kind), do: one_of([an_int(), a_float()])
  defp by_name("integer", _function, _kind), do: an_int()
  defp by_name("float", _function, _kind), do: a_float()
  defp by_name("first", _function, kind), do: scalar(kind)
  defp by_name("second", _function, kind), do: scalar(kind)
  defp by_name("element", _function, kind), do: scalar(kind)
  defp by_name("default", _function, _kind), do: any_scalar()
  defp by_name("acc", _function, kind), do: scalar(kind)

  defp by_name("value", {"Kernel", name}, _kind) when name in ["inspect", "to_string"],
    do: any_scalar()

  defp by_name("value", _function, _kind), do: value()
  defp by_name("tuple", _function, kind), do: a_tuple(kind)
  defp by_name("list", {"List", "flatten"}, kind), do: nested(kind)
  defp by_name("list", _function, kind), do: list(kind)
  defp by_name("tail", _function, kind), do: list(kind)
  defp by_name("enumerable", _function, kind), do: enumerable(kind)
  defp by_name("enumerables", _function, kind), do: several(enumerable(kind))

  # Elixir has no order of its own for keys that are atoms: it goes by when each
  # atom was first used. A script has them by their names. So where the order of
  # a map shows in what a function gives, the keys here are texts or numbers.
  defp by_name("map", {"Map", name}, _kind) when name in ["keys", "values", "to_list"],
    do: a_map(@ordered_keys)

  defp by_name("map", _function, _kind), do: a_map(@keys)

  defp by_name("key", {"Keyword", _name}, _kind),
    do: frequency([{9, member_of(hd(@keys))}, {1, key()}])

  defp by_name("key", _function, _kind), do: key()
  defp by_name("keys", _function, _kind), do: several(key())
  defp by_name("keywords", _function, _kind), do: keywords()
  defp by_name("pattern", _function, _kind), do: pattern()
  defp by_name("prefix", _function, _kind), do: pattern()
  defp by_name("suffix", _function, _kind), do: pattern()
  defp by_name("replacement", _function, _kind), do: short_text()
  defp by_name("padding", _function, _kind), do: short_text()
  defp by_name("joiner", _function, _kind), do: short_text()
  defp by_name("range", _function, _kind), do: range()
  defp by_name("order", _function, _kind), do: member_of([":asc", ":desc"])

  defp by_name("options", _function, _kind) do
    member_of([
      "[]",
      "[trim: true]",
      "[trim: false]",
      "[parts: 1]",
      "[parts: 2]",
      "[parts: :infinity]",
      "[trim: true, parts: 3]"
    ])
  end

  defp by_name(place, _function, _kind) when place in ["index", "start", "amount", "offset"],
    do: whole(-5..9)

  defp by_name(count, _function, _kind) when count in ["count", "length", "precision"],
    do: frequency([{9, whole(0..9)}, {1, whole(-2..-1)}])

  defp whole(range), do: map(integer(range), &Integer.to_string/1)

  # ------------------------------------------------------------ values

  defp an_int do
    frequency([
      {8, whole(-9..12)},
      {1, member_of(~w(255 1000000 -1000000 1180591620717411303424))}
    ])
  end

  defp a_float,
    do: member_of(~w(0.0 0.5 -0.5 1.0 1.5 2.25 -3.75 2.5 3.14159 1.0e10 1.0e-3 123456.789))

  @pieces ["a", "b", "c", "A", "Z", "aB", " ", "  ", "\n", "\r\n", "-", ",", "é", "ß", "İ", "ǆ"] ++
            ["σ", "Σ", "語", "👨‍👩‍👧‍👦", "e\u{301}", "1", "42", "x=1", "\t"]

  defp text do
    @pieces
    |> member_of()
    |> list_of(max_length: 7)
    |> map(&inspect(Enum.join(&1)))
  end

  defp short_text, do: map(list_of(member_of(@pieces), max_length: 2), &inspect(Enum.join(&1)))

  defp number_text do
    member_of(
      Enum.map(
        ~w(12 -7 +5 3.5 -0.25 1.0e3 1e5 007 1_000 2. .5 0x1F 9999999999999999999999 abc 4kg) ++
          ["", " 4", "4 apples", "1.5 kg", "- 3"],
        &inspect/1
      )
    )
  end

  defp an_atom, do: member_of(~w(:a :b :c :ok :error nil true false))

  defp scalar(:int), do: an_int()
  defp scalar(:text), do: text()
  defp scalar(:float), do: a_float()

  defp any_scalar, do: one_of([an_int(), text(), a_float(), an_atom()])

  defp list(kind) do
    frequency([
      {9, map(list_of(scalar(kind), max_length: 7), &"[#{Enum.join(&1, ", ")}]")},
      {1, map(list_of(any_scalar(), max_length: 5), &"[#{Enum.join(&1, ", ")}]")}
    ])
  end

  defp nested(kind) do
    one_of([scalar(kind), list(kind)])
    |> list_of(max_length: 4)
    |> map(&"[#{Enum.join(&1, ", ")}]")
    |> list_of(max_length: 3)
    |> map(&"[#{Enum.join(&1, ", ")}]")
  end

  defp a_tuple(kind), do: map(list_of(scalar(kind), max_length: 4), &"{#{Enum.join(&1, ", ")}}")

  defp several(generator), do: map(list_of(generator, max_length: 3), &"[#{Enum.join(&1, ", ")}]")

  defp enumerable(kind),
    do: frequency([{6, list(kind)}, {2, range()}, {1, a_map(@ordered_keys)}])

  # A range that counts down has its step, as a script must write it.
  defp range do
    bind({integer(-5..9), integer(-5..9), integer(1..3)}, fn {first, last, step} ->
      cond do
        first > last -> constant("#{first}..#{last}//-#{step}")
        step == 1 -> member_of(["#{first}..#{last}", "#{first}..#{last}//1"])
        true -> constant("#{first}..#{last}//#{step}")
      end
    end)
  end

  defp key, do: bind(member_of(@keys), &member_of/1)

  # A map with keys of one kind. Elixir has no order for the keys of a map with
  # more than 32 of them, so these are small.
  defp a_map(kinds) do
    bind({member_of(kinds), list_of(boolean(), length: 4)}, fn {keys, taken} ->
      entries(for {key, true} <- Enum.zip(keys, taken), do: key)
    end)
  end

  defp entries(keys) do
    keys
    |> Enum.map(fn key -> map(any_scalar(), &"#{key} => #{&1}") end)
    |> fixed_list()
    |> map(&"%{#{Enum.join(&1, ", ")}}")
  end

  defp keywords do
    {member_of(~w(a b c)), any_scalar()}
    |> map(fn {key, value} -> "#{key}: #{value}" end)
    |> list_of(max_length: 5)
    |> map(&"[#{Enum.join(&1, ", ")}]")
  end

  # Patterns that are the same in a script and in Elixir. The random ones are
  # in the test of the regular expressions.
  @regexes [
    ~S"~r/a/",
    ~S"~r/b+/",
    ~S"~r/\d+/",
    ~S"~r/\s+/",
    ~S"~r/(a)(b)?/",
    ~S"~r/^a|b$/i",
    ~S"~r/é/u",
    ~S"~r//",
    ~S"~r/(?<first>\w)(?<rest>\w*)/u",
    ~S"~r/[,;-]/",
    ~S"~r/x*/",
    ~S"~r/./s",
    ~S"~r/\b/"
  ]

  defp a_regex, do: member_of(@regexes)

  defp pattern do
    frequency([
      {5, short_text()},
      {2, a_regex()},
      {3, map(list_of(short_text(), min_length: 1, max_length: 3), &"[#{Enum.join(&1, ", ")}]")},
      {1, constant(~S|""|)}
    ])
  end

  defp value do
    frequency([{6, any_scalar()}, {1, list(:int)}, {1, a_tuple(:text)}, {1, a_map(@keys)}])
  end

  # A value of a kind that the parameter may not take.
  defp anything,
    do: one_of([any_scalar(), list(:int), a_map(@ordered_keys), constant("{1, 2}")])

  # ------------------------------------------------------------ functions

  @tests ~w(all? any? count drop_while filter find find_index reject split_with take_while)

  defp callback("Enum", "sort", kind), do: member_of([":asc", ":desc" | sorters(kind)])
  defp callback("Enum", "reduce", kind), do: member_of(folders(kind))
  defp callback("Enum", "flat_map", _kind), do: member_of(lists())
  defp callback("Map", "new", _kind), do: member_of(pairs())
  defp callback("Map", "merge", _kind), do: member_of(mergers())
  defp callback("Map", name, _kind) when name in ["update", "update!"], do: member_of(changes())
  defp callback(_module, name, kind) when name in @tests, do: member_of(tests(kind))
  defp callback(_module, _name, kind), do: member_of(makers(kind))

  defp lists do
    ["fn x -> [x, x] end", "fn _x -> [] end", "fn x -> [x] end", "fn x -> [[x]] end"] ++
      ["fn x -> x end"]
  end

  defp pairs do
    ["fn x -> {x, x} end", "fn x -> {x, 1} end", "fn {k, v} -> {v, k} end"] ++
      ["fn x -> {to_string(x), x} end", "fn x -> x end"]
  end

  defp mergers,
    do: ["fn _k, a, b -> a + b end", "fn _k, a, _b -> a end", "fn k, _a, b -> {k, b} end"]

  defp changes, do: ["fn v -> v end", "fn v -> {v} end", "fn v -> [v] end", "fn v -> v + 1 end"]

  defp sorters(_kind) do
    ["fn a, b -> a <= b end", "fn a, b -> a >= b end", "fn a, b -> a < b end"] ++
      ["fn a, _b -> a end", "fn a -> a end"]
  end

  defp folders(:int),
    do: ["fn x, acc -> x + acc end", "fn x, acc -> max(x, acc) end", "fn x, acc -> x - acc end"]

  defp folders(_kind),
    do: ["fn x, acc -> {x, acc} end", "fn x, _acc -> x end", "fn _x, acc -> acc end"]

  defp tests(:int),
    do: ["fn x -> x > 2 end", "fn x -> rem(x, 2) == 0 end", "&(&1 < 0)" | tests(:any)]

  defp tests(:text) do
    ["fn x -> byte_size(x) > 1 end", ~S|fn x -> x > "b" end|, ~S|&String.contains?(&1, "a")|] ++
      tests(:any)
  end

  defp tests(_kind) do
    ["fn x -> x end", "fn _x -> nil end", "&is_integer/1", "&is_binary/1", "fn _x -> true end"] ++
      ["fn -> true end"]
  end

  defp makers(:int) do
    ["fn x -> x * 2 end", "fn x -> -x end", "fn x -> rem(x, 3) end", "&Integer.to_string/1"] ++
      makers(:any)
  end

  defp makers(:text) do
    ["&String.upcase/1", "&String.length/1", ~S|fn x -> x <> "!" end|, "&String.first/1"] ++
      makers(:any)
  end

  defp makers(_kind) do
    ["fn x -> x end", "fn x -> {x, x} end", "fn x -> [x] end", "&to_string/1", "&is_integer/1"] ++
      ["fn x, y -> {x, y} end"]
  end

  # ------------------------------------------------------------ the test itself

  test "the comparison notices a difference" do
    assert verdict("Enum.sum([1, 2])") == :same
    assert verdict("Enum.max([])") == :both_fail
    assert verdict(~S|Enum.sort([1, "a"])|) == :left_out
    assert verdict("List.duplicate(0, 100000)") == :over_a_limit
    # Elixir would go on until the memory is used up. It is not asked.
    assert verdict("List.duplicate(0, 1180591620717411303424)") == :over_a_limit
    assert verdict("Enum.sum([1.0e308, 1.0e308])") == :both_fail
    assert verdict(~S|Map.keys(%{"b" => 1, "a" => 2})|) == :same
    assert verdict("Map.get(%{b: 1, a: 2}, :b)") == :same
    # Elixir takes a list of small numbers for a text. A script has no such text.
    assert {:different, ~S|"[97, 98]"|, _charlist} = verdict("inspect([97, 98])")
    assert {:not_compiled, 1} = verdict("Enum.sum(")
    assert verdict(~S'Regex.run(~r/(a)|(b)/, "b")') == :same
    assert verdict(~S|String.split("a1b", ~r/\d/)|) == :same
    assert verdict(~S|Regex.run(~r/a/, 1)|) == :both_fail
  end

  test "every function of the library is called" do
    for module <- @modules, entry <- Library.entries(module), arity <- entry.arities do
      generator = bind(kind(), &arguments(module, entry, arity, &1))
      assert [arguments] = Enum.take(generator, 1)
      assert length(arguments) == arity, "#{module}.#{entry.name}/#{arity}"
    end
  end
end
