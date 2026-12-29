defmodule Ampule.StorageFuzzTest do
  @moduledoc false
  # A stored run and a stored program come from where the host keeps them, and
  # somebody else may have written there. Random scripts are run to a stop and
  # stored, and what was stored is changed: single bits, and whole parts of what
  # it holds, with a hash that fits the change. Half of the runs are told of an
  # event before they are stored, so that they are stored inside a handler, and
  # the scripts of the second half of the properties are made of blocks. One
  # script in two is built from script modules, which its program holds.
  # Loading is a border. Whatever it is given:
  #
  #   - it gives a run or a program, or one of its refusals, and never raises,
  #     hangs or takes much memory;
  #   - what it gives is one: its limits are limits, it can be looked at, it
  #     goes on under the rules of the interpreter, and it can be stored again
  #     and comes back the same;
  #   - a program that it gives is about as large as a copy as it is in memory;
  #   - what was not changed comes back as it was.
  #
  # A run that was made from a changed state can end with the error :internal:
  # the state can name a variable that is not there. It still ends as a run.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Run.Details
  alias Ampule.Test.Blocks
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Mutate
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  doctest Ampule.Test.Mutate

  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  # Places of bits to turn over: a byte, counted round, and a bit of it.
  defp flips do
    list_of(tuple({integer(0..20_000), integer(0..7)}), min_length: 1, max_length: 3)
  end

  # An event that reaches a run before it is stored, or none.
  defp event, do: frequency([{1, constant(nil)}, {1, Generators.event()}])

  # The scripts with a main flow and the scripts that are made of blocks, each
  # with its dialect.
  @kinds [{"", :script, Toolbox}, {" of blocks", :blocks, Blocks}]

  for seed <- Fuzz.seeds(), {words, scripts, dialect} <- @kinds do
    property "a stored run#{words} that was changed is refused or is a run (seed #{seed})" do
      check all script <- Generators.built(unquote(scripts)),
                limits <- Generators.limits(),
                steps <- integer(1..3_000),
                answers <- integer(0..3),
                pick <- integer(0..3),
                event <- event(),
                keep <- boolean(),
                changes <- Mutate.changes(:run),
                flips <- flips(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        start = {dialect(unquote(dialect)), pick, limits, steps, answers, event, keep}

        outcome =
          Fuzz.guarded(fn -> rules_of_a_run(script, start, changes, flips) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, block #{pick}, a first call of #{steps} steps, " <>
                 "#{answers} answers, the event #{inspect(event, limit: 20, printable_limit: 100)}, " <>
                 "#{if keep, do: "kept when it fails", else: "not kept when it fails"}, " <>
                 "the changes #{inspect(changes, limit: 30)} and the bits #{inspect(flips)}, " <>
                 "this script:\n\n" <> shown(script)
      end
    end

    property "a stored program#{words} that was changed is refused or is a program (seed #{seed})" do
      check all script <- Generators.built(unquote(scripts)),
                changes <- Mutate.changes(:program),
                flips <- flips(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        dialect = dialect(unquote(dialect))

        outcome =
          Fuzz.guarded(fn -> rules_of_a_program(script, dialect, changes, flips) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with the changes #{inspect(changes, limit: 30)} and the bits #{inspect(flips)}, " <>
                 "this script:\n\n" <> shown(script)
      end
    end

    property "a stored run#{words} with an atom that its writer chose is refused, whether the VM has the atom or not (seed #{seed})" do
      check all script <- Generators.built(unquote(scripts)),
                limits <- Generators.limits(),
                steps <- integer(1..3_000),
                answers <- integer(0..3),
                pick <- integer(0..3),
                event <- event(),
                keep <- boolean(),
                place <- integer(0..5_000),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(30) do
        start = {dialect(unquote(dialect)), pick, limits, steps, answers, event, keep}

        outcome =
          Fuzz.guarded(fn -> rules_of_an_atom_in_a_run(script, start, place) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with the atom in place #{place}, limits #{inspect(limits)}, " <>
                 "block #{pick}, a first call of #{steps} steps, #{answers} answers, " <>
                 "the event #{inspect(event, limit: 20, printable_limit: 100)}, this script:\n\n" <>
                 shown(script)
      end
    end

    property "a stored program#{words} with an atom that its writer chose is refused, whether the VM has the atom or not (seed #{seed})" do
      check all script <- Generators.built(unquote(scripts)),
                place <- integer(0..5_000),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(30) do
        dialect = dialect(unquote(dialect))

        outcome =
          Fuzz.guarded(fn -> rules_of_an_atom(script, dialect, place) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with the atom in place #{place} of this script:\n\n" <>
                 shown(script)
      end
    end
  end

  # A script is a text, or a text with the modules that it is built from.
  defp compiled({source, modules}, dialect),
    do: Ampule.compile(source, dialect, file: "fuzz.amp", loader: &Map.fetch(modules, &1))

  defp compiled(source, dialect), do: compiled({source, %{}}, dialect)

  defp shown({source, modules}),
    do: Enum.join([source | modules |> Enum.sort() |> Enum.map(&elem(&1, 1))], "\n")

  # The dialect of the scripts: the toolbox, or the toolbox with entries.
  defp dialect(Toolbox), do: Toolbox.__dialect__()
  defp dialect(Blocks), do: Blocks.dialect()

  # ------------------------------------------------------------ stored runs

  # Runs in the guarded process, and gives :kept or which rule was broken.
  defp rules_of_a_run(
         script,
         {dialect, _pick, _limits, _steps, _answers, _event, _keep} = start,
         changes,
         flips
       ) do
    with {:ok, program} <- compiled(script, dialect),
         {kind, _what, run} when kind != :done <- stop(program, start),
         true <- kind != :error or run.keep_failed,
         {:ok, snapshot} <- Ampule.dump(run) do
      Fuzz.first_broken([
        {"a snapshot that nobody changed came back as another run",
         fn -> Ampule.load(snapshot, program) != {:ok, run} end},
        {fn -> "with a part changed: " <> loaded(changed(snapshot, changes), program) end,
         fn -> loaded(changed(snapshot, changes), program) != :kept end},
        {fn -> "with a bit changed: " <> loaded(flipped(snapshot, flips), program) end,
         fn -> loaded(flipped(snapshot, flips), program) != :kept end}
      ])
    else
      # The script does not compile, the run has ended and is not kept, or it
      # holds too much to be stored where it is paused or failed.
      _nothing_to_store -> :kept
    end
  end

  # The run after a first call, some answers and an event. A script of blocks
  # starts at one of its blocks.
  defp stop(program, {_dialect, pick, limits, steps, answers, event, keep}) do
    opts =
      [steps: steps, limits: limits, context: @context, keep_failed: keep] ++ entry(program, pick)

    program
    |> Ampule.run(opts)
    |> answered(answers)
    |> told(event)
  end

  defp entry(program, pick) do
    case Program.entries(program) do
      [] -> []
      entries -> [entry: Enum.at(entries, rem(pick, length(entries)))]
    end
  end

  defp answered({:waiting, request, run}, answers) when answers > 0,
    do: answered(Ampule.resume(run, Host.answer(request), steps: 200), answers - 1)

  defp answered(outcome, _answers), do: outcome

  # A run that waits is told of the event. When a handler takes it over and
  # does not end at once, the run is stored inside the handler, and one that is
  # kept when it fails is stored where the handler failed.
  defp told({:waiting, _request, run} = outcome, {event, value}) do
    case Ampule.signal(run, event, value, steps: 200) do
      {kind, _what, _run} = handling when kind in [:waiting, :paused] -> handling
      {:error, _error, %Run{keep_failed: true}} = failed -> failed
      _ended -> outcome
    end
  end

  defp told(outcome, _event), do: outcome

  # What a snapshot holds, changed, in a snapshot without a signature.
  defp changed(<<"AMPR", 1, 0, hash::binary-size(32), body::binary>>, changes) do
    state = Mutate.change(:erlang.binary_to_term(body), changes)
    <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>
  end

  defp flipped(binary, flips) do
    Enum.reduce(flips, binary, fn {at, bit}, binary ->
      at = rem(at, byte_size(binary))
      <<before::binary-size(^at), byte, rest::binary>> = binary
      <<before::binary, Bitwise.bxor(byte, Bitwise.bsl(1, bit)), rest::binary>>
    end)
  end

  defp loaded(snapshot, program) do
    case Ampule.load(snapshot, program) do
      {:error, reason} ->
        if refusal_of_a_run?(reason),
          do: :kept,
          else: "load/3 refused with what is no reason: #{inspect(reason, limit: 5)}"

      {:ok, %Run{} = run} ->
        a_run(run)

      _other ->
        "load/3 gave neither a run nor a refusal"
    end
  end

  defp refusal_of_a_run?(reason) when reason in [:not_a_snapshot, :bad_signature], do: true
  defp refusal_of_a_run?({:format, version}), do: is_integer(version)
  defp refusal_of_a_run?({:unknown_program, hash}), do: is_binary(hash) and byte_size(hash) == 32
  defp refusal_of_a_run?({:damaged, why}), do: words?(why)

  # A struct that the host does not take as it is now. The text names the
  # struct, and can have what a function of the host said in it.
  defp refusal_of_a_run?({:invalid_struct, why}),
    do: is_binary(why) and String.valid?(why) and byte_size(why) < 2_000

  defp refusal_of_a_run?(_other), do: false

  # A reason in words is a short text.
  defp words?(why), do: is_binary(why) and String.valid?(why) and byte_size(why) < 200

  defp a_run(run) do
    Fuzz.first_broken([
      {"the limits of the run are not limits", fn -> not Limits.valid?(run.limits) end},
      {"the run neither waits, nor is paused, nor has failed and was kept",
       fn ->
         run.status not in [:waiting, :paused] and
           {run.status, run.keep_failed} != {:failed, true}
       end},
      {"the run waits without a request, or has a request and does not wait",
       fn -> run.status == :waiting != is_struct(run.request, Request) end},
      {"where/1 gives no report that can be shown", fn -> not shown?(Ampule.where(run)) end},
      {"the run does not go on as a run",
       fn -> run.status != :failed and not outcome?(gone_on(run)) end},
      {"a run that failed goes on", fn -> run.status == :failed and goes_on?(run) end},
      {"the run cannot be looked into",
       fn -> not match?({:ok, %Details{}}, Ampule.details(run)) end},
      {"the run does not come back the same when it is stored again",
       fn -> not stored_again?(run) end}
    ])
  end

  defp shown?(%Report{} = report) do
    text = Report.format(report)
    String.valid?(text) and byte_size(text) <= 6_000
  end

  defp shown?(_other), do: false

  defp gone_on(%Run{status: :waiting} = run),
    do: Ampule.resume(run, Host.answer(run.request), steps: 300)

  defp gone_on(%Run{status: :paused} = run), do: Ampule.continue(run, steps: 300)

  # Whether one of the functions that let a run go on takes it.
  defp goes_on?(run) do
    Enum.any?(
      [
        &Ampule.continue(&1, steps: 300),
        &Ampule.resume(&1, nil, steps: 300),
        &Ampule.signal(&1, :poke, nil, steps: 300),
        &Ampule.grant(&1, steps: 300)
      ],
      &takes?(&1, run)
    )
  end

  defp takes?(function, run) do
    _taken = function.(run)
    true
  rescue
    ArgumentError -> false
  end

  defp outcome?({:done, _value, %Run{status: :done}}), do: true
  defp outcome?({:waiting, %Request{}, %Run{status: :waiting}}), do: true
  defp outcome?({:paused, :slice, %Run{status: :paused}}), do: true
  defp outcome?({:paused, :budget, %Run{status: :paused}}), do: true
  defp outcome?({:paused, {:quota, effect}, %Run{status: :paused}}), do: is_atom(effect)

  defp outcome?({:error, %Ampule.Error{} = error, %Run{status: :failed}}),
    do: is_atom(error.reason) and shown?(error.report)

  defp outcome?(_other), do: false

  # What load/3 lets in holds no more than its limit, so it can be written out,
  # and compared.
  defp stored_again?(run) do
    case Ampule.dump(run) do
      {:ok, snapshot} -> Ampule.load(snapshot, run.program) == {:ok, run}
      _error -> false
    end
  end

  # ------------------------------------------------------------ stored programs

  @limits [run_steps: 3_000, call_depth: 100, value_bytes: 10_000]

  defp rules_of_a_program(script, dialect, changes, flips) do
    case compiled(script, dialect) do
      {:error, [_diagnostic]} ->
        :kept

      {:ok, program} ->
        stored = Program.dump(program)
        changed = fn -> loaded_program(rewritten(stored, changes), dialect) end
        flipped = fn -> loaded_program(flipped(stored, flips), dialect) end

        Fuzz.first_broken([
          {"a stored program that nobody changed came back as another program",
           fn -> Program.load(stored, dialect) != {:ok, program} end},
          {fn -> "with a part changed: " <> changed.() end, fn -> changed.() != :kept end},
          {fn -> "with a bit changed: " <> flipped.() end, fn -> flipped.() != :kept end}
        ])
    end
  end

  # What a stored program holds, changed, with the hash of the changed code:
  # the hash is no secret, and whoever changes the code can make it anew.
  defp rewritten(<<"AMPP", 1, _hash::binary-size(32), body::binary>>, changes) do
    content = Mutate.change(:erlang.binary_to_term(body), changes)

    code =
      case content do
        {_file, code, _debug, _modules} -> code
        _other -> nil
      end

    hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
    <<"AMPP", 1, hash::binary, :erlang.term_to_binary(content, minor_version: 2)::binary>>
  end

  # What is stored with one atom more, in a place that is counted like the
  # places of Ampule.Test.Mutate. The name of the atom is written into the
  # binary by hand, as a stranger writes it: once it is the name of an atom
  # that every VM has, and once a name that is no atom. The refusal is the
  # same, so it does not tell which atoms the VM has.
  defp rules_of_an_atom(script, dialect, place) do
    case compiled(script, dialect) do
      {:error, [_diagnostic]} ->
        :kept

      {:ok, program} ->
        <<"AMPP", 1, hash::binary-size(32), body::binary>> = Program.dump(program)

        an_atom(body, place, "it has an atom that no program holds", fn body ->
          Program.load(<<"AMPP", 1, hash::binary, body::binary>>, dialect)
        end)
    end
  end

  defp rules_of_an_atom_in_a_run(
         script,
         {dialect, _pick, _limits, _steps, _answers, _event, _keep} = start,
         place
       ) do
    with {:ok, program} <- compiled(script, dialect),
         {kind, _what, run} when kind != :done <- stop(program, start),
         true <- kind != :error or run.keep_failed,
         {:ok, <<"AMPR", 1, 0, hash::binary-size(32), body::binary>>} <- Ampule.dump(run) do
      an_atom(body, place, "it has an atom that no run holds", fn body ->
        Ampule.load(<<"AMPR", 1, 0, hash::binary, body::binary>>, program)
      end)
    else
      # The script does not compile, the run has ended and is not kept, or it
      # holds too much to be stored where it is paused or failed.
      _nothing_to_store -> :kept
    end
  end

  defp an_atom(body, place, why, load) do
    content =
      Mutate.change(:erlang.binary_to_term(body), [{:put, place, :a_name_in_this_place}])

    body = :erlang.term_to_binary(content, minor_version: 2)
    fresh = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"
    refused = {:error, {:damaged, why}}

    Fuzz.first_broken([
      {"the name of an atom of the VM was not refused with: " <> why,
       fn -> load.(named(body, "erlang")) != refused end},
      {"a name that is no atom was not refused with: " <> why,
       fn -> load.(named(body, fresh)) != refused end},
      {"a name in what was stored became an atom", fn -> atom?(fresh) end}
    ])
  end

  # The binary with a name where the atom :a_name_in_this_place is written.
  defp named(body, name) do
    place = Atom.to_string(:a_name_in_this_place)
    [before, rest] = :binary.split(body, <<119, byte_size(place), place::binary>>)
    <<before::binary, 119, byte_size(name), name::binary, rest::binary>>
  end

  defp atom?(name) do
    _atom = String.to_existing_atom(name)
    true
  rescue
    ArgumentError -> false
  end

  defp loaded_program(stored, dialect) do
    case Program.load(stored, dialect) do
      {:error, reason} ->
        if refusal_of_a_program?(reason),
          do: :kept,
          else: "load/3 refused with what is no reason: #{inspect(reason, limit: 5)}"

      {:ok, %Program{} = program} ->
        a_program(program, dialect)
    end
  end

  defp refusal_of_a_program?(:not_a_program), do: true
  defp refusal_of_a_program?({:format, version}), do: is_integer(version)
  defp refusal_of_a_program?(:library), do: true
  defp refusal_of_a_program?({:damaged, why}), do: words?(why)
  defp refusal_of_a_program?({:missing, [_ | _] = list}), do: Enum.all?(list, &missing?/1)
  defp refusal_of_a_program?(_other), do: false

  defp missing?({:feature, feature}), do: is_atom(feature)

  defp missing?({kind, name, arity}) when kind in [:command, :effect],
    do: is_binary(name) and is_integer(arity)

  defp missing?({kind, name}) when kind in [:context, :atom, :struct, :build, :event, :entry],
    do: is_binary(name)

  defp missing?({:field, name, field}), do: is_binary(name) and is_binary(field)
  defp missing?(_other), do: false

  defp a_program(program, dialect) do
    Fuzz.first_broken([
      {"the program does not come back the same when it is stored again",
       fn -> Program.load(Program.dump(program), dialect) != {:ok, program} end},
      {"the program does not run as a program", fn -> not runs?(program) end},
      # A host sends a program, and starts processes with it.
      {"the program is far larger as a copy than it is in memory",
       fn -> not Script.light?(program) end}
    ])
  end

  # A program of blocks runs from each of its blocks. One that has none, in a
  # dialect whose scripts are made of blocks, has nothing that can be started.
  defp runs?(%Program{dialect: %{entries: []}} = program), do: runs?(program, [])

  defp runs?(program),
    do: Enum.all?(Program.entries(program), &runs?(program, entry: &1))

  defp runs?(program, start) do
    outcome = Host.drive(Ampule.run(program, [limits: @limits, context: @context] ++ start))
    outcome?(outcome) and shown?(Ampule.where(elem(outcome, 2)))
  end

  # ------------------------------------------------------------ the rules themselves

  test "the rules notice what breaks them" do
    {:ok, program} =
      Ampule.compile("x = [1, :gold]\n[ask(\"who?\"), x]", Toolbox, file: "fuzz.amp")

    {:waiting, _request, run} = Ampule.run(program, context: @context)
    {:ok, snapshot} = Ampule.dump(run)

    assert loaded(snapshot, program) == :kept
    assert a_run(run) == :kept
    assert a_run(%{run | limits: %{run.limits | integer_bits: 0}}) =~ "not limits"
    assert a_run(%{run | request: nil}) =~ "waits without a request"

    {:done, _value, done} = Ampule.resume(run, "ada")
    assert a_run(done) =~ "neither waits, nor is paused, nor has failed"

    {:error, _error, failed} = Ampule.resume(run, 5)
    assert a_run(failed) =~ "neither waits, nor is paused, nor has failed"
    {:error, _error, failed} = Ampule.resume(%{run | keep_failed: true}, 5)
    assert a_run(failed) == :kept
    refute goes_on?(failed)
    assert goes_on?(run)

    assert refusal_of_a_run?({:damaged, "it is not the state of a run"})
    refute refusal_of_a_run?({:damaged, :nope})
    refute refusal_of_a_run?(:nope)
    assert outcome?(Ampule.resume(run, "ada"))
    refute outcome?({:done, 1, run})
    refute shown?(nil)

    # Each kind of change gives a snapshot that is refused or is a run.
    for change <- [{:put, 0, :nope}, {:add, 3, 1}, {:copy, 9, 2}, {:drop, 2}, {:twice, 4}] do
      assert loaded(changed(snapshot, [change]), program) == :kept
    end

    assert loaded(flipped(snapshot, [{50, 0}]), program) == :kept
    assert flipped(<<0, 0>>, [{3, 1}]) == <<0, 2>>
    start = {dialect(Toolbox), 0, [], 100, 0, nil, true}
    assert rules_of_a_run("x = 1\nask(\"a\")", start, [{:add, 0, 1}], [{60, 3}]) == :kept
    assert rules_of_a_run("x = 1\nx + nil", start, [{:add, 0, 1}], [{60, 3}]) == :kept
    assert rules_of_a_run("1 +", start, [{:add, 0, 1}], [{60, 3}]) == :kept

    stored = Program.dump(program)
    assert loaded_program(stored, Toolbox) == :kept
    assert a_program(program, Toolbox) == :kept
    assert refusal_of_a_program?({:missing, [{:effect, "ask", 1}, {:atom, "x"}]})
    refute refusal_of_a_program?({:missing, []})
    refute refusal_of_a_program?({:missing, [:nope]})

    for change <- [{:put, 0, :nope}, {:put, 1, 5}, {:add, 3, 1}, {:copy, 9, 2}, {:drop, 2}] do
      assert loaded_program(rewritten(stored, [change]), Toolbox) == :kept
    end

    assert rules_of_a_program("x = 1\nask(\"a\")", Toolbox, [{:add, 5, 1}], [{60, 3}]) == :kept
    assert rules_of_a_program("1 +", Toolbox, [{:add, 5, 1}], [{60, 3}]) == :kept
  end

  # The property says little about runs that failed when few of them are stored,
  # or when every change to one is refused.
  test "runs that failed are stored, and what is changed in them is refused or loaded" do
    scripts = Generators.sample(Generators.script(), 600, 1)
    changes = Generators.sample(Mutate.changes(:run), 600, 2)
    start = {dialect(Toolbox), 0, [], 3_000, 2, nil, true}

    seen =
      for {source, changes} <- Enum.zip(scripts, changes) do
        outcome = Fuzz.guarded(fn -> failed_and_changed(source, start, changes) end)
        assert {:ok, seen, _micros} = outcome, source
        seen
      end

    seen = Enum.frequencies(seen)
    assert Map.get(seen, :failed, 0) > 20, "a changed run that failed was loaded seldom"
    assert Map.get(seen, :refused, 0) > 100, "a changed run that failed was refused seldom"
  end

  defp failed_and_changed(source, start, changes) do
    with {:ok, program} <- compiled(source, elem(start, 0)),
         {:error, _error, run} <- stop(program, start),
         {:ok, snapshot} <- Ampule.dump(run) do
      case Ampule.load(changed(snapshot, changes), program) do
        {:ok, loaded} -> loaded.status
        {:error, _why} -> :refused
      end
    else
      {:error, %Ampule.Error{reason: :state_too_large}} -> :too_large
      _no_failed_run -> :other
    end
  end

  test "a run is stored inside a handler and at a block" do
    source = "ask(\"a\")\n\non :poke, what do\n  [what, ask(\"b\")]\nend"
    {:ok, program} = Ampule.compile(source, Toolbox, file: "fuzz.amp")
    start = fn event -> {dialect(Toolbox), 0, [], 100, 0, event, false} end

    # The event took the run over, and the frame of the handler is what is stored.
    assert {:waiting, %Request{args: ["b"]}, handling} = stop(program, start.({:poke, 1}))
    {:ok, snapshot} = Ampule.dump(handling)
    assert {:took, _handler, _wait, [], 0} = List.last(elem(elem(state(snapshot), 6), 4))

    # An event that ends the run, or that the run does not take, leaves the
    # run where it waits.
    assert {:waiting, %Request{args: ["a"]}, _run} = stop(program, start.({:stop, nil}))
    assert {:waiting, %Request{args: ["a"]}, _run} = stop(program, start.({:tick, 99}))
    assert {:waiting, %Request{args: ["a"]}, _run} = stop(program, start.(nil))

    for event <- [{:poke, 1}, {:stop, nil}, nil] do
      assert rules_of_a_run(source, start.(event), [{:add, 0, 1}], [{60, 3}]) == :kept
    end

    blocks = "main do\n  1\nend\n\nstep 2 do\n  ask(\"a\")\nend\n\non :stop do\n  ask(\"b\")\nend"
    {:ok, program} = Ampule.compile(blocks, Blocks.dialect(), file: "fuzz.amp")
    start = fn pick, event -> {Blocks.dialect(), pick, [], 100, 0, event, false} end

    assert entry(program, 5) == [entry: {:step, 2}]
    assert {:done, 1, _run} = stop(program, start.(0, nil))
    assert {:waiting, %Request{args: ["a"]}, waiting} = stop(program, start.(1, nil))
    {:ok, snapshot} = Ampule.dump(waiting)
    assert [{:block, _function}] = elem(elem(state(snapshot), 6), 4)

    for pick <- 0..1, event <- [{:stop, nil}, nil] do
      assert rules_of_a_run(blocks, start.(pick, event), [{:add, 0, 1}], [{60, 3}]) == :kept
    end

    assert runs?(program)
    assert a_program(program, Blocks.dialect()) == :kept
    assert rules_of_a_program(blocks, Blocks.dialect(), [{:add, 5, 1}], [{60, 3}]) == :kept

    # A script that is built from a module, stored where it waits in there.
    module = %{"Alpha" => "defmodule Alpha do\n  def asked(t), do: [ask(t), t]\nend\n"}
    built = {"import Alpha\nx = asked(\"a\")\nx", module}
    assert {:ok, %Program{modules: [%{name: "Alpha"}]}} = compiled(built, Toolbox)

    toolbox = Toolbox.__dialect__()
    {:ok, program} = compiled(built, toolbox)

    assert {:waiting, %Request{args: ["a"]}, _run} =
             stop(program, {toolbox, 0, [], 100, 0, nil, false})

    for change <- [[{:add, 0, 1}], [{:add, 5, 1}], [{:put, 3, []}], [{:drop, 2}, {:twice, 9}]] do
      assert rules_of_a_run(built, {toolbox, 0, [], 100, 0, nil, true}, change, [{60, 3}]) ==
               :kept

      assert rules_of_a_program(built, toolbox, change, [{700, 3}]) == :kept
    end

    # A script of blocks without a block has nothing to start.
    assert {:ok, empty} = Ampule.compile("def f(), do: 1", Blocks.dialect())
    assert runs?(empty)
  end

  # What a snapshot without a signature holds.
  defp state(<<"AMPR", 1, 0, _hash::binary-size(32), body::binary>>),
    do: :erlang.binary_to_term(body)
end
