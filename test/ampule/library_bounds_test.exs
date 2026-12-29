defmodule Ampule.LibraryBoundsTest do
  @moduledoc false
  # Every function of the library was checked against rules 1, 5 and 6 of design
  # 9.8: it does no work that grows with a value without counting it, it never
  # raises, and it asks whether its work fits into one step before it starts.
  # These tests hold what that check changed.
  #
  # Many of them give a function limits under which one step is 2,000 parts
  # long, so that a list of a few thousand elements is as long for it as a list
  # of millions is under the limits that a run has otherwise.
  use ExUnit.Case, async: true

  import Bitwise, only: [bsl: 2]

  alias Ampule.Dialect
  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Render
  alias Ampule.Symbol
  alias Ampule.Test.Script

  @limits Limits.new()
  @small Limits.new(compare_parts: 1_000, source_bytes: 1_000)
  @step 2_000

  @long Enum.to_list(1..9_000)
  @short Enum.to_list(1..7_000)

  defp value!(module, function, arguments, limits \\ @limits) do
    case module.call(function, arguments, limits) do
      {:ok, value, _cost} -> value
      {:ok, value} -> value
    end
  end

  defp cost!(module, function, arguments, limits \\ @limits) do
    {:ok, _value, cost} = module.call(function, arguments, limits)
    cost
  end

  describe "a walk through a list" do
    @walks [
      {Library.List, :last, "List.last", []},
      {Library.Enum, :count, "Enum.count", []},
      {Library.Enum, :at, "Enum.at", [8_999]},
      {Library.Enum, :at, "Enum.at", [-1]},
      {Library.Enum, :drop, "Enum.drop", [1]},
      {Library.Enum, :drop, "Enum.drop", [-1]},
      {Library.Enum, :take, "Enum.take", [2]},
      {Library.Enum, :take, "Enum.take", [-2]},
      {Library.Enum, :max, "Enum.max", []},
      {Library.Enum, :min, "Enum.min", []},
      {Library.Enum, :sum, "Enum.sum", []}
    ]

    test "ends where one step can walk no further, and the walk up to there is charged" do
      assert Library.Tools.step(@small) == @step

      for {module, function, name, more} <- @walks do
        assert module.call(function, [@long | more], @small) ==
                 {:error, :too_much_work, [name, @step + 1, @step], @step}
      end
    end

    test "gives what Elixir gives for a list that one step can walk through" do
      short = Enum.to_list(1..700)

      assert value!(Library.List, :last, [short], @small) == 700
      assert value!(Library.Enum, :count, [short], @small) == 700
      assert value!(Library.Enum, :at, [short, 699], @small) == 700
      assert value!(Library.Enum, :at, [short, -1], @small) == 700
      assert value!(Library.Enum, :at, [short, 700], @small) == nil
      assert value!(Library.Enum, :drop, [short, 698], @small) == [699, 700]
      assert value!(Library.Enum, :drop, [short, -698], @small) == [1, 2]
      assert value!(Library.Enum, :take, [short, 2], @small) == [1, 2]
      assert value!(Library.Enum, :take, [short, -2], @small) == [699, 700]
      assert value!(Library.Enum, :max, [short], @small) == 700
      assert value!(Library.Enum, :min, [short], @small) == 1
      assert value!(Library.Enum, :sum, [short], @small) == 245_350
    end

    test "that looks for something ends there as well" do
      assert value!(Library.Enum, :all?, [@long], @small) == true
      assert value!(Library.Enum, :any?, [List.duplicate(nil, 9_000)], @small) == false

      assert Library.Enum.call(:all?, [List.duplicate(1, 17_000)], @small) ==
               {:error, :too_much_work, ["Enum.all?", @step + 1, @step], @step}

      assert Library.Enum.call(:any?, [List.duplicate(nil, 17_000)], @small) ==
               {:error, :too_much_work, ["Enum.any?", @step + 1, @step], @step}

      # What is found is found, however long the list is behind it.
      assert value!(Library.Enum, :all?, [[nil | List.duplicate(1, 17_000)]], @small) == false
      assert value!(Library.Enum, :any?, [[1 | List.duplicate(nil, 17_000)]], @small) == true
    end

    test "for a name ends there as well" do
      long = Enum.map(@long, &{:a, &1})
      short = Enum.map(@short, &{:a, &1})

      for {function, name} <- [
            get: "Keyword.get",
            fetch: "Keyword.fetch",
            has_key?: "Keyword.has_key?"
          ] do
        assert Library.Keyword.call(function, [long, :b], @small) ==
                 {:error, :too_much_work, [name, @step + 1, @step], @step}
      end

      assert value!(Library.Keyword, :get, [short, :b], @small) == nil
      assert value!(Library.Keyword, :fetch, [short, :b], @small) == :error
      assert value!(Library.Keyword, :has_key?, [short, :b], @small) == false
      # The first of the names is found at once.
      assert Library.Keyword.call(:get, [long, :a], @small) == {:ok, 1, 0}
    end

    test "costs what copying a part of it takes" do
      list = Enum.to_list(1..8_000)

      assert cost!(Library.Enum, :take, [list, 4_000]) >= 2_000
      assert cost!(Library.Enum, :drop, [list, -4_000]) >= 2_000
      assert cost!(Library.List, :insert_at, [list, 8_000, 0]) >= 4_000
      assert cost!(Library.List, :delete_at, [list, 7_999]) >= 4_000
      assert cost!(Library.List, :replace_at, [list, 7_999, 0]) >= 4_000
      assert cost!(Library.Enum, :max, [list]) >= 4_000
      assert cost!(Library.Enum, :min, [list]) >= 4_000
    end
  end

  describe "the number of elements of a range" do
    test "is a whole number like any other, and can be too large" do
      top = bsl(1, 1_023)

      assert Library.Enum.call(:count, [-top..top], @limits) == {:error, :number_too_large, []}
      assert value!(Library.Enum, :count, [1..top]) == top
      assert value!(Library.Enum, :count, [1..0//1]) == 0

      context = [dialect: %Dialect{context: [top: :any]}, context: %{top: top}]

      assert Script.error!("Enum.count(-@top..@top)", context).reason == :number_too_large
      assert Script.value!("Enum.count(1..@top)", context) == top
    end
  end

  # A list of 65,536 numbers of 1,024 bits is 10 MB, and it cost what a list of
  # small numbers costs: 60 of them were 606 MB after a million steps.
  describe "the whole numbers that a call makes out of a range" do
    @big bsl(1, 1_020)
    # 16 bytes for an element, and for a number 8 bytes and its own 128.
    @most div(@limits.value_bytes, 16 + 8 + 128)

    test "are held to the size of a value with their bytes" do
      assert @most == 6_898

      for range <- [@big..(@big + @most - 1), -@big..(-@big - @most + 1)//-1] do
        assert {:ok, list, cost} = Library.Enum.call(:to_list, [range], @limits)
        assert list == Enum.to_list(range)
        # A step for every 4 elements, and a step for every 64 bytes of the numbers.
        assert cost == div(@most, 4) + div(@most * 136, 64)
      end

      for range <- [@big..(@big + @most), -@big..(-@big - @most)//-1, 0..@big//bsl(1, 1_007)] do
        assert Library.Enum.call(:to_list, [range], @limits) ==
                 {:error, :list_too_large, [@most, "Enum.to_list", 128]}
      end

      # With the largest numbers that a dialect can allow, a number has 8 KB.
      wide = Limits.new(integer_bits: 65_536)
      huge = bsl(1, 65_535)

      assert {:ok, list, cost} = Library.Enum.call(:to_list, [huge..(huge + 126)], wide)
      assert length(list) == 127
      # Counting a range of such numbers costs a step for every 128 bytes of them.
      assert cost == 31 + div(127 * 8_200, 64) + 64

      assert Library.Enum.call(:to_list, [huge..(huge + 127)], wide) ==
               {:error, :list_too_large, [127, "Enum.to_list", 8_192]}
    end

    test "cost what they cost before when they fit in a word" do
      word = bsl(1, 64) - 1

      for range <- [1..65_536, (word - 65_535)..word, -word..(-word + 65_535)] do
        assert {:ok, list, 16_384} = Library.Enum.call(:to_list, [range], @limits)
        assert length(list) == 65_536
      end

      assert Library.Enum.call(:to_list, [1..65_537], @limits) ==
               {:error, :list_too_large, [65_536, "Enum.to_list"]}

      # The numbers count, and not the last of the range, which none of them reaches.
      range = (word - bsl(1, 56))..(word + 6)//bsl(1, 41)
      assert {:ok, list, 8_192} = Library.Enum.call(:to_list, [range], @limits)
      assert List.last(list) == word

      # A number of 9 bytes is kept in 24.
      assert {:ok, list, cost} = Library.Enum.call(:to_list, [word..(word + 9_999)], @limits)
      assert length(list) == 10_000
      assert cost == 2_500 + div(10_000 * 24, 64)
    end

    test "are counted by a function that makes a part of a range" do
      # The numbers that are made count, and not the ends of the range.
      assert {:ok, list, 15_000} = Library.Enum.call(:take, [1..@big, 60_000], @limits)
      assert length(list) == 60_000

      assert {:ok, list, cost} = Library.Enum.call(:take, [1..@big, -@most], @limits)
      assert list == Enum.to_list((@big - @most + 1)..@big)
      assert cost == div(@most, 4) + div(@most * 136, 64)

      assert Library.Enum.call(:take, [1..@big, -@most - 1], @limits) ==
               {:error, :list_too_large, [@most, "Enum.take", 128]}

      assert {:ok, list, cost} = Library.Enum.call(:drop, [@big..(@big + 9_999), 4_000], @limits)
      assert list == Enum.to_list((@big + 4_000)..(@big + 9_999))
      assert cost == 1_500 + div(6_000 * 136, 64)

      assert Library.Enum.call(:drop, [@big..(@big + 9_999), 3_000], @limits) ==
               {:error, :list_too_large, [@most, "Enum.drop", 128]}
    end

    test "are counted by Enum.zip for all of its ranges together" do
      half = div(@most, 2)
      small = cost!(Library.Enum, :zip, [1..half, 1..half])

      assert {:ok, pairs, cost} =
               Library.Enum.call(:zip, [@big..(@big + half - 1), -@big..@big], @limits)

      assert pairs == Enum.zip(@big..(@big + half - 1), -@big..(-@big + half - 1))
      assert cost == small + div(2 * half * 136, 64)

      assert Library.Enum.call(:zip, [@big..(@big + half), -@big..@big], @limits) ==
               {:error, :list_too_large, [@most, "Enum.zip", 128]}

      # A range of small numbers beside them costs what it cost.
      assert {:ok, pairs, cost} =
               Library.Enum.call(:zip, [@big..(@big + half - 1), 1..@big], @limits)

      assert pairs == Enum.zip(@big..(@big + half - 1), 1..half)
      assert cost == small + div(half * 136, 64)

      assert Library.Enum.call(:zip, [@big..(@big + 9_999), []], @limits) == {:ok, [], 3}
    end

    test "are counted by Enum.with_index when it counts from a large number" do
      list = Enum.to_list(1..@most)
      small = cost!(Library.Enum, :with_index, [list, 5])

      assert {:ok, pairs, cost} = Library.Enum.call(:with_index, [list, @big], @limits)
      assert pairs == Enum.with_index(list, @big)
      assert cost == small + div(@most * 136, 64)

      assert Library.Enum.call(:with_index, [[0 | list], @big], @limits) ==
               {:error, :list_too_large, [@most, "Enum.with_index", 128]}
    end

    test "end a run that asks for more of them, at once and in words" do
      script = "b = #{@big}\nlength(Enum.to_list(b..(b + 65535)))"

      {work, {:error, error, run}} =
        Script.work(fn -> Ampule.run(Script.compile!(script)) end)

      assert error.reason == :list_too_large

      assert error.message ==
               "Enum.to_list makes 6898 whole numbers of 128 bytes at most in one call, " <>
                 "and this would be more"

      assert run.steps < 20
      assert work < 20_000

      for call <- [
            "Enum.map(b..(b + 6898), fn n -> n end)",
            "Enum.find(b..(b + 6898), fn n -> n end)"
          ] do
        assert Script.error!("b = #{@big}\n" <> call).reason == :list_too_large
      end
    end

    test "cost a run that keeps them a step for every 64 bytes at the least" do
      script = """
      def keep(_b, 0, kept), do: length(kept)
      def keep(b, times, kept), do: keep(b, times - 1, [Enum.to_list(b..(b + 6897)) | kept])

      keep(#{@big}, 20, [])
      """

      assert {:done, 20, run} = Ampule.run(Script.compile!(script))
      # 20 lists of 6,898 numbers: 21 MB.
      assert run.steps > div(20 * @most * 152, 64)
    end
  end

  # A number of 65,536 bits has 8 KB. Counting a range of such numbers is a
  # division, which took the BEAM up to 0.85 ms for one step, and putting 64
  # of them in order cost what 64 small numbers cost.
  describe "a function that works on whole numbers of more than 1,024 bits" do
    @wide Limits.new(integer_bits: 65_536)
    # 8,192 bytes, 4,096 bytes and 128 bytes.
    @huge bsl(1, 65_535)
    @half bsl(1, 32_767)
    @plain bsl(1, 1_024) - 1

    test "pays for the division when it makes a list of a range" do
      step = bsl(1, 65_534)

      assert {:ok, list, cost} = Library.Enum.call(:to_list, [0..@huge//step], @wide)
      assert list == [0, step, @huge]
      # The bytes of the numbers, and the division of 8,192 bytes by as many.
      assert cost == div(3 * 8_200, 64) + 64 + 1 + 2

      # A step of one word is divided by in one go through the numbers.
      assert {:ok, [@huge], cost} = Library.Enum.call(:to_list, [@huge..@huge], @wide)
      assert cost == div(8_200, 64) + 64

      # A range inside a list is counted by the function that is given the list.
      assert {:ok, [0, ^step, @huge, 1], cost} =
               Library.Enum.call(:concat, [[0..@huge//step, [1]]], @wide)

      assert cost >= div(3 * 8_200, 64) + 64 + 1 + 2
    end

    test "pays for the division when Enum.zip counts a range" do
      plain = cost!(Library.Enum, :zip, [0..@plain//bsl(1, 1_000), [1]], @wide)

      assert {:ok, [{0, 1}], cost} = Library.Enum.call(:zip, [0..@huge//@half, [1]], @wide)
      assert cost == plain + 64 + 1 + div(8_192 * 4_097, 4_096)
    end

    test "pays for the product and its half when Enum.sum adds up a range" do
      assert {:ok, sum, cost} = Library.Enum.call(:sum, [0..@half], @wide)
      assert sum == div(@half * (@half + 1), 2)
      # Two factors of 4,096 bytes, and a product of 8,192 bytes that is halved.
      assert cost == 32 + div(4_096 * 4_096, 8_192) + 64

      # A range whose sum has 1,024 bits or fewer costs what it cost.
      small = bsl(1, 500)
      assert Library.Enum.call(:sum, [1..small], @wide) == {:ok, div(small * (small + 1), 2), 0}
      assert Library.Enum.call(:sum, [1..@plain], @limits) == {:error, :number_too_large, []}
    end

    test "pays for comparing them when it puts numbers in order" do
      long = for _pair <- 1..32, number <- [@huge, @huge - bsl(1, 64)], do: number
      plain = for _pair <- 1..32, number <- [@plain, @plain - bsl(1, 64)], do: number

      # Two numbers are compared as far as they are the same, like two texts.
      assert Library.Tools.ordered(long) == {:ok, 64 * 8_192}
      assert Library.Tools.ordered(plain) == {:ok, 0}
      assert Library.Tools.ordered([@huge, 1, 2.5, -@huge, @plain]) == {:ok, 2 * 8_192}
      assert Library.Tools.ordered([@huge, "a"]) == {:error, :not_ordered, [@huge, "a"]}
      assert Library.Tools.ordered([1, @huge, :a]) == {:error, :not_ordered, [1, :a]}

      # A step for every 8 bytes, as for texts.
      for function <- [:max, :min] do
        assert cost!(Library.Enum, function, [long], @wide) ==
                 cost!(Library.Enum, function, [plain], @wide) + div(64 * 8_192, 8)
      end

      # A step for every 64 bytes, for each of the 7 times that 64 numbers are
      # compared.
      assert {:ok, sorted, cost} = Library.Enum.call(:sort, [long], @wide)
      assert sorted == Enum.sort(long)
      assert cost == cost!(Library.Enum, :sort, [plain], @wide) + 7 * div(64 * 8_192, 64)
    end

    test "is held to the limit on whole numbers, whatever the limit is" do
      for bits <-
            [1, 7, 8, 9, 59, 60, 61, 63, 64, 65, 72, 100, 1_000, 1_024, 1_025, 4_099] ++
              [65_535, 65_536] do
        limits = Limits.new(integer_bits: bits)
        top = bsl(1, bits)

        for number <- [0, 1, -1, top - 1, 1 - top, div(top, 2)] do
          assert Library.Tools.whole(number, limits) == {:ok, number}
        end

        for number <- [top, -top, top + 1, -top - 1, 2 * top, bsl(top, 8) - 1, -bsl(top, 64)] do
          assert {bits, Library.Tools.whole(number, limits)} ==
                   {bits, {:error, :number_too_large, []}}
        end
      end
    end
  end

  # What the review before version 0.1.0 found in the library.
  describe "work that is done before a call is refused" do
    test "is paid for by Enum.frequencies" do
      # 2,162,688 numbers were walked through and copied twice for no steps.
      assert {:error, :too_much_work, ["Enum.frequencies", work, 562_144], cost} =
               Library.Enum.call(:frequencies, [List.duplicate(1, 200_000)], @limits)

      assert {work, cost} == {1_200_000, 25_000}

      # More keys than a map may have are found out when the map is there.
      assert {:error, :list_too_large, [65_536, "Enum.frequencies"], cost} =
               Library.Enum.call(:frequencies, [Enum.to_list(1..70_000)], @limits)

      assert cost >= 6 * 70_000
    end

    test "is paid for by String.pad_leading and String.pad_trailing" do
      text = String.duplicate("e" <> <<0x301::utf8>>, 1_000)

      for function <- [:pad_leading, :pad_trailing] do
        assert {:error, :value_too_large, [_size, 1_048_576], cost} =
                 Library.String.call(function, [text, 1_100_000, "-"], @limits)

        assert cost == 1_500 + 275_000
      end
    end

    test "is paid for by Regex.replace, which reads its replacement first" do
      script = ~S|Regex.replace(~r/1/, "111", String.duplicate("a", 1000000))|

      assert {:error, :value_too_large, steps, _message} = run!(script)
      # Half a step for every byte of the replacement, and what made it.
      assert steps >= 500_000 + 62_500

      wrong = ~S|Regex.replace(~r/1/, "111", String.duplicate("a", 900000) <> "\\g{x}")|
      assert {:error, :bad_argument, steps, _message} = run!(wrong)
      assert steps >= 450_000 + 56_250
    end

    # A character can have 256 bytes, so the characters alone do not say what
    # a padding costs to make: a step made a kilobyte.
    test "is by the bytes of a padding as well as by its characters" do
      wide = "a" <> String.duplicate(<<0x301::utf8>>, 127)
      assert byte_size(wide) == 255

      for function <- [:pad_leading, :pad_trailing] do
        assert {:ok, text, cost} = Library.String.call(function, ["", 4_112, wide], @limits)
        assert byte_size(text) == 4_112 * 255
        assert cost >= div(byte_size(text), 16)

        assert {:ok, _text, cost} = Library.String.call(function, ["ab", 4_002, "-"], @limits)
        assert cost == 1 + 1_000 + 250
      end
    end

    test "is paid for by Enum.join and Enum.sum" do
      texts = List.duplicate(String.duplicate("a", 100_000), 12)

      assert {:error, :value_too_large, [1_100_000, 1_048_576], cost} =
               Library.Enum.call(:join, [texts], @limits)

      assert cost == 20

      wide = Limits.new(compare_parts: 1_000, source_bytes: 1_000, integer_bits: 4_096)

      assert Library.Enum.call(:sum, [@short], wide) ==
               {:error, :too_much_work, ["Enum.sum", 8_750, @step], 875}
    end

    test "is not done by Float.parse for a number that is too long" do
      long = String.duplicate("1", 1_000_000)

      assert {:error, :bad_argument, ["Float.parse", _needs, ^long]} =
               Library.Float.call(:parse, [long], @limits)

      assert {_float, "x"} =
               value!(Library.Float, :parse, ["0." <> String.duplicate("1", 1_022) <> "x"])

      assert {:error, :bad_argument, _values} =
               Library.Float.call(:parse, [String.duplicate("1", 1_025)], @limits)
    end
  end

  describe "Enum.concat and Enum.flat_map" do
    # Each map is held to one step when it is listed. 21,845 of them were
    # listed in one call, at the work of 8,590,445,246 steps.
    test "look at what listing the maps costs together" do
      map = Map.new(1..8, &{String.duplicate("k", 157) <> to_string(&1), 1})
      {:ok, _pairs, one} = Library.Enum.concat([map], "Enum.concat", @limits)
      assert one > 50

      many = List.duplicate(map, div(4 * @step, one))

      assert {:error, :too_much_work, ["Enum.concat", cost, @step], cost} =
               Library.Enum.concat(many, "Enum.concat", @small)

      # The call ended at the first map behind what one step may cost.
      assert cost in (@step + 1)..(@step + one)

      assert {:ok, pairs, _cost} = Library.Enum.concat(Enum.take(many, 3), "Enum.concat", @small)
      assert length(pairs) == 24
    end

    test "end a run that gives them more" do
      script = """
      map = Map.new(1..500, fn n -> {String.duplicate("k", 1000) <> to_string(n), n} end)
      length(Enum.flat_map(1..40, fn _ -> map end))
      """

      assert {:error, :too_much_work, steps, message} = run!(script)
      assert message =~ "Enum.flat_map is given more than it can work on in one call"
      # Under two steps of the largest kind for the call, and what made the map.
      assert steps < 3 * 562_144

      assert {:error, :too_much_work, _steps, message} =
               run!(
                 String.replace(
                   script,
                   "Enum.flat_map(1..40, fn _ -> map end)",
                   "Enum.concat(List.duplicate(map, 40))"
                 )
               )

      assert message =~ "Enum.concat is given more than it can work on in one call"
    end
  end

  describe "String.split/1" do
    # The BEAM makes a table of the 22 blanks at every call, which takes it
    # 2.6 µs and was free: 1,333 ns for each step of a loop.
    test "pays for getting the blanks ready" do
      assert cost!(Library.String, :split, ["a b"]) >= 128
      assert cost!(Library.String, :split, [""]) >= 128

      assert value!(Library.String, :split, [" a  b\tc" <> <<0x2028::utf8>> <> "d "]) ==
               ~w(a b c d)
    end

    # A megabyte of spaces took up to some 170 ms in a run that holds much, and
    # cost what a megabyte of letters costs.
    test "pays for the whitespace that it finds, a step for every byte" do
      blanks = cost!(Library.String, :split, [""])

      assert cost!(Library.String, :split, ["abcdef"]) == blanks + 3 + 1
      assert cost!(Library.String, :split, ["a    b"]) == blanks + 3 + 2 + 4
      assert cost!(Library.String, :split, [String.duplicate(" ", 1_000)]) == blanks + 500 + 1_000
    end

    test "as String.split/3 pays for what trim: true leaves out" do
      assert cost!(Library.String, :split, ["a,,,b,", ",", []]) == 3 + 5
      assert cost!(Library.String, :split, ["a,,,b,", ",", [trim: true]]) == 3 + 2 + 4
      assert cost!(Library.String, :split, ["a--b--", "--", [trim: true]]) == 3 + 2 + 4
    end

    test "refuses no text for its whitespace, and what the run owes then can be stored" do
      program = Script.compile!(~S|{String.split(String.duplicate(" ", 1048576)), 1}|)

      assert {:paused, :slice, run} =
               Ampule.run(program, steps: 65_600, limits: [run_steps: 5_000_000])

      assert {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, loaded} = Ampule.load(snapshot, program, limits: [run_steps: 5_000_000])
      assert loaded.steps == run.steps
      assert run.steps > 1_500_000
      assert Ampule.Run.kept(loaded) == Ampule.Run.kept(run)
    end
  end

  describe "a text that is not valid UTF-8" do
    # Elixir takes many times as long for a byte that is no character. Such a
    # text made the default budget last 733 ms.
    @through [
      {:length, []},
      {:last, []},
      {:at, [3]},
      {:at, [-1]},
      {:slice, [1, 3]},
      {:slice, [-2, 2]},
      {:slice, [1..2]},
      {:slice, [1..-1//1]},
      {:pad_leading, [2]},
      {:pad_trailing, [2]}
    ]

    test "costs four times as much where its characters are gone through" do
      letters = String.duplicate("ab", 500)
      stray = String.duplicate(<<0xFF>>, 1_000)
      one = String.duplicate("a", 999) <> <<0xFF>>

      for {function, more} <- @through do
        plain = cost!(Library.String, function, [letters | more])
        assert cost!(Library.String, function, [stray | more]) in (4 * plain - 3)..(4 * plain)
        assert cost!(Library.String, function, [one | more]) in (4 * plain - 3)..(4 * plain)
      end
    end

    test "is refused before the work where that is more than one step may do" do
      longest = String.duplicate(<<0xFF>>, 281_072)
      half = binary_part(longest, 0, 140_536)

      assert Library.String.call(:length, [longest], @limits) == {:ok, 281_072, 562_144}
      assert Library.String.call(:at, [half, -1], @limits) == {:ok, <<0xFF>>, 562_144}

      assert Library.String.call(:length, [longest <> "a"], @limits) ==
               {:error, :too_much_work, ["String.length", 562_146, 562_144]}

      assert Library.String.call(:at, [half <> "a", -1], @limits) ==
               {:error, :too_much_work, ["String.at", 562_148, 562_144]}
    end

    test "costs what any text costs where its characters are not gone through" do
      for {function, more} <- [upcase: [], trim: [], contains?: ["x"], starts_with?: ["x"]] do
        assert cost!(Library.String, function, [String.duplicate(<<0xFF>>, 1_000) | more]) ==
                 cost!(Library.String, function, [String.duplicate("a", 1_000) | more])
      end
    end
  end

  describe "Enum.zip" do
    @column Enum.to_list(1..60_000)

    test "counts the walk through every list that it is given" do
      assert {:error, :too_much_work, ["Enum.zip", cost, 562_144], cost} =
               Library.Enum.call(:zip, [List.duplicate(@column, 40)], @limits)

      # 38 lists of 60,000 elements were walked through when it was too much.
      assert cost in 562_145..600_000
    end

    test "walks no list further than the shortest before it" do
      assert {:ok, [first, second], cost} =
               Library.Enum.call(:zip, [[[1, 2] | List.duplicate(@column, 60)]], @limits)

      assert first == Tuple.duplicate(1, 61)
      assert second == Tuple.duplicate(2, 61)
      assert cost < 400

      assert {:ok, rows, cost} =
               Library.Enum.call(:zip, [List.duplicate(@column, 30) ++ [[1, 2]]], @limits)

      assert length(rows) == 2
      assert cost > 30 * 15_000
    end

    test "gives what Elixir gives" do
      lists = [Enum.to_list(1..50), 1..40, %{a: 1, b: 2}, ["x", "y", "z"]]
      plain = [Enum.to_list(1..50), Enum.to_list(1..40), [a: 1, b: 2], ["x", "y", "z"]]

      assert value!(Library.Enum, :zip, [lists]) == Enum.zip(plain)
      assert value!(Library.Enum, :zip, [[[], @column]]) == []
      assert value!(Library.Enum, :zip, [[]]) == []
    end
  end

  describe "a list of texts to look for" do
    @wide [String.duplicate("a", 600), String.duplicate("b", 600)]
    @fits [String.duplicate("a", 512), String.duplicate("b", 512)]

    # The BEAM makes a table of some 2,000 bytes for every byte of such a list,
    # in memory that the limit of a run does not count.
    test "has 1,024 bytes together at the most" do
      for {function, name, more} <- [
            {:split, "String.split", []},
            {:contains?, "String.contains?", []},
            {:replace, "String.replace", ["-"]}
          ] do
        assert {:error, :bad_argument, [^name, needs, @wide]} =
                 Library.String.call(function, ["xaybz", @wide | more], @limits)

        assert needs == "a list of texts that have 1024 bytes together at the most"

        assert {:ok, _value, cost} =
                 Library.String.call(function, ["xaybz", @fits | more], @limits)

        # Making the table is what costs.
        assert cost >= 2 * 1_024
      end
    end

    test "is said to be too long in words" do
      script = ~S|String.split("a b", [String.duplicate("a", 600), String.duplicate("b", 600)])|
      error = Script.error!(script)

      assert error.reason == :bad_argument

      assert error.message =~
               "String.split needs a list of texts that have 1024 bytes together at the most, but this is"
    end

    test "does not hold one text back, however long it is" do
      long = String.duplicate("a", 600) <> String.duplicate("b", 600)

      assert value!(Library.String, :split, ["x" <> long <> "y", long]) == ["x", "y"]
      assert value!(Library.String, :contains?, ["x" <> long <> "y", long]) == true
      assert value!(Library.String, :replace, ["x" <> long <> "y", long, "-"]) == "x-y"
    end

    test "gives what Elixir gives" do
      assert value!(Library.String, :split, ["xaybz", ["a", "b"]]) == ["x", "y", "z"]
      assert value!(Library.String, :contains?, ["xaybz", ["q", "b"]]) == true
      assert value!(Library.String, :contains?, ["xaybz", ["q", "r"]]) == false
      assert value!(Library.String, :contains?, ["xaybz", []]) == false
      assert value!(Library.String, :replace, ["xaybz", ["a", "b"], "-"]) == "x-y-z"
    end
  end

  describe "a list of texts that a text can start or end with" do
    test "is looked at one by one, which is work that has a limit" do
      big = String.duplicate("a", 1_000_000)

      for {function, name} <- [
            starts_with?: "String.starts_with?",
            ends_with?: "String.ends_with?"
          ] do
        assert Library.String.call(function, [big, List.duplicate(big, 100)], @limits) ==
                 {:error, :too_much_work, [name, 12_500_100, 562_144]}

        assert {:ok, true, 500_004} =
                 Library.String.call(function, [big, List.duplicate(big, 4)], @limits)
      end
    end

    test "can be longer than a list to look for inside a text" do
      long = [String.duplicate("a", 600), String.duplicate("b", 600), "x"]

      assert value!(Library.String, :starts_with?, ["xaybz", long]) == true
      assert value!(Library.String, :ends_with?, ["xaybz", long]) == false
    end
  end

  describe "a text of bytes that are no characters" do
    # Texts of every size around the 4,096 bytes that a piece for Elixir has,
    # made of what goes wrong in a text: bytes that start nothing, starts that
    # are not followed, marks that join what is before them.
    @parts [
      "a",
      "b c",
      "é",
      <<0xFF>>,
      "\r\n",
      "e" <> <<0xCC, 0x81>>,
      <<0xE2, 0x82>>,
      "👍🏽",
      <<0xF0, 0x9F>>,
      <<0xCC, 0x81>>,
      "🇳🇱",
      <<0xED, 0xA0, 0x80>>,
      <<0xC0, 0x80>>,
      <<0xE2, 0x80, 0x8D>>
    ]

    defp texts(sizes) do
      :rand.seed(:exsss, {14, 9, 8})

      for size <- sizes, kind <- [:random, :starts, :follows, :mixed, :seldom] do
        made(kind, size)
      end
    end

    defp made(:random, size), do: :rand.bytes(size)
    defp made(:starts, size), do: String.duplicate(<<0xE2>>, size)
    defp made(:follows, size), do: String.duplicate(<<0xBF>>, size)

    defp made(:mixed, size),
      do: for(_ <- 1..max(div(size, 3), 1), into: "", do: Enum.random(@parts))

    defp made(:seldom, size) do
      valid = Enum.filter(@parts, &String.valid?/1)

      for _ <- 1..max(div(size, 3), 1), into: "" do
        if :rand.uniform(500) == 1, do: <<0xFF>>, else: Enum.random(valid)
      end
    end

    test "is turned around, measured and cut as Elixir does it" do
      for text <- texts([0, 1, 2, 7, 300, 4_095, 4_096, 4_097, 9_000, 30_000]),
          function <- [:reverse, :first, :last, :length] do
        assert value!(Library.String, function, [text]) == apply(String, function, [text])
      end
    end

    test "changes its case as Elixir does it" do
      for text <- texts([0, 1, 2, 7, 300, 4_090, 4_095, 4_096, 4_097, 4_100, 9_000, 30_000]),
          function <- [:upcase, :downcase, :capitalize] do
        assert value!(Library.String, function, [text]) == apply(String, function, [text])
      end
    end

    # Elixir takes the byte behind some bytes for a part of them: in "\xC3A"
    # it leaves the A as it is. A long text goes to Elixir in pieces, and a
    # piece ends behind a character where its last 64 bytes have one.
    test "changes its case as Elixir does it where a wrong byte stands before a letter" do
      :rand.seed(:exsss, {2, 7, 1})
      parts = [<<0xC3>>, "A", <<0xC3, 0x80>>, "ab", <<0xD6>>, "Z", <<0xE1, 0xBA>>, "é"]

      for size <- [100, 4_096, 9_000, 30_000], _round <- 1..5 do
        text = for _ <- 1..size, into: "", do: Enum.random(parts)

        for function <- [:upcase, :downcase, :capitalize] do
          assert value!(Library.String, function, [text]) == apply(String, function, [text])
        end
      end
    end

    test "can change the case of a letter behind 64 wrong bytes otherwise than Elixir" do
      text = String.duplicate(<<0xC3>>, 5_000) <> String.duplicate("A", 1_364)
      ours = value!(Library.String, :capitalize, [text])
      theirs = String.capitalize(text)

      # Elixir leaves the first A as it is, and the library does not. Nothing
      # else differs.
      assert ours != theirs
      assert String.downcase(ours, :ascii) == String.downcase(theirs, :ascii)
    end

    test "stays where it is when a text is turned around, as in Elixir" do
      assert value!(Library.String, :reverse, [<<"ab", 0xFF, "cd">>]) == <<"ba", 0xFF, "dc">>
      assert value!(Library.String, :reverse, [<<0xFF, 0xFE, "abc">>]) == <<0xFF, 0xFE, "cba">>
      assert value!(Library.String, :reverse, [<<0xFF, 0xFE>>]) == <<0xFF, 0xFE>>
    end

    test "costs no more to go through than a text of characters" do
      bytes = String.duplicate(<<0x80>>, 100_000)

      # Elixir would look through all of the text for the end of its first
      # character. The library looks at its start.
      assert Library.String.call(:first, [bytes], @limits) == {:ok, <<0x80>>, 1}
      assert Library.String.call(:first, [""], @limits) == {:ok, nil, 1}

      # Elixir turns such a text around in a time that grows with the square of
      # its length: 138,000 of these bytes take it half a second.
      many = String.duplicate(<<0xFF>>, 138_000)
      {micros, result} = :timer.tc(fn -> Library.String.call(:reverse, [many], @limits) end)

      assert result == {:ok, many, 552_000}
      assert micros < 100_000
    end
  end

  describe "a map of 32 entries" do
    # The BEAM keeps a map of up to 32 entries as a row of keys, and a larger
    # one as a tree: at the border it makes the map anew.
    @row Map.new(1..32, &{&1, &1})
    @tree Map.new(1..33, &{&1, &1})

    test "costs a step for each of its keys when it gets one more" do
      assert Library.Map.call(:put, [@row, 33, 33], @limits) == {:ok, @tree, 32}
      assert Library.Map.call(:put_new, [@row, 33, 33], @limits) == {:ok, @tree, 32}
      assert Library.Map.call(:put, [@row, 5, 5], @limits) == {:ok, @row, 0}
      assert Library.Map.call(:put_new, [@row, 5, 0], @limits) == {:ok, @row, 0}
    end

    test "costs a step for each key of the map of 33 that it is made from" do
      assert Library.Map.call(:delete, [@tree, 33], @limits) == {:ok, @row, 33}
      assert Library.Map.call(:delete, [@tree, 99], @limits) == {:ok, @tree, 0}

      larger = Map.new(1..40, &{&1, &1})
      to_row = cost!(Library.Map, :drop, [larger, Enum.to_list(1..10)])
      still_tree = cost!(Library.Map, :drop, [Map.put(larger, 41, 41), Enum.to_list(1..8)])

      assert to_row - still_tree >= 40
    end

    test "is charged by the bytes of its keys when they are long" do
      keys = for number <- 1..33, do: String.duplicate("k", 157) <> to_string(100 + number)
      row = Map.new(Enum.take(keys, 32), &{&1, 1})

      assert cost!(Library.Map, :put, [row, List.last(keys), 1]) == 10 + 32 * 11
      assert cost!(Library.Map, :put, [row, hd(keys), 1]) == 10
    end
  end

  describe "a function that makes a map from many keys" do
    @keys for number <- 1..300, do: String.duplicate("k", 157) <> to_string(100 + number)
    @map Map.new(@keys, &{&1, 1})

    test "asks whether the work fits into one step before it starts" do
      pairs = Enum.map(@keys, &{&1, 1})
      names = Enum.map(@keys, &{%Symbol{name: &1}, 1})

      for {module, function, arguments, name} <- [
            {Library.Map, :new, [pairs], "Map.new"},
            {Library.Map, :take, [@map, @keys], "Map.take"},
            {Library.Map, :drop, [@map, @keys], "Map.drop"},
            {Library.Map, :merge, [@map, @map], "Map.merge"},
            {Library.Enum, :uniq, [@keys ++ @keys], "Enum.uniq"},
            {Library.Internal, :groups, [pairs], "Enum.group_by"},
            {Library.Keyword, :merge, [names, names], "Keyword.merge"}
          ] do
        assert {:error, :too_much_work, [^name, cost, @step]} =
                 module.call(function, arguments, @small)

        assert cost > @step
        assert {:ok, _value, ^cost} = module.call(function, arguments, @limits)
      end

      # Enum.frequencies says so from the number of its elements, before it
      # looks at their keys, and pays for having counted them.
      assert Library.Enum.call(:frequencies, [@keys ++ @keys], @small) ==
               {:error, :too_much_work, ["Enum.frequencies", 3_600, @step], 75}

      assert {:ok, _value, cost} = Library.Enum.call(:frequencies, [@keys ++ @keys], @limits)
      assert cost > 3_600
    end

    test "charges Map.merge for the keys of both maps" do
      one = Map.new(1..1_000, &{&1, 1})
      other = Map.new(500..1_500, &{&1, 2})

      assert Library.Map.call(:merge, [one, other], @limits) ==
               {:ok, Map.merge(one, other), 2_001}

      assert cost!(Library.Map, :merge, [@map, @map]) == 2 * 300 * 11
    end

    test "charges for a look into a map when it is asked for one of its entries" do
      assert {:ok, true, cost} = Library.Enum.call(:member?, [@map, {hd(@keys), 1}], @limits)
      assert cost >= Ampule.Walk.key_cost(hd(@keys), 300)

      assert value!(Library.Enum, :member?, [@map, {hd(@keys), 2}]) == false
      assert value!(Library.Enum, :member?, [@map, hd(@keys)]) == false
    end
  end

  describe "a value that is shown" do
    test "is shown 16 levels deep" do
      lists = Enum.reduce(1..20, [0], fn _level, inner -> [inner] end)
      tuples = Enum.reduce(1..20, {0}, fn _level, inner -> {inner, 1} end)
      maps = Enum.reduce(1..20, %{}, fn _level, inner -> %{a: inner} end)

      assert Render.text(lists, 200) ==
               String.duplicate("[", 16) <> "..." <> String.duplicate("]", 16)

      assert Render.text(tuples, 200) ==
               String.duplicate("{", 16) <> "..." <> String.duplicate(", 1}", 16)

      assert Render.text(maps, 300) ==
               String.duplicate("%{a: ", 16) <> "..." <> String.duplicate("}", 16)

      assert Script.value!("inspect(#{String.duplicate("[", 20)}1#{String.duplicate("]", 20)})") ==
               String.duplicate("[", 16) <> "..." <> String.duplicate("]", 16)

      # 16 levels are shown in full.
      exact = Enum.reduce(1..15, [0], fn _level, inner -> [inner] end)

      assert Render.text(exact, 200) ==
               String.duplicate("[", 16) <> "0" <> String.duplicate("]", 16)
    end

    test "is a list of names with values whatever the names are" do
      assert Render.text([{:"a b", 1}]) == ~S|["a b": 1]|
      assert Render.text([{:"9a", 8}, {:ok, 1}]) == ~S|["9a": 8, ok: 1]|

      assert Render.text([{%Symbol{name: "two words"}, 2}, {:ok, 1}]) ==
               ~S|["two words": 2, ok: 1]|

      assert Render.text([{:a?, 1}, {:a@b, 2}, {:A, 3}, {:"", 4}]) ==
               ~S|[a?: 1, a@b: 2, A: 3, "": 4]|

      # They read as Elixir reads them.
      for text <- [~S|["a b": 1]|, ~S|["9a": 8, ok: 1]|, ~S|[a?: 1, a@b: 2, A: 3, "": 4]|] do
        assert Render.text(elem(Code.eval_string(text), 0)) == text
      end

      # true, false and nil are shown as themselves.
      assert Render.text([{nil, 1}]) == "[{nil, 1}]"
      assert Render.text([{true, 1}, {:ok, 2}]) == "[{true, 1}, {:ok, 2}]"
    end

    test "has the atoms of a small map in the order of their names" do
      # The BEAM has its own in the order in which it came to know them, and
      # before the script atoms.
      map = %{
        :b => 1,
        :a => 2,
        "x" => 3,
        1 => 2,
        2.5 => 1,
        nil => 0,
        :"a b" => 4,
        %Symbol{name: "zz"} => 5,
        %Symbol{name: "aa"} => 6
      }

      assert Render.text(map, 300) ==
               ~S|%{1 => 2, 2.5 => 1, a: 2, :"a b" => 4, aa: 6, b: 1, nil => 0, zz: 5, "x" => 3}|
    end

    test "is looked at no further than it is shown" do
      wide = List.to_tuple(List.duplicate(List.to_tuple(Enum.to_list(1..100_000)), 1_000))
      {micros, text} = :timer.tc(fn -> Render.text(wide, 100) end)

      assert String.starts_with?(text, "{{1, 2, 3, 4")
      assert byte_size(text) < 120
      assert micros < 50_000

      # Lists of names in lists of names: whether a list is one is asked on
      # every level, and that looks at no more of it than can be shown.
      nested =
        Enum.reduce(1..400, [], fn _, inner -> [{:k, inner} | List.duplicate({:k, 1}, 30)] end)

      {micros, text} = :timer.tc(fn -> Render.text(nested, 100) end)

      assert String.starts_with?(text, "[k: [k: [k: ")
      assert micros < 50_000
    end

    test "costs a step for every two bytes of its text" do
      {:done, text, run} = Ampule.run(Script.compile!(~S|inspect(String.duplicate("a", 1000))|))

      assert byte_size(text) > 1_000
      assert run.steps > div(byte_size(text), 2)
    end

    # The 1,000 digits that are shown of a number of 65,536 bits were found by
    # writing all 19,729 of them, which takes 1.6 ms.
    test "costs a step for every four bytes of a long whole number that is cut" do
      limits = Limits.new(integer_bits: 65_536)
      huge = bsl(1, 65_535)

      assert {:ok, text, cost} = Library.Kernel.call(:inspect, [huge], limits)
      assert text == binary_part(Integer.to_string(huge), 0, 1_000) <> "..."
      assert cost == 1 + div(1_000 + div(8_192, 2), 2)

      assert {:ok, _text, cost} = Library.Kernel.call(:inspect, [[1, {huge}]], limits)
      assert cost == 1 + div(1_000 + div(8_192, 2), 2)

      # A number of 1,024 bits has 309 digits, and costs what it cost.
      plain = bsl(1, 1_024) - 1
      assert Library.Kernel.call(:inspect, [plain], limits) == {:ok, "#{plain}", 1 + div(309, 2)}
    end
  end

  describe "a regular expression" do
    @dialect %Dialect{features: Dialect.features()}

    defp run!(script, opts \\ []) do
      opts = Keyword.merge([limits: [run_steps: 100_000_000]], opts)
      Script.summary(Ampule.run(Script.compile!(script, dialect: @dialect), opts))
    end

    test "with counts around nothing is compiled at once" do
      script = ~S|Regex.match?(~r/(?:(?:(?:){1000}){1000}){1000}/, "abc")|

      {micros, result} = :timer.tc(fn -> Ampule.compile(script, @dialect) end)

      assert {:ok, _program} = result
      assert micros < 2_000_000
      assert {:done, true, steps} = run!(script)
      assert steps < 100

      assert {:done, ["aaab"], _steps} =
               run!(~S|Regex.run(~r/(?:(?:(?:a?){10}){10}){10}b/, "aaab")|)
    end

    test "charges a set for the question that it asks about a character" do
      text = ~S|String.duplicate("é", 1000)|

      assert {:done, true, plain} = run!("Regex.match?(~r/^[\\x{100}-\\x{2000}é]+$/u, #{text})")

      assert {:done, true, caseless} =
               run!("Regex.match?(~r/^[\\x{100}-\\x{2000}é]+$/iu, #{text})")

      assert {:done, true, narrow} = run!("Regex.match?(~r/^[a-zé]+$/iu, #{text})")

      # Without regard to case, each range is asked about by its width: 300
      # steps a character for a wide one, and a few for a narrow one.
      assert caseless > 300 * 1_000
      assert caseless > 20 * plain
      assert narrow < 60 * 1_000
    end

    test "charges a search for what it sets up" do
      assert {:done, false, small} = run!(~S|Regex.match?(~r/x/, "")|)
      assert {:done, false, large} = run!(~S|Regex.match?(~r/(?:abcdefghij){400}/, "")|)

      assert large > small + 30
    end

    test "is not given a text to put in that is too long to read in one step" do
      limits = [compare_parts: 100_000, source_bytes: 100_000]
      script = ~S|byte_size(Regex.replace(~r/a/, "a", String.duplicate("b", 500_000)))|

      assert {:error, :too_much_work, steps, message} = run!(script, limits: limits)

      assert message =~
               "that would be the work of 250000 steps, and one call can do the work of 200000"

      # The text was made, and not read.
      assert steps < 100_000
      assert {:done, 500_000, _steps} = run!(script)
    end

    test "splits a text into no more pieces than a list can have" do
      assert {:error, :list_too_large, _steps, _message} =
               run!(~S|length(Regex.split(~r//, String.duplicate("a", 70_000)))|)

      assert {:error, :list_too_large, _steps, _message} =
               run!(~S|length(Regex.split(~r/,/, String.duplicate("a,", 70_000)))|)

      assert {:done, 60_002, _steps} =
               run!(~S|length(Regex.split(~r//, String.duplicate("a", 60_000)))|)
    end
  end
end
