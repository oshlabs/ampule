defmodule Ampule.ReportTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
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

    test "shows a tab of a line as a space, and a character of several bytes as it is" do
      source = "é = nil\n\t\"→\" <> é"
      text = Report.format(report(source), source: source)

      # A tab is one character of the line, and a terminal makes it as wide as
      # it likes. A space is one column, so the marker stands under the place.
      assert text =~ "    2 |  \"→\" <> é\n      |      ^\n"
    end

    test "shows a line without the characters that steer a terminal, and the marker under the place" do
      source = "x = nil\n\"\e[2J\a\x7F\u{9B}31m\" <> x"
      text = Report.format(report(source), source: source)
      [_head, _place, _bar, line, marker | _rest] = String.split(text, "\n")

      # One space for each of them: the place is as far to the right as it is
      # in the script.
      assert line == "    2 | \" [2J   31m\" <> x"
      assert String.at(line, String.length(marker) - 1) == "<"
      assert text |> String.split("\n") |> Enum.all?(&Report.plain?/1)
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

    # A statement that binds its name twice binds two variables: a new one for
    # the match on the right, and after it the one that the name had. The name
    # stands for that one from then on, and the new one keeps what it was
    # given. Version 0.1.0 showed the new one, which has the larger number.
    test "shows the value that a name has, also after a statement that has bound it twice" do
      for {source, variables} <- [
            {"a = 1\na = a = 2\na = 3\nhd(a)", [{"a", "3"}]},
            {"a = 1\na = (a = 10) + 1\nhd(a)", [{"a", "11"}]},
            {"a = 1\na = [a = 2, a]\nhd(hd(a))", [{"a", "[2, 1]"}]},
            {"a = 1\nb = (a = 10) + 1\na = 5\nhd(a)", [{"a", "5"}, {"b", "11"}]},
            {"a = 1\ncase 2 do\n  x ->\n    a = a = x\n    a = a + 1\n    hd(a)\nend",
             [{"x", "2"}, {"a", "3"}]},
            {"def f(x) do\n  x = x = x + 1\n  x = x * 10\n  hd(x)\nend\n\nf(1)", [{"x", "20"}]},
            {"f = fn x ->\n  x = x = x + 1\n  x = x * 10\n  hd(x)\nend\n\nf.(1)", [{"x", "20"}]}
          ] do
        assert {source, report(source).variables} == {source, variables}
      end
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

    test "holds what a script wrote without the characters that steer a terminal" do
      # A regular expression is shown as the script wrote it, and a script can
      # write one with any character in it.
      source = "x = ~r/a\e2J\a/\n1 + x"
      error = error!(source, dialect: %Dialect{features: Dialect.features()})

      assert [{"x", shown}] = error.report.variables
      assert String.starts_with?(shown, "~r/a")
      assert Report.plain?(shown)

      assert error.message =~ "arithmetic needs numbers, but this is 1 and ~r/a"
      assert Report.plain?(error.message)

      lines = error.report |> Report.format(source: source) |> String.split("\n")
      assert length(lines) == 6
      assert Enum.all?(lines, &Report.plain?/1)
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

  describe "host/2" do
    test "gives what the code of the host raised, without characters that steer a terminal" do
      host = %{message: "no\e[2J", stack: ["a.ex:1\n", "b.ex:2"]}
      plain = %{message: "no [2J", stack: ["a.ex:1 ", "b.ex:2"]}

      assert Report.host(:command_failed, ["f/1", host]) == plain
      assert Report.host(:bad_answer, ["f/1", "why", host]) == plain
      assert Report.host(:command_failed, ["f/1"]) == nil
      assert Report.host(:not_numbers, [1, nil]) == nil
    end
  end

  describe "control?/1" do
    test "is true for the characters that do something to a terminal or to a log, and for no other" do
      steering =
        Enum.concat([
          # The control characters: the tab, the ends of lines, the escape
          # character, and the forms of its sequences that are one character.
          0x00..0x1F,
          0x7F..0x9F,
          # The Arabic letter mark and the marks for left to right and for
          # right to left.
          [0x061C, 0x200E, 0x200F],
          # The separators of lines and of paragraphs, and the characters that
          # embed, override and isolate a direction.
          0x2028..0x202E,
          0x2066..0x2069
        ])

      assert length(steering) == 79
      assert Enum.filter(0..0x10FFFF, &Report.control?/1) == steering
    end
  end

  describe "plain/1" do
    test "puts one space in the place of every such character" do
      assert Report.plain("a\e[2Jb\tc\u{85}d\u{202E}e\u{2028}") == "a [2Jb c d e "
      assert Report.plain("two\r\nlines") == "two  lines"
      assert Report.plain("") == ""

      for char <- 0..0x2100, text = <<"a", char::utf8, "é">> do
        plain = Report.plain(text)

        assert {char, plain == "a é"} == {char, Report.control?(char) or char == ?\s}
        assert {char, plain == text} == {char, not Report.control?(char)}
        assert {char, Report.plain?(text)} == {char, not Report.control?(char)}
        assert {char, Report.plain?(plain)} == {char, true}
      end
    end

    test "leaves a text without such a character as it is" do
      text = "é→ 日本語 \u{200D}\u{1F600} a b"

      assert Report.plain?(text)
      assert Report.plain(text) == text
    end

    test "takes a binary that is not text" do
      refute Report.plain?(<<"a", 255>>)
      refute Report.plain?(<<0xC3>>)
      assert Report.plain(<<"a", 255, "\e", 0xC3>>) == "a\u{FFFD} \u{FFFD}"
    end
  end

  describe "excerpt/2" do
    test "gives one line of a text, with a space for a character that steers a terminal" do
      assert Report.excerpt("one\n\ttwo\e[2J\u{202E}\nthree", 2) == " two [2J "
      assert Report.excerpt("one\rtwo\r\n", 1) == "one two"
    end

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
