defmodule Ampule.SuggestTest do
  use ExUnit.Case, async: true

  alias Ampule.Suggest

  test "the closest name is suggested" do
    assert Suggest.closest("calee", ["callee", "caller", "x"]) == "callee"
    assert Suggest.closest("totl", ["total"]) == "total"
    assert Suggest.hint("totl", ["total"]) == "did you mean total?"
  end

  test "a name that is not close is not suggested" do
    assert Suggest.closest("x", ["y", "total"]) == nil
    assert Suggest.closest("x", []) == nil
    assert Suggest.hint("x", ["y"]) == nil
  end

  test "the name itself is not suggested" do
    assert Suggest.closest("total", ["total"]) == nil
    assert Suggest.closest("total", ["total", "totals"]) == "totals"
  end

  test "of two names that are equally close, the first is suggested" do
    assert Suggest.closest("ab", ["abc", "abd"]) == "abc"
  end

  test "long names are not looked at" do
    long = String.duplicate("a", 65)

    assert Suggest.closest(long, [long <> "b"]) == nil
    assert Suggest.closest(String.duplicate("a", 64), [long]) == nil

    assert Suggest.closest(String.duplicate("a", 63), [String.duplicate("a", 64)]) ==
             String.duplicate("a", 64)
  end

  test "at most 500 candidates are looked at" do
    candidates = Enum.map(1..500, &"zz#{&1}") ++ ["total"]

    assert Suggest.closest("totl", candidates) == nil
    assert Suggest.closest("totl", tl(candidates)) == "total"
  end

  test "candidates can be a stream that does not end" do
    assert Suggest.closest("totl", Stream.cycle(["total"])) == "total"
  end
end
