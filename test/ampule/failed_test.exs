defmodule Ampule.FailedTest.Strict do
  @moduledoc false
  # A rule of the host that takes no struct.
  @spec check(term) :: {:error, String.t()}
  def check(_struct), do: {:error, "not today"}
end

defmodule Ampule.FailedTest do
  @moduledoc false
  # A run that failed and was kept: what is in it, that it is stored and loaded
  # like any other run, and that it does not go on.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Error
  alias Ampule.FailedTest.Strict
  alias Ampule.Report
  alias Ampule.Run
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Mark
  alias Ampule.Symbol
  alias Ampule.Test.Dialplan
  alias Ampule.Test.Toolbox

  # A tuple that is nested in itself 60 times is small in memory, and has 2^60
  # parts. With 18 times it has 2^18, which is over the limit of one value and
  # under that of one step.
  @grow "def grow(value, 0), do: value\ndef grow(value, n), do: grow({value, value}, n - 1)\n"
  @huge @grow <> "huge = grow(1, 60)\n"
  @large @grow <> "large = grow(1, 18)\n"

  @fn1 %{kind: :function, text: "#Function<fn/1 at t.amp:1:5>"}

  # What a run is kept with, for every reason that the documentation of
  # Ampule.Error lists: a script, the reason it fails for, and the values of the
  # script that the operation could not work on.
  @reasons [
    {~S|1 + nil|, :not_numbers, [1, nil]},
    {~S|-"a"|, :not_a_number, ["a"]},
    {~S|div(1.5, 2)|, :not_whole_numbers, [1.5, 2]},
    {~S|10 / 0|, :division_by_zero, [10]},
    {"def up(n), do: up(n * n)\nup(10)", :number_too_large, []},
    {~S|1.0e308 * 10.0|, :float_overflow, []},
    {~S|"a" <> 1|, :not_text, ["a", 1]},
    {~S|"#{{1, 2}}"|, :not_for_text, [{1, 2}]},
    {~S|1 < "a"|, :not_ordered, [1, "a"]},
    {~S|Enum.sort([3, "b"])|, :not_ordered, [3, "b"]},
    {~S|not 1|, :not_boolean, [1]},
    {~S|"yes" and true|, :not_boolean, ["yes"]},
    {~S|[1] ++ 2|, :not_lists, [[1], 2]},
    {~S|x = 2| <> "\n[1 | x]", :improper_list, [2]},
    {~S|x = [1]| <> "\n%{x | a: 1}", :not_a_map, [[1]]},
    {~S|%{{1, 2} => 3}|, :not_a_key, [{1, 2}]},
    {~S|x = %{"a" => 1}| <> "\nx.gold", :no_key, [%{"a" => 1}, :gold]},
    {~S|x = [1]| <> "\nx.gold", :no_field, [[1], :gold]},
    {~S|x = %SIP.URI{host: "Not A Name"}| <> "\nx", :invalid_struct, []},
    {~S(%{@account | plan: :free}), :cannot_build, []},
    {~S|x = 5| <> "\n%SIP.URI{x | port: 1}", :not_a_struct, [5]},
    {@grow <> ~S|%PBX.Note{text: "a", tags: [grow(1, 18)]}|, :struct_too_large, []},
    {~S|%PBX.Note{text: "a", tags: [fn -> 1 end]}|, :struct_cannot_hold, []},
    {~S|{:gold, x} = {:silver, 1}|, :no_match, [{:silver, 1}]},
    {"case [1, 2] do\n  [] -> 1\nend", :no_clause, [[1, 2]]},
    {"def f(1, 2), do: 3\nf(4, \"b\")", :no_function_clause, [4, "b"]},
    {"f = fn 1 -> 2 end\nf.(3)", :no_function_clause, [3]},
    {"with 1 <- 2 do\n  3\nelse\n  4 -> 5\nend", :no_with_clause, [2]},
    {"cond do\n  false -> 1\nend", :no_cond_clause, []},
    {~S|raise "two| <> "\nlines\"", :raised, ["two\nlines"]},
    {~S|<<1::3>>|, :not_whole_bytes, []},
    {"a = 3\na..1", :range_without_step, [3, 1]},
    {"x = 5\nx.()", :not_a_function, [5]},
    {"f = fn x -> x end\nf.(1, 2)", :wrong_arity, [@fn1]},
    {"def f(n), do: 1 + f(n + 1)\nf(0)", :call_depth, []},
    {~S|String.duplicate("ab", 600000)|, :value_too_large, []},
    {"Enum.to_list(1..70000)", :list_too_large, []},
    {~S|String.reverse(String.duplicate("ab", 100000))|, :too_much_work, []},
    {@huge <> "other = grow(1, 60)\nif huge == other, do: 1", :comparison_too_large, :too_large},
    {@large <> "large", :result_too_large, []},
    {"fn x -> x end", :result_cannot_leave,
     [%{kind: :function, text: "#Function<fn/1 at t.amp:1:1>"}]},
    {"length(5)", :bad_argument, [5]},
    {"1 in 2", :bad_argument, [2]},
    {~S|Enum.map([1], 2)|, :bad_argument, [2]},
    {~S|repeat("a", "b")|, :bad_argument, ["b"]},
    {~S|pick(1, "b")|, :bad_argument, ["b"]},
    {@large <> "echo(large)", :argument_too_large, :too_large},
    {@large <> "fetch(large)", :argument_too_large, :too_large},
    {"f = fn x -> x end\necho(f)", :argument_cannot_leave, [@fn1]},
    {"f = fn x -> x end\nfetch(f)", :argument_cannot_leave, [@fn1]},
    {@large <> "fetch(1)\nlarge", :state_too_large, :too_large},
    {~S|raises("no")|, :command_failed, []},
    {~S|%PBX.Note{text: "raise"}|, :check_failed, []},
    {~S|x = %PBX.Note{text: "bad text"}| <> "\n" <> ~S|"#{x}"|, :text_failed, []},
    {"gives(:pid)", :bad_result, []},
    {~S|pick(1)|, :bad_answer, []},
    {"on :poke, what do\n  what\nend\n\nfetch(1)", :bad_event, []}
  ]

  # These end no run of Ampule.run/2, or cannot be made by a test: the first
  # needs a mistake in Ampule, two are of Ampule.eval/2, and three of a runner.
  # A context that is refused has a test of its own.
  @elsewhere [:internal, :no_host, :out_of_steps, :out_of_memory, :stalled, :worker_failed] ++
               [:bad_context]

  # The dialect of the structs, and else the one with everything.
  defp dialect(source) do
    if source =~ ~r/SIP|PBX|@account/, do: Dialplan, else: Toolbox
  end

  # Runs a script to its error, with the answers that no script can take.
  defp failed(source, opts \\ []) do
    {dialect, opts} = Keyword.pop(opts, :dialect, dialect(source))
    program = compile!(source, dialect: dialect, file: "t.amp")
    opts = Keyword.merge([context: context(dialect), keep_failed: true], opts)

    case Ampule.run(program, opts) do
      {:waiting, %{effect: :pick}, run} -> Ampule.resume(run, self())
      {:waiting, %{effect: :fetch}, run} -> Ampule.signal(run, :poke, self())
      outcome -> outcome
    end
  end

  defp context(%Dialect{}), do: %{}
  defp context(dialect), do: dialect.context()

  defp stored!(run, opts \\ []) do
    assert {:ok, snapshot} = Ampule.dump(run, Keyword.take(opts, [:sign]))
    assert {:ok, loaded} = Ampule.load(snapshot, run.program, Keyword.take(opts, [:verify]))
    loaded
  end

  # That a run has these values, before and after it was stored, or that it held
  # too much.
  defp kept!(run, _error, :too_large), do: assert(Ampule.details(run) == {:error, :too_large})

  defp kept!(run, error, values) do
    assert {:ok, %Details{} = details} = Ampule.details(run)
    assert details.report == error.report
    assert length(details.failed_on) == length(values), inspect(details.failed_on)
    assert values |> Enum.zip_with(details.failed_on, &same?/2) |> Enum.all?()

    loaded = stored!(run)
    assert loaded == run
    assert Ampule.details(loaded) == {:ok, details}
  end

  # What a snapshot without a signature holds, and one with something else in it.
  defp state(<<"AMPR", 1, 0, _hash::binary-size(32), body::binary>>),
    do: :erlang.binary_to_term(body)

  defp forge(<<"AMPR", 1, 0, hash::binary-size(32), _body::binary>> = snapshot, change) do
    body = :erlang.term_to_binary(change.(state(snapshot)), minor_version: 2)
    <<"AMPR", 1, 0, hash::binary, body::binary>>
  end

  # A change of what a failed run says of its failure.
  defp forge_failure(snapshot, change),
    do: forge(snapshot, fn state -> put_elem(state, 6, change.(elem(state, 6))) end)

  defp same?(%{kind: kind, text: text}, %Mark{} = mark),
    do: {mark.kind, mark.text} == {kind, text}

  defp same?(value, given), do: value === given

  describe "what the operation failed on" do
    for {{_source, reason, _values}, index} <- Enum.with_index(@reasons) do
      test "is there for #{reason} (#{index})" do
        {source, reason, values} = Enum.at(@reasons, unquote(index))
        assert {:error, %Error{reason: ^reason} = error, run} = failed(source)
        assert run.status == :failed
        assert Ampule.where(run) == error.report
        kept!(run, error, values)
      end
    end

    test "has been looked at for every reason that an error can have" do
      listed =
        for line <- File.stream!("lib/ampule/error.ex"),
            [_all, cell] <- [Regex.run(~r/^  \| (`:[^|]+) \|/, line)],
            [_all, name] <- Regex.scan(~r/`:([a-z_]+)`/, cell),
            uniq: true,
            do: name

      tried = for {_source, reason, _values} <- @reasons, uniq: true, do: Atom.to_string(reason)
      elsewhere = Enum.map(@elsewhere, &Atom.to_string/1)

      assert length(listed) > 40
      assert Enum.sort(listed -- elsewhere) == Enum.sort(tried)
    end

    test "is there as it was, where the message has it cut" do
      source = """
      def answer(name), do: %{carrier: name, reason: String.duplicate("no", 50), status: :blocked}
      case answer("none") do
        %{status: :open} -> 1
      end
      """

      assert {:error, error, run} = failed(source)
      refute error.message =~ "blocked"
      assert {:ok, %{failed_on: [map], calls: [%{variables: []}]}} = Ampule.details(run)
      assert map[%Symbol{name: "status"}] == %Symbol{name: "blocked"}
      assert map[%Symbol{name: "reason"}] == String.duplicate("no", 50)
    end

    test "is a mark where it did not fit, and the other values are there" do
      # A run that holds little, and is given something huge that no variable has.
      source = @huge <> "def f(1, a, 2, b), do: {a, b}\nf(3, huge, \"four\", [huge])"
      assert {:error, %{reason: :no_function_clause}, run} = failed(source)
      # Here the main flow holds it, so the run does not fit.
      assert Ampule.details(run) == {:error, :too_large}

      source = """
      def grow(value, 0), do: value
      def grow(value, n), do: grow({value, value}, n - 1)
      def f(1, a, 2, b), do: {a, b}
      f(3, grow(1, 60), "four", [grow(1, 60)])
      """

      assert {:error, %{reason: :no_function_clause}, run} = failed(source)
      assert {:ok, details} = Ampule.details(run)
      cut = %Mark{kind: :too_large, text: "..."}
      assert details.failed_on == [3, cut, "four", cut]
      assert stored!(run) == run

      assert details |> Details.format() =~
               ~s|    failed on:\n        3\n        ...\n        "four"\n|
    end

    # After the first value that does not fit, one is looked at up to 64 parts.
    test "costs little for a call with many arguments that are huge" do
      names = Enum.map_join(1..200, ", ", &"a#{&1}")
      values = Enum.map_join(1..200, ", ", fn _number -> "g.()" end)

      source = """
      def grow(value, 0), do: value
      def grow(value, n), do: grow({value, value}, n - 1)
      def f(#{names}, 0), do: 1
      g = fn -> grow(1, 60) end
      f(#{values}, 1)
      """

      program = compile!(source, dialect: Toolbox)
      opts = [context: Toolbox.context()]
      {plain, {:error, _error, _run}} = work(fn -> Ampule.run(program, opts) end)

      {work, {:error, _error, run}} =
        work(fn -> Ampule.run(program, [keep_failed: true] ++ opts) end)

      assert {:ok, %{failed_on: values}} = Ampule.details(run)
      assert length(values) == 201
      assert List.last(values) == 1
      assert work - plain < 2_000_000
    end

    test "shows a hidden field as hidden, and with its value when that is asked for" do
      assert {:error, %{reason: :no_clause}, run} =
               failed("case @account do\n  1 -> 2\nend", dialect: Dialplan)

      assert {:ok, %{failed_on: [account]}} = Ampule.details(run)
      assert %PBX.Account{password: %Mark{kind: :hidden}} = account
      assert {:ok, %{failed_on: [account]}} = Ampule.details(run, hidden: true)
      assert %PBX.Account{password: "hunter2"} = account
    end
  end

  describe "a run that failed" do
    test "is not kept unless the host asks for it" do
      program = compile!("1 + nil")
      assert {:error, _error, %Run{keep_failed: false} = run} = Ampule.run(program)
      assert Ampule.details(run) == {:error, :not_kept}
      assert {:error, _error, ^run} = Ampule.run(program, keep_failed: false)

      assert_raise ArgumentError,
                   "dump is for a run that can go on, or one that failed and was started with " <>
                     "keep_failed: true, and this run has failed without that",
                   fn -> Ampule.dump(run) end

      for start <- [&Ampule.run/2, &Ampule.start/2] do
        assert_raise ArgumentError,
                     "the option :keep_failed takes true or false, got: :yes",
                     fn -> start.(program, keep_failed: :yes) end
      end
    end

    test "has its calls and their variables, as they were" do
      source = """
      def total(order, rate) do
        tax = div(order.amount * rate, 100)
        Enum.map([1, tax], fn x -> x + order.name end)
      end

      order = %{amount: 5000, name: "Ada"}
      list = total(order, 21)
      list
      """

      assert {:error, _error, run} = failed(source)
      assert {:ok, details} = Ampule.details(stored!(run))

      assert Details.format(details, source: source) == """
             ** (script error) arithmetic needs numbers, but this is 1 and "Ada"
                 t.amp:3:32: in a function in total/2
                   |
                 3 |   Enum.map([1, tax], fn x -> x + order.name end)
                   |                                ^
                     order = %{amount: 5000, name: "Ada"}
                     x = 1
                 called from total/2, t.amp:3, through Enum.map
                     order = %{amount: 5000, name: "Ada"}
                     rate = 21
                     tax = 1050
                 called from the main flow, t.amp:7
                     order = %{amount: 5000, name: "Ada"}
                 failed on:
                     1
                     "Ada"
                 context:
                     level = 3
                     settings = %{retries: 2}
                     tags = [:gold, :new]
                     user = "ada"\
             """
    end

    test "is remembered to be kept by a run that waits, is paused and is stored" do
      program = compile!("a = pick(1)\nb = pick(2)\na + b", dialect: Toolbox)
      opts = [context: Toolbox.context(), keep_failed: true, steps: 1]

      assert {:paused, :slice, run} = Ampule.run(program, opts)
      assert {:waiting, _request, run} = run |> stored!() |> Ampule.continue()
      assert run.keep_failed
      assert {:waiting, _request, run} = run |> stored!() |> Ampule.resume(7)

      assert {:error, %{reason: :bad_answer} = error, run} =
               run |> stored!() |> Ampule.resume("no")

      loaded = stored!(run)
      assert Ampule.where(loaded) == error.report
      assert error.report.host != nil
      assert {:ok, %{calls: [%{variables: [%{name: "a", value: 7}]}]}} = Ampule.details(loaded)
      assert {loaded.steps, loaded.effects} == {run.steps, %{pick: 2}}
    end

    test "is kept when the host asks for that at the time it loads the run" do
      program = compile!("a = pick(1)\na + nil", dialect: Toolbox)
      assert {:waiting, _request, run} = Ampule.run(program, context: Toolbox.context())
      assert {:ok, snapshot} = Ampule.dump(run)

      # Without the option nothing of it is written.
      assert tuple_size(state(snapshot)) == 7

      assert {:ok, ^run} = Ampule.load(snapshot, program)
      assert {:ok, ^run} = Ampule.load(snapshot, program, keep_failed: false)
      assert {:ok, kept} = Ampule.load(snapshot, program, keep_failed: true)
      assert kept == %{run | keep_failed: true}

      assert {:error, _error, failed} = Ampule.resume(kept, 1)
      assert {:ok, %{failed_on: [1, nil]}} = Ampule.details(failed)

      # A run that was started with it has it, whatever the host says later.
      assert {:ok, snapshot} = Ampule.dump(kept)
      assert {:ok, ^kept} = Ampule.load(snapshot, program, keep_failed: false)

      assert_raise ArgumentError,
                   "the option :keep_failed takes true or false, got: nil",
                   fn -> Ampule.load(snapshot, program, keep_failed: nil) end
    end

    test "takes no more steps for being kept" do
      program = compile!("def f(n), do: if(n == 0, do: nil + 1, else: f(n - 1))\nf(50)")
      assert {:error, error, plain} = Ampule.run(program)
      assert {:error, ^error, kept} = Ampule.run(program, keep_failed: true)
      assert plain.steps == kept.steps
    end

    test "does not go on, as it came and as it was loaded" do
      assert {:error, _error, run} = failed("on :poke, what do\n  what\nend\n\nx = fetch(1)\nx")

      for run <- [run, stored!(run)] do
        for go_on <- [
              &Ampule.continue/1,
              &Ampule.resume(&1, 1),
              &Ampule.signal(&1, :poke, 1),
              &Ampule.grant(&1, steps: 10)
            ] do
          error = assert_raise ArgumentError, fn -> go_on.(run) end
          assert error.message =~ "has failed"
        end
      end
    end

    test "is told apart from one that ended with a value" do
      assert {:done, 3, run} = Ampule.run(compile!("1 + 2"), keep_failed: true)
      assert Ampule.details(run) == {:error, :ended}

      assert_raise ArgumentError,
                   "dump is for a run that can go on, or one that failed, and this run has ended",
                   fn -> Ampule.dump(run) end
    end

    # A run is plain data, and a failed one stays so: what it holds is small in
    # memory and would be 2^60 parts in a message.
    test "is small, whatever it held" do
      assert {:error, _error, run} = failed(@huge <> "x = [huge, nil + 1]\nx")
      assert :erts_debug.flat_size(%{run | program: nil}) < 1_000
      assert Ampule.details(run) == {:error, :too_large}
      assert {:error, %Error{reason: :state_too_large} = error} = Ampule.dump(run)

      assert error.message ==
               "the run held more than 100000 parts where it failed, so it cannot be stored"

      assert %Report{kind: :error, hint: nil, at: %{line: 4}} = error.report
    end

    test "is counted without anything being built" do
      program = compile!(@huge <> "x = [huge, nil + 1]\nx")
      {plain, {:error, _error, _run}} = work(fn -> Ampule.run(program) end)
      {work, {:error, _error, _run}} = work(fn -> Ampule.run(program, keep_failed: true) end)
      assert work - plain < 2_000_000
    end

    test "is kept at the deepest place that calls can come to" do
      source = "def f(n), do: 1 + f(n + 1)\nf(0)"
      assert {:error, %{reason: :call_depth}, run} = failed(source, limits: [call_depth: 50])
      loaded = stored!(run)
      assert loaded == run
      assert {:ok, %{calls: calls, more_calls: 1}} = Ampule.details(loaded)
      assert length(calls) == 50
    end

    test "inside a handler says where the script waited" do
      source = "on :poke, what do\n  what + nil\nend\n\nx = 1\nfetch(x)"
      program = compile!(source, dialect: Toolbox, file: "t.amp")
      opts = [context: Toolbox.context(), keep_failed: true]
      assert {:waiting, _request, run} = Ampule.run(program, opts)
      assert {:error, error, run} = Ampule.signal(run, :poke, 5)
      assert error.report.waiting.at.line == 6
      assert Ampule.where(stored!(run)) == error.report
    end

    test "that could not start has its report, and nothing else" do
      dialect = %Dialect{context: [price: {:integer, 0, 10}]}
      program = compile!("@price * 2", dialect: dialect)
      opts = [context: %{price: "ten"}, keep_failed: true]
      assert {:error, %{reason: :bad_context} = error, run} = Ampule.run(program, opts)
      loaded = stored!(run)
      assert loaded == run
      assert {:ok, details} = Ampule.details(loaded)
      assert details == %Details{report: error.report, calls: []}
      assert Details.format(details) == "** (script error) " <> error.message
      assert inspect(details) == "#Ampule.Run.Details<failed, 0 calls>"
    end
  end

  describe "the snapshot of a run that failed" do
    setup do
      assert {:error, error, run} = failed("price = 5\nprice + nil")
      assert {:ok, snapshot} = Ampule.dump(run)
      %{error: error, run: run, snapshot: snapshot}
    end

    test "is signed like any other", %{run: run, snapshot: snapshot} do
      assert {:ok, signed} = Ampule.dump(run, sign: "key")
      assert Ampule.load(signed, run.program, verify: "key") == {:ok, run}
      assert Ampule.load(signed, run.program, verify: "other") == {:error, :bad_signature}
      assert Ampule.load(snapshot, run.program, verify: "key") == {:error, :bad_signature}
    end

    # The binary that a run keeps is written anew when the run is loaded. It
    # would otherwise carry the limits that a stranger wrote into a snapshot that
    # the host signs, and those are taken as they are.
    test "does not bring limits of a stranger under the signature of the host", context do
      %{run: run, snapshot: snapshot} = context

      large =
        forge(snapshot, fn state ->
          limits = state |> elem(0) |> put_elem(6, 1_000_000) |> put_elem(3, 8_000_000)
          put_elem(state, 0, limits)
        end)

      assert Ampule.load(large, run.program) == {:ok, run}
      assert {:ok, loaded} = Ampule.load(large, run.program)
      assert Ampule.dump(loaded, sign: "key") == Ampule.dump(run, sign: "key")
    end

    test "asks the host about its structs when it is loaded, and not when it is looked into" do
      source = ~S|uri = %SIP.URI{host: "example.com"}| <> "\nuri + 1"
      assert {:error, _error, run} = failed(source)
      assert {:ok, snapshot} = Ampule.dump(run)

      # The host has another rule today: no URI is one.
      strict = Map.update!(Dialplan.__dialect__(), :structs, &strict/1)
      program = compile!(source, dialect: strict, file: "t.amp")
      assert program.hash == run.program.hash

      assert {:error, {:invalid_struct, "SIP.URI: not today"}} = Ampule.load(snapshot, program)
      assert {:ok, details} = Ampule.details(run)
      assert [%SIP.URI{host: "example.com"}, 1] = details.failed_on
      assert Ampule.details(%{run | program: program}) == {:ok, details}
    end

    defp strict(structs) do
      for struct <- structs do
        if struct.module == SIP.URI,
          do: %{struct | check: &Strict.check/1},
          else: struct
      end
    end

    test "that somebody changed is refused, or is a run that failed", context do
      %{run: run, snapshot: snapshot} = context
      {:failed, place, said, values} = elem(state(snapshot), 6)
      {id, env, k} = place

      refused = fn change -> Ampule.load(forge_failure(snapshot, change), run.program) end
      failed = fn place, said, values -> fn _old -> {:failed, place, said, values} end end
      long = String.duplicate("a", 10_001)

      for {change, why} <- [
            {failed.({9_999, env, k}, said, values),
             "it names a node that the program does not have"},
            {failed.({id, env}, said, values), "it does not say where the run failed"},
            {failed.({id, :a, k}, said, values), "the variables are not slots with values"},
            {failed.(place, "said", values), "it does not say what went wrong"},
            {failed.(place, {nil, nil, nil}, values),
             "a text of the report is not a text within the limit"},
            {failed.(place, {long, nil, nil}, values),
             "a text of the report is not a text within the limit"},
            {failed.(place, {<<255>>, nil, nil}, values),
             "a text of the report is not a text within the limit"},
            {failed.(place, {"a", false, nil}, values),
             "a text of the report is not a text within the limit"},
            {failed.(place, {"a", nil, false}, values),
             "it does not say what went wrong in the host"},
            {failed.(place, {"a", nil, {"b", List.duplicate("c", 21)}}, values),
             "the frames of the host are not a list of a few"},
            {failed.(place, {"a", nil, {"b", [1]}}, values),
             "a text of the report is not a text within the limit"},
            {failed.(place, said, List.duplicate(1, 256)),
             "what the run failed on is not a list of a few values"},
            {failed.(place, said, 5), "what the run failed on is not a list of a few values"},
            {failed.(place, said, [{:cut}]), "it holds something that a script cannot hold"},
            {failed.(place, said, [Enum.to_list(1..100_000)]),
             "the run holds more parts than its limit"}
          ] do
        assert refused.(change) == {:error, {:damaged, why}}
      end

      # A value is not a mark, wherever else it stands.
      assert {:error, {:damaged, _why}} = refused.(failed.({id, [0, :cut], k}, said, values))

      assert {:ok, loaded} = refused.(failed.(place, said, [:cut, 1]))
      assert {:ok, %{failed_on: [%Mark{kind: :too_large}, 1]}} = Ampule.details(loaded)
      assert stored!(loaded) == loaded
    end

    test "has to say that the run was to be kept", %{run: run, snapshot: snapshot} do
      changed = forge(snapshot, &Tuple.delete_at(&1, 7))

      assert Ampule.load(changed, run.program) ==
               {:error, {:damaged, "the run failed and was not one to be kept"}}

      for last <- [false, nil, 1] do
        changed = forge(snapshot, &put_elem(&1, 7, last))
        assert {:error, {:damaged, _why}} = Ampule.load(changed, run.program)
      end
    end

    # A report is printed and logged as it is.
    test "gives a report without a character that steers a terminal", context do
      %{run: run, snapshot: snapshot} = context

      said = {"a\e[2Jb\nc", "d\ne", {"f\u{202E}g", ["h\ri"]}}
      changed = forge_failure(snapshot, &put_elem(&1, 2, said))
      assert {:ok, loaded} = Ampule.load(changed, run.program)

      assert %Report{message: "a [2Jb c", hint: "d e", host: host} = Ampule.where(loaded)
      assert host == %{message: "f g", stack: ["h i"]}
      assert stored!(loaded) == loaded
    end

    test "has a text cut that no report should have" do
      long = String.duplicate("é", 6_000)
      assert {:error, _error, run} = failed("1 + nil")
      report = %{Ampule.where(run) | message: long}

      kept = Ampule.Snapshot.keep(run, report, nil, [])
      run = Run.keep(run, :failed, {:failed, report, kept}, run.steps)
      message = Ampule.where(stored!(run)).message
      assert String.valid?(message) and byte_size(message) <= 10_000
      assert String.ends_with?(message, "é...")
    end
  end
end
