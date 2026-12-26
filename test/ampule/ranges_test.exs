defmodule Ampule.RangesTest do
  @moduledoc false
  # Ranges: first..last and first..last//step.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Report
  alias Ampule.Symbol

  describe "a range" do
    test "is written with its first and its last number" do
      assert value!("1..3") == 1..3
      assert value!("1..1") == 1..1
      assert value!("-5..-1") == -5..-1
      assert value!("x = 1\ny = 4\nx..y") == 1..4
      assert value!("1..3 + 1") == 1..4
    end

    test "can have a step" do
      assert value!("1..10//2") == 1..10//2
      assert value!("3..1//-1") == 3..1//-1
      assert value!("x = 1\ny = 4\nx..y//2") == 1..4//2
      assert value!("1..3//1") == 1..3
    end

    test "counts up when it has no step" do
      error = error!("x = 3\nx..1")

      assert error.reason == :range_without_step

      assert error.message ==
               "3..1 would count down, and a range that counts down is written with its step, " <>
                 "as in 3..1//-1"

      # With its step written out it can go any way, also nowhere.
      assert value!("3..1//-1") == 3..1//-1
      assert value!("3..1//1") == 3..1//1
    end

    test "is made of whole numbers, and its step is not 0" do
      for {source, shown} <- [
            {"1.0..3", "1.0"},
            {"1..3.0", "3.0"},
            {"1..:a", ":a"},
            {"nil..1", "nil"},
            {~S|"a".."b"|, ~S|"a"|},
            {"1..3//1.0", "1.0"},
            {"1..3..5", "3..5"}
          ] do
        error = error!(source)
        assert error.reason == :bad_argument, source
        assert error.message == ".. needs whole numbers, but this is #{shown}"
      end

      error = error!("1..3//0")
      assert error.reason == :bad_argument
      assert error.message == ".. needs a step that is not 0, but this is 0"
    end

    test "has first, last and step" do
      assert value!("r = 1..3\n{r.first, r.last, r.step}") == {1, 3, 1}
      assert value!("r = 9..1//-3\n{r.first, r.last, r.step}") == {9, 1, -3}
      assert value!("m = %{a: 1..2}\nm.a.last") == 2

      error = error!("r = 1..3\nr.size")
      assert error.reason == :no_field
      assert error.message == "a range has first, last and step, and no :size"
    end

    test "is the same as another one with the same numbers" do
      assert value!("1..3 == 1..3") == true
      assert value!("1..3 == 1..3//1") == true
      assert value!("1..3 === 1..3") == true
      assert value!("1..3 == 1..4") == false
      assert value!("1..3 != 1..3//2") == true
      assert value!("x = 1..3\ncase x do\n  ^x -> :same\nend") == %Symbol{name: "same"}
      assert value!("1..3 in [1..3]") == true
      assert value!("[1..3] -- [1..3//1]") == []
    end

    test "is no map, no list and no tuple" do
      assert value!("is_map(1..3)") == false
      assert value!("is_list(1..3)") == false
      assert value!("is_tuple(1..3)") == false
      assert error!("map_size(1..3)").reason == :bad_argument
      assert error!("length(1..3)").reason == :bad_argument
      assert error!("r = 1..3\n%{r | first: 2}").reason == :not_a_map
      assert error!("r = 1..3\n%{first: f} = r").reason == :no_match
      assert error!("r = 1..3\nr[:first]").reason == :bad_argument
    end

    test "is a value like any other" do
      assert value!("[1..2, 3..4]") == [1..2, 3..4]
      assert value!("{1..2}") == {1..2}
      assert value!("%{a: 1..2}") == %{%Symbol{name: "a"} => 1..2}
      assert value!("f = fn r -> r.last end\nf.(1..9)") == 9
      assert value!("case 1..3 do\n  r when r.first == 1 -> r.last\nend") == 3
    end

    test "cannot be ordered, joined to a text, or be the key of a map" do
      assert error!("1..3 < 1..4").reason == :not_ordered
      assert error!(~S|"a" <> 1..3|).reason == :not_text
      assert error!(~S|"#{1..3}"|).message == ~S|1..3 cannot be put into a text with #{}|
      assert error!("%{1..2 => 1}").reason == :not_a_key
    end

    test "is shown as it is written" do
      error = error!("r = 1..3\ns = 9..1//-2\nr + s")

      assert error.message == "arithmetic needs numbers, but this is 1..3 and 9..1//-2"
      assert error.report.variables == [{"r", "1..3"}, {"s", "9..1//-2"}]
      assert Report.format(error.report) =~ "r = 1..3, s = 9..1//-2"
    end

    test "cannot stand in a pattern" do
      for source <- [
            "first..last = 1..3",
            "first..last//step = 1..3",
            "case 1..3 do\n  1..3 -> :yes\nend",
            "fn 1..3 -> 1 end"
          ] do
        diagnostic = diagnostic!(source)
        assert diagnostic.message == "a range cannot stand in a pattern", source

        assert diagnostic.hint ==
                 "give the range a name, and read its parts as name.first, name.last and name.step"
      end
    end

    test "holds numbers within the limit for whole numbers" do
      assert value!("100000000000000000000..100000000000000000001") ==
               100_000_000_000_000_000_000..100_000_000_000_000_000_001

      largest = Integer.pow(2, 1024) - 1
      assert value!("0..#{largest}") == 0..largest
      assert error!("0..#{largest} + 1").reason == :number_too_large
    end

    test "costs a step, whatever it spans" do
      {:done, _range, small} = Ampule.run(compile!("1..2"))
      {:done, _range, large} = Ampule.run(compile!("1..1_000_000_000"))

      assert small.steps == large.steps
    end
  end

  describe "a range and the host" do
    test "goes out as a range, and counts as four parts" do
      {:done, range, run} = Ampule.run(compile!("1..10//3"))

      assert range == 1..10//3
      # Three steps to make it, and four parts to hand over.
      assert run.steps == 4 + 4
    end

    test "comes in as a range" do
      dialect = %Dialect{context: [span: :any]}

      assert value!("@span.last - @span.first", dialect: dialect, context: %{span: 3..9}) == 6
      assert value!("5 in @span", dialect: dialect, context: %{span: 3..9}) == true
      assert value!("@span", dialect: dialect, context: %{span: 9..3//-3}) == 9..3//-3
    end

    test "is refused when it is not one" do
      dialect = %Dialect{context: [span: :any]}
      program = compile!("@span", dialect: dialect)

      for broken <- [
            %{__struct__: Range, first: 1, last: 2, step: 0},
            %{__struct__: Range, first: 1.0, last: 2, step: 1},
            %{__struct__: Range, first: 1, last: 2},
            %{__struct__: Range, first: 1, last: Integer.pow(2, 1024), step: 1}
          ] do
        assert {:error, error, run} = Ampule.run(program, context: %{span: broken})
        assert error.reason == :bad_context
        assert error.message =~ "@span cannot be handed to a script"
        assert run.steps == 0
      end
    end
  end
end
