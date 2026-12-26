defmodule Ampule.ProgramTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  describe "the hash" do
    test "is the same for the same script, every time" do
      source = "def f(a), do: a * 2\nx = f(1)\n" <> ~S("#{x}")

      assert compile!(source).hash == compile!(source).hash
      assert byte_size(compile!(source).hash) == 32
    end

    test "does not change with the layout, the comments or the name of the file" do
      one = compile!("def f(a), do: a * 2\nf(1) + 1")

      for source <- [
            "def f(a), do: a * 2\n\n\nf(1) + 1",
            "def f(a) do\n  a * 2\nend\n\nf(1) + 1 # three",
            "# a comment\ndef f(a), do: (a * 2)\n(f(1)) + 1",
            "def f(a), do: a * 2; f(1) + 1"
          ] do
        assert compile!(source).hash == one.hash
        assert compile!(source, file: "other.amp").hash == one.hash
      end
    end

    test "does not change with the names of variables and functions" do
      one = compile!("def f(a), do: a * 2\nx = f(1)\nx + 1")
      other = compile!("def double(number), do: number * 2\nresult = double(1)\nresult + 1")

      assert one.hash == other.hash
    end

    test "changes with what the script does" do
      sources = [
        "1 + 2",
        "1 + 3",
        "1 - 2",
        "2 + 1",
        "1.0 + 2",
        ~S|"1" <> "2"|,
        "x = 1\nx + 2",
        "def f(), do: 1\nf() + 2",
        "if true, do: 1 + 2",
        "(fn -> 1 + 2 end).()"
      ]

      hashes = Enum.map(sources, &compile!(&1).hash)
      assert length(Enum.uniq(hashes)) == length(sources)
    end

    test "does not depend on the limits or on the features that are not used" do
      one = compile!("1 + 2")

      assert compile!("1 + 2", limits: [run_steps: 5]).hash == one.hash
      assert compile!("1 + 2", dialect: %Ampule.Dialect{features: []}).hash == one.hash
    end
  end

  describe "a program" do
    test "runs the same after it went through term_to_binary" do
      program = compile!("def f(n), do: (if n == 0, do: \"done\", else: f(n - 1))\nf(10)")
      copy = program |> :erlang.term_to_binary() |> :erlang.binary_to_term()

      assert copy == program
      assert summary(Ampule.run(copy)) == summary(Ampule.run(program))
    end

    test "holds no function, process or reference of the host" do
      program = compile!("f = fn x -> x end\nf.(1)")
      assert only_data?(program)
    end
  end

  defp only_data?(term)
       when is_function(term) or is_pid(term) or is_reference(term) or is_port(term),
       do: false

  defp only_data?(term) when is_list(term), do: Enum.all?(term, &only_data?/1)
  defp only_data?(term) when is_tuple(term), do: term |> Tuple.to_list() |> only_data?()

  defp only_data?(term) when is_map(term),
    do: term |> Map.to_list() |> only_data?()

  defp only_data?(_term), do: true
end
