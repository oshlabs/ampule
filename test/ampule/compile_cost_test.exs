defmodule Ampule.CompileCostTest do
  use ExUnit.Case, async: true

  import Bitwise, only: [bxor: 2]

  alias Ampule.Test.Blocks
  alias Ampule.Test.Colliding

  # A script is refused over 262,144 bytes, and what fits below that must compile in
  # time that grows with its length. These scripts are the shapes with which the
  # compiler could be made to work in the square of it. The limit of time is some ten
  # times what they take. With the scopes kept in lists, 14,000 variables took 1.5
  # seconds, and a name that is not bound among 25,000 took 2.7 seconds.

  @limit_ms 1_000

  @dialect %Ampule.Dialect{features: Ampule.Dialect.features()}

  defp fastest_ms(source, dialect \\ @dialect, opts \\ []) do
    1..3
    |> Enum.map(fn _ ->
      {micros, result} = :timer.tc(fn -> Ampule.compile(source, dialect, opts) end)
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

  # Names can be found that all hash the same in a map of the BEAM, which keeps
  # them in one row and goes through the row for each of them. With the names
  # of a scope as the keys of a map, 15,000 such parameters took 2.7 seconds to
  # compile, and 24 ms with other names.
  describe "8,000 names of variables that hash the same compile as fast as others" do
    defp other_names(names) do
      for name <- names do
        last = if binary_part(name, 15, 1) == "q", do: "r", else: "q"
        binary_part(name, 0, 15) <> last
      end
    end

    defp same_hash_and_others(shape) do
      names = Colliding.names(8_000)
      others = other_names(names)

      assert Colliding.in_one_row?(names)
      refute Colliding.in_one_row?(others)
      assert byte_size(shape.(names)) < 262_144

      assert {ms, :ok} = fastest_ms(shape.(names))
      assert {other_ms, :ok} = fastest_ms(shape.(others))
      assert ms <= 3 * other_ms + 50
    end

    test "as the parameters of a function" do
      same_hash_and_others(fn names -> "def f(#{Enum.join(names, ",")}), do: 1\n1" end)
    end

    test "bound one after the other, and then read" do
      same_hash_and_others(fn names ->
        Enum.map_join(names, "\n", &"#{&1}=1") <> "\n" <> Enum.join(Enum.take(names, 4_000), "+")
      end)
    end

    test "as the parameters of a function value" do
      same_hash_and_others(fn names -> "fn " <> Enum.join(names, ",") <> " -> 1 end" end)
    end

    test "in one pattern, each of them twice" do
      same_hash_and_others(fn names ->
        half = Enum.take(names, 4_000)
        "[#{Enum.join(half, ",")},#{Enum.join(half, ",")}] = [1]"
      end)
    end

    test "as the sizes of segments" do
      same_hash_and_others(fn names ->
        some = Enum.take(names, 3_000)

        "[#{Enum.join(some, ",")}, <<" <>
          Enum.map_join(some, ",", &"_::size(#{&1})") <> ">>] = [1]"
      end)
    end
  end

  # A function is known by its name and the number of its arguments, and names
  # can be found for which those pairs all hash the same. With the pairs as the
  # keys of the maps of the compiler, 9,709 such functions took 1.5 seconds to
  # compile, and 0.1 seconds with other names.
  describe "names of functions that hash the same compile as fast as others" do
    defp same_pairs_and_others(count, shape) do
      names = Colliding.function_names(count)
      others = other_names(names)

      assert Colliding.in_one_row?(for name <- names, do: {name, 0})
      refute Colliding.in_one_row?(for name <- others, do: {name, 0})
      assert length(Enum.uniq(others)) == count

      assert {ms, :ok} = shape.(names)
      assert {other_ms, :ok} = shape.(others)
      assert ms <= 2 * other_ms + 50
    end

    defp defined(names), do: Enum.map_join(names, "\n", &"def #{&1},do: 1")

    test "8,000 functions" do
      same_pairs_and_others(8_000, fn names ->
        assert byte_size(defined(names)) < 262_144
        fastest_ms(defined(names))
      end)
    end

    test "5,000 functions, and a call of each" do
      same_pairs_and_others(5_000, fn names ->
        source = defined(names) <> "\n" <> Enum.map_join(names, "\n", &"#{&1}()")

        assert byte_size(source) < 262_144
        fastest_ms(source)
      end)
    end

    # The functions that & makes are in a map of their own. A host can let a
    # script be longer than 262,144 bytes, and this one has 376,000: with the
    # pairs as the keys of that map alone, it took 0.55 seconds to compile, and
    # 0.14 seconds with other names.
    test "8,000 functions, each of them taken with &" do
      same_pairs_and_others(8_000, fn names ->
        source = defined(names) <> "\n" <> Enum.map_join(names, "\n", &"&#{&1}/0")
        fastest_ms(source, @dialect, limits: [source_bytes: 1_000_000])
      end)
    end

    test "5,000 functions of a module, and a call of each from the script" do
      same_pairs_and_others(5_000, fn names ->
        module = "defmodule M do\n" <> defined(names) <> "\nend"
        source = Enum.map_join(names, "\n", &"M.#{&1}()")

        assert byte_size(module) + byte_size(source) < 262_144
        fastest_ms(source, @dialect, loader: fn "M" -> {:ok, module} end)
      end)
    end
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

  # What the review before version 0.1.0 found. A guard that reads the context
  # 17,000 times took 7.8 seconds, 8,000 blocks took one second, and the words
  # after :: were joined once for each of them.
  test "a guard that reads the context 17,000 times" do
    guard = Enum.map_join(1..17_000, " and ", fn _ -> "@level > 1" end)
    source = "def f(x) when #{guard}, do: x\nf(1)"

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source, Ampule.Test.Toolbox)
    assert ms < @limit_ms
  end

  test "8,000 blocks" do
    source = Enum.map_join(1..8_000, "\n", &"route \"k#{&1}\" do\n 1\nend")

    assert byte_size(source) < 262_144
    assert {ms, :ok} = fastest_ms(source, Blocks.dialect())
    assert ms < @limit_ms
  end

  # A script writes the key of a block, with any bytes in it, and a block is
  # known by its name and its key. Keys can be made for which those pairs all
  # hash the same. A host can let a script be longer than 262,144 bytes, and
  # 8,000 blocks with such keys are 660,000: with the pairs as the keys of a
  # map they took a second to compile, and 0.1 seconds with other keys.
  test "8,000 blocks with keys that hash the same compile as fast as others" do
    keys = Colliding.seconds(8_000, "route")
    others = for <<start::binary-size(15), last>> <- keys, do: <<start::binary, bxor(last, 1)>>

    assert Colliding.in_one_row?(for key <- keys, do: {"route", key})
    refute Colliding.in_one_row?(for key <- others, do: {"route", key})

    written = fn keys ->
      Enum.map_join(keys, "\n", fn key ->
        "route \"" <>
          for(<<byte <- key>>, into: "", do: "\\x" <> Base.encode16(<<byte>>)) <> "\" do\n 1\nend"
      end)
    end

    limits = [source_bytes: 1_000_000]

    assert {ms, :ok} = fastest_ms(written.(keys), Blocks.dialect(), limits: limits)
    assert {other_ms, :ok} = fastest_ms(written.(others), Blocks.dialect(), limits: limits)
    assert ms <= 3 * other_ms + 50
  end

  test "a segment of <<>> with 30,000 words after ::" do
    source = "<<x::" <> Enum.map_join(1..30_000, "-", fn _ -> "integer" end) <> ">> = <<1>>"

    assert byte_size(source) < 262_144
    assert {ms, :error} = fastest_ms(source)
    assert ms < @limit_ms
  end

  # A function value holds the list of the variables that it keeps, and one
  # around it keeps the same. 1,000 variables read inside 1,000 function values
  # made a program of 65 MB out of 26 KB of text.
  test "function values inside each other that keep many variables" do
    script = fn count ->
      variables = Enum.map_join(1..count, "\n", &"v#{&1} = 1")
      reads = Enum.map_join(1..count, " + ", &"v#{&1}")

      variables <>
        "\n" <> String.duplicate("fn -> ", count) <> reads <> String.duplicate(" end", count)
    end

    assert {ms, :ok} = fastest_ms(script.(400))
    assert ms < @limit_ms
    {:ok, program} = Ampule.compile(script.(400), @dialect)
    assert byte_size(Ampule.Program.dump(program)) < 1_000_000

    for count <- [600, 1_000, 3_000] do
      assert {ms, :error} = fastest_ms(script.(count))
      assert ms < @limit_ms

      assert {:error, [diagnostic]} = Ampule.compile(script.(count), @dialect)

      assert diagnostic.message ==
               "the function values of this script keep more than 262144 variables " <>
                 "of the code around them, all together"

      assert diagnostic.line == count + 1
    end

    # The limit follows the size that a script can have.
    small = %{@dialect | limits: Ampule.Limits.new(source_bytes: 20_000)}
    assert {:ok, _program} = Ampule.compile(script.(100), small)
    assert {:error, [%{line: 201}]} = Ampule.compile(script.(200), small)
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
    {nodes, _functions, _library, _names, _tables} = program.code
    assert tuple_size(nodes) < 60_000
  end
end
