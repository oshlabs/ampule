defmodule Ampule.DoorTest do
  @moduledoc false
  # The door on its own. test/fuzz/door_fuzz_test.exs holds it to a checker that
  # was written apart from it, on random terms.
  use ExUnit.Case, async: true

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Function
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  @names Dialect.names(%Dialect{vocabulary: [:ringing, :busy]})

  defp admit(term, limits \\ []), do: Door.admit(term, @names, Limits.new(limits))

  defp symbol(name), do: %Symbol{name: name}

  # x = {x, x}, sixty times: small in memory, and 2^60 parts to walk through.
  defp huge, do: Enum.reduce(1..60, 0, fn _round, x -> {x, x} end)

  # A text that was cut out of a larger one keeps the larger one in memory. A
  # result of 65 bytes kept a megabyte in the host, and fourteen of them 14 MB.
  describe "what leaves a script" do
    defp own?(text), do: :binary.referenced_byte_size(text) == byte_size(text)

    test "has its slices of much larger texts copied, wherever they stand" do
      large = :binary.copy(String.duplicate("a long text. ", 10_000))
      slice = binary_part(large, 13, 65)
      name = binary_part(large, 26, 100)

      value = [slice, {1, slice}, %{slice => [slice], 2 => symbol(name), 3 => 1..2}]
      refute own?(slice)

      left = Door.leave(value)
      assert left == value

      assert [first, {1, second}, %{2 => %Symbol{name: third}} = map] = left
      assert [{key, [fourth]}] = for({key, value} <- map, is_binary(key), do: {key, value})
      assert Enum.all?([first, second, third, fourth, key], &own?/1)
    end

    test "keeps a slice that is half of what it is a slice of, or more" do
      large = :binary.copy(String.duplicate("a", 100_000))

      assert :binary.referenced_byte_size(Door.leave(binary_part(large, 0, 50_000))) == 100_000
      assert :binary.referenced_byte_size(Door.leave(binary_part(large, 0, 49_999))) == 49_999

      assert Door.leave([1, 2.5, :ok, nil, "text", {}, %{}, []]) == [
               1,
               2.5,
               :ok,
               nil,
               "text",
               {},
               %{},
               []
             ]
    end

    test "is the result of a run, the arguments of a command and those of an effect" do
      text = ~S|text = String.duplicate("a long text. ", 30000)| <> "\n"
      options = [dialect: Toolbox, context: Toolbox.context()]

      result =
        Script.value!(
          text <> "{String.slice(text, 13, 65), [String.slice(text, 0, 80)]}",
          options
        )

      assert {first, [second]} = result
      assert {byte_size(first), byte_size(second)} == {65, 80}
      assert own?(first) and own?(second)

      assert Script.value!(text <> "echo([String.slice(text, 13, 65)])\n1", options) == 1
      assert_received {:ran, :echo, [[handed]]}
      assert byte_size(handed) == 65 and own?(handed)

      program =
        Script.compile!(text <> "fetch({String.slice(text, 13, 65)})",
          dialect: Toolbox
        )

      assert {:waiting, request, _run} = Ampule.run(program, Keyword.take(options, [:context]))
      assert [{asked}] = request.args
      assert byte_size(asked) == 65 and own?(asked)
    end

    test "comes in with the name of a script atom copied as well" do
      large = :binary.copy(String.duplicate("name", 10_000))
      assert {:ok, %Symbol{name: name}, _parts} = admit(symbol(binary_part(large, 0, 70)))
      assert own?(name)
    end
  end

  describe "admit/3 lets in" do
    test "numbers and text as they are" do
      assert admit(42) == {:ok, 42, 1}
      assert admit(-1.5) == {:ok, -1.5, 1}
      assert admit("") == {:ok, "", 1}
      assert admit("héllo") == {:ok, "héllo", 1}
      assert admit(<<255, 0>>) == {:ok, <<255, 0>>, 1}
      assert admit(String.duplicate("a", 80)) == {:ok, String.duplicate("a", 80), 11}
    end

    test "whole numbers up to the limit" do
      limit = Integer.pow(2, 1024)

      # A number of more than a word counts a part for every 8 bytes.
      assert admit(limit - 1) == {:ok, limit - 1, 17}
      assert admit(-limit + 1) == {:ok, -limit + 1, 17}
      assert admit(Integer.pow(2, 64) - 1) == {:ok, Integer.pow(2, 64) - 1, 1}
      assert admit(Integer.pow(2, 64)) == {:ok, Integer.pow(2, 64), 2}
      assert {:ok, _list, 90_001} = admit(List.duplicate(limit - 1, 5_000))
      assert admit(List.duplicate(limit - 1, 6_000)) == {:error, :too_large}
      assert admit(limit) == {:error, :whole_number_too_large}
      assert admit(-limit) == {:error, :whole_number_too_large}
      assert admit(256, integer_bits: 8) == {:error, :whole_number_too_large}
      assert admit(255, integer_bits: 8) == {:ok, 255, 1}
    end

    test "lists, tuples and maps, made anew" do
      assert admit([]) == {:ok, [], 1}
      assert admit([1, [2, 3]]) == {:ok, [1, [2, 3]], 9}
      assert admit({}) == {:ok, {}, 1}
      assert admit({1, {2, "x"}}) == {:ok, {1, {2, "x"}}, 5}
      assert admit(%{}) == {:ok, %{}, 1}
      assert admit(%{1 => [2], "k" => {3}}) == {:ok, %{1 => [2], "k" => {3}}, 8}
      assert admit(%{1 => 1, 1.0 => 2}) == {:ok, %{1 => 1, 1.0 => 2}, 5}
    end

    test "a range, which is four parts when its numbers each fill a word at the most" do
      assert admit(1..3) == {:ok, 1..3, 4}
      assert admit(10..1//-3) == {:ok, 10..1//-3, 4}
      assert admit([1..2]) == {:ok, [1..2], 6}
      assert admit(1..3, value_parts: 4) == {:ok, 1..3, 4}
      assert admit(1..3, value_parts: 3) == {:error, :too_large}

      # A larger number counts in a range as it counts by itself.
      large = Integer.pow(2, 1_024) - 3
      assert admit(large..(large + 1)) == {:ok, large..(large + 1), 36}
      assert admit(1..9//large) == {:ok, 1..9//large, 20}
      assert admit(large..(large + 1), value_parts: 35) == {:error, :too_large}
    end

    test "a map of more than 32 entries" do
      map = Map.new(1..500, &{&1, "v#{&1}"})
      assert admit(map) == {:ok, map, 1001}
    end
  end

  describe "admit/3 puts every atom into its one form" do
    test "the atom of Elixir for a name in the vocabulary" do
      for atom <- [nil, true, false, :ok, :error, :ringing, :busy] do
        assert admit(atom) == {:ok, atom, 1}
        assert admit(symbol(Atom.to_string(atom))) == {:ok, atom, 1}
      end
    end

    test "a script atom for any other name" do
      assert admit(:hangup) == {:ok, symbol("hangup"), 1}
      assert admit(symbol("hangup")) == {:ok, symbol("hangup"), 1}
      assert admit(:"two words") == {:ok, symbol("two words"), 2}
      assert admit(:"") == {:ok, symbol(""), 1}
      assert admit(Elixir.String) == {:ok, symbol("Elixir.String"), 2}
      assert admit(:__struct__) == {:ok, symbol("__struct__"), 2}
    end

    test "wherever it stands" do
      term = %{:ringing => [:hangup, {symbol("busy"), symbol("other")}], :to => %{from: nil}}

      value = %{
        :ringing => [symbol("hangup"), {:busy, symbol("other")}],
        symbol("to") => %{symbol("from") => nil}
      }

      assert admit(term) == {:ok, value, 13}
    end

    test "with the vocabulary of the dialect, and no other" do
      names = Dialect.names(%Dialect{})

      assert Door.admit(:ringing, names, Limits.new()) == {:ok, symbol("ringing"), 1}
      assert Door.admit(symbol("ok"), names, Limits.new()) == {:ok, :ok, 1}
    end
  end

  describe "admit/3 refuses" do
    test "what is not data" do
      port = :erlang.list_to_port(~c"#Port<0.1>")

      assert admit(self()) == {:error, :process_identifier}
      assert admit(make_ref()) == {:error, :reference}
      assert admit(port) == {:error, :port}
      assert admit(&is_atom/1) == {:error, :function}
      assert admit(fn -> 1 end) == {:error, :function}
      assert admit([1, {2, %{3 => self()}}]) == {:error, :process_identifier}
    end

    test "a list that does not end in a list" do
      assert admit([1 | 2]) == {:error, :improper_list}
      assert admit([1, 2 | "rest"]) == {:error, :improper_list}
      assert admit({[[1] | :ok]}) == {:error, :improper_list}
    end

    test "bits that are not whole bytes" do
      assert admit(<<1::3>>) == {:error, :bitstring}
      assert admit(["a", <<1, 2, 3::7>>]) == {:error, :bitstring}
      assert admit(%{<<1::1>> => 1}) == {:error, :bitstring}
    end

    test "a range that is not one" do
      assert admit(%Range{first: 1, last: 3, step: 0}) == {:error, :invalid_range}
      assert admit(%Range{first: 1.0, last: 3, step: 1}) == {:error, :invalid_range}
      assert admit(%Range{first: 1, last: :end, step: 1}) == {:error, :invalid_range}
      assert admit(Map.put(1..3, :more, 1)) == {:error, :invalid_range}
      assert admit(%{__struct__: Range}) == {:error, :invalid_range}
      assert admit([%{__struct__: Range, first: 1, last: 2}]) == {:error, :invalid_range}

      assert admit(1..Integer.pow(2, 16), integer_bits: 16) == {:error, :invalid_range}
      assert admit(%{(1..3) => 1}) == {:error, :map_key}
    end

    test "a struct, also one of Ampule" do
      assert admit(%URI{}) == {:error, {:struct, "URI"}}
      assert admit(~D[2026-12-26]) == {:error, {:struct, "Date"}}
      assert admit(MapSet.new([1])) == {:error, {:struct, "MapSet"}}

      assert admit(%Function{index: 0, arity: 0, env: %{}}) ==
               {:error, {:struct, "Ampule.Function"}}

      assert admit(%{__struct__: :anything}) == {:error, {:struct, nil}}
      assert admit(%{__struct__: 1}) == {:error, {:struct, nil}}
      assert admit(%{__struct__: nil}) == {:error, {:struct, nil}}
      assert admit([%{ok: ~D[2026-12-26]}]) == {:error, {:struct, "Date"}}

      assert Door.words({:struct, "Date"}) ==
               "it holds a struct Date, which the dialect does not expose"

      assert Door.words({:struct, nil}) == "it holds a struct"
    end

    test "a script atom that the host made wrongly" do
      assert admit(%Symbol{name: :ringing}) == {:error, :invalid_symbol}
      assert admit(%Symbol{name: nil}) == {:error, :invalid_symbol}
      assert admit(%Symbol{name: <<255>>}) == {:error, :invalid_symbol}
      assert admit(%Symbol{name: String.duplicate("a", 256)}) == {:error, :invalid_symbol}
      assert admit(Map.put(symbol("a"), :more, 1)) == {:error, :invalid_symbol}
      assert admit(%{__struct__: Symbol}) == {:error, :invalid_symbol}
      assert admit(%{symbol(String.duplicate("a", 256)) => 1}) == {:error, :invalid_symbol}

      assert {:ok, _value, 32} = admit(symbol(String.duplicate("a", 255)))
    end

    test "a key of a map that is not a number, an atom or a text" do
      assert admit(%{[1] => 1}) == {:error, :map_key}
      assert admit(%{{1, 2} => 1}) == {:error, :map_key}
      assert admit(%{%{} => 1}) == {:error, :map_key}
      assert admit(%{self() => 1}) == {:error, :map_key}
      assert admit(%{(1..2) => 1}) == {:error, :map_key}
    end

    test "a key of a map of more than 1,024 bytes" do
      assert {:ok, _map, _parts} = admit(%{String.duplicate("k", 1_024) => 1})
      assert admit(%{String.duplicate("k", 1_025) => 1}) == {:error, :long_map_key}
      assert admit([{1, %{String.duplicate("k", 100_000) => 1}}]) == {:error, :long_map_key}

      most = Integer.pow(2, 8_192)

      assert {:ok, _map, _parts} =
               admit(%{(most - 1) => 1, (1 - most) => 2}, integer_bits: 16_384)

      assert admit(%{most => 1}, integer_bits: 16_384) == {:error, :long_map_key}
      assert admit(%{-most => 1}, integer_bits: 16_384) == {:error, :long_map_key}

      assert Door.words(:long_map_key) == "it holds a map with a key of more than 1024 bytes"
    end

    test "a map with one name as an atom and as a script atom" do
      assert admit(%{:hangup => 1, symbol("hangup") => 2}) == {:error, :same_name_twice}
      assert admit(%{:ok => 1, symbol("ok") => 2}) == {:error, :same_name_twice}
      assert admit([%{nil => 1, symbol("nil") => 2}]) == {:error, :same_name_twice}
    end

    test "a text over the limit" do
      assert admit("123456789", value_bytes: 8) == {:error, :too_large}
      assert admit(["12345678"], value_bytes: 8) == {:ok, ["12345678"], 4}
      assert admit(%{"123456789" => 1}, value_bytes: 8) == {:error, :too_large}
    end

    test "a value of more parts than the limit, and no value of fewer" do
      assert admit([1, 2, 3], value_parts: 7) == {:ok, [1, 2, 3], 7}
      assert admit([1, 2, 3], value_parts: 6) == {:error, :too_large}
      assert admit({1, 2}, value_parts: 3) == {:ok, {1, 2}, 3}
      assert admit({1, 2}, value_parts: 2) == {:error, :too_large}
      assert admit(%{1 => 2}, value_parts: 3) == {:ok, %{1 => 2}, 3}
      assert admit(%{1 => 2}, value_parts: 2) == {:error, :too_large}
      assert admit("12345678", value_parts: 2) == {:ok, "12345678", 2}
      assert admit("12345678", value_parts: 1) == {:error, :too_large}
      assert admit(:"two words", value_parts: 1) == {:error, :too_large}
      assert admit(1, value_parts: 1) == {:ok, 1, 1}
    end
  end

  describe "admit/3 stops early" do
    test "at a value that is small in memory and huge to walk through" do
      {micros, result} = :timer.tc(fn -> admit(huge()) end)

      assert result == {:error, :too_large}
      assert micros < 1_000_000
    end

    # These measure work and not time: see Ampule.Test.Script.work/1.
    test "at a large tuple or map, before it looks at an element" do
      tuple = :erlang.make_tuple(2_000_000, 0)
      map = Map.new(1..200_000, &{&1, &1})

      for term <- [tuple, map], limits <- [[value_parts: 100], []] do
        {work, result} = Script.work(fn -> admit(term, limits) end)

        assert result == {:error, :too_large}
        assert work < 1_000
      end
    end

    test "at a long list, after as many elements as the limit has parts" do
      list = Enum.to_list(1..3_000_000)

      {work, result} = Script.work(fn -> admit(list, value_parts: 1_000) end)

      assert result == {:error, :too_large}
      assert work < 20_000
    end
  end

  describe "admit/3 copies" do
    test "a text that is a slice of a larger binary" do
      large = String.duplicate("0123456789", 10_000)
      slice = binary_part(large, 5_000, 100)
      assert :binary.referenced_byte_size(slice) == 100_000

      assert {:ok, text, 13} = admit(slice)
      assert text == slice
      assert :binary.referenced_byte_size(text) == 100

      assert {:ok, [{inner}], _parts} = admit([{slice}])
      assert :binary.referenced_byte_size(inner) == 100

      assert {:ok, map, _parts} = admit(%{slice => slice})
      assert [{key, value}] = Map.to_list(map)
      assert :binary.referenced_byte_size(key) == 100
      assert :binary.referenced_byte_size(value) == 100
    end

    test "nothing of a text that is whole" do
      large = String.duplicate("0123456789", 10_000)

      assert {:ok, text, _parts} = admit(large)
      assert :erts_debug.same(text, large)
    end
  end

  describe "out/2" do
    test "gives the parts of a value that a script made" do
      assert Door.out(1, 100) == {:ok, 1}
      assert Door.out([1, "12345678", {:ok, %{1 => 2}}], 100) == {:ok, 12}
      assert Door.out(symbol("two words"), 100) == {:ok, 2}
      assert Door.out(%{symbol("a") => [nil]}, 100) == {:ok, 5}
    end

    test "refuses a value of more parts than the limit" do
      assert Door.out([1, 2, 3], 7) == {:ok, 7}
      assert Door.out([1, 2, 3], 6) == {:error, :too_large}
      assert Door.out(1, 0) == {:error, :too_large}

      {micros, result} = :timer.tc(fn -> Door.out(huge(), 100_000) end)
      assert result == {:error, :too_large}
      assert micros < 1_000_000
    end

    test "refuses a value with a function value in it" do
      function = %Function{index: 0, arity: 0, env: %{}}

      assert Door.out(function, 100) == {:error, :sealed}
      assert Door.out([1, %{ok: {function}}], 100) == {:error, :sealed}
    end

    test "agrees with admit/3 on what went in" do
      term = %{:ringing => [:hangup, {1, 2.5, "text"}], "key" => %{1 => nil}}

      assert {:ok, value, parts} = admit(term)
      assert Door.out(value, 100) == {:ok, parts}
      assert admit(value) == {:ok, value, parts}
    end
  end
end
