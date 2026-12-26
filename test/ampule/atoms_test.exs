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
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Symbol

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
      "#{name} = fn -> 1 end\n#{name}",
      # atoms as values, as keys and in patterns
      "[:#{name}, :\"#{name} b\", {:#{name}, %{#{name}: :#{name}}}]",
      "case :#{name} do\n  :#{name} -> 1\nend",
      "case :#{name} do\n  :other_#{name} -> 1\nend",
      ":#{name} = :ok",
      "%{#{name}: v_#{name}} = %{#{name}: 1}\nv_#{name}",
      "%{#{name}: 1} = %{}",
      "[#{name}: v_#{name}] = [#{name}: 1]\nv_#{name}",
      "%{#{name}: 1}.#{name}",
      "m = %{}\nm.#{name}",
      "m = %{near_#{name}: 1}\nm.near_#{name}x",
      "m = %{#{name}: 1}\n%{m | #{name}: 2}",
      "m = %{}\n%{m | #{name}: 2}",
      "k = :#{name}\n%{^k => v} = %{#{name}: 1}\nv",
      "k = :#{name}\n%{^k => v} = %{k_#{name}: 1}",
      "{:#{name}, 1} == {:#{name}, 1.0}",
      ":#{name} < :#{name}",
      ":#{name} + 1",
      ":#{name}.(1)",
      "\"\#{:#{name}}\" <> :#{name}",
      "[:#{name} | :tail_#{name}]",
      "[:#{name}] ++ :#{name}",
      "%{[:#{name}] => 1}",
      "fn -> :#{name} end",
      "def f_#{name}(:#{name}, %{#{name}: x}), do: x\nf_#{name}(:#{name}, %{#{name}: 1})",
      "def f_#{name}(:#{name}), do: 1\nf_#{name}(:not_#{name})"
    ]
  end

  # A dialect with a vocabulary of its own compiles the same scripts.
  @dialects [%Dialect{}, %Dialect{vocabulary: [:ringing, :busy]}]

  defp exercise(tag) do
    for round <- 1..20,
        dialect <- @dialects,
        source <- scripts("#{tag}_#{round}_#{System.unique_integer([:positive])}") do
      shown(source, Ampule.compile(source, dialect, file: "atoms.amp"))
    end
  end

  # Everything that makes text out of a script: a diagnostic, and the report of
  # a run however it ends.
  defp shown(_source, {:error, [diagnostic]}), do: Diagnostic.format(diagnostic)

  defp shown(source, {:ok, program}) do
    case Ampule.run(program, steps: 200) do
      {:done, value, run} -> Render.text(value) <> Report.format(Ampule.where(run))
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

    # Some of these scripts end well, with their names in what they give.
    assert Enum.count(results, &String.contains?(&1, ":fresh_")) > 100
  end

  # What a host hands over with names of its own choosing, or with names that came
  # from somewhere else: a script atom is data, and stays data.
  defp terms(name) do
    symbol = %Symbol{name: name}

    [
      symbol,
      [symbol, %Symbol{name: name <> " b"}],
      {symbol, name, 1},
      %{symbol => symbol},
      %{symbol => 1, name => 2, :ok => %{%Symbol{name: "in_" <> name} => []}},
      %{symbol => 1, :ok => 2, %Symbol{name: "ok"} => 3},
      %Symbol{name: String.duplicate(name, 40)},
      [symbol | symbol],
      {symbol, self()}
    ]
  end

  defp through_the_door(tag) do
    names = Dialect.names(%Dialect{vocabulary: [:ringing]})

    for round <- 1..40,
        term <- terms("#{tag}_#{round}_#{System.unique_integer([:positive])}") do
      case Door.admit(term, names, Limits.new()) do
        {:ok, value, parts} -> {:ok, ^parts} = Door.out(value, 100_000)
        {:error, reason} -> reason
      end
    end
  end

  test "no name that goes through the door becomes an atom" do
    through_the_door("warm")
    before = :erlang.system_info(:atom_count)

    results = through_the_door("fresh")

    assert :erlang.system_info(:atom_count) == before

    ends =
      Enum.frequencies_by(results, fn
        {:ok, _parts} -> :let_in
        reason -> reason
      end)

    assert ends == %{
             let_in: 200,
             improper_list: 40,
             invalid_symbol: 40,
             process_identifier: 40,
             same_name_twice: 40
           }
  end
end
