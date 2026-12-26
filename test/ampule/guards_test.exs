defmodule Ampule.GuardsTest do
  @moduledoc false
  # Guards: the test after "when" in a clause of case, of a function, of fn and
  # of with.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Symbol

  @nest "def nest(d, n), do: (if n <= 0, do: d, else: nest({d, d}, n - 1))\n"

  describe "a guard" do
    test "chooses the clause of a case" do
      source = fn value ->
        """
        case #{value} do
          n when n > 10 -> :big
          n when n > 0 -> :small
          0 -> :zero
          _ -> :negative
        end
        """
      end

      assert value!(source.(11)) == %Symbol{name: "big"}
      assert value!(source.(3)) == %Symbol{name: "small"}
      assert value!(source.(0)) == %Symbol{name: "zero"}
      assert value!(source.(-1)) == %Symbol{name: "negative"}
    end

    test "chooses the clause of a function" do
      source = """
      def kind(n) when is_integer(n) and n > 0, do: :positive
      def kind(n) when is_integer(n), do: :whole
      def kind(n) when is_float(n), do: :float
      def kind(_), do: :other

      {kind(3), kind(-3), kind(1.5), kind("x")}
      """

      assert value!(source) ==
               {%Symbol{name: "positive"}, %Symbol{name: "whole"}, %Symbol{name: "float"},
                %Symbol{name: "other"}}
    end

    test "chooses the clause of a function value" do
      source = """
      f = fn
        a, b when a > b -> a
        _, b -> b
      end

      {f.(1, 2), f.(5, 2)}
      """

      assert value!(source) == {2, 5}
    end

    test "chooses whether a step of with goes on" do
      source = fn value ->
        """
        with n when n > 0 <- #{value} do
          :positive
        else
          n -> {:not_positive, n}
        end
        """
      end

      assert value!(source.(2)) == %Symbol{name: "positive"}
      assert value!(source.(-2)) == {%Symbol{name: "not_positive"}, -2}
    end

    test "reads what its pattern has bound, and the variables around it" do
      assert value!("limit = 10\ncase {3, 20} do\n  {a, b} when a + b > limit -> a\nend") == 3

      source = """
      limit = 10
      f = fn x when x > limit -> :above; _ -> :below end
      limit = 100
      {f.(11), f.(3)}
      """

      assert value!(source) == {%Symbol{name: "above"}, %Symbol{name: "below"}}
    end

    test "reads the context" do
      dialect = %Dialect{context: [limit: :integer, plan: :atom]}

      source = """
      def allowed(n) when n <= @limit and @plan == :gold, do: true
      def allowed(_), do: false

      {allowed(3), allowed(30)}
      """

      assert value!(source, dialect: dialect, context: %{limit: 5, plan: :gold}) == {true, false}

      assert value!(source, dialect: dialect, context: %{limit: 50, plan: :basic}) ==
               {false, false}
    end

    test "reads the value of a key" do
      source = fn user ->
        """
        case #{user} do
          user when user.age >= 18 and user.name != "" -> :adult
          user when user.age < 18 -> :minor
          _ -> :unknown
        end
        """
      end

      assert value!(source.(~S|%{age: 30, name: "ada"}|)) == %Symbol{name: "adult"}
      assert value!(source.(~S|%{age: 3, name: "bob"}|)) == %Symbol{name: "minor"}
      # A key that is not there cannot be read, so neither guard holds.
      assert value!(source.(~S|%{name: "bob"}|)) == %Symbol{name: "unknown"}
      assert value!(source.("5")) == %Symbol{name: "unknown"}
      assert value!("case 1..9 do\n  r when r.last > 5 -> r.step\nend") == 1
    end

    test "works with numbers, comparisons, and, or and not" do
      for {guard, expected} <- [
            {"x + 1 == 6", true},
            {"x - 1 == 4 and x * 2 == 10", true},
            {"x / 2 == 2.5", true},
            {"-x == -5 and +x == 5", true},
            {"x == 5.0", true},
            {"x === 5.0", false},
            {"x !== 5.0", true},
            {"x != 5", false},
            {"x < 6 and x <= 5 and x > 4 and x >= 5", true},
            {"not (x == 5)", false},
            {"x == 1 or x == 5", true},
            {"x == 1 or x == 2", false},
            {"div(x, 2) == 2 and rem(x, 2) == 1", true},
            {"abs(-x) == 5", true},
            {"{x, 1} == {5, 1}", true},
            {"[x, x] == [5, 5]", true},
            {"x == :ok", false},
            {"true", true},
            {"false", false}
          ] do
        source = "x = 5\ncase x do\n  x when #{guard} -> true\n  _ -> false\nend"
        assert value!(source) == expected, guard
      end
    end

    test "has in, for a list and for a range" do
      for {guard, expected} <- [
            {"x in [1, 5, 9]", true},
            {"x in [1, 2]", false},
            {"x in []", false},
            {"x not in [1, 2]", true},
            {"x in 1..10", true},
            {"x in 6..10", false},
            {"x in 1..10//2", true},
            {"x in 2..10//2", false},
            {"x in 9..1//-2", true},
            {"x not in 1..3", true},
            {"x in [5.0]", false},
            {"x in low..high", true},
            {"x in list", true}
          ] do
        source =
          "x = 5\nlow = 1\nhigh = 7\nlist = [4, 5]\n" <>
            "case x do\n  x when #{guard} -> true\n  _ -> false\nend"

        assert value!(source) == expected, guard
      end
    end

    test "calls the functions of the language" do
      for {guard, value, expected} <- [
            {"is_integer(x)", "1", true},
            {"is_integer(x)", "1.0", false},
            {"is_float(x)", "1.0", true},
            {"is_number(x)", "1.0", true},
            {"is_number(x)", ~S("1"), false},
            {"is_binary(x)", ~S("1"), true},
            {"is_atom(x)", ":ok", true},
            {"is_atom(x)", ":made_up", true},
            {"is_atom(x)", "nil", true},
            {"is_atom(x)", ~S("ok"), false},
            {"is_boolean(x)", "false", true},
            {"is_boolean(x)", "nil", false},
            {"is_nil(x)", "nil", true},
            {"is_nil(x)", "false", false},
            {"is_list(x)", "[]", true},
            {"is_list(x)", "{}", false},
            {"is_tuple(x)", "{}", true},
            {"is_map(x)", "%{}", true},
            {"is_map(x)", "1..2", false},
            {"is_map(x)", ":made_up", false},
            {"is_function(x)", "fn -> 1 end", true},
            {"is_function(x, 1)", "fn -> 1 end", false},
            {"is_function(x, 0)", "fn -> 1 end", true},
            {"is_map_key(x, :a)", "%{a: 1}", true},
            {"is_map_key(x, :b)", "%{a: 1}", false},
            {"length(x) == 2", "[1, 2]", true},
            {"hd(x) == 1", "[1, 2]", true},
            {"tl(x) == [2]", "[1, 2]", true},
            {"elem(x, 1) == :b", "{:a, :b}", true},
            {"tuple_size(x) == 2", "{:a, :b}", true},
            {"map_size(x) == 1", "%{a: 1}", true},
            {"byte_size(x) == 3", ~S("abc"), true}
          ] do
        source = "x = #{value}\ncase x do\n  x when #{guard} -> true\n  _ -> false\nend"
        assert value!(source) == expected, "#{guard} for #{value}"
      end
    end
  end

  describe "a guard that does not give true" do
    test "does not hold, whatever else it gives" do
      for guard <- ["x", "x + 1", "nil", ":ok", "x == 2", "length([x])"] do
        assert value!("x = 1\ncase x do\n  x when #{guard} -> :in\n  _ -> :out\nend") ==
                 %Symbol{name: "out"},
               guard
      end
    end

    test "does not hold when it cannot be worked out" do
      for guard <- [
            "length(x) > 0",
            "hd(x) == 1",
            "x + 1 > 0",
            "x.name == 1",
            "elem(x, 0) == 1",
            "map_size(x) == 0",
            "x in :ok",
            "x in 1..:ok",
            "not x",
            "x and true",
            "x or true",
            "div(1, 0) == 1 or true",
            "x < 3"
          ] do
        assert value!("x = :ok\ncase x do\n  x when #{guard} -> :in\n  _ -> :out\nend") ==
                 %Symbol{name: "out"},
               guard
      end
    end

    test "leaves its clause, and the next clause is tried" do
      source = """
      def size(x) when length(x) > 0, do: {:list, length(x)}
      def size(x) when map_size(x) > 0, do: {:map, map_size(x)}
      def size(x) when byte_size(x) > 0, do: {:text, byte_size(x)}
      def size(_), do: :nothing

      {size([1, 2]), size(%{a: 1}), size("abc"), size(5), size([])}
      """

      assert value!(source) ==
               {{%Symbol{name: "list"}, 2}, {%Symbol{name: "map"}, 1}, {%Symbol{name: "text"}, 3},
                %Symbol{name: "nothing"}, %Symbol{name: "nothing"}}
    end

    test "is an error of the script when no clause is left" do
      assert error!("case 1 do\n  x when x > 1 -> x\nend").reason == :no_clause

      error = error!("def f(x) when x > 1, do: x\nf(1)")
      assert error.reason == :no_function_clause
      assert error.message == "no clause of f/1 matches the argument 1"

      error = error!("f = fn x, y when x > y -> x end\nf.(1, 2)")
      assert error.reason == :no_function_clause
      assert error.message == "no clause of the function matches the arguments 1 and 2"
    end
  end

  describe "and, or and when" do
    test "and and or look at their right side only when the left one does not decide" do
      assert value!("case 1 do\n  x when x == 1 or hd(x) -> :in\n  _ -> :out\nend") ==
               %Symbol{name: "in"}

      assert value!("case 1 do\n  x when x == 2 and hd(x) -> :in\n  _ -> :out\nend") ==
               %Symbol{name: "out"}

      assert value!("case 1 do\n  x when hd(x) or x == 1 -> :in\n  _ -> :out\nend") ==
               %Symbol{name: "out"}
    end

    test "when after when gives a second guard, which holds by itself" do
      source = fn value ->
        """
        case #{value} do
          x when hd(x) == 1 when x == 5 when is_binary(x) -> :in
          _ -> :out
        end
        """
      end

      assert value!(source.("[1]")) == %Symbol{name: "in"}
      assert value!(source.("5")) == %Symbol{name: "in"}
      assert value!(source.(~S("a"))) == %Symbol{name: "in"}
      assert value!(source.("6")) == %Symbol{name: "out"}

      assert value!("def f(x) when x > 5 when x < 0, do: :out\ndef f(_), do: :in\n{f(9), f(3)}") ==
               {%Symbol{name: "out"}, %Symbol{name: "in"}}
    end
  end

  describe "a guard that goes over a limit" do
    test "ends the run, as the same work does anywhere else" do
      source =
        @nest <>
          """
          a = nest({1, 2}, 40)
          b = nest({1, 2}, 40)

          case a do
            x when x == b -> :same
            _ -> :other
          end
          """

      error = error!(source)
      assert error.reason == :comparison_too_large

      in_list =
        @nest <> "a = nest({1, 2}, 40)\ncase a do\n  x when x in [1, a] -> 1\n  _ -> 2\nend"

      assert error!(in_list).reason == :comparison_too_large

      large = Integer.pow(2, 1023)
      number = "case #{large} do\n  x when x + x > 0 -> 1\n  _ -> 2\nend"
      assert error!(number).reason == :number_too_large
    end

    test "is charged for the work it does" do
      text = String.duplicate("a", 8_000)
      cheap = ~s|x = "#{text}"\ncase x do\n  y when is_binary(y) -> 1\nend|
      costly = ~s|x = "#{text}"\ncase x do\n  y when y == x -> 1\nend|

      {:done, 1, cheap_run} = Ampule.run(compile!(cheap))
      {:done, 1, costly_run} = Ampule.run(compile!(costly))
      assert (costly_run.steps - cheap_run.steps) in 995..1_005

      assert {:paused, :budget, _run} =
               Ampule.run(compile!(costly), limits: [run_steps: 500])
    end
  end

  describe "what cannot stand in a guard" do
    for {guard, message} <- [
          {"x && true", "&& cannot stand in a guard, where it is written as and"},
          {"x || true", "|| cannot stand in a guard, where it is written as or"},
          {"!x", "! cannot stand in a guard, where it is written as not"},
          {"own(x)", "own/1 cannot be called in a guard"},
          {"f.(x)", "this cannot stand in a guard"},
          {"if x, do: true", "this cannot stand in a guard"},
          {"x = 1", "this cannot stand in a guard"},
          {~S("#{x}" == "1"), "this cannot stand in a guard"},
          {~S(x <> "a" == "1a"), "this cannot stand in a guard"},
          {"x ++ [] == []", "this cannot stand in a guard"},
          {"x[:a]", "this cannot stand in a guard"},
          {"fn -> x end", "this cannot stand in a guard"},
          {"_ == 1", "_ stands for anything in a pattern, and has no value to read"},
          {"y == 1", "undefined variable y"},
          {"@level > 1", "this dialect has no context, so there is nothing to read with @level"}
        ] do
      test "#{guard}" do
        source =
          "def own(x), do: x\nf = fn x -> x end\ncase 1 do\n  x when #{unquote(guard)} -> f\nend"

        diagnostic = diagnostic!(source)
        assert diagnostic.message == unquote(message)
        assert diagnostic.line == 4
      end
    end

    test "the hint names what a guard can call" do
      diagnostic = diagnostic!("case 1 do\n  x when String.length(x) > 1 -> x\nend")
      assert diagnostic.message =~ "cannot stand in a guard"

      diagnostic = diagnostic!("def own(x), do: x\ncase 1 do\n  x when own(x) -> x\nend")
      assert diagnostic.hint =~ "a guard can call abs, byte_size, div, elem, hd, is_atom"
      assert diagnostic.hint =~ "tuple_size"
    end

    test "a command and an effect cannot be called in a guard" do
      alias Ampule.Test.Toolbox

      for call <- ["now() == x", "fetch(x)"] do
        diagnostic = diagnostic!("case 1 do\n  x when #{call} -> x\nend", dialect: Toolbox)
        assert diagnostic.message =~ "cannot be called in a guard", call
      end
    end
  end
end
