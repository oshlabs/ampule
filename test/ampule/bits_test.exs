defmodule Ampule.BitsTest do
  @moduledoc false
  # <<...>>: putting bytes together and taking them apart. It is a feature that
  # a dialect switches on.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Symbol

  @bits %Dialect{features: Dialect.features()}
  @words "the words for a segment are integer, binary, utf8, size(n), signed, unsigned, big and little"

  defp bits!(source, opts \\ []), do: value!(source, [dialect: @bits] ++ opts)
  defp bits_error!(source, opts \\ []), do: error!(source, [dialect: @bits] ++ opts)
  defp refused(source), do: diagnostic!(source, dialect: @bits)

  defp steps(source) do
    {:done, value, run} = source |> compile!(dialect: @bits) |> Ampule.run()
    {:ok, parts} = Ampule.Door.out(value, run.limits.value_parts)
    run.steps - parts
  end

  # What a script ends with, and the steps of its run: its result, or the
  # reason of its error.
  defp outcome(source) do
    case source |> compile!(dialect: @bits) |> Ampule.run() do
      {:done, value, run} -> {value, run.steps}
      {:error, error, run} -> {error.reason, run.steps}
    end
  end

  describe "the feature" do
    test "is off unless a dialect switches it on" do
      assert :bits not in %Dialect{}.features

      for source <- ["<<1, 2>>", "<<>>", ~S|<<"abc">>|, "<<a>> = 1", "fn <<a>> -> a end"] do
        assert diagnostic!(source).message == "<<>> is switched off in this dialect", source
      end
    end

    test "is not needed for a text with a start in a pattern" do
      assert value!(~S|"ab" <> rest = "abc"| <> "\nrest") == "c"
    end
  end

  describe "putting bytes together" do
    test "takes numbers as bytes" do
      assert bits!("<<1, 2, 3>>") == <<1, 2, 3>>
      assert bits!("<<>>") == ""
      assert bits!("<<104, 105>>") == "hi"
      assert bits!("x = 255\n<<x, x - 255>>") == <<255, 0>>
    end

    test "keeps the low bits of a number that does not fit, as Elixir does" do
      assert bits!("<<300>>") == <<44>>
      assert bits!("<<-1>>") == <<255>>
      assert bits!("<<256::16>>") == <<1, 0>>
      assert bits!("<<65537::16>>") == <<0, 1>>
    end

    test "takes a number in a size of bits" do
      assert bits!("<<1::16>>") == <<0, 1>>
      assert bits!("<<1::size(16)>>") == <<0, 1>>
      assert bits!("<<1::4, 2::4>>") == <<0x12>>
      assert bits!("<<1::1, 0::7>>") == <<128>>
      assert bits!("<<1::0>>") == ""
      assert bits!("n = 16\n<<1::size(n)>>") == <<0, 1>>
      assert bits!("n = 2\n<<1::size(n * 8), 2::size(8 * (n - 1))>>") == <<0, 1, 2>>
    end

    test "puts the low byte first for little" do
      assert bits!("<<1::little-32>>") == <<1, 0, 0, 0>>
      assert bits!("<<1::big-32>>") == <<0, 0, 0, 1>>
      assert bits!("<<1::16, 2::little-16>>") == <<0, 1, 2, 0>>
      assert bits!("<<-2::signed-little-16>>") == <<254, 255>>
      assert bits!("<<1::integer-unsigned-big-size(8)>>") == <<1>>
    end

    test "takes a text as it is" do
      assert bits!(~S|<<"abc">>|) == "abc"
      assert bits!(~S|<<"é">>|) == "é"
      assert bits!(~S|<<1, "ab", 2>>|) == <<1, "ab", 2>>
      assert bits!(~S|x = "ab"| <> "\n<<x::binary, x::binary>>") == "abab"
      assert bits!(~S|x = "ab"| <> "\n<<x::bytes>>") == "ab"
      assert bits!("<<1, (<<2, 3>>)::binary, 4>>") == <<1, 2, 3, 4>>
    end

    test "takes the start of a text that has a size in bytes" do
      assert bits!(~S|x = "abc"| <> "\n<<x::binary-size(2)>>") == "ab"
      assert bits!(~S|x = "abc"| <> "\n<<x::binary-size(0)>>") == ""
      assert bits!(~S|x = "abc"| <> "\nn = 1\n<<x::binary-size(n)>>") == "a"
    end

    test "takes a number as a character for utf8" do
      assert bits!("<<233::utf8>>") == "é"
      assert bits!("<<104::utf8, 8594::utf8>>") == "h→"
      assert bits!(~S|<<"é"::utf8>>|) == "é"
      assert bits!(~S|<<"é"::utf8, 1>>|) == <<195, 169, 1>>
    end

    test "can give bytes that are no text" do
      assert bits!("<<255, 254>>") == <<255, 254>>
      assert bits!(~S|"a" <> <<255>>|) == <<97, 255>>
      assert bits!("<<255>> == <<255>>") == true
      assert bits!("byte_size(<<255, 254>>)") == 2
      assert bits!("is_binary(<<255>>)") == true
      assert bits!("m = %{<<255>> => 1}\nm[<<255>>]") == 1
      assert bits!(~S|"#{<<255>>}"|) == <<255>>
      assert bits!(~S|"a" == <<97>>|) == true
    end

    test "shows bytes that are no text as numbers" do
      error = bits_error!("x = <<255, 1>>\nx + 1")
      assert error.message == "arithmetic needs numbers, but this is <<255, 1>> and 1"
      assert error.report.variables == [{"x", "<<255, 1>>"}]
    end
  end

  describe "what cannot be put together" do
    test "is something that is not made of whole bytes" do
      for {source, bits} <- [
            {"<<1::3>>", 3},
            {"<<1::4, 2::8>>", 12},
            {"n = 9\n<<0::size(n)>>", 9}
          ] do
        error = bits_error!(source)
        assert error.reason == :not_whole_bytes
        assert error.message == "this would be #{bits} bits, and a text is made of whole bytes"
      end
    end

    test "is something larger than a value can be, and it is not made first" do
      error = bits_error!("<<0::size(80_000_000)>>")
      assert error.reason == :value_too_large

      assert error.message ==
               "this text would have 10000000 bytes, and a value can have 1048576 at most"

      program = compile!("n = 1_000_000_000_000_000\n<<0::size(n * n * n)>>", dialect: @bits)

      {work, outcome} = work(fn -> Ampule.run(program) end)
      assert {:error, %{reason: :value_too_large}, _run} = outcome
      assert work < 20_000

      assert bits_error!("<<0::size(80)>>", limits: [value_bytes: 9]).reason == :value_too_large
      assert bits!("<<0::size(72)>>", limits: [value_bytes: 9]) == <<0::72>>
    end

    test "is a segment with a value of the wrong kind" do
      for {source, message} <- [
            {"<<1.5>>",
             "<<>> needs a whole number, or a text that is marked as binary, but this is 1.5"},
            {"<<:ok>>",
             "<<>> needs a whole number, or a text that is marked as binary, but this is :ok"},
            {"x = <<1, 2>>\n<<x>>",
             "<<>> needs a whole number, or a text that is marked as binary, but this is <<1, 2>>"},
            {"<<1::binary>>",
             "<<>> needs a text for a segment that is marked as binary, but this is 1"},
            {"<<1114112::utf8>>",
             "<<>> needs a code point for a segment that is marked as utf8, but this is 1114112"},
            {"<<55296::utf8>>",
             "<<>> needs a code point for a segment that is marked as utf8, but this is 55296"},
            {"<<-1::utf8>>",
             "<<>> needs a code point for a segment that is marked as utf8, but this is -1"},
            {"n = -8\n<<1::size(n)>>",
             "<<>> needs a size that is a whole number and not negative, but this is -8"},
            {"<<1::size(1.5)>>",
             "<<>> needs a size that is a whole number and not negative, but this is 1.5"},
            {"n = :ok\n<<1::size(n)>>",
             "<<>> needs a size that is a whole number and not negative, but this is :ok"},
            {~S|x = "abc"| <> "\n<<x::binary-size(4)>>",
             "<<>> needs a size in bytes that the text has, but this is 4"},
            {~S|x = "abc"| <> "\nn = -1\n<<x::binary-size(n)>>",
             "<<>> needs a size in bytes that the text has, but this is -1"}
          ] do
        error = bits_error!(source)
        assert error.reason == :bad_argument, source
        assert error.message == message
      end
    end

    test "is a segment with words that a script does not have, or that do not go together" do
      for {source, message, hint} <- [
            {"<<1::float>>", "float is not part of <<>> in a script", @words},
            {"<<1::size(8)-unit(8)>>", "unit is not part of <<>> in a script", @words},
            {"<<1::bits>>", "bits is not part of <<>> in a script", @words},
            {"<<1::bitstring>>", "bitstring is not part of <<>> in a script", @words},
            {"<<1::utf16>>", "utf16 is not part of <<>> in a script", @words},
            {"<<1::native>>", "native is not part of <<>> in a script", @words},
            {"<<1::8-8>>", "a segment of <<>> says the same thing twice", nil},
            {"<<1::integer-binary>>", "a segment of <<>> says the same thing twice", nil},
            {"<<1::big-little>>", "a segment of <<>> says the same thing twice", nil},
            {~S|<<"a"::integer>>|,
             "a text in <<>> is a binary segment, and cannot be marked as integer", nil},
            {"<<1::utf8-size(8)>>", "a utf8 segment has no size", nil},
            {~S|<<"a"::utf8-size(8)>>|, "a utf8 segment has no size", nil},
            {"<<1::signed-binary>>", "signed, unsigned, big and little are for integer segments",
             nil},
            {~S|<<"a"::little>>|, "signed, unsigned, big and little are for integer segments",
             nil}
          ] do
        diagnostic = refused(source)
        assert diagnostic.message == message, source
        assert diagnostic.hint == hint
      end

      assert refused("<<1::wide>>").message =~ "wide"
    end
  end

  describe "taking bytes apart" do
    test "takes numbers out of bytes" do
      assert bits!("<<a, b>> = <<1, 2>>\n{a, b}") == {1, 2}
      assert bits!("<<a::16>> = <<1, 2>>\na") == 258
      assert bits!("<<a::little-16>> = <<1, 2>>\na") == 513
      assert bits!("<<a::4, b::4>> = <<0xAB>>\n{a, b}") == {10, 11}
      assert bits!("<<a::7, b::1>> = <<3>>\n{a, b}") == {1, 1}
      assert bits!("<<a::size(8)-big-unsigned-integer>> = <<7>>\na") == 7
    end

    test "takes a number with a sign when the segment is signed" do
      assert bits!("<<a::signed-8>> = <<255>>\na") == -1
      assert bits!("<<a::8>> = <<255>>\na") == 255
      assert bits!("<<a::signed-little-24>> = <<1, 0, 128>>\na") == -8_388_607
      assert bits!("<<-1::signed>> = <<255>>") == <<255>>
      assert bits_error!("<<-1>> = <<255>>").reason == :no_match
    end

    test "takes the rest as a text" do
      assert bits!(~S|<<a, rest::binary>> = "abc"| <> "\n{a, rest}") == {97, "bc"}
      assert bits!(~S|<<a::binary>> = "abc"| <> "\na") == "abc"
      assert bits!(~S|<<a, rest::bytes>> = "a"| <> "\nrest") == ""
    end

    test "takes a text of a size in bytes" do
      assert bits!(~S|<<a::binary-size(1), b::binary>> = "abc"| <> "\n{a, b}") == {"a", "bc"}
      assert bits!(~S|<<_::binary-size(2), c>> = "abc"| <> "\nc") == 99
      assert bits!(~S|<<a::binary-size(1), _::binary>> = "héllo"| <> "\na") == "h"
      assert bits!(~S|<<_, a::binary-size(2), _::binary>> = "héllo"| <> "\na") == "é"
      # Half of a character is bytes that are no text.
      assert bits!(~S|<<_::binary-size(1), rest::binary>> = "é"| <> "\nrest") == <<169>>
    end

    test "takes a size from a variable that the pattern has bound before it" do
      assert bits!(~S|<<n, a::binary-size(n), b::binary>> = <<2, "abc">>| <> "\n{n, a, b}") ==
               {2, "ab", "c"}

      assert bits!("<<n, a::size(n)>> = <<16, 1, 2>>\na") == 258

      source = """
      def parse(<<len, body::binary-size(len), rest::binary>>), do: {body, rest}
      def parse(_), do: :short

      {parse(<<3, "abcdef">>), parse(<<9, "ab">>)}
      """

      assert bits!(source) == {{"abc", "def"}, %Symbol{name: "short"}}
    end

    test "takes a size from a pinned variable" do
      assert bits!(
               ~S|n = 2| <>
                 "\n" <> ~S|<<a::binary-size(^n), rest::binary>> = "abcd"| <> "\n{a, rest}"
             ) ==
               {"ab", "cd"}

      for size <- ["5", ":x", "-1", "1.5"] do
        source = "n = #{size}\n" <> ~S|<<a::binary-size(^n), _::binary>> = "abcd"|
        assert bits_error!(source).reason == :no_match, size
      end
    end

    test "matches a text or a number that is written out" do
      assert bits!(~S|<<"h", r::binary>> = "hi"| <> "\nr") == "i"
      assert bits!(~S|<<"hé", r::binary>> = "hé!"| <> "\nr") == "!"
      assert bits!(~S|<<"ab", c>> = "abc"| <> "\nc") == 99
      assert bits!(~S|<<c, "bc">> = "abc"| <> "\nc") == 97
      assert bits!(~S|<<"é"::utf8, c>> = "éc"| <> "\nc") == 99
      assert bits!("<<1, a>> = <<1, 3>>\na") == 3
      assert bits_error!("<<1, a>> = <<2, 3>>").reason == :no_match
      assert bits_error!("<<256>> = <<0>>").reason == :no_match
    end

    test "takes a character for utf8" do
      assert bits!(~S|<<a::utf8, rest::binary>> = "éa"| <> "\n{a, rest}") == {233, "a"}
      assert bits!(~S|<<a::utf8, b::utf8>> = "é→"| <> "\n{a, b}") == {233, 8594}
      assert bits_error!("<<a::utf8>> = <<255>>").reason == :no_match
      assert bits_error!(~S|<<a::utf8>> = "ab"|).reason == :no_match
    end

    test "matches a variable that stands twice, and a pinned one" do
      assert bits!("<<a, a>> = <<1, 1>>\na") == 1
      assert bits_error!("<<a, a>> = <<1, 2>>").reason == :no_match
      assert bits!("x = 1\n<<^x, b>> = <<1, 2>>\nb") == 2
      assert bits_error!("x = 1\n<<^x, b>> = <<2, 2>>").reason == :no_match
      assert bits!(~S|a = "ab"| <> "\n" <> ~S|<<^a::binary-size(2), c>> = "abc"| <> "\nc") == 99
    end

    test "does not match what is too short, too long or no text at all" do
      for source <- [
            "<<a::16>> = <<1>>",
            ~S|<<a>> = "ab"|,
            "<<a>> = 5",
            "<<a>> = [1]",
            "<<a::7>> = <<3>>",
            ~S|<<a::2000>> = "x"|,
            ~S|<<a::binary-size(2)>> = "héllo"|,
            "<<a::binary>> = 5",
            "<<n, a::size(n)>> = <<7, 1, 2>>",
            "<<a::size(8), b::binary-size(a)>> = <<2, 1, 2, 3>>"
          ] do
        assert bits_error!(source).reason == :no_match, source
      end
    end

    test "chooses the clause of a case, of a function and of a function value" do
      source = """
      f = fn
        <<"GET ", path::binary>> -> {:get, path}
        <<"PUT ", path::binary>> -> {:put, path}
        _ -> :unknown
      end

      {f.("GET /a"), f.("PUT /b"), f.("x")}
      """

      assert bits!(source) ==
               {{%Symbol{name: "get"}, "/a"}, {%Symbol{name: "put"}, "/b"},
                %Symbol{name: "unknown"}}

      assert bits!(
               ~S|case "abc" do| <> "\n  <<>> -> 0\n  <<_>> -> 1\n  <<_, _::binary>> -> 2\nend"
             ) ==
               2

      assert bits!(~S|case "" do| <> "\n  <<>> -> 0\n  <<_>> -> 1\n  <<_, _::binary>> -> 2\nend") ==
               0

      guarded =
        ~S|case "abc" do| <>
          "\n  <<c, _::binary>> when c > 97 -> :late\n  <<c, \"bc\">> -> c\nend"

      assert bits!(guarded) == 97
    end

    test "holds a number that is taken out to the limit for whole numbers" do
      assert bits!("<<a::2000>> = <<0::size(1992), 7>>\na") == 7
      assert bits!("<<a::little-2000>> = <<1, 0::size(1992)>>\na") == 1

      assert bits_error!("x = <<255, 0::size(1992)>>\n<<a::2000>> = x").reason ==
               :number_too_large
    end

    # The VM has no whole number of more than 65,535 words of 64 bits, which is
    # 4,194,240 bits. It reads every segment up to that size. Of a larger one it
    # reads a number that fits, and no other.
    test "holds a number that the VM does not read to that limit as well" do
      sizes = [4_194_240, 4_194_241, 4_194_303]
      over = :number_too_large
      zeros = "<<0::size(4194304)>>"
      ones = "String.duplicate(<<255>>, 524288)"
      letters = ~S|String.duplicate("a", 524288)|
      first_bit = "<<1::size(1), 0::size(4194303)>>"
      late_bit = "<<0::size(4194240), 1::size(1), 0::size(63)>>"

      for {text, type, expected} <- [
            {zeros, "big-unsigned", [0, 0, 0]},
            {zeros, "little-signed", [0, 0, 0]},
            {ones, "big-unsigned", [over, over, over]},
            {ones, "little-unsigned", [over, over, over]},
            {ones, "big-signed", [-1, -1, -1]},
            {ones, "little-signed", [-1, -1, -1]},
            {letters, "big-unsigned", [over, over, over]},
            {letters, "little-unsigned", [over, over, over]},
            {letters, "big-signed", [over, over, over]},
            {letters, "little-signed", [over, over, over]},
            {first_bit, "big-unsigned", [over, over, over]},
            {first_bit, "big-signed", [over, over, over]},
            {first_bit, "little-unsigned", [128, 128, 128]},
            {first_bit, "little-signed", [128, 128, 128]},
            {late_bit, "big-unsigned", [0, 1, 4_611_686_018_427_387_904]},
            {late_bit, "big-signed", [0, 1, 4_611_686_018_427_387_904]},
            {late_bit, "little-unsigned", [0, over, over]},
            {late_bit, "little-signed", [0, over, over]}
          ] do
        outcomes =
          for size <- sizes do
            outcome(
              "t = #{text}\n<<a::#{type}-size(#{size}), _::size(#{4_194_304 - size})>> = t\na"
            )
          end

        assert Enum.map(outcomes, &elem(&1, 0)) == expected, "#{text} as #{type}"

        # The error comes with the steps that the run used, which are the same
        # for a number that the VM read and for one that it did not.
        errors = for {^over, steps} <- outcomes, uniq: true, do: steps
        assert errors == Enum.take(errors, 1)
        assert Enum.all?(errors, &(&1 < 100_000))
      end
    end

    test "gives that error wherever the pattern stands" do
      text = ~S|String.duplicate("a", 524288)|

      for source <- [
            "<<a::size(4194303), _::size(1), _::binary>> = #{text}\na",
            "def f(<<a::size(4194303), _::size(1), _::binary>>), do: a\n" <>
              "def f(_), do: :other\nf(#{text})",
            "case #{text} do\n  <<a::size(4194303), _::size(1)>> -> a\n  _ -> :other\nend",
            "f = fn\n  <<a::size(4194303), _::size(1)>> -> a\n  _ -> :other\nend\nf.(#{text})",
            "with <<a::size(4194303), _::size(1)>> <- #{text}, do: a",
            "n = 4194303\n<<a::size(^n), _::size(1), _::binary>> = #{text}\na",
            "<<n::size(24), a::size(n), _::size(1), _::binary>> = " <>
              "<<4194303::size(24), #{text}::binary>>\na"
          ] do
        assert {:number_too_large, steps} = outcome(source), source
        assert steps < 100_000
      end
    end
  end

  describe "a pattern that is not written right" do
    test "has a binary segment without a size before its end" do
      for source <- [
            ~S|<<a::binary, b>> = "abc"|,
            ~S|a = "ab"| <> "\n" <> ~S|<<^a::binary, c>> = "abc"|
          ] do
        assert refused(source).message ==
                 "a binary segment without a size takes all that is left, " <>
                   "so it can only be the last segment of a pattern"
      end
    end

    test "has a size that the pattern cannot know" do
      message =
        "in a pattern, the size of a segment is a number, a variable that the pattern " <>
          "has bound before it, or a pinned variable such as ^size"

      for source <- [
            # A variable from outside the pattern is pinned.
            "n = 2\n" <> ~S|<<a::binary-size(n), b::binary>> = "abc"|,
            "<<a::size(n), n>> = <<2, 8>>",
            "<<1::size(a)>> = <<1>>",
            ~S|<<a::binary-size(1.5)>> = "ab"|,
            ~S|<<a::size(-8)>> = "ab"|,
            ~S|<<a::size(1 + 1)>> = "ab"|
          ] do
        assert refused(source).message == message, source
      end
    end

    test "has a segment that is not a variable, a number or a text" do
      message =
        "in a pattern, a segment of <<>> is a variable, a pinned variable, " <>
          "or a number or a text that is written out"

      for source <- [
            "<<{a}>> = <<1>>",
            "<<[a]>> = <<1>>",
            "<<a + 1>> = <<1>>",
            "<<:ok>> = <<1>>",
            "<<nil>> = <<1>>",
            "<<1.5>> = <<1>>",
            "<<-1.5>> = <<1>>"
          ] do
        assert refused(source).message == message, source
      end

      assert refused("<<^a>> = <<1>>").message == "undefined variable a"
    end

    test "has the same words wrong as an expression" do
      assert refused("<<a::float>> = <<1>>").message == "float is not part of <<>> in a script"
      assert refused("<<a, _::bits>> = <<1>>").message == "bits is not part of <<>> in a script"
      assert refused("<<a::size(8)-unit(2)>> = <<1, 2>>").hint == @words

      assert refused(~S|<<a::binary-signed>> = "ab"|).message ==
               "signed, unsigned, big and little are for integer segments"
    end
  end

  describe "the cost" do
    test "of putting together is a step for each segment and for every 16 bytes" do
      assert steps("<<1>>") == 3
      assert steps("<<1, 2, 3, 4>>") - steps("<<1>>") == 6

      text = String.duplicate("a", 6_400)
      once = ~s|x = "#{text}"\nbyte_size(<<x::binary>>)|
      twice = ~s|x = "#{text}"\nbyte_size(<<x::binary, x::binary>>)|

      assert steps(twice) - steps(once) == 2 + 400
    end

    test "of taking apart is a step for each segment" do
      three = "<<a, b, c>> = <<1, 2, 3>>\na"
      one = "<<a, _::binary>> = <<1, 2, 3>>\na"

      assert steps(three) - steps(one) == 1
    end

    test "of taking out a long number is a step for every 64 bytes of it" do
      long = "x = <<0::size(51_200)>>\n<<a::size(51_200)>> = x\na"
      short = "x = <<0::size(51_200)>>\n<<a::size(8), _::binary>> = x\na"

      assert steps(long) - steps(short) == 100 - 1
    end
  end
end
