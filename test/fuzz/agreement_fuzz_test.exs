defmodule Ampule.AgreementFuzzTest do
  @moduledoc false
  # The base language looks like Elixir, so where it has a construct of Elixir it
  # must mean the same. These scripts use only what both have, and have no
  # mistakes of kind in them, so Elixir itself says what each must give.
  #
  # Elixir evaluates the scripts here. That is safe because the test makes them:
  # nothing that a script writer wrote ever reaches Elixir's evaluator.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Dialect
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Script

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "a script gives what Elixir gives (seed #{seed})" do
      check all source <- Generators.expression(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        assert {:ok, program} = Ampule.compile(source, %Dialect{}), source

        case {elixir(source), Ampule.run(program)} do
          {{:ok, expected}, {:done, value, _run}} ->
            assert value === expected, source

          {:arithmetic_error, {:error, error, _run}} ->
            assert error.reason in [:division_by_zero, :float_overflow], source

          # Elixir has no limit for whole numbers. A script that reaches the
          # limit here cannot be compared.
          {_any, {:error, %{reason: :number_too_large}, _run}} ->
            :ok

          {expected, outcome} ->
            flunk(
              "Elixir gives #{inspect(expected)}, and the script " <>
                inspect(Script.summary(outcome)) <> ":\n\n" <> source
            )
        end
      end
    end
  end

  defp elixir(source) do
    {result, _diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          {value, _binding} = Code.eval_string(source)
          {:ok, value}
        rescue
          ArithmeticError -> :arithmetic_error
        end
      end)

    result
  end

  test "the comparison notices a difference" do
    assert elixir("1 + 2") == {:ok, 3}
    assert elixir("div(1, 0)") == :arithmetic_error
    assert elixir("x = 2.0\n1 / (x - 2)") == :arithmetic_error
  end
end
