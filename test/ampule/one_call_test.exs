defmodule Ampule.OneCallTest do
  @moduledoc false
  # A run can pause between two steps, and not inside one. So what one step can
  # cost has a limit: a call of 1,000 steps takes 1,000 steps and what its last
  # step costs. These scripts make one step as expensive as they can, by writing
  # the same costly comparison many times into one choice of a clause, or the
  # same long key many times into one map.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Limits

  @dialect %Dialect{features: Dialect.features()}
  @times 1_000

  @build "def build(n, acc), do: (if n == 0, do: acc, else: build(n - 1, [n | acc]))\n"
  @grow "def grow(t, n), do: (if n == 0, do: t, else: grow(t <> t, n - 1))\n"
  @small Enum.map_join(1..40, ", ", &"#{&1} => #{&1}")

  # The most that one step can cost: what choosing a clause can cost, and the
  # one comparison that is under way when that is used up.
  @one_step 2 * Limits.new().compare_parts + Limits.new().source_bytes

  defp times(separator, text), do: Enum.map_join(1..@times, separator, fn _ -> text end)

  # Runs a script in calls of 1,000 steps. Gives how it ended, the most steps
  # that one call took, and the steps of the whole run.
  defp in_calls(source, limits \\ []) do
    program = compile!(source, dialect: @dialect)
    limits = Keyword.merge([run_steps: 1_000_000_000], limits)
    walk(Ampule.run(program, steps: 1_000, limits: limits), 0, 0)
  end

  defp walk({:paused, :slice, run}, before, most),
    do: walk(Ampule.continue(run, steps: 1_000), run.steps, max(most, run.steps - before))

  defp walk({:done, value, run}, before, most),
    do: {{:done, value}, max(most, run.steps - before), run.steps}

  defp walk({:error, error, run}, before, most),
    do: {{:error, error.reason, error.message}, max(most, run.steps - before), run.steps}

  defp straight(source, limits \\ []) do
    program = compile!(source, dialect: @dialect)
    summary(Ampule.run(program, limits: Keyword.merge([run_steps: 1_000_000_000], limits)))
  end

  @together "the patterns and the guards that are tried here go through more than 300000 parts"

  describe "a choice of a clause that walks large values many times" do
    for {name, source} <- [
          {"with length in a guard",
           @build <>
             "def f(x) when " <>
             Enum.map_join(1..@times, " and ", fn _ -> "length(x) > 0" end) <>
             ", do: 1\nx = build(60000, [])\nf(x)"},
          {"with == in a guard",
           @build <>
             "def f(x, y) when " <>
             Enum.map_join(1..@times, " or ", fn _ -> "x == y" end) <>
             ", do: 1\ndef f(_, _), do: 2\nf(build(60000, [0]), build(60000, [1]))"},
          {"with in in a guard",
           @build <>
             "def f(x, y) when " <>
             Enum.map_join(1..@times, " or ", fn _ -> "y in x" end) <>
             ", do: 1\ndef f(_, _), do: 2\nf(build(60000, []), 0)"},
          {"with alternatives of a guard",
           @build <>
             "def f(x, y) when " <>
             Enum.map_join(1..@times, " when ", fn _ -> "x == y" end) <>
             ", do: 1\ndef f(_, _), do: 2\nf(build(60000, [0]), build(60000, [1]))"},
          {"with a pinned variable in every clause of a case",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [1])\ncase y do\n" <>
             Enum.map_join(1..@times, "\n", fn _ -> "  ^x -> 1" end) <> "\n  _ -> 0\nend"},
          {"with a guard in every clause of a function value",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [1])\nf = fn\n" <>
             Enum.map_join(1..@times, "\n", fn _ -> "  a, b when a == b -> 1" end) <>
             "\n  _, _ -> 0\nend\nf.(x, y)"},
          {"with a pinned variable many times in one pattern",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [0])\n{" <>
             Enum.map_join(1..@times, ", ", fn _ -> "^x" end) <>
             "} = {" <> Enum.map_join(1..@times, ", ", fn _ -> "y" end) <> "}\n1"},
          {"with one name many times in one pattern",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [0])\n{" <>
             Enum.map_join(1..@times, ", ", fn _ -> "a" end) <>
             "} = {x, " <> Enum.map_join(2..@times, ", ", fn _ -> "y" end) <> "}\n1"},
          # A key has 1,024 bytes at the most, and a look for it costs 64.
          {"with a long pinned key many times in a pattern of a map",
           @grow <>
             "t = grow(\"0123456789abcdef\", 6)\nm = %{" <>
             @small <>
             ", t => 0}\ncase m do\n  %{" <>
             Enum.map_join(1..9_500, ", ", fn _ -> "^t => _" end) <> "} -> 1\n  _ -> 0\nend"},
          {"with a key of a long text in the guards of clause after clause",
           @grow <>
             Enum.map_join(1..10, "\n", fn _ ->
               "def f(m, t) when " <>
                 Enum.map_join(1..@times, " and ", fn _ -> "is_map_key(m, t)" end) <>
                 " and t == 0, do: 1"
             end) <>
             "\ndef f(_, _), do: 2\nt = grow(\"0123456789abcdef\", 6)\nf(%{" <>
             @small <> ", t => 0}, t)"},
          {"in the else of a with",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [1])\nwith 1 <- y do\n  1\nelse\n" <>
             Enum.map_join(1..@times, "\n", fn _ -> "  ^x -> 1" end) <> "\n  _ -> 0\nend"},
          {"in a step of a with",
           @build <>
             "x = build(60000, [0])\ny = build(60000, [1])\nwith a when " <>
             Enum.map_join(1..@times, " or ", fn _ -> "a == x" end) <> " <- y, do: a"}
        ] do
      test "ends the run, " <> name do
        source = unquote(source)

        assert {{:error, :comparison_too_large, @together}, most, steps} = in_calls(source)
        assert most <= 1_000 + @one_step + 100

        # The run ends at the same step however it is cut into calls.
        assert {:error, :comparison_too_large, ^steps, _report} = straight(source)
      end
    end

    test "is reported at the choice" do
      source =
        @build <>
          "x = build(60000, [0])\ny = build(60000, [1])\ncase y do\n" <>
          times("\n", "  ^x -> 1") <> "\n  _ -> 0\nend"

      error = error!(source, dialect: @dialect, limits: [run_steps: 10_000_000])

      assert error.reason == :comparison_too_large
      assert error.message == @together
      assert error.report.at.line == 4
    end
  end

  describe "a map with a long key that is written many times" do
    for {name, source} <- [
          {"as it is made",
           @grow <>
             "t = grow(\"0123456789abcdef\", 6)\nm = %{" <>
             Enum.map_join(1..9_500, ", ", &"t => #{&1}") <> ", " <> @small <> "}\nmap_size(m)"},
          {"as it is changed",
           @grow <>
             "t = grow(\"0123456789abcdef\", 6)\nm = %{" <>
             @small <>
             ", t => 0}\nm = %{m | " <>
             Enum.map_join(1..9_500, ", ", &"t => #{&1}") <> "}\nmap_size(m)"}
        ] do
      test "ends the run, " <> name do
        source = unquote(source)

        assert {{:error, :comparison_too_large, message}, most, steps} = in_calls(source)

        assert message ==
                 "the keys that are written here are too long to be looked up in one step"

        assert most <= 1_000 + @one_step + 100
        assert {:error, :comparison_too_large, ^steps, _report} = straight(source)
      end
    end

    test "is made when its keys are of an ordinary size" do
      keys = Enum.map_join(1..2_000, ", ", &~s|"key number #{&1}" => #{&1}|)

      assert value!("m = %{#{keys}}\nmap_size(m)") == 2_000
      assert value!(~s|m = %{"a" => 1}\nm = %{m \| #{times(", ", ~s|"a" => 2|)}}\nm["a"]|) == 2
    end
  end

  describe "a choice of a clause that is large and costs little" do
    test "is not held up: a function with 5,000 clauses" do
      clauses = Enum.map_join(1..5_000, "\n", &"def f(#{&1}), do: #{&1}")

      assert {{:done, 5_000}, most, _steps} = in_calls(clauses <> "\nf(5000)")
      assert most < 10_000
    end

    test "is not held up by a low limit for one comparison" do
      clauses = Enum.map_join(1..5_000, "\n", &"def f(x) when x == #{&1}, do: #{&1}")

      assert {{:done, 5_000}, _most, _steps} =
               in_calls(clauses <> "\nf(5000)", compare_parts: 10)

      # And with that limit, a comparison of more parts is refused as before.
      assert {{:error, :comparison_too_large, message}, _most, _steps} =
               in_calls(
                 "def f(x) when x == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], do: 1\n" <>
                   "f([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 0])",
                 compare_parts: 10
               )

      assert message == "this comparison goes through more than 10 parts"
    end

    test "can compare large values a few times" do
      source =
        @build <>
          "x = build(100000, [0])\ny = build(100000, [1])\n" <>
          "case y do\n  ^x -> 1\n  z when z == x -> 2\n  ^y -> 3\nend"

      assert {{:done, 3}, most, _steps} = in_calls(source)
      assert most > 100_000
      assert most <= 1_000 + @one_step + 100
    end
  end

  describe "a number that is read from more bits than the VM reads at once" do
    test "is over the limit for whole numbers, and is not read" do
      source =
        @grow <>
          "t = grow(\"0123456789abcdef\", 16)\ncase t do\n  <<a::size(8388608)>> -> a\n  _ -> 0\nend"

      assert error!(source, dialect: @dialect).reason == :number_too_large

      wide = @grow <> "t = grow(<<0>>, 19)\n<<a::size(4194304)>> = t\na"
      assert error!(wide, dialect: @dialect).reason == :number_too_large

      under = @grow <> "t = grow(<<0>>, 19)\n<<a::size(4194296), b>> = t\n{a, b}"
      assert value!(under, dialect: @dialect) == {0, 0}
    end
  end
end
