defmodule Ampule.EffectTest do
  @moduledoc false
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Error
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Symbol
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  doctest Ampule.Test.Host

  @context Toolbox.context()

  # Compiles a module with the given body, and gives the module.
  defp declare(body) do
    name = "Ampule.EffectTest.Declared#{System.unique_integer([:positive])}"

    {{:module, module, _binary, _result}, _binding} =
      Code.eval_string("defmodule #{name} do\n#{body}\nend", [], file: "declared.ex")

    module
  end

  # What the compiler says about a module that it refuses, and the line.
  defp refused(body) do
    error = assert_raise CompileError, fn -> declare(body) end
    {error.description, error.line}
  end

  # Starts a script in the dialect of the tests.
  defp start(source, opts \\ []) do
    source
    |> compile!(dialect: Toolbox, file: "t.amp")
    |> Ampule.run([context: @context] ++ opts)
  end

  # Calls a function of Ampule in a way that its spec does not allow.
  defp misuse(function, arguments), do: apply(Ampule, function, arguments)

  describe "defeffect" do
    test "puts the effect into the description of the dialect" do
      effects = Toolbox.__dialect__().effects

      assert Enum.map(effects, & &1.name) == [:ask, :pick, :notify, :review, :checkpoint, :fetch]

      assert Enum.find(effects, &(&1.name == :ask)) == %{
               name: :ask,
               params: [question: {:text, 100}],
               defaults: [],
               result: {:text, 200},
               quota: nil,
               savepoint: false,
               doc: "Asks the host a question."
             }

      assert %{
               params: [to: {:text, 50}, message: {:text, 500}],
               defaults: [message: "hello"],
               result: {:literal, :ok},
               quota: 3,
               savepoint: false
             } = Enum.find(effects, &(&1.name == :notify))

      assert %{defaults: [group: "editors"], savepoint: true, quota: nil} =
               Enum.find(effects, &(&1.name == :review))

      assert %{params: [], result: {:literal, nil}, savepoint: true} =
               Enum.find(effects, &(&1.name == :checkpoint))
    end

    test "leaves no function behind, and takes its doc with it" do
      refute function_exported?(Toolbox, :ask, 1)
      refute function_exported?(Toolbox, :notify, 2)

      module =
        declare("""
        use Ampule.Dialect
        @doc "Waits for a key."
        defeffect key() :: text
        defcommand plain() :: nil, do: nil
        """)

      assert [%{name: :key, doc: "Waits for a key."}] = module.__dialect__().effects
      assert [%{name: :plain, doc: nil}] = module.__dialect__().commands
    end

    test "has the atoms of its types in the vocabulary" do
      module =
        declare("""
        use Ampule.Dialect
        defeffect ring(target :: text, mode :: :loud | :silent \\\\ :loud) :: :answered | {:failed, :busy | :timeout}
        """)

      assert module.__dialect__().vocabulary == [
               :answered,
               :busy,
               :failed,
               :loud,
               :silent,
               :timeout
             ]

      assert {:waiting, %Request{args: ["ada", :loud]}, run} =
               ~S|ring("ada")| |> compile!(dialect: module) |> Ampule.run()

      assert {:done, {:failed, :busy}, _run} = Ampule.resume(run, {:failed, :busy})
    end

    test "can be called with each number of arguments that its defaults allow" do
      asks = Dialect.asks(Toolbox.__dialect__())

      assert Enum.sort(Map.keys(asks)) == [
               {"ask", 1},
               {"checkpoint", 0},
               {"fetch", 1},
               {"notify", 1},
               {"notify", 2},
               {"pick", 1},
               {"pick", 2},
               {"review", 1},
               {"review", 2}
             ]

      assert {:notify, [to: {:text, 50}, message: {:text, 500}], ["hello"], {:literal, :ok},
              false, "notify/2"} = asks[{"notify", 1}]

      assert {:notify, _params, [], _answer, false, "notify/2"} = asks[{"notify", 2}]
      assert Dialect.quotas(Toolbox.__dialect__()) == %{notify: 3}
    end

    test "is in the names that the formatter leaves without parentheses" do
      locals = Dialect.locals_without_parens(Toolbox)

      for local <- [ask: 1, pick: 1, pick: 2, notify: 1, notify: 2, checkpoint: 0, repeat: 2] do
        assert local in locals
      end
    end

    test "is described in the reference" do
      reference = Dialect.reference(Toolbox)
      [_before, rest] = String.split(reference, "## Effects\n\n", parts: 2)
      [effects, _after] = String.split(rest, "\n\n## Events", parts: 2)

      assert effects ==
               String.trim_trailing(~S"""
               A script calls an effect like a function. The script then waits until the host application has done it, and the call gives what the host answers.

               ### `ask(question :: text(max: 100)) :: text(max: 200)`

               Asks the host a question.

               ### `pick(low :: -1000..1000, high :: -1000..1000 \\ 100) :: integer`

               Asks the host for a number between two others.

               ### `notify(to :: text(max: 50), message :: text(max: 500) \\ "hello") :: :ok`

               Tells somebody something. One run can do this three times.

               One run of a script can ask for it 3 times.

               ### `review(document :: map, group :: text(max: 64) \\ "editors") :: {:approved, text} | {:rejected, text}`

               Lets a person look at a document. A run is stored while it waits here.

               A whole number inside `document` has no range.

               ### `checkpoint() :: nil`

               A place to store the run.

               ### `fetch(what :: any) :: any`

               Hands anything to the host, and takes anything back.

               A whole number inside `what` has no range.
               """)

      refute Dialect.reference(%Dialect{}) =~ "## Effects"
    end

    for {declaration, message} <- [
          {~S|defeffect ask(question :: text)|,
           "ask/1: an effect says what the host answers, as in defeffect ask(...) :: :ok"},
          {~S|defeffect ask|,
           "ask/0: an effect says what the host answers, as in defeffect ask(...) :: :ok"},
          {~S|defeffect 5|,
           "an effect is declared with its name, its parameters and the answer of the host, " <>
             "as in defeffect notify(to :: text, message :: text) :: :ok"},
          {~S|defeffect ask(question) :: text|,
           "ask/1: give question a type, as in question :: text. A parameter that takes anything says so with any"},
          {~S|defeffect pick(low :: integer) :: integer|,
           "pick/1: give a range for low, for example 0..10_000"},
          {~S|defeffect ask(question :: string) :: text|,
           "ask/1: question: string is not a type of a signature. Write text"},
          {~S|defeffect ask(question :: text) :: string|,
           "ask/1: the answer: string is not a type of a signature. Write text"},
          {~S|defeffect ask(a :: text, a :: text) :: text|,
           "ask/2: two parameters have the same name"},
          {~S|defeffect ask(a :: text \\ "x", b :: text) :: text|,
           "ask/2: the parameters with a default are the last ones"},
          {~S|defeffect ask(a :: text \\ String.upcase("x")) :: text|,
           ~S|ask/1: the default of a is a value that is written out, as in a :: text \\ ""|},
          {~S|defeffect ask(a :: text \\ 5) :: text|,
           "ask/1: a must be a text, and its default is 5"},
          {~S|defeffect ask(a :: text(max: 3) \\ "four") :: text|,
           ~S|ask/1: a must be a text of at most 3 bytes, and its default is "four"|},
          {~S|defeffect ask(a :: 0..9 \\ 10) :: text|,
           "ask/1: a must be a whole number from 0 to 9, and its default is 10"},
          {~S|defeffect if(a :: text) :: text|,
           "an effect cannot have the name if, which is a word of the language"},
          {~S|defeffect ask() :: text, cost: 5|,
           "ask/0: the options of an effect are quota: with a whole number above 0 and savepoint: with true or false"},
          {~S|defeffect ask() :: text, quota: 0|,
           "ask/0: quota: takes a whole number above 0, as in quota: 50"},
          {~S|defeffect ask() :: text, quota: 1.5|,
           "ask/0: quota: takes a whole number above 0, as in quota: 50"},
          {~S|defeffect ask() :: text, savepoint: :yes|, "ask/0: savepoint: takes true or false"},
          {"defeffect ask() :: text\ndefeffect other() :: text\ndefeffect ask() :: nil",
           "the effect ask/0 is declared twice"},
          {~S|defeffect ask(a :: text, b :: text \\ "") :: text| <>
             "\ndefeffect other() :: text\ndefeffect ask(a :: text) :: nil",
           "the effect ask/1 is declared twice"},
          {"defcommand ask() :: text, do: \"\"\ndefeffect other() :: text\ndefeffect ask() :: nil",
           "ask/0 is declared as a command and as an effect"},
          {"defeffect ask() :: text\ndefeffect other() :: text\ndefcommand ask() :: nil, do: nil",
           "ask/0 is declared as a command and as an effect"}
        ] do
      test "refuses #{declaration}" do
        assert {message, line} = refused("use Ampule.Dialect\n#{unquote(declaration)}")
        assert message == unquote(message)
        assert line in [3, 5]
      end
    end

    test "takes a command and an effect of one name with different numbers of arguments" do
      module =
        declare("""
        use Ampule.Dialect
        defcommand ask() :: text, do: "nobody"
        defeffect ask(question :: text) :: text
        """)

      assert {:waiting, %Request{effect: :ask, args: ["nobody"]}, _run} =
               "ask(ask())" |> compile!(dialect: module) |> Ampule.run()
    end
  end

  describe "a description written by hand" do
    test "can have effects" do
      dialect = %Dialect{
        effects: [
          %{
            name: :ring,
            params: [target: {:text, 64}, seconds: {:integer, 1, 120}],
            defaults: [seconds: 20],
            result: {:literal, :answered},
            quota: 2,
            savepoint: false,
            doc: nil
          }
        ]
      }

      assert Dialect.fetch!(dialect) == dialect
      assert Dialect.names(dialect)["answered"] == :answered

      assert {:waiting, %Request{effect: :ring, args: ["ada", 20]}, run} =
               ~S|ring("ada")| |> compile!(dialect: dialect) |> Ampule.run()

      assert run.quotas == %{ring: 2}
      assert {:done, :answered, _run} = Ampule.resume(run, :answered)
    end

    for {change, message} <- [
          {quote(do: :ring),
           "effects: is a list of effects, as the declaration defeffect makes them"},
          {quote(do: [%{name: :ring}]),
           "effects: is a list of effects, as the declaration defeffect makes them"},
          {quote(
             do: [
               %{
                 name: :ring,
                 params: [seconds: {:integer, 1, 120}],
                 defaults: [seconds: 500],
                 result: :any,
                 quota: nil,
                 savepoint: false,
                 doc: nil
               }
             ]
           ), "ring/1: seconds must be a whole number from 1 to 120, and its default is 500"}
        ] do
      test "is refused with the effects #{Macro.to_string(change)}" do
        {effects, _binding} = Code.eval_quoted(unquote(Macro.escape(change)))

        assert_raise ArgumentError, unquote(message), fn ->
          Ampule.compile("1", %Dialect{effects: effects})
        end
      end
    end
  end

  describe "a script that calls an effect" do
    test "waits, and the host gets a request" do
      assert {:waiting, request, run} = start(~S|ask("who?")|)

      assert request == %Request{id: 1, effect: :ask, args: ["who?"], savepoint: false}
      assert %Run{status: :waiting, request: ^request, effects: %{ask: 1}} = run
      assert inspect(run) == "#Ampule.Run<waiting, #{run.steps} steps>"
    end

    test "gets the answer as the value of the call" do
      assert {:waiting, _request, run} = start(~S|"it is " <> ask("who?") <> "!"|)
      assert {:done, "it is ada!", done} = Ampule.resume(run, "ada")
      assert %Run{status: :done, request: nil, effects: %{ask: 1}} = done
    end

    test "numbers its requests, and counts them by effect" do
      source = ~S"""
      a = ask("one")
      n = pick(1, 9)
      b = ask("two")
      {a, n, b}
      """

      assert {:waiting, %Request{id: 1, effect: :ask, args: ["one"]}, run} = start(source)

      assert {:waiting, %Request{id: 2, effect: :pick, args: [1, 9]}, run} =
               Ampule.resume(run, "x")

      assert {:waiting, %Request{id: 3, effect: :ask, args: ["two"]}, run} = Ampule.resume(run, 5)
      assert run.effects == %{ask: 2, pick: 1}
      assert {:done, {"x", 5, "y"}, run} = Ampule.resume(run, "y")
      assert run.effects == %{ask: 2, pick: 1}
    end

    test "gets the defaults for the arguments that it leaves out" do
      assert {:waiting, %Request{args: [2, 100]}, _run} = start("pick(2)")
      assert {:waiting, %Request{args: [2, 7]}, _run} = start("pick(2, 7)")
      assert {:waiting, %Request{args: ["ada", "hello"]}, _run} = start(~S|notify("ada")|)

      assert {:waiting, %Request{args: [%{%Symbol{name: "pages"} => 3}, "editors"]}, _run} =
               start("review(%{pages: 3})")
    end

    test "says at which effects a run is stored" do
      assert {:waiting, %Request{effect: :review, savepoint: true}, _run} = start("review(%{})")

      assert {:waiting, %Request{effect: :checkpoint, args: [], savepoint: true}, _run} =
               start("checkpoint()")

      assert {:waiting, %Request{effect: :ask, savepoint: false}, _run} = start(~S|ask("x")|)
    end

    test "can call it wherever a call can stand" do
      source = ~S"""
      def double(n), do: pick(n, n) * 2

      def all(list, done) do
        case list do
          [] -> done
          [first | rest] -> all(rest, done ++ [double(first)])
        end
      end

      add = fn a -> a + pick(10, 10) end
      numbers = all([1, 2, 3], [])
      total = if pick(0, 2) == 1, do: add.(pick(5, 5)), else: 0
      %{numbers: numbers, total: total, text: "#{ask("a")}-#{ask("b")}", pair: {pick(7, 7), [fetch(:x) | fetch([])]}}
      """

      assert {:done, value, run} = source |> start() |> Ampule.drive(&Host.reply/1)

      assert value == %{
               %Symbol{name: "numbers"} => [2, 4, 6],
               %Symbol{name: "total"} => 15,
               %Symbol{name: "text"} => "re: a-re: b",
               %Symbol{name: "pair"} => {7, [%Symbol{name: "x"}]}
             }

      assert run.effects == %{pick: 7, ask: 2, fetch: 2}
    end

    test "has its arguments worked out from left to right, before the request" do
      assert {:waiting, %Request{id: 1, effect: :ask, args: ["1"]}, run} =
               start(~S|notify(ask("1"), ask("2"))|)

      assert {:waiting, %Request{id: 2, effect: :ask, args: ["2"]}, run} = Ampule.resume(run, "a")

      assert {:waiting, %Request{id: 3, effect: :notify, args: ["a", "b"]}, run} =
               Ampule.resume(run, "b")

      assert {:done, :ok, _run} = Ampule.resume(run, :ok)
    end

    test "can call it in a loop that goes on without end, in memory that does not grow" do
      source = ~S"""
      def loop(n) do
        fetch(n)
        loop(n + 1)
      end

      loop(0)
      """

      outcome =
        Enum.reduce(1..2_000, start(source, limits: [call_depth: 5]), fn index, outcome ->
          assert {:waiting, %Request{id: ^index, args: [n]}, run} = outcome
          assert n == index - 1
          Ampule.resume(run, nil)
        end)

      assert {:waiting, %Request{id: 2_001}, run} = outcome
      assert Report.format(Ampule.where(run)) =~ "t.amp:2:3: in loop/1\n"
    end

    for {source, message, hint} <- [
          {~S|ask("a", "b")|, "undefined function ask/2", "did you mean ask/1?"},
          {~S|ask()|, "undefined function ask/0", "did you mean ask/1?"},
          {~S|pick()|, "undefined function pick/0", "did you mean pick/1?"},
          {~S|pick(1, 2, 3)|, "undefined function pick/3", "did you mean pick/2?"},
          {~S|notifi("a")|, "undefined function notifi/1", "did you mean notify/1?"},
          {~S|aks("a")|, "undefined function aks/1", nil},
          {"def ask(x), do: x\nask(1)",
           "ask/1 is an effect of this dialect, and a function of a script cannot have its name",
           nil},
          {"def notify(x), do: x\nnotify(1)",
           "notify/1 is an effect of this dialect, and a function of a script cannot have its name",
           nil}
        ] do
      test "is refused when it is compiled: #{source}" do
        diagnostic = diagnostic!(unquote(source), dialect: Toolbox)
        assert diagnostic.message == unquote(message)
        assert diagnostic.hint == unquote(hint)
        assert {diagnostic.line, diagnostic.column} == {1, 1}
      end
    end

    test "can have a function of its own with the name of an effect and another number of arguments" do
      assert {:done, 3, _run} = start("def ask(a, b), do: a + b\nask(1, 2)")
    end
  end

  describe "the arguments of an effect" do
    test "are checked against their types before the host sees them" do
      assert {:error, %Error{reason: :bad_argument} = error, run} = start("ask(5)")
      assert error.message == "ask/1: question must be a text of at most 100 bytes, but this is 5"

      assert error.report.at == %{
               file: "t.amp",
               module: nil,
               line: 1,
               column: 1,
               in: "the main flow"
             }

      assert %Run{status: :failed, request: nil, effects: effects} = run
      assert effects == %{}

      assert {:error, %Error{reason: :bad_argument, message: message}, _run} =
               start(~S|pick(1, "2")|)

      assert message ==
               ~S|pick/2: high must be a whole number from -1000 to 1000, but this is "2"|

      assert {:error, %Error{reason: :bad_argument, message: message}, _run} =
               start("notify(:ada)")

      assert message == "notify/2: to must be a text of at most 50 bytes, but this is :ada"
    end

    test "cannot be a function" do
      assert {:error, %Error{reason: :argument_cannot_leave, message: message}, _run} =
               start("fetch([1, fn x -> x end])")

      assert message ==
               "fetch/1: what is [1, #Function<fn/1>], and neither a function nor a regular expression can be handed to the host"
    end

    test "cannot be larger than what goes through the door" do
      source = ~S"""
      def grow(list, n), do: (if n == 0, do: list, else: grow(list ++ list, n - 1))
      fetch(grow([1], 17))
      """

      assert {:error, %Error{reason: :argument_too_large, message: message}, run} = start(source)

      assert message ==
               "fetch/1: up to what, the arguments have more than 100000 parts, " <>
                 "and the host cannot be handed that much"

      assert run.steps > 100_000
    end

    test "are atoms of the host where the host knows them, and script atoms where not" do
      assert {:waiting, %Request{args: [[:gold, %Symbol{name: "bronze"}, nil, true]]}, _run} =
               start("fetch([:gold, :bronze, nil, true])")
    end

    test "cost a step for each of their parts, like a result that leaves" do
      short = "[1]"
      long = "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]"

      {:waiting, _request, asked_short} = start("fetch(#{short})")
      {:waiting, _request, asked_long} = start("fetch(#{long})")
      {:done, _list, left_short} = start(short)
      {:done, _list, left_long} = start(long)

      # Ten more elements are 20 more parts: each element and its place in the list.
      assert asked_long.steps - asked_short.steps == left_long.steps - left_short.steps
      assert asked_long.steps - asked_short.steps == 10 + 20
    end
  end

  describe "resume/3" do
    setup do
      {:waiting, _request, run} = start(~S|ask("who?") <> "!"|)
      %{run: run}
    end

    test "leaves the run it was given as it was", %{run: run} do
      assert {:done, "ada!", _done} = Ampule.resume(run, "ada")
      assert {:done, "bob!", _done} = Ampule.resume(run, "bob")
      assert run.status == :waiting
    end

    test "charges the parts of the answer to the run" do
      {:waiting, _request, run} = start("fetch(1)")
      {:done, [1], small} = Ampule.resume(run, [1])
      {:done, _list, large} = Ampule.resume(run, Enum.to_list(1..11))

      # Ten more elements are 20 more parts, counted on the way in and on the way out.
      assert large.steps - small.steps == 40
    end

    test "puts the atoms of the answer into the form that a script has them in" do
      {:waiting, _request, run} = start("fetch(1) == {:gold, :bronze}")
      assert {:done, true, _run} = Ampule.resume(run, {:gold, :bronze})

      {:waiting, _request, run} = start("fetch(1)")

      assert {:done, {:ok, [%{%Symbol{name: "a"} => 1.5}]}, _run} =
               Ampule.resume(run, {:ok, [%{a: 1.5}]})
    end

    test "ends the run when the answer is not of the declared type", %{run: run} do
      assert {:error, %Error{reason: :bad_answer} = error, failed} = Ampule.resume(run, 42)

      assert error.message ==
               "the host answered ask/1 with a value that is not what the dialect declares"

      assert error.report.at == %{
               file: "t.amp",
               module: nil,
               line: 1,
               column: 1,
               in: "the main flow"
             }

      assert error.report.host == %{
               message:
                 "ask/1 is declared to be answered with text(max: 200), and the host answered 42",
               stack: []
             }

      assert %Run{status: :failed, request: nil} = failed
      assert Ampule.where(failed) == error.report

      assert {:error, %Error{reason: :bad_answer} = error, _run} =
               Ampule.resume(run, String.duplicate("x", 201))

      assert error.report.host.message =~ ~r/and the host answered "x+"\.\.\. \(201 bytes\)$/
    end

    for {name, answer, words} <- [
          {"a process identifier", quote(do: self()), "it holds a process identifier"},
          {"a function", quote(do: &is_atom/1), "it holds a function"},
          {"a struct", quote(do: Date.new!(2026, 12, 26)),
           "it holds a struct Date, which the dialect does not expose"},
          {"too much", quote(do: Enum.to_list(1..200_000)), "it is larger than the limits allow"}
        ] do
      test "ends the run when the answer is #{name}", %{run: run} do
        {answer, _binding} = Code.eval_quoted(unquote(Macro.escape(answer)))
        assert {:error, %Error{reason: :bad_answer} = error, failed} = Ampule.resume(run, answer)

        assert error.message ==
                 "the answer of the host to ask/1 cannot be handed to a script: " <>
                   unquote(words)

        assert error.report.host == %{
                 message:
                   "the answer to ask/1 is a value that a script cannot hold: " <> unquote(words),
                 stack: []
               }

        assert failed.status == :failed
      end
    end

    test "shows the script author nothing of a refused answer", %{run: run} do
      {:error, error, _run} = Ampule.resume(run, {:secret, "hunter2"})
      text = Report.format(error.report)

      assert text ==
               "** (script error) the host answered ask/1 with a value that is not what the dialect declares\n" <>
                 "    t.amp:1:1: in the main flow"

      assert Report.format(error.report, host: true) =~ "hunter2"
    end

    test "can run in calls of a number of steps" do
      {:waiting, _request, run} = start(~s|a = ask("who?")\nb = a <> "!"\nc = b <> "?"\nc|)
      assert {:done, "ada!?", whole} = Ampule.resume(run, "ada")

      assert {:paused, :slice, paused} = Ampule.resume(run, "ada", steps: 1)
      assert Ampule.where(paused).variables == [{"a", "\"ada\""}]
      assert {:done, "ada!?", pieces} = Ampule.continue(paused, steps: 1_000)
      assert pieces.steps == whole.steps
    end

    test "keeps the answer of a run that has no steps left" do
      {:waiting, _request, run} = start(~S|ask("who?") <> "!"|, limits: [run_steps: 13])

      assert {:paused, :budget, paused} = Ampule.resume(run, "ada")
      assert %Run{status: :paused, request: nil} = paused
      assert Ampule.where(paused).message == "the steps of this run are used up"
      assert {:paused, :budget, ^paused} = Ampule.continue(paused)
      assert {:done, "ada!", _run} = paused |> Ampule.grant(steps: 100) |> Ampule.continue()
    end

    test "raises for a run that does not wait", %{run: run} do
      {:done, _value, done} = Ampule.resume(run, "ada")
      {:paused, :slice, paused} = start("1 + 2", steps: 1)
      {:error, _error, failed} = start("1 + nil")

      for {other, words} <- [{done, "has ended"}, {paused, "is paused"}, {failed, "has failed"}] do
        assert_raise ArgumentError,
                     "resume is for a run that waits for an answer, and this run " <> words,
                     fn -> Ampule.resume(other, "ada") end
      end

      assert_raise ArgumentError,
                   "continue is for a run that is paused, and this run waits for an answer",
                   fn -> misuse(:continue, [run]) end

      assert_raise ArgumentError,
                   ~r/^the option :steps takes a whole number above 0, got: 0$/,
                   fn ->
                     misuse(:resume, [run, "ada", [steps: 0]])
                   end

      assert_raise ArgumentError, ~r/unknown keys \[:limits\]/, fn ->
        misuse(:resume, [run, "ada", [limits: []]])
      end
    end
  end

  describe "drive/3" do
    test "answers until the script has ended" do
      source = ~S|[ask("a"), pick(2, 4), notify("ada"), review(%{}), checkpoint(), fetch(:x)]|

      assert {:done, value, run} = source |> start() |> Ampule.drive(&Host.reply/1)
      assert value == ["re: a", 3, :ok, {:rejected, "empty"}, nil, %Symbol{name: "x"}]
      assert run.effects == %{ask: 1, pick: 1, notify: 1, review: 1, checkpoint: 1, fetch: 1}
    end

    test "leaves the run waiting where the function parks it" do
      answer = fn
        %Request{effect: :ask, args: [question]} -> {:reply, String.upcase(question)}
        %Request{effect: :review} -> :park
      end

      assert {:waiting, %Request{id: 2, effect: :review, args: [document, "editors"]}, run} =
               ~S|review(%{title: ask("title?")})| |> start() |> Ampule.drive(answer)

      assert document == %{%Symbol{name: "title"} => "TITLE?"}
      assert {:done, {:approved, "bob"}, _run} = Ampule.resume(run, {:approved, "bob"})
    end

    test "gives back every other outcome as it is" do
      park = fn _request -> :park end

      for outcome <- [start("1 + 2"), start("1 + nil"), start("1 + 2", steps: 1)] do
        assert Ampule.drive(outcome, park) == outcome
      end

      assert {:error, %Error{reason: :bad_answer}, _run} =
               ~S|ask("a")| |> start() |> Ampule.drive(fn _request -> {:reply, 5} end)
    end

    test "gives each answer the steps of a call" do
      source = "a = ask(\"who?\")\nb = a <> \"!\"\nc = b <> \"?\"\nask(c)"

      assert {:paused, :slice, run} = source |> start() |> Ampule.drive(&Host.reply/1, steps: 1)
      assert {:waiting, %Request{id: 2, args: ["re: who?!?"]}, _run} = Ampule.continue(run)
    end

    test "raises for a function that gives something else, and for what is no outcome" do
      {:waiting, request, run} = start(~S|ask("a")|)

      assert_raise ArgumentError,
                   "the function of drive/3 gives {:reply, answer} or :park, got: :nope",
                   fn -> Ampule.drive({:waiting, request, run}, fn _request -> :nope end) end

      assert_raise ArgumentError,
                   "drive/3 takes what run/2, resume/3 or continue/2 returned, got: :nope",
                   fn -> misuse(:drive, [:nope, fn _request -> :park end]) end

      assert_raise ArgumentError,
                   ~r/^the option :steps takes a whole number above 0, got: 0$/,
                   fn ->
                     Ampule.drive({:waiting, request, run}, fn _request -> :park end, steps: 0)
                   end
    end
  end

  describe "a quota" do
    @tell ~S"""
    def tell(n) do
      if n == 0, do: :done, else: tell_more(n)
    end

    def tell_more(n) do
      notify("ada", "message #{n}")
      tell(n - 1)
    end

    tell(5)
    """

    setup do
      {:paused, {:quota, :notify}, run} = @tell |> start() |> Ampule.drive(&Host.reply/1)
      %{run: run}
    end

    test "pauses the run before the request that is one too many", %{run: run} do
      assert %Run{status: :paused, request: nil, effects: %{notify: 3}, quotas: %{notify: 3}} =
               run

      report = Ampule.where(run)
      assert report.kind == :paused
      assert report.message == "the quota of notify/2 is used up"
      assert report.at == %{file: "t.amp", module: nil, line: 6, column: 3, in: "tell_more/1"}
      assert report.variables == [{"n", "2"}]
    end

    test "pauses it again for as long as nothing is granted", %{run: run} do
      assert {:paused, {:quota, :notify}, ^run} = Ampule.continue(run)
      assert {:paused, {:quota, :notify}, ^run} = Ampule.continue(run, steps: 1)
    end

    test "is raised with grant/2, and the run goes on where it stood", %{run: run} do
      granted = Ampule.grant(run, quota: [notify: 1])
      assert granted.quotas == %{notify: 4}
      assert %{granted | quotas: run.quotas} == run

      assert {:waiting, %Request{id: 4, effect: :notify, args: ["ada", "message 2"]}, waiting} =
               Ampule.continue(granted)

      assert waiting.steps > run.steps

      assert {:paused, {:quota, :notify}, again} = Ampule.resume(waiting, :ok)
      assert Ampule.where(again).variables == [{"n", "1"}]

      assert {:done, %Symbol{name: "done"}, done} =
               run
               |> Ampule.grant(quota: [notify: 2])
               |> Ampule.continue()
               |> Ampule.drive(&Host.reply/1)

      assert done.effects == %{notify: 5}
    end

    test "takes the same steps as a run that had the quota from the start", %{run: run} do
      {:done, _value, granted} =
        run
        |> Ampule.grant(quota: [notify: 2])
        |> Ampule.continue()
        |> Ampule.drive(&Host.reply/1)

      dialect = %{
        Toolbox.__dialect__()
        | effects:
            Enum.map(Toolbox.__dialect__().effects, fn
              %{name: :notify} = effect -> %{effect | quota: 5}
              effect -> effect
            end)
      }

      {:done, _value, straight} =
        @tell
        |> compile!(dialect: dialect)
        |> Ampule.run(context: @context)
        |> Ampule.drive(&Host.reply/1)

      assert granted.steps == straight.steps
    end

    test "can be raised while the run waits" do
      {:waiting, request, run} = start(~S|notify("ada")|)
      granted = Ampule.grant(run, quota: [notify: 10], steps: 5)

      assert %Run{status: :waiting, request: ^request, quotas: %{notify: 13}} = granted
      assert granted.limits.run_steps == run.limits.run_steps + 5
      assert {:done, :ok, _run} = Ampule.resume(granted, :ok)
    end

    test "counts for one run", %{run: run} do
      assert {:waiting, _request, fresh} = start(@tell)
      assert fresh.effects == %{notify: 1}
      assert run.effects == %{notify: 3}
    end

    test "is not there for an effect without one" do
      source = "def loop(n), do: (if n == 0, do: :ok, else: (fetch(n); loop(n - 1)))\nloop(50)"
      assert {:done, :ok, run} = source |> start() |> Ampule.drive(&Host.reply/1)
      assert run.effects == %{fetch: 50}
    end

    test "cannot be raised beyond the most that a count can be", %{run: run} do
      most = Ampule.Limits.ceiling(:run_steps)

      assert Ampule.grant(run, quota: [notify: most - 3]).quotas == %{notify: most}

      assert_raise ArgumentError, "the quota of :notify is at most #{most}", fn ->
        Ampule.grant(run, quota: [notify: most - 2])
      end

      assert_raise ArgumentError, ~r/^the limit :run_steps is at most #{most}, got: /, fn ->
        Ampule.grant(run, steps: most)
      end

      for quota <- [most + 1, 0, -1, 1.5] do
        assert {"ask/0: quota: takes a whole number above 0, as in quota: 50", 3} =
                 refused("use Ampule.Dialect\ndefeffect ask() :: text, quota: #{quota}")
      end
    end

    test "cannot be granted to what has none", %{run: run} do
      for {opts, message} <- [
            {[quota: [ask: 1]], "the effect :ask has no quota, so there is nothing to add to"},
            {[quota: [nope: 1]], "this dialect has no effect :nope"},
            {[quota: [notify: 0]],
             "grant/2 adds a whole number above 0 to the quota of :notify, got: 0"},
            {[quota: [notify: 1.5]],
             "grant/2 adds a whole number above 0 to the quota of :notify, got: 1.5"},
            {[quota: []],
             "grant/2 needs quota: with a number for an effect, as in quota: [notify: 10], got: []"},
            {[quota: %{notify: 1}],
             "grant/2 needs quota: with a number for an effect, as in quota: [notify: 10], got: %{notify: 1}"},
            {[],
             "grant/2 needs steps: with a whole number above 0, or quota: with a number for an effect, as in quota: [notify: 10]"}
          ] do
        assert_raise ArgumentError, message, fn -> misuse(:grant, [run, opts]) end
      end
    end
  end

  describe "where/1" do
    test "says what a run waits for, with the calls and the variables" do
      source = ~S"""
      def greet(name) do
        answer = ask("how are you, #{name}?")
        "#{name}: #{answer}"
      end

      greet("ada")
      """

      {:waiting, _request, run} = start(source)
      report = Ampule.where(run)

      assert report.kind == :waiting
      assert report.message == "waiting for the host to answer ask/1"
      assert report.at == %{file: "t.amp", module: nil, line: 2, column: 12, in: "greet/1"}

      assert report.stack == [
               %{file: "t.amp", module: nil, line: 6, in: "the main flow", times: 1, through: nil}
             ]

      assert report.variables == [{"name", "\"ada\""}]

      assert Report.format(report, source: source) ==
               String.trim_trailing(~S"""
               waiting for the host to answer ask/1
                   t.amp:2:12: in greet/1
                     |
                   2 |   answer = ask("how are you, #{name}?")
                     |            ^
                   called from the main flow, t.amp:6
                   variables there: name = "ada"
               """)
    end
  end

  describe "eval/2" do
    test "has nobody who answers" do
      assert {:error, %Error{reason: :no_host} = error} =
               Ampule.eval(~S|ask("x")|, dialect: Toolbox, context: @context, file: "e.amp")

      assert error.message ==
               "the script asks for the effect ask/1, and eval/2 has nobody who answers"

      assert error.report.kind == :error

      assert error.report.at == %{
               file: "e.amp",
               module: nil,
               line: 1,
               column: 1,
               in: "the main flow"
             }
    end

    test "still gives what a script without effects gives" do
      assert Ampule.eval("shout(\"a\")", dialect: Toolbox, context: @context) == {:ok, "A"}
    end
  end

  describe "what a run holds while it waits" do
    @grow "def grow(list, n), do: (if n == 0, do: list, else: grow(list ++ list, n - 1))\n"

    test "is no more than may be written out" do
      source = @grow <> "big = grow([1], 17)\nask(\"x\")\nbig"

      assert {:error, %Error{reason: :state_too_large} = error, run} = start(source)

      assert error.message ==
               "the script holds more than 100000 parts in its variables and its calls, " <>
                 "which is more than a run can wait with"

      assert error.report.at == %{
               file: "t.amp",
               module: nil,
               line: 3,
               column: 1,
               in: "the main flow"
             }

      assert run.status == :failed
    end

    test "counts what is shared as often as it is held" do
      # 2 to the power of 15 elements are below the limit, and two variables with them are not.
      one = @grow <> "big = grow([1], 15)\nask(\"x\")\nbig"
      two = @grow <> "big = grow([1], 15)\nalso = big\nask(\"x\")\n{big, also}"

      assert {:waiting, _request, _run} = start(one)
      assert {:error, %Error{reason: :state_too_large}, _run} = start(two)
    end

    test "is measured for a step for every four parts" do
      waits = fn n -> start(@grow <> "x = grow([1], #{n})\nask(\"x\")") end
      ends = fn n -> start(@grow <> "x = grow([1], #{n})\n\"x\"") end

      {:waiting, _request, waits_small} = waits.(0)
      {:waiting, _request, waits_large} = waits.(10)
      {:done, "x", ends_small} = ends.(0)
      {:done, "x", ends_large} = ends.(10)

      # The two scripts do the same work up to the wait. What the wait adds is
      # the measuring of x: 1,024 elements are 2,049 parts, a quarter of which
      # is 512 steps.
      added = waits_large.steps - ends_large.steps - (waits_small.steps - ends_small.steps)
      assert_in_delta added, 512, 2
    end

    # A savepoint is written out with the context of its run. The context is the
    # host's, and the script paid nothing for it: with a context of 790 KB a
    # script came to 10,125 savepoints in 200,000 steps, which were 7.6 GB.
    test "is measured with the context at a savepoint, a step for every four parts" do
      wide = %{@context | tags: List.duplicate(:gold, 4_000)}

      run = fn source, context ->
        source |> compile!(dialect: Toolbox) |> Ampule.run(context: context)
      end

      {:waiting, %Request{savepoint: false}, asks} = run.(~S|ask("x")|, @context)
      {:waiting, %Request{savepoint: false}, asks_wide} = run.(~S|ask("x")|, wide)
      {:waiting, %Request{savepoint: true}, saves} = run.("checkpoint()", @context)
      {:waiting, %Request{savepoint: true}, saves_wide} = run.("checkpoint()", wide)

      # 3,998 more tags are 7,996 more parts. A run pays a step for each when it
      # takes its context in, and a wait that is no savepoint does not look at
      # them again.
      assert asks_wide.steps - asks.steps == 7_996
      assert_in_delta saves_wide.steps - saves.steps, 7_996 + 1_999, 1
    end

    test "lets a script have no more savepoints than its steps pay for" do
      program =
        compile!("def again(n), do: again(n + 1 + (checkpoint() || 0))\nagain(0)",
          dialect: Toolbox
        )

      wide = %{@context | tags: List.duplicate(:gold, 4_000)}

      savepoints = fn context ->
        [context: context, limits: [run_steps: 100_000]]
        |> then(&Ampule.run(program, &1))
        |> Stream.iterate(fn {:waiting, _request, run} -> Ampule.resume(run, nil) end)
        |> Enum.take_while(&match?({:waiting, %Request{savepoint: true}, _run}, &1))
        |> length()
      end

      # With the context of the tests a savepoint costs some ten steps, and with
      # 8,001 parts in the context 2,000 more.
      assert savepoints.(@context) > 5_000
      assert savepoints.(wide) in 40..46
    end
  end
end
