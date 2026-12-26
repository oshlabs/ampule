defmodule Ampule.RenderTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Function
  alias Ampule.Render

  test "numbers, true, false and nil are shown as they are written" do
    assert Render.text(42) == "42"
    assert Render.text(-7) == "-7"
    assert Render.text(1.5) == "1.5"
    assert Render.text(1.0e10) == "1.0e10"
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

  test "anything else is shown as a value without its content" do
    assert Render.text({:a, :tuple}) == "#Value"
    assert Render.text([1, 2, 3]) == "#Value"
    assert Render.text(%{a: 1}) == "#Value"
    assert Render.text(:atom) == "#Value"
    assert Render.text(self()) == "#Value"
  end

  property "the text is valid, and never much longer than the budget" do
    check all value <-
                one_of([
                  integer(),
                  map(integer(1..1000), &Integer.pow(7, &1)),
                  float(),
                  boolean(),
                  constant(nil),
                  string(:printable),
                  binary(),
                  map(string(:printable), &String.duplicate(&1, 50))
                ]),
              budget <- integer(1..200) do
      text = Render.text(value, budget)

      assert String.valid?(text)
      # A cut text is followed by its size, and a byte that is shown as a number
      # takes up to five characters.
      assert byte_size(text) <= 5 * budget + 40
    end
  end
end
