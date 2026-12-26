defmodule Ampule.LimitsTest do
  use ExUnit.Case, async: true

  alias Ampule.Limits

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
