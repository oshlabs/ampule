defmodule Ampule.CompileCostTest do
  use ExUnit.Case, async: true

  # A script is refused over 262,144 bytes, and what fits below that must compile in
  # time that grows with its length. These scripts are the shapes with which the
  # compiler could be made to work in the square of it. The limit of time is some ten
  # times what they take. With the scopes kept in lists, 14,000 variables took 1.5
  # seconds, and a name that is not bound among 25,000 took 2.7 seconds.

  @limit_ms 1_000

  defp fastest_ms(source) do
    1..3
    |> Enum.map(fn _ ->
      {micros, result} = :timer.tc(fn -> Ampule.compile(source, %Ampule.Dialect{}) end)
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
end
