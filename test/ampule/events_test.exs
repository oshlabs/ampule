defmodule Ampule.EventsTest.Phone do
  @moduledoc false
  use Ampule.Dialect

  context caller: text(max: 32)

  expose SIP.URI, build: true, check: &SIP.URI.validate/1
  expose SIP.Params, build: true, check: &SIP.Params.validate/1

  @doc "The caller hung up."
  defevent hangup(cause :: atom)

  @doc "The caller pressed a key."
  defevent digit(key :: 0..9)

  @doc "The time of the call is over."
  defevent deadline()

  defevent moved(to :: SIP.URI.t())
  defevent note(data :: any)

  defeffect ring(number :: text(max: 32)) :: :answered | :busy
  defeffect bridge(number :: text(max: 32)) :: :ok
  defeffect log(line :: text(max: 200)) :: :ok, quota: 3
  defeffect ask(question :: text(max: 100)) :: any

  defcommand shout(text :: text) :: text do
    String.upcase(text)
  end
end

defmodule Ampule.EventsTest do
  @moduledoc false
  # Events: the declaration, the handlers of a script, and what signal/4 does
  # with a run that waits.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Error
  alias Ampule.EventsTest.Phone
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Run
  alias Ampule.Symbol

  @source ~S"""
  def dial(number) do
    case ring(number) do
      :answered -> bridge(number)
      :busy -> log("busy: #{number}")
    end
  end

  dial("201")
  log("done")

  on :hangup, cause do
    log("#{@caller} left: #{cause}")
    cause
  end

  on :digit, key do
    pressed(key, [])
  end

  defp pressed(key, keys) do
    case ask("after #{key}?") do
      nil -> [key | keys]
      more -> pressed(more, [key | keys])
    end
  end

  on :moved, to do
    dial(to.user)
  end
  """

  @context [context: %{caller: "ada"}]

  defp program(source \\ @source), do: compile!(source, dialect: Phone, file: "phone.amp")

  defp start(source), do: Ampule.run(program(source), @context)

  # A run of the script that waits for the phone to be picked up.
  defp ringing(source \\ @source) do
    {:waiting, %{effect: :ring}, run} = start(source)
    run
  end

  defp message(source), do: diagnostic!(source, dialect: Phone).message

  # Compiles a dialect module with the given body, and gives the module.
  defp declare(body) do
    name = "Ampule.EventsTest.Declared#{System.unique_integer([:positive])}"
    source = "defmodule #{name} do\nuse Ampule.Dialect\n#{body}\nend"
    {{:module, module, _binary, _result}, _binding} = Code.eval_string(source, [], file: "d.ex")
    module
  end

  # What the compiler says about a dialect module that it refuses.
  defp refused(body) do
    assert_raise(CompileError, fn -> declare(body) end).description
  end

  # What a snapshot without a signature holds, and a snapshot that holds
  # something else, as somebody could make it who can write where the host keeps
  # its snapshots.
  defp state(<<"AMPR", 1, 0, _hash::binary-size(32), body::binary>>),
    do: :erlang.binary_to_term(body)

  defp forged(<<"AMPR", 1, 0, hash::binary-size(32), _body::binary>>, state),
    do: <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>

  # A snapshot with other frames in the place of those of the run.
  defp with_frames(snapshot, change) do
    state = state(snapshot)
    machine = elem(state, 6)
    forged(snapshot, put_elem(state, 6, put_elem(machine, 4, change.(elem(machine, 4)))))
  end

  describe "defevent" do
    test "describes what the host can tell a run" do
      assert Phone.__dialect__().events == [
               %{name: :hangup, value: {:cause, :atom}, doc: "The caller hung up."},
               %{name: :digit, value: {:key, {:integer, 0, 9}}, doc: "The caller pressed a key."},
               %{name: :deadline, value: nil, doc: "The time of the call is over."},
               %{name: :moved, value: {:to, {:struct, SIP.URI}}, doc: nil},
               %{name: :note, value: {:data, :any}, doc: nil}
             ]
    end

    test "takes a name alone for an event without a value" do
      assert declare("defevent stop").__dialect__().events == [
               %{name: :stop, value: nil, doc: nil}
             ]

      assert declare("defevent stop()").__dialect__().events == [
               %{name: :stop, value: nil, doc: nil}
             ]
    end

    test "puts the names of the events and the atoms of their types into the vocabulary" do
      module = declare("defevent left(why :: :gave_up | :cut_off)\ndefevent stop()")

      assert module.__dialect__().vocabulary == [:cut_off, :gave_up, :left, :stop]
      assert Dialect.names(module.__dialect__())["left"] == :left
    end

    test "takes any type of a signature, a whole number without a range as well" do
      for type <- ["integer", "any", "[0..9]", "{atom, text}", "%{code: 0..999}", "text | nil"] do
        assert [%{name: :told}] = declare("defevent told(what :: #{type})").__dialect__().events
      end
    end

    for {declaration, message} <- [
          {"defevent hangup(cause)", "hangup: give cause a type, as in cause :: text"},
          {"defevent hangup(a :: atom, b :: atom)",
           "hangup: an event comes with one value at the most. Several values go into a tuple or a map"},
          {"defevent hangup(cause :: atom) :: :ok",
           "an event is declared with its name and the type of the value that comes with it, " <>
             "as in defevent hangup(cause :: atom)"},
          {~S|defevent "hangup"|,
           "an event is declared with its name and the type of the value that comes with it, " <>
             "as in defevent hangup(cause :: atom)"},
          {"defevent hangup(cause :: atom \\\\ :x)",
           "hangup: a parameter is written as name :: type"},
          {"defevent hangup(:cause)", "hangup: a parameter is written as name :: type"},
          {"defevent hangup()\ndefevent hangup(cause :: atom)",
           "the event hangup is declared twice"},
          {"defevent hangup(cause :: SIP.URI.t())",
           "SIP.URI.t() is a struct that this dialect does not expose"}
        ] do
      test "refuses #{inspect(declaration)}" do
        assert refused(unquote(declaration)) == unquote(message)
      end
    end

    test "refuses a type that is none" do
      assert refused("defevent hangup(cause :: nope)") =~
               "hangup: cause: nope is not a type of a signature."
    end

    test "is looked at when a description is written by hand" do
      for events <- [
            :nope,
            [:nope],
            [%{name: "hangup", value: nil}],
            [%{name: nil, value: nil}],
            [%{name: true, value: nil}],
            [%{name: :__struct__, value: nil}],
            [%{name: :hangup, value: :atom}],
            [%{name: :hangup, value: {:cause, :nope}}]
          ] do
        assert_raise ArgumentError,
                     "events: is a list of events, as the declaration defevent makes them",
                     fn -> Ampule.compile("1", %Dialect{events: events}) end
      end

      dialect = %Dialect{events: [%{name: :hangup, value: {:cause, :atom}, doc: nil}]}
      assert {:ok, program} = Ampule.compile("on :hangup, cause do\n  cause\nend", dialect)
      assert program.needs.events == ["hangup"]
      # The name of the event is an atom of the host in such a dialect as well.
      assert {:ok, :hangup} = Ampule.eval(":hangup", dialect: dialect)
    end

    test "is described in the reference" do
      reference = Dialect.reference(Phone)
      [_before, rest] = String.split(reference, "## Events\n\n", parts: 2)
      [events, _after] = String.split(rest, "\n\n## Language", parts: 2)

      assert events ==
               String.trim_trailing(~S"""
               An event is something that happens while a script waits for an effect. A handler at the top level of a script says what the script does then. The wait is given up and what the script was doing is not finished: the handler takes its place, and it does not see the variables of what it replaced. A script without a handler for an event ends when the event arrives.

               ### `on :hangup, cause do ... end`

               The caller hung up.

               `cause` is an atom.

               ### `on :digit, key do ... end`

               The caller pressed a key.

               `key` is a whole number from 0 to 9.

               ### `on :deadline do ... end`

               The time of the call is over.

               ### `on :moved, to do ... end`

               `to` is a struct SIP.URI.

               ### `on :note, data do ... end`

               `data` is any value.
               """)

      refute Dialect.reference(%Dialect{}) =~ "## Events"
    end
  end

  describe "a handler" do
    test "stands beside the main flow, and is no statement of it" do
      assert {:done, 3, _run} =
               Ampule.run(program("1 + 2\n\non :deadline do\n  :late\nend"), @context)

      assert {:done, nil, _run} = Ampule.run(program("on :deadline do\n  :late\nend"), @context)

      source = "x = 1\n\non :deadline do\n  :late\nend\n\nx + 1"
      assert {:done, 2, _run} = Ampule.run(program(source), @context)
    end

    test "is one of the things that a program needs of its dialect" do
      assert program().needs.events == ["digit", "hangup", "moved"]
      assert program("1").needs.events == []

      stored = Program.dump(program("ring(\"1\")\n\non :deadline do\n  1\nend"))
      assert {:ok, _program} = Program.load(stored, Phone)

      without = %{Phone.__dialect__() | events: [%{name: :hangup, value: nil, doc: nil}]}
      assert Program.load(stored, without) == {:error, {:missing, [{:event, "deadline"}]}}

      assert Program.load(stored, %{without | events: []}) ==
               {:error, {:missing, [{:event, "deadline"}]}}
    end

    test "has a hash that covers it" do
      hash = fn source -> program(source).hash end
      one = "ring(\"1\")\n\non :hangup, cause do\n  cause\nend"

      assert hash.(one) == hash.("ring(\"1\")\non(:hangup, why) do why end")
      refute hash.(one) == hash.("ring(\"1\")")
      refute hash.(one) == hash.("ring(\"1\")\n\non :note, cause do\n  cause\nend")
      refute hash.(one) == hash.("ring(\"1\")\n\non :hangup do\n  nil\nend")
    end

    test "sees the functions and the context of the script, and no variable of the main flow" do
      source = ~S"""
      secret = "s"
      ring(secret)

      on :note, data do
        shout(label(data) <> @caller)
      end

      defp label(data), do: "#{data}: "
      """

      assert {:done, "X: ADA", _run} = Ampule.signal(ringing(source), :note, "x")

      assert message("secret = 1\nring(\"1\")\n\non :deadline do\n  secret\nend") ==
               "undefined variable secret"

      assert message("ring(\"1\")\n\non :note, data do\n  1\nend\n\ndata") ==
               "undefined variable data"
    end

    test "can leave the value of its event out" do
      for handler <- [
            "on :hangup do",
            "on :hangup, _ do",
            "on :hangup, _cause do",
            "on(:hangup)  do"
          ] do
        source = "ring(\"1\")\n\n#{handler}\n  :over\nend"
        assert {:done, %Symbol{name: "over"}, _run} = Ampule.signal(ringing(source), :hangup, :x)
      end
    end

    test "can use its variable like any other" do
      source = ~S"""
      ring("1")

      on :note, data do
        data = [data | data]
        twice = fn -> data ++ data end
        twice.()
      end
      """

      assert {:done, [[1], 1, [1], 1], _run} = Ampule.signal(ringing(source), :note, [1])
    end

    for {source, message, hint} <- [
          {"on :hangpu, cause do\n  1\nend", "event :hangpu is not part of this dialect",
           "did you mean :hangup?"},
          {"on :ring do\n  1\nend", "event :ring is not part of this dialect", nil},
          {"on :deadline, at do\n  1\nend", "the event :deadline comes without a value",
           "its handler is written as on :deadline do ... end"},
          {"on :hangup do\n  1\nend\n\nring(\"1\")\n\non :hangup, cause do\n  2\nend",
           "there is a handler on :hangup already, at line 1", nil},
          {"on :hangup, {a, b} do\n  1\nend",
           "a handler takes the value of its event in a variable, as in on :hangup, value do ... end",
           "what the value is can be looked at inside the handler, with case"},
          {"on :digit, 5 do\n  1\nend",
           "a handler takes the value of its event in a variable, as in on :digit, value do ... end",
           "what the value is can be looked at inside the handler, with case"},
          {"on :digit, key when key > 5 do\n  1\nend",
           "a handler takes the value of its event in a variable, as in on :digit, value do ... end",
           "what the value is can be looked at inside the handler, with case"},
          {"on \"hangup\" do\n  1\nend", "a handler is written as on :event, value do ... end",
           nil},
          {"on hangup do\n  1\nend", "a handler is written as on :event, value do ... end", nil},
          {"on :hangup, a, b do\n  1\nend", "a handler is written as on :event, value do ... end",
           nil},
          {"on do\n  1\nend", "a handler is written as on :event, value do ... end", nil},
          {"on :hangup", "a handler is written with do ... end", nil},
          {"on :hangup do\n  1\nelse\n  2\nend", "a handler is written with do ... end", nil},
          # compile/3 raised for this before version 0.1.0.
          {"on :hangup do\n  x -> 1\nend",
           "a handler holds what the script does, and this one holds clauses with ->",
           "clauses with -> stand inside case, cond, with and fn"},
          {"def f() do\n  on :hangup do\n    1\n  end\nend",
           "a handler stands at the top level of a script, beside its functions", nil},
          {"x = on :hangup do\n  1\nend",
           "a handler stands at the top level of a script, beside its functions", nil},
          {"if true do\n  on :hangup do\n    1\n  end\nend",
           "a handler stands at the top level of a script, beside its functions", nil},
          {"def on(event), do: event",
           "a function cannot have the name on, which is a word of the language", nil}
        ] do
      test "is refused as #{inspect(source)}" do
        diagnostic = diagnostic!(unquote(source), dialect: Phone)
        assert {diagnostic.message, diagnostic.hint} == {unquote(message), unquote(hint)}
      end
    end

    test "is refused in a dialect without events" do
      assert diagnostic!("on :hangup do\n  1\nend").message ==
               "this dialect has no events, so a script has no handlers"
    end

    test "says where the mistake is" do
      diagnostic = diagnostic!("ring(\"1\")\n\non :hangpu, cause do\n  1\nend", dialect: Phone)
      assert {diagnostic.line, diagnostic.column} == {3, 1}

      diagnostic = diagnostic!("ring(\"1\")\n\non :hangup, {a, b} do\n  1\nend", dialect: Phone)
      assert {diagnostic.line, diagnostic.column} == {3, 13}
    end
  end

  describe "Ampule.signal/4" do
    test "lets the handler take the run over" do
      run = ringing()

      assert {:waiting, %{effect: :log, args: ["ada left: gave_up"], id: 2}, run} =
               Ampule.signal(run, :hangup, :gave_up)

      assert run.status == :waiting
      assert {:done, %Symbol{name: "gave_up"}, run} = Ampule.resume(run, :ok)

      # The phone was never answered, and what came after it in the script never ran.
      assert run.effects == %{ring: 1, log: 1}
      assert run.status == :done
    end

    test "ends a run whose script has no handler for the event, with nil" do
      run = ringing()

      assert {:done, nil, done} = Ampule.signal(run, :deadline)
      assert done.status == :done
      assert done.effects == %{ring: 1}
      assert done.request == nil
      assert done.steps == run.steps + 1

      assert {:done, nil, _run} = Ampule.signal(run, :note, %{any: "thing"})
    end

    test "takes nil with an event that has no value, and nothing else" do
      source = "ring(\"1\")\n\non :deadline do\n  :late\nend"
      run = ringing(source)

      assert {:done, %Symbol{name: "late"}, _run} = Ampule.signal(run, :deadline)
      assert {:done, %Symbol{name: "late"}, _run} = Ampule.signal(run, :deadline, nil)
      assert {:done, %Symbol{name: "late"}, _run} = Ampule.signal(run, :deadline, nil, steps: 100)

      # The door reads the atom of the name nil as nil, here as for an answer.
      assert {:done, %Symbol{name: "late"}, _run} =
               Ampule.signal(run, :deadline, %Symbol{name: "nil"})

      assert {:error, %Error{reason: :bad_event}, _run} =
               Ampule.signal(run, :deadline, %Symbol{name: "now"})

      assert {:error, %Error{reason: :bad_event} = error, _run} = Ampule.signal(run, :deadline, 5)

      assert error.message ==
               "the host sent the event :deadline with a value that is not what the dialect declares"

      assert error.report.host.message ==
               "the event :deadline is declared to come without a value, and the host sent 5"
    end

    test "checks the value against the type of the event" do
      run = ringing()

      assert {:waiting, %{effect: :ask, args: ["after 5?"]}, _run} = Ampule.signal(run, :digit, 5)

      for value <- [11, -1, "5", 5.0, nil, [5]] do
        assert {:error, %Error{reason: :bad_event} = error, failed} =
                 Ampule.signal(run, :digit, value)

        assert error.message ==
                 "the host sent the event :digit with a value that is not what the dialect declares"

        assert error.report.host.message ==
                 "the event :digit is declared to come with 0..9, " <>
                   "and the host sent #{inspect(value)}"

        assert failed.status == :failed
      end
    end

    test "fails at the place where the run waits" do
      {:error, error, failed} = Ampule.signal(ringing(), :digit, 11)

      assert Report.format(error.report, source: @source, host: true) <> "\n" == ~S"""
             ** (script error) the host sent the event :digit with a value that is not what the dialect declares
                 phone.amp:2:8: in dial/1
                   |
                 2 |   case ring(number) do
                   |        ^
                 called from the main flow, phone.amp:8
                 variables there: number = "201"
                 in the host application: the event :digit is declared to come with 0..9, and the host sent 11
             """

      assert Ampule.where(failed) == error.report
    end

    test "takes the value into the script through the door" do
      run = ringing()

      assert {:error, %Error{reason: :bad_event} = error, _run} =
               Ampule.signal(run, :note, self())

      assert error.message ==
               "the value that the host sent with the event :note cannot be handed to a script: " <>
                 "it holds a process identifier"

      many = Enum.to_list(1..300_000)

      assert {:error, %Error{reason: :bad_event} = error, failed} =
               Ampule.signal(run, :note, many)

      assert error.message =~ "cannot be handed to a script: "
      # Looking at the value as far as the limit goes is charged to the run.
      assert failed.steps == run.steps + run.limits.value_parts

      # An atom that the vocabulary does not have comes in as an atom of scripts.
      source =
        "ring(\"1\")\n\non :hangup, cause do\n  [cause, is_atom(cause), \"#{"\#{cause}"}\"]\nend"

      assert {:done, [%Symbol{name: "unheard_of"}, true, "unheard_of"], _run} =
               Ampule.signal(ringing(source), :hangup, :unheard_of)

      assert {:done, [:ok, true, "ok"], _run} = Ampule.signal(ringing(source), :hangup, :ok)
    end

    test "takes a struct that the dialect exposes, and checks it" do
      run = ringing()
      bob = %SIP.URI{user: "bob", host: "example.com"}

      assert {:waiting, %{effect: :ring, args: ["bob"]}, _run} = Ampule.signal(run, :moved, bob)

      assert {:error, %Error{reason: :bad_event} = error, _run} =
               Ampule.signal(run, :moved, %SIP.URI{user: "Not A Name", host: "example.com"})

      assert error.message ==
               "the value that the host sent with the event :moved cannot be handed to a script: " <>
                 "it holds a SIP.URI that its check refuses: user is a name or nil"

      assert {:error, %Error{reason: :bad_event}, _run} = Ampule.signal(run, :moved, "bob")
    end

    test "charges the value to the run" do
      run = ringing()

      {:done, nil, small} = Ampule.signal(run, :note, 1)
      {:done, nil, large} = Ampule.signal(run, :note, Enum.to_list(1..100))

      assert small.steps == run.steps + 1
      assert large.steps > run.steps + 100
    end

    test "leaves the run that it was given as it was" do
      run = ringing()

      assert {:error, _error, _failed} = Ampule.signal(run, :digit, 11)
      assert {:done, nil, _done} = Ampule.signal(run, :deadline)
      assert {:waiting, %{effect: :log}, _handling} = Ampule.signal(run, :hangup, :gave_up)

      # The host can still answer the request of the run.
      assert run.status == :waiting
      assert {:waiting, %{effect: :bridge, args: ["201"]}, _run} = Ampule.resume(run, :answered)
    end

    test "raises for a run that does not wait" do
      {:done, _value, done} = Ampule.run(program("1"), @context)
      {:paused, :slice, paused} = Ampule.run(program(), @context ++ [steps: 1])
      {:error, _error, failed} = Ampule.run(program("1 + nil"), @context)

      for {run, words} <- [{done, "has ended"}, {paused, "is paused"}, {failed, "has failed"}] do
        assert_raise ArgumentError,
                     "signal is for a run that waits for an answer, and this run #{words}",
                     fn -> Ampule.signal(run, :hangup, :x) end
      end
    end

    test "raises for an event that the dialect does not have" do
      run = ringing()

      assert_raise ArgumentError,
                   "this dialect has no event :hang_up. It has :hangup, :digit, :deadline, :moved, :note",
                   fn -> Ampule.signal(run, :hang_up, :x) end

      {:waiting, _request, bare} =
        Ampule.run(
          compile!(~S|ask("q")|, dialect: %Dialect{effects: Phone.__dialect__().effects})
        )

      assert_raise ArgumentError,
                   "this dialect has no events, and signal was given :hangup",
                   fn ->
                     Ampule.signal(bare, :hangup, :x)
                   end

      assert_raise ArgumentError, fn -> Ampule.signal(run, :hangup, :x, stpes: 1) end
    end

    test "lets a handler wait, and another event take over again" do
      run = ringing()

      {:waiting, %{effect: :ask, args: ["after 1?"]}, run} = Ampule.signal(run, :digit, 1)
      {:waiting, %{effect: :ask, args: ["after 2?"]}, run} = Ampule.resume(run, 2)

      # The handler on :digit is given up like the main flow before it.
      {:waiting, %{effect: :log, args: ["ada left: bored"]}, hung_up} =
        Ampule.signal(run, :hangup, :bored)

      assert {:done, %Symbol{name: "bored"}, done} = Ampule.resume(hung_up, :ok)
      assert done.effects == %{ring: 1, ask: 2, log: 1}

      # The same event again starts its handler anew.
      {:waiting, %{effect: :ask, args: ["after 9?"]}, again} = Ampule.signal(run, :digit, 9)
      assert {:done, [9], _run} = Ampule.resume(again, nil)

      # And the handler that was not taken over ends as it would have.
      assert {:done, [2, 1], _run} = Ampule.resume(run, nil)
    end

    test "runs the handler in calls of a few steps, with what the last call took beyond its own" do
      source = ~S"""
      ring("1")

      on :digit, key do
        count(key * 10, 0)
      end

      defp count(0, total), do: total
      defp count(n, total), do: count(n - 1, total + n)
      """

      run = ringing(source)
      {:done, 1275, straight} = Ampule.signal(run, :digit, 5)

      assert {:paused, :slice, paused} = Ampule.signal(run, :digit, 5, steps: 10)
      assert paused.status == :paused
      assert {:done, 1275, sliced} = go_on({:paused, :slice, paused}, [7, 3], [7, 3], nil)
      assert sliced.steps == straight.steps

      # A call that may take no step still takes the event: the handler is
      # what the run goes on with.
      assert {:paused, :slice, taken} = Ampule.signal(run, :digit, 5, steps: 1)
      assert {:done, 1275, later} = Ampule.continue(taken)
      assert later.steps == straight.steps
    end

    test "is paid from the budget of the run" do
      source = ~S"""
      ring("1")

      on :digit, key do
        ask("after #{key}?")
      end
      """

      {:waiting, _request, run} =
        Ampule.run(program(source), @context ++ [limits: [run_steps: 60]])

      pressed = fn pressed, run, count ->
        case Ampule.signal(run, :digit, 1) do
          {:waiting, _request, run} -> pressed.(pressed, run, count + 1)
          other -> {other, count}
        end
      end

      assert {{:paused, :budget, paused}, count} = pressed.(pressed, run, 0)
      assert count in 3..12
      assert paused.steps >= 60

      # The handler of the last event is what the run goes on with, once it may.
      assert {:paused, :budget, _run} = Ampule.continue(paused)
    end

    test "counts the requests of a handler toward the quotas of the run" do
      source = ~S"""
      log("one")
      log("two")
      ring("1")

      on :hangup do
        log("three")
        log("four")
      end
      """

      {:waiting, _request, run} = start(source)
      {:waiting, _request, run} = Ampule.resume(run, :ok)
      {:waiting, %{effect: :ring}, run} = Ampule.resume(run, :ok)
      {:waiting, %{effect: :log, args: ["three"]}, run} = Ampule.signal(run, :hangup, :x)

      assert {:paused, {:quota, :log}, _run} = Ampule.resume(run, :ok)
    end

    test "starts the handler with no call behind it" do
      source = ~S"""
      def down(0), do: ring("1")
      def down(n), do: 1 + down(n - 1)

      down(40)

      on :digit, key do
        deep(key * 5)
      end

      defp deep(0), do: 0
      defp deep(n), do: 1 + deep(n - 1)
      """

      {:waiting, _request, run} =
        Ampule.run(program(source), @context ++ [limits: [call_depth: 50]])

      # 45 calls deep in the handler, after 41 in the main flow: more than 50
      # together, and each within the limit.
      assert {:done, 45, _run} = Ampule.signal(run, :digit, 9)
    end
  end

  describe "a report from inside a handler" do
    test "says where the script waited when the event came" do
      {:waiting, _request, run} = Ampule.signal(ringing(), :digit, 1)
      {:error, error, _run} = Ampule.resume(run, self())

      assert Report.format(error.report, source: @source) <> "\n" == ~S"""
             ** (script error) the answer of the host to ask/1 cannot be handed to a script: it holds a process identifier
                 phone.amp:21:8: in pressed/2
                    |
                 21 |   case ask("after #{key}?") do
                    |        ^
                 called from the handler on :digit, phone.amp:17
                 which handles an event that arrived
                 while the script was waiting at phone.amp:2, in dial/1
                 called from the main flow, phone.amp:8
                 variables there: key = 1, keys = []
             """

      assert error.report.waiting == %{
               at: %{file: "phone.amp", module: nil, line: 2, column: 8, in: "dial/1"},
               stack: [
                 %{
                   in: "the main flow",
                   file: "phone.amp",
                   module: nil,
                   line: 8,
                   times: 1,
                   through: nil
                 }
               ],
               more_calls: 0
             }
    end

    test "has no such place outside of a handler" do
      {:error, error, _run} = Ampule.run(program("1 + nil"), @context)
      assert error.report.waiting == nil
      assert Ampule.where(ringing()).waiting == nil
    end

    test "is what where/1 gives for a run inside a handler" do
      {:waiting, _request, run} = Ampule.signal(ringing(), :hangup, :gave_up)

      assert Report.format(Ampule.where(run), source: @source) <> "\n" == ~S"""
             waiting for the host to answer log/1
                 phone.amp:12:3: in the handler on :hangup
                    |
                 12 |   log("#{@caller} left: #{cause}")
                    |   ^
                 which handles an event that arrived
                 while the script was waiting at phone.amp:2, in dial/1
                 called from the main flow, phone.amp:8
                 variables there: cause = :gave_up
             """
    end

    test "keeps the nearest calls of what was given up, and counts the others" do
      source = ~S"""
      def down(0), do: ring("1")
      def down(n), do: 1 + down(n - 1)

      down(40)

      on :hangup do
        1 + nil
      end
      """

      {:error, error, _run} = Ampule.signal(ringing(source), :hangup, :x)

      assert Report.format(error.report) <> "\n" == ~S"""
             ** (script error) arithmetic needs numbers, but this is 1 and nil
                 phone.amp:7:5: in the handler on :hangup
                 which handles an event that arrived
                 while the script was waiting at phone.amp:1, in down/1
                 called from down/1, phone.amp:2 (5 times)
                 ... and 36 more calls
             """

      assert %{stack: [%{in: "down/1", times: 5}], more_calls: 36} = error.report.waiting
    end

    test "names the wait inside the handler that a second event took over" do
      {:waiting, _request, run} = Ampule.signal(ringing(), :digit, 1)
      {:waiting, _request, run} = Ampule.signal(run, :hangup, :gave_up)

      assert %{
               at: %{line: 21, in: "pressed/2"},
               stack: [%{in: "the handler on :digit", line: 17}],
               more_calls: 0
             } = Ampule.where(run).waiting
    end

    test "is at the last statement of the handler for a result that cannot leave" do
      source = "ring(\"1\")\n\non :note, data do\n  x = data\n  fn -> x end\nend"
      {:error, error, _run} = Ampule.signal(ringing(source), :note, 1)

      assert error.reason == :result_cannot_leave
      assert %{line: 5, column: 3, in: "the handler on :note"} = error.report.at
      assert %{at: %{line: 1, in: "the main flow"}} = error.report.waiting
    end

    test "has the handler as the first of the calls" do
      source = "ring(\"1\")\n\non :hangup do\n  fail(1)\nend\n\ndefp fail(n), do: n + nil"
      {:error, error, _run} = Ampule.signal(ringing(source), :hangup, :x)

      assert [%{in: "the handler on :hangup", line: 4}] = error.report.stack
    end
  end

  describe "a run inside a handler" do
    test "is stored and loaded as it is" do
      {:waiting, _request, run} = Ampule.signal(ringing(), :digit, 1)
      {:waiting, _request, run} = Ampule.resume(run, 2)

      assert {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, loaded} = Ampule.load(snapshot, run.program)
      assert loaded == run
      assert Ampule.where(loaded) == Ampule.where(run)
      assert {:done, [2, 1], _run} = Ampule.resume(loaded, nil)

      # An event reaches a run that was loaded like any other.
      assert {:waiting, %{effect: :log}, _run} = Ampule.signal(loaded, :hangup, :late)
    end

    test "is stored and loaded when it is paused as well" do
      source = "ring(\"1\")\n\non :digit, key do\n  [key, key + 1, key + 2]\nend"
      {:paused, :slice, run} = Ampule.signal(ringing(source), :digit, 1, steps: 3)

      assert {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, %Run{status: :paused} = loaded} = Ampule.load(snapshot, run.program)
      assert loaded == run
      assert {:done, [1, 2, 3], _run} = Ampule.continue(loaded)
    end

    test "is refused when its last frame is not what a handler leaves" do
      {:waiting, _request, run} = Ampule.signal(ringing(), :digit, 1)
      {:ok, snapshot} = Ampule.dump(run)
      program = run.program

      [{:case, _node}, {:ret, _env, call}, {:took, handler, wait, [flow_call], 0} = took] =
        elem(elem(state(snapshot), 6), 4)

      last = fn frame -> fn frames -> List.replace_at(frames, -1, frame) end end

      assert {:ok, _run} = Ampule.load(with_frames(snapshot, & &1), program)

      assert {:ok, _run} =
               Ampule.load(with_frames(snapshot, last.({:took, handler, wait, [], 7})), program)

      for {change, why} <- [
            {fn frames -> [took | frames] end,
             "the frame of a block or of a handler is not the last one"},
            {fn frames -> frames ++ [took] end,
             "the frame of a block or of a handler is not the last one"},
            {last.({:took, 0, wait, [flow_call], 0}), "a frame names a handler that is not one"},
            {last.({:took, 1, wait, [flow_call], 0}), "a frame names a handler that is not one"},
            {last.({:took, 9_999, wait, [flow_call], 0}),
             "a frame names a handler that is not one"},
            {last.({:took, handler, call, [flow_call], 0}),
             "it names a node that is not a call of an effect"},
            {last.({:took, handler, -1, [flow_call], 0}),
             "it names a node that the program does not have"},
            {last.({:took, handler, wait, [wait], 0}), "a frame does not fit its node"},
            {last.({:took, handler, wait, [0], 0}), "a frame does not fit its node"},
            {last.({:took, handler, wait, List.duplicate(flow_call, 6), 0}),
             "a frame does not fit its node"},
            {last.({:took, handler, wait, [flow_call | flow_call], 0}),
             "a frame does not fit its node"},
            {last.({:took, handler, wait, "none", 0}), "a frame does not fit its node"},
            {last.({:took, handler, wait, [flow_call], -1}),
             "the continuation has something that is not a frame"},
            {last.({:took, handler, wait, [flow_call], 1.5}),
             "the continuation has something that is not a frame"},
            {last.({:took, handler, wait, [flow_call]}),
             "the continuation has something that is not a frame"},
            {last.({:block, handler}), "a frame names a block that is not one"},
            {last.({:block, 0}), "a frame names a block that is not one"}
          ] do
        assert {why, Ampule.load(with_frames(snapshot, change), program)} ==
                 {why, {:error, {:damaged, why}}}
      end
    end
  end

  describe "a call of a function value" do
    test "in the main flow is a call in tail position when it is the last thing a function does" do
      source = ~S"""
      count = fn count, n, total ->
        if n == 0, do: total, else: count.(count, n - 1, total + n)
      end

      count.(count, 20_000, 0)
      """

      # More calls than can be nested, and each of them takes the place of the
      # one before it.
      assert value!(source) == 200_010_000
    end

    test "in a handler and in a block is one as well" do
      source = ~S"""
      ring("1")

      on :digit, key do
        count = fn count, n, total ->
          if n == 0, do: total, else: count.(count, n - 1, total + n)
        end

        count.(count, key * 5_000, 0)
      end
      """

      assert {:done, 112_507_500, _run} = Ampule.signal(ringing(source), :digit, 3)

      source = ~S"""
      main do
        count = fn count, n, total ->
          if n == 0, do: total, else: count.(count, n - 1, total + n)
        end

        count.(count, 15_000, 0)
      end
      """

      dialect = %Dialect{entries: [%{name: :main, key: nil, doc: nil}]}
      assert Ampule.eval(source, dialect: dialect, entry: :main) == {:ok, 112_507_500}
    end

    test "leaves its mark on the stack when the main flow itself makes it last" do
      source = "fail = fn n -> n + nil end\nfail.(1)"
      error = error!(source)

      assert [%{in: "the main flow", line: 2}] = error.report.stack
    end
  end
end
