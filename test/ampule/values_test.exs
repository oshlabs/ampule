defmodule Ampule.ValuesTest do
  @moduledoc false
  # Atoms, lists, tuples and maps: how a script writes them, what it can do with
  # them, and what the host gets.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Symbol

  defp value_in(source, dialect) do
    {:done, value, _run} = source |> compile!(dialect: dialect) |> Ampule.run()
    value
  end

  describe "an atom" do
    test "of the vocabulary that every dialect has is the Elixir atom" do
      assert value!(":ok") == :ok

      assert value!("[:error, nil, true, false, :nil, :true, :false]") ==
               [:error, nil, true, false, nil, true, false]
    end

    test "with any other name is a script atom" do
      assert value!(":ringing") == %Symbol{name: "ringing"}
      assert value!(~S|:"two words"|) == %Symbol{name: "two words"}
      assert value!(":Ok") == %Symbol{name: "Ok"}
      assert value!(":ok?") == %Symbol{name: "ok?"}
      assert value!(":+") == %Symbol{name: "+"}
    end

    test "is the Elixir atom when the dialect has its name in the vocabulary" do
      dialect = %Dialect{vocabulary: [:ringing, :busy]}

      assert value_in(":ringing", dialect) == :ringing
      assert value_in("{:busy, :other, :ok}", dialect) == {:busy, %Symbol{name: "other"}, :ok}
      assert value_in("%{busy: 1}", dialect) == %{busy: 1}

      assert value_in("[ringing: 1, later: 2]", dialect) == [
               {:ringing, 1},
               {%Symbol{name: "later"}, 2}
             ]
    end

    test "works the same in a script, whichever form it has" do
      source = ~S"""
      def kind(x) do
        case x do
          :a -> "a"
          :b -> "b"
          _ -> "other"
        end
      end

      map = %{a: 1, b: 2}
      %{a: one} = map

      {:a == :a, :a == :b, :a != :b, kind(:a), kind(:b), kind(:c), map.a, map.b, one,
       "#{:a} and #{:b}", %{map | b: 3}.b, [a: 1] == [{:a, 1}]}
      """

      expected = {true, false, true, "a", "b", "other", 1, 2, 1, "a and b", 3, true}

      for vocabulary <- [[], [:a], [:b], [:a, :b, :c]] do
        assert value_in(source, %Dialect{vocabulary: vocabulary}) == expected
      end
    end

    test "does not change what a program is" do
      source = "x = :a\n{x, :b, %{c: 1}}"
      plain = compile!(source)
      other = compile!(source, dialect: %Dialect{vocabulary: [:a, :c]})

      assert plain.hash == other.hash
      assert compile!("x = :a\n{x, :b, %{d: 1}}").hash != plain.hash
    end

    test "is its name as text" do
      assert value!(~S|"#{:ok}, #{:ringing}, #{true}, #{nil}."|) == "ok, ringing, true, ."
    end

    test "cannot be ordered" do
      assert error!(":a < :b").reason == :not_ordered

      assert error!(":a < :b").message ==
               "only two numbers or two pieces of text can be ordered, but this is :a and :b"
    end

    test ":__struct__ is a name like any other, and makes no struct" do
      assert value!("%{__struct__: :x, name: 1}") == %{
               %Symbol{name: "__struct__"} => %Symbol{name: "x"},
               %Symbol{name: "name"} => 1
             }
    end

    test "the vocabulary of a dialect cannot have :__struct__, and is a list of atoms" do
      assert_raise ArgumentError, "the atom :__struct__ cannot be in a vocabulary", fn ->
        Ampule.compile("1", %Dialect{vocabulary: [:a, :__struct__]})
      end

      assert_raise ArgumentError, ~S|a vocabulary is a list of atoms, got: "a"|, fn ->
        Ampule.compile("1", %Dialect{vocabulary: ["a"]})
      end
    end
  end

  describe "a list" do
    test "is written with its elements" do
      assert value!("[]") == []
      assert value!("[1, 2.5, \"three\", :ok, nil]") == [1, 2.5, "three", :ok, nil]
      assert value!("x = 2\n[x, x + 1, [x * 2, []]]") == [2, 3, [4, []]]
    end

    test "is written with names for its elements" do
      assert value!("[ok: 1, error: 2]") == [ok: 1, error: 2]
      assert value!("[timeout: 20]") == [{%Symbol{name: "timeout"}, 20}]
    end

    test "gets elements in front with [a | list]" do
      assert value!("[1 | []]") == [1]
      assert value!("rest = [3, 4]\n[1, 2 | rest]") == [1, 2, 3, 4]
    end

    test "cannot end in something that is not a list" do
      error = error!("[1 | 2]")
      assert error.reason == :improper_list
      assert error.message == "the tail of a list must be a list, but this is 2"
    end

    test "is joined to another with ++" do
      assert value!("[1, 2] ++ [3]") == [1, 2, 3]
      assert value!("[] ++ []") == []
      assert value!("[1] ++ [2] ++ [3, 4]") == [1, 2, 3, 4]
    end

    test "++ needs two lists" do
      error = error!("1 ++ [2]")
      assert error.reason == :not_lists
      assert error.message == "++ and -- work on two lists, but this is 1 and [2]"
      assert error!("[1] ++ {2}").reason == :not_lists
    end

    test "++ copies no more than one value can have" do
      # 16 bytes for an element: four elements in 64 bytes
      assert value!("[1, 2, 3, 4] ++ [5, 6, 7, 8, 9]", limits: [value_bytes: 64]) ==
               Enum.to_list(1..9)

      error = error!("[1, 2, 3, 4, 5] ++ []", limits: [value_bytes: 64])
      assert error.reason == :list_too_large
      assert error.message == "the list on the left of ++ has more than 4 elements"
    end

    test "is processed by a function that calls itself" do
      source = """
      def build(n, list), do: (if n == 0, do: list, else: build(n - 1, [n | list]))

      def sum(list, total) do
        case list do
          [] -> total
          [head | tail] -> sum(tail, total + head)
        end
      end

      sum(build(10_000, []), 0)
      """

      assert value!(source) == 50_005_000
    end
  end

  describe "a tuple" do
    test "is written with its elements" do
      assert value!("{}") == {}
      assert value!("{1}") == {1}
      assert value!("{:ok, 1}") == {:ok, 1}
      assert value!("x = 1\n{x, {x, x}, [x], \"a\"}") == {1, {1, 1}, [1], "a"}
    end
  end

  describe "a map" do
    test "is written with its keys and values" do
      assert value!("%{}") == %{}

      assert value!(~S|%{"a" => 1, 2 => "two", 2.5 => nil}|) == %{
               "a" => 1,
               2 => "two",
               2.5 => nil
             }

      assert value!("%{ok: 1, error: %{ok: 2}}") == %{ok: 1, error: %{ok: 2}}
      assert value!(~S|k = "key"| <> "\n%{k => k}") == %{"key" => "key"}
    end

    test "keeps the later of two entries with the same key" do
      assert value!("%{1 => :ok, 1 => :error}") == %{1 => :error}
      assert value!("k = 1\n%{k => 1, 1 => 2, k => 3}") == %{1 => 3}
    end

    test "has 1 and 1.0 as two keys, as in Elixir" do
      assert value!("%{1 => :ok, 1.0 => :error}") == %{1 => :ok, 1.0 => :error}
    end

    test "has numbers, atoms and text as keys, and nothing else" do
      for key <- ["[1]", "{1, 2}", "%{}", "fn -> 1 end"] do
        error = error!("%{#{key} => 1}")
        assert error.reason == :not_a_key

        assert error.message =~
                 "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is "
      end
    end

    # Beside a long key, the BEAM hashes that key again for another one that
    # comes to its place: 195 µs for a key of a megabyte, for a step.
    test "has no key of more than 1,024 bytes" do
      long = ~S|k = String.duplicate("k", 1025)| <> "\n"
      most = ~S|k = String.duplicate("k", 1024)| <> "\n"

      assert value!(most <> "m = %{k => 1}\n{map_size(m), m[k], Map.get(Map.put(m, k, 2), k)}") ==
               {1, 1, 2}

      for script <- [
            "%{k => 1}",
            "%{1 => 2, k => 1}",
            "Map.put(%{}, k, 1)",
            "Map.put_new(%{}, k, 1)",
            "Map.new([{k, 1}])",
            "Map.new([1], fn n -> {k, n} end)",
            "Map.update(%{}, k, 1, fn v -> v end)",
            "Enum.frequencies([1, k])",
            "Enum.group_by([1], fn _ -> k end)"
          ] do
        error = error!(long <> script)
        assert {script, error.reason} == {script, :not_a_key}

        assert error.message =~
                 "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is \"kkk"
      end

      # No map has such a key, so a look for it finds nothing.
      assert value!(
               long <>
                 "m = %{1 => 2}\n" <>
                 "{m[k], Map.get(m, k), Map.fetch(m, k), Map.has_key?(m, k), is_map_key(m, k), Map.delete(m, k)}"
             ) == {nil, nil, :error, false, false, %{1 => 2}}

      assert error!(long <> "m = %{1 => 2}\n%{m | k => 1}").reason == :no_key
      assert value!(long <> "case %{1 => 2} do\n  %{^k => _} -> 1\n  _ -> 0\nend") == 0

      # A list holds what it likes, and so does what is no key of a map.
      assert value!(long <> "length(Enum.uniq([k, k, 1]))") == 2
      assert value!(long <> "map_size(%{1 => k})") == 1
    end

    test "has no key that is a whole number of more than 8,192 bits" do
      big = "def big(n, k), do: (if k == 0, do: n, else: big(n * n, k - 1))\nn = big(2, 13)\n"
      limits = [integer_bits: 16_384]

      assert value!(big <> "map_size(%{(n - 1) => 1, (1 - n) => 2})", limits: limits) == 2
      assert error!(big <> "%{n => 1}", limits: limits).reason == :not_a_key
      assert error!(big <> "Map.put(%{}, 0 - n, 1)", limits: limits).reason == :not_a_key
      assert value!(big <> "%{1 => 2}[n]", limits: limits) == nil
    end

    test "gives the value of a key with map.key" do
      assert value!("m = %{ok: 1, name: \"x\"}\n{m.ok, m.name}") == {1, "x"}
      assert value!("%{a: %{b: %{c: 3}}}.a.b.c") == 3
    end

    test "map.key needs a map that has the key" do
      error = error!("m = %{a: 1}\nm.b")
      assert error.reason == :no_key
      assert error.message == "the map %{a: 1} has no key :b"

      error = error!("x = 1\nx.y")
      assert error.reason == :no_field
      assert error.message == "1 is not a map, so it has no key :y"

      assert error!("x = {1, 2}\nx.size").reason == :no_field
    end

    test "is changed with %{map | key => value}" do
      assert value!("m = %{ok: 1, error: 2}\n%{m | ok: 3}") == %{ok: 3, error: 2}

      assert value!(~S|m = %{"a" => 1, 2 => 2}| <> "\n" <> ~S(%{m | "a" => 0, 2 => 0})) ==
               %{"a" => 0, 2 => 0}
    end

    test "%{map | key => value} needs a map that has the key" do
      error = error!("m = %{ok: 1}\n%{m | error: 2}")
      assert error.reason == :no_key
      assert error.message == "the map %{ok: 1} has no key :error"

      error = error!("%{[1] | ok: 2}")
      assert error.reason == :not_a_map
      assert error.message == "%{map | key => value} changes a map, but this is [1]"

      assert error!("m = %{ok: 1}\n%{m | [1] => 2}").reason == :not_a_key
    end

    test "a key that is missing gets a hint when the map has one that is like it" do
      error = error!(~S|state = %{name: "alice", tries: 0}| <> "\nstate.nmae")
      assert error.message == ~S|the map %{name: "alice", tries: 0} has no key :nmae|
      assert error.report.hint == "did you mean :name?"

      assert Ampule.Report.format(error.report) =~
               ~S|has no key :nmae, did you mean :name?|

      # the same name as a text, or as an atom
      error = error!(~S|state = %{"name" => 1}| <> "\nstate.name")
      assert error.report.hint == ~S|did you mean "name"?|

      error = error!(~S|state = %{name: 1}| <> "\n" <> ~S(%{state | "name" => 2}))
      assert error.report.hint == "did you mean :name?"

      # an atom of the vocabulary is a name like any other
      error = error!("result = %{ok: 1}\nresult.okk")
      assert error.report.hint == "did you mean :ok?"

      error = error!(~S|m = %{"colour" => 1}| <> "\n" <> ~S(%{m | "color" => 2}))
      assert error.report.hint == ~S|did you mean "colour"?|
    end

    test "there is no hint when nothing is like the key, and none for a large map" do
      assert error!("m = %{name: 1}\nm.zzz").report.hint == nil
      assert error!("m = %{1 => 1}\nm.one").report.hint == nil
      assert error!("m = %{}\nm.name").report.hint == nil
      assert error!("m = %{name: 1}\n%{m | 7 => 1}").report.hint == nil
      assert error!("x = 1\nx.name").report.hint == nil

      pairs = Enum.map_join(1..80, ", ", &"name#{&1}: #{&1}")
      error = error!("m = %{#{pairs}}\nm.name")
      assert error.reason == :no_key
      assert error.report.hint == nil
    end
  end

  describe "==" do
    test "compares lists, tuples and maps part by part" do
      for {source, expected} <- [
            {"[1, 2, 3] == [1, 2, 3]", true},
            {"[1, 2, 3] == [1, 2]", false},
            {"[1, 2] == [1, 2, 3]", false},
            {"[] == []", true},
            {"[1, [2, [3]]] == [1, [2, [3]]]", true},
            {"[1, [2, [3]]] == [1, [2, [4]]]", false},
            {"{1, 2} == {1, 2}", true},
            {"{1, 2} == {1, 2, 3}", false},
            {"{} == {}", true},
            {"{1, 2} == [1, 2]", false},
            {"%{ok: 1, error: [2]} == %{error: [2], ok: 1}", true},
            {"%{ok: 1} == %{ok: 2}", false},
            {"%{ok: 1} == %{error: 1}", false},
            {"%{ok: 1} == %{ok: 1, error: 2}", false},
            {"%{} == %{}", true},
            {"%{} == []", false},
            {":a == :a", true},
            {":a == :b", false},
            {":a == \"a\"", false},
            {":ok == :ok", true},
            {":ok == :error", false},
            {"nil == []", false},
            {"[1, 2.0] == [1.0, 2]", true},
            {"%{a: 1} == %{a: 1.0}", true},
            {"%{1 => :a} == %{1.0 => :a}", false},
            {"{:a, [b: %{c: \"d\"}]} != {:a, [b: %{c: \"d\"}]}", false},
            {"{:a, [b: %{c: \"d\"}]} != {:a, [b: %{c: \"e\"}]}", true}
          ] do
        assert value!(source) == expected, source
      end
    end
  end

  describe "a sealed value" do
    test "is no map for a script, though it is one underneath" do
      for value <- [":abc", "fn -> 1 end"] do
        assert error!("x = #{value}\n%{} = x").reason == :no_match
        assert error!("x = #{value}\n%{name: n} = x").reason == :no_match
        assert error!("x = #{value}\nx.name").reason == :no_field
        assert error!("x = #{value}\nx.arity").reason == :no_field
        assert error!("x = #{value}\n%{x | name: 1}").reason == :not_a_map
        assert value!("x = #{value}\nx == %{name: \"abc\"}") == false
      end
    end

    test "cannot be built from its parts" do
      # What the host sees as a script atom is a struct. A script that writes a
      # map of the same shape gets a map, with script atoms as its keys.
      built = value!(~S|%{__struct__: :"Elixir.Ampule.Symbol", name: "abc"}|)

      refute is_struct(built)
      assert value!(~S|%{__struct__: :"Elixir.Ampule.Symbol", name: "abc"} == :abc|) == false
    end
  end

  describe "the result of a script" do
    test "costs a step for each of its parts when it is handed to the host" do
      for {source, script_steps, parts} <- [
            {"1", 1, 1},
            {":ok", 1, 1},
            {":ringing", 1, 1},
            {~S|"12345678"|, 1, 2},
            {"[]", 1, 1},
            {"[1, 2, 3]", 4, 7},
            {"{1, 2}", 3, 3},
            {"%{ok: 1}", 3, 3},
            {"{:ok, [%{}]}", 4, 5}
          ] do
        assert {:done, _value, run} = source |> compile!() |> Ampule.run()
        assert run.steps == script_steps + parts, source
      end
    end

    test "cannot have more parts than the limit" do
      assert {:done, [1, 2, 3], _run} =
               "[1, 2, 3]" |> compile!() |> Ampule.run(limits: [value_parts: 7])

      error = error!("[1, 2, 3]", limits: [value_parts: 6])
      assert error.reason == :result_too_large
      assert error.message == "the script ends with a value of more than 6 parts"
      assert error.report.at.line == 1
    end

    test "cannot have a function value in it" do
      error = error!("x = 1\n{:ok, [fn -> x end]}")
      assert error.reason == :result_cannot_leave

      assert error.message ==
               "the script ends with {:ok, [#Function<fn/0>]}, and neither a function nor a regular expression can leave a script"

      assert error.report.at.line == 2
    end
  end

  describe "a value that is small in memory and huge to walk through" do
    # x = {x, x}, sixty times: 180 words of memory, and 2^60 parts for whoever
    # walks through all of it. Nothing in here may do that.
    @pair """
    def pair(x, n) do
      if n == 0, do: x, else: pair({x, x}, n - 1)
    end

    a = pair(0, 60)
    b = pair(0, 60)
    """

    defp quickly(source) do
      {micros, error} = :timer.tc(fn -> error!(source) end)
      assert micros < 1_000_000
      error
    end

    test "is not compared beyond the limit" do
      error = quickly(@pair <> "a == b")
      assert error.reason == :comparison_too_large
      assert error.message == "this comparison goes through more than 300000 parts"
    end

    test "is not matched against a pinned variable beyond the limit" do
      assert quickly(@pair <> "^a = b").reason == :comparison_too_large

      assert quickly(@pair <> "case b do\n  ^a -> 1\n  _ -> 2\nend").reason ==
               :comparison_too_large

      assert quickly(@pair <> "{c, c} = {a, b}").reason == :comparison_too_large
    end

    test "is paid for as far as it was walked through" do
      steps = fn source, limits ->
        {:error, _error, run} = (@pair <> source) |> compile!() |> Ampule.run(limits: limits)
        run.steps
      end

      for source <- ["a == b", "^a = b", "{c, c} = {a, b}"] do
        assert steps.(source, compare_parts: 5_000) - steps.(source, compare_parts: 1_000) ==
                 4_000
      end

      assert steps.("a", value_parts: 5_000) - steps.("a", value_parts: 1_000) == 4_000
    end

    test "does not leave the script" do
      error = quickly(@pair <> "a")
      assert error.reason == :result_too_large
      assert byte_size(error.message) < 200

      assert quickly(@pair <> "{:ok, [a]}").reason == :result_too_large
    end

    test "is no key of a map and no part of a text" do
      assert quickly(@pair <> "%{a => 1}").reason == :not_a_key
      assert quickly(@pair <> "m = %{1 => 2}\n%{m | a => 1}").reason == :not_a_key
      assert quickly(@pair <> "%{^a => x} = %{1 => 2}").reason == :no_match
      assert quickly(@pair <> ~S|"#{a}"|).reason == :not_for_text
    end

    test "is shown in a report by its start alone" do
      error = quickly(@pair <> "a + 1")
      assert error.reason == :not_numbers
      assert byte_size(error.message) < 200
      assert byte_size(Ampule.Report.format(error.report)) < 1_000
    end
  end
end
