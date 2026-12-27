defmodule Ampule.CommandTest do
  @moduledoc false
  # The commands of a dialect, called from scripts: what a command is handed,
  # what is refused before its body runs, what comes of a body that fails, what
  # it may give back, and what a call costs.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Toolbox
  alias Ampule.Walk

  doctest Ampule.Test.Toolbox

  defp run(source, opts) do
    source
    |> compile!(dialect: Toolbox)
    |> Ampule.run([context: Toolbox.context()] ++ opts)
  end

  defp value(source, opts \\ []) do
    assert {:done, value, _run} = run(source, opts)
    value
  end

  defp error(source, opts \\ []) do
    assert {:error, error, run} = run(source, opts)
    assert run.status == :failed
    error
  end

  defp steps(source, opts \\ []), do: elem(run(source, opts), 2).steps

  describe "a call of a command" do
    for {source, expected} <- [
          {~S|repeat("ab", 3)|, "ababab"},
          {"now()", "2026-12-26"},
          {"add(1, 2)", 3},
          {"add(-1000, 1000)", 0},
          {"scale(1.5, 2)", 3.0},
          {"scale(1.5, 2.5)", 3.75},
          {"flag(true)", :on},
          {"rank(:gold)", 2},
          {"rank(nil)", 0},
          {~S|connect("db", timeout: 5)|, {:ok, "db in 5s"}},
          {~S|connect("db", [])|, {:ok, "db in 30s"}},
          {~S|connect("db", secure: true, timeout: 120)|, {:ok, "db in 120s"}},
          {~S|connect("", secure: true)|, {:error, %Symbol{name: "no_host"}}},
          {"sum([1, 2, 3])", 6},
          {"sum([])", 0},
          {"swap({1, :ok})", {:ok, 1}},
          {~S|describe(%{name: "ada", age: 36, more: 1})|, "ada is 36"},
          {"count_keys(%{a: 1, b: 2})", 2},
          {"echo([1, {2, %{a: 3}}])", [1, {2, %{%Symbol{name: "a"} => 3}}]}
        ] do
      test "#{source} gives #{inspect(expected)}" do
        assert value(unquote(source)) === unquote(Macro.escape(expected))
      end
    end

    test "is written like a call of a function" do
      assert value(~S|repeat "ab", 2|) == "abab"
      assert value(~S{"ab" |> repeat(2)}) == "abab"
      assert value(~S{"ab" |> repeat(2) |> repeat(2)}) == "abababab"
      assert value("add(add(1, 2), add(3, 4))") == 10
      assert value(~S|repeat(now(), add(1, 1))|) == "2026-12-262026-12-26"
    end

    test "stands wherever an expression stands" do
      source = ~S'''
      def stars(n) do
        if n > 3, do: repeat("*", 3), else: repeat("*", n)
      end

      double = fn text -> repeat(text, 2) end

      case connect("db", timeout: 5) do
        {:ok, text} -> [stars(2), stars(9), double.("ab"), "#{flag(true)}", text]
        {:error, reason} -> reason
      end
      '''

      assert value(source) == ["**", "***", "abab", "on", "db in 5s"]
    end

    test "has its arguments worked out from left to right, before it runs" do
      assert value(~S|connect(echo("a"), timeout: same(5))|) == {:ok, "a in 5s"}

      assert {:messages, [{:ran, :echo, ["a"]}, {:ran, :connect, ["a", [timeout: 5]]}]} =
               Process.info(self(), :messages)
    end

    test "runs its body once for every call" do
      assert value(~S|[repeat("a", 1), repeat("b", 2)]|) == ["a", "bb"]
      assert_received {:ran, :repeat, ["a", 1]}
      assert_received {:ran, :repeat, ["b", 2]}
      refute_received {:ran, :repeat, _arguments}
    end

    test "hands over an atom of the vocabulary as an atom, and any other as a script atom" do
      assert value("name_of(:gold)") == {%Symbol{name: "host"}, "gold"}
      assert value("name_of(true)") == {%Symbol{name: "host"}, "true"}
      assert value("name_of(:bronze)") == {%Symbol{name: "script"}, "bronze"}

      assert value("echo(%{gold: :silver, bronze: [:ok]})") ==
               %{:gold => :silver, %Symbol{name: "bronze"} => [:ok]}

      assert_received {:ran, :echo, [%{:gold => :silver, %Symbol{name: "bronze"} => [:ok]}]}
    end

    test "is not a function value, and not a variable" do
      assert diagnostic!("f = now\nf", dialect: Toolbox).hint ==
               "now/0 is a command, and is called as now()"

      assert diagnostic!(~S|repeat("ab")|, dialect: Toolbox).hint == "did you mean repeat/2?"
      assert diagnostic!(~S|repat("ab", 2)|, dialect: Toolbox).hint == "did you mean repeat/2?"
    end

    test "is not there in another dialect" do
      assert diagnostic!("now()").message == "undefined function now/0"
    end

    test "cannot be defined again by a script, and a script can have a function of another arity" do
      assert diagnostic!("def now(), do: 1\nnow()", dialect: Toolbox).message ==
               "now/0 is a command of this dialect, and a function of a script cannot have its name"

      assert diagnostic!("defp add(a, b), do: a - b\nadd(1, 2)", dialect: Toolbox).message ==
               "add/2 is a command of this dialect, and a function of a script cannot have its name"

      assert value("def add(a), do: add(a, 1)\nadd(1)") == 2
    end
  end

  describe "an argument that is not what the command declares" do
    test "is refused before the command runs" do
      assert value(~S|repeat("ab", 3)|) == "ababab"
      assert_received {:ran, :repeat, ["ab", 3]}

      error = error(~S|repeat("ab", 300)|)

      assert error.reason == :bad_argument

      assert error.message ==
               "repeat/2: times must be a whole number from 0 to 100, but this is 300"

      refute_received {:ran, :repeat, _arguments}
    end

    test "is refused whichever argument it is, and the ones before it do not make the command run" do
      assert error(~S|repeat(:ab, 3)|).message ==
               "repeat/2: piece must be a text of at most 100 bytes, but this is :ab"

      assert error(~S|both(echo(1), repeat("a", -1))|).reason == :bad_argument

      assert_received {:ran, :echo, [1]}
      refute_received {:ran, _both_or_repeat, _arguments}
    end

    for {source, message} <- [
          {"add(1, 2.0)", "add/2: b must be a whole number from -1000 to 1000, but this is 2.0"},
          {"add(1001, 2)",
           "add/2: a must be a whole number from -1000 to 1000, but this is 1001"},
          {"scale(1, 2)", "scale/2: x must be a float, but this is 1"},
          {"scale(1.0, 11)",
           "scale/2: by must be a whole number from 1 to 10 or a float, but this is 11"},
          {"flag(nil)", "flag/1: on must be true or false, but this is nil"},
          {"rank(:bronze)", "rank/1: level must be :gold, :silver or nil, but this is :bronze"},
          {~S|name_of("x")|, ~S|name_of/1: thing must be an atom, but this is "x"|},
          {~S|connect("db", timeout: 500)|,
           "connect/2: opts must be of the form [timeout: 1..120, secure: boolean], " <>
             "but this is [timeout: 500]"},
          {~S|connect("db", timeout: 5, timeout: 6)|,
           "connect/2: opts must be of the form [timeout: 1..120, secure: boolean], " <>
             "but this is [timeout: 5, timeout: 6]"},
          {~S|connect("db", retries: 5)|,
           "connect/2: opts must be of the form [timeout: 1..120, secure: boolean], " <>
             "but this is [retries: 5]"},
          {~S|connect("db", %{timeout: 5})|,
           "connect/2: opts must be of the form [timeout: 1..120, secure: boolean], " <>
             "but this is %{timeout: 5}"},
          {"sum([1, 200])", "sum/1: numbers must be of the form [0..100], but this is [1, 200]"},
          {"sum(1)", "sum/1: numbers must be of the form [0..100], but this is 1"},
          {"swap({1, 2, 3})",
           "swap/1: pair must be of the form {any, any}, but this is {1, 2, 3}"},
          {~S|describe(%{name: "ada"})|,
           ~S|describe/1: user must be of the form %{name: text, age: 0..150}, but this is %{name: "ada"}|},
          {~S|describe(%{"name" => "ada", "age" => 3})|,
           "describe/1: user must be of the form %{name: text, age: 0..150}, " <>
             ~S|but this is %{"age" => 3, "name" => "ada"}|},
          {"count_keys([])", "count_keys/1: map must be a map, but this is []"},
          {"heavy(11)", "heavy/1: n must be a whole number from 0 to 10, but this is 11"}
        ] do
      test "#{source} is refused" do
        error = error(unquote(source))
        assert error.reason == :bad_argument
        assert error.message == unquote(message)
        assert error.report.host == nil
      end
    end

    test "shows a large argument in a few words" do
      error =
        error(
          "sum(echo(build(0, [])))\n"
          |> then(
            &("def build(n, list), do: (if n == 500, do: list, else: build(n + 1, [n | list]))\n" <>
                &1)
          )
        )

      assert error.reason == :bad_argument
      assert String.length(error.message) < 200

      assert error.message =~
               "sum/1: numbers must be of the form [0..100], but this is [499, 498, 497"

      assert String.ends_with?(error.message, "...]")
    end

    test "is shown where the call stands, with the calls that led there" do
      source = ~S'''
      def stars(n) do
        repeat("*", n)
      end

      width = 500
      stars(width)
      '''

      error = error(source)

      assert Report.format(error.report, source: source) ==
               ~S'''
               ** (script error) repeat/2: times must be a whole number from 0 to 100, but this is 500
                   script:2:3: in stars/1
                     |
                   2 |   repeat("*", n)
                     |   ^
                   called from the main flow, script:6
                   variables there: n = 500
               '''
               |> String.trim_trailing()
    end
  end

  describe "an argument that a command cannot be handed" do
    test "is one with more parts than a value may have when it leaves a script" do
      error = error("echo([1, 2, 3, 4, 5, 6, 7, 8, 9, 10])", limits: [value_parts: 8])

      assert error.reason == :argument_too_large

      assert error.message ==
               "echo/1: up to value, the arguments have more than 8 parts, " <>
                 "and a command cannot be handed that much"

      refute_received {:ran, :echo, _arguments}
    end

    test "is measured together with the arguments before it" do
      # A list of two numbers has five parts: the list, and for each number the
      # link to it and the number.
      assert value("both([1, 2], [3, 4])", limits: [value_parts: 16]) == [[1, 2], [3, 4]]
      assert_received {:ran, :both, [[1, 2], [3, 4]]}

      assert value("both([1, 2, 3, 4], 5)", limits: [value_parts: 16]) == [[1, 2, 3, 4], 5]
      assert_received {:ran, :both, [[1, 2, 3, 4], 5]}

      error = error("both([1, 2, 3, 4], [5, 6, 7, 8])", limits: [value_parts: 16])

      assert error.message ==
               "both/2: up to right, the arguments have more than 16 parts, " <>
                 "and a command cannot be handed that much"

      refute_received {:ran, :both, _arguments}
    end

    test "is refused after a bounded amount of work, however large it is" do
      # Each round puts the pair into a pair twice: after 60 rounds the value
      # has more parts than could ever be counted, and takes hardly any memory.
      source = ~S'''
      def nest(pair, n) do
        if n == 0, do: pair, else: nest({pair, pair}, n - 1)
      end

      echo(nest({1, 2}, 60))
      '''

      program = compile!(source, dialect: Toolbox)

      {work, outcome} =
        work(fn -> summary(Ampule.run(program, context: Toolbox.context())) end)

      assert {:error, :argument_too_large, steps, report} = outcome
      assert report =~ "echo/1: up to value, the arguments have more than 100000 parts"
      assert steps < 110_000
      assert work < 3_000_000
      refute_received {:ran, :echo, _arguments}
    end

    test "is one with a function in it" do
      error = error("echo(fn x -> x end)")

      assert error.reason == :argument_cannot_leave

      assert error.message ==
               "echo/1: value is #Function<fn/1>, and neither a function nor a regular expression can be handed to a command"

      assert error("both(1, [1, fn x -> x end])").message ==
               "both/2: right is [1, #Function<fn/1>], and neither a function nor a regular expression can be handed to a command"

      refute_received {:ran, _name, _arguments}
    end
  end

  describe "a command that fails" do
    test "ends the run with a report that has a part for the host developer" do
      source = ~S'''
      def greet(name) do
        raises(name)
      end

      greet("no such user")
      '''

      error = error(source)

      assert error.reason == :command_failed
      assert error.message == "the command failed inside the host application"

      assert %{message: "** (ArgumentError) no such user", stack: [frame]} = error.report.host

      assert frame =~
               ~r|^\(ampule [^)]+\) test/support/toolbox.ex:\d+: Ampule.Test.Toolbox.raises/1$|

      # What the script author is shown says where the script was, and nothing
      # of what happened inside the host.
      assert Report.format(error.report) ==
               ~S'''
               ** (script error) the command failed inside the host application
                   script:2:3: in greet/1
                   called from the main flow, script:5
                   variables there: name = "no such user"
               '''
               |> String.trim_trailing()

      # What the host developer is shown has the rest.
      assert Report.format(error.report, host: true) ==
               Report.format(error.report) <>
                 "\n    in the host application: ** (ArgumentError) no such user\n        " <>
                 frame
    end

    test "keeps from the script author what the host raised" do
      error = error("secret()")

      assert error.report.host.message == "** (RuntimeError) the password is hunter2"

      refute error.message =~ "hunter2"
      refute Report.format(error.report) =~ "hunter2"
      refute Report.format(error.report, source: "secret()") =~ "hunter2"
      refute Report.format(error.report, host: false) =~ "hunter2"
      assert Report.format(error.report, host: true) =~ "hunter2"
    end

    test "is caught whether the command raises, throws or exits" do
      assert error("throws({:a, 1})").report.host.message ==
               ~S|** (throw) {%Ampule.Symbol{name: "a"}, 1}|

      assert error("throws(:ok)").report.host.message == "** (throw) :ok"
      assert error("exits(:ok)").report.host.message == "** (exit) :ok"
      assert error("exits(:normal)").reason == :command_failed
      assert error("exits(:kill)").reason == :command_failed
      assert error(~S|exits({:shutdown, "stop"})|).reason == :command_failed

      assert error("no_clause(1)").report.host.message ==
               "** (FunctionClauseError) no function clause matching in " <>
                 "Ampule.Test.Toolbox.only_zero/1"

      assert error(~S|to_number("abc")|).report.host.message =~
               "** (ArgumentError) errors were found at the given arguments"
    end

    test "leaves the process of the run as it was" do
      assert error("exits(:kill)").reason == :command_failed
      assert error("throws(1)").reason == :command_failed
      assert Process.alive?(self())
      assert value("add(1, 2)") == 3
    end

    test "shows the code of the host with the number of the arguments, and not the arguments" do
      error = error(~S|no_clause("a value of the script")|)

      assert [frame] = error.report.host.stack
      assert frame =~ "Ampule.Test.Toolbox.only_zero/1"
      refute inspect(error) =~ "a value of the script"

      error = error(~S|to_number("12 monkeys")|)

      assert [frame] = error.report.host.stack
      assert frame =~ ":erlang.binary_to_integer/1"
      refute inspect(error) =~ "monkeys"

      error = error(~S|[next_number("12 monkeys")]|)

      assert [first, second] = error.report.host.stack
      assert first =~ ":erlang.binary_to_integer/1"
      assert second =~ ~r|test/support/toolbox.ex:\d+: Ampule.Test.Toolbox.next_number/1$|
      refute inspect(error) =~ "monkeys"
    end

    test "shows nothing of the interpreter" do
      for source <- [
            ~S|raises("no")|,
            "throws(1)",
            "exits(1)",
            "no_clause(1)",
            ~S|to_number("x")|
          ] do
        host = error(source).report.host

        assert host.stack != []
        refute Enum.any?(host.stack, &(&1 =~ "Ampule.Machine" or &1 =~ "Ampule.Command"))
        refute Enum.any?(host.stack, &(&1 =~ "ex_unit" or &1 =~ "ExUnit"))
      end
    end

    test "says what was raised in one line of limited length" do
      assert error(~S|raises("one\n  two\n\nthree")|).report.host.message ==
               "** (ArgumentError) one two three"

      long = error(~S|raises(repeat("long ", 100) <> repeat("long ", 100))|).report.host.message

      assert String.length(long) == 303
      assert String.starts_with?(long, "** (ArgumentError) long long long")
      assert String.ends_with?(long, "...")

      thrown =
        error(
          "throws(build(0, []))\n"
          |> then(
            &("def build(n, list), do: (if n == 5_000, do: list, else: build(n + 1, [n | list]))\n" <>
                &1)
          )
        )

      assert String.length(thrown.report.host.message) <= 303
      assert String.starts_with?(thrown.report.host.message, "** (throw) [4999, 4998")
    end

    test "says what was raised without the characters that steer a terminal" do
      # The message of an exception often holds an argument, and a script
      # chose that.
      assert error(~S|raises("a\e[2Jb\u{202E}c\u{9B}31m\x7F")|).report.host.message ==
               "** (ArgumentError) a [2Jb c 31m "
    end

    test "can be paused before and not after" do
      program =
        compile!(~S|x = add(1, 2)
raises("after three steps")|,
          dialect: Toolbox
        )

      assert {:paused, :slice, run} = Ampule.run(program, steps: 3, context: Toolbox.context())
      assert {:error, error, run} = Ampule.continue(run)
      assert error.report.host.message == "** (ArgumentError) after three steps"
      assert run.status == :failed
      assert_raise ArgumentError, fn -> Ampule.continue(run) end
    end
  end

  describe "the result of a command" do
    test "passes the door: an atom outside the vocabulary becomes a script atom" do
      assert value("gives(:other)") == :ok
      assert value("gives(:atom)") == %Symbol{name: "an_atom_that_only_the_host_has"}
      assert value("flag(false)") == :off
      assert value(~S|connect("", [])|) == {:error, %Symbol{name: "no_host"}}
    end

    test "passes the door: a piece of a larger text is copied" do
      assert value("gives(:slice)") == "abcdefgh"
      assert :binary.referenced_byte_size(value("gives(:slice)")) == 8
    end

    for {what, words} <- [
          {"pid", "it holds a process identifier"},
          {"reference", "it holds a reference"},
          {"function", "it holds a function"},
          {"struct", "it holds a struct Date, which the dialect does not expose"},
          {"improper", "it holds a list that does not end in a list"},
          {"bits", "it holds bits that are not whole bytes"},
          {"large", "it is larger than the limits allow"},
          {"number", "it holds a whole number over the limit"}
        ] do
      test "is refused when #{words}" do
        error = error("gives(:#{unquote(what)})")

        assert error.reason == :bad_result

        assert error.message ==
                 "the result of gives/1 cannot be handed to a script: #{unquote(words)}"

        assert error.report.host == %{
                 message: "gives/1 gave a value that a script cannot hold: #{unquote(words)}",
                 stack: []
               }
      end
    end

    test "is refused when it is not what the command declares" do
      error = error("gives(:float)")

      assert error.reason == :bad_result

      assert error.message ==
               "the command gives/1 gave a result that is not what its dialect declares"

      assert error.report.host == %{
               message:
                 "gives/1 is declared to give [any] | {any, any} | atom | integer | text, " <>
                   "and gave 1.5",
               stack: []
             }

      assert Report.format(error.report, host: true) ==
               ~S'''
               ** (script error) the command gives/1 gave a result that is not what its dialect declares
                   script:1:1: in the main flow
                   in the host application: gives/1 is declared to give [any] | {any, any} | atom | integer | text, and gave 1.5
               '''
               |> String.trim_trailing()
    end

    test "is held to the limits of the run, like a value that the script made itself" do
      assert value("add(100, 100)", limits: [integer_bits: 16]) == 200

      assert error("add(1000, 1000)", limits: [integer_bits: 8]).message ==
               "the result of add/2 cannot be handed to a script: " <>
                 "it holds a whole number over the limit"

      assert error(~S|repeat("abcdefgh", 100)|, limits: [value_bytes: 64]).message ==
               "the result of repeat/2 cannot be handed to a script: " <>
                 "it is larger than the limits allow"
    end
  end

  describe "the steps of a call" do
    test "are one for the call, and one for every part of the arguments and of the result" do
      for {written, value} <- [
            {"3", 3},
            {~S|"abc"|, "abc"},
            {"[1, 2, 3]", [1, 2, 3]},
            {"{1, [2, 3]}", {1, [2, 3]}},
            {"%{a: 1, b: [2]}", %{a: 1, b: [2]}},
            {":ok", :ok}
          ] do
        {:ok, parts} = Walk.size(value, 1_000)

        assert steps("x = #{written}\necho(x)") - steps("x = #{written}\nx") == 1 + 2 * parts,
               written
      end
    end

    test "are more by what the command says it costs" do
      assert steps("heavy(3)") - steps("same(3)") == 50
    end

    test "are counted when the call is refused or fails, up to where it got" do
      {:ok, parts} = Walk.size([1, 2, 3], 1_000)

      # Refused for its type, after it was measured.
      assert steps("x = [1, 2, 3]\ncount_keys(x)") - steps("x = [1, 2, 3]\ncount_keys(1)") ==
               parts - 1

      # Failed in its body.
      assert steps("x = [1, 2, 3]\nthrows(x)") - steps("x = [1, 2, 3]\nthrows(1)") == parts - 1
    end

    test "can go over what is left of a slice, which then ends" do
      program = compile!("[heavy(1), heavy(2), heavy(3)]", dialect: Toolbox)
      context = Toolbox.context()

      assert {:done, [1, 2, 3], whole} = Ampule.run(program, context: context)

      assert {:paused, :slice, run} = Ampule.run(program, context: context, steps: 5)
      assert run.steps > 50
      assert {:done, [1, 2, 3], pieces} = in_slices(program, [5], context: context)
      assert pieces.steps == whole.steps
    end

    test "end the run when its budget is used up" do
      assert {:paused, :budget, run} =
               run("[heavy(1), heavy(2), heavy(3)]", limits: [run_steps: 70])

      assert run.steps in 70..130
    end
  end
end
