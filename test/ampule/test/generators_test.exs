defmodule Ampule.Test.GeneratorsTest do
  @moduledoc false
  # The fuzz tests are as good as the scripts they are given. These tests hold
  # the generators to what the fuzz tests need from them: every operation of the
  # language, every way a run can end, and scripts that get somewhere.
  use ExUnit.Case, async: true

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Test.Generators

  doctest Ampule.Test.Generators

  # What the compiler can put into a program. An operation that is added to the
  # language is added to the generators and to this list.
  @operations [
    "!",
    "!=",
    "&&",
    "*",
    "+",
    "-",
    "/",
    "<",
    "<=",
    "<>",
    "==",
    ">",
    ">=",
    "a block of statements",
    "a call",
    "a call in tail position",
    "a call of a function value",
    "a call of a function value in tail position",
    "a float",
    "a pattern that is a literal",
    "a pattern that is a variable",
    "a pattern that is _",
    "a text",
    "a text with values in it",
    "a variable",
    "a whole number",
    "and",
    "case",
    "div",
    "fn",
    "if",
    "nil",
    "not",
    "or",
    "pattern = value",
    "rem",
    "the sign +",
    "the sign -",
    "true or false",
    "||"
  ]

  # How a run can end with an error in this part of the language.
  @reasons [
    :call_depth,
    :comparison_too_large,
    :division_by_zero,
    :float_overflow,
    :no_clause,
    :no_function_clause,
    :no_match,
    :not_a_function,
    :not_a_number,
    :not_boolean,
    :not_for_text,
    :not_numbers,
    :not_ordered,
    :not_text,
    :not_whole_numbers,
    :number_too_large,
    :result_cannot_leave,
    :value_too_large,
    :wrong_arity
  ]

  @limits [
    [run_steps: 20_000],
    [run_steps: 5_000, call_depth: 50],
    [run_steps: 30_000, call_depth: 300, value_bytes: 4_096, integer_bits: 128],
    [run_steps: 20_000, value_bytes: 2_000, compare_parts: 30],
    [run_steps: 500, call_depth: 10, value_bytes: 64, integer_bits: 16, compare_parts: 5]
  ]

  describe "script/0" do
    test "gives scripts that compile, with every operation of the language" do
      scripts = Generators.sample(Generators.script(), 200, 1)

      used =
        for source <- scripts, operation <- operations(compile!(source)), uniq: true do
          operation
        end

      assert Enum.sort(used) == Enum.sort(@operations)
    end

    test "gives scripts that end in every way a run can end" do
      ends =
        for source <- Generators.sample(Generators.script(), 400, 1), limits <- @limits do
          case Ampule.run(compile!(source), limits: limits) do
            {:done, _value, _run} -> :done
            {:paused, :budget, _run} -> :paused
            {:error, error, _run} -> error.reason
          end
        end

      counts = Enum.frequencies(ends)

      assert Enum.sort(Map.keys(counts) -- [:done, :paused]) == @reasons

      # A generator whose scripts all fail at their first operation tests little.
      # About one in six of these runs ends well, and about one in eight is still
      # running when its steps are used up.
      assert counts.done > length(ends) / 10
      assert counts.paused > length(ends) / 15
    end
  end

  describe "expression/0" do
    test "gives scripts without mistakes of kind" do
      scripts = Generators.sample(Generators.expression(), 300, 2)

      ends =
        for source <- scripts do
          case Ampule.run(compile!(source)) do
            {:done, _value, _run} -> :done
            {:error, error, _run} -> error.reason
          end
        end

      assert Enum.uniq(ends) -- [:done, :division_by_zero, :float_overflow] == []
      assert Enum.count(ends, &(&1 == :done)) > 200
    end

    test "uses every operation that needs no function of the script" do
      used =
        for source <- Generators.sample(Generators.expression(), 300, 2),
            operation <- operations(compile!(source)),
            uniq: true do
          operation
        end

      assert @operations -- used == [
               "a call",
               "a call in tail position",
               "a call of a function value in tail position"
             ]
    end
  end

  describe "noise/0 and damaged/0" do
    test "give texts that are mostly refused, each for a reason" do
      for generator <- [Generators.noise(), Generators.damaged()] do
        texts = Generators.sample(generator, 300, 3)
        assert Enum.all?(texts, &is_binary/1)

        messages =
          for text <- texts, {:error, [diagnostic]} <- [Ampule.compile(text, %Dialect{})] do
            diagnostic.message
          end

        assert length(messages) > 200
        assert length(Enum.uniq(messages)) > 25
        assert "the script is not valid UTF-8 text" in messages
      end
    end

    test "most damaged scripts do not compile" do
      damaged = Generators.sample(Generators.damaged(), 50, 4)
      assert Enum.count(damaged, &match?({:ok, _program}, Ampule.compile(&1, %Dialect{}))) < 25
    end
  end

  describe "limits/0 and slices/0" do
    test "give limits that Ampule.Limits takes, and the ones these tests run with" do
      limits = Generators.sample(Generators.limits(), 100, 5)

      assert Enum.sort(Enum.uniq(limits)) == Enum.sort(@limits)
      assert Enum.all?(limits, &match?(%Limits{}, Limits.new(&1)))
    end

    test "give steps for one call or more" do
      for slices <- Generators.sample(Generators.slices(), 100, 6) do
        assert slices != []
        assert Enum.all?(slices, &(is_integer(&1) and &1 > 0))
      end
    end
  end

  describe "sample/3" do
    test "gives the same values for the same seed, and others for another" do
      assert Generators.sample(Generators.script(), 5, 7) ==
               Generators.sample(Generators.script(), 5, 7)

      assert Generators.sample(Generators.script(), 5, 7) !=
               Generators.sample(Generators.script(), 5, 8)

      assert length(Generators.sample(Generators.noise(), 12, 7)) == 12
    end
  end

  defp compile!(source) do
    case Ampule.compile(source, %Dialect{}) do
      {:ok, program} -> program
      {:error, [diagnostic]} -> flunk(Ampule.Diagnostic.format(diagnostic) <> "\n\n" <> source)
    end
  end

  # The operations in the code of a program, in words.
  defp operations(program) do
    {nodes, _functions, _main} = program.code

    for node <- Tuple.to_list(nodes), operation <- words(node), uniq: true, do: operation
  end

  defp words({:lit, value}) when is_integer(value), do: ["a whole number"]
  defp words({:lit, value}) when is_float(value), do: ["a float"]
  defp words({:lit, value}) when is_binary(value), do: ["a text"]
  defp words({:lit, value}) when is_boolean(value), do: ["true or false"]
  defp words({:lit, nil}), do: ["nil"]
  defp words({:var, _slot}), do: ["a variable"]
  defp words({:match, pattern, _value}), do: ["pattern = value", pattern(pattern)]
  defp words({:seq, _nodes}), do: ["a block of statements"]
  defp words({:if, _condition, _then, _otherwise}), do: ["if"]

  defp words({:case, _subject, clauses}),
    do: ["case" | for({pattern, _guard, _body} <- clauses, do: pattern(pattern))]

  defp words({:op1, :-, _operand}), do: ["the sign -"]
  defp words({:op1, :+, _operand}), do: ["the sign +"]
  defp words({:op1, operator, _operand}), do: [Atom.to_string(operator)]
  defp words({:op2, operator, _left, _right}), do: [Atom.to_string(operator)]
  defp words({:and, _left, _right}), do: ["and"]
  defp words({:or, _left, _right}), do: ["or"]
  defp words({:andalso, _left, _right}), do: ["&&"]
  defp words({:orelse, _left, _right}), do: ["||"]
  defp words({:interp, _parts}), do: ["a text with values in it"]
  defp words({:call, _function, _arguments, false}), do: ["a call"]
  defp words({:call, _function, _arguments, true}), do: ["a call in tail position"]
  defp words({:apply, _function, _arguments, false}), do: ["a call of a function value"]

  defp words({:apply, _function, _arguments, true}),
    do: ["a call of a function value in tail position"]

  defp words({:fn, _function, _arity, _kept}), do: ["fn"]

  defp pattern(:pany), do: "a pattern that is _"
  defp pattern({:pvar, _slot}), do: "a pattern that is a variable"
  defp pattern({:plit, _value}), do: "a pattern that is a literal"
end
