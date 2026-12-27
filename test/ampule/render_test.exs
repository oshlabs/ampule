defmodule Ampule.RenderTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Function
  alias Ampule.Render
  alias Ampule.Symbol
  alias Ampule.Test.Script

  defp script_atom(name), do: %Symbol{name: name}

  # x = {x, x}, sixty times: small in memory, and 2^60 parts to walk through.
  defp huge, do: Enum.reduce(1..60, 0, fn _round, x -> {x, x} end)

  test "numbers, true, false and nil are shown as they are written" do
    assert Render.text(42) == "42"
    assert Render.text(-7) == "-7"
    assert Render.text(1.5) == "1.5"
    assert Render.text(1.0e10) == "10000000000.0"
    assert Render.text(-2.0e15) == "-2000000000000000.0"
    assert Render.text(1.0e16) == "1.0e16"
    assert Render.text(1.5e10) == "15000000000.0"
    assert Render.text(1.0e-5) == "1.0e-5"
    assert Render.text(true) == "true"
    assert Render.text(false) == "false"
    assert Render.text(nil) == "nil"
  end

  test "text is shown between quotes, with what needs it escaped" do
    assert Render.text("hello") == ~S|"hello"|
    assert Render.text("") == ~S|""|
    assert Render.text("say \"hi\"\n") == ~S|"say \"hi\"\n"|
    assert Render.text("héllo") == ~S|"héllo"|
    assert Render.text(<<0>>) == "<<0>>"
    assert Render.text(<<255, 254>>) == "<<255, 254>>"
  end

  test "a function is shown with its number of arguments and nothing of what it keeps" do
    function = %Function{index: 3, arity: 2, env: %{0 => String.duplicate("secret", 1000)}}
    assert Render.text(function) == "#Function<fn/2>"
  end

  test "a long number is cut off" do
    assert Render.text(Integer.pow(10, 100), 20) == "10000000000000000000..."
    assert Render.text(Integer.pow(10, 19), 20) == "10000000000000000000"
    assert Render.text(1.2345678901234567, 5) == "1.234..."
  end

  # Writing a number of 65,536 bits out takes 1.6 ms, and a report shows 60
  # digits of it.
  test "a whole number of more than 1,024 bits is cut without being written out" do
    huge = Integer.pow(2, 65_535)
    digits = Integer.to_string(huge)

    assert Render.text(huge, 20) == binary_part(digits, 0, 20) <> "..."
    assert Render.text(-huge, 20) == "-" <> binary_part(digits, 0, 19) <> "..."
    assert Render.text([1, huge, 2], 30) == "[1, " <> binary_part(digits, 0, 25) <> "...]"
    assert Render.text({huge, 2}, 30) == "{" <> binary_part(digits, 0, 28) <> "...}"
    assert Render.text(%{huge => 1}, 30) == "%{" <> binary_part(digits, 0, 27) <> "...}"
    assert Render.text(%{1 => huge}, 30) == "%{1 => " <> binary_part(digits, 0, 22) <> "...}"
    assert Render.text(0..huge, 20) == "0.." <> binary_part(digits, 0, 17) <> "..."
    assert Render.text(huge..0//-huge, 20) == binary_part(digits, 0, 20) <> "..."

    # A power of ten, and the number before it, have the fewest and the most
    # digits that their bytes can stand for.
    for number <- [Integer.pow(10, 400), Integer.pow(10, 400) - 1, -Integer.pow(10, 400)],
        budget <- [1, 2, 80, 397, 398, 399, 400, 401, 402, 403, 1_000] do
      digits = Integer.to_string(number)

      shown =
        if byte_size(digits) <= budget,
          do: digits,
          else: binary_part(digits, 0, budget) <> "..."

      assert {number, budget, Render.text(number, budget)} == {number, budget, shown}
    end
  end

  property "a whole number of more than 1,024 bits shows the digits that it starts with" do
    check all bytes <- integer(129..700),
              first <- integer(1..255),
              rest <- binary(length: bytes - 1),
              sign <- member_of([1, -1]),
              budget <- one_of([integer(1..100), integer(-6..6)]) do
      number = sign * :binary.decode_unsigned(<<first, rest::binary>>)
      digits = Integer.to_string(number)
      # A budget of about as many characters as the number has, or a small one.
      budget = if budget < 7, do: max(byte_size(digits) + budget, 1), else: budget

      shown =
        if byte_size(digits) <= budget,
          do: digits,
          else: binary_part(digits, 0, budget) <> "..."

      assert Render.text(number, budget) == shown
    end
  end

  test "finding the first digits of such a number takes room, a character for every 2 bytes" do
    huge = Integer.pow(2, 65_535)
    half = Integer.pow(2, 32_767)

    assert {_text, 4_176} = Render.measured(huge, 80, %{})
    assert {_text, 4_176} = Render.measured(-huge, 80, %{})
    assert {_text, 4_176} = Render.measured([1, {huge, huge}, huge], 80, %{})
    assert {_text, 4_176} = Render.measured(%{huge => huge}, 80, %{})
    assert {_text, 2_128} = Render.measured(%{a: half}, 80, %{})
    # The last number and the step of a range are not looked at behind the cut.
    assert {_text, 4_176} = Render.measured(huge..half//-half, 80, %{})
    assert {_text, 2_128} = Render.measured(0..half//huge, 80, %{})

    # A number that there is room for is written out, and takes its digits.
    fits = Integer.pow(2, 1_100)
    assert Render.measured(fits, 1_000, %{}) == {Integer.to_string(fits), 332}

    # A number of 1,024 bits or fewer is written out before it is cut.
    plain = Integer.pow(2, 1_024) - 1
    assert {_text, 80} = Render.measured(plain, 80, %{})
    assert {_text, 80} = Render.measured(0..plain, 80, %{})
  end

  test "a long text is cut off and shown with its size" do
    assert Render.text(String.duplicate("a", 100), 12) == ~S|"aaaaaaaaaa"... (100 bytes)|
    assert Render.text(String.duplicate("a", 10), 12) == ~S|"aaaaaaaaaa"|
    assert Render.text(String.duplicate("a", 11), 12) == ~S|"aaaaaaaaaa"... (11 bytes)|
  end

  test "a text that is not valid is shown byte by byte, cut off like any other" do
    assert Render.text(<<255, 254, 0>>) == "<<255, 254, 0>>"

    assert Render.text(String.duplicate(<<255>>, 100), 6) ==
             "<<255, 255, 255, 255>>... (100 bytes)"

    assert Render.text("abc" <> <<255>> <> "def", 5) == ~S|"abc"... (7 bytes)|
    assert Render.text("ab" <> <<255>> <> "cdef", 6) == ~S|"ab"... (7 bytes)|
  end

  test "a text is not cut inside a character" do
    assert Render.text(String.duplicate("é", 50), 9) == ~S|"ééé"... (100 bytes)|
    assert Render.text(String.duplicate("→", 50), 9) == ~S|"→→"... (150 bytes)|
    assert Render.text(String.duplicate("😀", 50), 4) == ~S|""... (200 bytes)|
    assert Render.text(String.duplicate("😀", 50), 9) == ~S|"😀"... (200 bytes)|

    assert Render.text(String.duplicate("😀", 50), 65) ==
             inspect(String.duplicate("😀", 15)) <> "... (200 bytes)"
  end

  test "an atom is shown as a script writes it, whichever form it has" do
    assert Render.text(:ok) == ":ok"
    assert Render.text(:"two words") == ~S|:"two words"|
    assert Render.text(script_atom("ringing")) == ":ringing"
    assert Render.text(script_atom("two words")) == ~S|:"two words"|
    assert Render.text(script_atom("ok?")) == ":ok?"
    assert Render.text(script_atom("Ok")) == ":Ok"
    assert Render.text(script_atom("1a")) == ~S|:"1a"|
    assert Render.text(script_atom("")) == ~S|:""|
    assert Render.text(script_atom(String.duplicate("x", 300)), 20) == ":xxxxxxxxxxxxxxxxxxx..."
  end

  test "lists, tuples and maps are shown as a script writes them" do
    assert Render.text([]) == "[]"
    assert Render.text([1, "a", :ok, nil]) == ~S|[1, "a", :ok, nil]|
    assert Render.text({}) == "{}"
    assert Render.text({:ok, [1, {2, 3}]}) == "{:ok, [1, {2, 3}]}"
    assert Render.text(%{}) == "%{}"
    assert Render.text([[], [[]], {}, %{}]) == "[[], [[]], {}, %{}]"
  end

  test "a small map is shown in the order of its keys" do
    assert Render.text(%{ok: 1, error: [2]}) == "%{error: [2], ok: 1}"

    assert Render.text(%{"k" => 1, 2 => :two, script_atom("name") => "x"}) ==
             ~S|%{2 => :two, name: "x", "k" => 1}|

    assert Render.text(%{script_atom("two words") => 1}) == ~S|%{:"two words" => 1}|
    assert Render.text(%{true => 1, nil => 2}) == "%{nil => 2, true => 1}"
  end

  test "a list of names with values is shown as such" do
    assert Render.text(ok: 1, error: 2) == "[ok: 1, error: 2]"
    assert Render.text([{script_atom("timeout"), 20}]) == "[timeout: 20]"
    assert Render.text([{:ok, 1}, {:error, 2}, 3]) == "[{:ok, 1}, {:error, 2}, 3]"
    assert Render.text([{"a", 1}]) == ~S|[{"a", 1}]|
  end

  test "what does not fit is left out" do
    assert Render.text(Enum.to_list(1..100), 20) == "[1, 2, 3, 4, 5, 6, ...]"
    assert Render.text(List.to_tuple(Enum.to_list(1..100)), 20) == "{1, 2, 3, 4, 5, 6, ...}"
    assert Render.text([1, 2, 3], 9) == "[1, 2, 3]"
    assert Render.text([1, 2, 3], 4) == "[1, ...]"
    assert Render.text([1, 2, 3], 1) == "[...]"
    assert Render.text(%{1 => 2}, 9) == "%{1 => 2}"
    assert Render.text(%{1 => 2}, 3) == "%{...}"
    assert Render.text(%{ok: 2}, 6) == "%{ok: ...}"

    assert Render.text([String.duplicate("a", 500), 2, 3], 30) ==
             ~S|["aaaaaaaaaaaaaaaaaaaaaaaaaa"... (500 bytes)]|

    assert Render.text(Map.new(1..20, &{script_atom("k#{&1}"), &1}), 30) ==
             "%{k1: 1, k10: 10, k11: 11, k12: ...}"
  end

  test "a long name of a key is cut like a text" do
    # A name has 255 characters at the most, of four bytes each.
    for letter <- ["k", "é", "𝓴"], budget <- [10, 70, 200] do
      name = script_atom(String.duplicate(letter, 255))

      for value <- [[{name, 1}, {name, 2}], %{name => 1}, [{name, [{name, %{name => 1}}]}]] do
        text = Render.text(value, budget)
        assert String.valid?(text)
        assert byte_size(text) <= max(budget, 64) + 20
        assert String.ends_with?(text, ["...}", "...]"])
      end
    end

    # A name that fits is shown whole.
    name = script_atom(String.duplicate("k", 100))
    assert Render.text([{name, 1}], 200) == "[" <> String.duplicate("k", 100) <> ": 1]"
    assert Render.text(%{name => 1}, 200) == "%{" <> String.duplicate("k", 100) <> ": 1}"
  end

  test "a large map shows some of its entries, and is not put in order for that" do
    text = Render.text(Map.new(1..10_000, &{&1, &1}), 30)

    assert String.starts_with?(text, "%{")
    assert String.ends_with?(text, "...}")
    assert byte_size(text) < 45
  end

  # The first look at a large map can be work for every one of its entries
  # (keys that hash the same are handed out all at once), so it takes room.
  test "the look into a large map takes room, a character for every four entries" do
    map = Map.new(1..2_048, &{&1, &1})

    assert Render.text(map, 80) == "%{...}"
    assert Render.text([1, map, 2], 80) == "[1, %{...}]"
    assert Render.text(%{a: map, b: 1}, 80) == "%{a: %{...}}"
    assert Render.measured(map, 80, %{}) == {"%{...}", 80}

    assert {text, 1_000} = Render.measured(map, 1_000, %{})
    assert byte_size(text) in 400..500
    assert String.ends_with?(text, "...}")

    # A map of 32 entries at the most is shown whole, for its text alone.
    small = Map.new(1..32, &{&1, &1})
    assert {text, used} = Render.measured(small, 1_000, %{})
    assert used in byte_size(text)..(byte_size(text) + 4)

    # A list of large maps is shown for as long as there is room to look.
    maps = List.duplicate(Map.new(1..200, &{&1, &1}), 50)
    assert {text, 1_000} = Render.measured(maps, 1_000, %{})
    assert byte_size(text) < 1_000
  end

  test "a value that is huge to walk through is shown by its start" do
    assert Render.text(huge(), 10) == "{{{{{...}}}}}"
    assert Render.text([huge(), 1], 30) == "[{{{{{{{{{{{{{{...}}}}}}}}}}}}}}]"
    assert Render.text(%{ok: huge()}, 20) == "%{ok: {{{{{{{...}}}}}}}}"
    assert Render.text([ok: 1, error: huge()], 30) == "[ok: 1, error: {{{{{{{...}}}}}}}]"

    {micros, text} = :timer.tc(fn -> Render.text(huge(), 70) end)
    assert byte_size(text) < 80
    assert micros < 100_000
  end

  test "a long list is not walked to its end" do
    long = Enum.to_list(1..2_000_000)

    # Work and not time: see Ampule.Test.Script.work/1.
    {work, text} = Script.work(fn -> Render.text(long, 40) end)
    assert String.starts_with?(text, "[1, 2, 3, ")
    assert work < 5_000
  end

  test "anything else is shown as a value without its content" do
    assert Render.text(self()) == "#Value"
    assert Render.text(make_ref()) == "#Value"
    assert Render.text(%{__struct__: :something, secret: "x"}) == "#Value"
    assert Render.text(%{__struct__: "Name", secret: "x"}) == "#Value"
    assert Render.text([1, self()]) == "[1, #Value]"
  end

  property "the text is valid, and never much longer than the budget" do
    simple =
      one_of([
        integer(),
        map(integer(1..1000), &Integer.pow(7, &1)),
        float(),
        boolean(),
        constant(nil),
        member_of([:ok, :error, :"two words"]),
        map(string(:printable, max_length: 40), &script_atom/1),
        string(:printable),
        binary(),
        map(string(:printable), &String.duplicate(&1, 50))
      ])

    with_parts =
      tree(simple, fn inner ->
        one_of([
          list_of(inner, max_length: 12),
          map(list_of(inner, max_length: 6), &List.to_tuple/1),
          map(
            list_of(
              tuple({one_of([integer(), string(:printable), member_of([:ok, :error])]), inner}),
              max_length: 6
            ),
            &Map.new/1
          ),
          list_of(tuple({member_of([:ok, :error]), inner}), max_length: 6)
        ])
      end)

    check all value <- with_parts,
              budget <- integer(1..200) do
      text = Render.text(value, budget)

      assert String.valid?(text)
      # A cut text is followed by its size, and a byte that is shown as a number
      # takes up to five characters.
      assert byte_size(text) <= 5 * budget + 60
    end
  end
end
