defmodule Ampule.OperatorsTest do
  @moduledoc false
  # === and !==, in, --, value[key], and the functions of the language.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Symbol

  @build "def build(n, acc), do: (if n == 0, do: acc, else: build(n - 1, [n | acc]))\n"
  @nest "def nest(d, n), do: (if n <= 0, do: d, else: nest({d, d}, n - 1))\n"

  # The steps a script takes until it has its result, as in the tests of steps.
  defp steps(source) do
    {:done, value, run} = source |> compile!() |> Ampule.run(limits: [run_steps: 10_000_000])
    {:ok, parts} = Ampule.Door.out(value, run.limits.value_parts)
    run.steps - parts
  end

  describe "<>" do
    # Joined as <<a::binary, b::binary>>, each text was one that can grow: 256
    # bytes at the least, outside of the heap, and gone through at every
    # garbage collection. A run that held 80,000 such keys took 196 ns for a
    # step of an empty loop, and 25 ns without them.
    test "makes a text of the size of the two, in the heap when it is short" do
      program =
        compile!("""
        def keys(0, acc), do: acc
        def keys(n, acc), do: keys(n - 1, ["a-long-key-of-a-map-" <> Integer.to_string(n) | acc])
        keys(5000, [])
        """)

      task =
        Task.async(fn ->
          {:done, list, _run} = Ampule.run(program)
          :erlang.garbage_collect()
          {:binary, outside} = Process.info(self(), :binary)
          {length(list), hd(list), length(outside)}
        end)

      assert {5_000, "a-long-key-of-a-map-1", outside} = Task.await(task)
      assert outside < 100
    end

    test "joins two texts, and nothing else" do
      assert value!(~S|"ab" <> "cd"|) == "abcd"
      assert value!(~S|"" <> ""|) == ""
      assert value!(~S|x = "é"| <> "\n" <> ~S|x <> x <> "!"|) == "éé!"
      assert error!(~S|"a" <> 1|).reason == :not_text
      assert error!(~S|:a <> "b"|).reason == :not_text
    end
  end

  describe "=== and !==" do
    test "tell a whole number from the float of the same size" do
      assert value!("1 === 1") == true
      assert value!("1 === 1.0") == false
      assert value!("1.0 === 1.0") == true
      assert value!("1 !== 1.0") == true
      assert value!("1 !== 1") == false
      assert value!("1 == 1.0") == true
    end

    test "look into values with parts" do
      assert value!("{1, [2.0]} === {1, [2.0]}") == true
      assert value!("{1, [2.0]} === {1, [2]}") == false
      assert value!("{1, [2.0]} == {1, [2]}") == true
      assert value!("%{a: 1} === %{a: 1.0}") == false
      assert value!(~S|"a" === "a"|) == true
      assert value!(":a === :a") == true
      assert value!("1..2 === 1..2") == true
      assert value!("f = fn -> 1 end\nf === f") == true
      assert value!("(fn -> 1 end) === (fn -> 1 end)") == false
    end

    test "cost what == costs, and have its limit" do
      text = String.duplicate("a", 6_400)

      assert steps(~s|x = "#{text}"\nx === x|) - steps(~s|x = "#{text}"\nx === "b"|) == 800

      assert error!(@nest <> "a = nest({1, 2}, 40)\nb = nest({1, 2}, 40)\na === b").reason ==
               :comparison_too_large

      assert error!(@nest <> "a = nest({1, 2}, 40)\nb = nest({1, 2}, 40)\na !== b").reason ==
               :comparison_too_large
    end
  end

  describe "in" do
    test "looks for a value in a list, with ===" do
      assert value!("1 in [1, 2]") == true
      assert value!("3 in [1, 2]") == false
      assert value!("1.0 in [1, 2]") == false
      assert value!("1 in []") == false
      assert value!(":a in [:a, :b]") == true
      assert value!("{1, 2} in [{1, 2}]") == true
      assert value!("[1] in [[1], [2]]") == true
      assert value!(~S|"a" in ["a"]|) == true
      assert value!("nil in [nil]") == true
      assert value!("x = [1, 2]\n1 in x") == true
    end

    test "looks whether a whole number is one of a range" do
      assert value!("1 in 1..3") == true
      assert value!("0 in 1..3") == false
      assert value!("3 in 1..3") == true
      assert value!("4 in 1..3") == false
      assert value!("x = 1..3\n2 in x") == true
    end

    test "minds the step of a range" do
      assert value!("4 in 1..10//3") == true
      assert value!("2 in 1..10//3") == false
      assert value!("10 in 1..10//3") == true
      assert value!("11 in 1..10//3") == false
      assert value!("5 in 10..1//-1") == true
      assert value!("6 in 10..1//-2") == true
      assert value!("5 in 10..1//-2") == false
      # A range that goes nowhere has nothing in it.
      assert value!("5 in 1..10//-1") == false
      assert value!("1 in 1..0//1") == false
    end

    test "finds only whole numbers in a range" do
      assert value!("1.0 in 1..3") == false
      assert value!(~S|"a" in 1..3|) == false
      assert value!(":a in 1..3") == false
    end

    test "has not in" do
      assert value!("3 not in [1, 2]") == true
      assert value!("1 not in [1, 2]") == false
      assert value!("not (1 in [1, 2])") == false
      assert value!("5 not in 1..3") == true
    end

    test "needs a list or a range on its right" do
      for {value, shown} <- [
            {"{1, 2}", "{1, 2}"},
            {"%{1 => 2}", "%{1 => 2}"},
            {~S("abc"), ~S("abc")},
            {"nil", "nil"},
            {"3", "3"}
          ] do
        error = error!("x = #{value}\n1 in x")
        assert error.reason == :bad_argument
        assert error.message == "in needs a list or a range on its right, but this is #{shown}"
      end
    end

    test "costs a step for every element it looks at, and nothing more for a range" do
      prepared = @build <> "l = build(800, [])\n"

      assert steps(prepared <> "800 in l") - steps(prepared <> "1 in l") == 799
      assert steps(prepared <> "0 in l") - steps(prepared <> "1 in l") == 799
      assert steps("5 in 1..1_000_000") == steps("5 in 1..2")
    end

    test "is one comparison, with the limit of one" do
      source = @nest <> "a = nest({1, 2}, 40)\na in [1, 2, a]"
      assert error!(source).reason == :comparison_too_large

      many = @build <> "l = build(3_000, [])\n0 in l"
      assert value!(many, limits: [run_steps: 100_000]) == false

      assert error!(many, limits: [run_steps: 100_000, compare_parts: 1_000]).reason ==
               :comparison_too_large
    end
  end

  describe "--" do
    test "takes the elements of the second list out of the first" do
      assert value!("[1, 2, 3] -- [2]") == [1, 3]
      assert value!("[1, 2, 3] -- []") == [1, 2, 3]
      assert value!("[] -- [1]") == []
      assert value!("[1, 2, 3] -- [3, 2, 1]") == []
      assert value!("[1, 2, 3] -- [4]") == [1, 2, 3]
      assert value!(~S|[:a, "b", {1}] -- [{1}, :a]|) == ["b"]
    end

    test "takes each element out once, the first one it finds" do
      assert value!("[1, 2, 1] -- [1]") == [2, 1]
      assert value!("[1, 2, 1] -- [1, 1]") == [2]
      assert value!("[1, 2, 1] -- [1, 1, 1]") == [2]
    end

    test "compares with ===" do
      assert value!("[1, 2.0] -- [2]") == [1, 2.0]
      assert value!("[1, 2.0] -- [2.0]") == [1]
    end

    test "is worked on from the right, like ++" do
      assert value!("[1, 2, 3] -- [1] -- [2]") == [2, 3]
      assert value!("[1, 2, 3] -- [1] ++ [2]") == [3]
      assert value!("[1, 2] ++ [3] -- [3]") == [1, 2]
    end

    test "needs two lists" do
      error = error!("[1, 2] -- 1")
      assert error.reason == :not_lists
      assert error.message == "++ and -- work on two lists, but this is [1, 2] and 1"

      assert error!("1 -- [1]").reason == :not_lists
      assert error!(~S|"ab" -- "a"|).reason == :not_lists
    end

    test "costs a step for every element it looks at, and is one comparison" do
      prepared = @build <> "l = build(800, [])\n"

      assert steps(prepared <> "length(l -- [800])") - steps(prepared <> "length(l -- [1])") ==
               799

      many = @build <> "l = build(2_000, [])\nlength(l -- build(2_000, []))"
      assert value!(many, limits: [run_steps: 100_000]) == 0

      # Taken out from the far end, every element is looked for in all that is left.
      reversed =
        @build <>
          "def turn(l, acc), do: (if l == [], do: acc, else: turn(tl(l), [hd(l) | acc]))\n" <>
          "l = build(2_000, [])\nlength(l -- turn(l, []))"

      assert error!(reversed, limits: [run_steps: 10_000_000, compare_parts: 100_000]).reason ==
               :comparison_too_large
    end

    # The attack of 27 December 2026 found that the list on the right was gone
    # through to its end when nothing was left on the left. Nothing is compared
    # there, so it cost no step: a million steps took 15 seconds, and an hour
    # with a longer list. This measures work and not time: see
    # Ampule.Test.Script.work/1.
    test "does not go through the list on the right when nothing is left on the left" do
      spin = fn minus ->
        compile!(
          @build <>
            "def spin(_l, 0), do: 0\n" <>
            "def spin(l, n), do: spin(l, n - 1 + length(#{minus}))\n" <>
            "spin(build(20_000, []), 200)"
        )
      end

      {plain, {:done, 0, plain_run}} = work(fn -> Ampule.run(spin.("[] -- []")) end)

      for minus <- ["[] -- l", "[20_000] -- [20_000 | l]", "([] -- l) -- l"] do
        {work, {:done, 0, run}} = work(fn -> Ampule.run(spin.(minus)) end)
        # 200 walks through 20,000 elements are some 8 million reductions.
        assert work < plain + 500_000, "#{minus} took #{work} reductions, and [] -- [] #{plain}"
        assert run.steps < plain_run.steps + 1_000
      end
    end
  end

  describe "value[key]" do
    test "gives the value of a key of a map, or nil" do
      assert value!("%{a: 1}[:a]") == 1
      assert value!("%{a: 1}[:b]") == nil
      assert value!(~S|%{"a" => 1}["a"]|) == 1
      assert value!("%{1 => :one}[1]") == %Symbol{name: "one"}
      assert value!("%{1 => :one}[1.0]") == nil
      assert value!("x = %{a: 1}\nk = :a\nx[k]") == 1
    end

    test "gives the value of a name in a list of options, or nil" do
      assert value!("[a: 1, b: 2][:b]") == 2
      assert value!("[a: 1, a: 2][:a]") == 1
      assert value!("[a: 1][:c]") == nil
      assert value!("[][:a]") == nil
      assert value!("[{:a, 1}, {:b, 2}][:b]") == 2
      assert value!("x = [a: 1]\nx[:a] + 1") == 2
    end

    test "gives nil for nil, so that it can be written in a row" do
      assert value!("nil[:a]") == nil
      assert value!("%{a: %{b: 2}}[:a][:b]") == 2
      assert value!("%{a: %{b: 2}}[:x][:b]") == nil
      assert value!("m = %{a: [b: 1]}\nm[:a][:b]") == 1
    end

    test "gives nil for a key that no map can have" do
      assert value!("%{a: 1}[[1]]") == nil
      assert value!("%{a: 1}[fn -> 1 end]") == nil
    end

    test "needs a map or a list of options, and an atom for a list" do
      for {value, shown} <- [{"5", "5"}, {~S("abc"), ~S("abc")}, {"{1, 2}", "{1, 2}"}] do
        error = error!("x = #{value}\nx[0]")
        assert error.reason == :bad_argument

        assert error.message ==
                 "[] needs a map or a list of options before it, but this is #{shown}"
      end

      assert error!("(1..3)[0]").reason == :bad_argument

      error = error!("[a: 1][0]")
      assert error.reason == :bad_argument
      assert error.message == "[] needs an atom as the key into a list, but this is 0"
    end

    test "costs a step for every four options it looks at" do
      prepared = @build <> "l = build(400, [])\n"
      assert steps(prepared <> "l[:a]") - steps(prepared <> "[][:a]") == 100
    end
  end

  describe "the functions of the language" do
    test "abs" do
      assert value!("abs(-3)") === 3
      assert value!("abs(3)") === 3
      assert value!("abs(-3.5)") === 3.5
      assert value!("abs(0)") === 0

      error = error!(~S|abs("a")|)
      assert error.reason == :bad_argument
      assert error.message == ~S|abs needs a number, but this is "a"|
    end

    test "length" do
      assert value!("length([])") == 0
      assert value!("length([1, 2, 3])") == 3

      for value <- [~S("abc"), "{1, 2}", "%{}", "5"] do
        error = error!("length(#{value})")
        assert error.reason == :bad_argument
        assert error.message == "length needs a list, but this is #{value}"
      end
    end

    test "length costs a step for every eight elements" do
      prepared = @build <> "l = build(800, [])\n"
      assert steps(prepared <> "length(l)") - steps(prepared <> "length([])") == 100
    end

    test "hd and tl" do
      assert value!("hd([1, 2])") == 1
      assert value!("tl([1, 2])") == [2]
      assert value!("tl([1])") == []

      assert error!("hd([])").message == "hd needs a list that is not empty, but this is []"
      assert error!("tl([])").message == "tl needs a list that is not empty, but this is []"
      assert error!(~S|hd("a")|).reason == :bad_argument
      assert error!("tl(5)").reason == :bad_argument
    end

    test "elem and tuple_size" do
      assert value!("elem({1, 2}, 0)") == 1
      assert value!("elem({1, 2}, 1)") == 2
      assert value!("tuple_size({})") == 0
      assert value!("tuple_size({1, 2, 3})") == 3

      for index <- ["2", "-1", "1.0", ":a"] do
        error = error!("elem({1, 2}, #{index})")
        assert error.reason == :bad_argument

        assert error.message ==
                 "elem needs a place that the tuple has, counted from 0, but this is #{index}"
      end

      assert error!("elem([1], 0)").message == "elem needs a tuple, but this is [1]"
      assert error!("tuple_size([1])").message == "tuple_size needs a tuple, but this is [1]"
    end

    test "map_size and is_map_key" do
      assert value!("map_size(%{})") == 0
      assert value!("map_size(%{a: 1, b: 2})") == 2
      assert value!("is_map_key(%{a: 1}, :a)") == true
      assert value!("is_map_key(%{a: 1}, :b)") == false
      assert value!("is_map_key(%{1 => 1}, 1.0)") == false
      assert value!("is_map_key(%{a: 1}, [1])") == false

      assert error!("map_size([])").message == "map_size needs a map, but this is []"
      assert error!("map_size(1..2)").message == "map_size needs a map, but this is 1..2"

      assert error!("is_map_key([a: 1], :a)").message ==
               "is_map_key needs a map, but this is [a: 1]"
    end

    test "byte_size" do
      assert value!(~S|byte_size("")|) == 0
      assert value!(~S|byte_size("abc")|) == 3
      assert value!(~S|byte_size("héllo")|) == 6
      assert error!("byte_size(:abc)").message == "byte_size needs a text, but this is :abc"
    end

    test "the tests of what a value is" do
      for {call, expected} <- [
            {"is_integer(1)", true},
            {"is_integer(1.0)", false},
            {"is_float(1.0)", true},
            {"is_float(1)", false},
            {"is_number(1)", true},
            {"is_number(1.0)", true},
            {~S|is_number("1")|, false},
            {~S|is_binary("a")|, true},
            {"is_binary(:a)", false},
            {"is_atom(:ok)", true},
            {"is_atom(:made_up)", true},
            {"is_atom(nil)", true},
            {"is_atom(true)", true},
            {~S|is_atom("a")|, false},
            {"is_boolean(true)", true},
            {"is_boolean(false)", true},
            {"is_boolean(nil)", false},
            {"is_nil(nil)", true},
            {"is_nil(false)", false},
            {"is_list([])", true},
            {"is_list([1])", true},
            {"is_list({})", false},
            {"is_tuple({})", true},
            {"is_tuple([])", false},
            {"is_map(%{})", true},
            {"is_map([a: 1])", false},
            # A range and an atom of the script are held as structs, and are no maps.
            {"is_map(1..2)", false},
            {"is_map(:made_up)", false},
            {"is_tuple(:made_up)", false},
            {"is_function(fn -> 1 end)", true},
            {"is_function(&abs/1)", true},
            {"is_function(1)", false},
            {"is_function(fn -> 1 end, 0)", true},
            {"is_function(fn -> 1 end, 1)", false},
            {"is_function(fn a, b -> a end, 2)", true},
            {"is_function(1, 1)", false},
            {"is_function(fn -> 1 end, :a)", false}
          ] do
        assert value!(call) == expected, call
      end
    end

    test "can stand after |>" do
      assert value!("-1 |> abs()") == 1
      assert value!("[-1] |> hd() |> abs()") == 1
      assert value!("{1, 2} |> elem(1)") == 2
    end

    test "are not there with another number of arguments" do
      for {call, message, hint} <- [
            {"hd()", "undefined function hd/0", "did you mean hd/1?"},
            {"hd(1, 2)", "undefined function hd/2", "did you mean hd/1?"},
            {"elem({1})", "undefined function elem/1", "did you mean elem/2?"},
            {"is_function()", "undefined function is_function/0", "did you mean is_function/1?"}
          ] do
        diagnostic = diagnostic!(call)
        assert diagnostic.message == message
        assert diagnostic.hint == hint
      end
    end

    test "have names that a function of a script cannot take" do
      for name <- ~w(abs length hd tl elem tuple_size map_size byte_size is_map_key is_integer
                     is_float is_number is_binary is_atom is_boolean is_nil is_list is_tuple
                     is_map is_function div rem) do
        assert diagnostic!("def #{name}(x), do: x").message ==
                 "a function cannot have the name #{name}, which is a word of the language",
               name
      end

      # A variable can have such a name, as in Elixir.
      assert value!("abs = 5\nabs(abs - 10)") == 5
      assert value!("length = fn x -> x end\nlength.(1)") == 1
    end

    test "the tests that Elixir has for what a script does not have are not there" do
      for name <- ~w(is_pid is_reference is_port is_bitstring is_exception) do
        assert diagnostic!("#{name}(1)").message == "undefined function #{name}/1", name
      end
    end

    test "are listed by the compiler" do
      functions = Ampule.Compiler.functions()

      assert {"abs", 1} in functions
      assert {"is_function", 1} in functions
      assert {"is_function", 2} in functions
      assert {"elem", 2} in functions
      assert functions == Enum.sort(functions)
      assert {"is_struct", 1} in functions
      assert {"is_struct", 2} in functions
      assert length(functions) == 25
    end

    test "have names that a function of a script and a command cannot take" do
      for {name, arity} <- Ampule.Compiler.functions() do
        assert Ampule.Compiler.word?(name, arity), name

        parameters = Enum.map_join(1..arity, ", ", &"a#{&1}")

        assert diagnostic!("def #{name}(#{parameters}), do: 1").message ==
                 "a function cannot have the name #{name}, which is a word of the language"
      end

      # With another number of arguments too, so that a reader is never misled.
      assert diagnostic!("def length(a, b), do: 1").message ==
               "a function cannot have the name length, which is a word of the language"

      # A variable can have the name: it is not called like a function.
      assert value!("length = 3\nlength + length([1])") == 4
    end
  end
end
