defmodule Ampule.SymbolTest do
  use ExUnit.Case, async: true

  alias Ampule.Symbol

  doctest Ampule.Symbol

  describe "name?/1" do
    test "is true for what Elixir accepts as the name of an atom" do
      assert Symbol.name?("ringing")
      assert Symbol.name?("")
      assert Symbol.name?("two words")
      assert Symbol.name?("é→😀")
      assert Symbol.name?(String.duplicate("a", 255))
      assert Symbol.name?(String.duplicate("😀", 255))
    end

    test "is false for a name of more than 255 characters, and for what is no text" do
      refute Symbol.name?(String.duplicate("a", 256))
      refute Symbol.name?(String.duplicate("😀", 256))
      refute Symbol.name?(<<255>>)
      refute Symbol.name?("ab" <> <<0xC3>>)
      refute Symbol.name?(<<1::3>>)
      refute Symbol.name?(:atom)
      refute Symbol.name?(nil)
      refute Symbol.name?(~c"abc")
    end
  end

  test "a script atom is its name as text" do
    assert to_string(%Symbol{name: "ringing"}) == "ringing"
    assert "#{%Symbol{name: "two words"}}" == "two words"
  end
end
