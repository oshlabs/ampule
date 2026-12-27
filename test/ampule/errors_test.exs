defmodule Ampule.ErrorsTest do
  @moduledoc false
  # What a script can do wrong while it runs. Every such mistake ends the run with
  # a reason, a sentence about the script, and the place.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Error
  alias Ampule.Report

  # {script, reason, message, {line, column}}
  @mistakes [
    {~S|1 + nil|, :not_numbers, ~S|arithmetic needs numbers, but this is 1 and nil|, {1, 3}},
    {~S|10 - "a"|, :not_numbers, ~S|arithmetic needs numbers, but this is 10 and "a"|, {1, 4}},
    {~S|"a" * 2|, :not_numbers, ~S|arithmetic needs numbers, but this is "a" and 2|, {1, 5}},
    {~S|1 / true|, :not_numbers, ~S|arithmetic needs numbers, but this is 1 and true|, {1, 3}},
    {~S|-"a"|, :not_a_number, ~S|- needs a number, but this is "a"|, {1, 1}},
    {~S|+nil|, :not_a_number, ~S|+ needs a number, but this is nil|, {1, 1}},
    {~S|div(1.0, 2)|, :not_whole_numbers,
     ~S|div and rem need whole numbers, but this is 1.0 and 2|, {1, 1}},
    {~S|rem(5, "a")|, :not_whole_numbers,
     ~S|div and rem need whole numbers, but this is 5 and "a"|, {1, 1}},
    {~S|10 / 0|, :division_by_zero, ~S|10 cannot be divided by zero|, {1, 4}},
    {~S|5 / 0.0|, :division_by_zero, ~S|5 cannot be divided by zero|, {1, 3}},
    {~S|div(1, 0)|, :division_by_zero, ~S|1 cannot be divided by zero|, {1, 1}},
    {~S|rem(5, 0)|, :division_by_zero, ~S|5 cannot be divided by zero|, {1, 1}},
    {~S|1.0e308 * 10.0|, :float_overflow, ~S|the result is too large for a float|, {1, 9}},
    {~S|1.0e308 + 1.0e308|, :float_overflow, ~S|the result is too large for a float|, {1, 9}},
    {~S|"a" <> 1|, :not_text, ~S|<> joins two pieces of text, but this is "a" and 1|, {1, 5}},
    {~S|nil <> "a"|, :not_text, ~S|<> joins two pieces of text, but this is nil and "a"|, {1, 5}},
    {~S|"#{fn -> 1 end}"|, :not_for_text, ~S|#Function<fn/0> cannot be put into a text with #{}|,
     {1, 1}},
    {~S|1 < "a"|, :not_ordered,
     ~S|only two numbers or two pieces of text can be ordered, but this is 1 and "a"|, {1, 3}},
    {~S|nil >= 1|, :not_ordered,
     ~S|only two numbers or two pieces of text can be ordered, but this is nil and 1|, {1, 5}},
    {~S|true < false|, :not_ordered,
     ~S|only two numbers or two pieces of text can be ordered, but this is true and false|,
     {1, 6}},
    {~S|5 and true|, :not_boolean, ~S|and needs true or false on its left, but this is 5|,
     {1, 3}},
    {~S|nil or 1|, :not_boolean, ~S|or needs true or false on its left, but this is nil|, {1, 5}},
    {~S|not 1|, :not_boolean, ~S|not needs true or false, but this is 1|, {1, 1}},
    {~S|1 = 2|, :no_match, ~S|the pattern on the left does not match 2|, {1, 3}},
    {~S|"a" = "b"|, :no_match, ~S|the pattern on the left does not match "b"|, {1, 5}},
    {"case 5 do\n  1 -> 2\nend", :no_clause, ~S|no clause of this case matches 5|, {1, 1}},
    {~S|x = 5| <> "\nx.()", :not_a_function, ~S|5 is not a function, so it cannot be called|,
     {2, 2}},
    {~S|nil.()|, :not_a_function, ~S|nil is not a function, so it cannot be called|, {1, 4}},
    {"f = fn x -> x end\nf.(1, 2)", :wrong_arity,
     ~S|#Function<fn/1> cannot be called with 2 arguments|, {2, 2}},
    {"f = fn x, y -> x + y end\nf.(1)", :wrong_arity,
     ~S|#Function<fn/2> cannot be called with 1 argument|, {2, 2}},
    {"f = fn x -> x end\nf.()", :wrong_arity,
     ~S|#Function<fn/1> cannot be called with 0 arguments|, {2, 2}},
    {"fn x -> x end", :result_cannot_leave,
     ~S|the script ends with #Function<fn/1>, and neither a function nor a regular expression can leave a script|,
     {1, 1}},
    {"x = 1\nf = fn -> x end\nf", :result_cannot_leave,
     ~S|the script ends with #Function<fn/0>, and neither a function nor a regular expression can leave a script|,
     {3, 1}}
  ]

  for {{source, reason, message, {line, column}}, index} <- Enum.with_index(@mistakes) do
    test "#{reason}: #{message} (#{index})" do
      error = error!(unquote(source))

      assert %Error{reason: unquote(reason), message: unquote(message)} = error
      assert Exception.message(error) == unquote(message)
      assert error.report.message == unquote(message)
      assert error.report.kind == :error
      assert error.report.at.line == unquote(line)
      assert error.report.at.column == unquote(column)
      assert error.report.at.in == "the main flow"
    end
  end

  describe "the limits a script can run into" do
    test "a whole number of more than 1024 bits" do
      source = """
      def square(x, times) do
        if times == 0, do: x, else: square(x * x, times - 1)
      end

      square(3, 20)
      """

      error = error!(source)
      assert error.reason == :number_too_large
      assert error.message == "the result is a whole number of more than 1024 bits"
      assert error.report.at == %{file: nil, module: nil, line: 2, column: 40, in: "square/2"}
    end

    test "the limit for whole numbers can be set" do
      assert value!("255 + 0", limits: [integer_bits: 8]) === 255
      error = error!("255 + 1", limits: [integer_bits: 8])
      assert error.message == "the result is a whole number of more than 8 bits"
    end

    test "a text over the limit for one value, from <>" do
      source = """
      def grow(text, times) do
        if times == 0, do: text, else: grow(text <> text, times - 1)
      end

      grow("0123456789abcdef", 20)
      """

      error = error!(source)
      assert error.reason == :value_too_large

      assert error.message ==
               "this text would have 2097152 bytes, and a value can have 1048576 at most"

      assert error.report.at.line == 2
      assert error.report.at.in == "grow/2"
      assert [{"text", text}, {"times", "4"}] = error.report.variables

      assert text ==
               ~S|"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123"... (1048576 bytes)|
    end

    test "a text over the limit for one value, from \#{}" do
      source = ~S"""
      x = "0123456789"
      "#{x}#{x}"
      """

      assert value!(source, limits: [value_bytes: 20]) === "01234567890123456789"
      error = error!(source, limits: [value_bytes: 19])
      assert error.reason == :value_too_large
      assert error.message == "this text would have 20 bytes, and a value can have 19 at most"
    end

    test "a text of exactly the limit is allowed" do
      assert value!(~S|"abcd" <> "efgh"|, limits: [value_bytes: 8]) === "abcdefgh"
      assert error!(~S|"abcd" <> "efghi"|, limits: [value_bytes: 8]).reason == :value_too_large
    end

    test "calls nested deeper than the limit" do
      source = """
      def count(n) do
        1 + count(n + 1)
      end

      count(0)
      """

      error = error!(source)
      assert error.reason == :call_depth

      assert error.message ==
               "calls are nested more than 10000 deep (a function that keeps calling itself?)"

      assert error.report.at == %{file: nil, module: nil, line: 2, column: 7, in: "count/1"}

      assert error.report.stack == [
               %{in: "count/1", file: nil, module: nil, line: 2, times: 25, through: nil}
             ]

      assert error.report.more_calls == 9975
      assert error.report.variables == [{"n", "9999"}]
    end

    test "the limit for the depth of calls counts the calls that have not returned" do
      source = """
      def down(n) do
        if n == 0, do: 0, else: 1 + down(n - 1)
      end

      down(DEPTH)
      """

      at = fn depth -> String.replace(source, "DEPTH", Integer.to_string(depth)) end

      assert value!(at.(49), limits: [call_depth: 50]) === 49
      assert error!(at.(50), limits: [call_depth: 50]).reason == :call_depth
      assert value!(at.(9_999), limits: [run_steps: 1_000_000]) === 9_999
    end

    test "a comparison that goes through too many parts" do
      # Each round keeps the function of the round before twice, so the value has
      # twice as many parts as the one before and takes a few words of memory more.
      source = """
      def tower(f, rounds) do
        if rounds == 0 do
          f
        else
          g = f
          tower(fn -> g == f end, rounds - 1)
        end
      end

      base = fn -> 0 end
      tower(base, 40) == tower(base, 40)
      """

      error = error!(source)
      assert error.reason == :comparison_too_large
      assert error.message == "this comparison goes through more than 300000 parts"
      assert error.report.at.line == 11

      assert error!(source, limits: [compare_parts: 50]).message ==
               "this comparison goes through more than 50 parts"
    end
  end

  describe "the report of an error" do
    test "names the function, the calls that led there and the variables" do
      source = """
      def outer(a) do
        b = a * 2
        inner(b, "x") + 1
      end

      def inner(c, d) do
        e = c + 1
        e + d
      end

      start = 1
      outer(start)
      """

      error = error!(source, [])
      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, file: "nested.amp")
      {:error, named, _run} = Ampule.run(program)

      assert error.report.at == %{file: nil, module: nil, line: 8, column: 5, in: "inner/2"}

      assert named.report.at == %{
               file: "nested.amp",
               module: nil,
               line: 8,
               column: 5,
               in: "inner/2"
             }

      assert named.report.stack == [
               %{in: "outer/1", file: "nested.amp", module: nil, line: 3, times: 1, through: nil},
               %{
                 in: "the main flow",
                 file: "nested.amp",
                 module: nil,
                 line: 12,
                 times: 1,
                 through: nil
               }
             ]

      assert named.report.variables == [{"c", "2"}, {"d", ~S|"x"|}, {"e", "3"}]

      assert Report.format(named.report, source: source) == """
             ** (script error) arithmetic needs numbers, but this is 3 and "x"
                 nested.amp:8:5: in inner/2
                   |
                 8 |   e + d
                   |     ^
                 called from outer/1, nested.amp:3
                 called from the main flow, nested.amp:12
                 variables there: c = 2, d = "x", e = 3\
             """
    end

    test "a call in tail position leaves no trace, as in Elixir" do
      source = """
      def first(x), do: second(x)
      def second(x), do: third(x) + 0
      def third(x), do: x + nil

      first(1)
      """

      error = error!(source)
      assert error.report.at.in == "third/1"
      assert Enum.map(error.report.stack, & &1.in) == ["second/1", "the main flow"]
    end

    test "names a function value by the function it was written in" do
      source = """
      def make(n) do
        fn x -> x + n end
      end

      add = make(nil)
      add.(1)
      """

      error = error!(source)

      assert error.report.at == %{
               file: nil,
               module: nil,
               line: 2,
               column: 13,
               in: "a function in make/1"
             }

      assert error.report.stack == [
               %{in: "the main flow", file: nil, module: nil, line: 6, times: 1, through: nil}
             ]

      assert error.report.variables == [{"n", "nil"}, {"x", "1"}]
    end

    test "shows a variable that was bound again with its last value" do
      error = error!("x = 1\nx = 2\nx = x + 1\nx + nil")
      assert error.report.variables == [{"x", "3"}]
    end

    test "shows only the variables that can be seen at the place" do
      source = """
      a = 1
      if a == 1 do
        b = 2
        b + nil
      end
      c = 3
      """

      assert error!(source).report.variables == [{"a", "1"}, {"b", "2"}]

      source = """
      a = 1
      if a == 1 do
        b = 2
      end
      c = 3
      c + nil
      """

      assert error!(source).report.variables == [{"a", "1"}, {"c", "3"}]
    end

    test "cuts a long value off" do
      source = ~S"""
      long = "0123456789" <> "0123456789" <> "0123456789" <> "0123456789" <> "0123456789"
      double = long <> long
      double + 1
      """

      error = error!(source)
      [{"long", long}, {"double", double}] = error.report.variables
      assert long == ~S|"01234567890123456789012345678901234567890123456789"|

      assert double ==
               ~S|"01234567890123456789012345678901234567890123456789012345678901234567"... (100 bytes)|

      assert error.message =~
               ~S|but this is "0123456789012345678901234567890123456789012345678901234567"... (100 bytes) and 1|
    end

    test "lists at most 20 variables" do
      bindings = Enum.map_join(1..30, "\n", &"v#{&1} = #{&1}")
      error = error!(bindings <> "\nv1 + nil")

      assert length(error.report.variables) == 20
      assert hd(error.report.variables) == {"v1", "1"}
      assert List.last(error.report.variables) == {"v20", "20"}
    end

    test "puts many variables on lines of their own" do
      bindings = Enum.map_join(1..12, "\n", &"variable_number_#{&1} = #{&1}")
      text = Report.format(error!(bindings <> "\nnil + 1").report)

      assert text =~
               "    variables there:\n        variable_number_1 = 1\n        variable_number_2 = 2\n"
    end

    test "folds a call that is repeated, and tells how many calls it leaves out" do
      source = """
      def down(n) do
        if n == 0, do: nil + 1, else: 1 + down(n - 1)
      end

      def start(n), do: down(n) + 1

      start(DEPTH)
      """

      at = fn depth ->
        error!(String.replace(source, "DEPTH", Integer.to_string(depth))).report
      end

      assert at.(3).stack == [
               %{in: "down/1", file: nil, module: nil, line: 2, times: 3, through: nil},
               %{in: "start/1", file: nil, module: nil, line: 5, times: 1, through: nil},
               %{in: "the main flow", file: nil, module: nil, line: 7, times: 1, through: nil}
             ]

      assert at.(3).more_calls == 0

      assert at.(23).stack == [
               %{in: "down/1", file: nil, module: nil, line: 2, times: 23, through: nil},
               %{in: "start/1", file: nil, module: nil, line: 5, times: 1, through: nil},
               %{in: "the main flow", file: nil, module: nil, line: 7, times: 1, through: nil}
             ]

      assert at.(24).stack == [
               %{in: "down/1", file: nil, module: nil, line: 2, times: 24, through: nil},
               %{in: "start/1", file: nil, module: nil, line: 5, times: 1, through: nil}
             ]

      assert at.(24).more_calls == 1

      assert at.(100).stack == [
               %{in: "down/1", file: nil, module: nil, line: 2, times: 25, through: nil}
             ]

      assert at.(100).more_calls == 77

      text = Report.format(at.(100))
      assert text =~ "    called from down/1, script:2 (25 times)\n    ... and 77 more calls"
      assert Report.format(at.(24)) =~ "    ... and 1 more call\n"
    end
  end

  describe "an error ends the run" do
    test "and the run cannot go on" do
      {:error, error, run} = "1 + nil" |> compile!() |> Ampule.run()

      assert run.status == :failed
      assert Ampule.where(run) == error.report
      # Through apply/3, because the compiler sees that these calls cannot succeed
      # and says so when they are written out.
      for {function, arguments} <- [continue: [run], grant: [run, [steps: 10]]] do
        assert_raise ArgumentError, ~r/this run has failed/, fn ->
          apply(Ampule, function, arguments)
        end
      end
    end

    test "after the steps it took" do
      {:error, _error, run} = "x = 1\ny = 2\nx + y + nil" |> compile!() |> Ampule.run()
      assert run.steps == 10
    end

    test "an Ampule.Error can be raised" do
      {:error, error, _run} = "1 + nil" |> compile!() |> Ampule.run()

      assert_raise Error, "arithmetic needs numbers, but this is 1 and nil", fn -> raise error end
    end
  end
end
