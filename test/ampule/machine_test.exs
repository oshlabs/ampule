defmodule Ampule.MachineTest do
  @moduledoc false
  # The machine from the inside. What scripts do is tested through Ampule.run/2.
  # These tests give the machine what no compiler would give it.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Limits
  alias Ampule.Machine

  test "start/1 is the state before the first step" do
    program = compile!("1 + 2")

    assert {:eval, node, env, [], 0} = Machine.start(program.code)
    assert is_integer(node)
    assert env == %{}
  end

  test "run/5 gives what is left of the steps" do
    program = compile!("1 + 2")
    start = Machine.start(program.code)

    assert Machine.run(program.code, %Limits{}, %{}, start, 10) == {:done, 3, 7}

    assert {:paused, {:eval, _, _, _, 0}, 0} =
             Machine.run(program.code, %Limits{}, %{}, start, 2)

    assert {:paused, ^start, 0} = Machine.run(program.code, %Limits{}, %{}, start, 0)
    assert {:paused, ^start, -5} = Machine.run(program.code, %Limits{}, %{}, start, -5)
  end

  test "a function value holds the variables that its body reads, and no others" do
    program = compile!(~S|a = 1
b = "not read"
c = 3
fn x -> x + a + c end|)
    start = Machine.start(program.code)

    assert {:done, %Ampule.Function{arity: 1, env: kept}, _left} =
             Machine.run(program.code, %Limits{}, %{}, start, 100)

    assert Enum.sort(Map.values(kept)) == [1, 3]
  end

  test "a state that the machine did not make ends as an error of fixed size, not as an exception" do
    program = compile!("x = 1\nx + 2")
    big = String.duplicate("x", 100_000)
    {nodes, _functions, _library, _names, _tables} = program.code
    variable = Enum.find_index(Tuple.to_list(nodes), &match?({:var, _slot}, &1))

    for state <- [
          # a node that does not exist
          {:eval, 9_999, %{}, [], 0},
          # a variable that is not there
          {:eval, variable, %{}, [], 0},
          # frames that are not frames
          {:eval, 0, %{}, [:nonsense], 0},
          {:eval, 0, %{}, [{:op2r, 9_999, big}], 0},
          {:eval, 0, %{0 => big}, [{:seq, 0, 99}], 0},
          {:eval, 0, big, [{:match, 0}], 0}
        ] do
      result = Machine.run(program.code, %Limits{}, %{}, state, 100)

      assert {:error, :internal, [], _place, _left} = result
      # Nothing of what the state held is carried out with the error.
      assert match?({:error, :internal, [], nil, 0}, result) or
               :erts_debug.flat_size(result) < 100
    end
  end

  test "a report that cannot be made is a report without a place, not an exception" do
    program = compile!("x = 1\ny = x + 1\ny + nil")
    blind = %{program | debug: %{}}

    {:paused, :slice, run} = Ampule.run(blind, steps: 3)

    assert Ampule.where(run) == %Ampule.Report{
             kind: :paused,
             message: "the steps of this call are used up"
           }

    assert {:error, error, _run} = Ampule.continue(run)
    assert error.reason == :not_numbers
    assert error.message == "arithmetic needs numbers, but this is 2 and nil"
    assert error.report == %Ampule.Report{kind: :error, message: error.message}
  end

  test "a run that fails inside the interpreter is reported as such" do
    program = compile!("x = 1\nx + 2")
    {:paused, :slice, run} = Ampule.run(program, steps: 1)
    broken = %{run | state: {{{:eval, 9_999, %{}, [], 0}, 0}, %{}}}

    assert {:error, error, failed} = Ampule.continue(broken)
    assert error.reason == :internal

    assert error.message ==
             "the interpreter failed. That is a mistake in Ampule, not in the script"

    assert error.report.at == nil
    assert failed.status == :failed
  end
end
