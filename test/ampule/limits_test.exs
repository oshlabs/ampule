defmodule Ampule.LimitsTest do
  use ExUnit.Case, async: true

  alias Ampule.Limits
  alias Ampule.Test.Script

  test "the defaults" do
    assert Limits.new() == %Limits{}

    assert Map.from_struct(%Limits{}) == %{
             source_bytes: 262_144,
             run_steps: 1_000_000,
             call_depth: 10_000,
             value_bytes: 1_048_576,
             integer_bits: 1024,
             compare_parts: 300_000,
             value_parts: 100_000
           }
  end

  test "new/1 and merge/2 take a keyword list or limits" do
    limits = Limits.new(call_depth: 5)

    assert limits.call_depth == 5
    assert Limits.new(limits) == limits
    assert Limits.merge(limits, []) == limits

    assert Limits.merge(limits, run_steps: 9, call_depth: 6) == %Limits{
             run_steps: 9,
             call_depth: 6
           }

    assert Limits.merge(limits, %Limits{}) == %Limits{}
    assert Limits.merge(limits, call_depth: 1, call_depth: 2).call_depth == 2
  end

  test "every limit is a whole number above 0" do
    for name <- Map.keys(Map.from_struct(%Limits{})),
        value <- [0, -1, 1.5, nil, "10", :infinity] do
      assert_raise ArgumentError,
                   "the limit #{inspect(name)} must be a whole number above 0, got: #{inspect(value)}",
                   fn -> Limits.new([{name, value}]) end
    end
  end

  test "no limit is above the most that it can be" do
    for name <- Map.keys(Map.from_struct(%Limits{})) do
      most = Limits.ceiling(name)
      assert Map.fetch!(Limits.new([{name, most}]), name) == most

      assert_raise ArgumentError,
                   "the limit #{inspect(name)} is at most #{most}, got: #{most + 1}",
                   fn -> Limits.new([{name, most + 1}]) end
    end

    assert Limits.ceiling(:integer_bits) == 65_536
    assert Limits.ceiling(:run_steps) == 1_000_000_000_000_000
    assert Limits.ceiling(:value_bytes) == Limits.ceiling(:run_steps)
  end

  test "the largest whole number that the limit allows can be made" do
    limits = Limits.new(integer_bits: Limits.ceiling(:integer_bits))

    assert {:done, 2, _run} = Ampule.run(Script.compile!("1 + 1"), limits: limits)
  end

  test "valid?/1 says whether limits are limits" do
    assert Limits.valid?(Limits.new())
    assert Limits.valid?(Limits.new(integer_bits: 65_536, run_steps: 1))

    for {name, value} <- [
          call_depth: 0,
          run_steps: -1,
          value_bytes: 1.5,
          value_parts: nil,
          integer_bits: 65_537,
          compare_parts: 1_000_000_000_000_001,
          source_bytes: "many"
        ] do
      refute Limits.valid?(Map.put(Limits.new(), name, value))
    end

    refute Limits.valid?(run_steps: 5)
    refute Limits.valid?(%{run_steps: 5})
    refute Limits.valid?(nil)
  end

  test "a name that is not a limit is refused" do
    for name <- [:steps, :__struct__, :depth] do
      assert_raise ArgumentError,
                   ~r/^#{inspect(name)} is not a limit\. The limits are :call_depth, /,
                   fn ->
                     Limits.new([{name, 1}])
                   end
    end
  end

  test "anything else is refused" do
    # Through apply/3, because the compiler sees that these calls cannot succeed
    # and says so when they are written out.
    for {arguments, message} <- [
          {[[5]], ~r/^limits are given as a keyword list, got: 5$/},
          {[%{}], ~r/^limits are given as a keyword list or as %Ampule.Limits{}, got: %{}/}
        ] do
      assert_raise ArgumentError, message, fn -> apply(Limits, :new, arguments) end
    end
  end
end
