defmodule Ampule.ModulesFuzzTest do
  @moduledoc false
  # Random scripts, each written twice: once with its functions in it, and once
  # with those functions in three script modules that import each other. Both
  # are run under random limits, with the host of the tests. Whatever the script
  # does, a script that is built from modules keeps these rules:
  #
  #   - it compiles, the loader is asked once for each of its modules and for
  #     nothing else, and the program lists them with the digests of their texts;
  #   - it does what the script with its own functions does: the same result
  #     after the same steps, the same request to the host, the same error
  #     with the same message, at a place in the function of the same name and
  #     after the same calls;
  #   - every place of its reports names the module of the function that it
  #     is in, and no module where it is in the script itself;
  #   - in many small calls it ends where one call ends, after the same steps;
  #   - stored and loaded it is the same program, which needs no loader;
  #   - a run of it that is written out and read back at its stops, into the
  #     program as it was loaded, ends where the others end.
  #
  # The same holds for a script that is made of blocks, from each of its blocks.
  #
  # A function that a module defines with defp is for that module alone: a
  # script that calls one from outside of the module, in any way, is refused,
  # with a message that names the function.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script, only: [summary: 1, in_slices: 3]

  alias Ampule.Program
  alias Ampule.Test.Blocks
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  @names ["Alpha", "Beta.Gamma", "Tools_2"]

  for seed <- Fuzz.seeds(), {words, kind} <- [{"", :script}, {" of blocks", :blocks}] do
    property "a script#{words} in modules does what the script does (seed #{seed})" do
      check all texts <- Generators.modular(unquote(kind)),
                limits <- Generators.limits(),
                slices <- Generators.slices(),
                pick <- integer(0..3),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(40) do
        dialect = dialect(unquote(kind))

        # Storing has a guarded process of its own with twice the room, as in
        # the test of the interpreter: the limit on memory is for what the runs
        # hold. A state of nearly the largest size, function values that keep
        # each other, was written, read and compared at stop after stop. That
        # made a heap of 23 MB, a collection holds the old heap and the new one,
        # and the process ended at 64 MB at the seventh stop.
        for {rules, megabytes} <- [{&rules/4, 64}, {&rules_of_storing/4, 128}] do
          outcome =
            Fuzz.guarded(fn -> rules.(texts, dialect, [pick: pick, limits: limits], slices) end,
              max_heap_bytes: megabytes * 1024 * 1024,
              timeout: 20_000
            )

          {_script, split, modules} = texts

          assert match?({:ok, :kept, _micros}, outcome),
                 "#{Fuzz.broken(outcome)} with limits #{inspect(limits)}, calls of #{inspect(slices)} steps and block " <>
                   "#{pick}, this script:\n\n#{split}\n" <>
                   Enum.map_join(@names, "\n", &Map.fetch!(modules, &1))
        end
      end
    end
  end

  for seed <- Fuzz.seeds() do
    property "a function that a module keeps to itself is not called from outside (seed #{seed})" do
      check all kind <- member_of([:script, :blocks]),
                {split, modules, {module, name}} = texts <- Generators.hidden(kind),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(40) do
        outcome =
          Fuzz.guarded(fn -> rules_of_hidden(texts, dialect(kind)) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with #{name} of #{module} private, this script:\n\n#{split}\n" <>
                 Enum.map_join(@names, "\n", &Map.fetch!(modules, &1))
      end
    end
  end

  defp dialect(:script), do: Toolbox.__dialect__()
  defp dialect(:blocks), do: Blocks.dialect()

  # ------------------------------------------------------------ the rules

  # A loader that notes what it is asked, in the process that compiles.
  defp loader(modules) do
    fn name ->
      Process.put(:asked, [name | Process.get(:asked, [])])
      Map.fetch(modules, name)
    end
  end

  defp compiled({script, split, modules}, dialect) do
    Process.put(:asked, [])

    with {:ok, whole} <- Ampule.compile(script, dialect, file: "fuzz.amp"),
         {:ok, built} <- Ampule.compile(split, dialect, file: "fuzz.amp", loader: loader(modules)) do
      {:ok, whole, built, Enum.reverse(Process.get(:asked))}
    else
      {:error, [diagnostic]} ->
        "it does not compile, in #{diagnostic.module || "the script"}: #{diagnostic.message}"
    end
  end

  # The options of a run: the block that it starts at, for a script of blocks.
  defp options(program, pick: pick, limits: limits) do
    case Program.entries(program) do
      [] ->
        [limits: limits, context: @context]

      entries ->
        [entry: Enum.at(entries, rem(pick, length(entries))), limits: limits, context: @context]
    end
  end

  # Runs in the guarded process. Gives :kept, or a short text that says which
  # rule was broken. It never gives a run: a run can hold a value that is huge
  # when it is copied to the test process.
  defp rules({_script, _split, modules} = texts, dialect, start, slices) do
    with {:ok, whole, built, asked} <- compiled(texts, dialect) do
      opts = options(built, start)
      one = known(Host.drive(Ampule.run(whole, options(whole, start))))
      other = known(Host.drive(Ampule.run(built, opts)))
      pieces = known(in_slices(built, slices, [answer: &Host.answer/1] ++ opts))

      Fuzz.first_broken([
        {fn -> "the loader was asked for #{inspect(asked)}" end, fn -> asked != @names end},
        {"the program does not list the modules that it was built from",
         fn -> built.modules != versions(modules) end},
        {"the program does not need import", fn -> :import not in built.needs.features end},
        {"the two programs have other blocks",
         fn -> Program.entries(whole) != Program.entries(built) end},
        {fn -> "in modules it does something else: #{brief(other)} and not #{brief(one)}" end,
         fn -> one.digest != other.digest end},
        {"a place of a report names another module than its function does",
         fn -> not other.placed? end},
        {fn -> "small calls end elsewhere: #{brief(pieces)} and not #{brief(other)}" end,
         fn -> pieces.summary != other.summary end}
      ])
    end
  end

  # What the rules look at in an outcome. The run itself is let go: each of
  # the three can hold as much as the limits allow, and the process has the
  # room of one run.
  defp known(outcome) do
    known = %{digest: digest(outcome), summary: summary(outcome), placed?: placed?(outcome)}
    :erlang.garbage_collect()
    known
  end

  # Runs in a guarded process, and gives :kept or what was broken. The script
  # has one mistake: it calls a function that its module defines with defp.
  defp rules_of_hidden({split, modules, {module, name}}, dialect) do
    without = "undefined function #{name}/"
    with_module = "#{module}.#{name}/"

    case Ampule.compile(split, dialect, loader: &Map.fetch(modules, &1)) do
      {:ok, _program} ->
        "a private function was called from outside of its module"

      {:error, [%{message: message, module: where}]} ->
        Fuzz.first_broken([
          {"the script is refused for something else: #{message}",
           fn ->
             not (String.starts_with?(message, without) or
                    (String.starts_with?(message, with_module) and
                       String.ends_with?(message, " is not defined or is private")))
           end},
          {"a call without the name of the module is refused inside of that module",
           fn -> String.starts_with?(message, without) and where == module end}
        ])
    end
  end

  # Whether every place of the report of an outcome names the module that its
  # function is written in, and none for a place in the script.
  defp placed?({:done, _value, _run}), do: true
  defp placed?({:error, error, _run}), do: placed_in?(error.report)
  defp placed?({_waiting_or_paused, _what, run}), do: placed_in?(Ampule.where(run))

  defp placed_in?(report) do
    waiting = if report.waiting, do: [report.waiting.at | report.waiting.stack], else: []

    # A function value of a name, as in &abs/1, is called by that name wherever
    # it is written, so its name does not say which text it is in.
    Enum.all?(List.wrap(report.at) ++ report.stack ++ waiting, fn place ->
      String.starts_with?(place.in, "&") or
        place.module == Enum.find(@names, &String.contains?(place.in, &1 <> "."))
    end)
  end

  defp versions(modules) do
    for name <- @names,
        do: %{name: name, file: nil, digest: :crypto.hash(:sha256, Map.fetch!(modules, name))}
  end

  # Runs in a guarded process as well, and gives the same.
  defp rules_of_storing(texts, dialect, start, slices) do
    with {:ok, _whole, built, _asked} <- compiled(texts, dialect) do
      opts = options(built, start)

      # Where the run ends, and not the run: writing a run out takes room of
      # its own, and a long fuzz run found the two to be too much together.
      expected = summary(Host.drive(Ampule.run(built, opts)))
      :erlang.garbage_collect()

      case Program.load(Program.dump(built), dialect) do
        {:ok, ^built = loaded} ->
          stored = stored_slices(loaded, slices, opts)

          Fuzz.first_broken([
            {fn -> "a run that was stored at its stops: #{stored_brief(stored)}" end,
             fn -> match?({:broken, _words}, stored) or summary(stored) != expected end}
          ])

        {:ok, _other} ->
          "the program came back as another program after it was stored"

        {:error, reason} ->
          "the stored program was refused: #{inspect(reason, limit: 5, printable_limit: 200)}"
      end
    end
  end

  # What an outcome is, apart from the places in the text: a function of a
  # module is named with its module, and its lines are those of the module.
  defp digest({:done, value, run}), do: {:done, value, run.steps}

  defp digest({:waiting, request, run}) do
    {:waiting, {request.id, request.effect, request.args}, run.steps, shape(Ampule.where(run))}
  end

  defp digest({:paused, why, run}), do: {:paused, why, run.steps, shape(Ampule.where(run))}

  defp digest({:error, error, run}),
    do: {:error, error.reason, run.steps, bare(error.message), shape(error.report)}

  defp shape(report) do
    {report.kind, bare(report.message), bare(report.hint), report.at && bare(report.at.in),
     for(call <- report.stack, do: {bare(call.in), call.times, call.through}), report.more_calls,
     report.variables, waited(report.waiting)}
  end

  defp waited(nil), do: nil

  defp waited(%{at: at, stack: stack, more_calls: more}),
    do: {bare(at.in), for(call <- stack, do: {bare(call.in), call.times}), more}

  # A text without the names of the modules in front of the names of functions.
  defp bare(nil), do: nil
  defp bare(text), do: String.replace(text, Enum.map(@names, &(&1 <> ".")), "")

  defp brief(%{digest: digest}), do: inspect(digest, printable_limit: 300, limit: 20)

  # The run is written out and read back at each of its first stops, and goes
  # on from what was read. Gives how it ended, or what went wrong on the way.
  @stored_stops 30

  defp stored_slices(program, [first | rest] = slices, opts) do
    stored(Ampule.run(program, [steps: first] ++ opts), rest, slices, @stored_stops)
  catch
    {:broken, words} -> {:broken, words}
  end

  defp stored(outcome, [], slices, left), do: stored(outcome, slices, slices, left)

  defp stored({:paused, :slice, run}, [steps | rest], slices, left),
    do: stored(Ampule.continue(reloaded(run, left), steps: steps), rest, slices, left - 1)

  defp stored({:waiting, _request, run}, [steps | rest], slices, left) do
    loaded = reloaded(run, left)
    answer = Host.answer(loaded.request)
    stored(Ampule.resume(loaded, answer, steps: steps), rest, slices, left - 1)
  end

  defp stored(outcome, _rest, _slices, _left), do: outcome

  defp reloaded(run, left) when left <= 0, do: run

  # A run that was written out holds no more than the limit for it, so it can
  # be compared.
  defp reloaded(run, _left) do
    case Ampule.dump(run) do
      {:ok, snapshot} ->
        case Ampule.load(snapshot, run.program) do
          {:ok, loaded} when loaded == run ->
            loaded

          {:ok, _other} ->
            throw({:broken, "it came back as another run"})

          {:error, reason} ->
            throw({:broken, "it was refused, #{inspect(reason, limit: 5, printable_limit: 200)}"})
        end

      {:error, %Ampule.Error{reason: :state_too_large}} when run.status == :paused ->
        run

      {:error, _error} ->
        throw({:broken, "it waits and could not be written out"})
    end
  end

  defp stored_brief({:broken, words}), do: words
  defp stored_brief(stored), do: stored |> summary() |> inspect(printable_limit: 300, limit: 20)

  # ------------------------------------------------------------ the test itself

  defp modules(functions) do
    Map.new(@names, fn name ->
      imports = for other <- @names, other != name, do: "  import #{other}\n"
      {name, "defmodule #{name} do\n#{imports}#{if name == "Alpha", do: functions}end\n"}
    end)
  end

  @imports "import Alpha\nimport Beta.Gamma\nimport Tools_2\n"
  @start [pick: 0, limits: []]

  test "the rules are kept by a script and its modules that do the same" do
    for {functions, rest} <- [
          {"def f(n), do: n + 1\n", "f(1)\n"},
          {"def f(n), do: n + :a\n", "f(1)\n"},
          {"def f(n), do: ask(n)\n", "f(\"who?\") <> f(1)\n"},
          {"def f(n), do: f(n + 1)\n", "f(1)\n"},
          {"def f(n), do: 1 + f(n + 1)\n", "x = 1\nf(x)\n"},
          {"def f(n) when n > 1, do: n\n", "Enum.map([2, 1], &f/1)\n"}
        ] do
      texts = {functions <> rest, @imports <> rest, modules(functions)}
      assert rules(texts, Toolbox.__dialect__(), @start, [7, 3]) == :kept
      assert rules_of_storing(texts, Toolbox.__dialect__(), @start, [7, 3]) == :kept
    end

    blocks = "main do\n  f(1)\nend\n\nstep 2 do\n  ask(\"a\") <> f(2)\nend\n"

    texts =
      {"def f(n), do: n * 2\n" <> blocks, @imports <> blocks, modules("def f(n), do: n * 2\n")}

    for pick <- 0..1 do
      assert rules(texts, Blocks.dialect(), [pick: pick, limits: []], [5]) == :kept
      assert rules_of_storing(texts, Blocks.dialect(), [pick: pick, limits: []], [5]) == :kept
    end
  end

  test "the rules notice modules that do something else than the script" do
    check = fn functions, in_modules, rest ->
      texts = {functions <> rest, @imports <> rest, modules(in_modules)}
      rules(texts, Toolbox.__dialect__(), @start, [7, 3])
    end

    # Another result, other steps, another message, another function.
    assert check.("def f(n), do: n + 1\n", "def f(n), do: n + 2\n", "f(1)\n") =~
             "in modules it does something else"

    assert check.("def f(n), do: n + 1\n", "def f(n), do: n + 1 + 0\n", "f(1)\n") =~
             "in modules it does something else"

    assert check.("def f(n), do: n + :a\n", "def f(n), do: n + :b\n", "f(1)\n") =~
             "in modules it does something else"

    assert check.(
             "def f(n), do: g(n)\ndef g(n), do: 1 + n + :a\n",
             "def f(n), do: 1 + n + :a\ndef g(n), do: f(n)\n",
             "1 + f(1)\n"
           ) =~ "in modules it does something else"

    assert check.("def f(n), do: n\n", "def g(n), do: n\n", "f(1)\n") ==
             "it does not compile, in the script: undefined function f/1"

    assert check.("def f(n), do: n\n", "def f(n), do: m\n", "f(1)\n") ==
             "it does not compile, in Alpha: undefined variable m"

    # A module that is not the text that the loader gave.
    texts = {"def f(n), do: n\nf(1)\n", @imports <> "f(1)\n", modules("def f(n), do: n\n")}
    {:ok, _whole, built, asked} = compiled(texts, Toolbox.__dialect__())
    assert asked == @names
    assert built.modules == versions(elem(texts, 2))
    refute built.modules == versions(modules("def f(n),  do: n\n"))
  end

  test "the rule of private functions is kept, and notices one that can be called" do
    dialect = Toolbox.__dialect__()
    private = modules("defp f(n), do: n\ndef g(n), do: f(n)\n")
    public = modules("def f(n), do: n\ndef g(n), do: f(n)\n")

    for rest <- ["f(1)\n", "Alpha.f(1)\n", "g = &f/1\ng.(1)\n", "Enum.map([1], &Alpha.f/1)\n"] do
      assert rules_of_hidden({@imports <> rest, private, {"Alpha", "f"}}, dialect) == :kept

      assert rules_of_hidden({@imports <> rest, public, {"Alpha", "f"}}, dialect) ==
               "a private function was called from outside of its module"
    end

    # The module itself calls its private function, and by its own name it cannot.
    assert {:ok, _program} =
             Ampule.compile(@imports <> "g(1)\n", dialect, loader: &Map.fetch(private, &1))

    inside = modules("defp f(n), do: n\ndef g(n), do: Alpha.f(n)\n")
    assert rules_of_hidden({@imports <> "g(1)\n", inside, {"Alpha", "f"}}, dialect) == :kept

    # Another mistake is not taken for this one.
    other = modules("defp f(n), do: m\n")

    assert rules_of_hidden({@imports <> "g(1)\n", other, {"Alpha", "f"}}, dialect) ==
             "the script is refused for something else: undefined function g/1"
  end
end
