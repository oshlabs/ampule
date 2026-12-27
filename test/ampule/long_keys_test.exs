defmodule Ampule.LongKeysTest do
  @moduledoc false
  # A map of the BEAM finds a key by a hash that has no secret in it, and keys
  # can be made that all hash the same (Ampule.Test.Colliding). A map keeps
  # those in one row and goes through the row for each of them, so a script
  # with such keys can make a look into a map take as long as the map is large.
  #
  # Ampule cannot see whether the keys of a map hash the same, so it charges
  # every look and every change by what the map would do if they did: by the
  # entries of the map, for a key that fills more than a word of the machine
  # (design 9.9). These tests hold the price, and hold what a script with such
  # keys takes to the time that its steps stand for.
  use ExUnit.Case, async: false

  import Bitwise, only: [bsr: 2]

  alias Ampule.Dialect
  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Test.Colliding
  alias Ampule.Test.Script
  alias Ampule.Walk

  require Ampule.Walk

  @word 0xFFFFFFFFFFFFFFFF

  setup_all do
    several = Colliding.texts(600)
    {some, rest} = Enum.split(several, 300)

    %{
      keys: Colliding.texts(2_048),
      unit: Script.nanoseconds_of_a_step(),
      several: several,
      some: some,
      rest: rest,
      map: Map.new(some, &{&1, byte_size(&1)})
    }
  end

  describe "a long key" do
    test "is a text of more than 8 bytes, a whole number of more than 64 bits, or such a name" do
      assert Walk.is_long_key("123456789")
      refute Walk.is_long_key("12345678")
      refute Walk.is_long_key("")
      assert Walk.is_long_key(@word + 1)
      assert Walk.is_long_key(-@word - 1)
      refute Walk.is_long_key(@word)
      refute Walk.is_long_key(-@word)
      refute Walk.is_long_key(0)
      assert Walk.is_long_key(%Symbol{name: "a_long_name"})
      refute Walk.is_long_key(%Symbol{name: "short"})
      refute Walk.is_long_key(1.5)
      refute Walk.is_long_key(:an_atom_with_a_long_name)
      refute Walk.is_long_key(nil)
      refute Walk.is_long_key({"a tuple is no key at all"})
    end
  end

  describe "what a look costs" do
    test "is by the bytes of the key alone in a map of less than 64 entries" do
      assert Walk.key_cost(String.duplicate("a", 64), 63) == 4
      assert Walk.key_cost(String.duplicate("a", 64), 0) == 4
      assert Walk.key_cost(%Symbol{name: String.duplicate("a", 32)}, 63) == 2
      assert Walk.key_cost(@word + 1, 63) == 0
    end

    test "is nothing more for a key of one word, however large the map is" do
      for key <- ["12345678", "", 7, @word, -@word, 1.5, :ok, nil, %Symbol{name: "ringing"}] do
        assert Walk.key_cost(key, 1_000_000) == Walk.key_cost(key)
        assert Walk.key_cost(key, 1_000_000) == 0
      end
    end

    test "is a step for every 16 entries of a larger map, and more by the bytes of the key" do
      assert Walk.key_cost("123456789", 64) == 4
      assert Walk.key_cost("123456789", 1_600) == 100 + bsr(1_600 * 9, 13)
      assert Walk.key_cost(String.duplicate("a", 1_024), 1_600) == 64 + 100 + 200
      assert Walk.key_cost(%Symbol{name: "a_name_of_16_byt"}, 160) == 1 + 10
      assert Walk.key_cost(@word + 1, 1_600) == 100
      assert Walk.key_cost(-@word - 1, 160) == 10
    end
  end

  describe "what a change costs" do
    test "is twice the look for the entries of the map" do
      large = Map.new(1..1_600, &{&1, &1})
      text = String.duplicate("a", 1_024)

      assert Walk.put_cost("123456789", Map.new(1..64, &{&1, &1})) == 8
      assert Walk.put_cost(text, large) == 64 + 2 * (100 + 200)
      assert Walk.delete_cost(text, large) == 64 + 2 * (100 + 200)
      assert Walk.put_cost(5, large) == 0
      assert Walk.delete_cost("12345678", large) == 0
    end

    test "is what making the map anew costs when it gets its 33rd key or loses it" do
      short = Map.new(1..32, &{&1, &1})
      assert Walk.put_cost(33, short) == 32
      assert Walk.put_cost("a key", short) == 32
      # A key that the map has changes nothing about its form.
      assert Walk.put_cost(5, short) == 0

      keys = for number <- 1..33, do: String.duplicate("k", 157) <> to_string(100 + number)
      long = Map.new(Enum.take(keys, 32), &{&1, 1})
      last = List.last(keys)

      assert Walk.remake_cost(long) == 32 * (1 + 10)
      assert Walk.put_cost(last, long) == 10 + 32 * 11
      assert Walk.put_cost(hd(keys), long) == 10

      full = Map.put(long, last, 1)
      assert Walk.delete_cost(last, full) == 10 + 33 * 11
      assert Walk.delete_cost("not there", full) == 0
      assert Walk.delete_cost(last, Map.put(full, "one more", 1)) == 10
    end
  end

  # ------------------------------------------------------------ scripts

  @functions ~S"""
  def fill([], map), do: map
  def fill([key | rest], map), do: fill(rest, Map.put(map, key, 1))

  def by_get([], _map, sum), do: sum
  def by_get([key | rest], map, sum), do: by_get(rest, map, sum + Map.get(map, key))

  def by_access([], _map, sum), do: sum
  def by_access([key | rest], map, sum), do: by_access(rest, map, sum + map[key])

  def by_guard([], _map, sum), do: sum
  def by_guard([key | rest], map, sum) when is_map_key(map, key), do: by_guard(rest, map, sum + 1)

  def by_pattern([], _map, sum), do: sum

  def by_pattern([key | rest], map, sum) do
    %{^key => value} = map
    by_pattern(rest, map, sum + value)
  end

  def by_update([], map), do: map
  def by_update([key | rest], map), do: by_update(rest, %{map | key => 2})

  def without([], map), do: map
  def without([key | rest], map), do: without(rest, Map.delete(map, key))

  def again(_key, _map, 0, sum), do: sum
  def again(key, map, times, sum), do: again(key, map, times - 1, sum + map[key])

  made = Map.new(@keys, fn key -> {key, 1} end)
  """

  # What a script does with a map of keys, the result that it has for so many
  # keys, and the fewest steps that its looks and changes cost for keys of 16
  # bytes that are long keys: a look into a map of n entries costs n / 16.
  @count 2_048
  @square @count * @count

  @works [
    {"fills a map key by key", "map_size(fill(@keys, %{}))", @count,
     div(@square, 16) - 4 * @count},
    {"looks keys up with Map.get", "by_get(@keys, made, 0)", @count, div(@square, 16)},
    {"looks keys up with []", "by_access(@keys, made, 0)", @count, div(@square, 16)},
    {"looks keys up in a guard", "by_guard(@keys, made, 0)", @count, div(@square, 16)},
    {"looks keys up in a pattern", "by_pattern(@keys, made, 0)", @count, div(@square, 16)},
    {"changes the values", "Map.get(by_update(@keys, made), @last)", 2, div(@square, 8)},
    {"takes the keys out one by one", "map_size(without(@keys, made))", 0,
     div(@square, 16) - 4 * @count},
    {"looks for the last key again and again", "again(@last, made, 2000, 0)", 2_000,
     125 * @count},
    {"compares two maps", "made == Map.new(Enum.reverse(@keys), fn key -> {key, 1} end)", true,
     0},
    {"takes the keys of a map in their order", "length(Map.keys(made))", @count, 0},
    {"goes through a map", "Enum.reduce(made, 0, fn {_key, value}, sum -> sum + value end)",
     @count, 0},
    {"merges two maps",
     "map_size(Map.merge(made, Map.new(Enum.reverse(@keys), fn key -> {key, 2} end)))", @count, 0}
  ]

  @dialect %Dialect{context: [keys: :any, last: :any]}

  defp outcome(work, keys) do
    program = Script.compile!(@functions <> work, dialect: @dialect)
    context = %{keys: keys, last: List.last(Enum.sort(keys))}

    {micros, {:done, value, run}} =
      :timer.tc(fn -> Ampule.run(program, context: context, limits: [run_steps: 100_000_000]) end)

    {value, run.steps, micros}
  end

  # The nanoseconds that a step of the script took, at its best in a few runs:
  # a run that is slow once was held up by something else.
  defp nanoseconds(work, keys) do
    times =
      for _round <- 1..3 do
        {_value, steps, micros} = outcome(work, keys)
        div(micros * 1_000, steps)
      end

    Enum.min(times)
  end

  describe "a script with keys that hash the same" do
    for {name, work, result, least} <- @works do
      test "#{name}: it gets what it asked for, and pays for the rows", %{keys: keys} do
        {value, steps, _micros} = outcome(unquote(work), keys)

        assert value == unquote(result)
        assert steps >= unquote(least)
      end

      test "#{name}: in no more time than its steps stand for", %{keys: keys, unit: unit} do
        assert nanoseconds(unquote(work), keys) <= 8 * unit + 30
      end
    end

    test "pays the same for keys of the same size that hash differently", %{keys: keys} do
      others = for number <- 1..@count, do: <<number::128>>

      for {_name, work, _result, _least} <- @works do
        {_value, steps, _micros} = outcome(work, keys)
        {_value, other_steps, _micros} = outcome(work, others)

        assert steps == other_steps
      end
    end

    test "pays a few steps for each key when the keys are short" do
      short = for number <- 1..@count, do: <<number::64>>
      numbers = Enum.to_list(1..@count)

      for {_name, work, _result, _least} <- @works, keys <- [short, numbers] do
        {_value, steps, _micros} = outcome(work, keys)

        # With the price of a long key it would be 128 steps for each key at
        # the least.
        assert steps < 50 * @count
      end
    end

    test "pays nothing for the entries of a map that is written out, or made in one call" do
      keys = Colliding.texts(1_000)
      entries = Enum.map_join(keys, ", ", &"#{inspect(&1, binaries: :as_strings)} => 1")

      assert {:done, 1_000, run} = Ampule.run(Script.compile!("map_size(%{#{entries}})"))

      # Every key and every value is a step. Put into the map one by one, the
      # keys would cost 30,000 steps more.
      assert run.steps < 5 * 1_000

      {value, steps, _micros} = outcome("map_size(made)", Colliding.texts(@count))
      assert value == @count
      assert steps < 30 * @count
    end
  end

  # ------------------------------------------------------------ rows

  # The BEAM hands out the keys of a map that hash the same all at once, so the
  # first look at such a map is work for every one of its keys: 1.6 ms for
  # 65,536 of them. Two maps that differ in their first entry were compared in
  # 17 steps, at 12,800 ns for each.
  @rows ~S"""
  def same(_a, _b, 0, count), do: count
  def same(a, b, n, count), do: same(a, b, n - 1, if(a == b, do: count + 1, else: count))

  def among(_a, _list, 0, count), do: count
  def among(a, list, n, count), do: among(a, list, n - 1, if(a in list, do: count + 1, else: count))

  def pinned(_a, _b, 0, count), do: count

  def pinned(a, b, n, count) do
    case b do
      ^a -> pinned(a, b, n - 1, count + 1)
      _other -> pinned(a, b, n - 1, count)
    end
  end

  def shown(_a, 0, bytes), do: bytes
  def shown(a, n, bytes), do: shown(a, n - 1, bytes + byte_size(inspect(a)))

  one = Map.new(@keys, fn key -> {key, 1} end)
  two = Map.new(@keys, fn key -> {key, 2} end)
  """

  @looks [
    {"==", "same(one, two, TIMES, 0)", 0},
    {"in", "among(one, [two, two, two], TIMES, 0)", 0},
    {"a pin", "pinned(one, two, TIMES, 0)", 0},
    {"inspect", "shown([one, two], TIMES, 0)", :any}
  ]

  defp looks(work, keys, times) do
    source = @rows <> String.replace(work, "TIMES", Integer.to_string(times))
    program = Script.compile!(source, dialect: %Dialect{context: [keys: :any]})

    {micros, {:done, value, run}} =
      :timer.tc(fn ->
        Ampule.run(program, context: %{keys: keys}, limits: [run_steps: 100_000_000])
      end)

    {value, run.steps, micros}
  end

  describe "the first look at a map whose keys hash the same" do
    for {name, work, result} <- @looks do
      test "is paid for by #{name}: a step for every eight entries", %{keys: keys} do
        {_value, before, _micros} = looks(unquote(work), keys, 0)
        {value, steps, _micros} = looks(unquote(work), keys, 100)

        assert unquote(result) in [value, :any]
        assert steps - before >= 100 * div(@count, 8)
      end

      test "takes #{name} no more time than its steps stand for", %{unit: unit} do
        keys = Colliding.texts(16_384)

        best =
          for _round <- 1..3 do
            {_value, before, idle} = looks(unquote(work), keys, 0)
            {_value, steps, micros} = looks(unquote(work), keys, 100)
            div(max(micros - idle, 0) * 1_000, steps - before)
          end

        assert Enum.min(best) <= 8 * unit + 30
      end
    end

    test "costs the same for long keys that hash differently, and nothing for short ones", %{
      keys: keys
    } do
      others = for number <- 1..@count, do: <<number::128>>
      short = Enum.to_list(1..@count)

      for {_name, work, _result} <- Enum.take(@looks, 3) do
        {_value, steps, _micros} = looks(work, keys, 100)
        assert {_value, ^steps, _micros} = looks(work, others, 100)

        {_value, before, _micros} = looks(work, short, 0)
        {_value, steps, _micros} = looks(work, short, 100)
        assert steps - before < 100 * 40
      end
    end

    test "is a part for every eight entries, once for a comparison", %{keys: keys} do
      one = Map.new(keys, &{&1, 1})
      two = Map.new(keys, &{&1, 2})
      fee = div(@count, 8)

      assert {false, left} = Walk.equal(one, two, 1_000_000, :strict)
      assert (1_000_000 - left) in fee..(fee + 10)

      # Two maps that are equal are gone through to the end, and pay it once.
      assert {true, left} =
               Walk.equal(one, Map.new(Enum.reverse(keys), &{&1, 1}), 1_000_000, :strict)

      assert 1_000_000 - left == 4 * @count + fee + 1

      # A comparison that has no room for it ends there.
      assert Walk.equal(one, two, fee, :strict) == :over

      # A map of 32 entries at the most has no rows.
      few = Map.new(Enum.take(keys, 32), &{&1, 1})
      assert {false, left} = Walk.equal(few, Map.put(few, hd(keys), 2), 1_000, :strict)
      assert 1_000 - left <= 4 * 32
    end
  end

  # ------------------------------------------------------------ the library

  describe "a function of the library that is given keys that hash the same" do
    defp call!(module, function, arguments) do
      case module.call(function, arguments, Limits.new()) do
        {:ok, value, _cost} -> value
        {:ok, value} -> value
      end
    end

    test "gives what Elixir gives: Map", %{some: some, rest: rest, map: map} do
      other = Map.new(rest, &{&1, 2})
      mixed = Enum.take(some, 40) ++ Enum.take(rest, 40) ++ [1, "a", :ok]

      assert call!(Library.Map, :new, [Enum.map(some, &{&1, 16})]) == map
      assert call!(Library.Map, :get, [map, hd(some)]) == 16
      assert call!(Library.Map, :get, [map, hd(rest), :none]) == :none
      assert call!(Library.Map, :fetch, [map, List.last(some)]) == {:ok, 16}
      assert call!(Library.Map, :has_key?, [map, hd(rest)]) == false
      assert call!(Library.Map, :put, [map, hd(rest), 1]) == Map.put(map, hd(rest), 1)
      assert call!(Library.Map, :put_new, [map, hd(some), 1]) == map
      assert call!(Library.Map, :delete, [map, hd(some)]) == Map.delete(map, hd(some))
      assert call!(Library.Map, :merge, [map, other]) == Map.merge(map, other)
      assert call!(Library.Map, :take, [map, mixed]) == Map.take(map, mixed)
      assert call!(Library.Map, :drop, [map, mixed]) == Map.drop(map, mixed)
      assert call!(Library.Map, :keys, [map]) == Enum.sort(some)
      assert call!(Library.Map, :values, [map]) == List.duplicate(16, 300)
      assert call!(Library.Map, :to_list, [map]) == Enum.sort(Map.to_list(map))
    end

    test "gives what Elixir gives: Enum and Keyword", %{several: several, some: some, map: map} do
      twice = Enum.shuffle(several ++ some ++ [1, 2, 1, "a", "a"])
      pairs = Enum.map(twice, &{&1, &1})

      assert call!(Library.Enum, :uniq, [twice]) == Enum.uniq(twice)
      assert call!(Library.Enum, :frequencies, [twice]) == Enum.frequencies(twice)
      assert call!(Library.Enum, :member?, [map, {hd(some), 16}]) == true
      assert call!(Library.Enum, :member?, [map, {hd(some), 17}]) == false

      assert call!(Library.Internal, :groups, [pairs]) ==
               Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))

      names = for key <- some, do: %Symbol{name: key}
      one = Enum.map(names, &{&1, 1})
      other = Enum.map(Enum.take(names, 100), &{&1, 2})

      assert call!(Library.Keyword, :merge, [one, other]) == Enum.drop(one, 100) ++ other
    end
  end

  describe "two maps with the same entries" do
    # Two maps are compared side by side, with no look into either of them:
    # that takes for granted that the BEAM hands the entries of two equal maps
    # out in the same order, whichever way each came to have them.
    test "are equal whichever way they came to have them", %{several: several} do
      keys =
        several ++
          Enum.to_list(1..60) ++ Enum.map(1..60, &(&1 * 1.0)) ++ [:a, :b, nil, true, "x", ""]

      :rand.seed(:exsss, {3, 1, 4})

      for count <- [0, 1, 5, 31, 32, 33, 34, 64, 150, 400, length(keys)], _round <- 1..4 do
        chosen = keys |> Enum.shuffle() |> Enum.take(count)
        others = Enum.take(keys -- chosen, 80)

        at_once = Map.new(chosen, &{&1, 1})
        one_by_one = chosen |> Enum.shuffle() |> Enum.reduce(%{}, &Map.put(&2, &1, 1))
        grown = Enum.reduce(others, one_by_one, &Map.put(&2, &1, 0))
        cut_back = others |> Enum.shuffle() |> Enum.reduce(grown, &Map.delete(&2, &1))

        for other <- [one_by_one, cut_back], mode <- [:strict, :loose] do
          assert {true, _left} = Walk.equal(at_once, other, 1_000_000, mode)
          assert {true, _left} = Walk.equal(other, at_once, 1_000_000, mode)
        end

        for key <- Enum.take(chosen, 3), mode <- [:strict, :loose] do
          other_value = Map.put(cut_back, key, 2)
          other_key = cut_back |> Map.delete(key) |> Map.put(:another, 1)

          assert {false, _left} = Walk.equal(at_once, other_value, 1_000_000, mode)
          assert {false, _left} = Walk.equal(other_key, at_once, 1_000_000, mode)
        end
      end
    end

    test "are equal for a script as well", %{some: some} do
      dialect = %Dialect{context: [keys: :any]}

      script = ~S"""
      def fill([], map), do: map
      def fill([key | rest], map), do: fill(rest, Map.put(map, key, 1))

      def cut([], map), do: map
      def cut([key | rest], map), do: cut(rest, Map.delete(map, key))

      one = fill(@keys, %{})
      other = cut([1, 2, 3], fill(Enum.reverse(@keys), %{1 => 1, 2 => 2, 3 => 3}))
      {one == other, one === other, one == Map.put(other, 1, 1), one != other}
      """

      for count <- [3, 32, 33, 300] do
        assert Script.value!(script, dialect: dialect, context: %{keys: Enum.take(some, count)}) ==
                 {true, true, false, false}
      end
    end
  end

  describe "the keys of a map in their order" do
    test "are what the BEAM hands out in order, for keys of every kind" do
      keys =
        Colliding.texts(40) ++
          Enum.to_list(-5..40) ++
          Enum.map(-5..40, &(&1 * 1.0)) ++
          [1.5, -0.0, @word + 1, -@word - 1, :ok, :error, nil, true, "", "a", "b", "ab"] ++
          for(name <- ~w(a b ringing a_long_name another_long_name), do: %Symbol{name: name})

      for count <- [3, 20, 32, 33, 70, length(keys)] do
        map = keys |> Enum.shuffle() |> Enum.take(count) |> Map.new(&{&1, 1})

        assert {:ok, in_order, _cost} = Library.Map.call(:keys, [map], Limits.new())
        assert in_order === :maps.keys(map) |> Enum.sort(&(cmp(&1, &2) <= 0))

        assert {:ok, pairs, _cost} = Library.Map.call(:to_list, [map], Limits.new())
        assert pairs === Enum.map(in_order, &{&1, 1})

        # But for the atoms, that is the order in which the BEAM hands them out.
        if not Enum.any?(Map.keys(map), &is_atom/1),
          do: assert(pairs === :maps.to_list(:maps.iterator(map, :ordered)))
      end
    end

    test "have an atom in the place of its name, whether the vocabulary has it or not" do
      dialect = %Dialect{vocabulary: [:ok, :gold, :error]}
      map = "%{zebra: 1, ok: 2, apple: 3, gold: 4, error: 5, nil: 6, true: 7}"

      assert Script.value!("Map.keys(#{map})", dialect: dialect) ==
               [%Symbol{name: "apple"}, :error, :gold, nil, :ok, true, %Symbol{name: "zebra"}]

      assert Script.value!("Map.values(#{map})", dialect: dialect) == [3, 5, 4, 6, 2, 7, 1]

      assert Script.value!("inspect(#{map})", dialect: dialect) ==
               "%{apple: 3, error: 5, gold: 4, nil => 6, ok: 2, true => 7, zebra: 1}"

      # The same in a map of more than 32 entries.
      more = Enum.map_join(1..40, ", ", &"#{&1} => 0")

      assert "Map.keys(%{#{more}, zebra: 1, ok: 2, apple: 3, gold: 4, error: 5})"
             |> Script.value!(dialect: dialect)
             |> Enum.drop(40) ==
               [%Symbol{name: "apple"}, :error, :gold, :ok, %Symbol{name: "zebra"}]
    end

    # The order of the keys of a map: every whole number is before every float,
    # and an atom is in the place of its name, whichever of its two forms it
    # has.
    defp cmp(a, b) when is_integer(a) and is_float(b), do: -1
    defp cmp(a, b) when is_float(a) and is_integer(b), do: 1
    defp cmp(%Symbol{name: a}, b) when is_atom(b), do: cmp(a, Atom.to_string(b))
    defp cmp(a, %Symbol{name: b}) when is_atom(a), do: cmp(Atom.to_string(a), b)
    defp cmp(a, b) when a < b, do: -1
    defp cmp(a, b) when a > b, do: 1
    defp cmp(_a, _b), do: 0
  end
end
