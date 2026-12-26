defmodule Ampule.AtomsTest do
  @moduledoc false
  # Atoms are never freed, and the table of atoms is one for the whole VM. So no
  # name that a script writer chooses may become an atom, whether the script
  # compiles, is refused, runs or fails.
  #
  # Not async: nothing else may make atoms while this test counts them.
  use ExUnit.Case, async: false

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Report

  # Every place where a script can put a name of its own choosing.
  defp scripts(name) do
    [
      "#{name} = 1\n#{name} + 1",
      "#{name} = 1\n#{name} + nil",
      "#{name}",
      "undefined_#{name} + 1",
      "def #{name}(a_#{name}, b_#{name}), do: a_#{name} + b_#{name}\n#{name}(1, 2)",
      "def #{name}(x), do: #{name}(x)\n#{name}(1)",
      "def f_#{name}(x), do: 1 + f_#{name}(x)\nf_#{name}(1)",
      "#{name}(1)",
      "#{name}.(1)",
      "f = fn #{name} -> #{name} + nil end\nf.(1)",
      "case 1 do\n  #{name} -> #{name}\nend",
      "1 |> #{name}()",
      ":#{name}",
      ":\"#{name} with a space\"",
      ":\"#{name}\#{1}\"",
      "%{#{name}: 1}",
      "%{\"#{name}\": 1}",
      "[#{name}: 1]",
      "f(#{name}: 1)",
      "x = 1\nx.#{name}",
      "x = 1\nx.#{name}()",
      "Module#{name}.function_#{name}()",
      "A.B.C#{name}.f()",
      ":module_#{name}.function_#{name}()",
      "%Struct#{name}{field_#{name}: 1}",
      "&#{name}/1",
      "&Module#{name}.#{name}/2",
      "@#{name}",
      "@#{name} 1",
      "~#{String.upcase(String.slice(name, 0, 1))}(#{name})",
      "'#{name}'",
      "\"#{name}\"",
      "\"\#{#{name}}\"",
      "#{name} do\n  1\nend",
      "if true do\n  1\n#{name}\n  2\nend",
      "if true, do: 1, #{name}: 2",
      "def #{name}",
      "def #{name}(), #{name}: 1",
      "#{name} +",
      "#{name} #{name} #{name}",
      "(#{name}",
      "#{name}:",
      "#{name}?",
      "#{name}!",
      "_#{name}",
      "#{name}@",
      "é#{name} = 1",
      "#{name}.#{name}.#{name}",
      "fn #{name}, #{name} -> 1 end",
      "#{name} = fn -> 1 end\n#{name}"
    ]
  end

  defp exercise(tag) do
    for round <- 1..40,
        source <- scripts("#{tag}_#{round}_#{System.unique_integer([:positive])}") do
      shown(source, Ampule.compile(source, %Dialect{}, file: "atoms.amp"))
    end
  end

  # Everything that makes text out of a script: a diagnostic, and the report of
  # a run however it ends.
  defp shown(_source, {:error, [diagnostic]}), do: Diagnostic.format(diagnostic)

  defp shown(source, {:ok, program}) do
    case Ampule.run(program, steps: 200) do
      {:done, _value, run} -> Report.format(Ampule.where(run))
      {:paused, _why, run} -> Report.format(Ampule.where(run), source: source)
      {:error, error, _run} -> Report.format(error.report, source: source)
    end
  end

  test "no name of a script becomes an atom" do
    # The first round loads the modules that are used and makes what atoms they
    # make. The count is taken after it. Elixir's parser makes an atom for a sigil
    # of one letter, which are 52 atoms at most, so each of them is used once first.
    for letter <- Enum.concat(?a..?z, ?A..?Z) do
      {:error, [_diagnostic]} = Ampule.compile("~" <> <<letter>> <> "(x)", %Dialect{})
    end

    exercise("warm")
    before = :erlang.system_info(:atom_count)

    results = exercise("fresh")

    assert :erlang.system_info(:atom_count) == before
    assert length(results) == 40 * length(scripts("x"))
    assert Enum.all?(results, &is_binary/1)
  end
end
