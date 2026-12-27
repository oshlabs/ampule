defmodule Ampule.CompileErrorsTest do
  @moduledoc false
  # What the compiler refuses, and what it says. A script that is refused never
  # runs, and the diagnostic names the place.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Report

  # {script, message, hint, {line, column}}
  @refused [
    # names
    {"calee = 1\ncallee + 1", "undefined variable callee", "did you mean calee?", {2, 1}},
    {"x = x", "undefined variable x", nil, {1, 5}},
    {"if x do\n  1\nend", "undefined variable x", nil, {1, 4}},
    {"case 1 do\n  x -> y\nend", "undefined variable y", nil, {2, 8}},
    {~S|"#{y}"|, "undefined variable y", nil, {1, 4}},
    {"__MODULE__", "undefined variable __MODULE__", nil, {1, 1}},
    {"def double(x), do: x\ndouble", "undefined variable double",
     "double/1 is a function, and is called as double(...)", {2, 1}},
    {"def answer, do: 1\nanswer", "undefined variable answer",
     "answer/0 is a function, and is called as answer()", {2, 1}},
    {"def ring(a, b), do: a + b\nrign(1, 2)", "undefined function rign/2", "did you mean ring/2?",
     {2, 1}},
    {"def ring(a, b), do: a + b\nring(1)", "undefined function ring/1", "did you mean ring/2?",
     {2, 1}},
    {"def ring(a, b), do: a + b\nrnig(1)", "undefined function rnig/1", "did you mean ring/2?",
     {2, 1}},
    {"def ring(a), do: a\ndef ring(a, b, c), do: a + b + c\nring(1, 2, 3, 4)",
     "undefined function ring/4", "did you mean ring/3?", {3, 1}},
    {"def ring(a), do: a\ndef ring(a, b, c), do: a + b + c\nring(1, 2)",
     "undefined function ring/2", "did you mean ring/1?", {3, 1}},
    {"x = fn -> 1 end\nx(1)", "undefined function x/1",
     "x is a variable here, and a function value is called with x.()", {2, 1}},
    {"zap()", "undefined function zap/0", nil, {1, 1}},
    {"self()", "undefined function self/0", nil, {1, 1}},
    {"div(1)", "undefined function div/1", "did you mean div/2?", {1, 1}},
    {"_ + 1", "_ stands for anything in a pattern, and has no value to read", nil, {1, 1}},
    # a function with a name of more than 8 bytes, which the compiler keeps by
    # more than its name
    {"def double_the_number(x), do: x\ndouble_the_number", "undefined variable double_the_number",
     "double_the_number/1 is a function, and is called as double_the_number(...)", {2, 1}},
    {"def ring_the_bell(a, b), do: a + b\nring_the_bel(1, 2)",
     "undefined function ring_the_bel/2", "did you mean ring_the_bell/2?", {2, 1}},
    {"def ring_the_bell(a), do: a\ndef ring_the_bell(a, b, c), do: a + b + c\nring_the_bell(1, 2)",
     "undefined function ring_the_bell/2", "did you mean ring_the_bell/1?", {3, 1}},
    {"def ring_the_bell(x), do: x\ndef g(), do: 1\ndef ring_the_bell(y), do: y",
     "the clauses of ring_the_bell/1 do not stand together",
     "a function with several clauses is written as one def after the other", {3, 1}},
    # the variables of a function
    {"x = 1\ndef f(), do: x\nf()", "undefined variable x", nil, {2, 14}},
    {"def f(n), do: m\nf(1)", "undefined variable m", nil, {1, 15}},
    {"case 3 do\n  x -> x\nend\nx", "undefined variable x", nil, {4, 1}},
    {"if true do\n  inner = 1\nend\ninner", "undefined variable inner", nil, {4, 1}},
    {"false and (y = 1)\ny", "undefined variable y", nil, {2, 1}},
    {"(x = 1) + x", "undefined variable x", nil, {1, 11}},
    # definitions
    {"if true do\n  def f(), do: 1\nend", "def can only stand at the top level of a script", nil,
     {2, 3}},
    {"f = fn -> def g(), do: 1 end", "def can only stand at the top level of a script", nil,
     {1, 11}},
    {"def f(x), do: x\ndef g(), do: 1\ndef f(y), do: y",
     "the clauses of f/1 do not stand together",
     "a function with several clauses is written as one def after the other", {3, 1}},
    {"def f(x), do: x\ndefp f(y), do: y", "f/1 is defined with def and with defp", nil, {2, 1}},
    {"def if(x), do: x", "a function cannot have the name if, which is a word of the language",
     nil, {1, 1}},
    {"def div(a, b), do: a",
     "a function cannot have the name div, which is a word of the language", nil, {1, 1}},
    {"def f()", "def needs a name and a do block", nil, {1, 1}},
    {"def 1, do: 2", "def needs the name of the function and its parameters", nil, {1, 1}},
    {"def f(x), do: x, else: 2", "def takes a do block and nothing else", nil, {1, 1}},
    # the shape of if and case
    {"if true", "if needs a condition and a do block", nil, {1, 1}},
    {"if true do 1 else 2 else 3 end", "if takes a do block and at most one else block", nil,
     {1, 1}},
    {"case 1 do\nend", "case needs clauses written as pattern -> result", nil, {1, 1}},
    {"case 1 do\n  2\nend", "case needs clauses written as pattern -> result", nil, {1, 1}},
    {"case 1 do\n  1, 2 -> 3\nend", "a clause of case has one pattern on the left of ->", nil,
     {2, 3}},
    {"1 + 1 = 2", "this cannot stand in a pattern", nil, {1, 3}},
    {"1 |> 2", "|> needs a call on its right, such as value |> double()", nil, {1, 3}},
    {"x = 1\nx |> x", "|> needs a call on its right, such as value |> double()", nil, {2, 3}},
    # patterns
    {"x = 1\n^x + 1", "^ pins a variable in a pattern, and cannot stand here", nil, {2, 1}},
    {"^y = 1", "undefined variable y", nil, {1, 1}},
    {"^1 = 1", "^ pins a variable, as in ^name", nil, {1, 1}},
    {"k = 1\n%{k => 1} = %{}",
     "a key in a pattern is a number, an atom or a text that is written out, " <>
       "or a pinned variable such as ^key", nil, {2, 3}},
    {"x = %{}\n%{x | a: 1} = x",
     "%{map | key => value} makes a map, and cannot stand in a pattern", nil, {2, 1}},
    {~S|x <> "a" = "ba"|, "in a pattern, the left side of <> is a text that is written out", nil,
     {1, 3}},
    {~S|"a" <> {x} = "ab"|, "in a pattern, the right side of <> is a variable or a text", nil,
     {1, 5}},
    {~S|"a" <> 1 = "ab"|, "in a pattern, the right side of <> is a variable or a text", nil,
     {1, 8}},
    {~S|case 1 do
  "a#{1}" -> 1
end|, ~S|a text in a pattern cannot have #{} in it|, nil, {2, 3}},
    # values
    {"x = %{}\nx.y()",
     "y() cannot be called on a value: " <>
       "a function is called by its name, and a function value with f.()", nil, {2, 3}},
    {"'abc'",
     "single quotes make a list of character numbers in Elixir, which a script does not have: " <>
       "a text is written in double quotes", nil, {1, 1}},
    {"x = ''",
     "single quotes make a list of character numbers in Elixir, which a script does not have: " <>
       "a text is written in double quotes", nil, {1, 5}},
    {"[1 | [2], 3]",
     "| stands before the rest of a list, as in [first | rest], " <>
       "or before the changes of a map, as in %{map | key => value}", nil, {1, 4}},
    {"{1, 2 | 3}",
     "| stands before the rest of a list, as in [first | rest], " <>
       "or before the changes of a map, as in %{map | key => value}", nil, {1, 7}},
    {"[a | b | c] = [1, 2]",
     "| stands before the rest of a list, as in [first | rest], " <>
       "or before the changes of a map, as in %{map | key => value}", nil, {1, 8}},
    # what is outside the sandbox
    {~S|File.read!("/etc/passwd")|, "module File is not available", nil, {1, 6}},
    {"System.halt()", "module System is not available", nil, {1, 8}},
    {"Foo.Bar.baz(1)", "module Foo.Bar is not available", nil, {1, 9}},
    {":erlang.halt()",
     ":erlang.halt would be a call into a module of the host system, " <>
       "and a script can only call what its dialect offers", nil, {1, 9}},
    {":os.cmd('ls')",
     ":os.cmd would be a call into a module of the host system, " <>
       "and a script can only call what its dialect offers", nil, {1, 5}},
    {~S|:"a#{1}"|, "an atom cannot be made from text in a script", nil, {1, 1}},
    # what the language leaves out
    {"spawn(fn -> 1 end)",
     "spawn is not part of the language: a script has one flow and no processes", nil, {1, 1}},
    {"send(1, 2)", "send is not part of the language: a script has no processes and no messages",
     nil, {1, 1}},
    {"receive do\n  x -> x\nend",
     "receive is not part of the language: a script has no messages, " <>
       "it waits by calling an effect of its dialect", nil, {1, 1}},
    {"try do\n  1\nrescue\n  _ -> 2\nend",
     "try is not part of the language: a script cannot catch an error", nil, {1, 1}},
    {"throw(1)", "throw is not part of the language: a script cannot catch an error", nil,
     {1, 1}},
    {"exit(1)", "exit is not part of the language: a script has no processes", nil, {1, 1}},
    {"defmacro f(), do: 1", "defmacro is not part of the language: a script has no macros", nil,
     {1, 1}},
    {"quote do\n  1\nend", "quote is not part of the language: a script has no macros", nil,
     {1, 1}},
    {"apply(1, 2)",
     "apply is not part of the language: call the function by its name, " <>
       "or call a function value with f.()", nil, {1, 1}},
    {"defmodule Foo do\nend",
     "defmodule is not part of the language: a script module is a file of its own", nil, {1, 1}},
    {"for x <- 1 do\n  x\nend",
     "for is not part of the language: a script repeats itself by calling a function", nil,
     {1, 1}},
    # the text is not a script
    {"1 +", "syntax error: the text ends where more is expected", nil, {1, 3}},
    {"x = 5\nx =\n", "syntax error: the text ends where more is expected", nil, {2, 4}},
    {"if true do\n  1\n", "missing terminator: end", nil, {1, 9}},
    {"(1 + 2", "missing terminator: )", nil, {1, 1}},
    {~S|"abc|, ~S|missing terminator: " (for string starting at line 1)|, nil, {1, 1}},
    {")", "unexpected token: )", nil, {1, 1}},
    {"end", "unexpected reserved word: end", nil, {1, 1}},
    {"1 2", ~S|syntax error before: "2"|, nil, {1, 3}},
    {~S|"a" "b"|, ~S|syntax error before: "b"|, nil, {1, 5}},
    {"1 ?a", "syntax error before: ?a", nil, {1, 3}},
    {"foo(1,)", "syntax error before: ')'", nil, {1, 7}},
    {"0x", ~S|invalid character "x" after number 0|, nil, {1, 1}}
  ]

  for {{source, message, hint, {line, column}}, index} <- Enum.with_index(@refused) do
    test "#{message} (#{index})" do
      assert %Diagnostic{} = diagnostic = diagnostic!(unquote(source))

      assert diagnostic.message == unquote(message)
      assert diagnostic.hint == unquote(hint)
      assert {diagnostic.line, diagnostic.column} == {unquote(line), unquote(column)}
      assert diagnostic.severity == :error
      assert diagnostic.file == nil

      assert diagnostic.excerpt ==
               unquote(source) |> String.split("\n") |> Enum.at(unquote(line) - 1)
    end
  end

  describe "what is not in the language yet" do
    # Each of these gets a meaning or a message of its own in a later milestone.
    # Until then the compiler refuses them with the place, and never lets one through.
    for source <- [
          "%Foo{a: 1}",
          "%{1}",
          "[1 | 2 | 3]",
          ~S|"a" =~ "a"|,
          "~r/a/",
          "~s(abc)",
          "~c(abc)",
          "<<1, 2>>",
          "<<>>",
          ~S|<<"abc">>|,
          "@x",
          "def f(x \\\\ 1), do: x",
          "first..last//step = 1..3",
          "import Foo"
        ] do
      test "#{inspect(source)} is refused" do
        diagnostic = diagnostic!(unquote(source))
        assert is_binary(diagnostic.message)
        assert diagnostic.line >= 1 and diagnostic.column >= 1
      end
    end
  end

  describe "the features of a dialect" do
    for {feature, source, word} <- [
          {:if, "if true do\n  1\nend", "if"},
          {:case, "case 1 do\n  1 -> 2\nend", "case"},
          {:fn, "fn x -> x end", "fn"},
          {:def, "def f(), do: 1", "def"},
          {:def, "defp f(), do: 1", "def"},
          {:pipe, "def f(x), do: x\n1 |> f()", "|>"}
        ] do
      test "#{source |> String.split() |> hd()} needs the feature #{inspect(feature)}" do
        all = Dialect.features()
        without = %Dialect{features: all -- [unquote(feature)]}

        assert %Ampule.Program{} = compile!(unquote(source), dialect: %Dialect{features: all})

        assert diagnostic!(unquote(source), dialect: without).message ==
                 unquote(word) <> " is switched off in this dialect"
      end
    end

    test "values, variables and operators need no feature" do
      bare = %Dialect{features: []}
      program = compile!(~S|x = 2| <> "\n" <> ~S|"#{x * 3 > 5 and not false}"|, dialect: bare)
      assert {:done, "true", _run} = Ampule.run(program)
    end
  end

  describe "the limits of compiling" do
    test "the size of the text" do
      source = "x = 1\n" <> String.duplicate("x = x + 1\n", 10) <> "x"

      assert {:done, 11, _run} =
               source |> compile!(limits: [source_bytes: byte_size(source)]) |> Ampule.run()

      diagnostic = diagnostic!(source, limits: [source_bytes: byte_size(source) - 1])
      assert diagnostic.message == "the script is larger than #{byte_size(source) - 1} bytes"
      assert {diagnostic.line, diagnostic.column, diagnostic.excerpt} == {nil, nil, nil}
    end

    test "a whole number in the text" do
      assert compile!("x = #{Integer.pow(2, 64) - 1}", limits: [integer_bits: 64])

      diagnostic = diagnostic!("x = #{Integer.pow(2, 64)}", limits: [integer_bits: 64])
      assert diagnostic.message == "this whole number has more than 64 bits"
      assert {diagnostic.line, diagnostic.column} == {1, 5}

      assert diagnostic!("x = #{Integer.pow(2, 1024)}").message ==
               "this whole number has more than 1024 bits"

      assert diagnostic!("case 1 do\n  #{Integer.pow(2, 1024)} -> 1\nend").message ==
               "this whole number has more than 1024 bits"
    end

    test "a text in the text" do
      assert compile!(~S|x = "12345678"|, limits: [value_bytes: 8])

      diagnostic = diagnostic!(~S|x = "123456789"|, limits: [value_bytes: 8])
      assert diagnostic.message == "this text is longer than 8 bytes, the limit for one value"

      assert diagnostic!(~S|"123456789 #{1}"|, limits: [value_bytes: 8]).message ==
               "this text is longer than 8 bytes, the limit for one value"
    end
  end

  describe "text that is not text" do
    test "is refused with the place of the first wrong byte" do
      diagnostic = diagnostic!("x = 1\ny = \"ab" <> <<0xFF>> <> "\"\n")

      assert diagnostic.message == "the script is not valid UTF-8 text"
      assert {diagnostic.line, diagnostic.column} == {2, 8}
      assert diagnostic.excerpt == "y = \"ab\u{FFFD}\""
      assert String.valid?(Diagnostic.format(diagnostic))
    end

    test "has its column counted as Elixir's parser counts, in code points" do
      # An e with an accent is one character and two code points.
      diagnostic = diagnostic!("y = \"e\u{301}" <> <<0xFF>> <> "\"\n")
      assert {diagnostic.line, diagnostic.column} == {1, 8}

      # A line that is one character of a megabyte is not gone through for it.
      long = "x = \"e" <> String.duplicate("\u{301}", 100_000) <> <<0xFF>>
      diagnostic = diagnostic!(long)
      assert {diagnostic.line, diagnostic.column} == {1, 100_007}
      assert byte_size(diagnostic.excerpt) <= 1_600
    end

    test "is refused on the first line too" do
      diagnostic = diagnostic!(<<0xC3>>)
      assert {diagnostic.line, diagnostic.column} == {1, 1}

      diagnostic = diagnostic!("é" <> <<0xC3, 0x28>>)
      assert {diagnostic.line, diagnostic.column} == {1, 2}
    end
  end

  describe "a name" do
    test "can have 255 characters and no more" do
      assert {:done, 1, _run} =
               (String.duplicate("a", 255) <> " = 1") |> compile!() |> Ampule.run()

      diagnostic = diagnostic!(String.duplicate("a", 256) <> " = 1")
      assert diagnostic.message == "a name is longer than 255 characters"
      assert {diagnostic.line, diagnostic.column} == {1, 1}

      assert diagnostic!("x = 1\n" <> String.duplicate("é", 100_000) <> "(x)").message ==
               "a name is longer than 255 characters"
    end
  end

  describe "a name in a message" do
    test "is cut off when it is long" do
      long = String.duplicate("abcdefghij", 20)
      diagnostic = diagnostic!(long <> " + 1")

      assert diagnostic.message ==
               "undefined variable " <> String.duplicate("abcdefghij", 6) <> "abcd..."

      assert String.length(diagnostic.excerpt) == 160
      assert byte_size(Diagnostic.format(diagnostic)) < 500

      assert byte_size(diagnostic!(long <> "(1)").message) < 100

      assert byte_size(
               diagnostic!("def #{long}(a), do: a\ndef g(), do: 1\ndef #{long}(a), do: a").message
             ) < 120

      assert byte_size(diagnostic!("A#{long}.b()").message) < 100
      assert byte_size(diagnostic!(":#{long}.#{long}()").message) < 300
      assert byte_size(diagnostic!("x = 1\nx.#{long}()").message) < 200
      assert byte_size(diagnostic!("^#{long} = 1").message) < 100
      assert byte_size(diagnostic!("#{long} = 1\n#{long}(2)").hint) < 250
      assert byte_size(diagnostic!("def #{long}(a), do: a\n#{long}").hint) < 250
    end
  end

  describe "a character that does something to a terminal or to a log" do
    # A diagnostic shows the line of the script, and a script is written by
    # somebody who may want the terminal of the host cleared, a line of his own
    # in its log, or a line that reads otherwise than it is written.
    test "is a space in the excerpt and in the text of a diagnostic" do
      steering =
        Enum.concat([
          0x00..0x1F,
          0x7F..0x9F,
          [0x061C, 0x200E, 0x200F],
          0x2028..0x202E,
          0x2066..0x2069
        ])

      # In a comment, where the parser takes most of them. It refuses the
      # others, on the same line. The end of a line ends the excerpt.
      for char <- steering, char != ?\n do
        diagnostic = diagnostic!("nope # a" <> <<char::utf8>> <> "b")

        assert {char, diagnostic.line, diagnostic.excerpt} == {char, 1, "nope # a b"}
        assert {char, Report.plain?(diagnostic.message)} == {char, true}

        lines = diagnostic |> Diagnostic.format() |> String.split("\n")
        assert {char, length(lines), Enum.all?(lines, &Report.plain?/1)} == {char, 5, true}
      end
    end

    test "is a space in a message of the parser that shows it" do
      diagnostic = diagnostic!("x = \u{202E} 1")

      assert diagnostic.message == ~S|unexpected token: " " (column 5, code point U+202E)|
      assert diagnostic.excerpt == "x =   1"

      for char <- [0x01, 0x9B, 0x200F, 0x2066] do
        diagnostic = diagnostic!("x = " <> <<char::utf8>> <> " 1")

        assert {char, diagnostic.message =~ "unexpected token: "} == {char, true}
        assert {char, Report.plain?(diagnostic.message)} == {char, true}
      end
    end

    test "leaves the marker under the place" do
      diagnostic = diagnostic!("\"\e[2J\a\" <> nope")

      assert diagnostic.excerpt == "\" [2J \" <> nope"
      assert String.at(diagnostic.excerpt, diagnostic.column - 1) == "n"

      [_head, _place, _bar, line, marker] =
        diagnostic |> Diagnostic.format() |> String.split("\n")

      assert String.at(line, String.length(marker) - 1) == "n"

      # A tab is one character of the line. As a space it is one column too.
      diagnostic = diagnostic!("\t\tnope")
      assert {diagnostic.column, diagnostic.excerpt} == {3, "  nope"}
    end
  end
end
