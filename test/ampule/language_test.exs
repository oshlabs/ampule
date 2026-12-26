defmodule Ampule.LanguageTest do
  @moduledoc false
  # What a script means: values, variables, operators, branches and functions.
  # Where the language has a construct, it means what it means in Elixir.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  describe "numbers" do
    test "are written as in Elixir" do
      assert value!("42") === 42
      assert value!("1_000_000") === 1_000_000
      assert value!("0x1F") === 31
      assert value!("0b101") === 5
      assert value!("0o17") === 15
      assert value!("?a") === 97
      assert value!("1.5") === 1.5
      assert value!("1.0e3") === 1000.0
      assert value!("-7") === -7
    end

    test "add, subtract and multiply" do
      assert value!("1 + 2") === 3
      assert value!("7 - 10") === -3
      assert value!("6 * 7") === 42
      assert value!("1 + 2.0") === 3.0
      assert value!("0.5 * 4") === 2.0
      assert value!("2 * 3 + 4") === 10
      assert value!("2 * (3 + 4)") === 14
      assert value!("10 - 2 - 3") === 5
    end

    test "/ always gives a float, div and rem give whole numbers" do
      assert value!("7 / 2") === 3.5
      assert value!("6 / 2") === 3.0
      assert value!("div(7, 2)") === 3
      assert value!("rem(7, 2)") === 1
      assert value!("div(-7, 2)") === -3
      assert value!("rem(-7, 2)") === -1
    end

    test "have a sign" do
      assert value!("-(3 + 4)") === -7
      assert value!("+5") === 5
      assert value!("2 - -2") === 4
      assert value!("x = -5\n-x + +x - -1") === 1
      assert value!("-1.5") === -1.5
    end

    test "are as large as 1024 bits and no larger" do
      largest = Integer.pow(2, 1024) - 1
      assert value!("#{largest}") === largest
      assert value!("-#{largest}") === -largest
      assert value!("#{largest} - 1 + 1") === largest
      assert error!("#{largest} + 1").reason == :number_too_large
      assert error!("-#{largest} - 1").reason == :number_too_large
      assert error!("#{largest} * 2").reason == :number_too_large
    end
  end

  describe "text" do
    test "is written between double quotes" do
      assert value!(~S("hello")) === "hello"
      assert value!(~S("")) === ""
      assert value!(~S("say \"hi\"\n")) === "say \"hi\"\n"
      assert value!(~S("a\tb")) === "a\tb"
      assert value!(~S("héllo → ✓")) === "héllo → ✓"
      assert value!(~S("\u00e9")) === "é"
    end

    test "can span lines" do
      assert value!(~s|"""\n  one\n  two\n  """|) === "one\ntwo\n"
    end

    test "is joined with <>" do
      assert value!(~S("a" <> "b")) === "ab"
      assert value!(~S("a" <> "b" <> "c")) === "abc"
      assert value!(~S("" <> "")) === ""
    end

    test "takes values in with \#{}" do
      assert value!(~S("#{1 + 1} and #{"x"} and #{1.5}")) === "2 and x and 1.5"
      assert value!(~S("#{true}, #{false} and #{nil}.")) === "true, false and ."
      assert value!(~S("a #{"b #{1 + 2} c"} d")) === "a b 3 c d"
      assert value!(~S("#{-3}#{1.0e10}")) === "-31.0e10"
      assert value!("x = 5\n" <> ~S("x is #{x}")) === "x is 5"
    end
  end

  describe "comparing" do
    test "numbers by their value" do
      assert value!("1 < 2") === true
      assert value!("2 <= 2") === true
      assert value!("1 > 2") === false
      assert value!("2 >= 3") === false
      assert value!("1 == 1.0") === true
      assert value!("1 != 1.0") === false
      assert value!("1 < 1.5") === true
      assert value!("0.0 == -0.0") === true
    end

    test "text byte by byte" do
      assert value!(~S("a" < "b")) === true
      assert value!(~S("abc" < "abd")) === true
      assert value!(~S("ab" < "abc")) === true
      assert value!(~S("b" <= "a")) === false
      assert value!(~S("a" == "a")) === true
      assert value!(~S("a" != "a")) === false
      assert value!(~S("Z" < "a")) === true
    end

    test "== and != take any two values" do
      assert value!("nil == nil") === true
      assert value!("nil == false") === false
      assert value!("true == true") === true
      assert value!(~S(1 == "1")) === false
      assert value!(~S(1 != "1")) === true
      assert value!(~S("" == nil)) === false
    end

    test "a function value is equal to itself and to one that was made the same way" do
      assert value!("f = fn -> 1 end\nf == f") === true
      assert value!("f = fn -> 1 end\ng = fn -> 1 end\nf == g") === false
      assert value!("f = fn -> 1 end\nf != 1") === true

      same = """
      def adder(n), do: fn x -> x + n end
      adder(1) == adder(1)
      """

      other = """
      def adder(n), do: fn x -> x + n end
      adder(1) == adder(2)
      """

      assert value!(same) === true
      assert value!(other) === false
    end
  end

  describe "true, false and nil" do
    test "and, or and not work on true and false" do
      assert value!("true and false") === false
      assert value!("true and true") === true
      assert value!("false or true") === true
      assert value!("false or false") === false
      assert value!("not true") === false
      assert value!("not (1 > 2)") === true
    end

    test "and and or give their right side as it is" do
      assert value!("true and 5") === 5
      assert value!("true and nil") === nil
      assert value!("false or 5") === 5
    end

    test "and and or leave their right side alone when the left decides" do
      assert value!("false and (1 / 0)") === false
      assert value!("true or (1 / 0)") === true
    end

    test "&&, || and ! take any value: nil and false count as false" do
      assert value!("nil || 5") === 5
      assert value!("false || nil") === nil
      assert value!("0 || 5") === 0
      assert value!("1 && 2") === 2
      assert value!("nil && 2") === nil
      assert value!("false && (1 / 0)") === false
      assert value!("1 || (1 / 0)") === 1
      assert value!("!nil") === true
      assert value!("!0") === false
      assert value!(~S(!"")) === false
      assert value!("!!nil") === false
    end
  end

  describe "variables" do
    test "are bound with =, which gives the value" do
      assert value!("x = 5") === 5
      assert value!("x = 5\nx") === 5
      assert value!("x = 1\ny = x + 1\nx + y") === 3
      assert value!("(x = 5) + 1") === 6
      assert value!("a = b = 3\na + b") === 6
    end

    test "can be bound again" do
      assert value!("x = 1\nx = x + 1\nx = x * 10\nx") === 20
      assert value!(~S(x = 1) <> "\n" <> ~S(x = "a") <> "\nx") === "a"
    end

    test "can have names with letters of other alphabets, digits, _, ? and !" do
      assert value!("é = 2\né * é") === 4
      assert value!("total_1 = 2\ntotal_1") === 2
      assert value!("ok? = true\nok?") === true
      assert value!("_ignored = 3\n_ignored") === 3
    end

    test "_ takes any value and keeps nothing" do
      assert value!("_ = 5") === 5
    end

    test "a value on the left must be the value on the right" do
      assert value!("1 = 1") === 1
      assert value!(~S("a" = "a")) === "a"
      assert value!("nil = nil") === nil
      assert value!("x = 1\n1 = x") === 1
      assert error!("1 = 2").reason == :no_match
      assert error!("1.0 = 1").reason == :no_match
    end

    test "a variable bound in a branch ends with the branch" do
      assert value!("x = 1\nif true do\n  x = 2\nend\nx") === 1
      assert value!("x = 1\ncase 5 do\n  y -> x = y\nend\nx") === 1
      assert value!("x = 1\nf = fn -> x = 2\n  x end\nf.() + x") === 3
    end

    test "a variable bound in a condition can be read in the branches and afterwards" do
      assert value!("if (x = 5) > 3 do\n  x * 2\nend") === 10
      assert value!("if (y = 2) > 1 do\n  0\nend\ny") === 2
      assert value!("case (z = 3) do\n  3 -> z + 1\nend") === 4
    end

    test "a function value keeps the variables as they were when it was made" do
      assert value!("x = 1\nf = fn y -> x + y end\nx = 100\nf.(1)") === 2
    end
  end

  describe "if" do
    test "takes the first branch unless the condition is nil or false" do
      assert value!("if true do\n  1\nelse\n  2\nend") === 1
      assert value!("if false do\n  1\nelse\n  2\nend") === 2
      assert value!("if nil do\n  1\nelse\n  2\nend") === 2
      assert value!("if 0 do\n  1\nelse\n  2\nend") === 1
      assert value!(~S(if "" do 1 else 2 end)) === 1
    end

    test "without else gives nil when the condition does not hold" do
      assert value!("if false do\n  1\nend") === nil
      assert value!("if true do\n  1\nend") === 1
    end

    test "can be written on one line" do
      assert value!("if true, do: 1, else: 2") === 1
      assert value!("if false, do: 1, else: 2") === 2
      assert value!("if false, do: 1") === nil
    end

    test "gives the value of the last statement of its branch" do
      assert value!("if true do\n  x = 1\n  y = 2\n  x + y\nend") === 3
    end

    test "can stand inside another" do
      source = """
      x = 7
      if x > 5 do
        if x > 6, do: "seven", else: "six"
      else
        "small"
      end
      """

      assert value!(source) === "seven"
    end
  end

  describe "case" do
    test "takes the first clause that matches" do
      source = """
      case 2 do
        1 -> "one"
        2 -> "two"
        2 -> "two again"
        _ -> "many"
      end
      """

      assert value!(source) === "two"
    end

    test "matches text, numbers, true, false and nil" do
      assert value!(~S(case "b" do) <> "\n  \"a\" -> 1\n  \"b\" -> 2\nend") === 2
      assert value!("case nil do\n  false -> 1\n  nil -> 2\nend") === 2
      assert value!("case 1 > 0 do\n  true -> 1\n  false -> 2\nend") === 1
      assert value!("case 1.5 do\n  1.5 -> 1\nend") === 1
    end

    test "tells a whole number from a float" do
      assert value!(~s|case 1 do\n  1.0 -> "float"\n  1 -> "whole"\nend|) === "whole"
    end

    test "a variable takes any value and holds it in its clause" do
      assert value!("case 5 do\n  0 -> 0\n  n -> n * 2\nend") === 10
      assert value!("x = 5\ncase x do\n  y -> y + x\nend") === 10
    end

    test "gives the value of the last statement of its clause" do
      assert value!("case 1 do\n  1 ->\n    a = 10\n    a + 1\nend") === 11
    end
  end

  describe "def" do
    test "defines a function, which is called by its name" do
      assert value!("def double(x), do: x * 2\ndouble(21)") === 42
      assert value!("def add(a, b) do\n  a + b\nend\nadd(1, 2)") === 3
      assert value!("def answer, do: 42\nanswer()") === 42
      assert value!("def answer(), do: 42\nanswer()") === 42
      assert value!("defp secret(x), do: x + 1\nsecret(1)") === 2
    end

    test "a function can be called above the place where it is defined" do
      assert value!("double(4)\ndef double(x), do: x * 2") === 8
      assert value!("y = double(4)\ndef double(x), do: x * 2\ny") === 8
    end

    test "functions of the same name and another number of arguments are different functions" do
      assert value!("def f(x), do: x\ndef f(x, y), do: x + y\nf(1) + f(1, 2)") === 4
    end

    test "a function can call itself and the others" do
      source = ~S"""
      def fact(n) do
        if n <= 1, do: 1, else: n * fact(n - 1)
      end

      def even?(n), do: (if n == 0, do: true, else: odd?(n - 1))
      def odd?(n), do: (if n == 0, do: false, else: even?(n - 1))

      "#{fact(20)} #{even?(10)} #{odd?(7)}"
      """

      assert value!(source) === "2432902008176640000 true true"
    end

    test "a parameter can be bound again in the body" do
      assert value!("def f(n) do\n  n = n + 1\n  n\nend\nf(1)") === 2
    end

    test "_ as a parameter takes an argument and keeps nothing" do
      assert value!("def first(a, _), do: a\nfirst(1, 2)") === 1
      assert value!("def first(a, _, _), do: a\nfirst(1, 2, 3)") === 1
    end

    test "a script of definitions alone gives nil" do
      assert value!("def f(), do: 1") === nil
    end
  end

  describe "fn" do
    test "makes a function value, which is called with .()" do
      assert value!("double = fn x -> x * 2 end\ndouble.(21)") === 42
      assert value!("add = fn a, b -> a + b end\nadd.(1, 2)") === 3
      assert value!("one = fn -> 1 end\none.()") === 1
      assert value!("(fn x -> x * 2 end).(4)") === 8
    end

    test "keeps the variables around it" do
      source = """
      make = fn a -> fn b -> a + b end end
      add5 = make.(5)
      add5.(1) + add5.(10)
      """

      assert value!(source) === 21
    end

    test "keeps the variables that it reads, and no others" do
      # Two function values of one fn are equal when what they keep is equal.
      assert value!("def make(n), do: fn -> 1 end\nmake(1) == make(2)") === true
      assert value!("def make(n), do: fn -> n end\nmake(1) == make(2)") === false
      assert value!("def make(n), do: fn -> n end\nmake(1) == make(1)") === true
    end

    test "hands on the variables that a function value inside it reads" do
      assert value!("x = 5\nf = fn -> fn -> x end end\nx = 6\nf.().()") === 5

      assert value!("x = 5\nf = fn a -> fn b -> fn c -> a + b + c + x end end end\nf.(1).(2).(3)") ===
               11
    end

    test "can be given to a function and returned by one" do
      assert value!("def twice(f, x), do: f.(f.(x))\ntwice(fn x -> x + 3 end, 1)") === 7
      assert value!("def adder(n), do: fn x -> x + n end\nadder(2).(3)") === 5
    end

    test "can call itself when it is handed to itself" do
      source = """
      sum = fn sum, n, acc ->
        if n == 0, do: acc, else: sum.(sum, n - 1, acc + n)
      end

      sum.(sum, 100, 0)
      """

      assert value!(source) === 5050
    end

    test "has a body of several statements" do
      assert value!("f = fn x ->\n  y = x + 1\n  y * 2\nend\nf.(1)") === 4
    end
  end

  describe "|>" do
    test "puts the value on its left in front of the arguments on its right" do
      source = """
      def double(x), do: x * 2
      def add(a, b), do: a + b

      5 |> double() |> add(1)
      """

      assert value!(source) === 11
    end

    test "works with a function value" do
      assert value!("f = fn x -> x + 1 end\n5 |> f.()") === 6
      assert value!("add = fn a, b -> a - b end\n10 |> add.(3)") === 7
    end

    test "works with div and rem" do
      assert value!("7 |> div(2)") === 3
      assert value!("7 |> rem(2)") === 1
    end
  end

  describe "the text of a script" do
    test "an empty script gives nil" do
      assert value!("") === nil
      assert value!("   \n\n  ") === nil
      assert value!("# nothing but a comment") === nil
    end

    test "comments, semicolons and brackets are those of Elixir" do
      assert value!("1 + 1 # two") === 2
      assert value!("x = 1; x + 1") === 2
      assert value!("(1; 2)") === 2
      assert value!("x =\n  1 +\n  2\nx") === 3
    end

    test "the result of a script is the value of its last statement" do
      assert value!("1\n2\n3") === 3
    end

    test "line endings of Windows are accepted" do
      assert value!("x = 1\r\nx + 1\r\n") === 2
    end
  end
end
