defmodule Ampule.CompilerFuzzTest do
  @moduledoc false
  # Text of every sort goes to the compiler: pieces of Elixir in no order, and
  # scripts with random damage. The compiler is a border. Whatever it is given:
  #
  #   - it gives a program or one diagnostic, and never raises, hangs or takes
  #     much memory;
  #   - a diagnostic is one line of text of limited length, its place is in the
  #     text, and nothing of the inner workings shows in it;
  #   - the same text gives the same program;
  #   - a program that it lets through runs under the rules of the interpreter;
  #   - that program is about as large as a copy as it is in memory, so it can
  #     be sent to another process;
  #   - and that program comes back as it was when it is stored and loaded.
  #
  # The text of a script module is text of the same sort: it comes from where
  # the host keeps its modules. So scripts are compiled with a module that has
  # gone wrong as well, and the rules are the same. The place of a diagnostic
  # is then in the text of the module that it names.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Diagnostic
  alias Ampule.Program
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "the compiler keeps its rules on pieces of Elixir in no order (seed #{seed})" do
      check all source <- Generators.noise(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(150) do
        outcome = Fuzz.guarded(fn -> rules(source) end, timeout: 20_000)

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} this text:\n\n#{inspect(source, printable_limit: :infinity)}"
      end
    end

    property "the compiler keeps its rules on damaged scripts (seed #{seed})" do
      check all source <- Generators.damaged(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome = Fuzz.guarded(fn -> rules(source) end, timeout: 20_000)

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} this text:\n\n#{inspect(source, printable_limit: :infinity)}"
      end
    end

    property "the compiler keeps its rules on a script module that has gone wrong (seed #{seed})" do
      check all {source, modules} <- Generators.damaged_modules(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome = Fuzz.guarded(fn -> rules(source, modules) end, timeout: 20_000)

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} this script:\n\n#{source}\nwith these modules:\n\n" <>
                 inspect(modules, printable_limit: :infinity)
      end
    end
  end

  # Runs in the guarded process, and gives :kept or which rule was broken.
  defp rules(source, modules \\ %{}) do
    compile = fn ->
      Ampule.compile(source, Toolbox, file: "fuzz.amp", loader: &Map.fetch(modules, &1))
    end

    case compile.() do
      {:ok, program} ->
        program(program, compile)

      {:error, [%Diagnostic{module: nil} = diagnostic]} ->
        diagnostic(diagnostic, source)

      {:error, [%Diagnostic{module: module, file: nil} = diagnostic]}
      when is_map_key(modules, module) ->
        # The loader of this test names no file for a module, so the diagnostic
        # has none. Its place is in the text of the module that it names.
        diagnostic(%{diagnostic | file: "fuzz.amp"}, Map.fetch!(modules, module))

      _other ->
        "compile/3 gave neither a program nor a list of one diagnostic"
    end
  end

  defp program(program, compile) do
    {:ok, again} = compile.()

    Fuzz.first_broken([
      {"the same text gave another program", fn -> again.hash != program.hash end},
      {"the same text gave other code", fn -> again.code != program.code end},
      {"the program does not run by the rules", fn -> not runs?(program) end},
      {"the program is far larger as a copy than it is in memory",
       fn -> not Script.light?(program) end},
      {"the program came back as another program after it was stored",
       fn -> Program.load(Program.dump(program), Toolbox) != {:ok, program} end}
    ])
  end

  defp runs?(program) do
    limits = [run_steps: 3_000, call_depth: 100, value_bytes: 10_000]

    case Host.drive(Ampule.run(program, limits: limits, context: Toolbox.context())) do
      {:done, _value, _run} -> true
      {:paused, :budget, _run} -> true
      {:paused, {:quota, :notify}, _run} -> true
      {:error, error, _run} -> error.reason != :internal
      _other -> false
    end
  end

  defp diagnostic(diagnostic, source) do
    lines = String.split(source, "\n")
    text = Diagnostic.format(diagnostic)

    Fuzz.first_broken([
      {fn -> "the message is not one line of at most 300 bytes: #{shown(diagnostic.message)}" end,
       fn -> not line?(diagnostic.message) end},
      {"the hint is not one line of at most 300 bytes", fn -> not hint?(diagnostic.hint) end},
      {fn -> "the message shows the inner workings: #{diagnostic.message}" end,
       fn -> inner_notation?(diagnostic.message <> " " <> (diagnostic.hint || "")) end},
      {"there is a column or an excerpt without a line", fn -> not placed?(diagnostic) end},
      {fn -> "the place #{diagnostic.line}:#{diagnostic.column} is not in the text" end,
       fn -> not place?(diagnostic, lines) end},
      {"the text of the diagnostic is not text of at most 2,000 bytes",
       fn -> not text?(text) end},
      {"the severity or the file is wrong", fn -> not labelled?(diagnostic) end}
    ])
  end

  defp shown(message), do: inspect(message, printable_limit: 400, limit: 50)

  defp line?(text) do
    is_binary(text) and String.valid?(text) and text != "" and byte_size(text) <= 300 and
      not String.contains?(text, ["\n", "\r"])
  end

  defp hint?(nil), do: true
  defp hint?(hint), do: line?(hint)

  defp inner_notation?(text),
    do: String.contains?(text, ["$a", "$name", "<<\"", "{atom,", "Elixir."])

  # A diagnostic without a line has no column and no line of the script either.
  defp placed?(%{line: nil, column: nil, excerpt: nil}), do: true
  defp placed?(%{line: line}), do: line != nil

  # The line is one of the text, and the column is on it or just behind its end.
  defp place?(%{line: nil}, _lines), do: true

  defp place?(%{line: line, column: column}, lines) do
    is_integer(line) and line >= 1 and line <= length(lines) and
      column?(column, Enum.at(lines, line - 1))
  end

  defp column?(nil, _line), do: true
  defp column?(column, line), do: is_integer(column) and column in 1..(byte_size(line) + 2)

  defp text?(text), do: String.valid?(text) and byte_size(text) <= 2_000

  defp labelled?(diagnostic), do: diagnostic.severity == :error and diagnostic.file == "fuzz.amp"

  test "the rules notice a diagnostic that breaks them" do
    good = %Diagnostic{
      message: "undefined variable x",
      file: "fuzz.amp",
      line: 1,
      column: 1,
      excerpt: "x"
    }

    assert diagnostic(good, "x") == :kept
    assert diagnostic(%{good | line: 2}, "x") =~ "is not in the text"
    assert diagnostic(%{good | column: 9}, "x") =~ "is not in the text"
    assert diagnostic(%{good | message: "two\nlines"}, "x") =~ "not one line"
    assert diagnostic(%{good | message: "before: {'$a',<<\"x\">>}"}, "x") =~ "inner workings"
    assert diagnostic(%{good | line: nil}, "x") =~ "without a line"
    assert rules("x = 1\nx + 1") == :kept
    assert rules("x +") == :kept

    # A script with a module: a program, and a diagnostic in the module, whose
    # place is in the text of the module and not in the script.
    module = fn body -> %{"Alpha" => "defmodule Alpha do\n\n\n  def f, do: #{body}\nend"} end
    assert rules("Alpha.f()", module.("1")) == :kept
    assert rules("Alpha.f()", module.("y")) == :kept
    assert rules("Alpha.f()", %{"Alpha" => <<255>>}) == :kept
    assert rules("Alpha.f()", %{}) == :kept

    assert {:error, [in_module]} =
             Ampule.compile("Alpha.f()", Toolbox,
               file: "fuzz.amp",
               loader: &Map.fetch(module.("y"), &1)
             )

    assert {in_module.module, in_module.file, in_module.line} == {"Alpha", nil, 4}
    assert diagnostic(%{in_module | file: "fuzz.amp"}, "Alpha.f()") =~ "is not in the text"
  end
end
