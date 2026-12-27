defmodule Ampule.PatternTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Pattern
  alias Ampule.Pattern.Compiled
  alias Ampule.Pattern.Matcher
  alias Ampule.Test.Patterns

  doctest Ampule.Test.Patterns

  defp pattern(source, modifiers \\ "") do
    assert {:ok, %Compiled{} = pattern} = Pattern.compile(source, modifiers)
    pattern
  end

  defp problem(source, modifiers \\ "") do
    assert {:error, {place, message, hint}} = Pattern.compile(source, modifiers)
    assert is_nil(place) or place in 0..byte_size(source)
    assert is_nil(hint) or is_binary(hint)
    {place, message}
  end

  # What a pattern matched first, as texts, or nil.
  defp found(source, modifiers \\ "", text) do
    case Pattern.run(pattern(source, modifiers), text) do
      {:ok, nil} ->
        nil

      {:ok, places} ->
        for {start, length} <- Patterns.pairs(places), do: piece(text, start, length)
    end
  end

  defp piece(_text, -1, 0), do: nil
  defp piece(text, start, length), do: binary_part(text, start, length)

  # What the matcher finds, in the form in which the engine of the BEAM says it.
  defp ours_run(pattern, text) do
    case Pattern.run(pattern, text) do
      {:ok, nil} -> :nomatch
      {:ok, places} -> {:match, Patterns.pairs(places)}
      :invalid -> :invalid
    end
  end

  defp ours_scan(pattern, text) do
    case Pattern.scan(pattern, text) do
      {:ok, []} -> :nomatch
      {:ok, matches} -> {:match, Enum.map(matches, &Patterns.pairs/1)}
      :invalid -> :invalid
    end
  end

  # Patterns that this file wrote, with texts that show what they do. Each is
  # looked for by the matcher and by the engine of the BEAM.
  @trials [
    # the first way that matches counts, not the longest
    {"a|ab", "", "ab"},
    {"ab|a", "", "ab"},
    {"(a|ab)(c|bcd)", "", "abcd"},
    {"(a+)(a*)", "", "aaa"},
    {"(a+?)(a*)", "", "aaa"},
    {"(a*?)(a*?)$", "", "aaa"},
    {"a*", "", "baab"},
    {"a*?", "", "aab"},
    {"a+?b", "", "aaab aab"},
    {"a??b", "", "ab b"},
    {"(a|b)*c", "", "abbac abc"},
    {"x*", "", ""},
    {"", "", "abc"},
    {"", "", ""},
    # counts
    {"a{2}", "", "aaaaa"},
    {"a{2,3}", "", "aaaaaaa"},
    {"a{2,3}?", "", "aaaaaaa"},
    {"a{2,}", "", "a aa aaaa"},
    {"a{0}b", "", "aab"},
    {"(?:ab){2}c", "", "ababc abc"},
    {"(a|b){3}", "", "abab"},
    {"(?:a?){3}", "", "aa"},
    {"(a){0,2}", "", "aaa"},
    # groups: the last thing that a group took counts, and one that took no part has no place
    {"(a)|(b)", "", "b"},
    {"(a)|(b)|(c)", "", "xbx"},
    {"(?:(a)|b)+", "", "ab"},
    {"(a)*b", "", "aab b"},
    {"(?<first>\\w)(?<rest>\\w*)", "", "word"},
    {"(?P<n>a)(?:b)(c)", "", "abc"},
    {"((a)(b))?c", "", "c abc"},
    {"(a(b(c)?)?)+", "", "abcaba"},
    # places
    {"^a", "", "ba\na"},
    {"^a", "m", "ba\na"},
    {"a$", "", "a\nba\n"},
    {"a$", "m", "a\nba\n"},
    {"\\Aa", "m", "b\na"},
    {"a\\z", "", "a\n"},
    {"a\\Z", "", "a\n"},
    {"a\\Z", "", "a\n\n"},
    {"^", "m", "a\nb\n"},
    {"$", "m", "a\nb\n"},
    {"^$", "m", "a\n\nb"},
    {"\\b", "", "ab cd"},
    {"\\B", "", "ab cd"},
    {"\\bcd\\b", "", "abcd cd cde"},
    {"\\ba", "", "é a"},
    # the end of a line with the modifier s, which Elixir gives with another rule for the ends of lines
    {".", "", "\n\r"},
    {".", "s", "\n\r"},
    {".+", "", "ab\ncd"},
    {".+", "s", "ab\ncd"},
    {"a$", "s", "a\r\n"},
    {"a$", "ms", "a\rb"},
    {"^b", "ms", "a\rb"},
    {"^b", "ms", "a\r\nb"},
    {"a\\Z", "s", "a\r"},
    {"a\\Z", "s", "a\r\n"},
    {"$", "ms", "a\r\nb"},
    {"", "s", "a\r\nb"},
    {"x*", "s", "\r\n\r\n"},
    {"\\n", "s", "\r\n"},
    # A pattern with s that names no end of a line is not tried from between
    # a carriage return and a line feed, and neither is one that starts at
    # the start of a line.
    {"(a|.a)", "s", "\r\na"},
    {".x", "s", "\r\nx"},
    {".x", "s", "a\r\nx\r\nx"},
    {"\\Bx|.", "s", "\r\n"},
    {"^.b", "ms", "a\r\nb"},
    {"(?:^|a).b", "ms", "\r\nb"},
    {".[\\n]?x", "s", "\r\nx"},
    {".\\rx", "s", "\r\n\rx"},
    # Without u a byte of a character beyond ASCII is no part of a word.
    {"a\\b", "", "aé"},
    {"\\B.", "", "é"},
    {"\\bé", "", "aé é"},
    # sets
    {"[abc]+", "", "xabcabx"},
    {"[^abc]+", "", "abxyzab"},
    {"[a-c0-2]+", "", "x1b2c3"},
    {"[]a]+", "", "a]a"},
    {"[^]a]+", "", "]xy"},
    {"[a-]+", "", "a-b"},
    {"[\\]\\-\\\\]+", "", "a]-\\b"},
    {"[\\d\\s]+", "", "a1 2b"},
    {"[\\D]+", "", "12ab34"},
    {"[\\w-]+", "", "a_b-c d"},
    {"[\\b]", "", "a\bb"},
    {"[.*+?]+", "", "a.*+?b"},
    {"[\\x41-\\x43]+", "", "xABCD"},
    # escapes
    {"\\d+", "", "ab123cd"},
    {"\\D+", "", "12ab34"},
    {"\\w+", "", "ab_1 cd"},
    {"\\W+", "", "ab, cd"},
    {"\\s+", "", "a \t\n\v\f\rb"},
    {"\\S+", "", "  ab  "},
    {"\\.\\*\\+\\?\\(\\)\\[\\]\\{\\}\\|\\^\\$\\\\", "", ".*+?()[]{}|^$\\"},
    {"\\x41\\x{42}", "", "AB"},
    {"\\t\\n\\r\\f\\e\\a", "", "\t\n\r\f\e\a"},
    {"a\\/b", "", "a/b"},
    {"\\-\\ \\#\\,", "", "- #,"},
    # the modifier i
    {"abc", "i", "xABcx"},
    {"[a-c]+", "i", "xABcx"},
    {"[^a-c]+", "i", "ABxyC"},
    {"é", "i", "É"},
    {"é", "iu", "É"},
    {"[à-þ]+", "iu", "ÉÀé"},
    {"k+", "iu", "kK" <> <<0x212A::utf8>>},
    {"[k-s]+", "iu", <<0x212A::utf8, 0x017F::utf8>>},
    {"[^k]+", "iu", <<?a, 0x212A::utf8, ?k>>},
    {"s", "iu", <<0x017F::utf8>>},
    {"ß", "iu", "SS ß ẞ"},
    # the modifier u
    {".", "", "é"},
    {".", "u", "é"},
    {"é+", "u", "ééé"},
    {"[é語]+", "u", "a語é語b"},
    {"[^a]+", "u", "a語éa"},
    {"\\w+", "u", "é語 a"},
    {"\\d+", "u", "1٣2"},
    {"\\s+", "u", "a" <> <<0xA0::utf8, 0x2003::utf8>> <> "b"},
    {"\\W+", "u", "é, 語"},
    {"\\bé", "u", "aé é"},
    {"\\x{20AC}", "u", "1 € 2"},
    {"a.c", "u", "a語c"},
    # the modifier x
    {"a b c", "x", "abc a b c"},
    {"a # the first\n b", "x", "ab"},
    {"a\\ b", "x", "a b"},
    {"[ ]b", "x", "a b"},
    {"a\\#b", "x", "a#b"},
    {"a{2} b {2}", "x", "aabb"}
  ]

  describe "what a pattern finds" do
    test "is what the engine of the BEAM finds first" do
      for {source, modifiers, text} <- @trials do
        ours = ours_run(pattern(source, modifiers), text)

        assert ours == Patterns.engine_run(source, modifiers, text),
               inspect({source, modifiers, text})
      end
    end

    test "is what the engine of the BEAM finds when it is asked for all the matches" do
      for {source, modifiers, text} <- @trials do
        ours = ours_scan(pattern(source, modifiers), text)

        assert ours == Patterns.engine_scan(source, modifiers, text),
               inspect({source, modifiers, text})
      end
    end

    test "the first way that matches, with what its groups took" do
      assert found("a|ab", "ab") == ["a"]
      assert found("(a+?)(a*)", "aaa") == ["aaa", "a", "aa"]
      assert found("(a)|(b)", "b") == ["b", nil, "b"]
      assert found("(?:(a)|b)+", "ab") == ["ab", "a"]
      assert found("^\\+31(\\d{2})(\\d+)$", "+31201234567") == ["+31201234567", "20", "1234567"]
      assert found("x", "abc") == nil
    end

    test "a pattern without the modifier u works on bytes, and one with it on characters" do
      assert found(".", "é") == [<<0xC3>>]
      assert found(".", "u", "é") == ["é"]
      assert found("\\xff", <<1, 255>>) == [<<255>>]
      assert found("[^a]", <<255>>) == [<<255>>]
      assert Pattern.run(pattern(".", "u"), <<255>>) == :invalid
      # The matcher notices such a text where it comes to it. The functions of
      # the library look at the whole text before they start.
      assert Pattern.run(pattern("a", "u"), <<?a, ?b, ?c, 255>>) == {:ok, {0, 1}}
      assert Pattern.run(pattern("c", "u"), <<?a, ?b, ?c, 255>>) == :invalid
      assert Pattern.scan(pattern("a", "u"), <<?a, 0xC3>>) == :invalid
    end

    test "the names of the groups come with their numbers" do
      assert pattern("(?<year>\\d+)-(\\d+)-(?<day>\\d+)").names == [{"year", 1}, {"day", 3}]
      assert pattern("(?<year>\\d+)-(\\d+)-(?<day>\\d+)").groups == 3
      assert pattern("(?:a)(?P<b>b)").names == [{"b", 1}]
      assert pattern("a").names == []
    end

    test "a pattern that can only match at the start of the text gives up at once" do
      text = String.duplicate("b", 100_000)

      for {source, modifiers} <- [{"^a", ""}, {"\\Aa+", "m"}, {"^(a|b)c", ""}, {"(?:^a|^c)x", ""}] do
        pattern = pattern(source, modifiers)
        assert pattern.anchored, source
        assert {:nomatch, work} = Pattern.first(pattern, "x" <> text, nil, 1_000_000)
        assert work < 20, source
      end

      for {source, modifiers} <- [{"^a", "m"}, {"a|^b", ""}, {"a*^b", ""}, {"b$", ""}] do
        refute pattern(source, modifiers).anchored, source
      end
    end

    test "the work grows with the text and not faster" do
      # The patterns that make an engine which goes back take forever.
      for source <- ["^(a+)+$", "(a|aa)+$", "(a?){20}a{20}b", "(a|b|ab)*c", "(.*)(.*)(.*)(.*)x"] do
        pattern = pattern(source)
        text = String.duplicate("a", 2_000)
        assert {:nomatch, work} = Pattern.first(pattern, text <> "!", nil, 100_000_000)
        assert {:nomatch, double} = Pattern.first(pattern, text <> text <> "!", nil, 100_000_000)
        assert double < work * 2.2, source
        assert work < 2_000 * 8 * tuple_size(pattern.code), source
      end
    end
  end

  describe "a group with the count 0" do
    # The engine of the BEAM of Erlang/OTP 29.2 finds nothing for the first of
    # these: it looks only at the start of the text. A long run of the fuzz
    # tests found it.
    test "takes no part, whatever stands in it" do
      assert found("(?:a|^a){0}k", "ak") == ["k"]
      assert found("(?:a|^a){0}k", "c\tb xk1aa") == ["k"]
      assert found("(a|^a){0}k", "ak") == ["k"]
      assert found("(?:a|\\Aa){0}k", "ak") == ["k"]
      assert found("(?:^a|a){0}k", "ak") == ["k"]
      assert found("(?:a|^a){0}((?<n16>k))", "s", "c\tb xk1aa") == ["k", "k", "k"]
      assert found("^b|(?:a|^a){0}k", "ak") == ["k"]
      assert found("(?:a$|^a){0,0}k", "ak") == ["k"]
      assert found("(?:a|^a){0}", "ak") == [""]
      assert found("(?:a|^a){0}k", "a") == nil
    end
  end

  describe "what a pattern cannot have" do
    test "asking for what a group matched" do
      for {source, place} <- [{"(a)\\1", 3}, {"\\g1", 0}, {"\\k<n>", 0}, {"\\8", 0}] do
        assert {^place, message} = problem(source)
        assert message =~ "asking for what a group matched", source
      end
    end

    test "looking ahead or behind" do
      assert problem("a(?=b)") == {1, "looking ahead is not supported"}
      assert problem("(?!a)") == {0, "looking ahead is not supported"}
      assert problem("(?<=a)b") == {0, "looking behind is not supported"}
      assert problem("(?<!a)b") == {0, "looking behind is not supported"}
    end

    test "what the engine of the BEAM has beyond that" do
      assert problem("a\\Cb") == {1, "\\C is not supported"}
      assert {2, "a count that keeps what it has taken" <> _} = problem("a++")
      assert {2, "a count that keeps what it has taken" <> _} = problem("a*+")
      assert problem("(?i)a") == {0, "this kind of group is not supported"}
      assert problem("(?>a)") == {0, "this kind of group is not supported"}
      assert problem("(?#note)") == {0, "this kind of group is not supported"}
      assert problem("(*UTF)a") == {0, "this kind of group is not supported"}
      assert problem("[[:alpha:]]") == {1, "a named set such as [:alpha:] is not supported"}

      # One that stands by itself is refused by the engine, and was taken for
      # a set of its characters before version 0.1.0.
      for source <- ["[:alpha:]", "[.a.]", "[=a=]", "x[.\\].]"] do
        assert {place, "a named set such as [:alpha:] is not supported"} = problem(source)
        assert place == byte_size(source) - byte_size(String.trim_leading(source, "x"))
        assert {:error, _reason} = Regex.compile(source)
      end

      # What does not go on to :] is a set.
      for {source, text} <- [{"[:a]", ":"}, {"[.a]", "a"}, {"[.]x.]", ".x.]"}, {"[a.b.]", "."}] do
        assert found(source, text) == Regex.run(Regex.compile!(source), text)
      end

      for letter <- ~w(y p P K R h G N X Q E c 0 z9) -- ["z9"] do
        assert problem("a\\" <> letter) ==
                 {1, "\\#{letter} is not supported in a pattern of a script"}
      end
    end

    test "a count without an end around something that can match nothing" do
      for source <- ["(a*)*", "(a|)+", "(a*){2,}", "(?:a?b?)*", "(?:\\ba?)+x", "(a*)+?"] do
        assert {_place, message} = problem(source)
        assert message =~ "a count around something that can match nothing", source
      end

      # With an end, or around something that takes a character, it is a pattern.
      for source <- ["(?:a?){3}", "(a*){0,5}", "(a+)*", "(a|b)+", "(?:a*b)*"] do
        assert %Compiled{} = pattern(source)
      end
    end

    test "counts and sets that are not written as they should be" do
      assert problem("a{1001}") == {2, "a count is 1000 at the most"}
      assert problem("a{5,2}") == {1, "the numbers of the count {5,2} are out of order"}
      assert problem("*a") == {0, "there is nothing in front of * for it to count"}
      assert problem("a|+") == {2, "there is nothing in front of + for it to count"}
      assert problem("^*") == {1, "a place such as ^, $ or \\b cannot have a count"}
      assert problem("(?:\\b)+x") == {6, "a place such as ^, $ or \\b cannot have a count"}
      assert problem("a{,3}") == {1, "a count is written as {3}, {3,} or {3,5}"}
      assert problem("a**") == {2, "a count cannot have a count"}
      assert problem("a{2}{3}") == {4, "a count cannot have a count"}
      assert problem("(a") == {0, "this ( has no )"}
      assert problem("a)") == {1, "there is a ) without its ("}
      assert problem("[a") == {0, "this [ has no ]"}
      assert problem("[z-a]") == {1, "the two ends of a range are out of order, as in [z-a]"}
      assert problem("[\\d-z]") == {3, "a range cannot start at \\d"}
      assert problem("[a-\\d]") == {3, "a range cannot end at \\d"}
      assert problem("a\\") == {1, "there is nothing behind this \\"}
      assert problem("\\xZZ") == {0, "a character by its number is written as \\x41 or \\x{20AC}"}
      assert problem("\\x{110000}", "u") == {0, "there is no character with this number"}
      assert problem("\\x{D800}", "u") == {0, "there is no character with this number"}
      assert {0, "a pattern without the modifier u works on bytes" <> _} = problem("\\x{100}")
      assert problem("(?<n>a)(?<n>b)") == {7, "two groups have the name n"}
      assert {0, "the name of a group is made of letters" <> _} = problem("(?<1a>b)")
    end

    # With x the engine takes the byte 0x85 for a blank, also where it is the
    # second byte of a letter: ~r/Å/x then matches the first byte of Å alone.
    test "a letter with the byte 0x85 in a pattern with x and without u" do
      for source <- ["Å", "aх", "\\Å"] do
        assert {place, message} = problem(source, "x")

        assert message ==
                 "with the modifier x and without u, a part of this character counts as a blank"

        assert :binary.at(source, place) == 0x85
      end

      assert found("Å", "xu", "Å") == ["Å"]
      assert found("Å", "", "Å") == ["Å"]
      assert found("[Å]", "x", "Å") == [<<0xC3>>]
      assert found("a é", "x", "aé") == ["aé"]
    end

    test "modifiers that Elixir has and a script does not, or one of them twice" do
      for letter <- ~w(f U q r g) do
        assert problem("a", letter) == {nil, "the modifier #{letter} is not supported"}
      end

      assert problem("a", "ii") == {nil, "the modifier i is written twice"}
      assert problem("a", "mxm") == {nil, "the modifier m is written twice"}
      assert %Compiled{modifiers: "xmsiu"} = pattern("a", "xmsiu")
    end
  end

  describe "a set that starts with ]" do
    # []-a] was read as ], - and a before version 0.1.0.
    test "can start a range with it" do
      for {source, texts} <- [
            {"[]-a]", ["]", "^", "_", "a", "-", "b", "\\"]},
            {"[^]-a]", ["]", "_", "a", "-", "b"]},
            {"[]-]", ["]", "-", "a"]},
            {"[]a-c]", ["]", "b", "-"]},
            {"[]]", ["]", "a"]}
          ],
          text <- texts do
        assert {source, text, found(source, text)} ==
                 {source, text, Regex.run(Regex.compile!(source), text)}
      end

      assert problem("[]-0]") == {1, "the two ends of a range are out of order, as in [z-a]"}
      assert {:error, _reason} = Regex.compile("[]-0]")
    end
  end

  describe "the limits of a pattern" do
    test "its text" do
      assert Pattern.source_bytes() == 256
      assert %Compiled{} = pattern(String.duplicate("a", 256))

      assert problem(String.duplicate("a", 257)) ==
               {nil, "a pattern is 256 bytes long at the most, and this one has 257"}
    end

    test "what it compiles to, which is known before anything is made" do
      assert Pattern.instructions() == 5_000
      assert tuple_size(pattern("(?:a{1000}){4}b").code) in 4_000..5_000

      assert problem("(?:a{1000}){5}b") ==
               {nil, "this pattern needs 5,004 instructions, and the limit is 5,000"}

      # A million instructions are counted, and not made.
      {micros, result} = :timer.tc(fn -> problem("((a{1000}){1000}){1000}") end)
      assert {nil, "this pattern needs 1,002,002,003 instructions" <> _} = result
      assert micros < 50_000
    end

    test "its groups together with its instructions" do
      source = String.duplicate("(a)", 60) <> "a{1000}"

      assert problem(source) ==
               {nil,
                "this pattern has 60 groups and needs 1,183 instructions, which is too much together"}

      assert %Compiled{groups: 60} = pattern(String.duplicate("(a)", 60) <> "a{100}")
    end

    test "all the patterns of a program together" do
      assert Pattern.program_instructions() == 20_000
    end
  end

  describe "a copy of a pattern" do
    # What a copy weighs at the most, in words: five for an instruction, eight
    # for a byte of the text, which covers the sets and the names of the
    # groups, and the struct itself.
    defp light?(compiled) do
      :erts_debug.flat_size(compiled) <=
        5 * tuple_size(compiled.code) + 8 * byte_size(compiled.source) + 64
    end

    # The attack on version 0.1.0: a count made an instruction for every time
    # that it repeated a set, and each of them held the set. In memory they
    # were one term, and in a copy 5,000 of them: a pattern of 140 bytes weighed
    # 11.8 MB when it was sent to another process, and one of 255 bytes 19.5 MB.
    test "weighs what its instructions and its sets weigh, each set once" do
      letters = fn count -> Enum.map_join(1..count, &<<0x100 + &1::utf8>>) end

      heavy = [
        {"(?:[a-z]{1000}){4}", ""},
        {"(?:[" <> letters.(60) <> "]{999}){5}", "u"},
        {"(?:[" <> letters.(120) <> "]{999}){5}", "u"},
        {"(?:(?:[" <> letters.(110) <> "]?){624}){4}", "iu"},
        {"(?:(?:()?){550}a?){3}", "u"},
        {String.duplicate("\\d", 128), "u"},
        {String.duplicate("[é]", 64), "iu"},
        {String.duplicate("a", 256), "i"},
        {String.duplicate("é", 128), "iu"},
        {Enum.map_join(1..30, &"(?<a#{&1}>)"), ""},
        {"", ""}
      ]

      for {source, modifiers} <- heavy do
        compiled = pattern(source, modifiers)
        assert light?(compiled), source
      end

      most = pattern("(?:[" <> letters.(120) <> "]{999}){5}", "u")
      assert tuple_size(most.code) > 4_990
      assert tuple_size(most.sets) == 1
      assert :erts_debug.flat_size(most) * 8 < 200_000
    end

    test "weighs that whatever the pattern is" do
      check all(source <- Patterns.source(), modifiers <- Patterns.modifiers()) do
        case Pattern.compile(source, modifiers) do
          {:ok, compiled} -> assert light?(compiled), source
          {:error, _problem} -> :ok
        end
      end
    end
  end

  describe "a pattern as a script writes it" do
    test "has its delimiters, its modifiers, and a backslash in front of every /" do
      assert Pattern.written(pattern("a+b", "i")) == "~r/a+b/i"
      assert Pattern.written(pattern("a/b")) == "~r/a\\/b/"
      assert Pattern.written(pattern("a\\/b")) == "~r/a\\/b/"
      assert Pattern.written(pattern("a\\\\/b")) == "~r/a\\\\\\/b/"
      assert Pattern.written(pattern("a\nb\r\tc", "x")) == "~r/a\\nb\\r\\tc/x"
      assert Pattern.written(pattern("é", "u")) == "~r/é/u"
    end

    # All but a pattern with the modifier x that has a comment in it: the end
    # of a line is shown as \n, which does not end a comment.
    test "is a pattern that Elixir reads as one that finds the same" do
      for {source, modifiers, text} <- @trials, not String.contains?(source, " # ") do
        written = Pattern.written(pattern(source, modifiers))
        {%Regex{} = regex, []} = Code.eval_string(written)

        elixir =
          case Regex.run(regex, text, return: :index) do
            nil -> :nomatch
            found -> {:match, found}
          end

        assert elixir == Patterns.engine_run(source, modifiers, text), written
      end
    end
  end

  describe "a search in pieces" do
    @pieces [
      {"(a|b)*c", "", "abbabababbac"},
      {"\\w+ (\\w+)", "u", "één twee drie"},
      {"(a+)+$", "", "aaaaaaaaaaaaaaaaaaaaaaaab"},
      {"x*", "", "aaxxa"},
      {"\\bé|\\B語", "iu", "a語 É語"},
      {"^b|a$", "ms", "a\r\nb\ra"},
      {"(?:a?){8}a{8}", "", "aaaaaaaaaaaa"},
      {"", "", "abc"}
    ]

    # The first match in calls that each do one piece of work.
    defp first_in_pieces(pattern, text, budget, state \\ nil, calls \\ 0, total \\ 0) do
      case Pattern.first(pattern, text, state, budget) do
        {:more, state, work} ->
          first_in_pieces(pattern, text, budget, state, calls + 1, total + work)

        {:match, places, work} ->
          {{:ok, places}, calls, total + work}

        {:nomatch, work} ->
          {{:ok, nil}, calls, total + work}
      end
    end

    defp all_in_pieces(pattern, text, budget, progress \\ nil, calls \\ 0) do
      case Pattern.all(pattern, text, progress, budget, 1_000) do
        {:more, progress, _work} -> all_in_pieces(pattern, text, budget, progress, calls + 1)
        {:done, matches, _work} -> {{:ok, matches}, calls}
      end
    end

    test "finds what a search in one piece finds" do
      for {source, modifiers, text} <- @pieces, budget <- [1, 2, 7, 50] do
        pattern = pattern(source, modifiers)
        assert {found, _calls, _work} = first_in_pieces(pattern, text, budget)
        assert found == Pattern.run(pattern, text), inspect({source, budget})
        assert {all, _calls} = all_in_pieces(pattern, text, budget)
        assert all == Pattern.scan(pattern, text), inspect({source, budget})
      end
    end

    test "gets on with every call, and does no more work in a call than a character costs" do
      pattern = pattern("(a|b)*c")
      text = String.duplicate("ab", 200)
      assert {{:ok, nil}, calls, work} = first_in_pieces(pattern, text, 1)
      assert calls in 100..500
      assert {:nomatch, at_once} = Pattern.first(pattern, text, nil, 1_000_000)
      # Going on from a state costs a look at the state.
      assert work in at_once..(at_once + calls * (tuple_size(pattern.code) + 1))

      assert {:more, _state, one} = Pattern.first(pattern, text, nil, 1)
      assert one <= 4 * tuple_size(pattern.code)
    end

    test "what a search stands at is made of numbers, tuples and lists" do
      pattern = pattern("(a|b)*(c)")
      assert {:more, state, _work} = Pattern.first(pattern, String.duplicate("ab", 50), nil, 30)
      assert {place, nil, threads} = state
      assert is_integer(place) and place > 0
      assert [{pc, places} | _rest] = threads
      assert is_integer(pc)
      assert tuple_size(places) == 6
      assert Enum.all?(Tuple.to_list(places), &is_integer/1)

      assert {:more, progress, _work} = Pattern.all(pattern, "abcabcabcabc", nil, 30, 100)
      assert {from, retry?, found, count, _state} = progress
      assert is_integer(from) and is_boolean(retry?) and is_list(found) and count == length(found)
    end

    test "a search for all the matches gives up over a number of them" do
      pattern = pattern("a")
      text = String.duplicate("a", 50)
      assert {:done, matches, _work} = Pattern.all(pattern, text, nil, 1_000_000, 50)
      assert length(matches) == 50
      assert {:over, _work} = Pattern.all(pattern, text, nil, 1_000_000, 49)
    end
  end

  describe "a state that comes back from outside" do
    setup do
      pattern = pattern("(a|b)*(c)")
      text = String.duplicate("ab", 50) <> "c"
      {:more, state, _work} = Pattern.first(pattern, text, nil, 30)
      %{pattern: pattern, text: text, state: state}
    end

    test "is taken when it is one of the matcher", %{pattern: pattern, text: text, state: state} do
      assert {:more, _state, _work} = Pattern.first(pattern, text, state, 30)

      assert {:match, {0, 101, 99, 100, 100, 101}, _work} =
               Pattern.first(pattern, text, state, 1_000_000)
    end

    test "is refused when it is not", %{pattern: pattern, text: text, state: state} do
      {place, best, [{pc, places} | rest] = threads} = state
      count = tuple_size(pattern.code)

      forged = [
        :state,
        {place},
        {-1, best, threads},
        {byte_size(text) + 1, best, threads},
        {1.5, best, threads},
        {place, :best, threads},
        {place, {0, 1}, threads},
        {place, best, :threads},
        {place, best, [{pc, places} | :rest]},
        {place, best, [{count, places} | rest]},
        {place, best, [{-1, places} | rest]},
        {place, best, [{pc, {0, 0}} | rest]},
        {place, best, [{pc, :places} | rest]},
        {place, best, [:thread | rest]},
        {place, best, List.duplicate({pc, places}, count + 1)}
      ]

      for state <- forged do
        assert {:invalid, work} = Pattern.first(pattern, text, state, 1_000)
        assert work <= count + 2
      end
    end

    test "cannot make a match of places that are not in the text", %{pattern: pattern, text: text} do
      at_end = tuple_size(pattern.code) - 1
      assert elem(pattern.code, at_end) == :match

      for places <- [
            {0, 500, 0, 1, 1, 2},
            {5, 2, 0, 1, 1, 2},
            {-1, -1, 0, 1, 1, 2},
            {0, 1, 7, 3, 1, 2},
            {0, 1, :a, :b, 1, 2},
            {0, 1, 0, 1, 1, 2.0}
          ] do
        assert {:invalid, _work} =
                 Pattern.first(pattern, text, {3, nil, [{at_end, places}]}, 1_000)

        assert {:invalid, _work} = Pattern.first(pattern, text, {3, places, []}, 1_000)
      end

      # A group that took no part has no place, the whole match always has one.
      assert {:match, {0, 1, -1, -1, 1, 1}, _work} =
               Pattern.first(pattern, text, {3, {0, 1, -1, -1, 1, 1}, []}, 1_000)
    end

    test "is refused in a search for all the matches as well", %{pattern: pattern, text: text} do
      assert {:more, {from, retry?, found, count, state}, _work} =
               Pattern.all(pattern, text, nil, 30, 100)

      forged = [
        :progress,
        {from, retry?, found, count},
        {-1, retry?, found, count, state},
        {from, :no, found, count, state},
        {from, retry?, :found, count, state},
        {from, retry?, found, -1, state},
        {from, retry?, found, :count, state},
        {from, retry?, found, count, :state},
        {byte_size(text) + 1, true, found, count, nil},
        {byte_size(text) + 1, false, found, count, state}
      ]

      for progress <- forged do
        assert {:invalid, _work} = Pattern.all(pattern, text, progress, 1_000, 100)
      end

      # A list of matches without an end.
      assert {:invalid, _work} =
               Pattern.all(pattern, text, {200, false, [:a | :b], 1, nil}, 1_000, 100)

      assert {:invalid, _work} =
               Pattern.all(pattern, "ab", {0, false, [:a | :b], 1, nil}, 1_000, 100)
    end

    property "never makes the matcher fail", %{pattern: pattern, text: text} do
      part =
        one_of([
          integer(-2..120),
          constant(nil),
          boolean(),
          constant({0, 1, -1, -1, 1, 1}),
          constant([]),
          list_of(tuple({integer(-1..12), constant({0, 0, 0, 0, 0, 0})}), max_length: 3),
          term()
        ])

      check all(
              state <- one_of([tuple({part, part, part}), term()]),
              progress <-
                tuple({part, part, part, part, one_of([constant(nil), constant(state)])}),
              max_runs: 300
            ) do
        assert elem(Pattern.first(pattern, text, state, 500), 0) in [
                 :match,
                 :nomatch,
                 :more,
                 :invalid
               ]

        assert elem(Pattern.all(pattern, text, progress, 500, 10), 0) in [
                 :done,
                 :more,
                 :over,
                 :invalid
               ]

        assert is_boolean(Matcher.valid?(state, 6, byte_size(text)))
      end
    end
  end

  describe "the letters that have another case beyond ASCII" do
    # A set of letters of ASCII is a mask of bits. With the modifiers i and u
    # the engine of the BEAM takes two characters beyond ASCII for such a set:
    # the Kelvin sign for k and the long s for s. The parser knows these two.
    # Here the engine is asked about every character that there is.
    @tag timeout: 120_000
    test "are k and s, and no others" do
      {:ok, letters} = :re.compile("^[a-zA-Z]$", [:unicode, :ucp, :caseless])

      beyond =
        for c <- 128..0x10FFFF,
            c not in 0xD800..0xDFFF,
            :re.run(<<c::utf8>>, letters, [{:capture, :none}]) == :match,
            do: c

      assert beyond == [0x017F, 0x212A]
    end

    test "are taken by a set with those letters, as the engine of the BEAM takes them" do
      for {source, text} <- [
            {"[a-z]+", <<?a, 0x212A::utf8, 0x017F::utf8, ?b>>},
            {"[k]", <<0x212A::utf8>>},
            {"[s]", <<0x017F::utf8>>},
            {"[^k]", <<0x212A::utf8>>},
            {"[^s]+", <<0x017F::utf8, ?x>>},
            {"[a-j]", <<0x212A::utf8>>},
            {"[" <> <<0x212A::utf8>> <> "]+", "kK"},
            {"[" <> <<0x017F::utf8>> <> "]+", "sS"},
            {"[^" <> <<0x212A::utf8>> <> "]+", "akK"}
          ] do
        assert ours_run(pattern(source, "iu"), text) == Patterns.engine_run(source, "iu", text),
               source
      end
    end
  end

  describe "what a search costs" do
    test "a set with many ranges beyond ASCII costs what going through them costs" do
      few = pattern("[à-å]+x", "u")
      many = pattern("[" <> Enum.map_join(0x100..0x13F, &<<&1::utf8>>) <> "]+x", "u")
      text = String.duplicate("語", 1_000)
      assert {:nomatch, cheap} = Pattern.first(few, text, nil, 10_000_000)
      assert {:nomatch, dear} = Pattern.first(many, text, nil, 10_000_000)
      assert dear > cheap + 7_000
    end

    test "a question to the engine of the BEAM costs more than a look at a character" do
      plain = pattern("\\w+x", "")
      asks = pattern("\\w+x", "u")

      assert {:nomatch, cheap} =
               Pattern.first(plain, String.duplicate("e", 1_000), nil, 10_000_000)

      assert {:nomatch, dear} = Pattern.first(asks, String.duplicate("é", 1_000), nil, 10_000_000)
      assert dear > cheap * 5
      # A character of ASCII is not asked about.
      assert {:nomatch, same} = Pattern.first(asks, String.duplicate("e", 1_000), nil, 10_000_000)
      assert same == cheap
    end

    # The review before version 0.1.0: [\s\s...] with 125 letters was asked at
    # the price of one, and took the engine 145 µs each time.
    test "a letter such as \\w in a set is asked about once, and each one after the first costs" do
      price = fn source, modifiers ->
        {_mask, {:ask, question, _caseless?, price}} = elem(pattern(source, modifiers).sets, 0)
        {question, price}
      end

      assert price.("[\\s]", "u") == {"^[\\s]$", 32}
      assert price.("[" <> String.duplicate("\\s", 125) <> "]", "u") == {"^[\\s]$", 32}
      assert price.("[\\w\\s\\w\\d\\s]", "u") == {"^[\\w\\d\\s]$", 32 + 48}
      assert price.("[^\\w\\W\\d\\D\\s\\S]", "u") == {"^[^\\w\\W\\d\\D\\s\\S]$", 32 + 120}

      # What the set takes is what the engine says of the same set.
      for source <- ["[\\w\\s\\w\\d\\s]", "[^\\W\\W\\d]", "[\\S\\S\\d\\d]"],
          text <- ["é", "٣", " ", <<0x2028::utf8>>, "x"] do
        ours = Pattern.run(pattern(source, "u"), text)
        theirs = Regex.run(Regex.compile!(source, "u"), text, return: :index)
        assert {source, text, ours != {:ok, nil}} == {source, text, theirs != nil}
      end
    end

    # One piece of a search ends between two characters, so what one character
    # costs is how late a run can be that is asked to pause. The copies of a set
    # that a count makes each asked the engine: 29,295,609 steps and a second for
    # one character.
    test "the copies of one set ask the engine once for a character" do
      set = "[" <> String.duplicate("¡-ῼ", 39) <> "]"
      one = pattern(set, "iu")
      many = pattern("(?:(?:" <> set <> "?){624}){4}", "iu")
      assert tuple_size(many.code) > 4_990

      once = one_character(one, "é")
      assert once > 11_000
      all = one_character(many, "é")
      # The question once, and what finding its answer costs for every copy.
      assert all > once
      assert all < once + 2_496 * 30 + 20_000
    end

    # The work of the first character of a text: what a search starts with, and
    # one call that goes on from there, which gets through one character.
    defp one_character(pattern, text) do
      {:more, state, start} = Pattern.first(pattern, text, nil, 1)
      result = Pattern.first(pattern, text, state, 1)
      start + elem(result, tuple_size(result) - 1)
    end

    test "sets that are written apart ask each for themselves" do
      sets = Enum.map_join(0..9, fn n -> "[" <> <<0x100 + n::utf8>> <> "-ῼ]?" end)
      compiled = pattern(sets, "iu")

      assert tuple_size(compiled.sets) == 10
      {_mask, {:ask, _question, true, price}} = elem(compiled.sets, 0)
      assert one_character(compiled, "é") > 10 * price
    end

    test "the edge of a word asks the engine about a letter once for a place" do
      one = pattern("\\b", "u")
      many = pattern("(?:\\b|x){1000}y", "u")
      text = "éé é"

      assert {:match, _places, once} = Pattern.first(one, text, nil, 1_000_000)
      assert {:nomatch, all} = Pattern.first(many, text, nil, 1_000_000)
      # Under three questions for each of the four places, where there were
      # two for every one of the 1,000 edges.
      assert once >= 32
      assert all < 5 * 3 * 32 + 5 * 3 * 4_100
    end

    test "one character costs under 200,000 steps, whatever the pattern" do
      letters = fn count -> Enum.map_join(1..count, &<<0x100 + &1::utf8>>) end

      worst = [
        # The longest question, in the most copies.
        {"(?:(?:[" <> letters.(110) <> "]?){624}){4}", "iu", "ı"},
        # The most ranges to go through, in the most copies.
        {"(?:(?:[" <> letters.(110) <> "]?){624}){4}", "u", "ı"},
        # The most places to note.
        {"(?:(?:()?){550}a?){3}", "u", "é"},
        # The most edges of words.
        {"(?:(?:(?:\\b|é)é?){200}){4}", "u", "é"},
        # The most questions that are not the same.
        {Enum.map_join(1..36, &("[\\w" <> <<0x100 + &1::utf8>> <> "]?")), "u", "é"}
      ]

      for {source, modifiers, text} <- worst do
        compiled = pattern(source, modifiers)

        assert tuple_size(compiled.code) > 50
        work = one_character(compiled, text)
        assert {source, work > 1_000 and work < 200_000} == {source, true}
      end
    end
  end
end
