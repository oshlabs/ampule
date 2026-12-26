defmodule Ampule.StorageFuzzTest do
  @moduledoc false
  # A stored run and a stored program come from where the host keeps them, and
  # somebody else may have written there. Random scripts are run to a stop and
  # stored, and what was stored is changed: single bits, and whole parts of what
  # it holds, with a hash that fits the change. Loading is a border. Whatever it
  # is given:
  #
  #   - it gives a run or a program, or one of its refusals, and never raises,
  #     hangs or takes much memory;
  #   - what it gives is one: its limits are limits, it can be looked at, it
  #     goes on under the rules of the interpreter, and it can be stored again
  #     and comes back the same;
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
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Mutate
  alias Ampule.Test.Toolbox

  doctest Ampule.Test.Mutate

  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  # Places of bits to turn over: a byte, counted round, and a bit of it.
  defp flips do
    list_of(tuple({integer(0..20_000), integer(0..7)}), min_length: 1, max_length: 3)
  end

  for seed <- Fuzz.seeds() do
    property "a stored run that was changed is refused or is a run (seed #{seed})" do
      check all source <- Generators.script(),
                limits <- Generators.limits(),
                steps <- integer(1..3_000),
                answers <- integer(0..3),
                changes <- Mutate.changes(),
                flips <- flips(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome =
          Fuzz.guarded(fn -> rules_of_a_run(source, limits, steps, answers, changes, flips) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert {:ok, :kept, _micros} = outcome,
               "with limits #{inspect(limits)}, a first call of #{steps} steps, #{answers} answers, " <>
                 "the changes #{inspect(changes, limit: 30)} and the bits #{inspect(flips)}, " <>
                 "this script:\n\n#{source}"
      end
    end

    property "a stored program that was changed is refused or is a program (seed #{seed})" do
      check all source <- Generators.script(),
                changes <- Mutate.changes(),
                flips <- flips(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome =
          Fuzz.guarded(fn -> rules_of_a_program(source, changes, flips) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert {:ok, :kept, _micros} = outcome,
               "with the changes #{inspect(changes, limit: 30)} and the bits #{inspect(flips)}, " <>
                 "this script:\n\n#{source}"
      end
    end
  end

  # ------------------------------------------------------------ stored runs

  # Runs in the guarded process, and gives :kept or which rule was broken.
  defp rules_of_a_run(source, limits, steps, answers, changes, flips) do
    with {:ok, program} <- Ampule.compile(source, Toolbox, file: "fuzz.amp"),
         {kind, _what, run} when kind in [:waiting, :paused] <-
           stop(program, limits, steps, answers),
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
      # The script does not compile, the run has ended, or it holds too much
      # to be stored where it is paused.
      _nothing_to_store -> :kept
    end
  end

  # The run after a first call and some answers.
  defp stop(program, limits, steps, answers) do
    answered(Ampule.run(program, steps: steps, limits: limits, context: @context), answers)
  end

  defp answered({:waiting, request, run}, answers) when answers > 0,
    do: answered(Ampule.resume(run, Host.answer(request), steps: 200), answers - 1)

  defp answered(outcome, _answers), do: outcome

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
      {"the run neither waits nor is paused", fn -> run.status not in [:waiting, :paused] end},
      {"the run waits without a request, or has a request and does not wait",
       fn -> run.status == :waiting != is_struct(run.request, Request) end},
      {"where/1 gives no report that can be shown", fn -> not shown?(Ampule.where(run)) end},
      {"the run does not go on as a run", fn -> not outcome?(gone_on(run)) end},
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

  defp rules_of_a_program(source, changes, flips) do
    case Ampule.compile(source, Toolbox, file: "fuzz.amp") do
      {:error, [_diagnostic]} ->
        :kept

      {:ok, program} ->
        stored = Program.dump(program)

        Fuzz.first_broken([
          {"a stored program that nobody changed came back as another program",
           fn -> Program.load(stored, Toolbox) != {:ok, program} end},
          {fn -> "with a part changed: " <> loaded_program(rewritten(stored, changes)) end,
           fn -> loaded_program(rewritten(stored, changes)) != :kept end},
          {fn -> "with a bit changed: " <> loaded_program(flipped(stored, flips)) end,
           fn -> loaded_program(flipped(stored, flips)) != :kept end}
        ])
    end
  end

  # What a stored program holds, changed, with the hash of the changed code:
  # the hash is no secret, and whoever changes the code can make it anew.
  defp rewritten(<<"AMPP", 1, _hash::binary-size(32), body::binary>>, changes) do
    content = Mutate.change(:erlang.binary_to_term(body), changes)

    code =
      case content do
        {_file, code, _debug} -> code
        _other -> nil
      end

    hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
    <<"AMPP", 1, hash::binary, :erlang.term_to_binary(content, minor_version: 2)::binary>>
  end

  defp loaded_program(stored) do
    case Program.load(stored, Toolbox) do
      {:error, reason} ->
        if refusal_of_a_program?(reason),
          do: :kept,
          else: "load/3 refused with what is no reason: #{inspect(reason, limit: 5)}"

      {:ok, %Program{} = program} ->
        a_program(program)
    end
  end

  defp refusal_of_a_program?(:not_a_program), do: true
  defp refusal_of_a_program?({:format, version}), do: is_integer(version)
  defp refusal_of_a_program?({:damaged, why}), do: words?(why)
  defp refusal_of_a_program?({:missing, [_ | _] = list}), do: Enum.all?(list, &missing?/1)
  defp refusal_of_a_program?(_other), do: false

  defp missing?({:feature, feature}), do: is_atom(feature)

  defp missing?({kind, name, arity}) when kind in [:command, :effect],
    do: is_binary(name) and is_integer(arity)

  defp missing?({kind, name}) when kind in [:context, :atom, :struct, :build],
    do: is_binary(name)

  defp missing?({:field, name, field}), do: is_binary(name) and is_binary(field)
  defp missing?(_other), do: false

  defp a_program(program) do
    Fuzz.first_broken([
      {"the program does not come back the same when it is stored again",
       fn -> Program.load(Program.dump(program), Toolbox) != {:ok, program} end},
      {"the program does not run as a program", fn -> not runs?(program) end}
    ])
  end

  defp runs?(program) do
    outcome = Host.drive(Ampule.run(program, limits: @limits, context: @context))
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
    assert a_run(done) =~ "neither waits nor is paused"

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
    assert rules_of_a_run("x = 1\nask(\"a\")", [], 100, 0, [{:add, 0, 1}], [{60, 3}]) == :kept
    assert rules_of_a_run("1 +", [], 100, 0, [{:add, 0, 1}], [{60, 3}]) == :kept

    stored = Program.dump(program)
    assert loaded_program(stored) == :kept
    assert a_program(program) == :kept
    assert refusal_of_a_program?({:missing, [{:effect, "ask", 1}, {:atom, "x"}]})
    refute refusal_of_a_program?({:missing, []})
    refute refusal_of_a_program?({:missing, [:nope]})

    for change <- [{:put, 0, :nope}, {:put, 1, 5}, {:add, 3, 1}, {:copy, 9, 2}, {:drop, 2}] do
      assert loaded_program(rewritten(stored, [change])) == :kept
    end

    assert rules_of_a_program("x = 1\nask(\"a\")", [{:add, 5, 1}], [{60, 3}]) == :kept
    assert rules_of_a_program("1 +", [{:add, 5, 1}], [{60, 3}]) == :kept
  end
end
