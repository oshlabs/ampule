defmodule AmpuleTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Run
  alias Ampule.Test.Docs

  doctest Ampule
  doctest Ampule.Diagnostic
  doctest Ampule.Dialect
  doctest Ampule.Error
  doctest Ampule.Limits
  doctest Ampule.Program
  doctest Ampule.Report
  doctest Ampule.Request
  doctest Ampule.Run
  doctest Ampule.Run.Details
  doctest Ampule.Run.Details.Mark

  # The misuse tests call through apply/3: the compiler sees that the calls cannot
  # succeed, and says so when they are written out.
  defp misuse(function, args), do: apply(Ampule, function, args)

  describe "compile/3" do
    test "gives a program" do
      assert {:ok, %Program{} = program} = Ampule.compile("1 + 2", %Dialect{})
      assert program.file == nil
      assert program.warnings == []
      assert program.format == 1
      assert program.dialect == %Dialect{}
    end

    test "gives the first thing that is wrong as a list of one diagnostic" do
      assert {:error, [%Diagnostic{} = diagnostic]} = Ampule.compile("a + b +", %Dialect{})
      assert diagnostic.message == "syntax error: the text ends where more is expected"

      assert {:error, [%Diagnostic{message: "undefined variable a"}]} =
               Ampule.compile("a + b", %Dialect{})
    end

    test "file: names the script in diagnostics and reports" do
      assert {:error, [diagnostic]} = Ampule.compile("x", %Dialect{}, file: "main.amp")
      assert diagnostic.file == "main.amp"

      assert {:ok, program} = Ampule.compile("1 + nil", %Dialect{}, file: "main.amp")
      assert program.file == "main.amp"
      assert {:error, error, _run} = Ampule.run(program)
      assert error.report.at.file == "main.amp"
    end

    test "limits: changes limits of the dialect for this program" do
      dialect = %Dialect{limits: Limits.new(call_depth: 7, integer_bits: 64)}

      assert {:ok, program} = Ampule.compile("1", dialect, limits: [integer_bits: 32])
      assert program.dialect.limits.call_depth == 7
      assert program.dialect.limits.integer_bits == 32

      assert {:ok, program} = Ampule.compile("1", dialect, limits: Limits.new(run_steps: 5))
      assert program.dialect.limits == Limits.new(run_steps: 5)
    end

    test "raises for what is not a dialect" do
      assert_raise ArgumentError, ~r/^String is not a dialect: it has no __dialect__\/0$/, fn ->
        misuse(:compile, ["1", String])
      end

      assert_raise ArgumentError, ~r/^NoSuchModule is not a dialect/, fn ->
        misuse(:compile, ["1", NoSuchModule])
      end

      assert_raise ArgumentError, ~r/^a dialect is a module that uses Ampule.Dialect/, fn ->
        misuse(:compile, ["1", %{}])
      end

      assert_raise ArgumentError, ~r/^a dialect is a module that uses Ampule.Dialect/, fn ->
        misuse(:compile, ["1", nil])
      end

      assert_raise ArgumentError,
                   ~r/^:loops is not a feature. The features are :if, :case, /,
                   fn ->
                     misuse(:compile, ["1", %Dialect{features: [:if, :loops]}])
                   end
    end

    test "raises for an option that does not exist or has the wrong kind of value" do
      assert_raise ArgumentError, ~r/unknown keys \[:path\]/, fn ->
        misuse(:compile, ["1", %Dialect{}, [path: "x"]])
      end

      assert_raise ArgumentError, "the option :file takes a name as text, got: :main", fn ->
        misuse(:compile, ["1", %Dialect{}, [file: :main]])
      end

      assert_raise ArgumentError, ~r/^:steps is not a limit\. The limits are /, fn ->
        misuse(:compile, ["1", %Dialect{}, [limits: [steps: 1]]])
      end

      assert_raise ArgumentError, ~r/^the limit :run_steps must be a whole number above 0/, fn ->
        misuse(:compile, ["1", %Dialect{}, [limits: [run_steps: -1]]])
      end
    end

    test "any number of runs can use one program" do
      program = compile!("def f(n), do: (if n == 0, do: 0, else: 1 + f(n - 1))\nf(50)")

      results =
        1..20
        |> Task.async_stream(fn _ -> summary(Ampule.run(program)) end)
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.uniq(results) == [{:done, 50, 559}]
    end
  end

  describe "run/2" do
    test "gives the result and the run" do
      assert {:done, 3, %Run{} = run} = Ampule.run(compile!("1 + 2"))
      assert run.status == :done
      assert run.steps == 4
      assert run.limits == %Limits{}
      assert %Program{} = run.program
    end

    test "limits: changes limits of the program for this run" do
      program = compile!("1 + 2", limits: [call_depth: 7])

      assert {:done, 3, run} = Ampule.run(program, limits: [run_steps: 100])
      assert run.limits.call_depth == 7
      assert run.limits.run_steps == 100
    end

    test "raises for an option that does not exist or has the wrong kind of value" do
      program = compile!("1 + 2")

      assert_raise ArgumentError, ~r/unknown keys \[:budget\]/, fn ->
        misuse(:run, [program, [budget: 1]])
      end

      for steps <- [0, -5, 1.5, "10", :all] do
        assert_raise ArgumentError,
                     "the option :steps takes a whole number above 0, got: #{inspect(steps)}",
                     fn -> misuse(:run, [program, [steps: steps]]) end
      end

      assert_raise ArgumentError, ~r/^:steps is not a limit/, fn ->
        misuse(:run, [program, [limits: [steps: 1]]])
      end
    end
  end

  describe "continue/2" do
    test "raises for a run that has ended" do
      {:done, 3, done} = Ampule.run(compile!("1 + 2"))
      {:error, _error, failed} = Ampule.run(compile!("1 + nil"))

      assert_raise ArgumentError,
                   "continue is for a run that is paused, and this run has ended",
                   fn ->
                     misuse(:continue, [done])
                   end

      assert_raise ArgumentError,
                   "continue is for a run that is paused, and this run has failed",
                   fn ->
                     misuse(:continue, [failed, [steps: 5]])
                   end
    end

    test "raises for an option that does not exist or has the wrong kind of value" do
      {:paused, :slice, run} = Ampule.run(compile!("1 + 2"), steps: 1)

      assert_raise ArgumentError, ~r/unknown keys \[:limits\]/, fn ->
        misuse(:continue, [run, [limits: []]])
      end

      assert_raise ArgumentError, "the option :steps takes a whole number above 0, got: 0", fn ->
        misuse(:continue, [run, [steps: 0]])
      end
    end
  end

  describe "grant/2" do
    test "adds to the budget and changes nothing else" do
      {:paused, :slice, run} = Ampule.run(compile!("1 + 2"), steps: 1)
      granted = Ampule.grant(run, steps: 10)

      assert granted.limits.run_steps == run.limits.run_steps + 10
      assert %{granted | limits: run.limits} == run
    end

    test "raises without a number of steps above 0" do
      {:paused, :slice, run} = Ampule.run(compile!("1 + 2"), steps: 1)

      for opts <- [[], [steps: 0], [steps: -1], [steps: 2.5], [steps: nil]] do
        assert_raise ArgumentError,
                     ~r/^grant\/2 needs steps: with a whole number above 0, /,
                     fn ->
                       misuse(:grant, [run, opts])
                     end
      end

      assert_raise ArgumentError, ~r/unknown keys \[:run_steps\]/, fn ->
        misuse(:grant, [run, [run_steps: 5]])
      end
    end

    test "raises for a run that has ended" do
      {:done, 3, done} = Ampule.run(compile!("1 + 2"))

      assert_raise ArgumentError,
                   "grant is for a run that can go on, and this run has ended",
                   fn ->
                     misuse(:grant, [done, [steps: 5]])
                   end
    end
  end

  describe "where/1" do
    test "says where a paused run will go on" do
      source = "x = 1\ny = x + 1\ny * 2"
      {:paused, :slice, run} = Ampule.run(compile!(source, file: "w.amp"), steps: 4)

      assert %Report{kind: :paused} = report = Ampule.where(run)
      assert report.message == "the steps of this call are used up"
      assert report.at == %{file: "w.amp", module: nil, line: 2, column: 7, in: "the main flow"}
      assert report.stack == []
      assert report.variables == [{"x", "1"}]
    end

    test "gives the report of the error for a run that failed" do
      {:error, error, run} = Ampule.run(compile!("1 + nil"))
      assert Ampule.where(run) == error.report
    end

    test "says that a run has ended" do
      {:done, 3, run} = Ampule.run(compile!("1 + 2"))

      assert Ampule.where(run) == %Report{kind: :done, message: "the run has ended"}
      assert Report.format(Ampule.where(run)) == "the run has ended"
    end

    test "does not change what the run does" do
      program = compile!("def f(n), do: (if n == 0, do: 0, else: 1 + f(n - 1))\nf(30)")
      {:paused, :slice, run} = Ampule.run(program, steps: 100)

      _report = Ampule.where(run)
      assert summary(Ampule.continue(run)) == summary(Ampule.run(program))
    end
  end

  describe "the documentation shows what the code gives" do
    test "for the report of an error" do
      source = "def count(n) do\n  1 + count(n + 1)\nend\n\ncount(\"one\")\n"
      {:error, error, _run} = Ampule.run(compile!(source, file: "count.amp"))

      assert Docs.shown?(Report, Report.format(error.report, source: source))
    end

    test "for a report with the line of the script" do
      source = "price = 100\nprice <> \" euro\""
      {:error, error, _run} = Ampule.run(compile!(source))

      assert Docs.shown?(Report, Report.format(error.report, source: source))
    end

    test "for a diagnostic" do
      diagnostic = diagnostic!("total = 1\ntotl + 1", file: "sum.amp")
      assert Docs.shown?(Diagnostic, Diagnostic.format(diagnostic))
    end

    test "for a paused run" do
      source =
        "def count(n, limit) do\n  if n < limit, do: count(n + 1, limit), else: n\nend\n\ncount(0, 1_000_000)\n"

      {:paused, :slice, run} = Ampule.run(compile!(source, file: "count.amp"), steps: 3_000)

      assert Docs.shown?(Ampule, Report.format(Ampule.where(run), source: source))
    end

    test "and notices text that is not shown" do
      refute Docs.shown?(Report, "** (script error) something that is in no documentation")
    end
  end
end
