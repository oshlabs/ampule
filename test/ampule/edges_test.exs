defmodule Ampule.EdgesTest do
  @moduledoc false
  # Places that few scripts reach: the steps of a call that end in the middle
  # of a pattern or of a guard, a guard that fails inside a value that it
  # builds, a state that is too large in each of its parts. The fuzz tests
  # reached none of these lines when milestone 14 looked (design 12.3).
  use ExUnit.Case, async: true

  import Ampule.Test.Script, only: [compile!: 2, in_slices: 2, value!: 1]

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Error
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Symbol
  alias Ampule.Walk

  @limits Limits.new([])

  describe "the steps of a call that end" do
    @patterns """
    def frame(<<len, body::binary-size(len), rest::binary>>), do: {body, rest}
    def frame(_other), do: :short

    def kind(n) when not is_integer(n), do: :other
    def kind(n) when -n > 0, do: :negative
    def kind(n) when {n, 1} == {0, 1} when [n] == [100], do: :special
    def kind(n) when abs(n) > 5 and not (n < 0), do: :large
    def kind(_n), do: :small

    read = fn
      <<"ab", rest::binary>> -> rest
      <<first, _rest::binary>> -> first
    end

    {frame(<<2, "ab", "cd">>), frame("x"), read.("abc"), read.("xyz"),
     kind(-3), kind(0), kind(100), kind(7), kind(2), kind("a")}
    """

    test "in a pattern or in a guard leave a run that goes on to the same result" do
      program = compile!(@patterns, dialect: %Dialect{features: Dialect.features()})
      assert {:done, whole, run} = Ampule.run(program)

      assert {{"ab", "cd"}, %Symbol{name: "short"}, "c", ?x, negative, special, special, large,
              small, other} = whole

      assert [negative, special, large, small, other] ==
               for(name <- ~w(negative special large small other), do: %Symbol{name: name})

      # Every place of the script is where the steps of some call end.
      for steps <- 1..40 do
        assert {:done, ^whole, sliced} = in_slices(program, [steps])
        assert sliced.steps == run.steps
      end
    end

    test "in a comparison of two maps end the comparison" do
      one = Map.new(1..100, &{&1, &1})
      other = Map.new(1..100, &{&1, &1})

      assert {true, left} = Walk.equal(one, other, 1_000, :strict)
      used = 1_000 - left

      # Wherever the count ends: before a key, before a value, between entries.
      for parts <- 1..(used - 1) do
        assert Walk.equal(one, other, parts, :strict) == :over
      end

      assert {true, 0} = Walk.equal(one, other, used, :strict)
    end
  end

  describe "a guard" do
    test "fails where a part of it cannot be worked out" do
      script = """
      choose = fn
        m when m.b.c == 1 -> :field_of_nothing
        m when {m.b, 1} == {1, 1} -> :tuple
        m when [1, m.b] == [1, 1] -> :list
        m when -m.b > 0 -> :sign
        m when m.a in 0..m.b -> :range
        m when is_map(m) -> :none
      end

      choose.(%{a: 1})
      """

      assert value!(script) == %Symbol{name: "none"}
    end

    # A map of 70 names that are long keys (design 9.9), written out.
    @names Enum.map_join(1..70, ", ", &"a_long_name_#{&1}: #{&1}")

    defp steps!(source) do
      assert {:done, _value, run} = Ampule.run(compile!(source, []))
      run.steps
    end

    test "pays for a look with a long name into a large map, found or not" do
      guard = fn name -> "case %{#{@names}} do\n  m when m.#{name} == 0 -> 1\n  _ -> 2\nend" end

      # What a look costs beyond its step: a step for every 16 entries.
      crowd = Walk.key_cost(%Symbol{name: "a_long_name_70"}, 70)
      assert crowd == 4

      short = steps!(guard.("b"))
      assert steps!(guard.("a_long_name_71")) == short + crowd
      # One that is found is compared as well.
      assert steps!(guard.("a_long_name_70")) == short + crowd + 1

      # Outside a guard a name that is not there ends the run, and costs the same.
      assert {:error, %Error{reason: :no_key}, run} =
               Ampule.run(compile!("m = %{#{@names}}\nm.a_long_name_71", []))

      assert {:error, %Error{reason: :no_key}, other} =
               Ampule.run(compile!("m = %{#{@names}}\nm.b", []))

      assert run.steps == other.steps + crowd
    end

    test "after guard, each with a look into a large map, is one piece of work with a limit" do
      # 5,000 names from the host: a look costs 312 steps.
      big = Map.new(1..5_000, &{%Symbol{name: "a_long_name_#{&1}"}, &1})
      dialect = %Dialect{context: [big: :any]}
      limits = [compare_parts: 100, source_bytes: 2_000]

      script = fn count ->
        clauses = Enum.map_join(1..count, "\n", &"  m when m.a_long_name_#{9_000 + &1} -> #{&1}")
        "case @big do\n#{clauses}\n  _ -> 0\nend"
      end

      run = fn count ->
        Ampule.run(compile!(script.(count), dialect: dialect),
          context: %{big: big},
          limits: limits
        )
      end

      # Three guards are within what one choice may cost.
      assert {:done, 0, few} = run.(3)
      assert few.steps > 3 * 312

      # Forty are not: 40 looks of 312 steps are more than the 2,100 of one choice.
      assert {:error, %Error{reason: :comparison_too_large}, many} = run.(40)
      # The run stopped at the limit, and not after forty looks.
      assert many.steps - few.steps < 2_100 + 312
    end
  end

  describe "the work of one choice" do
    @small [compare_parts: 100, source_bytes: 300]

    defp outcome(source, limits, dialect \\ %Dialect{}) do
      case Ampule.run(compile!(source, dialect: dialect), limits: limits) do
        {:done, value, _run} -> value
        {:error, %Error{reason: reason}, _run} -> reason
      end
    end

    test "ends in a pattern of a function without a guard" do
      script = """
      big = Enum.to_list(1..2000)

      same = fn
        ^big -> :same
        _other -> :other
      end

      same.(big)
      """

      assert outcome(script, []) == %Symbol{name: "same"}
      assert outcome(script, @small) == :comparison_too_large

      guarded = String.replace(script, "^big ->", "^big when is_list(big) ->")
      assert outcome(guarded, []) == %Symbol{name: "same"}
      assert outcome(guarded, @small) == :comparison_too_large
    end

    test "ends between the segments of a pattern for bits" do
      # A whole number of 32,768 bits costs 64 steps to read.
      script = """
      case <<0::size(131080)>> do
        <<a::size(32768), b::size(32768), c::size(32768), d::size(32768), e>> -> a + b + c + d + e
      end
      """

      bits = %Dialect{features: Dialect.features()}
      assert outcome(script, [integer_bits: 40_000], bits) == 0

      assert outcome(script, [integer_bits: 40_000, compare_parts: 100, source_bytes: 150], bits) ==
               :comparison_too_large
    end

    test "ends behind a comparison that used all of it" do
      # The comparison of two lists costs by their length. For one length it
      # ends with nothing left, and what stands around it is not worked out.
      script = fn length ->
        """
        big = Enum.to_list(1..#{length})

        case big do
          b when not (b == big and b == big) -> 1
          b when -length(b) > 0 -> 2
          _other -> 3
        end
        """
      end

      ends =
        for length <- 100..140, parts <- 300..303 do
          outcome(script.(length), compare_parts: parts, source_bytes: 200)
        end

      assert Enum.sort(Enum.uniq(ends)) == [3, :comparison_too_large]
      assert Enum.count(ends, &(&1 == 3)) > 50
      assert Enum.count(ends, &(&1 == :comparison_too_large)) > 50
    end
  end

  describe "a run that holds more than it may where it stands" do
    @held [value_parts: 40]

    # The run stops in the middle of the script, after the steps of one call.
    defp stored(source, steps) do
      program = compile!(source, [])
      assert {:paused, :slice, run} = Ampule.run(program, steps: steps, limits: @held)
      Ampule.dump(run)
    end

    defp too_large!(source, steps) do
      assert {:error, %Error{reason: :state_too_large, message: message}} = stored(source, steps)

      assert message ==
               "the run holds more than 40 parts where it stands, so it cannot be stored now"
    end

    test "in its variables cannot be stored" do
      variables = Enum.map_join(1..60, "\n", &"v#{&1} = #{&1}")

      too_large!(
        variables <> "\nloop = fn loop, n -> loop.(loop, n + v1) end\nloop.(loop, 0)",
        200
      )
    end

    test "in the calls that are under way cannot be stored" do
      too_large!("def down(n), do: 1 + down(n - 1)\ndown(100000)", 400)
    end

    test "in one value cannot be stored" do
      source = """
      list = Enum.to_list(1..200)
      loop = fn loop, n -> loop.(loop, n + hd(list)) end
      loop.(loop, 0)
      """

      too_large!(source, 500)
    end

    test "in whole numbers of many bits cannot be stored" do
      source = fn base ->
        """
        def big(n, k), do: (if k == 0, do: n, else: big(n * n, k - 1))
        list = [big(#{base}, 9), big(#{base}, 9), big(#{base}, 9), big(#{base}, 9)]
        loop = fn loop, k -> loop.(loop, k + length(list)) end
        loop.(loop, 0)
        """
      end

      # 3 to the power of 512 has 102 bytes, which are 13 parts: 12 more than
      # a 1 has, four times.
      too_large!(source.(3), 500)

      held = fn base ->
        assert {:paused, :slice, run} =
                 Ampule.run(compile!(source.(base), []), steps: 500, limits: [value_parts: 80])

        Ampule.dump(run)
      end

      assert {:ok, _snapshot} = held.(1)
      assert {:error, %Error{reason: :state_too_large}} = held.(3)
    end

    test "in a text cannot be stored" do
      source = """
      text = String.duplicate("a long text ", 100)
      loop = fn loop, n -> loop.(loop, n + byte_size(text)) end
      loop.(loop, 0)
      """

      too_large!(source, 300)
    end

    test "can be stored when it holds less" do
      source = "loop = fn loop, n -> loop.(loop, n + 1) end\nloop.(loop, 0)"
      assert {:ok, snapshot} = stored(source, 200)
      assert is_binary(snapshot)
    end
  end

  describe "a regular expression" do
    test "with a count that is not one is refused, and says how the character is written" do
      assert Pattern.compile("a{2,x}", "") ==
               {:error,
                {1, "a count is written as {3}, {3,} or {3,5}", "the character is written as \\{"}}

      assert {:ok, pattern} = Pattern.compile("a\\{2,x}", "")
      assert Pattern.run(pattern, "a{2,x}") == {:ok, {0, 6}}
    end

    test "with a count of five digits, a group without a name or a character without a number is refused" do
      long = String.duplicate("n", 33)

      for source <-
            ["a{12345}", "a{2,12345}", "(?<>a)", "(?<#{long}>a)", "(?'#{long}'a)"] ++
              ["\\x{}", "\\x{zz}", "\\x{41", "\\xZ", "\\x4"] do
        assert {:error, {place, message, _hint}} = Pattern.compile(source, "")
        assert is_integer(place) and place >= 0
        assert is_binary(message) and message != ""
      end
    end

    test "takes a name in quotes for a group, and a comment up to the end" do
      assert {:ok, named} = Pattern.compile("(?'year'[0-9]+)-(?P<month>[0-9]+)", "")
      assert {:ok, places} = Pattern.run(named, "on 2026-12")
      assert places != nil

      assert {:ok, commented} = Pattern.compile("a b # and nothing after it", "x")
      assert Pattern.run(commented, "ab") == {:ok, {0, 2}}

      assert {:ok, lines} = Pattern.compile("a # one\nb # two\r\nc", "x")
      assert Pattern.run(lines, "abc") == {:ok, {0, 3}}
    end
  end

  describe "the door" do
    test "has words for each thing that it refuses" do
      for refusal <- [:invalid_symbol, :port, :other, :reference, :function] do
        assert "it holds " <> _what = Door.words(refusal)
      end
    end

    test "refuses a port" do
      port = Port.open({:spawn, "true"}, [])

      assert {:error, :port} = Door.admit([1, {port}], %{}, @limits)
    end
  end
end
