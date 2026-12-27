defmodule Ampule.LibraryTest do
  use ExUnit.Case, async: true

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Library
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Host
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  doctest Ampule.Library
  doctest Ampule.Library.Kernel
  doctest Ampule.Library.String
  doctest Ampule.Library.Integer
  doctest Ampule.Library.Float
  doctest Ampule.Library.List
  doctest Ampule.Library.Tuple
  doctest Ampule.Library.Map
  doctest Ampule.Library.Keyword
  doctest Ampule.Library.Enum
  doctest Ampule.Library.Regex

  @modules ["Kernel" | Library.modules()]

  # What Elixir gives for a script. The scripts are those of this file and of the
  # tables of the library: nothing that a script writer wrote reaches Elixir.
  defp elixir(script) do
    {result, _diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          {:ok, script |> Code.eval_string() |> elem(0)}
        rescue
          _exception -> :raises
        end
      end)

    result
  end

  # A value of a script with its atoms as Elixir has them. The names are those
  # that this file and the tables of the library wrote.
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp plain(%Symbol{name: name}), do: String.to_atom(name)
  defp plain(%Range{} = range), do: range
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)

  defp plain(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> plain() |> List.to_tuple()

  defp plain(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {plain(key), plain(value)} end)

  defp plain(other), do: other

  defp message(script, opts \\ []), do: Script.error!(script, opts).message

  # The functions that look for a regular expression in a text.
  defp searches?("Regex", entry), do: "text" in entry.parameters

  defp searches?("String", entry),
    do: entry.name in ~w(split replace match?) and length(entry.parameters) > 1

  defp searches?(_module, _entry), do: false

  # The features that the examples of a module need beyond the default ones.
  defp enabled("Regex"), do: [:regex]
  defp enabled(_module), do: []

  describe "the tables" do
    test "the modules are those of the documentation" do
      assert Library.modules() == ~w(String Integer Float List Tuple Map Keyword Enum Regex)

      for module <- Library.modules() do
        assert Code.ensure_loaded?(Module.safe_concat(Ampule.Library, module))
      end
    end

    test "a row of a table is a function of its module, and each function has a row" do
      for module <- Library.modules() do
        rows =
          for entry <- Library.entries(module), arity <- entry.arities, do: {entry.name, arity}

        assert Enum.sort(rows) == Library.functions(module), module
        assert rows == Enum.uniq(rows), module
      end

      kernel = for entry <- Library.entries("Kernel"), do: entry.name
      assert Enum.sort(kernel) == Enum.sort(Library.words())
      assert kernel == ~w(round trunc floor ceil min max put_elem to_string inspect then)
    end

    test "every function says what it gives, and has an example" do
      for module <- @modules, entry <- Library.entries(module) do
        label = "#{module}.#{entry.signature}"
        assert String.length(entry.doc) > 10, label
        assert String.ends_with?(entry.doc, "."), label
        assert entry.examples != [], label
      end
    end

    test "a function that is written in Elixir says what it costs" do
      for module <- @modules, entry <- Library.entries(module) do
        # A function that is written in the language of scripts costs the
        # steps of what it does. One that looks for a regular expression says
        # what the search costs.
        case entry.kind do
          :native -> assert is_binary(entry.steps), "#{module}.#{entry.signature}"
          :script -> assert is_nil(entry.steps) != searches?(module, entry), entry.signature
        end
      end
    end

    # Where a script is refused something that Elixir does: an order of values
    # of two kinds.
    @stricter [~S|max(1, "one")|]

    test "every example gives in Elixir what it gives here" do
      for module <- @modules, entry <- Library.entries(module), example <- entry.examples do
        case example do
          {script, value, enable: features} ->
            assert {:ok, expected} = elixir(value), script
            assert elixir(script) == {:ok, expected}, script
            assert {:ok, given} = Ampule.eval(script, enable: features), script
            assert plain(given) === expected, script
            assert {:error, [_diagnostic]} = Ampule.eval(script), script

          {script, value} ->
            assert {:ok, expected} = elixir(value), script
            assert elixir(script) == {:ok, expected}, script
            assert {:ok, given} = Ampule.eval(script, enable: enabled(module)), script
            assert plain(given) === expected, script

          {script, :error, text} ->
            assert message(script) == text, script
            assert elixir(script) == :raises or script in @stricter, script
        end
      end
    end

    test "every function can be called, piped into and captured" do
      for module <- @modules, entry <- Library.entries(module), arity <- entry.arities do
        prefix = if module == "Kernel", do: "", else: module <> "."
        arguments = Enum.map_join(1..arity//1, ", ", &"a#{&1}")
        variables = Enum.map_join(1..arity//1, "", &"a#{&1} = nil\n")

        # The module Regex comes with a feature.
        dialect = %Ampule.Dialect{features: Ampule.Dialect.features()}
        compile! = &Script.compile!(&1, dialect: dialect)

        assert %Program{} = compile!.("#{variables}#{prefix}#{entry.name}(#{arguments})")
        assert %Program{} = compile!.("&#{prefix}#{entry.name}/#{arity}")

        if arity > 0 do
          rest = Enum.map_join(2..arity//1, ", ", &"a#{&1}")
          assert %Program{} = compile!.("#{variables}a1 |> #{prefix}#{entry.name}(#{rest})")
        end
      end
    end

    test "a function that takes a function is written in the language of scripts" do
      # So is one that looks for a regular expression: a search is many steps.
      for module <- @modules, entry <- Library.entries(module) do
        takes_one? = Enum.any?(entry.parameters, &(&1 =~ ~r/function|sorter/))
        script? = takes_one? or searches?(module, entry)
        assert script? == (entry.kind == :script), "#{module}.#{entry.signature}"
      end
    end
  end

  describe "what Elixir gives" do
    @cases "test/support/library_cases.txt"
           |> File.read!()
           |> String.split("\n", trim: true)
           |> Enum.reject(&String.starts_with?(&1, "#"))
           |> Enum.map(&String.replace(&1, "\\n", "\n"))

    test "is what a script gets, for the calls of library_cases.txt" do
      assert length(@cases) > 300

      for script <- @cases do
        case {Ampule.eval(script, enable: [:regex]), elixir(script)} do
          {{:ok, given}, {:ok, expected}} ->
            assert plain(given) === expected, script

          # An error of the script, and not one of the interpreter.
          {{:error, %Ampule.Error{reason: reason}}, :raises} when reason != :internal ->
            :ok

          {given, expected} ->
            flunk("#{script}\n  here:   #{inspect(given)}\n  Elixir: #{inspect(expected)}")
        end
      end
    end

    test "is where String.split/1 splits, for every character" do
      limits = Limits.new()

      0..0x10FFFF
      |> Enum.reject(&(&1 in 0xD800..0xDFFF))
      |> Enum.chunk_every(4_096)
      |> Enum.each(fn chunk ->
        text = Enum.map_join(chunk, &<<"a", &1::utf8, "b,">>)
        assert {:ok, pieces, _cost} = Ampule.Library.String.call(:split, [text], limits)
        assert pieces == String.split(text), "from #{hd(chunk)}"
      end)
    end

    test "is the part of a text that String.slice and String.at take, for every place" do
      limits = Limits.new()
      texts = ["", "a", "abc", "héllo", "e\u{301}a👨‍👩‍👧‍👦z", "a\r\nb"]

      for text <- texts, first <- -7..7 do
        assert {:ok, at, _cost} = Ampule.Library.String.call(:at, [text, first], limits)
        assert at == String.at(text, first), "String.at(#{inspect(text)}, #{first})"

        for count <- 0..7 do
          assert {:ok, part, _cost} =
                   Ampule.Library.String.call(:slice, [text, first, count], limits)

          assert part == String.slice(text, first, count),
                 "String.slice(#{inspect(text)}, #{first}, #{count})"
        end

        for last <- -7..7, step <- 1..3 do
          range = first..last//step
          assert {:ok, part, _cost} = Ampule.Library.String.call(:slice, [text, range], limits)

          assert part == String.slice(text, range),
                 "String.slice(#{inspect(text)}, #{inspect(range)})"
        end
      end
    end

    test "is the case of a long text, wherever its pieces are cut" do
      limits = Limits.new()
      letters = "ßǆİΣσςﬁŉΐé語e\u{301}"

      for shift <- 0..16, lead <- ["", "\u{600}", "ǆ", "ﬁ"] do
        text = lead <> String.duplicate("a", shift) <> String.duplicate(letters, 500)

        for function <- [:upcase, :downcase, :capitalize] do
          assert {:ok, cased, _cost} = Ampule.Library.String.call(function, [text], limits)
          assert cased == apply(String, function, [text]), "String.#{function}, shift #{shift}"
        end
      end
    end

    test "is the padding of a text, for every padding and length" do
      limits = Limits.new()

      for text <- ["", "a", "héllo"], padding <- [" ", "12", "äö€", "e\u{301}x"], count <- 0..9 do
        for function <- [:pad_leading, :pad_trailing] do
          assert {:ok, padded, _cost} =
                   Ampule.Library.String.call(function, [text, count, padding], limits)

          assert padded == apply(String, function, [text, count, padding]),
                 "String.#{function}(#{inspect(text)}, #{count}, #{inspect(padding)})"
        end
      end
    end

    test "is the order of the names of atoms, and not the order in which a VM came to know them" do
      # Elixir hands out the atoms of a small map in the order in which they
      # were first used, which another VM does not share.
      # credo:disable-for-lines:2 Credo.Check.Warning.UnsafeToAtom
      later = String.to_atom("zzz_of_the_library_test")
      sooner = String.to_atom("aaa_of_the_library_test")

      assert {:ok, [{^sooner, 2}, {^later, 1}], _cost} =
               Tools.pairs(%{later => 1, sooner => 2}, "Map.keys", Limits.new())
    end

    test "is the order of a map, as long as the keys are of one kind" do
      # Elixir has no order for a map with more than 32 keys. A script has one.
      for keys <- ["40..1//-1", ~S|Enum.map(40..1//-1, &Integer.to_string/1)|] do
        script = "map = Map.new(#{keys}, fn key -> {key, 0} end)\nMap.keys(map)"
        assert {:ok, expected} = elixir("Enum.sort(#{keys})")
        assert Script.value!(script) == expected
      end
    end

    test "is the order of a map with keys of every kind: whole numbers, floats, atoms, texts" do
      # Elixir has this order as well for numbers and texts, in a small map.
      script = ~S|Map.keys(%{"b" => 1, 3 => 4, 2.5 => 5, "a" => 6, -1 => 8, 0.5 => 9})|
      assert {:ok, [-1, 3, 0.5, 2.5, "a", "b"]} = elixir(script)
      assert Script.value!(script) == [-1, 3, 0.5, 2.5, "a", "b"]

      with_atoms = ~S|Map.keys(%{"b" => 1, :b => 2, 3 => 4, 2.5 => 5, :a => 6})|
      assert plain(Script.value!(with_atoms)) == [3, 2.5, :a, :b, "b"]

      # An atom is in the place of its name, whether the vocabulary has it or
      # only the script.
      assert Script.value!("Map.keys(%{aa: 1, gold: 2, silver: 3, ha: 4})",
               dialect: Toolbox,
               context: Toolbox.context()
             ) ==
               [%Symbol{name: "aa"}, :gold, %Symbol{name: "ha"}, :silver]
    end
  end

  describe "an argument that a function cannot work on" do
    @wrong [
      {~S|String.upcase(5)|, "String.upcase needs a text, but this is 5"},
      {~S|String.split("a b", 5)|,
       "String.split needs a text, or a list of texts that are not empty, as its second argument, but this is 5"},
      {~S|String.split("a b", " ", parts: -1)|,
       "String.split needs the options trim: true and parts: 2 as its third argument, but this is [parts: -1]"},
      {~S|String.replace("abc", "b", 5)|,
       "String.replace needs a text as its third argument, but this is 5"},
      {~S|String.slice("abc", 3..1//-1)|,
       "String.slice needs a range that counts up, but this is 3..1//-1"},
      {~S|String.pad_leading("abc", 5, "")|,
       ~S|String.pad_leading needs a padding of 1 to 256 bytes as its third argument, but this is ""|},
      {~S|String.duplicate("ab", -1)|,
       "String.duplicate needs a whole number that is not negative as its second argument, but this is -1"},
      {~S|String.to_integer("12a")|,
       ~S|String.to_integer needs a whole number in digits, but this is "12a"|},
      {~S|String.to_float("1")|,
       ~S|String.to_float needs a float in digits, with a point, but this is "1"|},
      {~S|String.contains?("abc", ["a", 5])|,
       ~S|String.contains? needs a text or a list of texts as its second argument, but this is ["a", 5]|},
      {"Integer.to_string(1.5)", "Integer.to_string needs a whole number, but this is 1.5"},
      {"Integer.parse(5)", "Integer.parse needs a text, but this is 5"},
      {"Float.round(5, 1)", "Float.round needs a float as its first argument, but this is 5"},
      {"Float.round(1.5, 16)",
       "Float.round needs a whole number from 0 to 15 as its second argument, but this is 16"},
      {"Float.to_string(1)", "Float.to_string needs a float, but this is 1"},
      {"List.first(5)", "List.first needs a list as its first argument, but this is 5"},
      {~S|List.delete_at([1], "0")|,
       ~S|List.delete_at needs a whole number as its second argument, but this is "0"|},
      {"List.to_tuple(5)", "List.to_tuple needs a list, but this is 5"},
      {"Tuple.to_list([1])", "Tuple.to_list needs a tuple, but this is [1]"},
      {"Map.get(5, :a)", "Map.get needs a map as its first argument, but this is 5"},
      {"Map.new([1])", "Map.new needs pairs of a key and a value, but this is 1"},
      {"Map.merge(%{}, 5)", "Map.merge needs a map as its second argument, but this is 5"},
      {"Map.take(%{a: 1}, :a)", "Map.take needs a list as its second argument, but this is :a"},
      {"Map.keys([a: 1])", "Map.keys needs a map, but this is [a: 1]"},
      {~S|Keyword.get([a: 1], "a")|,
       ~S|Keyword.get needs an atom as its second argument, but this is "a"|},
      {"Keyword.keys([{:a, 1}, 2])",
       "Keyword.keys needs a list of pairs of an atom and a value, but this is [{:a, 1}, 2]"},
      {"Keyword.merge([a: 1], 5)",
       "Keyword.merge needs a list as its second argument, but this is 5"},
      {"Enum.map(5, fn x -> x end)", "Enum.map needs a list, a map or a range, but this is 5"},
      {~S|Enum.map("abc", fn x -> x end)|,
       ~S|Enum.map needs a list, a map or a range, but this is "abc"|},
      {"Enum.reduce([], fn a, b -> a + b end)",
       "Enum.reduce needs a list, a map or a range that is not empty, but this is []"},
      {"Enum.at([1], 1.5)",
       "Enum.at needs a whole number as its second argument, but this is 1.5"},
      {"Enum.chunk_every([1, 2], 0)",
       "Enum.chunk_every needs a whole number above 0 as its second argument, but this is 0"},
      {~S|Enum.sum(["a"])|, ~S|Enum.sum needs numbers to add, but this is "a"|},
      {"Enum.max([])",
       "Enum.max needs a list, a map or a range that is not empty, but this is []"},
      {"Enum.min(1..0//1)",
       "Enum.min needs a list, a map or a range that is not empty, but this is 1..0//1"},
      {"Enum.sort([1, 2], :down)",
       "Enum.sort needs a function with two parameters, :asc or :desc as its second argument, but this is :down"},
      {"Enum.sort_by([1, 2], fn x -> x end, :down)",
       "Enum.sort_by needs :asc or :desc as its third argument, but this is :down"},
      {"Enum.join([1, {2}])",
       "Enum.join needs texts, numbers and atoms to join, but this is {2}"},
      {"Enum.join([1, 2], 5)", "Enum.join needs a text as its second argument, but this is 5"},
      {"Enum.member?(5, 1)",
       "Enum.member? needs a list, a map or a range as its first argument, but this is 5"},
      {"Enum.zip([[1], 5])", "Enum.zip needs a list, a map or a range, but this is 5"},
      {"Enum.zip(5)", "Enum.zip needs a list, but this is 5"},
      {~S|Enum.with_index([1], "a")|,
       ~S|Enum.with_index needs a whole number as its second argument, but this is "a"|},
      {"Enum.flat_map([1], fn x -> x end)",
       "Enum.flat_map needs a list, a map or a range, but this is 1"},
      {~S|round("1")|, ~S|round needs a number, but this is "1"|},
      {"put_elem({1, 2}, 2, :a)",
       "put_elem needs an index from 0 to 1 as its second argument, but this is 2"},
      {"put_elem([1], 0, :a)", "put_elem needs a tuple as its first argument, but this is [1]"},
      {"to_string({1})", "to_string needs a text, a number or an atom, but this is {1}"}
    ]

    test "ends the run with what the function needs" do
      for {script, message} <- @wrong do
        error = Script.error!(script)
        assert error.reason == :bad_argument, script
        assert error.message == message, script
      end
    end

    # A function that is written in the language of scripts finds no clause for
    # such a call. The error is the one that says which argument it was.
    @no_function [
      {"Enum.map([1], 5)",
       "Enum.map needs a function with one parameter as its second argument, but this is 5"},
      {"Enum.map([1], fn a, b -> a + b end)",
       "Enum.map needs a function with one parameter as its second argument, but this is #Function<fn/2>"},
      {"Enum.reduce([1], 0, fn x -> x end)",
       "Enum.reduce needs a function with two parameters as its third argument, but this is #Function<fn/1>"},
      {"Enum.reduce([1, 2], :a)",
       "Enum.reduce needs a function with two parameters as its second argument, but this is :a"},
      {"Enum.group_by([1], 5, fn x -> x end)",
       "Enum.group_by needs a function with one parameter as its second argument, but this is 5"},
      {"Enum.map_join([1], 5, fn x -> x end)",
       "Enum.map_join needs a text as its second argument, but this is 5"},
      {"Map.update(%{a: 1}, :a, 0, 5)",
       "Map.update needs a function with one parameter as its fourth argument, but this is 5"},
      {"Map.update(5, :a, 0, fn v -> v end)",
       "Map.update needs a map as its first argument, but this is 5"},
      {"Map.merge(%{a: 1}, %{a: 2}, 5)",
       "Map.merge needs a function with three parameters as its third argument, but this is 5"},
      {"then(1, fn -> 1 end)",
       "then needs a function with one parameter as its second argument, but this is #Function<fn/0>"},
      {"f = &Enum.map/2\nf.([1], 5)",
       "Enum.map needs a function with one parameter as its second argument, but this is 5"},
      {"[1, 2] |> Enum.map(5)",
       "Enum.map needs a function with one parameter as its second argument, but this is 5"}
    ]

    test "is a function that is missing or has another number of parameters" do
      for {script, message} <- @no_function do
        error = Script.error!(script)
        assert error.reason == :bad_argument, script
        assert error.message == message, script
      end
    end

    test "does not make a function of the script say what the library says" do
      error = Script.error!("def map(list, f) when is_function(f, 1), do: list\n\nmap([1], 5)")
      assert error.reason == :no_function_clause
      assert error.message == "no clause of map/2 matches the arguments [1] and 5"
    end

    @other [
      {"Map.put(%{}, [1], 1)", :not_a_key,
       "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is [1]"},
      {"Enum.frequencies([[1]])", :not_a_key,
       "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is [1]"},
      {"Enum.group_by([1], fn x -> [x] end)", :not_a_key,
       "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is [1]"},
      {"Map.fetch!(%{a: 1}, :b)", :no_key, "the map %{a: 1} has no key :b"},
      {"Map.update!(%{}, :a, fn v -> v end)", :no_key, "the map %{} has no key :a"},
      {~S|Enum.sort([1, "a"])|, :not_ordered,
       ~S|only two numbers or two pieces of text can be ordered, but this is 1 and "a"|},
      {"Enum.sort([[1], [2]])", :not_ordered,
       "only two numbers or two pieces of text can be ordered, but this is [1] and [2]"},
      {"Enum.max_by([1, 2], fn x -> {x} end)", :not_ordered,
       "only two numbers or two pieces of text can be ordered, but this is {2} and {1}"},
      {"Enum.sort_by([1, 2], fn x -> {x} end)", :not_ordered,
       "only two numbers or two pieces of text can be ordered, but this is {1} and {2}"},
      {"max({1}, {2})", :not_ordered,
       "only two numbers or two pieces of text can be ordered, but this is {1} and {2}"},
      {"min(1, :a)", :not_ordered,
       "only two numbers or two pieces of text can be ordered, but this is 1 and :a"}
    ]

    test "is a key that is none, a key that is not there, or values without an order" do
      for {script, reason, message} <- @other do
        error = Script.error!(script)
        assert error.reason == reason, script
        assert error.message == message, script
      end
    end

    test "is reported at the call, with the variables of the script" do
      assert {:error, error} = Ampule.eval("list = [1, 2]\nEnum.map(list, 5)", file: "s.amp")

      assert error.report.at == %{
               file: "s.amp",
               module: nil,
               line: 2,
               column: 6,
               in: "the main flow"
             }

      assert error.report.variables == [{"list", "[1, 2]"}]
      assert error.report.stack == []

      error = Script.error!("text = 5\nif true do\n  String.upcase(text)\nend")

      assert error.report.at == %{
               file: nil,
               module: nil,
               line: 3,
               column: 10,
               in: "the main flow"
             }

      assert error.report.variables == [{"text", "5"}]
    end
  end

  describe "what a function gives back to a function of the library" do
    test "is true or false for Enum.sort, as in Elixir" do
      assert Script.value!("Enum.sort([2, 1, 3], fn a, b -> a >= b end)") == [3, 2, 1]

      assert message("Enum.sort([2, 1], fn a, _b -> a end)") ==
               "Enum.sort needs true or false from its function, but this is 2"

      assert message("Enum.sort([2, 1], fn _a, _b -> nil end)") ==
               "Enum.sort needs true or false from its function, but this is nil"

      # Nothing is asked about a list of one element.
      assert Script.value!("Enum.sort([1], fn a, _b -> a end)") == [1]
    end
  end

  describe "the limits" do
    @nest "def nest(x, 0), do: x\ndef nest(x, n), do: nest({x, x}, n - 1)\n\nx = nest({1, 2}, 20)\n"

    @over [
      {~S|String.reverse(String.duplicate("ab", 100000))|, :too_much_work,
       "String.reverse is given more than it can work on in one call: " <>
         "that would be the work of 800000 steps, and one call can do the work of 562144"},
      {"Enum.to_list(1..70000)", :list_too_large,
       "Enum.to_list makes or copies 65536 elements at most in one call, and this would be more"},
      {"List.duplicate(0, 70000)", :list_too_large,
       "List.duplicate makes or copies 65536 elements at most in one call, and this would be more"},
      {"Enum.map(1..100000, fn q -> q end)", :list_too_large,
       "Enum.map makes or copies 65536 elements at most in one call, and this would be more"},
      {~S|String.split(String.duplicate("a ", 70000), " ")|, :list_too_large,
       "String.split makes or copies 65536 elements at most in one call, and this would be more"},
      {~S|String.replace(String.duplicate("a", 70000), "a", "b")|, :list_too_large,
       "String.replace makes or copies 65536 elements at most in one call, and this would be more"},
      {~S|String.duplicate("ab", 600000)|, :value_too_large,
       "this text would have 1200000 bytes, and a value can have 1048576 at most"},
      {~S|String.pad_leading("a", 2000000)|, :value_too_large,
       "this text would have 2000000 bytes, and a value can have 1048576 at most"},
      {~S|Enum.join(List.duplicate(String.duplicate("a", 1000), 2000))|, :value_too_large,
       "this text would have 1049000 bytes, and a value can have 1048576 at most"},
      {~S|String.replace(String.duplicate("a", 60000), "a", String.duplicate("b", 100))|,
       :value_too_large,
       "this text would have 6000000 bytes, and a value can have 1048576 at most"},
      {@nest <> "Enum.member?([x], x)", :comparison_too_large,
       "this comparison goes through more than 300000 parts"},
      {@nest <> "Enum.uniq([x, x])", :comparison_too_large,
       "this comparison goes through more than 300000 parts"},
      {@nest <> "List.delete([x], x)", :comparison_too_large,
       "this comparison goes through more than 300000 parts"},
      {~S|String.to_integer(String.duplicate("9", 400))|, :number_too_large,
       "the result is a whole number of more than 1024 bits"},
      {~S|Integer.parse(String.duplicate("9", 400) <> "x")|, :number_too_large,
       "the result is a whole number of more than 1024 bits"},
      {"Enum.sum([1.0e308, 1.0e308])", :float_overflow, "the result is too large for a float"}
    ]

    test "hold for every call" do
      for {script, reason, message} <- @over do
        error = Script.error!(script)
        assert error.reason == reason, script
        assert error.message == message, script
      end
    end

    test "are those of the run" do
      assert {:error, error} = Ampule.eval("Enum.to_list(1..101)", limits: [value_bytes: 1_600])
      assert error.reason == :list_too_large

      assert error.message ==
               "Enum.to_list makes or copies 100 elements at most in one call, and this would be more"

      assert {:ok, 100} =
               Ampule.eval("length(Enum.to_list(1..100))", limits: [value_bytes: 1_600])

      limits = [compare_parts: 1_000, source_bytes: 1_000]

      assert {:error, error} =
               Ampule.eval(~S|String.reverse(String.duplicate("a", 600))|, limits: limits)

      assert error.reason == :too_much_work

      assert {:ok, 400} =
               Ampule.eval(~S|byte_size(String.reverse(String.duplicate("a", 400)))|,
                 limits: limits
               )

      assert {:error, %{reason: :number_too_large}} =
               Ampule.eval(~S|String.to_integer(String.duplicate("9", 30))|,
                 limits: [integer_bits: 64]
               )
    end

    test "let a value through that is as large as it may be" do
      assert Script.value!(~S|String.length(String.duplicate("ab", 500000))|) == 1_000_000
      assert Script.value!("length(Enum.to_list(1..65536))") == 65_536
      assert Script.value!(~S|length(String.split(String.duplicate("a ", 60000), " "))|) == 60_001
      assert Script.value!(@nest <> "String.length(inspect(x))") in 500..1_000
      assert Script.value!(@nest <> "length(List.flatten([x, [x]]))") == 2
    end

    test "refuse a character of 4,096 bytes or more, and take a shorter one" do
      limits = Limits.new()
      marks = String.duplicate("\u{301}", 2_047)
      short = "e" <> marks
      longs = ["é" <> marks, "e" <> marks <> "\u{301}"]
      assert Enum.map([short | longs], &byte_size/1) == [4_095, 4_096, 4_097]

      # Those that go through the whole text, and those that look at its start.
      whole = [
        length: [],
        reverse: [],
        last: [],
        at: [0],
        at: [-1],
        slice: [0..-1//1],
        slice: [1..2//1],
        slice: [1, 2],
        slice: [-1, 1],
        pad_leading: [3],
        pad_trailing: [3, "ab"],
        split: [""],
        replace: ["", "-"]
      ]

      start = [first: [], capitalize: []]

      befores = ["", "ab", "a\r\n", String.duplicate("語", 2_000), String.duplicate("ab", 3_000)]
      afters = ["", "xy", "\r\n", String.duplicate("한", 1_500)]

      for before <- befores, behind <- afters do
        for {function, more} <- whole ++ start do
          text = before <> short <> behind
          result = Ampule.Library.String.call(function, [text | more], limits)

          assert elem(result, 0) == :ok,
                 "String.#{function} with #{byte_size(before)} bytes before"
        end

        for long <- longs, {function, more} <- whole do
          text = before <> long <> behind

          assert {:error, :bad_argument, [name, needs, ^text]} =
                   Ampule.Library.String.call(function, [text | more], limits)

          assert name == "String.#{function}"
          assert needs == "a text in which no character has 4096 bytes or more"
        end

        for long <- longs, {function, more} <- start do
          result = Ampule.Library.String.call(function, [before <> long <> behind | more], limits)
          assert elem(result, 0) == if(before == "", do: :error, else: :ok)
        end
      end

      assert message(~S|String.length("ab" <> "e" <> String.duplicate("\u{301}", 2048))|) =~
               "String.length needs a text in which no character has 4096 bytes or more, but this is "
    end

    test "let Float.parse read a number of 1,024 bytes and no longer one" do
      assert Script.value!(~S|Float.parse("0." <> String.duplicate("3", 1022))|) ==
               {0.3333333333333333, ""}

      assert message(~S|Float.parse("0." <> String.duplicate("3", 1023) <> " left")|) =~
               "Float.parse needs a text that starts with a number of 1024 bytes at most, but this is "

      # What comes after the number does not count.
      script = ~S|{number, rest} = Float.parse("1.5" <> String.duplicate("x", 5000))|
      assert Script.value!(script <> "\n{number, byte_size(rest)}") == {1.5, 5_000}
    end

    test "charge a call that is refused for the work that it did, and no more" do
      limits = [value_bytes: 64]

      # Six elements, where a call makes four: found after a walk of a few steps.
      program = Script.compile!("List.flatten([[1, 2, 3], [[4, 5], 6]])")
      assert {:error, %{reason: :list_too_large}, run} = Ampule.run(program, limits: limits)
      assert run.steps < 40

      # A list of a million empty lists, made in sixty steps: the walk goes on
      # until it has done the work of one step, and that is what it costs. A
      # list of an eighth of them is gone through to its end.
      nested = "def nest(x, 0), do: x\ndef nest(x, n), do: nest([x, x], n - 1)\n\n"
      program = Script.compile!(nested <> "List.flatten(nest([], 20))")
      assert {:error, %{reason: :too_much_work}, run} = Ampule.run(program)
      assert run.steps in 562_144..562_400

      program = Script.compile!(nested <> "List.flatten(nest([], 17))")
      assert {:done, [], run} = Ampule.run(program)
      assert run.steps in 524_000..525_000
    end

    test "refuse work before it is done" do
      program = Script.compile!(~S|String.reverse(String.duplicate("ab", 130000))|)
      {work, {:error, error, _run}} = Script.work(fn -> Ampule.run(program) end)
      assert error.reason == :too_much_work
      assert work < 20_000

      program = Script.compile!("Enum.to_list(1..1000000000)")
      {work, {:error, error, _run}} = Script.work(fn -> Ampule.run(program) end)
      assert error.reason == :list_too_large
      assert work < 20_000
    end
  end

  describe "the steps of a call" do
    # What a call costs: the steps of a run with it, without those of a run that
    # only has what the call is given.
    defp cost(given, call) do
      steps = fn source ->
        assert {:done, _value, run} = Ampule.run(Script.compile!(source))
        run.steps
      end

      steps.(given <> "\n" <> call <> "\n:ok") - steps.(given <> "\n:ok")
    end

    test "are what the page of the function says" do
      text = ~S|text = String.duplicate("ab", 1000)|
      list = "list = Enum.to_list(1..1000)"

      # 1 for every 2 bytes, 4 for every byte, 1 for every 8 bytes.
      assert cost(text, "String.upcase(text)") in 1_000..1_010
      assert cost(text, "String.length(text)") in 1_000..1_010
      assert cost(text, "String.reverse(text)") in 8_000..8_010
      assert cost(text, ~S|String.contains?(text, "x")|) in 250..260

      # 1 for every 2 numbers, 6 and 8 for every element, 1 for every 4.
      assert cost(list, "Enum.sum(list)") in 500..510
      assert cost(list, "Enum.frequencies(list)") in 6_000..6_010
      assert cost(list, "Enum.uniq(list)") in 8_000..8_200
      assert cost(list, "List.to_tuple(list)") in 250..260
    end

    test "do not grow with a range that is only counted" do
      for call <- ["Enum.sum(range)", "Enum.count(range)", "Enum.member?(range, 5)"] do
        assert cost("range = 1..10", call) == cost("range = 1..10000000000", call), call
      end

      assert cost("range = 1..10000000000", "Enum.at(range, 99)") < 10
      assert cost("range = 1..10000000000", "Enum.take(range, 3)") < 10
    end

    test "are counted one by one in a function that takes a function" do
      list = "list = Enum.to_list(1..1000)"
      each = cost(list, "Enum.each(list, fn q -> q end)")
      assert each in 8_000..14_000

      # The function that is given costs what it does.
      assert cost(list, "Enum.each(list, fn q -> q + 1 + 1 end)") == each + 4_000
    end
  end

  describe "a range" do
    test "is walked through number by number by Enum.each/2 and Enum.reduce/3" do
      limits = [run_steps: 3_000_000, call_depth: 20]

      assert {:ok, 5_000_050_000} =
               Ampule.eval("Enum.reduce(1..100000, 0, fn n, sum -> sum + n end)", limits: limits)

      assert {:ok, :ok} = Ampule.eval("Enum.each(1..100000, fn n -> n end)", limits: limits)

      assert Script.value!("Enum.reduce(10..1//-3, [], fn n, all -> [n | all] end)") == [
               1,
               4,
               7,
               10
             ]

      assert Script.value!("Enum.reduce(1..0//1, :none, fn n, _ -> n end)") == %Symbol{
               name: "none"
             }
    end

    test "gives a part of itself without the rest being made" do
      assert Script.value!("Enum.take(1..1000000000000, 3)") == [1, 2, 3]

      assert Script.value!("Enum.take(1..1000000000000, -2)") == [
               999_999_999_999,
               1_000_000_000_000
             ]

      assert Script.value!("Enum.drop(1..1000000000000, 999999999998)") == [
               999_999_999_999,
               1_000_000_000_000
             ]

      assert Script.value!("Enum.at(1..1000000000000, -1)") == 1_000_000_000_000
      assert Script.value!("Enum.zip(1..1000000000000, [:a])") == [{1, %Symbol{name: "a"}}]

      assert Script.value!("{Enum.min(5..1000000000000), Enum.max(1..1000000000000//7)}") ==
               {5, 1_000_000_000_000}

      assert Script.value!("{Enum.empty?(1..0//1), Enum.any?(1..5), Enum.all?(1..0//1)}") ==
               {true, true, true}

      assert message("Enum.drop(1..1000000000000, 3)") ==
               "Enum.drop makes or copies 65536 elements at most in one call, and this would be more"
    end

    test "is a list of its numbers for the other functions, up to what a call can make" do
      assert Script.value!("Enum.map(1..3, fn n -> n * n end)") == [1, 4, 9]
      assert Script.value!("Enum.filter(1..10, fn n -> rem(n, 3) == 0 end)") == [3, 6, 9]
      assert Script.value!("Enum.find(1..65536, fn n -> n * n > 50 end)") == 8

      assert message("Enum.find(1..65537, fn n -> n * n > 50 end)") ==
               "Enum.find makes or copies 65536 elements at most in one call, and this would be more"
    end
  end

  describe "a function of the library, called over and over" do
    test "does not go deeper with the length of a list" do
      limits = [run_steps: 5_000_000, call_depth: 20]

      for {call, result} <- [
            {"Enum.map(list, fn q -> q end)", 20_000},
            {"Enum.filter(list, fn q -> q > 5 end)", 19_995},
            {"Enum.flat_map(list, fn q -> [q, q] end)", 40_000},
            {"Enum.sort(list, fn a, b -> a >= b end)", 20_000},
            {"Enum.sort_by(list, fn q -> -q end)", 20_000},
            {"Enum.take_while(list, fn q -> q > 0 end)", 20_000},
            {"Enum.reject(list, fn q -> q > 5 end)", 5}
          ] do
        script = "list = Enum.to_list(1..20000)\nlength(#{call})"
        assert Ampule.eval(script, limits: limits) == {:ok, result}, call
      end
    end

    test "is a call in tail position where the script has it there" do
      script = """
      def loop(n, sum) do
        then(n - 1, fn m -> if m > 0, do: loop(m, sum + m), else: sum end)
      end

      loop(30000, 0)
      """

      assert Ampule.eval(script, limits: [run_steps: 2_000_000]) == {:ok, 449_985_000}
    end

    test "is a call like any other where the script goes on after it" do
      script = """
      def deep(n) do
        if n <= 0, do: 0, else: 1 + then(n, fn q -> deep(q - 1) end)
      end

      deep(20000)
      """

      assert {:error, error} = Ampule.eval(script, limits: [run_steps: 2_000_000])
      assert error.reason == :call_depth

      assert error.report.stack == [
               %{in: "deep/1", file: nil, module: nil, line: 2, times: 25, through: nil}
             ]
    end
  end

  describe "a report" do
    test "says through which function of the library a function of the script was called" do
      source = """
      def double(list), do: Enum.map(list, fn q -> q * 2 end)

      numbers = [1, :two]
      double(numbers)
      """

      assert {:error, error} = Ampule.eval(source, file: "s.amp")
      assert error.reason == :not_numbers

      assert error.report.at == %{
               file: "s.amp",
               module: nil,
               line: 1,
               column: 48,
               in: "a function in double/1"
             }

      assert error.report.stack == [
               %{
                 in: "double/1",
                 file: "s.amp",
                 module: nil,
                 line: 1,
                 times: 1,
                 through: "Enum.map"
               },
               %{in: "the main flow", file: "s.amp", module: nil, line: 4, times: 1, through: nil}
             ]

      assert error.report.variables == [{"q", ":two"}]

      assert Report.format(error.report, source: source) == """
             ** (script error) arithmetic needs numbers, but this is :two and 2
                 s.amp:1:48: in a function in double/1
                   |
                 1 | def double(list), do: Enum.map(list, fn q -> q * 2 end)
                   |                                                ^
                 called from double/1, s.amp:1, through Enum.map
                 called from the main flow, s.amp:4
                 variables there: q = :two\
             """
    end

    test "names the function of the library that the script called, whatever that one calls" do
      stack = fn script ->
        assert {:error, error} = Ampule.eval(script)
        Enum.map(error.report.stack, &{&1.in, &1.through})
      end

      for {call, name} <- [
            {"Enum.sort_by([3, 1], fn q -> q.x end)", "Enum.sort_by"},
            {"Enum.map_join([3, 1], fn q -> q.x end)", "Enum.map_join"},
            {"Enum.group_by([3, 1], fn q -> q.x end)", "Enum.group_by"},
            {"Enum.sort([3, 1], fn a, _b -> a.x end)", "Enum.sort"},
            {"Map.new([3, 1], fn q -> q.x end)", "Map.new"},
            {"Map.update(%{a: 1}, :a, 0, fn q -> q.x end)", "Map.update"},
            {"Enum.reduce(1..3, 0, fn q, _sum -> q.x end)", "Enum.reduce"}
          ] do
        assert stack.(call) == [{"the main flow", name}], call
      end

      nested = "Enum.reduce([1, 2], 0, fn q, sum -> Enum.map([q], fn r -> r + sum.x end) end)"

      assert stack.(nested) == [
               {"a function in the main flow", "Enum.map"},
               {"the main flow", "Enum.reduce"}
             ]
    end

    test "is about the call of the script when the library itself refuses" do
      source = """
      def order(list) do
        Enum.sort_by(list, fn q -> {q} end)
      end

      order([2, 1])
      """

      assert {:error, error} = Ampule.eval(source, file: "s.amp")
      assert error.reason == :not_ordered
      assert error.report.at == %{file: "s.amp", module: nil, line: 2, column: 8, in: "order/1"}
      assert error.report.variables == [{"list", "[2, 1]"}]

      assert error.report.stack == [
               %{in: "the main flow", file: "s.amp", module: nil, line: 5, times: 1, through: nil}
             ]
    end

    test "folds a function that calls itself through the library" do
      source = """
      def deep(n) do
        if n <= 0 do
          1.x
        else
          Enum.map([n], fn q -> deep(q - 1) end)
        end
      end

      deep(30)
      """

      assert {:error, error} = Ampule.eval(source)

      assert error.report.stack == [
               %{in: "deep/1", file: nil, module: nil, line: 5, times: 25, through: "Enum.map"}
             ]

      assert error.report.more_calls == 6

      assert Report.format(error.report) =~
               "called from deep/1, script:5, through Enum.map (25 times)"
    end

    test "never shows a variable of the library" do
      for call <- [
            "Enum.map(list, fn q -> q.x end)",
            "Enum.reduce(list, 0, fn q, sum -> q.x + sum end)",
            "Enum.sort(list, fn a, b -> a.x < b end)",
            "Enum.sort_by(list, fn q -> {q} end)",
            "Enum.map(list, 5)"
          ] do
        assert {:error, error} = Ampule.eval("list = [1, 2]\n" <> call)
        names = Enum.map(error.report.variables, &elem(&1, 0))
        assert names -- ["list", "q", "sum", "a", "b"] == [], call
      end
    end

    test "of a run that is paused inside the library is about the call of the script" do
      source = "list = [1, 2, 3]\nEnum.map(list, fn q -> q * 2 end)"
      program = Script.compile!(source, file: "s.amp")

      places =
        for steps <- 1..63, {:paused, :slice, run} <- [Ampule.run(program, steps: steps)] do
          report = Ampule.where(run)
          assert report.at.file == "s.amp"
          assert Enum.all?(report.variables, fn {name, _value} -> name in ["list", "q"] end)
          {report.at.line, report.at.in}
        end

      assert length(places) > 55

      assert Enum.uniq(places) --
               [{1, "the main flow"}, {2, "the main flow"}, {2, "a function in the main flow"}] ==
               []

      assert {2, "a function in the main flow"} in places
      assert {:done, [2, 4, 6], %{steps: 64}} = Ampule.run(program)
    end
  end

  describe "a run in the middle of the library" do
    @scripts [
      "Enum.map([1, 2, 3], fn q -> q * 2 end)",
      "Enum.reduce(1..20, 0, fn q, sum -> sum + q end)",
      "Enum.sort([3, 1, 2, 5, 4], fn a, b -> a >= b end)",
      "[5, 3, 8] |> Enum.sort_by(fn q -> -q end) |> Enum.map_join(\"-\", fn q -> q + 1 end)",
      "Enum.group_by(1..7, fn q -> rem(q, 3) end, fn q -> q * q end)",
      "Map.merge(%{a: 1, b: 2}, %{b: 3, c: 4}, fn _key, one, other -> one + other end)",
      "Enum.flat_map([1, 2], fn q -> Enum.map([q, q], fn r -> r + 1 end) end)"
    ]

    test "pauses and goes on to the same end, in the same number of steps" do
      for script <- @scripts do
        program = Script.compile!(script)
        assert {:done, value, run} = Ampule.run(program)

        for slices <- [[1], [2, 3], [7], [13, 1]] do
          assert {:done, ^value, %{steps: steps}} = Script.in_slices(program, slices), script
          assert steps == run.steps, script
        end
      end
    end

    test "is stored and loaded at every step, and goes on to the same end" do
      for script <- @scripts do
        program = Script.compile!(script)
        assert {:done, value, %{steps: steps}} = Ampule.run(program)

        outcome =
          Enum.reduce_while(1..10_000, Ampule.run(program, steps: 1), fn _round, outcome ->
            case outcome do
              {:paused, :slice, run} ->
                assert {:ok, snapshot} = Ampule.dump(run)
                assert {:ok, loaded} = Ampule.load(snapshot, program)
                {:cont, Ampule.continue(loaded, steps: 3)}

              done ->
                {:halt, done}
            end
          end)

        assert {:done, ^value, %{steps: ^steps}} = outcome, script
      end
    end

    test "waits for the host inside a function that the library calls" do
      source = ~S|Enum.map(["a", "b"], fn q -> ask(q) <> "!" end)|
      program = Script.compile!(source, dialect: Toolbox, file: "e.amp")

      assert {:waiting, request, run} = Ampule.run(program, context: Toolbox.context())
      assert {request.effect, request.args} == {:ask, ["a"]}

      report = Ampule.where(run)

      assert report.at == %{
               file: "e.amp",
               module: nil,
               line: 1,
               column: 30,
               in: "a function in the main flow"
             }

      assert report.stack == [
               %{
                 in: "the main flow",
                 file: "e.amp",
                 module: nil,
                 line: 1,
                 times: 1,
                 through: "Enum.map"
               }
             ]

      # The run is stored while it waits there, and the copy is answered.
      assert {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, loaded} = Ampule.load(snapshot, program)
      assert {:waiting, second, run} = Ampule.resume(loaded, "re: a")
      assert second.args == ["b"]
      assert {:done, ["re: a!", "re: b!"], _run} = Ampule.resume(run, "re: b")
    end

    test "asks the host from every function that takes a function" do
      context = [context: Toolbox.context()]

      for {script, result} <- [
            {~S|Enum.map_join(["a", "b"], "+", fn q -> ask(q) end)|, "re: a+re: b"},
            {~S|Enum.reduce(["a", "b"], "", fn q, all -> all <> ask(q) end)|, "re: are: b"},
            {~S|Enum.filter([1, 2, 3], fn q -> fetch(q) > 1 end)|, [2, 3]},
            {~S|Enum.sort([3, 1, 2], fn a, b -> fetch(a) <= fetch(b) end)|, [1, 2, 3]},
            {~S|Enum.sort_by(["b", "a"], fn q -> ask(q) end)|, ["a", "b"]},
            {~S|Enum.find([1, 2, 3], fn q -> fetch(q) == 2 end)|, 2},
            {~S|Map.update!(%{a: 1}, :a, fn q -> fetch(q) + pick(1, 3) end).a|, 3},
            {~S|then("a", fn q -> ask(q) end)|, "re: a"},
            {~S|Enum.each(1..3, fn q -> fetch(q) end)|, :ok}
          ] do
        program = Script.compile!(script, dialect: Toolbox)
        assert {:done, ^result, _run} = Host.drive(Ampule.run(program, context)), script
      end
    end

    test "calls a command of the dialect from a function that the library calls" do
      assert {:ok, [11, 12]} =
               Ampule.eval("Enum.map([1, 2], fn q -> add(q, 10) end)",
                 dialect: Toolbox,
                 context: Toolbox.context()
               )

      assert {:ok, "A-B"} =
               Ampule.eval(~S|Enum.map_join(["a", "b"], "-", &shout/1)|,
                 dialect: Toolbox,
                 context: Toolbox.context()
               )
    end
  end

  describe "a program" do
    test "says which modules of the library it needs" do
      needs = fn script -> Script.compile!(script).needs.library end

      assert needs.("1 + 1") == []
      assert needs.("round(1.5) + String.length(inspect(1))") == ["String"]

      assert needs.(~S{[1] |> Enum.map(&Integer.to_string/1) |> Enum.join()}) == [
               "Enum",
               "Integer"
             ]

      # What a function of the library calls itself is not what the script needs.
      assert needs.("Map.new([1], fn q -> {q, q} end)") == ["Map"]
    end

    test "is stored with the code of the library that it calls, and loads to the same" do
      program = Script.compile!("Enum.map([1, 2], fn q -> q * 2 end)")
      stored = Program.dump(program)

      assert {:ok, loaded} = Program.load(stored, %Dialect{})
      assert loaded.hash == program.hash
      assert Program.dump(loaded) == stored
      assert {:done, [2, 4], %{steps: steps}} = Ampule.run(loaded)
      assert {:done, [2, 4], %{steps: ^steps}} = Ampule.run(program)
    end

    test "is not loaded for a dialect that leaves out a module it needs" do
      stored = Program.dump(Script.compile!(~S|Enum.map(["a"], &String.upcase/1)|))

      assert Program.load(stored, %Dialect{library: ["String"]}) ==
               {:error, {:missing, [library: "Enum"]}}

      assert Program.load(stored, %Dialect{library: []}) ==
               {:error, {:missing, [library: "Enum", library: "String"]}}

      assert {:ok, _program} = Program.load(stored, %Dialect{library: ["Enum", "String"]})
    end
  end

  describe "a dialect" do
    test "gives its scripts the modules that it names" do
      dialect = %Dialect{library: ["String"]}

      assert {:ok, "AB"} = Ampule.eval(~S|String.upcase("ab")|, dialect: dialect)

      assert %Diagnostic{} = diagnostic = Script.diagnostic!("Enum.count([1])", dialect: dialect)

      assert diagnostic.message ==
               "the module Enum of the library is switched off in this dialect"

      assert {diagnostic.line, diagnostic.column} == {1, 6}

      assert Script.diagnostic!("&Enum.count/1", dialect: dialect).message ==
               "the module Enum of the library is switched off in this dialect"
    end

    test "cannot take away the functions without a module" do
      for library <- [[], ["String"]] do
        dialect = %Dialect{library: library}

        assert {:ok, "3"} =
                 Ampule.eval("inspect(then(1.6, &round/1) + max(0, 1))", dialect: dialect)
      end
    end

    test "names modules of the library, and nothing else" do
      assert_raise ArgumentError, ~r/"File" is not a module of the library/, fn ->
        Ampule.compile("1", %Dialect{library: ["File"]})
      end

      assert_raise ArgumentError, fn -> Ampule.compile("1", %Dialect{library: [String]}) end
      assert_raise ArgumentError, fn -> Ampule.compile("1", %Dialect{library: "String"}) end
    end

    test "has the library with atoms that it knows and with atoms that it does not" do
      script =
        ~S|{Enum.sort([1, 3, 2], :desc), Enum.sort_by([1, 3, 2], fn q -> q end, :asc), | <>
          ~S|String.split(" a b c ", " ", trim: true, parts: 2)}|

      expected = {[3, 2, 1], [1, 2, 3], ["a", "b c "]}

      assert Ampule.eval(script) == {:ok, expected}

      assert Ampule.eval(script, dialect: %Dialect{vocabulary: [:asc, :desc, :trim, :parts]}) ==
               {:ok, expected}

      declared = %Dialect{atoms: :declared, vocabulary: [:asc, :desc, :trim, :parts]}
      assert Ampule.eval(script, dialect: declared) == {:ok, expected}
    end

    test "that declares its atoms runs the library, which writes none but those of the language" do
      declared = %Dialect{atoms: :declared}

      script =
        ~S|{Enum.each([1], fn q -> q end), Map.fetch(%{1 => 2}, 1), Map.fetch(%{}, 1), | <>
          ~S|Integer.parse("x"), Enum.group_by([1, 2], fn q -> rem(q, 2) end), | <>
          ~S|Enum.sort_by([2, 1], fn q -> q end), Enum.sort([2, 1], fn a, b -> a <= b end)}|

      assert Ampule.eval(script, dialect: declared) ==
               {:ok, {:ok, {:ok, 2}, :error, :error, %{0 => [2], 1 => [1]}, [1, 2], [1, 2]}}
    end
  end

  describe "a name of the library" do
    test "is a word of the language when it has no module" do
      for name <- Library.words() do
        diagnostic = Script.diagnostic!("def #{name}(x), do: x")

        assert diagnostic.message ==
                 "a function cannot have the name #{name}, which is a word of the language"
      end

      # A variable can have the name, as in Elixir.
      assert Script.value!("round = 5\nround + round(1.6)") == 7
    end

    test "that is not there is said with what is close to it" do
      for {script, message, hint} <- [
            {"String.upcas(1)", "String.upcas/1 is not a function of the library",
             "did you mean String.upcase/1?"},
            {"String.upcase(1, 2, 3)", "String.upcase/3 is not a function of the library",
             "did you mean String.upcase/1?"},
            {"&Enum.mapp/2", "Enum.mapp/2 is not a function of the library",
             "did you mean Enum.map/2?"},
            {"Strin.upcase(1)", "module Strin is not available", "did you mean String?"},
            {"File.read(1)", "module File is not available", nil},
            {"Kernel.round(1.5)", "module Kernel is not available",
             "its functions are called without the name of a module, as in round(2.5)"},
            # What the library keeps for itself is not there for a script.
            {"Ampule.list([1], 2)", "module Ampule is not available", nil},
            {"Enum.map_of([1], 2, [])", "Enum.map_of/3 is not a function of the library",
             "did you mean Enum.map/2?"}
          ] do
        diagnostic = Script.diagnostic!(script)
        assert {diagnostic.message, diagnostic.hint} == {message, hint}, script
      end
    end

    test "is a function value with &, and takes the place of one" do
      assert Script.value!(~S|(&String.upcase/1).("a")|) == "A"
      assert Script.value!("Enum.map([1.4, 2.6], &round/1)") == [1, 3]
      assert Script.value!("(&Enum.map/2).([1], &(&1 + 1))") == [2]
      assert Script.value!(~S|Enum.map(["a"], &String.duplicate(&1, 2))|) == ["aa"]
      assert Script.value!("Enum.reduce([1, 5, 3], &max/2)") == 5
      assert Script.value!("is_function(&Enum.map/2, 2) and is_function(&inspect/1, 1)") == true
      assert Script.value!("inspect(&Enum.map/2)") == "#Function<fn/2>"
    end

    test "is piped into like a function of the script" do
      assert Script.value!(
               ~S{" a,b " |> String.trim() |> String.split(",") |> Enum.map(&String.upcase/1)}
             ) ==
               ["A", "B"]

      assert Script.value!("1.6 |> round() |> then(fn q -> q + 1 end) |> to_string()") == "3"
      assert Script.value!("%{a: 1} |> Map.put(:b, 2) |> Map.keys() |> length()") == 2
    end

    # A stored program names the functions that it brings along, and such a name
    # reached this function with whatever its binary said.
    test "that the library does not have says nothing about a call that no clause takes" do
      assert {:error, :bad_argument, ["Enum.map", _needs, 2]} =
               Library.no_clause("Enum.map/2", [[1], 2])

      for label <- ["zz", "A.B.c/1", "", "Enum.map/9", "Enum.map", "/", "Enum./2"] do
        assert Library.no_clause(label, [[1], 2]) == nil, label
      end
    end
  end
end
