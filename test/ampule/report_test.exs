defmodule Ampule.ReportTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Limits
  alias Ampule.Report
  alias Ampule.Test.Colliding

  defp report(source, opts \\ []), do: error!(source, opts).report

  describe "format/2" do
    test "without the text of the script gives the place alone" do
      assert Report.format(report("x = 1\nx + nil")) == """
             ** (script error) arithmetic needs numbers, but this is 1 and nil
                 script:2:3: in the main flow
                 variables there: x = 1\
             """
    end

    test "with the text of the script shows the line and a marker" do
      source = "x = 1\nx + nil"

      assert Report.format(report(source), source: source) == """
             ** (script error) arithmetic needs numbers, but this is 1 and nil
                 script:2:3: in the main flow
                   |
                 2 | x + nil
                   |   ^
                 variables there: x = 1\
             """
    end

    test "lines up the marker under a line number of several digits" do
      source = String.duplicate("\n", 120) <> "  1 + nil"

      assert Report.format(report(source), source: source) == """
             ** (script error) arithmetic needs numbers, but this is 1 and nil
                 script:121:5: in the main flow
                     |
                 121 |   1 + nil
                     |     ^\
             """
    end

    test "cuts a long line of the script off, and leaves the marker out when it is beyond the cut" do
      short = "x = nil\n" <> "x + 1 + " <> String.duplicate("1 + ", 100) <> "1"
      text = Report.format(report(short), source: short)
      [_head, _place, _bar, line, marker | _rest] = String.split(text, "\n")

      assert String.length(line) == 4 + 4 + 160
      assert marker == "      |   ^"

      far = "x = nil\n" <> String.duplicate("1 + ", 50) <> "x + 1"
      text = Report.format(report(far), source: far)

      assert text =~ "    script:2:199: in the main flow\n      |\n    2 | 1 + 1 + "
      refute text =~ "^"
    end

    test "shows a line as it is, with tabs and with characters of several bytes" do
      source = "é = nil\n\t\"→\" <> é"
      text = Report.format(report(source), source: source)

      assert text =~ "    2 | \t\"→\" <> é\n      |      ^\n"
    end

    test "works with a text that is not the text of the script" do
      report = report("x = 1\n\n\nx + nil")

      assert Report.format(report, source: "one line") =~
               "    script:4:3: in the main flow\n    variables"

      assert Report.format(report, source: "") =~
               "    script:4:3: in the main flow\n    variables"

      assert Report.format(report, source: nil) =~
               "    script:4:3: in the main flow\n    variables"

      assert Report.format(report, source: "a\nb\nc\n" <> <<0xFF, 0xFE>> <> " + nil") =~
               "    4 | \u{FFFD}\u{FFFD} + nil\n"
    end

    test "raises for an option that does not exist" do
      assert_raise ArgumentError, ~r/unknown keys \[:color\]/, fn ->
        Report.format(%Report{}, color: true)
      end
    end

    test "is text, whatever the script holds" do
      source = ~S"""
      text = "\xFF\xFE\x00"
      long = "é" <> "é" <> "é" <> "é" <> "é" <> "é" <> "é" <> "é" <> "é" <> "é"
      f = fn -> long end
      text <> 1
      """

      report = report(source)
      text = Report.format(report, source: source)

      assert String.valid?(text)

      assert report.variables == [
               {"text", "<<255, 254, 0>>"},
               {"long", ~S|"éééééééééé"|},
               {"f", "#Function<fn/0>"}
             ]
    end
  end

  describe "a report" do
    test "is small, whatever the script holds" do
      # A text of a megabyte, a number of 1,024 bits, and a function value that
      # keeps so many others that it would have 2^40 parts written out.
      source = ~S"""
      def grow(text, times) do
        if times == 0, do: text, else: grow(text <> text, times - 1)
      end

      def square(x, times) do
        if times == 0, do: x, else: square(x * x, times - 1)
      end

      def tower(f, rounds) do
        if rounds == 0 do
          f
        else
          g = f
          tower(fn -> g == f end, rounds - 1)
        end
      end

      def fail(megabyte, number, function) do
        megabyte + 1
      end

      fail(grow("0123456789abcdef", 16), square(3, 9), tower(fn -> 0 end, 40))
      """

      report = report(source)
      text = Report.format(report, source: source)

      assert report.at.in == "fail/3"

      assert [{"megabyte", megabyte}, {"number", number}, {"function", "#Function<fn/0>"}] =
               report.variables

      assert megabyte =~ ~r/^"0123456789abcdef.*"\.\.\. \(1048576 bytes\)$/
      assert number =~ ~r/^\d{70}\.\.\.$/
      assert byte_size(text) < 700
      assert :erts_debug.flat_size(report) < 300
    end

    # Names can be found that all hash the same in a map of the BEAM, which
    # keeps them in one row and goes through the row for each of them (see
    # Ampule.Test.Colliding). With the names of the variables as the keys of a
    # map, the report of a stored program with 30,000 such names took 3.6
    # seconds, and 18 ms with other names.
    test "of 8,000 variables with names that hash the same is made as fast as with others" do
      names = Colliding.names(8_000)

      others =
        for name <- names do
          last = if binary_part(name, 15, 1) == "q", do: "r", else: "q"
          binary_part(name, 0, 15) <> last
        end

      assert Colliding.in_one_row?(names)
      refute Colliding.in_one_row?(others)

      fastest = fn names ->
        program = compile!(Enum.map_join(names, "\n", &"#{&1} = 1") <> "\nhd(1)")

        1..3
        |> Enum.map(fn _ ->
          {micros, {:error, error, _run}} = :timer.tc(fn -> Ampule.run(program) end)
          {div(micros, 1_000), error.report.variables}
        end)
        |> Enum.min_by(&elem(&1, 0))
      end

      {ms, variables} = fastest.(names)
      {other_ms, other_variables} = fastest.(others)

      assert variables == for(name <- Enum.take(names, 20), do: {name, "1"})
      assert other_variables == for(name <- Enum.take(others, 20), do: {name, "1"})
      assert ms <= 3 * other_ms + 50
    end

    test "has no place when the interpreter gives none" do
      program = compile!("1 + 2")
      report = Report.build(program, :error, "something", nil, nil)

      assert report == %Report{kind: :error, message: "something"}
      assert Report.format(report) == "** (script error) something"
    end

    test "shows a hint after the message" do
      report = %Report{
        kind: :error,
        message: "there is no field :nmae",
        hint: "did you mean :name?"
      }

      assert Report.format(report) ==
               "** (script error) there is no field :nmae, did you mean :name?"
    end
  end

  describe "words/3" do
    test "an error that the interpreter does not know is its own mistake" do
      text = "the interpreter failed. That is a mistake in Ampule, not in the script"

      assert Report.words(:internal, [], %Limits{}) == text
      assert Report.words(:something_new, [1, 2], %Limits{}) == text
      assert Report.words(:not_numbers, [1], %Limits{}) == text
      assert Report.words(:wrong_arity, [1, "two"], %Limits{}) == text
    end
  end

  describe "excerpt/2" do
    test "gives one line of a text" do
      assert Report.excerpt("one\ntwo\nthree", 1) == "one"
      assert Report.excerpt("one\ntwo\nthree", 2) == "two"
      assert Report.excerpt("one\ntwo\nthree", 3) == "three"
      assert Report.excerpt("one\ntwo\n", 3) == ""
      assert Report.excerpt("one\ntwo\n", 4) == nil
      assert Report.excerpt("", 1) == ""
      assert Report.excerpt("one\r\ntwo\r\n", 1) == "one"
    end

    test "cuts the line off after 160 characters" do
      assert Report.excerpt(String.duplicate("é", 500), 1) == String.duplicate("é", 160)
    end

    test "looks at the start of a line alone, however long one character of it is" do
      line = "e" <> String.duplicate("\u{301}", 500_000)
      excerpt = Report.excerpt("one\n" <> line <> "\nthree", 2)
      assert byte_size(excerpt) <= 1_280
      assert String.valid?(excerpt)
      assert String.starts_with?(line, excerpt)
    end
  end
end
