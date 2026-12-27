defmodule Ampule.ChoiceCostTest do
  @moduledoc false
  # What choosing a clause costs where the work does not grow with a value but
  # with the text of the script: many parameters, many parts in a guard, many
  # texts in front of each other. The review before version 0.1.0 found each
  # of them at one step for any size, and runs that took 200 times as long as
  # their steps said.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Program

  defp steps(source, opts \\ []) do
    {:done, _value, run} = Ampule.run(compile!(source, opts))
    run.steps
  end

  describe "a clause that is not the one" do
    test "costs a step, and one more for every four parameters" do
      call = fn arity ->
        parameters = Enum.map_join(1..arity, ", ", &"a#{&1}")
        first = Enum.map_join(1..arity, ", ", fn n -> if n == arity, do: ":no", else: "a#{n}" end)
        arguments = Enum.map_join(1..arity, ", ", fn _ -> "1" end)
        one = "def f(#{parameters}), do: 1\nf(#{arguments})"
        two = "def f(#{first}), do: 1\ndef f(#{parameters}), do: 1\nf(#{arguments})"
        steps(two) - steps(one)
      end

      assert Enum.map([1, 2, 3, 4, 7, 8, 16, 255], call) == [1, 1, 1, 2, 2, 3, 5, 64]
    end

    test "is charged for every clause that is tried" do
      clauses = fn count ->
        parameters = Enum.map_join(1..8, ", ", &"a#{&1}")
        failing = for n <- 1..count//1, do: "def f(#{n}, a2, a3, a4, a5, a6, a7, :no), do: a2\n"
        "#{failing}def f(#{parameters}), do: a1\nf(0, 0, 0, 0, 0, 0, 0, 0)"
      end

      assert steps(clauses.(100)) - steps(clauses.(0)) == 300
    end

    test "is charged within what one choice may cost" do
      # 150 clauses of 255 variables and a value that does not match, called in a loop.
      variables = Enum.map_join(1..255, ",", &"v#{&1}")
      failing = Enum.map_join(1001..1150, "\n", &"def f(#{variables},#{&1}), do: v1")
      zeros = Enum.map_join(1..255, ",", fn _ -> "0" end)

      source =
        failing <>
          "\ndef f(#{variables},n), do: n + v1\n" <>
          "def go(0), do: :done\ndef go(n), do: go(f(#{zeros},n) - n - 1 + n)\ngo(3)"

      {:done, _value, run} = Ampule.run(compile!(source))
      # Each call of f tries 150 clauses, at 65 steps each.
      assert run.steps > 3 * 150 * 65
      assert run.steps < 3 * 150 * 65 + 3_000
    end
  end

  describe "a list, a tuple or a range in a guard" do
    test "costs a step, and one more for every four of its parts" do
      guard = fn kind, count ->
        parts = Enum.map_join(1..count//1, ", ", fn _ -> "n" end)

        {written, test} =
          case kind do
            :list -> {"[#{parts}]", "is_list"}
            :tuple -> {"{#{parts}}", "is_tuple"}
          end

        steps("def f(n) when #{test}(#{written}), do: n\nf(1)")
      end

      for kind <- [:list, :tuple] do
        base = guard.(kind, 0)

        assert Enum.map([1, 3, 4, 8, 100, 1_000], &(guard.(kind, &1) - base)) == [
                 0,
                 0,
                 1,
                 2,
                 25,
                 250
               ]
      end
    end

    test "is charged where the guard stands in a case and in a function value" do
      parts = Enum.map_join(1..400, ", ", fn _ -> "n" end)

      for {with_parts, without} <- [
            {"n = 1\ncase n do\n  m when is_list([#{parts}]) -> m\nend",
             "n = 1\ncase n do\n  m when is_list([]) -> m\nend"},
            {"f = fn n when is_list([#{parts}]) -> n end\nf.(1)",
             "f = fn n when is_list([]) -> n end\nf.(1)"}
          ] do
        assert steps(with_parts) - steps(without) == 100
      end
    end
  end

  describe "texts in front of each other in a pattern" do
    test "are one text" do
      chain = ~S|"a" <> "b" <> "" <> "cd" <> rest = "abcdef"| <> "\nrest"
      whole = ~S|"abcd" <> rest = "abcdef"| <> "\nrest"

      assert {:done, "ef", run} = Ampule.run(compile!(chain))
      assert run.steps == steps(whole)

      {nodes, _functions, _layout} = chain |> compile!() |> Program.dump() |> content()

      assert {:match, {:pprefix, "abcd", {:pvar, _slot}}, _value} =
               Enum.find(Tuple.to_list(nodes), &match?({:match, _, _}, &1))

      assert {:done, true, _run} = Ampule.run(compile!(~S|"a" <> "b" <> "c" = "abc"| <> "\ntrue"))

      assert {:error, %{reason: :no_match}, _run} =
               Ampule.run(compile!(~S|"a" <> "b" <> "c" = "abd"|))
    end

    test "cost what one text costs, however many they are" do
      links = fn count -> String.duplicate(~S|"" <> |, count) end
      source = fn count -> "def f(#{links.(count)}rest), do: rest\nf(\"x\")" end

      assert steps(source.(20_000)) == steps(source.(1))
    end

    test "are refused when they are longer together than a text can be" do
      dialect = %Dialect{limits: Ampule.Limits.new(value_bytes: 16)}
      source = ~S|"aaaaaaaaaa" <> "bbbbbbbbbb" <> rest = "x"|

      assert {:error, [diagnostic]} = Ampule.compile(source, dialect)
      assert diagnostic.message == "this text is longer than 16 bytes, the limit for one value"
      assert {:ok, _program} = Ampule.compile(~S|"aaaaaaaa" <> "bbbbbbbb" <> rest = "x"|, dialect)
    end

    test "cost a step each in code that the compiler did not make" do
      # The compiler never puts one of them inside another. Somebody who writes
      # a stored program can.
      program = fn pattern ->
        nodes = {{:lit, "abc"}, {:match, pattern, 0}}
        functions = {{0, [{[], nil, 1}]}}

        debug = %{
          places: {{1, 1}, {1, 1}},
          owners: {0, 0},
          labels: {"the main flow"},
          spaces: {0},
          units: {0},
          slots: %{}
        }

        code = {nodes, functions, {2, 1, [], [], [], []}}
        hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
        body = :erlang.term_to_binary({nil, code, debug, []}, minor_version: 2)
        {:ok, program} = Program.load(<<"AMPP", 1, hash::binary, body::binary>>, %Dialect{})
        program
      end

      nested = fn count ->
        Enum.reduce(1..count//1, {:pprefix, "", :pany}, fn _, rest -> {:pprefix, "", rest} end)
      end

      steps = fn pattern ->
        {:done, "abc", run} = Ampule.run(program.(pattern))
        run.steps
      end

      assert Enum.map([0, 1, 10, 500], &(steps.(nested.(&1)) - steps.(nested.(0)))) == [
               0,
               1,
               10,
               500
             ]
    end
  end

  # A run can make a list of any length, as long as it has the steps and the
  # memory. length/1 and list[key] walk a list in one piece, and took the work of
  # 1,048,579 and 2,097,156 steps in one step for a list of 8,388,608 elements.
  describe "a walk that the language does in one step" do
    @small %Dialect{limits: Ampule.Limits.new(compare_parts: 1_000, source_bytes: 1_000)}

    test "length/1 ends where one step may walk no further" do
      assert value!("length(Enum.to_list(1..16_000))", dialect: @small) == 16_000

      assert steps("length(Enum.to_list(1..16_000))", dialect: @small) -
               steps("length(Enum.to_list(1..8_000))", dialect: @small) >= 1_000

      error = error!("length(Enum.to_list(1..16_001))", dialect: @small)
      assert error.reason == :too_much_work

      assert error.message ==
               "length is given more than it can work on in one call: " <>
                 "that would be the work of 2001 steps, and one call can do the work of 2000"
    end

    test "length/1 in a guard ends the run there, like the same work anywhere else" do
      script = fn count ->
        "list = Enum.to_list(1..#{count})\ncase 1 do\n  n when length(list) > n -> 7\nend"
      end

      assert value!(script.(8_000), dialect: @small) == 7
      assert error!(script.(16_001), dialect: @small).reason == :too_much_work
    end

    test "list[key] ends where one step may walk no further" do
      script = fn count ->
        "list = Enum.map(1..#{count}, fn n -> {:a, n} end)\nlist[:b]"
      end

      assert value!(script.(8_000), dialect: @small) == nil
      error = error!(script.(8_001), dialect: @small)
      assert error.reason == :too_much_work

      assert error.message ==
               "[] is given more than it can work on in one call: " <>
                 "that would be the work of 2001 steps, and one call can do the work of 2000"

      # What is found is found, however long the list is behind it.
      assert value!("list = [{:b, 1} | Enum.map(1..9_000, fn n -> {:a, n} end)]\nlist[:b]",
               dialect: @small
             ) == 1
    end
  end

  defp content(<<"AMPP", 1, _hash::binary-size(32), body::binary>>) do
    {_file, code, _debug, _modules} = :erlang.binary_to_term(body)
    code
  end
end
