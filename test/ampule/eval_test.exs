defmodule Ampule.EvalTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias Ampule.Dialect
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Toolbox

  describe "eval/2" do
    test "gives the value of a script" do
      assert Ampule.eval("1 + 2") == {:ok, 3}
      assert Ampule.eval("def double(n), do: n * 2\ndouble(21)") == {:ok, 42}
      assert Ampule.eval(":made_up") == {:ok, %Symbol{name: "made_up"}}
    end

    test "without a dialect, has the context that it is given" do
      assert Ampule.eval("@price * @count", context: %{price: 5, count: 3}) == {:ok, 15}
      assert Ampule.eval("@price * @count", context: [price: 5, count: 3]) == {:ok, 15}
      assert Ampule.eval(~S|"#{@name}!"|, context: %{name: "ada"}) == {:ok, "ada!"}

      assert Ampule.eval("@tags", context: %{tags: [:ok, :new]}) ==
               {:ok, [:ok, %Symbol{name: "new"}]}

      assert {:error, [diagnostic]} = Ampule.eval("@prize", context: %{price: 5})
      assert diagnostic.message == "the context of this dialect has no @prize"
      assert diagnostic.hint == "did you mean @price?"

      assert {:error, [diagnostic]} = Ampule.eval("@price")

      assert diagnostic.message ==
               "this dialect has no context, so there is nothing to read with @price"
    end

    test "with a dialect, has its commands and its context" do
      assert Ampule.eval("repeat(@user, 2)", dialect: Toolbox, context: Toolbox.context()) ==
               {:ok, "adaada"}

      assert Ampule.eval("@price + 1",
               dialect: %Dialect{context: [price: :float]},
               context: %{price: 1.5}
             ) ==
               {:ok, 2.5}

      assert_raise ArgumentError, ~r/^the context needs a value for :user/, fn ->
        Ampule.eval("1", dialect: Toolbox)
      end
    end

    test "gives the diagnostics of a script that does not compile" do
      assert {:error, [diagnostic]} = Ampule.eval("1 +", file: "price.amp")

      assert diagnostic.file == "price.amp"
      assert diagnostic.message == "syntax error: the text ends where more is expected"

      assert {:error, [diagnostic]} = Ampule.eval("x + 1")
      assert diagnostic.message == "undefined variable x"
    end

    test "gives the error of a run that fails" do
      assert {:error, %Ampule.Error{} = error} = Ampule.eval("1 / 0", file: "price.amp")

      assert error.reason == :division_by_zero

      assert Report.format(error.report) ==
               "** (script error) 1 cannot be divided by zero\n    price.amp:1:3: in the main flow"

      assert {:error, %Ampule.Error{reason: :bad_context}} =
               Ampule.eval("@a", context: %{a: self()})

      assert {:error, %Ampule.Error{reason: :command_failed} = error} =
               Ampule.eval(~S|raises("no")|, dialect: Toolbox, context: Toolbox.context())

      assert error.report.host.message == "** (ArgumentError) no"
    end

    test "gives an error for a script that uses up its steps, with the place it had reached" do
      source = "def count(n), do: count(n + 1)\ncount(0)"

      assert {:error, %Ampule.Error{} = error} = Ampule.eval(source, limits: [run_steps: 100])

      assert error.reason == :out_of_steps
      assert error.message == "the script used up the 100 steps of its run"

      assert Report.format(error.report) =~
               ~r/^\*\* \(script error\) the script used up the 100 steps of its run\n    script:1:\d+: in count\/1\n    called from the main flow, script:2\n    variables there: n = \d+$/
    end

    test "takes the limits of the dialect, and the ones it is given over those" do
      dialect = %Dialect{limits: Ampule.Limits.new(run_steps: 50)}
      source = "def count(n), do: count(n + 1)\ncount(0)"

      assert {:error, %Ampule.Error{message: "the script used up the 50 steps of its run"}} =
               Ampule.eval(source, dialect: dialect)

      assert {:error, %Ampule.Error{message: "the script used up the 70 steps of its run"}} =
               Ampule.eval(source, dialect: dialect, limits: [run_steps: 70])
    end

    test "refuses options that it does not have" do
      assert_raise ArgumentError, ~r/unknown keys \[:steps\]/, fn ->
        Ampule.eval("1", steps: 5)
      end

      assert_raise ArgumentError, ~r/^a dialect is a module/, fn ->
        Ampule.eval("1", dialect: 5)
      end

      assert_raise ArgumentError, ~r/^limits are given as/, fn -> Ampule.eval("1", limits: 5) end

      assert_raise ArgumentError, "the option :context takes a map or a keyword list", fn ->
        Ampule.eval("1", context: 5)
      end

      assert_raise ArgumentError,
                   ~S|the names of the context are atoms, as in %{price: 5}, got: "price"|,
                   fn -> Ampule.eval("1", context: %{"price" => 5}) end
    end
  end
end
