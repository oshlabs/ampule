defmodule Ampule.BranchesTest do
  @moduledoc false
  # unless, cond and with, functions with several clauses, & and raise.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Report
  alias Ampule.Symbol

  describe "unless" do
    test "is if the other way round" do
      assert value!("unless false, do: 1") == 1
      assert value!("unless true, do: 1") == nil
      assert value!("unless nil, do: 1, else: 2") == 1
      assert value!("unless 0, do: 1, else: 2") == 2
      assert value!("unless 1 > 2 do\n  :small\nelse\n  :big\nend") == %Symbol{name: "small"}
    end

    test "needs a condition and a do block" do
      assert diagnostic!("unless do\n  1\nend").message ==
               "unless needs a condition and a do block"
    end

    test "is switched off with if" do
      dialect = %Dialect{features: Dialect.features() -- [:if]}

      assert diagnostic!("unless true, do: 1", dialect: dialect).message ==
               "unless is switched off in this dialect"
    end
  end

  describe "cond" do
    test "gives the result of the first condition that holds" do
      source = fn value ->
        """
        x = #{value}

        cond do
          x > 5 -> :big
          x > 1 -> :middle
          true -> :small
        end
        """
      end

      assert value!(source.(9)) == %Symbol{name: "big"}
      assert value!(source.(3)) == %Symbol{name: "middle"}
      assert value!(source.(0)) == %Symbol{name: "small"}
    end

    test "takes anything but nil and false for a condition that holds" do
      assert value!("cond do\n  nil -> 1\n  false -> 2\n  :ok -> 3\nend") == 3
      assert value!("cond do\n  0 -> :zero\nend") == %Symbol{name: "zero"}
    end

    test "works on a condition only when the ones before it do not hold" do
      assert value!("cond do\n  true -> 1\n  1 + nil -> 2\nend") == 1
      assert error!("cond do\n  false -> 1\n  1 + nil -> 2\nend").reason == :not_numbers
    end

    test "a name that a condition binds can be read in its result, and not after it" do
      assert value!("cond do\n  x = 5 -> x + 1\nend") == 6
      assert diagnostic!("cond do\n  x = 5 -> x\nend\nx").message == "undefined variable x"
    end

    test "ends the run when no condition holds" do
      error = error!("x = 1\ncond do\n  x > 5 -> :big\n  x > 3 -> :middle\nend")

      assert error.reason == :no_cond_clause
      assert error.message == "none of the conditions of this cond is true"
      assert error.report.at.line == 2
    end

    test "is written with a do block of clauses" do
      message = "cond needs a do block with clauses written as condition -> result"

      assert diagnostic!("cond do\nend").message == message
      assert diagnostic!("cond do\n  1\nend").message == message

      assert diagnostic!("cond do\n  a, b -> 1\nend").message ==
               "a clause of cond has one condition on the left of ->, and no guard"

      assert diagnostic!("x = 1\ncond do\n  x when x -> 1\nend").message ==
               "a clause of cond has one condition on the left of ->, and no guard"
    end

    test "is switched off with if" do
      dialect = %Dialect{features: Dialect.features() -- [:if]}

      assert diagnostic!("cond do\n  true -> 1\nend", dialect: dialect).message ==
               "cond is switched off in this dialect"
    end
  end

  describe "with" do
    test "goes on while its steps match, and gives the result of its body" do
      source = """
      with {:ok, a} <- {:ok, 1},
           {:ok, b} <- {:ok, a + 1} do
        a + b
      end
      """

      assert value!(source) == 3
      assert value!("with a <- 1, do: a + 1") == 2
      assert value!("with [a | _] <- [1, 2], true <- a > 0, do: a") == 1
    end

    test "gives the value that did not match, when it has no else" do
      source = """
      with {:ok, a} <- {:ok, 1},
           {:ok, b} <- {:error, a} do
        a + b
      end
      """

      assert value!(source) == {:error, 1}
      assert value!("with {:ok, a} <- :none, do: a") == %Symbol{name: "none"}
    end

    test "hands the value that did not match to its else" do
      source = fn value ->
        """
        with {:ok, a} <- #{value} do
          {:got, a}
        else
          {:error, reason} when reason == :busy -> :later
          {:error, _reason} -> :never
          other -> {:what, other}
        end
        """
      end

      assert value!(source.("{:ok, 1}")) == {%Symbol{name: "got"}, 1}
      assert value!(source.("{:error, :busy}")) == %Symbol{name: "later"}
      assert value!(source.("{:error, :gone}")) == %Symbol{name: "never"}
      assert value!(source.("7")) == {%Symbol{name: "what"}, 7}
    end

    test "ends the run when its else has no clause for the value" do
      error = error!("with {:ok, a} <- {:no, 1} do\n  a\nelse\n  :none -> 0\nend")

      assert error.reason == :no_with_clause
      assert error.message == "no clause of the else of this with matches {:no, 1}"
      assert error.report.at.line == 1
    end

    test "a step can have a guard" do
      assert value!("with {:ok, a} when a > 5 <- {:ok, 9}, do: a") == 9
      assert value!("with {:ok, a} when a > 5 <- {:ok, 1}, do: a") == {:ok, 1}
      assert value!("with a when length(a) > 0 <- 5, do: :list") == 5
    end

    test "a step without <- is worked on, and what it binds can be read after it" do
      assert value!("with {:ok, a} <- {:ok, 1}, b = a + 1, {:ok, c} <- {:ok, b * 2}, do: c") == 4
      assert value!("with x = 1, y = x + 1 do\n  x + y\nend") == 3
      assert error!("with {a, b} = 5, do: a + b").reason == :no_match
    end

    test "a step can read what the steps before it have bound" do
      assert value!("with a <- 1, a <- a + 1, a <- a + 1, do: a") == 3
    end

    test "what its steps and its body bind is gone after it" do
      assert value!("a = 1\nwith a <- 2, do: a\na") == 1
      assert diagnostic!("with a <- 1 do\n  b = a\nend\nb").message == "undefined variable b"
      assert diagnostic!("with a <- 1, do: a\na").message == "undefined variable a"

      # The else sees what stood before the with, and nothing of its steps.
      assert diagnostic!("with a <- 1, :no <- a do\n  1\nelse\n  _ -> a\nend").message ==
               "undefined variable a"
    end

    test "can be written on one line" do
      assert value!("with {:ok, a} <- {:ok, 1}, do: a, else: (_ -> 2)") == 1
      assert value!("with {:ok, a} <- :no, do: a, else: (_ -> 2)") == 2
      assert value!("with {:ok, a} <- :no, do: a, else: (:no -> 7; _ -> 2)") == 7
      assert value!("with do: 5") == 5
      assert value!("x = with {:ok, a} <- {:ok, 1}, do: a\nx + 1") == 2
    end

    test "says what is wrong with one that is not written right" do
      else_message = "the else of with has clauses written as pattern -> result"

      assert diagnostic!("with a <- 1").message == "with needs a do block"
      assert diagnostic!("with a <- 1 do\n  a\nelse\nend").message == else_message
      assert diagnostic!("with a <- 1 do\n  a\nelse\n  5\nend").message == else_message
      assert diagnostic!("with a <- 1, do: a, else: 5").message == else_message

      assert diagnostic!("with a <- 1 do\n  a\nelse\n  x, y -> 5\nend").message ==
               "a clause of the else of with has one pattern on the left of ->"

      assert diagnostic!("a <- 1").message =~ "<-"
      assert diagnostic!("x = (a <- 1)").message =~ "<-"
    end

    test "is switched off by itself" do
      dialect = %Dialect{features: Dialect.features() -- [:with]}

      assert diagnostic!("with a <- 1, do: a", dialect: dialect).message ==
               "with is switched off in this dialect"
    end
  end

  describe "a function with several clauses" do
    test "takes the first clause that matches its arguments" do
      source = """
      def count([]), do: 0
      def count([_ | rest]), do: 1 + count(rest)

      def kind(0), do: :zero
      def kind(n) when n > 0, do: :positive
      def kind(_), do: :negative

      {count([1, 2, 3]), kind(0), kind(4), kind(-4)}
      """

      assert value!(source) ==
               {3, %Symbol{name: "zero"}, %Symbol{name: "positive"}, %Symbol{name: "negative"}}
    end

    test "has clauses with do blocks, and clauses that are private" do
      source = """
      defp tag(x) when is_integer(x) do
        y = x + 1
        {:number, y}
      end

      defp tag(x) when is_binary(x) do
        {:text, x <> "!"}
      end

      {tag(1), tag("a")}
      """

      assert value!(source) == {{%Symbol{name: "number"}, 2}, {%Symbol{name: "text"}, "a!"}}
    end

    test "is one function for each number of arguments" do
      assert value!("def f(1), do: :one\ndef f(1, 2), do: :two\n{f(1), f(1, 2)}") ==
               {%Symbol{name: "one"}, %Symbol{name: "two"}}
    end

    test "ends the run when no clause matches, and says which arguments it got" do
      error = error!("def f(0), do: 0\ndef f(1), do: 1\nf(2)")
      assert error.reason == :no_function_clause
      assert error.message == "no clause of f/1 matches the argument 2"
      assert error.report.at.line == 3
      assert error.report.at.in == "the main flow"

      error = error!(~S|def f(1, _), do: 1| <> "\n" <> ~S|f(2, "two")|)
      assert error.message == ~S|no clause of f/2 matches the arguments 2 and "two"|

      error = error!("def f(1, _, _), do: 1\nf(2, :b, [3])")
      assert error.message == "no clause of f/3 matches the arguments 2, :b and [3]"
    end

    test "shows less of each argument when there are many, and eight at most" do
      text = String.duplicate("x", 100)
      parameters = Enum.map_join(1..10, ", ", fn _ -> "0" end)
      arguments = Enum.map_join(1..10, ", ", fn _ -> ~s("#{text}") end)

      error = error!("def f(#{parameters}), do: 1\nf(#{arguments})")

      assert error.message =~ "no clause of f/10 matches the arguments \"xxx"
      assert String.ends_with?(error.message, ", ...")
      assert byte_size(error.message) < 400
      assert length(String.split(error.message, ", ")) == 9
    end

    test "a clause is tried only when the ones before it do not match" do
      assert value!("def f(_), do: 1\ndef f(x), do: x + nil\nf(5)") == 1
      assert value!("def f(), do: 1\ndef f(), do: 2\nf()") == 1
    end

    test "can call itself in tail position from any clause" do
      source = """
      def down(0, acc), do: acc
      def down(n, acc) when rem(n, 2) == 0, do: down(n - 1, acc + 1)
      def down(n, acc), do: down(n - 1, acc)

      down(100_000, 0)
      """

      assert value!(source, limits: [run_steps: 10_000_000]) == 50_000
    end

    test "its clauses stand together" do
      diagnostic = diagnostic!("def f(1), do: :one\ndef g(), do: 1\ndef f(2), do: :two")

      assert diagnostic.message == "the clauses of f/1 do not stand together"

      assert diagnostic.hint ==
               "a function with several clauses is written as one def after the other"

      assert diagnostic.line == 3

      # A statement of the main flow between two clauses does not part them.
      assert value!("def f(1), do: 1\nx = 1\ndef f(2), do: 2\nf(x + 1)") == 2
    end

    test "its clauses are all def or all defp" do
      diagnostic = diagnostic!("def f(1), do: :one\ndefp f(2), do: :two")

      assert diagnostic.message == "f/1 is defined with def and with defp"
      assert diagnostic.line == 2
    end
  end

  describe "a function value with several clauses" do
    test "takes the first clause that matches its arguments" do
      source = """
      f = fn
        0 -> :zero
        n when n > 0 -> :positive
        _ -> :negative
      end

      {f.(0), f.(1), f.(-1)}
      """

      assert value!(source) ==
               {%Symbol{name: "zero"}, %Symbol{name: "positive"}, %Symbol{name: "negative"}}

      assert value!("(fn\n  [] -> 0\n  [h | _] -> h\nend).([7])") == 7
      assert value!("f = fn 1 -> :one; _ -> :more end\nf.(2)") == %Symbol{name: "more"}
    end

    test "keeps the variables that any of its clauses reads" do
      source = """
      a = 10
      b = 20
      f = fn
        0 -> a
        _ -> b
      end

      a = 0
      {f.(0), f.(1), a}
      """

      assert value!(source) == {10, 20, 0}
    end

    test "has clauses that take the same number of arguments" do
      message = "the clauses of a function value take the same number of arguments"

      assert diagnostic!("fn\n  1 -> :one\n  x, y -> :two\nend").message == message
      assert diagnostic!("fn x -> 1; -> 2 end").message == message
    end

    test "ends the run when no clause matches" do
      error = error!("f = fn\n  1 -> :one\n  2 -> :two\nend\nf.(3)")

      assert error.reason == :no_function_clause
      assert error.message == "no clause of the function matches the argument 3"

      assert error!("(fn {a, b} -> a + b end).(1)").message ==
               "no clause of the function matches the argument 1"

      assert error!("(fn 1 -> 1 end).(1, 2)").reason == :wrong_arity
    end
  end

  describe "&" do
    test "makes a function value of an expression with places for its arguments" do
      assert value!("(&(&1 * 2)).(4)") == 8
      assert value!("(&(&1 + &2 + &3)).(1, 2, 3)") == 6
      assert value!("(&(&2 - &1)).(1, 10)") == 9
      assert value!("(&(&1 + &1)).(2)") == 4
      assert value!("(& &1).(4)") == 4
      assert value!("(& &1 + 1).(1)") == 2
      assert value!("f = &(&1)\nf.(1)") == 1
    end

    test "captures a tuple, a list, a map and a text" do
      assert value!("(&{&1, &2}).(1, 2)") == {1, 2}
      assert value!("(&[&1 | &2]).(1, [2])") == [1, 2]
      assert value!("(&%{a: &1}).(3)") == %{%Symbol{name: "a"} => 3}
      assert value!(~S|(&"a#{&1}").(1)|) == "a1"
      assert value!(~S|(&(&1.name)).(%{name: "x"})|) == "x"
      assert value!("(&(&1[:a])).(%{a: 1})") == 1
      assert value!("(&(&1 |> abs())).(-1)") == 1
    end

    test "reads the variables around it, as fn does" do
      assert value!("x = 10\nf = &(&1 + x)\nx = 0\nf.(1)") == 11
    end

    test "makes a function value of a function of the script" do
      source = """
      def double(x), do: x * 2
      defp twice(f, x), do: f.(f.(x))

      twice(&double/1, 3)
      """

      assert value!(source) == 12
      assert value!("def pair(a, b), do: {a, b}\nf = &pair/2\nf.(1, 2)") == {1, 2}
      assert value!("def five(), do: 5\n(&five/0).()") == 5
    end

    test "makes a function value of a function of the language" do
      assert value!("(&is_integer/1).(1)") == true
      assert value!("(&elem/2).({1, 2}, 0)") == 1
      assert value!("(&div/2).(7, 2)") == 3
      assert value!("f = &length/1\nf.([1, 2])") == 2
      assert error!("f = &hd/1\nf.([])").reason == :bad_argument
    end

    test "makes a function value of a command" do
      alias Ampule.Test.Toolbox

      assert value!("f = &add/2\nf.(1, 2)", dialect: Toolbox, context: Toolbox.context()) == 3
    end

    test "the function value is called with as many arguments as it has places" do
      assert error!("(&(&1)).()").reason == :wrong_arity
      assert error!("(&(&1)).(1, 2)").reason == :wrong_arity
      assert value!("is_function(&(&1 + &2), 2)") == true
    end

    test "an error inside it is reported at its place, without a variable for its places" do
      error = error!("x = 1\nf = &hd/1\nf.(x)")
      assert error.report.variables == []
      assert error.report.at.line == 2

      error = error!("f = &(&1 + nil)\nf.(1)")
      assert error.report.variables == [{"&1", "1"}]
    end

    test "says what is wrong with one that is not written right" do
      for {source, message} <- [
            {"&(&1 + &3)", "what & captures has &3, and no &2"},
            {"&(&2 + 1)", "what & captures has &2, and no &1"},
            {"&(1 + 2)", "& needs a place for an argument in what it captures, as in &(&1 + 1)"},
            {"x = 1\n&x", "& needs a place for an argument in what it captures, as in &(&1 + 1)"},
            {"&1", "&1 stands inside what & captures, as in &(&1 + 1)"},
            {"1 + &2", "&2 stands inside what & captures, as in &(&1 + 1)"},
            {"&(&0)", "a place for an argument is counted from &1, up to &255"},
            {"&(&(&1))", "& cannot stand inside what another & captures"},
            {"&nope/1", "undefined function nope/1"},
            {"def double(x), do: x\n&double/2", "undefined function double/2"},
            {"&abs/2", "undefined function abs/2"},
            {"&Strin.upcase/1", "module Strin is not available"},
            {"&String.upcas/1", "String.upcas/1 is not a function of the library"},
            {"&String.upcase/3", "String.upcase/3 is not a function of the library"}
          ] do
        assert diagnostic!(source).message == message, source
      end

      assert diagnostic!("&(1 + 2)").hint ==
               "a function is captured with its name and the number of its arguments, as in &name/1"

      assert diagnostic!("def double(x), do: x\n&double/2").hint == "did you mean double/1?"
    end

    test "every &name/1 of one function is the same function value" do
      assert value!("def f(x), do: x\n(&f/1) == (&f/1)") == true
      assert value!("def f(x), do: x\ndef g(), do: &f/1\ndef h(), do: &f/1\ng() == h()") == true
      assert value!("def f(x), do: x\ndef f(x, y), do: x + y\n(&f/1) == (&f/2)") == false
      assert value!("(&abs/1) == (&abs/1)") == true
      assert value!("(&(&1 + 1)) == (&(&1 + 1))") == false

      # The program does not grow by the number of the arguments with each one.
      parameters = Enum.map_join(1..255, ", ", &"a#{&1}")
      source = "def g(#{parameters}), do: a1\n" <> String.duplicate("h = &g/255\n", 100)
      {nodes, _functions, _library, _names, _tables} = compile!(source).code

      assert tuple_size(nodes) < 1_000
    end

    test "an error inside &name/1 is reported in &name/1, at the first place it is written" do
      error = error!("def f(1), do: 1\ng = &f/1\nh = &f/1\nh.(2)")

      assert error.message == "no clause of f/1 matches the argument 2"
      assert error.report.at == %{file: nil, module: nil, line: 2, column: 5, in: "&f/1"}
      assert error.report.variables == []

      assert error!("g = &abs/1\ng.(:a)").report.at.in == "&abs/1"
    end

    test "is switched off with fn" do
      dialect = %Dialect{features: Dialect.features() -- [:fn]}

      assert diagnostic!("&(&1 + 1)", dialect: dialect).message ==
               "& is switched off in this dialect"

      assert diagnostic!("&abs/1", dialect: dialect).message ==
               "& is switched off in this dialect"
    end
  end

  describe "raise" do
    test "ends the run with the text as its message" do
      error = error!(~S|raise "no route to the desk"|)

      assert error.reason == :raised
      assert error.message == "no route to the desk"
      assert error.report.kind == :error
      assert Report.format(error.report) =~ "** (script error) no route to the desk"
    end

    test "takes any expression that gives a text" do
      assert error!(~S|raise("boom")|).message == "boom"
      assert error!(~S|x = "bo"| <> "\n" <> ~S|raise x <> "om"|).message == "boom"
      assert error!(~S|raise "a#{1 + 1}b"|).message == "a2b"
      assert error!(~S|def f(x), do: raise "no #{x}"| <> "\nf(1)").message == "no 1"
    end

    test "ends the run wherever it stands" do
      assert error!(~S|x = raise "boom"| <> "\nx").reason == :raised
      assert error!(~S|1 + raise("in a sum")|).message == "in a sum"
      assert error!(~S|if true, do: raise("in if")|).message == "in if"
      assert value!(~S|if false, do: raise("not reached")|) == nil
    end

    test "is reported with the calls that led to it" do
      error =
        error!(
          "def check(x) do\n  if x > 1, do: raise(\"too many\"), else: x\nend\n\n1 + check(2)"
        )

      assert error.report.at == %{file: nil, module: nil, line: 2, column: 17, in: "check/1"}

      assert error.report.stack == [
               %{in: "the main flow", file: nil, module: nil, line: 5, times: 1, through: nil}
             ]

      assert error.report.variables == [{"x", "2"}]
    end

    test "shows at most 300 bytes of the text" do
      error = error!(~s|raise "#{String.duplicate("é", 600)}"|)
      assert error.message == String.duplicate("é", 150) <> "..."

      # A character that the cut goes through is left out.
      error = error!(~s|raise "a#{String.duplicate("é", 200)}"|)
      assert error.message == "a" <> String.duplicate("é", 149) <> "..."

      error = error!(~s|raise "#{String.duplicate("a", 300)}"|)
      assert error.message == String.duplicate("a", 300)

      assert error!(~S|raise ""|).message == "the script raised an error without a text"
    end

    test "shows the text on one line, whatever is in it" do
      error = error!(~S|raise "two\nlines\r\n\tand\e[31m a\u2028b\u0085c\x7F"|)
      assert error.message == "two lines   and [31m a b c "

      # A script cannot write a line of its own into what the host logs.
      report = Report.format(error.report)
      assert length(String.split(report, "\n")) == 2

      error =
        error!(~S|raise <<"ab", 255, "c">>|, dialect: %Dialect{features: Dialect.features()})

      assert error.message == "ab\uFFFDc"
    end

    test "shows the text without a character that turns the direction of text around" do
      error = error!(~S|raise "a\u{202E}b\u{2066}c\u{200F}d\u{61C}e\u{2069}f\u{202C}"|)
      assert error.message == "a b c d e f "
    end

    test "needs a text" do
      for {value, shown} <- [{"5", "5"}, {":ok", ":ok"}, {"nil", "nil"}, {"[1]", "[1]"}] do
        error = error!("raise #{value}")
        assert error.reason == :bad_argument
        assert error.message == "raise needs a text, but this is #{shown}"
      end
    end

    test "has no kinds of errors" do
      message = ~S|raise takes one text, as in raise "no route"|

      assert diagnostic!("raise ArgumentError").message == message
      assert diagnostic!(~S|raise ArgumentError, "no"|).message == message
      assert diagnostic!(~S|raise "a", "b"|).message == message

      assert diagnostic!("raise ArgumentError").hint ==
               "a script has no kinds of errors with a name: the text says what went wrong"
    end

    test "is switched off by itself" do
      dialect = %Dialect{features: Dialect.features() -- [:raise]}

      assert diagnostic!(~S|raise "no"|, dialect: dialect).message ==
               "raise is switched off in this dialect"
    end
  end
end
