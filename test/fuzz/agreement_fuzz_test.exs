defmodule Ampule.AgreementFuzzTest do
  @moduledoc false
  # The base language looks like Elixir, so where it has a construct of Elixir it
  # must mean the same. These scripts use only what both have, and have no
  # mistakes of kind in them, so Elixir itself says what each must give.
  #
  # Elixir evaluates the scripts here. That is safe because the test makes them:
  # nothing that a script writer wrote ever reaches Elixir's evaluator.
  #
  # An atom of the script is a script atom here and an atom there, so what Elixir
  # gives goes through the door first, which puts every atom into the form that a
  # script has it in.
  #
  # The scripts call commands of the dialect of the tests. A command is a function
  # of a module, so Elixir calls the same function, and a script must get from a
  # command what Elixir gets from the function.
  #
  # The scripts ask for effects as well. The host of the tests answers each with
  # a function of the request alone, and Elixir calls that function where the
  # script asks the host. So a script that waits, is answered and goes on must
  # give what Elixir gives without ever stopping.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "a script gives what Elixir gives (seed #{seed})" do
      check all source <- Generators.expression(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        assert {:ok, program} = Ampule.compile(source, Toolbox), source

        case {elixir(source), Host.finish(Ampule.run(program, context: Toolbox.context()))} do
          {{:ok, expected}, {:done, value, _run}} ->
            assert {:ok, expected, _parts} = as_a_script_has_it(expected), source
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

  # The commands that the scripts call, as Elixir calls them.
  @commands "import Ampule.Test.Toolbox, " <>
              "only: [keep: 1, count_keys: 1, half: 1, shout: 1, now: 0, flag: 1, swap: 1, " <>
              "parcel: 1, weigh: 1, ticket: 1]\n" <>
              "import Ampule.Test.Host, " <>
              "only: [fetch: 1, ask: 1, pick: 1, pick: 2, notify: 1, checkpoint: 0]\n"

  defp elixir(source) do
    {result, _diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          {value, _binding} = Code.eval_string(@commands <> source)
          {:ok, value}
        rescue
          ArithmeticError -> :arithmetic_error
        end
      end)

    result
  end

  defp as_a_script_has_it(value),
    do: Door.admit(value, Dialect.names(Toolbox.__dialect__()), Limits.new())

  test "the comparison notices a difference" do
    assert elixir("1 + 2") == {:ok, 3}
    assert elixir("[:ok, :busy]") == {:ok, [:ok, :busy]}
    assert as_a_script_has_it([:ok, :busy]) == {:ok, [:ok, %Ampule.Symbol{name: "busy"}], 5}
    assert elixir("div(1, 0)") == :arithmetic_error
    assert elixir("x = 2.0\n1 / (x - 2)") == :arithmetic_error
    assert elixir("keep(flag(true))") == {:ok, :on}
    assert elixir("swap(swap({1, shout(\"a\")}))") == {:ok, {1, "A"}}

    assert elixir(~S|{fetch(:busy), ask("a"), pick(1), pick(1, 3), notify("b"), checkpoint()}|) ==
             {:ok, {:busy, "re: a", 50, 2, :ok, nil}}
  end
end
