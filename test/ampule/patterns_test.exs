defmodule Ampule.PatternsTest do
  @moduledoc false
  # Patterns: on the left of =, in the clauses of case, and as the parameters of
  # functions.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Symbol

  # The steps a script takes until it has its result, without those for handing
  # the result to the host.
  defp steps(source) do
    {:done, value, run} = source |> compile!() |> Ampule.run()
    {:ok, parts} = Ampule.Door.out(value, run.limits.value_parts)
    run.steps - parts
  end

  describe "a tuple pattern" do
    test "takes a tuple of the same size apart" do
      assert value!("{a, b} = {1, 2}\na + b") == 3
      assert value!("{:ok, value} = {:ok, 5}\nvalue") == 5
      assert value!("{} = {}\n1") == 1
      assert value!("{a, {b, {c}}} = {1, {2, {3}}}\n[a, b, c]") == [1, 2, 3]
    end

    test "matches nothing else" do
      for {pattern, value} <- [
            {"{a, b}", "{1, 2, 3}"},
            {"{a, b}", "{1}"},
            {"{a, b}", "[1, 2]"},
            {"{a}", "1"},
            {"{}", "{1}"},
            {"{:ok, v}", "{:error, 1}"},
            {"{1, v}", "{1.0, 2}"}
          ] do
        error = error!("#{pattern} = #{value}")
        assert error.reason == :no_match
        assert error.message == "the pattern on the left does not match #{value}"
      end
    end
  end

  describe "a list pattern" do
    test "takes a list of the same length apart" do
      assert value!("[a, b] = [1, 2]\na + b") == 3
      assert value!("[] = []\n1") == 1
      assert value!("[[a], [b, [c]]] = [[1], [2, [3]]]\n{a, b, c}") == {1, 2, 3}
      assert value!("[ok: a, error: b] = [ok: 1, error: 2]\n{a, b}") == {1, 2}
    end

    test "takes the first elements and the rest with [a | rest]" do
      assert value!("[head | tail] = [1, 2, 3]\n{head, tail}") == {1, [2, 3]}
      assert value!("[a, b | rest] = [1, 2]\n{a, b, rest}") == {1, 2, []}
      assert value!("[_ | [_ | [third | _]]] = [1, 2, 3, 4]\nthird") == 3
      assert value!("[head | _] = [[1]]\nhead") == [1]
    end

    test "matches nothing else" do
      for {pattern, value} <- [
            {"[a, b]", "[1]"},
            {"[a, b]", "[1, 2, 3]"},
            {"[]", "[1]"},
            {"[a]", "{1}"},
            {"[a | b]", "[]"},
            {"[a, b | c]", "[1]"},
            {"[a | b]", "1"},
            {"[1 | rest]", "[2, 1]"}
          ] do
        assert error!("#{pattern} = #{value}").reason == :no_match, pattern
      end
    end
  end

  describe "a map pattern" do
    test "takes the values of some keys out of a map" do
      assert value!("%{ok: a} = %{ok: 1, error: 2}\na") == 1

      assert value!(
               ~S|%{"k" => a, 2 => b, name: c} = %{"k" => 1, 2 => 2, name: 3}| <> "\n{a, b, c}"
             ) ==
               {1, 2, 3}

      assert value!("%{a: %{b: [c]}} = %{a: %{b: [3]}}\nc") == 3
      assert value!("%{} = %{ok: 1}\n1") == 1
      assert value!("%{} = %{}\n1") == 1
      assert value!("%{ok: 1} = %{ok: 1}\n2") == 2
    end

    test "takes the value of a key that a pinned variable holds" do
      assert value!(~S|key = "k"| <> "\n" <> ~S|%{^key => value} = %{"k" => 42}| <> "\nvalue") ==
               42

      assert value!("key = :ok\n%{^key => value} = %{ok: 1}\nvalue") == 1
      assert error!("key = 2\n%{^key => value} = %{1 => 1}").reason == :no_match
    end

    test "matches no map without the key, and nothing that is not a map" do
      for {pattern, value} <- [
            {"%{ok: a}", "%{error: 1}"},
            {"%{ok: a}", "%{}"},
            {"%{ok: 1}", "%{ok: 2}"},
            {"%{ok: a}", "[ok: 1]"},
            {"%{}", "[]"},
            {"%{}", "{}"},
            {"%{}", "1"},
            {"%{1 => a}", "%{1.0 => 2}"}
          ] do
        assert error!("#{pattern} = #{value}").reason == :no_match, pattern
      end
    end

    test "a pinned variable that cannot be a key is in no map" do
      assert error!("key = [1]\n%{^key => value} = %{1 => 1}").reason == :no_match
      assert error!("key = {1}\n%{^key => value} = %{}").reason == :no_match
    end
  end

  describe "a text pattern" do
    test "takes the rest of a text after a start that is written out" do
      assert value!(~S|"+31" <> rest = "+31201234567"| <> "\nrest") == "201234567"
      assert value!(~S|"abc" <> rest = "abc"| <> "\nrest") == ""
      assert value!(~S|"" <> rest = "abc"| <> "\nrest") == "abc"
      assert value!(~S|"a" <> "b" <> rest = "abc"| <> "\nrest") == "c"
      assert value!(~S|"a" <> "bc" = "abc"|) == "abc"
      assert value!(~S|"a" <> _ = "abc"|) == "abc"
    end

    test "works on bytes, as in Elixir" do
      assert value!(~S|"é" <> rest = "école"| <> "\nrest") == "cole"
    end

    test "matches nothing else" do
      for {pattern, value} <- [
            {~S|"abc" <> rest|, ~S|"ab"|},
            {~S|"abc" <> rest|, ~S|"xabc"|},
            {~S|"abc" <> rest|, ":abc"},
            {~S|"abc" <> rest|, "[97, 98, 99]"},
            {~S|"a" <> "b"|, ~S|"abc"|}
          ] do
        assert error!("#{pattern} = #{value}").reason == :no_match, pattern
      end
    end

    test "can take the rest that a pinned variable holds" do
      assert value!(~S|rest = "bc"| <> "\n" <> ~S|"a" <> ^rest = "abc"|) == "abc"
      assert error!(~S|rest = "bd"| <> "\n" <> ~S|"a" <> ^rest = "abc"|).reason == :no_match
    end
  end

  describe "a pinned variable" do
    test "matches the value it has" do
      assert value!("x = 1\n^x = 1") == 1

      assert value!("x = [1, {2, %{ok: 3}}]\n^x = [1, {2, %{ok: 3}}]\n:same") ==
               %Symbol{name: "same"}

      assert value!("x = 2\ncase {1, 2} do\n  {a, ^x} -> a\nend") == 1
    end

    test "matches no other value, and 1 is not 1.0" do
      assert error!("x = 1\n^x = 2").reason == :no_match
      assert error!("x = 1\n^x = 1.0").reason == :no_match
      assert error!("x = [1]\n^x = [1.0]").reason == :no_match

      assert value!("x = 1\ncase 2 do\n  ^x -> :one\n  _ -> :other\nend") == %Symbol{
               name: "other"
             }
    end

    test "is read as it was before the pattern, also when the pattern binds the name again" do
      assert value!("x = 1\n{x, ^x} = {2, 1}\nx") == 2
      assert error!("x = 1\n{x, ^x} = {2, 2}").reason == :no_match
    end

    test "is kept by a function value that pins it" do
      source = """
      limit = 3
      at_limit = fn value ->
        case value do
          ^limit -> true
          _ -> false
        end
      end

      {at_limit.(3), at_limit.(4)}
      """

      assert value!(source) == {true, false}
    end
  end

  describe "a name that stands twice in a pattern" do
    test "must have the same value at both places" do
      assert value!("{a, a} = {1, 1}\na") == 1
      assert value!("[a, b, a | _] = [1, 2, 1, 4]\n{a, b}") == {1, 2}
      assert error!("{a, a} = {1, 2}").reason == :no_match
      assert error!("{a, a} = {1, 1.0}").reason == :no_match
    end

    test "also in the parameters of a function" do
      source = """
      def same(a, a), do: true
      twice = fn a, {a} -> a end

      {same(1, 1), twice.(2, {2})}
      """

      assert value!(source) == {true, 2}

      assert error!("def same(a, a), do: true\nsame(1, 2)").reason == :no_function_clause
      assert error!("twice = fn a, {a} -> a end\ntwice.(1, {2})").reason == :no_function_clause
    end

    test "is not the name that the right side binds" do
      # Two bindings of one name, and no comparison: the left side counts.
      assert value!("a = (a = 1) + 1\na") == 2
      assert value!("{a, b} = {(a = 1) + 1, a = 5}\n{a, b}") == {2, 5}
    end
  end

  describe "pattern = pattern" do
    test "matches the value against both, and binds the names of both" do
      assert value!("{a, b} = pair = {1, 2}\n{a, b, pair}") == {1, 2, {1, 2}}

      source = """
      def swap({a, b} = pair), do: {{b, a}, pair}
      swap({1, 2})
      """

      assert value!(source) == {{2, 1}, {1, 2}}

      assert value!("case [1, 2] do\n  [h | _] = all -> {h, all}\nend") == {1, [1, 2]}
      assert error!("case [] do\n  [h | _] = all -> {h, all}\nend").reason == :no_clause
    end
  end

  describe "a value that is written out in a pattern" do
    test "matches itself alone" do
      assert value!("case :busy do\n  :ok -> 1\n  :busy -> 2\nend") == 2
      assert value!(~s(case {:error, "no"} do\n  {:error, "no"} -> 1\nend)) == 1
      assert value!("case [1, -2, 3.5, nil, true] do\n  [1, -2, 3.5, nil, true] -> 1\nend") == 1
      assert error!("case :busy do\n  :ok -> 1\n  \"busy\" -> 2\nend").reason == :no_clause
    end
  end

  describe "the parameters of a function" do
    test "are patterns" do
      source = """
      def area({:square, side}), do: side * side
      def first([head | _]), do: head
      def name(%{name: name}), do: name
      def prefix("+" <> number), do: number

      [area({:square, 3}), first([7, 8]), name(%{name: "x", age: 1}), prefix("+31")]
      """

      assert value!(source) == [9, 7, "x", "31"]
    end

    test "that do not match are an error at the call" do
      error = error!("def area({:square, side}), do: side * side\narea({:circle, 1})")
      assert error.reason == :no_function_clause
      assert error.report.at.line == 2

      error = error!("f = fn [head | _] -> head end\nf.([])")
      assert error.reason == :no_function_clause
    end
  end

  describe "the variables of a pattern" do
    test "can be read from the next statement on, and are shown in a report" do
      error = error!("{:ok, [first | rest]} = {:ok, [1, 2, 3]}\nfirst + rest")

      assert error.report.variables == [{"first", "1"}, {"rest", "[2, 3]"}]
    end

    test "of a clause end with the clause" do
      assert diagnostic!("case {1, 2} do\n  {a, b} -> a\nend\nb").message ==
               "undefined variable b"
    end
  end

  describe "the steps of a pattern" do
    test "a variable, _ and a value that is written out cost nothing of their own" do
      assert steps("x = 1") == 2
      assert steps("_ = 1") == 2
      assert steps("1 = 1") == 2
      assert steps(":ok = :ok") == 2
    end

    test "a pattern with parts costs a step for every part that is looked at" do
      # two for the values, one for the tuple, one for =, and two for the parts
      assert steps("{a, b} = {1, 2}") == 4 + 2
      assert steps("{a, {b, c}} = {1, {2, 3}}") == 6 + 2 + 2
      assert steps("[a, b] = [1, 2]") == 4 + 2
      assert steps("[a | b] = [1, 2]") == 4 + 1
      assert steps("%{ok: a} = %{ok: 1}") == 4 + 1
      assert steps("%{ok: a, error: b} = %{ok: 1, error: 2}") == 6 + 2
    end

    test "a clause that does not match costs the parts that were looked at, and a step" do
      matches_first = "case {1, 2} do\n  {1, 2} -> 1\n  {1, 3} -> 2\nend"
      matches_second = "case {1, 3} do\n  {1, 2} -> 1\n  {1, 3} -> 2\nend"

      # the tuple with its values, the case and the result of the clause
      assert steps(matches_first) == 5 + 2
      assert steps(matches_second) == 5 + 2 + 1 + 2
    end

    test "a pinned variable costs the parts that are compared" do
      assert steps("x = 1\n^x = 1") == 5 + 1
      assert steps("x = [1, 2, 3]\n^x = [1, 2, 3]") == 11 + 7
    end

    test "a text costs a step for every 64 bytes of what is written out" do
      text = String.duplicate("a", 640)

      assert steps(~s("#{text}" = "#{text}")) == 2 + 10
      assert steps(~s("#{text}" <> rest = "#{text}b")) == 2 + 10
      assert steps(~s("abc" <> rest = "abcd")) == 2
    end

    test "a key that is a text costs a step for every 16 bytes" do
      key = String.duplicate("k", 160)
      assert steps(~s(%{"#{key}" => v} = %{"#{key}" => 1})) == 4 + 10 + 1 + 10
    end
  end
end
