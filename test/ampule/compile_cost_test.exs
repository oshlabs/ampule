defmodule Ampule.CompileCostTest do
  use ExUnit.Case, async: true

  # A script is refused over 262,144 bytes, and what fits below that must compile in
  # time that grows with its length. These scripts are the shapes with which the
  # compiler could be made to work in the square of it. The limit of time is some ten
  # times what they take. With the scopes kept in lists, 14,000 variables took 1.5
  # seconds, and a name that is not bound among 25,000 took 2.7 seconds.

  @limit_ms 1_000

  @dialect %Ampule.Dialect{features: Ampule.Dialect.features()}

  defp fastest_ms(source) do
    1..3
    |> Enum.map(fn _ ->
      {micros, result} = :timer.tc(fn -> Ampule.compile(source, @dialect) end)
      {div(micros, 1_000), elem(result, 0)}
    end)
    |> Enum.min()
  end

  test "16,000 variables, each of them read" do
    names = Enum.map(1..16_000, &"v#{&1}")
    source = Enum.map_join(names, "\n", &"#{&1}=1") <> "\n" <> Enum.join(names, "+")

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "a name that is not bound, among 25,000 that are" do
    source = Enum.map_join(1..25_000, "\n", &"v#{&1}=1") <> "\nvv"

    assert byte_size(source) < 262_144
    assert {ms, :error} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "one name bound 30,000 times" do
    source = String.duplicate("x = 1\n", 30_000) <> "x"

    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "8,000 functions, and a call of each" do
    source =
      Enum.map_join(1..8_000, "\n", &"def f#{&1}(a), do: a") <>
        "\n" <> Enum.map_join(1..8_000, "+", &"f#{&1}(1)")

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "5,000 function values inside each other, the innermost reading a variable" do
    source =
      "x = 1\n" <> String.duplicate("fn -> ", 5_000) <> "x" <> String.duplicate(" end", 5_000)

    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "a function with 10,000 parameters, and its call" do
    names = Enum.map_join(1..10_000, ",", &"a#{&1}")
    source = "def f(#{names}), do: a1\nf(#{Enum.map_join(1..10_000, ",", fn _ -> "1" end)})"

    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  test "a case with 10,000 clauses, each binding a name" do
    clauses = Enum.map_join(1..10_000, "\n", &"  #{&1} -> n#{&1} = #{&1}")
    source = "case 1 do\n#{clauses}\nend"

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms
  end

  # The constructs that came with guards, clauses, with, & and <<>>. Each of them
  # took under 80 ms when it was measured.
  for {name, source} <- [
        {"a guard with 20,000 ands",
         "def f(x) when x>0" <> String.duplicate(" and x>0", 20_000) <> ", do: x\nf(1)"},
        {"a guard with 10,000 alternatives",
         "def f(x) when x>0" <> String.duplicate(" when x>0", 10_000) <> ", do: x\nf(1)"},
        {"a guard with a list of 40,000 numbers",
         "def f(x) when x in [" <> Enum.map_join(1..40_000, ",", &"#{&1}") <> "], do: x\nf(1)"},
        {"a function with 10,000 clauses",
         Enum.map_join(1..10_000, "\n", &"def f(#{&1}), do: #{&1}") <> "\nf(1)"},
        {"a function with 10,000 clauses and a statement after each",
         Enum.map_join(1..10_000, "\n", &"def f(#{&1}), do: 1\nx = 1") <> "\nf(1)"},
        {"a function value with 10,000 clauses",
         "f = fn\n" <> Enum.map_join(1..10_000, "\n", &"  #{&1} -> #{&1}") <> "\nend\nf.(1)"},
        {"a with of 10,000 steps",
         "with " <> Enum.map_join(1..10_000, ",\n", &"v#{&1} <- #{&1}") <> " do\n  v1\nend"},
        {"a with whose else has 10,000 clauses",
         "with 1 <- 2 do\n  1\nelse\n" <>
           Enum.map_join(1..10_000, "\n", &"  #{&1} -> #{&1}") <> "\nend"},
        {"a cond of 10,000 clauses",
         "x = 1\ncond do\n" <> Enum.map_join(1..10_000, "\n", &"  x == #{&1} -> #{&1}") <> "\nend"},
        {"3,000 unless inside each other",
         String.duplicate("unless false do\n", 3_000) <> "1\n" <> String.duplicate("end\n", 3_000)},
        {"<<>> with 50,000 segments",
         "<<" <> Enum.map_join(1..50_000, ",", fn _ -> "1" end) <> ">>"},
        {"a pattern of <<>> with 50,000 segments",
         "<<" <> Enum.map_join(1..50_000, ",", fn _ -> "_" end) <> ">> = 1"},
        {"10,000 patterns of <<>> with a pinned size",
         "n = 1\n" <> Enum.map_join(1..10_000, "\n", fn _ -> "<<_::size(^n)>> = 1" end)},
        {"& with 30,000 places for one argument",
         "f = &(" <> Enum.map_join(1..30_000, "+", fn _ -> "&1" end) <> ")\nf.(1)"},
        {"10,000 times &", Enum.map_join(1..10_000, "\n", &"f#{&1} = &(&1 + #{&1})")},
        {"10,000 ranges", Enum.map_join(1..10_000, "\n", &"r#{&1} = 1..#{&1}//2")},
        {"an access 20,000 deep", "x = nil\nx" <> String.duplicate("[1]", 20_000)}
      ] do
    test name do
      source = unquote(source)

      assert byte_size(source) < 262_144
      assert {ms, :ok} = fastest_ms(source)
      assert ms < @limit_ms
    end
  end

  # Each &g/255 is a function value with 255 parameters. Were each of them a
  # function of its own, this script would be 7,400,000 nodes, which took 8 seconds
  # and 1.6 GB.
  test "28,000 times & of a function with 255 parameters" do
    parameters = Enum.map_join(1..255, ",", &"a#{&1}")
    source = "def g(#{parameters}), do: a1\n" <> String.duplicate("h=&g/255\n", 28_000)

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source)
    assert ms < @limit_ms

    {:ok, program} = Ampule.compile(source, @dialect)
    {nodes, _functions, _library, _names} = program.code
    assert tuple_size(nodes) < 60_000
  end
end
