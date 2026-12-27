defmodule Ampule.WalkTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Walk, only: [is_key: 1, is_plain_map: 1, is_small: 1]

  alias Ampule.Function
  alias Ampule.Symbol
  alias Ampule.Walk

  # x = {x, x}, sixty times: small in memory, and 2^60 parts to walk through.
  defp huge(leaf), do: Enum.reduce(1..60, leaf, fn _round, x -> {x, x} end)

  # Values as a script holds them.
  defp value do
    simple =
      one_of([
        integer(-5..5),
        member_of([1.0, 2.0, -1.5, 0.0]),
        member_of([nil, true, false, :ok, :error]),
        map(member_of(["a", "b", "ok", "name"]), &%Symbol{name: &1}),
        member_of(["", "a", "ab", "ok", String.duplicate("x", 40)])
      ])

    tree(simple, fn inner ->
      one_of([
        list_of(inner, max_length: 4),
        map(list_of(inner, max_length: 3), &List.to_tuple/1),
        map(list_of(tuple({simple, inner}), max_length: 3), &Map.new/1)
      ])
    end)
  end

  # The parts of a value, counted the plain way.
  defp parts(value) when is_binary(value), do: 1 + div(byte_size(value), 8)
  defp parts(%Symbol{name: name}), do: 1 + div(byte_size(name), 8)
  defp parts(value) when is_list(value), do: 1 + length(value) + sum(value)
  defp parts(value) when is_tuple(value), do: 1 + sum(Tuple.to_list(value))

  defp parts(value) when is_map(value),
    do: 1 + sum(Map.keys(value)) + sum(Map.values(value))

  defp parts(_value), do: 1

  defp sum(values), do: values |> Enum.map(&parts/1) |> Enum.sum()

  describe "equal/4" do
    property "agrees with == on ordinary values" do
      check all a <- value(),
                b <- one_of([value(), constant(a)]) do
        assert {same?, left} = Walk.equal(a, b, 1_000_000, :loose)
        assert same? == (a == b)
        assert left < 1_000_000
      end
    end

    property "agrees with === when it compares strictly" do
      check all a <- value(),
                b <- one_of([value(), constant(a)]) do
        assert {same?, _left} = Walk.equal(a, b, 1_000_000, :strict)
        assert same? == (a === b)
      end
    end

    property "counts no more parts than the two values have, and stops when they are used up" do
      check all a <- value(),
                b <- one_of([value(), constant(a)]) do
        {_same?, left} = Walk.equal(a, b, 1_000_000, :loose)
        used = 1_000_000 - left

        # A key is looked up and not walked through, so a map can cost less than
        # its parts, and never more than twice.
        assert used >= 1
        assert used <= 2 * (parts(a) + parts(b))

        assert Walk.equal(a, b, used, :loose) == {a == b, 0}
        assert Walk.equal(a, b, used - 1, :loose) == :over
        assert Walk.equal(a, b, 0, :loose) == :over
      end
    end

    test "1 equals 1.0 loosely, and not strictly, wherever it stands" do
      assert {true, _} = Walk.equal(1, 1.0, 10, :loose)
      assert {false, _} = Walk.equal(1, 1.0, 10, :strict)
      assert {true, _} = Walk.equal([{1, %{ok: 2}}], [{1.0, %{ok: 2.0}}], 100, :loose)
      assert {false, _} = Walk.equal([{1, %{ok: 2}}], [{1, %{ok: 2.0}}], 100, :strict)
    end

    test "the keys of a map are never compared loosely" do
      assert {false, _} = Walk.equal(%{1 => :ok}, %{1.0 => :ok}, 100, :loose)
    end

    test "two script atoms are equal when they have the same name" do
      assert {true, _} = Walk.equal(%Symbol{name: "a"}, %Symbol{name: "a"}, 10, :loose)
      assert {false, _} = Walk.equal(%Symbol{name: "a"}, %Symbol{name: "b"}, 10, :loose)
      assert {false, _} = Walk.equal(%Symbol{name: "a"}, "a", 10, :loose)
      assert {false, _} = Walk.equal(%Symbol{name: "ok"}, :ok, 10, :loose)
    end

    test "a sealed value equals no map" do
      symbol = %Symbol{name: "a"}
      function = %Function{index: 1, arity: 0, env: %{}}

      assert {false, _} = Walk.equal(symbol, Map.from_struct(symbol), 10, :loose)
      assert {false, _} = Walk.equal(Map.from_struct(symbol), symbol, 10, :loose)
      assert {false, _} = Walk.equal(function, symbol, 10, :loose)
      assert {false, _} = Walk.equal(function, %{}, 10, :loose)
    end

    test "two function values are equal when the same fn made them with equal variables" do
      one = %Function{index: 1, arity: 0, env: %{0 => [1, 2], 3 => :ok}}

      assert {true, _} = Walk.equal(one, %{one | env: %{3 => :ok, 0 => [1, 2]}}, 100, :loose)
      assert {false, _} = Walk.equal(one, %{one | index: 2}, 100, :loose)
      assert {false, _} = Walk.equal(one, %{one | env: %{0 => [1, 3], 3 => :ok}}, 100, :loose)
      assert {false, _} = Walk.equal(one, %{one | env: %{0 => [1, 2]}}, 100, :loose)
    end

    test "comparing text costs a part for every 8 bytes, when the sizes are the same" do
      text = String.duplicate("a", 800)

      assert Walk.equal(text, text, 1_000, :loose) == {true, 1_000 - 101}
      assert Walk.equal(text, text <> "b", 1_000, :loose) == {false, 999}
    end

    test "comparing two large whole numbers costs a part for every 8 bytes" do
      large = Integer.pow(2, 1_024) - 1

      assert Walk.equal(large, large, 1_000, :strict) == {true, 1_000 - 17}
      assert Walk.equal(large, large - 1, 1_000, :loose) == {false, 1_000 - 17}
      assert Walk.equal(7, 7, 1_000, :strict) == {true, 999}
      assert Walk.equal(large, 1.0, 1_000, :loose) == {false, 999}
    end

    test "comparing two ranges costs a part, and those of the large numbers in them" do
      large = Integer.pow(2, 1_024) - 3

      assert Walk.equal(1..3, 1..3, 1_000, :loose) == {true, 999}
      assert Walk.equal(1..3, 1..4, 1_000, :strict) == {false, 999}

      assert Walk.equal(large..(large + 1), large..(large + 1), 1_000, :loose) ==
               {true, 1_000 - 33}

      assert Walk.equal(1..9//large, 1..9//large, 1_000, :strict) == {true, 1_000 - 17}
    end

    test "a value that is huge to walk through is given up on at the limit" do
      {micros, result} = :timer.tc(fn -> Walk.equal(huge(0), huge(0), 300_000, :loose) end)

      assert result == :over
      assert micros < 1_000_000

      # A difference that is found early is an answer, however large the rest is.
      assert {false, _left} = Walk.equal(huge(0), huge(1), 300_000, :loose)
      assert {false, _left} = Walk.equal(huge(0), [huge(0)], 300_000, :loose)
    end
  end

  describe "size/2" do
    property "counts the parts of a value" do
      check all value <- value() do
        assert Walk.size(value, 1_000_000) == {:ok, parts(value)}
      end
    end

    property "gives up on a value of more parts than the limit, and on no other" do
      check all value <- value() do
        parts = parts(value)

        assert Walk.size(value, parts) == {:ok, parts}
        assert Walk.size(value, parts - 1) == :over
        assert Walk.size(value, 0) == :over
      end
    end

    test "counts a part for every 8 bytes of a text and of the name of a script atom" do
      assert Walk.size("", 100) == {:ok, 1}
      assert Walk.size("1234567", 100) == {:ok, 1}
      assert Walk.size("12345678", 100) == {:ok, 2}
      assert Walk.size(%Symbol{name: "12345678"}, 100) == {:ok, 2}
      assert Walk.size(String.duplicate("a", 800), 100) == :over
    end

    # Counted as one part each, 98,000 numbers of 1,024 bits were a stored run
    # of 12.8 MB.
    test "counts a part for every 8 bytes of a whole number that fills more than a word" do
      word = Integer.pow(2, 64)

      assert Walk.size(word - 1, 100) == {:ok, 1}
      assert Walk.size(1 - word, 100) == {:ok, 1}
      assert Walk.size(word, 100) == {:ok, 2}
      assert Walk.size(-word, 100) == {:ok, 2}
      assert Walk.size(Integer.pow(2, 127), 100) == {:ok, 3}
      assert Walk.size(Integer.pow(2, 1_024) - 1, 100) == {:ok, 17}
      assert Walk.size(-Integer.pow(2, 1_024) + 1, 100) == {:ok, 17}
      assert Walk.size(Integer.pow(2, 65_535), 2_000) == {:ok, 1_025}
      assert Walk.size(List.duplicate(Integer.pow(2, 1_023), 100), 1_000) == :over

      for bits <- Enum.to_list(64..300) ++ Enum.to_list(2_030..2_060) ++ [4_096, 65_535],
          number <- [Integer.pow(2, bits), -Integer.pow(2, bits), Integer.pow(2, bits + 1) - 1] do
        bytes = byte_size(:binary.encode_unsigned(abs(number)))
        assert {bits, Walk.whole_parts(number)} == {bits, 1 + div(bytes, 8)}
        assert Walk.size(number, 10_000) == {:ok, 1 + div(bytes, 8)}
      end
    end

    # Counted as four parts each, 19,000 ranges of numbers of 32,768 bits were
    # a waiting run of 151 MB as a copy and of 149 MB written out.
    test "counts a range as one part and the parts of its three whole numbers" do
      large = Integer.pow(2, 1_024) - 3

      assert Walk.size(1..3, 100) == {:ok, 4}
      assert Walk.size(10..1//-3, 100) == {:ok, 4}
      assert Walk.size(large..(large + 1), 100) == {:ok, 1 + 17 + 17 + 1}
      assert Walk.size(1..9//large, 100) == {:ok, 1 + 1 + 1 + 17}
      assert Walk.size(-large..0, 100) == {:ok, 1 + 17 + 1 + 1}
      assert Walk.size(large..(large + 1), 35) == :over
      assert Walk.size(List.duplicate(large..(large + 1), 100), 3_000) == :over

      assert Walk.range_parts(1..3) == 4
      assert Walk.range_parts(large..(large + 1)//large) == 52
    end

    test "says that a value has a function value in it" do
      function = %Function{index: 1, arity: 0, env: %{}}

      assert Walk.size(function, 100) == :sealed
      assert Walk.size([1, {2, %{ok: function}}], 100) == :sealed
      assert Walk.size(%{__struct__: Other, value: function}, 100) == :sealed
    end

    test "counts a struct of the host as the map that it is" do
      assert Walk.size(%{__struct__: Other}, 100) == {:ok, 3}

      assert Walk.size(%{__struct__: Other, a: 1, b: "two"}, 100) ==
               Walk.size(%{0 => 0, a: 1, b: "two"}, 100)
    end

    test "gives up on a value that is huge to walk through" do
      {micros, result} = :timer.tc(fn -> Walk.size(huge(0), 100_000) end)

      assert result == :over
      assert micros < 1_000_000
    end
  end

  describe "count/2" do
    test "is the length of a list, up to the limit" do
      assert Walk.count([], 10) == {:ok, 0}
      assert Walk.count([1, 2, 3], 10) == {:ok, 3}
      assert Walk.count([1, 2, 3], 3) == {:ok, 3}
      assert Walk.count([1, 2, 3], 2) == :over
      assert Walk.count(Enum.to_list(1..1_000_000), 100) == :over
    end

    test "is :over for what is not a list" do
      assert Walk.count(:ok, 10) == :over
      assert Walk.count([1 | 2], 10) == :over
    end
  end

  describe "the guards" do
    test "is_key is true for numbers, atoms and text" do
      for key <- [1, 1.5, "a", "", :ok, nil, true, %Symbol{name: "a"}] do
        assert is_key(key)
      end

      for other <- [[], [1], {1}, %{}, %{name: "a"}, %Function{index: 0, arity: 0, env: %{}}] do
        refute is_key(other)
      end
    end

    test "is_plain_map is true for a map of a script, and false for a sealed value" do
      assert is_plain_map(%{})
      assert is_plain_map(%{%Symbol{name: "a"} => 1})
      refute is_plain_map(%Symbol{name: "a"})
      refute is_plain_map(%Function{index: 0, arity: 0, env: %{}})
      refute is_plain_map([])
    end

    test "is_small is true for a whole number of fewer than 60 bits" do
      top = Integer.pow(2, 59)

      for number <- [0, 1, -1, 12_345, top - 1, 1 - top] do
        assert is_small(number)
      end

      for other <- [top, -top, Integer.pow(2, 64), -Integer.pow(2, 1_024), 1.0, "1", nil, [1]] do
        refute is_small(other)
      end
    end
  end

  describe "key_cost/1" do
    test "is a step for every 16 bytes of a text or of the name of a script atom" do
      assert Walk.key_cost("") == 0
      assert Walk.key_cost(String.duplicate("a", 15)) == 0
      assert Walk.key_cost(String.duplicate("a", 160)) == 10
      assert Walk.key_cost(%Symbol{name: String.duplicate("a", 160)}) == 10
      assert Walk.key_cost(:ok) == 0
      assert Walk.key_cost(12) == 0
    end
  end

  describe "whole_bytes/1" do
    test "is 8 for a number of a word, and the bytes of a larger one" do
      word = Integer.pow(2, 64)

      for number <- [0, 1, -1, Integer.pow(2, 59), -Integer.pow(2, 59), word - 1, 1 - word] do
        assert Walk.whole_bytes(number) == 8
      end

      assert Walk.whole_bytes(word) == 9
      assert Walk.whole_bytes(-word) == 9

      for bits <- Enum.to_list(64..300) ++ Enum.to_list(2_030..2_060) ++ [4_096, 65_535, 65_536],
          number <- [Integer.pow(2, bits), -Integer.pow(2, bits), Integer.pow(2, bits + 1) - 1] do
        bytes = byte_size(:binary.encode_unsigned(abs(number)))
        assert {bits, Walk.whole_bytes(number)} == {bits, bytes}
      end
    end
  end

  # A number of 65,536 bits has 8 KB. One division of it took 0.13 ms, and
  # up to 0.85 ms, for one step.
  describe "the cost of work on whole numbers" do
    # 128 bytes, 129 bytes, 4,096 bytes and 8,192 bytes.
    @plain Integer.pow(2, 1_024) - 1
    @long Integer.pow(2, 1_024)
    @half Integer.pow(2, 32_767)
    @huge Integer.pow(2, 65_535)

    test "is nothing for numbers of 1,024 bits or fewer" do
      numbers = [0, 1, -1, 3, Integer.pow(2, 64), -Integer.pow(2, 500), @plain, -@plain]

      for a <- numbers, b <- numbers do
        assert Walk.length_cost(a) == 0
        assert Walk.sum_cost(a, b) == 0
        assert Walk.product_cost(a, b) == 0
        assert Walk.quotient_cost(a, b) == 0
        assert Walk.range_cost(a, b, 1) == 0
        assert Walk.range_cost(a, b, b) == 0
      end
    end

    test "is a step for every 128 bytes of the longer number, for work that goes through it once" do
      assert Walk.length_cost(@long) == 1
      assert Walk.length_cost(-@long) == 1
      assert Walk.length_cost(@half) == 32
      assert Walk.length_cost(-@huge) == 64

      assert Walk.sum_cost(@huge, 1) == 64
      assert Walk.sum_cost(1, -@huge) == 64
      assert Walk.sum_cost(@half, @huge) == 64
      assert Walk.sum_cost(@half, @plain) == 32
      assert Walk.sum_cost(@plain, @long) == 1
    end

    test "has a step for every 8,192 in the product of the bytes of two factors" do
      assert Walk.product_cost(@half, @half) == 32 + div(4_096 * 4_096, 8_192)
      assert Walk.product_cost(@huge, @plain) == 64 + div(8_192 * 128, 8_192)
      assert Walk.product_cost(@long, @plain) == 1 + div(129 * 128, 8_192)
      # A factor of a word counts as 8 bytes.
      assert Walk.product_cost(@huge, 3) == 64 + 8
      assert Walk.product_cost(-3, @huge) == 64 + 8
    end

    test "has a step for every 4,096 in the product of the bytes of a number and its quotient" do
      # The quotient has the bytes that the first number has more than the
      # second, and one.
      assert Walk.quotient_cost(@huge, @half) == 64 + 1 + div(8_192 * 4_097, 4_096)
      assert Walk.quotient_cost(@huge, @plain) == 64 + 1 + div(8_192 * 8_065, 4_096)
      assert Walk.quotient_cost(-@huge, Integer.pow(2, 64)) == 64 + 1 + div(8_192 * 8_184, 4_096)
      assert Walk.quotient_cost(@huge, -@huge) == 64 + 1 + 2
      assert Walk.quotient_cost(@half, @huge) == 32 + 1 + 1
      assert Walk.quotient_cost(@long, @long) == 1 + 1 + 0

      # A number of one word is divided by in one go through the other.
      assert Walk.quotient_cost(@huge, 3) == 64
      assert Walk.quotient_cost(@huge, 1 - Integer.pow(2, 64)) == 64

      # A number of 1,024 bits or fewer costs nothing to divide, by any number.
      assert Walk.quotient_cost(5, @huge) == 0
      assert Walk.quotient_cost(@plain, @huge) == 0
    end

    test "is that of a division for a range, by its longer end and its step" do
      assert Walk.range_cost(0, @huge, @half) == Walk.quotient_cost(@huge, @half)
      assert Walk.range_cost(@huge, 0, -@half) == Walk.quotient_cost(@huge, @half)
      assert Walk.range_cost(-@huge, @half, 7) == 64
      assert Walk.range_cost(@plain, @long, @long) == 1 + 1 + 0
      # A range of small numbers has one number or none, whatever its step is.
      assert Walk.range_cost(0, 5, @huge) == 0
    end
  end
end
