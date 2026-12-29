defmodule Ampule.SnapshotTest do
  @moduledoc false
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Error
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Symbol
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  defp program(source, opts \\ []),
    do: compile!(source, Keyword.merge([dialect: Toolbox, file: "t.amp"], opts))

  defp start(source, opts \\ []),
    do: source |> program() |> Ampule.run([context: @context] ++ opts)

  # Writes a run out and reads it back. The run that comes back is the same in
  # everything.
  defp stored!(%Run{} = run, opts \\ []) do
    assert {:ok, snapshot} = Ampule.dump(run, Keyword.take(opts, [:sign]))
    assert {:ok, loaded} = Ampule.load(snapshot, run.program, Keyword.take(opts, [:verify]))
    assert loaded == run
    loaded
  end

  # Lets a run go on one step at a time, and stores it at every stop.
  defp stored_at_every_step(outcome, stops \\ 0)

  defp stored_at_every_step({:paused, :slice, run}, stops),
    do: stored_at_every_step(Ampule.continue(stored!(run), steps: 1), stops + 1)

  defp stored_at_every_step({:waiting, request, run}, stops) do
    loaded = stored!(run)
    assert loaded.request == request
    {:reply, answer} = Host.reply(request)
    stored_at_every_step(Ampule.resume(loaded, answer, steps: 1), stops + 1)
  end

  defp stored_at_every_step(outcome, stops), do: {outcome, stops}

  # What a snapshot without a signature holds, and a snapshot that holds
  # something else, as somebody could make it who can write where the host keeps
  # its snapshots.
  defp state(<<"AMPR", 1, 0, _hash::binary-size(32), body::binary>>),
    do: :erlang.binary_to_term(body)

  defp forged(<<"AMPR", 1, 0, hash::binary-size(32), _body::binary>>, state),
    do: <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>

  defp forge(snapshot, change), do: forged(snapshot, change.(state(snapshot)))

  # A snapshot with a name where the atom :a_name_in_this_place is written. The
  # name is put into the binary by hand, as a stranger writes it: it need not
  # be an atom of this VM, and the test does not make it one.
  defp named(snapshot, name) do
    place = Atom.to_string(:a_name_in_this_place)
    [before, rest] = :binary.split(snapshot, <<119, byte_size(place), place::binary>>)
    <<before::binary, 119, byte_size(name), name::binary, rest::binary>>
  end

  # Lets a run go on in calls of 1,000 steps, to where it owes more than `steps`
  # or stops for something else. With it comes the number of calls.
  defp until_it_owes(outcome, steps, calls \\ 0)

  defp until_it_owes({:paused, :slice, run} = paused, steps, calls) do
    {_machine, owed} = Run.kept(run)

    if owed > steps,
      do: {paused, calls},
      else: until_it_owes(Ampule.continue(run, steps: 1_000), steps, calls + 1)
  end

  defp until_it_owes(stopped, _steps, calls), do: {stopped, calls}

  # Calls a function of Ampule in a way that its spec does not allow.
  defp misuse(function, arguments), do: apply(Ampule, function, arguments)

  @rich ~S"""
  def total(list, sum) do
    case list do
      [] -> sum
      [first | rest] -> total(rest, sum + first)
    end
  end

  def label_of(user) do
    name = user.name
    label = if user.age >= 18 and not (name == ""), do: "adult", else: "minor"
    "#{name} (#{label}) #{-user.age}"
  end

  scale = 3
  triple = fn n -> n * scale end
  twice = fn f, n -> f.(f.(n)) end
  user = %{name: ask("name?"), age: pick(20, 40)}
  older = %{user | age: user.age + 1}
  numbers = [triple.(1), add(2, 3) | [total([4, 5, 6], 0)]]
  {first, _rest} = {numbers, :gold}
  flag = @level > 2 or false
  notify(@user, label_of(older))
  review(%{numbers: first, flag: flag, half: half(3.0), nine: twice.(triple, 1), big: 1_000_000_000_000 * 1_000_000_000_000, tags: @tags})
  """

  describe "a run that waits" do
    test "comes back as it was" do
      {:waiting, request, run} = start("x = {1, :gold}\n[x, ask(\"who?\")]")
      loaded = stored!(run)

      assert %Run{status: :waiting, request: ^request} = loaded
      assert Ampule.where(loaded) == Ampule.where(run)
      assert {:done, [{1, :gold}, "ada"], done} = Ampule.resume(loaded, "ada")
      assert {:done, [{1, :gold}, "ada"], straight} = Ampule.resume(run, "ada")
      assert done.steps == straight.steps
    end

    test "is small when it is written out" do
      {:waiting, %Request{effect: :review}, run} =
        start("document = %{title: \"the plan\", pages: 3}\nreview(document)")

      {:ok, snapshot} = Ampule.dump(run)

      assert byte_size(snapshot) < 450
    end

    test "holds nothing of the program but its hash" do
      {:waiting, _request, run} =
        start(~S|ask("who?") <> "a text that the script does not hold yet"|)

      {:ok, snapshot} = Ampule.dump(run)

      assert <<"AMPR", 1, 0, hash::binary-size(32), _body::binary>> = snapshot
      assert hash == run.program.hash
      refute snapshot =~ "does not hold yet"
      refute snapshot =~ "t.amp"
    end

    test "keeps its counters, its quotas and its limits" do
      {:waiting, _request, run} =
        ~S|[notify("a"), notify("b"), ask("c")]|
        |> start(limits: [run_steps: 5_000, value_bytes: 2_000, integer_bits: 70])
        |> Ampule.drive(fn
          %Request{effect: :notify} -> {:reply, :ok}
          %Request{effect: :ask} -> :park
        end)

      loaded = stored!(Ampule.grant(run, quota: [notify: 4], steps: 11))

      assert loaded.effects == %{notify: 2, ask: 1}
      assert loaded.quotas == %{notify: 7}
      assert loaded.request.id == 3
      assert loaded.steps == run.steps
      assert %{run_steps: 5_011, value_bytes: 2_000, integer_bits: 70} = loaded.limits
    end

    test "keeps its context" do
      {:waiting, _request, run} = start("ask(@user)\n{@user, @level, @tags, @settings.retries}")
      loaded = stored!(run)

      assert {:done, {"ada", 3, [:gold, %Symbol{name: "new"}], 2}, _run} =
               Ampule.resume(loaded, "x")
    end

    test "can be stored at every step of a script, and ends as if it never was" do
      program = program(@rich)
      straight = program |> Ampule.run(context: @context) |> Ampule.drive(&Host.reply/1)
      assert {:done, {:approved, "editors"}, _run} = straight

      {stored, stops} = stored_at_every_step(Ampule.run(program, context: @context, steps: 1))

      assert summary(stored) == summary(straight)
      assert stops > 150
    end

    test "can be stored at every step of a loop with calls inside calls" do
      source = ~S"""
      def count(n) do
        if n == 0, do: pick(0, 0), else: 1 + count(n - 1)
      end

      def spin(n, sum) do
        if n == 0, do: sum, else: spin(n - 1, sum + fetch(n))
      end

      {count(6), spin(6, 0)}
      """

      program = program(source)
      straight = program |> Ampule.run(context: @context) |> Ampule.drive(&Host.reply/1)
      assert {:done, {6, 21}, _run} = straight

      {stored, _stops} = stored_at_every_step(Ampule.run(program, context: @context, steps: 1))
      assert summary(stored) == summary(straight)
    end

    test "can be stored at every step of a script that goes through every branch" do
      program = program(branching())
      straight = program |> Ampule.run(context: @context) |> Ampule.drive(&Host.reply/1)
      assert {:done, value, _run} = straight
      assert value == branching_result()

      {stored, stops} = stored_at_every_step(Ampule.run(program, context: @context, steps: 1))

      assert summary(stored) == summary(straight)
      assert stops > 200
    end

    test "can be stored in the middle of with, and goes on with the step it was at" do
      source = ~S"""
      with {:ok, a} <- {:ok, pick(1, 3)},
           b when b > a <- pick(10, 20),
           "re: " <> rest <- ask("x") do
        {a, b, rest}
      else
        other -> {:no, other}
      end
      """

      {:waiting, %{effect: :pick, args: [1, 3]}, run} = start(source)
      {:waiting, %{effect: :pick, args: [10, 20]}, run} = Ampule.resume(stored!(run), 2)
      {:waiting, %{effect: :ask}, run} = Ampule.resume(stored!(run), 15)

      assert {:done, {2, 15, "x"}, _run} = Ampule.resume(stored!(run), "re: x")
      assert {:done, {%Symbol{name: "no"}, "other"}, _run} = Ampule.resume(stored!(run), "other")
    end
  end

  describe "a run that is paused" do
    test "comes back as it was, with what its script holds" do
      source = ~S"""
      def loop(n, held), do: loop(n + 1, held)

      double = fn x -> x * 2 end
      loop(0, {double, [1.5, -7, "text", :gold, :bronze, nil, true], %{1 => "one", "two" => 2, three: 3.0}, 1_267_650_600_228_229_401_496_703_205_376})
      """

      {:paused, :slice, run} = start(source, steps: 500)
      loaded = stored!(run)

      assert Ampule.where(loaded) == Ampule.where(run)

      assert summary(Ampule.continue(loaded, steps: 777)) ==
               summary(Ampule.continue(run, steps: 777))
    end

    test "comes back with the steps it owes" do
      {:paused, :slice, run} =
        start("x = [1, 2, 3, 4, 5, 6, 7, 8] == [1, 2, 3, 4, 5, 6, 7, 9]\nx", steps: 20)

      loaded = stored!(run)

      assert summary(Ampule.continue(loaded, steps: 1)) == summary(Ampule.continue(run, steps: 1))
    end

    test "at a quota comes back with the arguments that are worked out" do
      outcome =
        ~S|[notify("a"), notify("b"), notify("c"), notify(ask("to?"), "d")]|
        |> start()
        |> Ampule.drive(&Host.reply/1)

      assert {:paused, {:quota, :notify}, run} = outcome
      loaded = stored!(run)

      assert Ampule.where(loaded).message == "the quota of notify/2 is used up"
      assert {:paused, {:quota, :notify}, ^loaded} = Ampule.continue(loaded)

      # The question is not asked again.
      assert {:waiting, %Request{id: 5, effect: :notify, args: ["re: to?", "d"]}, _run} =
               loaded |> Ampule.grant(quota: [notify: 1]) |> Ampule.continue()
    end

    test "with an answer that it has not worked on comes back with the answer" do
      {:waiting, _request, run} = start(~S|ask("who?") <> "!"|, limits: [run_steps: 13])
      {:paused, :budget, paused} = Ampule.resume(run, "ada")
      loaded = stored!(paused)

      assert {:done, "ada!", _run} = loaded |> Ampule.grant(steps: 100) |> Ampule.continue()
    end

    test "cannot be written out while it holds more than the limit" do
      source = ~S"""
      def grow(list, n), do: (if n == 0, do: list, else: grow(list ++ list, n - 1))
      def spin(n, held), do: spin(n + 1, held)

      spin(0, grow([1], 17))
      """

      {:paused, :budget, run} = start(source, limits: [run_steps: 200_000])

      assert {:error, %Error{reason: :state_too_large} = error} = Ampule.dump(run)

      assert error.message ==
               "the run holds more than 100000 parts where it stands, so it cannot be stored now"

      assert error.report.kind == :error
      assert error.report.at.in == "spin/2"
      assert run.status == :paused
      assert {:paused, :budget, _run} = run |> Ampule.grant(steps: 10) |> Ampule.continue()
    end

    test "counts what is shared as often as it is held" do
      source = ~S"""
      def pair(value, n), do: (if n == 0, do: value, else: pair({value, value}, n - 1))
      def spin(n, held), do: spin(n + 1, held)

      spin(0, pair(1, 18))
      """

      # In memory this value is 18 pairs. Written out it is half a million parts.
      {:paused, :slice, run} = start(source, steps: 500)

      {work, result} = work(fn -> Ampule.dump(run) end)
      assert {:error, %Error{reason: :state_too_large}} = result
      assert work < 2_000_000
    end
  end

  describe "dump/2" do
    test "raises for a run that has ended, and for a key that is none" do
      {:done, 3, done} = start("1 + 2")
      {:error, _error, failed} = start("1 + nil")
      {:waiting, _request, run} = start(~S|ask("x")|)

      assert_raise ArgumentError,
                   "dump is for a run that can go on, or one that failed, and this run has ended",
                   fn ->
                     Ampule.dump(done)
                   end

      assert_raise ArgumentError,
                   "dump is for a run that can go on, or one that failed and was started with " <>
                     "keep_failed: true, and this run has failed without that",
                   fn ->
                     Ampule.dump(failed)
                   end

      for key <- ["", :key, 5] do
        assert_raise ArgumentError,
                     "the option :sign takes a key, as a binary that is not empty",
                     fn -> misuse(:dump, [run, [sign: key]]) end
      end

      assert_raise ArgumentError, ~r/unknown keys \[:key\]/, fn ->
        misuse(:dump, [run, [key: "x"]])
      end
    end
  end

  describe "a signature" do
    setup do
      {:waiting, _request, run} = start(~S|ask("who?") <> "!"|)
      {:ok, signed} = Ampule.dump(run, sign: "the key of the host")
      {:ok, plain} = Ampule.dump(run)
      %{run: run, signed: signed, plain: plain}
    end

    test "is checked with the key it was made with", %{run: run, signed: signed} do
      assert {:ok, loaded} = Ampule.load(signed, run.program, verify: "the key of the host")
      assert loaded == run
      assert Ampule.load(signed, run.program, verify: "another key") == {:error, :bad_signature}
    end

    test "is 32 bytes after the hash of the program", %{signed: signed, plain: plain} do
      assert byte_size(signed) == byte_size(plain) + 32

      assert <<"AMPR", 1, 1, _hash::binary-size(32), _mac::binary-size(32), body::binary>> =
               signed

      assert <<"AMPR", 1, 0, _hash::binary-size(32), ^body::binary>> = plain
    end

    test "is asked for by a host that verifies", %{run: run, plain: plain} do
      assert Ampule.load(plain, run.program, verify: "the key of the host") ==
               {:error, :bad_signature}
    end

    test "is not looked at by a host that does not verify", %{run: run, signed: signed} do
      assert {:ok, loaded} = Ampule.load(signed, run.program)
      assert loaded == run
    end

    test "does not fit a snapshot that was changed", %{run: run, signed: signed} do
      size = byte_size(signed)

      # One bit of every byte after the mark of the form: in the hash of the
      # program, in the signature, and in what the snapshot holds.
      for at <- 6..(size - 1) do
        <<before::binary-size(^at), byte, rest::binary>> = signed
        changed = <<before::binary, Bitwise.bxor(byte, 1), rest::binary>>

        assert Ampule.load(changed, run.program, verify: "the key of the host") ==
                 {:error, :bad_signature}
      end
    end

    test "covers the program that the run belongs to", %{run: run, signed: signed} do
      other = program(~S|ask("who?") <> "?"|)
      <<head::binary-size(6), _hash::binary-size(32), rest::binary>> = signed
      moved = <<head::binary, other.hash::binary, rest::binary>>

      assert Ampule.load(moved, other, verify: "the key of the host") == {:error, :bad_signature}
      assert Ampule.load(signed, run.program, verify: "the key of the host") |> elem(0) == :ok
    end

    test "needs a key that is one", %{run: run, signed: signed} do
      for key <- ["", :key, 5] do
        assert_raise ArgumentError,
                     "the option :verify takes a key, as a binary that is not empty",
                     fn -> misuse(:load, [signed, run.program, [verify: key]]) end
      end
    end
  end

  describe "the program of a snapshot" do
    setup do
      {:waiting, _request, run} = start(~S|ask("who?") <> "!"|)
      {:ok, snapshot} = Ampule.dump(run)
      %{run: run, snapshot: snapshot}
    end

    test "can come from a function that is given its hash", %{run: run, snapshot: snapshot} do
      programs = %{run.program.hash => run.program}

      assert {:ok, loaded} = Ampule.load(snapshot, &Map.get(programs, &1))
      assert loaded == run

      assert Ampule.load(snapshot, fn _hash -> nil end) ==
               {:error, {:unknown_program, run.program.hash}}
    end

    test "is the one that the run was started with", %{run: run, snapshot: snapshot} do
      other = program(~S|ask("who?") <> "?"|)

      assert Ampule.load(snapshot, other) == {:error, {:unknown_program, run.program.hash}}

      assert_raise ArgumentError,
                   ~r/^the function given to load\/3 gives the program with the hash it is asked for, or nil, got: /,
                   fn -> Ampule.load(snapshot, fn _hash -> other end) end

      assert_raise ArgumentError, ~r/^the function given to load\/3 gives/, fn ->
        misuse(:load, [snapshot, fn _hash -> :nope end])
      end
    end

    test "can be the same script, compiled again", %{snapshot: snapshot} do
      again = program(~S|ask("who?") <> "!"|, file: "another name.amp")

      assert {:ok, loaded} = Ampule.load(snapshot, again)
      assert {:done, "ada!", _run} = Ampule.resume(loaded, "ada")
    end

    test "can be loaded from where it was stored", %{run: run, snapshot: snapshot} do
      {:ok, program} = run.program |> Program.dump() |> Program.load(Toolbox)

      assert {:ok, loaded} = Ampule.load(snapshot, program)
      assert {:done, "ada!", _run} = Ampule.resume(loaded, "ada")
    end
  end

  describe "the dialect of a snapshot" do
    @waits ~S"""
    seen = @visits + 1
    answer = wait_for("the key")
    {seen, answer}
    """

    # The same script, stored with one dialect and loaded with another.
    defp reloaded(before, later, context \\ %{visits: 7, name: "ada"}) do
      {:waiting, _request, run} =
        @waits |> compile!(dialect: before) |> Ampule.run(context: context)

      {:ok, snapshot} = Ampule.dump(run)
      Ampule.load(snapshot, compile!(@waits, dialect: later))
    end

    defp dialect(changes) do
      struct!(
        %Dialect{
          context: [visits: {:integer, 0, 100}, name: {:text, 20}],
          effects: [
            %{
              name: :wait_for,
              params: [what: {:text, 100}],
              defaults: [],
              result: {:text, 100},
              quota: 5,
              savepoint: false,
              doc: nil
            }
          ]
        },
        changes
      )
    end

    test "can have gained a name of the context, an effect and a savepoint" do
      later =
        dialect(
          context: [visits: {:integer, 0, 100}, name: {:text, 20}],
          effects: [
            %{hd(dialect([]).effects) | savepoint: true},
            %{hd(dialect([]).effects) | name: :other}
          ]
        )

      assert {:ok, loaded} = reloaded(dialect([]), later)
      assert %Request{effect: :wait_for, args: ["the key"], savepoint: true} = loaded.request
      assert {:done, {8, "x"}, _run} = Ampule.resume(loaded, "x")
    end

    test "can have lost a name of the context that the script does not read" do
      later = dialect(context: [visits: {:integer, 0, 100}])

      assert {:ok, loaded} = reloaded(dialect([]), later)
      assert {:done, {8, "x"}, _run} = Ampule.resume(loaded, "x")
    end

    # Whoever can change a snapshot can give its context any number of names
    # that the dialect does not declare. The value of each was read with the
    # whole limit of parts and then dropped: 10 million reductions for these 25.
    test "does not look at the value of a name of the context that it does not declare" do
      program = compile!(@waits, dialect: dialect([]))
      {:waiting, _request, run} = Ampule.run(program, context: %{visits: 7, name: "ada"})
      {:ok, snapshot} = Ampule.dump(run)

      value = List.duplicate(0, 49_900)
      more = Enum.flat_map(1..25, &["gone_#{&1}", value])
      stuffed = forge(snapshot, &put_elem(&1, 5, elem(&1, 5) ++ more))

      {work, result} = work(fn -> Ampule.load(stuffed, program) end)

      assert result == {:ok, run}
      assert work < 500_000

      # Such a value is dropped whatever it is, also when no script can hold it.
      odd = forge(snapshot, &put_elem(&1, 5, elem(&1, 5) ++ ["gone", {1, 2}]))
      assert Ampule.load(odd, program) == {:ok, run}
    end

    test "cannot have narrowed the type of a value that the run holds" do
      later = dialect(context: [visits: {:integer, 0, 5}, name: {:text, 20}])

      assert reloaded(dialect([]), later) ==
               {:error, {:damaged, "the context has a value for @visits that is not of its type"}}
    end

    test "cannot have narrowed the type of an argument of the request" do
      later = dialect(effects: [%{hd(dialect([]).effects) | params: [what: {:text, 3}]}])

      assert reloaded(dialect([]), later) ==
               {:error,
                {:damaged, "the arguments of the request are not what the effect declares"}}
    end

    test "decides what an answer must be when the run goes on" do
      later = dialect(effects: [%{hd(dialect([]).effects) | result: {:integer, 0, 9}}])

      assert {:ok, loaded} = reloaded(dialect([]), later)
      assert {:done, {8, 5}, _run} = Ampule.resume(loaded, 5)
      assert {:error, %Error{reason: :bad_answer}, _run} = Ampule.resume(loaded, "x")
    end

    test "knows the atoms that the run holds as it knows them now" do
      source = "x = :loud\nwait_for(\"it\")\nx"
      before = dialect([])
      later = dialect(vocabulary: [:loud])

      {:waiting, _request, run} =
        source |> compile!(dialect: before) |> Ampule.run(context: %{visits: 1, name: "a"})

      {:ok, snapshot} = Ampule.dump(run)
      {:ok, loaded} = Ampule.load(snapshot, compile!(source, dialect: later))

      assert {:done, %Symbol{name: "loud"}, _run} = Ampule.resume(run, "x")
      assert {:done, :loud, _run} = Ampule.resume(loaded, "x")
    end
  end

  describe "load/3" do
    setup do
      {:waiting, _request, run} = start("x = {1, :gold}\n[ask(\"who?\"), @level, x]")
      {:ok, snapshot} = Ampule.dump(run)
      %{run: run, snapshot: snapshot, program: run.program}
    end

    test "refuses what is not a snapshot", %{snapshot: snapshot, program: program} do
      <<"AMPR", 1, 0, rest::binary>> = snapshot

      for binary <- [
            "",
            "AMP",
            "AMPR",
            "something else",
            <<0, 1, 2>>,
            "AMPP" <> <<1, 0>> <> rest,
            <<"AMPR", 1, 2>> <> rest,
            <<"AMPR", 1, 0, "short">>,
            <<"AMPR", 1, 1>> <> binary_part(rest, 0, 40)
          ] do
        assert Ampule.load(binary, program) == {:error, :not_a_snapshot}
      end
    end

    test "refuses a form of another version", %{snapshot: snapshot, program: program} do
      <<"AMPR", 1, rest::binary>> = snapshot

      assert Ampule.load(<<"AMPR", 2, rest::binary>>, program) == {:error, {:format, 2}}
      assert Ampule.load(<<"AMPR", 0>>, program) == {:error, {:format, 0}}
    end

    test "refuses what cannot be decoded, without making an atom", %{
      snapshot: snapshot,
      program: program
    } do
      <<head::binary-size(38), body::binary>> = snapshot
      name = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"

      for {changed, why} <- [
            {<<head::binary, "garbage">>, "it cannot be decoded"},
            {<<head::binary>>, "it cannot be decoded"},
            {<<head::binary, binary_part(body, 0, byte_size(body) - 1)::binary>>,
             "it cannot be decoded"},
            {<<head::binary, body::binary, 0>>, "there are bytes after its end"},
            {<<head::binary, :erlang.term_to_binary(state(snapshot), compressed: 9)::binary>>,
             "it is compressed"},
            {<<head::binary, 131, 119, byte_size(name), name::binary>>,
             "it has an atom that no run holds"}
          ] do
        assert Ampule.load(changed, program) == {:error, {:damaged, why}}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end

    test "refuses an atom that no run holds with the same words, whether the VM knows it or not",
         %{snapshot: snapshot, program: program} do
      refused = {:error, {:damaged, "it has an atom that no run holds"}}

      # An atom of every VM, the name of a module of the host, and a name that
      # is no atom.
      fresh = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"
      names = ["erlang", "Elixir.Ampule.Test.Toolbox", fresh]

      here = :a_name_in_this_place
      machine = fn change -> fn state -> put_elem(state, 6, change.(elem(state, 6))) end end

      # Where the name stands: it is the whole, the limits, a counter, the
      # name of an effect, a name of the context, the value of a name that the
      # dialect declares and of one that it does not, where the run stands,
      # its node, an argument of the request, a variable and its value, a
      # frame and the kind of a frame, and the name of an atom of the script.
      places = [
        fn _state -> here end,
        &put_elem(&1, 0, here),
        &put_elem(&1, 1, here),
        &put_elem(&1, 3, [{here, 1}]),
        &put_elem(&1, 5, [here, 3]),
        &put_elem(&1, 5, ["level", here]),
        &put_elem(&1, 5, elem(&1, 5) ++ ["gone", here]),
        machine.(&put_elem(&1, 0, here)),
        machine.(&put_elem(&1, 1, here)),
        machine.(&put_elem(&1, 2, [here])),
        machine.(&put_elem(&1, 3, [here, 1])),
        machine.(&put_elem(&1, 3, [0, here])),
        machine.(&put_elem(&1, 3, [0, {:t, [1, {:m, [{:a, here}, 2]}]}])),
        machine.(&put_elem(&1, 4, elem(&1, 4) ++ [here])),
        machine.(&put_elem(&1, 4, elem(&1, 4) ++ [{here, 1}]))
      ]

      for {place, at} <- Enum.with_index(places), name <- names do
        changed = named(forge(snapshot, place), name)
        assert {at, name, Ampule.load(changed, program)} == {at, name, refused}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(fresh) end
    end

    # In version 0.1.0 the VM read the binary first. A name that is an atom
    # went on to the checks, and one in the value of a name of the context that
    # the dialect does not declare was dropped with that value: the run was
    # loaded. A name that is no atom could not be decoded. So a load told
    # whoever wrote the snapshot which atoms the VM has.
    test "refuses the name of an atom where it stands, before the VM reads the binary", %{
      snapshot: snapshot,
      program: program
    } do
      <<head::binary-size(38), _body::binary>> = snapshot
      fresh = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"

      # A tuple of the name and of a byte that is no term. The VM cannot decode
      # it, whatever the name is: the name is refused before the VM reads it.
      for name <- ["erlang", fresh] do
        body = <<131, 104, 2, 119, byte_size(name), name::binary, 255>>

        assert {name, Ampule.load(<<head::binary, body::binary>>, program)} ==
                 {name, {:error, {:damaged, "it has an atom that no run holds"}}}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(fresh) end
    end

    test "refuses what is not a number, a text, an atom, a tuple, a list or a map", %{
      snapshot: snapshot,
      program: program
    } do
      # The variable x, which is the first one.
      value = fn value ->
        fn state ->
          wait = elem(state, 6)
          [slot, _x | rest] = elem(wait, 3)
          put_elem(state, 6, put_elem(wait, 3, [slot, value | rest]))
        end
      end

      # A process and a reference have the name of a node in them, and a
      # function the name of a module: the VM reads them when it has an atom
      # of that name, and not without.
      for odd <- [self(), make_ref(), &System.halt/0, fn -> :ok end, <<1::3>>] do
        assert {odd, Ampule.load(forge(snapshot, value.(odd)), program)} ==
                 {odd, {:error, {:damaged, "it cannot be decoded"}}}
      end

      # An atom of the host is written as its name, and so is the name of a
      # struct: an atom that stands there as it is was not written by Ampule.
      for odd <- [:gold, :ok, %Symbol{name: "x"}, {:a, :gold}, URI.parse("sip:ada@example.com")] do
        assert {odd, Ampule.load(forge(snapshot, value.(odd)), program)} ==
                 {odd, {:error, {:damaged, "it has an atom that no run holds"}}}
      end
    end

    test "refuses a function value whose number of arguments is a float" do
      {:waiting, _request, run} = start(~S|double = fn n -> n * 2 end; ask("how many?"); double|)
      {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, _run} = Ampule.load(snapshot, run.program)

      # For == a function of 1.0 arguments is one of 1: it could be called, and
      # is_function(double, 1) said that it is none.
      float = fn state ->
        wait = elem(state, 6)

        variables =
          Enum.map(elem(wait, 3), fn
            {:f, index, 1, kept} -> {:f, index, 1.0, kept}
            other -> other
          end)

        assert variables !== elem(wait, 3)
        put_elem(state, 6, put_elem(wait, 3, variables))
      end

      assert Ampule.load(forge(snapshot, float), run.program) ==
               {:error,
                {:damaged, "a function value is of a function that the program does not make"}}
    end

    test "says what is wrong with a state that is none", %{snapshot: snapshot, program: program} do
      limits = fn change -> fn state -> put_elem(state, 0, change.(elem(state, 0))) end end
      machine = fn change -> fn state -> put_elem(state, 6, change.(elem(state, 6))) end end

      variables = fn change ->
        machine.(fn wait -> put_elem(wait, 3, change.(elem(wait, 3))) end)
      end

      frames = fn change -> machine.(fn wait -> put_elem(wait, 4, change.(elem(wait, 4))) end) end
      # The variable x, which is the first one.
      value = fn value -> variables.(fn [slot, _x | rest] -> [slot, value | rest] end) end
      many = List.duplicate(1, 60_000)

      for {change, why} <- [
            {fn _state -> "nope" end, "it is not the state of a run"},
            {fn state -> Tuple.delete_at(state, 0) end, "it is not the state of a run"},
            {limits.(fn _limits -> "nope" end), "the limits are not limits"},
            {limits.(&Tuple.delete_at(&1, 0)), "the limits are not limits"},
            {limits.(&put_elem(&1, 1, 0)), "a limit is not a limit"},
            {limits.(&put_elem(&1, 3, -5)), "a limit is not a limit"},
            {limits.(&put_elem(&1, 6, 1.5)), "a limit is not a limit"},
            {limits.(&put_elem(&1, 4, 65_537)), "a limit is not a limit"},
            {limits.(&put_elem(&1, 1, Integer.pow(2, 70))), "a limit is not a limit"},
            {&put_elem(&1, 1, -1), "the steps are not a count"},
            {&put_elem(&1, 1, "many"), "the steps are not a count"},
            {&put_elem(&1, 2, "none"), "the steps that are owed are not a count"},
            {&put_elem(&1, 3, "none"),
             "an effect that was asked for is not an effect of the dialect with a count"},
            {&put_elem(&1, 3, [{"nope", 1}]),
             "an effect that was asked for is not an effect of the dialect with a count"},
            {&put_elem(&1, 3, [{"ask", 0}]),
             "an effect that was asked for is not an effect of the dialect with a count"},
            {&put_elem(&1, 3, [{"ask", 1}, {"ask", 2}]),
             "an effect that was asked for is there twice"},
            {&put_elem(&1, 3, [{"notify", 1}]),
             "the run waits for an effect that it has not asked for"},
            {&put_elem(&1, 4, [{"ask", 1}, {"shout", 2}]),
             "a quota is not an effect of the dialect with a count"},
            {&put_elem(&1, 5, "none"), "the context is not names with values"},
            {&put_elem(&1, 5, ["level"]), "the context is not names with values"},
            {&put_elem(&1, 5, [:a, 3]), "the context is not names with values"},
            {&put_elem(&1, 5, ["level", 3, "level", 4]), "the context has a name twice"},
            {&put_elem(&1, 5, ["level", 11]),
             "the context has a value for @level that is not of its type"},
            {&put_elem(&1, 5, ["level", {1, 2}]), "it holds something that a script cannot hold"},
            {&put_elem(&1, 5, ["user", "ada"]),
             "the context has no value for @level, which the program reads"},
            {machine.(fn _wait -> "nope" end), "it does not say where the run stands"},
            {machine.(&put_elem(&1, 0, :seq)), "it does not say where the run stands"},
            {machine.(&put_elem(&1, 1, 9_999)), "it names a node that the program does not have"},
            {machine.(&put_elem(&1, 1, -1)), "it names a node that the program does not have"},
            {machine.(&put_elem(&1, 1, 0)), "it names a node that is not a call of an effect"},
            {machine.(&put_elem(&1, 2, [])),
             "the arguments of the request are not what the effect declares"},
            {machine.(&put_elem(&1, 2, [5])),
             "the arguments of the request are not what the effect declares"},
            {machine.(&put_elem(&1, 2, ["who?", "more"])),
             "the arguments of the request are not what the effect declares"},
            {machine.(&put_elem(&1, 2, "none")), "a list of values is not a list"},
            {variables.(fn _variables -> "none" end), "the variables are not slots with values"},
            {variables.(fn variables -> variables ++ [7] end),
             "the variables are not slots with values"},
            {variables.(fn [_slot | rest] -> ["x" | rest] end),
             "the variables are not slots with values"},
            {variables.(fn [slot, x | _rest] -> [slot, x, slot, x] end),
             "the variables are not slots with values"},
            {frames.(fn _frames -> "none" end), "the continuation is not a list of frames"},
            {frames.(fn frames -> frames ++ ["none"] end),
             "the continuation has something that is not a frame"},
            {frames.(fn frames -> frames ++ [{:eval, 1}] end),
             "the continuation has something that is not a frame"},
            {frames.(fn frames -> frames ++ [{:if, 0}] end), "a frame does not fit its node"},
            {frames.(fn frames -> frames ++ [{:if, 9_999}] end),
             "it names a node that the program does not have"},
            {frames.(fn frames -> frames ++ [{:ret, [], 0}] end),
             "a frame does not fit its node"},
            {frames.(fn frames -> frames ++ [{:seq, 0, 2}] end), "a frame does not fit its node"},
            {frames.(fn [{:build, id, values} | rest] ->
               [{:build, id, values ++ [1, 2, 3]} | rest]
             end), "a frame has more values than its node has parts"},
            {frames.(fn [{:build, id, values} | rest] -> [{:args, id, values} | rest] end),
             "a frame does not fit its node"},
            {value.(:eval), "it holds something that a script cannot hold"},
            {value.({1, 2}), "it holds something that a script cannot hold"},
            {value.(%{1 => 2}), "it holds something that a script cannot hold"},
            {value.([1 | 2]), "it holds something that a script cannot hold"},
            {value.({:a, <<255>>}), "an atom has no name"},
            {value.({:a, String.duplicate("x", 256)}), "an atom has no name"},
            {value.({:a, :eval}), "an atom has no name"},
            {value.({:t, "none"}), "a list of values is not a list"},
            {value.({:m, [1]}), "a map is not keys with values"},
            {value.({:m, [1, 2, 1, 3]}), "a map has a key twice"},
            {value.({:m, [[1], 2]}), "a map has a key that is not a number, an atom or a text"},
            {value.({:m, [String.duplicate("k", 1_025), 2]}),
             "a map has a key that is longer than a key can be"},
            {value.({:f, 0, 0, []}),
             "a function value is of a function that the program does not make"},
            {value.({:f, 99, 1, []}),
             "a function value is of a function that the program does not make"},
            {value.(Integer.pow(2, 1_024)), "a whole number is over the limit"},
            {value.(-Integer.pow(2, 1_024)), "a whole number is over the limit"},
            {value.(String.duplicate("x", 1_048_577)), "a text is over the limit"},
            {value.(many), "the run holds more parts than its limit"},
            {value.({:t, [many, many]}), "the run holds more parts than its limit"},
            {machine.(&put_elem(&1, 2, [many ++ many])),
             "the run holds more parts than its limit"}
          ] do
        assert {why, Ampule.load(forge(snapshot, change), program)} ==
                 {why, {:error, {:damaged, why}}}
      end
    end

    test "says what is wrong with a value that is there for a node that does not wait for it" do
      program =
        program("""
        def back(n, x), do: (if n == 0, do: x, else: keep(back(n - 1, x)))
        back(3, Enum.to_list(1..200))
        """)

      {:done, _list, whole} = Ampule.run(program, context: @context)

      # The run has used more than its steps with the list that it made, and
      # holds the list for the call that waits for it.
      run =
        Enum.find_value(1..whole.steps, fn steps ->
          with {:paused, :slice, run} <- Ampule.run(program, context: @context, steps: steps),
               {{:back, _id, _value, _env, _k, _depth}, _debt} <- Run.kept(run),
               do: run,
               else: (_other -> nil)
        end)

      {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, ^run} = Ampule.load(snapshot, program)
      assert {:back, id, [_ | _], _variables, [frame | _]} = elem(state(snapshot), 6)
      assert elem(frame, 1) == id

      machine = fn change -> fn state -> put_elem(state, 6, change.(elem(state, 6))) end end
      nobody = "a value is there for a node that does not wait for one"

      for {change, why} <- [
            {machine.(&put_elem(&1, 1, id - 1)), nobody},
            {machine.(&put_elem(&1, 1, 0)), nobody},
            {machine.(&put_elem(&1, 4, [])), nobody},
            {machine.(&put_elem(&1, 4, tl(elem(&1, 4)))), nobody},
            {machine.(&put_elem(&1, 1, 9_999)), "it names a node that the program does not have"},
            {machine.(&put_elem(&1, 1, "here")),
             "it names a node that the program does not have"},
            {machine.(&put_elem(&1, 2, {1, 2})), "it holds something that a script cannot hold"},
            {machine.(&put_elem(&1, 2, List.duplicate(1, 120_000))),
             "the run holds more parts than its limit"},
            {machine.(&Tuple.delete_at(&1, 2)), "it does not say where the run stands"}
          ] do
        assert {why, Ampule.load(forge(snapshot, change), program)} ==
                 {why, {:error, {:damaged, why}}}
      end
    end

    test "says what is wrong with a frame of with that does not fit" do
      program = program(~S|with a <- 1, b <- ask("x"), c <- 2, do: {a, b, c}|)
      {:waiting, _request, run} = Ampule.run(program, context: @context)
      {:ok, snapshot} = Ampule.dump(run)

      frame = fn change ->
        fn state ->
          wait = elem(state, 6)

          frames =
            Enum.map(elem(wait, 4), fn
              {:with, _id, _step} = frame -> change.(frame)
              other -> other
            end)

          put_elem(state, 6, put_elem(wait, 4, frames))
        end
      end

      assert Enum.any?(elem(elem(state(snapshot), 6), 4), &match?({:with, _id, 2}, &1))

      for {change, why} <- [
            {frame.(fn {:with, id, _step} -> {:with, id, 0} end),
             "a frame does not fit its node"},
            {frame.(fn {:with, id, _step} -> {:with, id, 4} end),
             "a frame does not fit its node"},
            {frame.(fn {:with, id, _step} -> {:with, id, "two"} end),
             "a frame does not fit its node"},
            {frame.(fn {:with, _id, step} -> {:with, 0, step} end),
             "a frame does not fit its node"},
            {frame.(fn {:with, _id, step} -> {:with, 99_999, step} end),
             "it names a node that the program does not have"},
            {frame.(fn {:with, id, step} -> {:with, id, step, 1} end),
             "the continuation has something that is not a frame"}
          ] do
        assert {why, Ampule.load(forge(snapshot, change), program)} ==
                 {why, {:error, {:damaged, why}}}
      end

      # Another step of the same with passes the check, and is a state that no
      # run reaches: the body reads b, which no step has bound. The run ends.
      assert {:ok, moved} =
               Ampule.load(
                 forge(snapshot, frame.(fn {:with, id, _} -> {:with, id, 3} end)),
                 program
               )

      assert {:error, %Error{reason: :internal}, _run} = Ampule.resume(moved, "re: x")
    end

    test "a paused run that holds too much is refused without anything being built" do
      source = ~S"""
      def nest(d, n), do: (if n == 0, do: d, else: nest({d, d}, n - 1))
      def spin(n), do: spin(n + 1)
      x = nest(1, 60)
      spin(0)
      x
      """

      program = compile!(source, dialect: Toolbox)

      # Written out, x has more parts than there are bytes in any memory. The
      # process that is asked to store it has 2 MB.
      outcome =
        Fuzz.guarded(
          fn ->
            {:paused, :slice, run} = Ampule.run(program, steps: 2_000, context: Toolbox.context())
            {:error, %Error{reason: reason}} = Ampule.dump(run)
            {:total_heap_size, words} = Process.info(self(), :total_heap_size)
            {reason, words < 100_000}
          end,
          max_heap_bytes: 2 * 1024 * 1024
        )

      assert {:ok, {:state_too_large, true}, _micros} = outcome
    end

    # A run holds what its script writes out, which is within the limits of the
    # program, and what it makes, which is within its own.
    test "checks a value against the limits of the snapshot and those of the program", %{
      snapshot: snapshot,
      program: program
    } do
      limit = fn state, at, value -> put_elem(state, 0, put_elem(elem(state, 0), at, value)) end

      x = fn {limits, steps, debt, effects, quotas, context,
              {:wait, id, args, [slot, _x | rest], k}},
             value ->
        {limits, steps, debt, effects, quotas, context,
         {:wait, id, args, [slot, value | rest], k}}
      end

      load = &Ampule.load(forge(snapshot, &1), program)
      allowed = &Ampule.load(forge(snapshot, &1), program, limits: &2)
      over = {:error, {:damaged, "a whole number is over the limit"}}

      # The program allows 1024 bits. A snapshot with a smaller limit can hold
      # as much. One with a larger limit can hold more when the host allows
      # that limit: nobody signed this snapshot.
      larger = &(&1 |> limit.(4, 2_048) |> x.(Integer.pow(2, 1_024)))
      assert {:ok, %Run{limits: %{integer_bits: 8}}} = load.(&limit.(&1, 4, 8))
      assert {:ok, %Run{}} = load.(&(&1 |> limit.(4, 8) |> x.(256)))
      assert {:ok, %Run{}} = load.(&(&1 |> limit.(4, 8) |> x.(Integer.pow(2, 1_024) - 1)))
      assert load.(&(&1 |> limit.(4, 8) |> x.(Integer.pow(2, 1_024)))) == over
      assert load.(larger) == over
      assert {:ok, %Run{limits: %{integer_bits: 2_048}}} = allowed.(larger, integer_bits: 2_048)
      assert {:ok, %Run{limits: %{integer_bits: 2_048}}} = allowed.(larger, integer_bits: 4_096)

      assert allowed.(&(&1 |> limit.(4, 2_048) |> x.(-Integer.pow(2, 2_048))),
               integer_bits: 2_048
             ) ==
               over

      # The same holds for a text.
      long = String.duplicate("x", 1_048_577)
      longer = &(&1 |> limit.(3, 2_000_000) |> limit.(6, 300_000) |> x.(long))
      assert {:ok, %Run{limits: %{value_bytes: 2}}} = load.(&limit.(&1, 3, 2))
      assert load.(&x.(&1, long)) == {:error, {:damaged, "a text is over the limit"}}
      assert load.(longer) == {:error, {:damaged, "a text is over the limit"}}

      assert {:ok, %Run{limits: %{value_bytes: 2_000_000, value_parts: 300_000}}} =
               allowed.(longer, value_bytes: 2_000_000, value_parts: 300_000)

      assert load.(&limit.(&1, 6, 3)) ==
               {:error, {:damaged, "the run holds more parts than its limit"}}

      assert {:ok, %Run{}} = load.(&(&1 |> limit.(2, 1) |> x.(1)))
    end

    test "does not take the limits on sizes above those of the program from a snapshot that nobody signed",
         %{snapshot: snapshot, program: program} do
      most = 1_000_000_000_000_000
      all = fn state -> put_elem(state, 0, {most, most, most, most, 65_536, most, most}) end

      assert {:ok, loaded} = Ampule.load(forge(snapshot, all), program)

      # The steps of its life are a counter of the run, which grant/2 raises.
      assert loaded.limits == %{program.dialect.limits | run_steps: most}

      # With limits of the host, none is above those.
      assert {:ok, loaded} =
               Ampule.load(forge(snapshot, all), program,
                 limits: [value_parts: 250_000, call_depth: 20_000]
               )

      assert loaded.limits ==
               %{
                 program.dialect.limits
                 | run_steps: most,
                   value_parts: 250_000,
                   call_depth: 20_000
               }

      assert_raise ArgumentError, fn ->
        Ampule.load(snapshot, program, limits: [value_parts: 0])
      end

      assert_raise ArgumentError, fn -> Ampule.load("no snapshot", program, limits: :none) end
    end

    test "takes the limits of a snapshot whose signature it has checked" do
      limits = [value_parts: 250_000, integer_bits: 2_048, run_steps: 2_000_000]
      {:waiting, _request, run} = start(~S|ask("who?")|, limits: limits)

      {:ok, signed} = Ampule.dump(run, sign: "a key of the host")
      {:ok, plain} = Ampule.dump(run)

      assert {:ok, loaded} = Ampule.load(signed, run.program, verify: "a key of the host")
      assert loaded == run

      # The same snapshot, read without its key, is one that anybody could have
      # written.
      for snapshot <- [signed, plain] do
        assert {:ok, loaded} = Ampule.load(snapshot, run.program)
        assert %{value_parts: 100_000, integer_bits: 1_024, run_steps: 2_000_000} = loaded.limits
        assert {:ok, loaded} = Ampule.load(snapshot, run.program, limits: limits)
        assert loaded == run
      end
    end

    test "does not take more owed steps than the run has used", %{
      snapshot: snapshot,
      program: program
    } do
      # With steps owed that no run owes, every call of the host would pay some
      # off and the run would never move.
      owed = fn state -> put_elem(state, 2, Integer.pow(2, 59)) end
      assert {:ok, loaded} = Ampule.load(forge(snapshot, owed), program)

      calls =
        Stream.iterate(Ampule.resume(loaded, "ada", steps: 5), fn
          {:paused, :slice, run} -> Ampule.continue(run, steps: 5)
          ended -> ended
        end)
        |> Enum.take_while(&match?({:paused, :slice, _run}, &1))
        |> length()

      assert calls <= div(loaded.steps, 5) + 20
    end

    test "does not take more owed steps than a step can cost from a snapshot that nobody signed",
         %{snapshot: snapshot, program: program} do
      # A run that has used nearly all the steps of the largest budget, and says
      # that it owes them all. A call of 100,000 steps pays as many, so the host
      # would call ten thousand million times before the run moves.
      most = Ampule.Limits.ceiling(:run_steps)

      owing = fn {limits, _steps, _debt, effects, quotas, context, machine} ->
        {put_elem(limits, 1, most), most - 10_000, most - 10_000, effects, quotas, context,
         machine}
      end

      assert {:ok, loaded} = Ampule.load(forge(snapshot, owing), program)

      outcomes =
        loaded
        |> Ampule.resume("ada", steps: 100_000)
        |> Stream.iterate(fn
          {:paused, :slice, run} -> Ampule.continue(run, steps: 100_000)
          ended -> ended
        end)
        |> Enum.take(1_000)

      # With the limits of the dialect a step costs some two million steps at
      # the most, which 24 calls pay.
      assert Enum.count(outcomes, &match?({:paused, :slice, _run}, &1)) < 50
      assert {:done, ["ada", 3, {1, :gold}], _run} = List.last(outcomes)
    end

    test "keeps what a run owes, and lowers it for a run that it reads with lower limits" do
      # A comparison is one step, and costs a step for every part that it walks
      # through, here 40,000. Its call has 1,000 steps, so the run owes the
      # rest when the comparison is done.
      source = ~S"""
      def build(0, list), do: list
      def build(n, list), do: build(n - 1, [n | list])
      same = build(20_000, []) == build(20_000, [])
      [same, ask("who?")]
      """

      assert {{:paused, :slice, run}, _calls} =
               until_it_owes(start(source, steps: 1_000), 30_000)

      {_machine, owed} = Run.kept(run)
      {:ok, plain} = Ampule.dump(run)
      {:ok, signed} = Ampule.dump(run, sign: "a key of the host")

      # No step costs as much as a snapshot may owe by the limits of its run.
      # So a run that is read with the limits that it ran with is the run that
      # it was.
      assert {:ok, loaded} = Ampule.load(plain, run.program)
      assert loaded == run

      # With lower limits a step can cost less than this run owes: two
      # comparisons, a script, a text and four values at the door, and the
      # dearest command of the dialect, which costs 50. The run is not refused.
      lower = [compare_parts: 1_000, source_bytes: 1_000, value_bytes: 1_000, value_parts: 1_000]
      assert {:ok, lowered} = Ampule.load(plain, run.program, limits: lower)
      assert {_machine, 8_050} = Run.kept(lowered)
      assert owed > 30_000

      # A snapshot whose signature was checked is taken as it is.
      assert {:ok, loaded} =
               Ampule.load(signed, run.program, verify: "a key of the host", limits: lower)

      assert loaded == run

      # The run that owes less goes on sooner. It comes to the same end, and has
      # used the same steps.
      assert {{:waiting, _request, waiting}, calls} = until_it_owes({:paused, :slice, run}, owed)

      assert {{:waiting, _request, sooner}, fewer} =
               until_it_owes({:paused, :slice, lowered}, owed)

      assert fewer < calls

      assert {:done, [true, "ada"], done} = Ampule.resume(waiting, "ada")
      assert {:done, [true, "ada"], also_done} = Ampule.resume(sooner, "ada")
      assert also_done.steps == done.steps
    end

    test "takes again what dump/2 writes of a run whose counters are at their end" do
      {:waiting, _request, run} = start(~S|[ask("one"), ask("two")]|)
      {:ok, snapshot} = Ampule.dump(run)
      most = Integer.pow(2, 60) - 1

      # A run that has asked as often as a run can count. It cannot ask once
      # more, and pauses there as at a quota.
      asked = forge(snapshot, &put_elem(&1, 3, [{"ask", most}]))
      assert {:ok, loaded} = Ampule.load(asked, run.program)
      assert loaded.request.id == most

      assert {:paused, {:quota, :ask}, paused} = Ampule.resume(loaded, "re: one")
      assert paused.effects == %{ask: most}
      assert Ampule.where(paused).message == "the quota of ask/1 is used up"
      assert {:paused, {:quota, :ask}, ^paused} = Ampule.continue(stored!(paused))

      # A run that has used as many steps as a run can count. The answer costs
      # a step more, and the steps stay where they are.
      used = forge(snapshot, &put_elem(&1, 1, most))
      assert {:ok, loaded} = Ampule.load(used, run.program)

      assert {:paused, :budget, paused} = Ampule.resume(loaded, "re: one")
      assert paused.steps == most
      assert {:paused, :budget, ^paused} = Ampule.continue(stored!(paused))

      # One more than that is no count.
      for {place, more} <- [{1, most + 1}, {3, [{"ask", most + 1}]}] do
        assert {:error, {:damaged, _why}} =
                 Ampule.load(forge(snapshot, &put_elem(&1, place, more)), run.program)
      end
    end

    test "takes a run whose limits are smaller than those of its program" do
      source = ~S"""
      large = 1_000_000_000_000
      long = "a text of more than sixteen bytes"
      [ask("who?"), large, long]
      """

      {:waiting, _request, run} =
        start(source, limits: [integer_bits: 16, value_bytes: 16, run_steps: 500])

      loaded = stored!(run)
      assert loaded.limits.integer_bits == 16

      assert {:done, ["ada", 1_000_000_000_000, "a text of more than sixteen bytes"], _run} =
               Ampule.resume(loaded, "ada")

      # What the run makes is still held to its own limits.
      {:waiting, _request, run} =
        start("x = ask(\"who?\")\nx <> x <> x", limits: [value_bytes: 16])

      assert {:error, %Ampule.Error{reason: :value_too_large}, _run} =
               Ampule.resume(stored!(run), "abcdefgh")
    end

    test "takes a state that somebody else wrote if it is one", %{
      run: run,
      snapshot: snapshot,
      program: program
    } do
      # The variable x with another value, more steps and a higher limit.
      change = fn {limits, _steps, debt, effects, quotas, context,
                   {:wait, id, args, [slot, _x | rest], frames}} ->
        value = {:m, [{:a, "gold"}, 1, "k", {:t, [1.5, {:a, "bronze"}, [nil, true]]}]}

        {put_elem(limits, 1, 123_456), 99, debt, effects, quotas, context,
         {:wait, id, args, [slot, value | rest], frames}}
      end

      assert {:ok, loaded} = Ampule.load(forge(snapshot, change), program)
      assert loaded.steps == 99
      assert loaded.limits.run_steps == 123_456
      assert loaded.request == run.request

      assert {:done, ["ada", 3, x], _run} = Ampule.resume(loaded, "ada")
      assert x == %{:gold => 1, "k" => {1.5, %Symbol{name: "bronze"}, [nil, true]}}
    end

    test "never raises, whatever byte of a snapshot is changed", %{
      snapshot: snapshot,
      program: program
    } do
      for at <- 0..(byte_size(snapshot) - 1), bit <- [1, 4, 128] do
        <<before::binary-size(^at), byte, rest::binary>> = snapshot
        changed = <<before::binary, Bitwise.bxor(byte, bit), rest::binary>>

        case Ampule.load(changed, program) do
          {:ok, %Run{status: :waiting} = loaded} ->
            # What is taken is a run, and it goes on as one.
            assert {kind, _what, %Run{}} = Ampule.resume(loaded, "ada", steps: 1_000)
            assert kind in [:done, :error, :paused, :waiting]

          {:error, reason} ->
            assert match?(:not_a_snapshot, reason) or match?({:format, _version}, reason) or
                     match?({:unknown_program, _hash}, reason) or match?({:damaged, _why}, reason)
        end
      end
    end
  end

  describe "what a report says about a loaded run" do
    test "is what it said before" do
      source = ~S"""
      def greet(name) do
        answer = ask("how are you, #{name}?")
        "#{name}: #{answer}"
      end

      greet("ada")
      """

      {:waiting, _request, run} = start(source)
      loaded = stored!(run)

      assert Report.format(Ampule.where(loaded), source: source) ==
               Report.format(Ampule.where(run), source: source)

      assert Ampule.where(loaded).stack == [
               %{file: "t.amp", module: nil, line: 6, in: "the main flow", times: 1, through: nil}
             ]
    end
  end
end
