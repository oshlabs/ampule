defmodule Ampule.InspectTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Function
  alias Ampule.Program
  alias Ampule.Run
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Mark

  test "a run is shown by its status and its steps" do
    program = compile!("def f(n), do: f(n + 1)\nf(0)")
    {:paused, :slice, paused} = Ampule.run(program, steps: 50)
    {:done, 3, done} = Ampule.run(compile!("1 + 2"))
    {:error, _error, failed} = Ampule.run(compile!("1 + nil"))

    assert inspect(paused) == "#Ampule.Run<paused, 50 steps>"
    assert inspect(done) == "#Ampule.Run<done, 4 steps>"
    assert inspect(failed) == "#Ampule.Run<failed, 3 steps>"
  end

  test "no option makes a run show the values of the script" do
    source = ~S(secret = "0123456789") <> "\ndef f(s, n), do: f(s, n + 1)\nf(secret, 0)"
    {:paused, :slice, run} = Ampule.run(compile!(source), steps: 50)

    for opts <- [
          [],
          [limit: :infinity],
          [structs: true],
          [printable_limit: :infinity, pretty: true]
        ] do
      refute inspect(run, opts) =~ "0123456789"
      assert inspect(run, opts) == "#Ampule.Run<paused, 50 steps>"
      assert inspect({:paused, [run]}, opts) =~ "#Ampule.Run<paused, 50 steps>"
    end
  end

  test "the details of a run are shown without the values that they hold" do
    source = ~S(secret = "0123456789") <> "\ndef f(n), do: f(n + 1)\nx = f(0)\n{x, secret}"
    {:paused, :slice, run} = Ampule.run(compile!(source), steps: 50)
    {:ok, details} = Ampule.details(run)
    {:ok, one} = Ampule.details(run, calls: 1)

    for opts <- [[], [limit: :infinity], [structs: true], [printable_limit: :infinity]] do
      assert inspect(details, opts) == "#Ampule.Run.Details<paused, 2 calls>"
      assert inspect(one, opts) == "#Ampule.Run.Details<paused, 2 calls>"
    end

    {:paused, :slice, run} = Ampule.run(compile!("1 + 2 + 3"), steps: 1)
    {:ok, details} = Ampule.details(run)
    assert inspect(details) == "#Ampule.Run.Details<paused, 1 call>"

    source = ~S(secret = "0123456789") <> "\nsecret + 1"
    {:error, _error, run} = Ampule.run(compile!(source), keep_failed: true)
    {:ok, details} = Ampule.details(run)
    assert details.failed_on == ["0123456789", 1]

    for opts <- [[], [limit: :infinity], [structs: true], [printable_limit: :infinity]] do
      assert inspect(details, opts) == "#Ampule.Run.Details<failed, 1 call>"
      refute inspect(run, opts) =~ "0123456789"
    end

    mark = %Mark{kind: :too_large, text: "0123456789"}
    assert inspect(mark, limit: :infinity) == "#Ampule.Run.Details.Mark<too_large>"
  end

  test "a program is shown by its file and the start of its hash" do
    named = compile!("1 + 2", file: "sum.amp")
    unnamed = compile!("1 + 2")
    <<start::binary-size(4), _rest::binary>> = named.hash
    hex = Base.encode16(start, case: :lower)

    assert inspect(named) == "#Ampule.Program<sum.amp #{hex}>"
    assert inspect(unnamed) == "#Ampule.Program<#{hex}>"

    assert inspect(compile!("1", file: String.duplicate("long/", 100))) =~
             ~r/^#Ampule.Program<(long\/){12} [0-9a-f]{8}>$/
  end

  test "a function value is shown without what it keeps" do
    function = %Function{index: 1, arity: 2, env: %{0 => "0123456789"}}

    assert inspect(function) == "#Function<fn/2>"
    assert inspect(function, limit: :infinity) == "#Function<fn/2>"
  end

  test "a struct that was put together wrongly is still shown, and briefly" do
    assert inspect(struct(Run, status: "odd", steps: nil)) == "#Ampule.Run<>"
    assert inspect(struct(Program, hash: nil)) == "#Ampule.Program<>"
    assert inspect(struct(Function, arity: "two")) == "#Function<>"
    assert inspect(struct(Details, calls: nil)) == "#Ampule.Run.Details<>"
    assert inspect(struct(Mark, kind: "odd")) == "#Ampule.Run.Details.Mark<>"
  end
end
