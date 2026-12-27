defmodule Ampule.StepsTest do
  @moduledoc false
  # Counting steps, pausing, going on, and the two budgets.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script
  import Bitwise, only: [bsl: 2]

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Report
  alias Ampule.Test.Toolbox

  @count_to """
  def count(n, limit) do
    if n < limit, do: count(n + 1, limit), else: n
  end

  count(0, LIMIT)
  """

  defp count_to(limit), do: String.replace(@count_to, "LIMIT", Integer.to_string(limit))

  # The steps a script takes until it has its result. Handing the result to the
  # host costs a step for each of its parts, and that is taken off here.
  defp steps(source, opts \\ []) do
    {:done, value, run} = source |> compile!() |> Ampule.run(opts)
    {:ok, parts} = Ampule.Door.out(value, run.limits.value_parts)
    run.steps - parts
  end

  describe "a step" do
    test "is one piece of the script that is worked on" do
      assert steps("1") == 1
      assert steps("1 + 2") == 3
      assert steps("1 + 2 * 3") == 5
      assert steps("x = 1") == 2
      assert steps("x = 1\nx") == 4
      assert steps("if true do\n  1\nelse\n  2\nend") == 3
      assert steps("def f(), do: 1\nf()") == 2
      assert steps("def f(a, b), do: a + b\nf(1, 2)") == 6
      assert steps("f = fn x -> x end\nf.(1)") == 7
      assert steps("") == 1
    end

    test "a clause of case that is tried and does not match costs a step" do
      first = "case 1 do\n  1 -> 10\n  2 -> 20\n  3 -> 30\nend"
      third = "case 3 do\n  1 -> 10\n  2 -> 20\n  3 -> 30\nend"

      assert steps(first) == 3
      assert steps(third) == 5
    end

    test "joining text costs a step for every 16 bytes of the result" do
      short = ~S|x = "0123456789abcdef"| <> "\nx <> x"
      long = ~S|x = "0123456789abcdef"| <> "\ny = x <> x <> x <> x\ny <> y <> y <> y"

      assert steps(short) == 6 + 2
      assert steps(long) == 18 + (2 + 3 + 4) + (8 + 12 + 16)
    end

    test "text with values in it costs a step for every 16 bytes of the result" do
      source = ~S|x = "0123456789abcdef"| <> "\n" <> ~S|"#{x}#{x}#{x}#{x}"|
      assert steps(source) == 8 + 4
    end

    test "comparing text costs a step for every 8 bytes that are looked at" do
      text = String.duplicate("a", 800)

      assert steps(~s(x = "#{text}"\nx == x)) == 6 + 1 + 100
      assert steps(~s(x = "#{text}"\nx == "b")) == 6 + 1
      assert steps(~s(x = "#{text}"\nx < x)) == 6 + 100
      assert steps(~s(x = "#{text}"\nx < "b")) == 6
    end

    test "comparing costs a step for every part that is looked at" do
      assert steps("1 == 1") == 3 + 1
      assert steps("f = fn -> 1 end\nf == f") == 6 + 1

      # The function value keeps a and b, and is compared by them: one part for
      # the function value, and for each variable one and the parts of its value.
      kept = "a = 1\nb = 2\nc = 3\nf = fn -> a + b end\nf == f"
      assert steps(kept) == 12 + 2 + (1 + 2 * 2)
    end

    test "a pattern that is two patterns costs a step for every = in it" do
      one = "case 1 do\n  a -> a\nend"
      four = "case 1 do\n  a = b = c = d -> a + b + c + d\nend"
      plain = "case 1 do\n  a -> a + a + a + a\nend"

      assert steps(four) - steps(plain) == 3
      assert steps(plain) > steps(one)
    end

    test "making a function value costs a step for every variable it keeps" do
      assert steps("a = 1\nb = 2\nc = 3\nfn -> 0 end\n0") == 9
      assert steps("a = 1\nb = 2\nc = 3\nfn -> a + b end\n0") == 9 + 2
      assert steps("a = 1\nb = 2\nc = 3\nfn -> fn -> a + b + c end end\n0") == 9 + 3
    end

    test "the same script takes the same steps every time" do
      program = compile!(count_to(500))

      assert {:done, 500, first} = Ampule.run(program)
      assert {:done, 500, second} = Ampule.run(program)
      assert first.steps == second.steps
      assert first.steps == 4509
    end
  end

  # A dialect can allow whole numbers of 65,536 bits, which are 8 KB. Work on
  # them cost one step whatever it took: 0.13 ms for one division, and 15 µs
  # for a step of a loop that did nothing else.
  describe "work on a whole number of more than 1,024 bits" do
    @wide [integer_bits: 65_536]

    # The numbers of the scripts below. a has 8,192 bytes, b has 4,096 and r
    # has 129. p and q have 1,024 bits, which are 128 bytes.
    @long %{a: bsl(1, 65_535), b: bsl(1, 32_767), r: bsl(1, 1_024)}
    @plain %{p: bsl(1, 1_024) - 1, q: bsl(1, 1_023)}

    # The steps of a script, without what its context costs on the way in.
    defp steps_with(source, numbers, limits) do
      dialect = %Dialect{context: for(name <- Map.keys(numbers), do: {name, :any})}
      go = &Ampule.run(compile!(&1, dialect: dialect), context: numbers, limits: limits)

      {:done, _value, run} = go.(source)
      {:done, 0, empty} = go.("0")
      run.steps - empty.steps
    end

    # What the long numbers of one script cost more than the plain numbers of
    # the other, which does the same with them.
    defp more(long, plain) do
      numbers = Map.merge(@long, @plain)

      steps_with("is_nil(#{long})", numbers, @wide) -
        steps_with("is_nil(#{plain})", numbers, @wide)
    end

    test "costs a step for every 128 bytes when the work goes through it once" do
      assert more("@a + @b", "@p + @q") == 64
      assert more("@b + @a", "@q + @p") == 64
      assert more("@a - @b", "@p - @q") == 64
      assert more("@b - 1", "@p - 1") == 32
      assert more("1 - @b", "1 - @p") == 32
      assert more("-@a", "-@p") == 64
      assert more("abs(-@b)", "abs(-@p)") == 32 + 32
      # The first number that is not plain has one byte more than 128.
      assert more("@r + 1", "@p + 1") == 1
      assert more("-@r", "-@p") == 1
    end

    test "costs by the product of the sizes when it is multiplied" do
      # 32 for the length, and 4,096 times 4,096 has 8,192 that often.
      assert more("@b * @b", "@q * @q") == 32 + 2_048
      assert more("@b * @q", "@q * @q") == 32 + 64
      # A factor of a word counts as 8 bytes.
      assert more("@b * 3", "@q * 3") == 32 + 4
      assert more("3 * @b", "3 * @q") == 32 + 4
      assert more("@r * @r", "@q * @q") == 1 + 2
    end

    test "costs by its size and the size of the quotient when it is divided" do
      # 64 for the length, 1, and 8,192 times 4,097 has 4,096 that often.
      for function <- ["div", "rem"] do
        assert more("#{function}(@a, @b)", "#{function}(@p, @q)") == 64 + 1 + 8_194
        assert more("#{function}(@a, @q)", "#{function}(@p, @q)") == 64 + 1 + 16_130
        assert more("#{function}(@a, @r)", "#{function}(@p, @q)") == 64 + 1 + 16_128
        # The shortest number that is not of one word is the slowest to divide by.
        assert more("#{function}(@a, #{bsl(1, 64)})", "#{function}(@p, #{bsl(1, 64)})") ==
                 64 + 1 + 16_368

        # A number of one word is divided by in one go through the other.
        assert more("#{function}(@a, 3)", "#{function}(@p, 3)") == 64
        assert more("#{function}(@a, -#{bsl(1, 64) - 1})", "#{function}(@p, 3)") == 64
        # A number that is divided by a longer one is itself what is left.
        assert more("#{function}(@b, @a)", "#{function}(@q, @p)") == 32 + 1 + 1
        assert more("#{function}(5, @a)", "#{function}(5, @p)") == 0
      end
    end

    test "costs by the division when it is looked for in a range" do
      assert more("@b in 0..@a//@b", "@q in 0..@p//@q") == 64 + 1 + 8_194
      assert more("5 in 0..@a", "5 in 0..@p") == 64
      assert more("5 in @a..0//-1", "5 in @p..0//-1") == 64
      # The ends of the range say what the division costs.
      assert more("@a in 0..5//@b", "@p in 0..5//@q") == 0
    end

    test "costs what Integer.to_string/1 costs when it is written into a text" do
      limits = Limits.new(@wide)
      {:ok, digits, cost} = Ampule.Library.Integer.call(:to_string, [@long.a], limits)
      plain = Integer.to_string(@plain.p)

      assert cost > 50_000

      assert more(~S|"#{@a}"|, ~S|"#{@p}"|) ==
               cost + div(byte_size(digits), 16) - div(byte_size(plain), 16)

      # The call itself costs that, and what a function costs that is given
      # such a number.
      assert more("to_string(@a)", "to_string(@p)") ==
               cost + 64 - elem(Ampule.Library.Integer.call(:to_string, [@plain.p], limits), 2)
    end

    test "is paid for by a function of the library that is given it" do
      assert more("Enum.at([1], @a)", "Enum.at([1], @p)") == 64
      assert more("Enum.at([1], 0, @a)", "Enum.at([1], 0, @p)") == 64
      assert more(~S|String.at("abc", -@b)|, ~S|String.at("abc", -@p)|) == 32 + 32
      assert more("max(@a, @b)", "max(@p, @q)") == 64 + 32

      # A range costs the division of its length by its step, twice.
      assert more("Enum.count(0..@a//@b)", "Enum.count(0..@p//@q)") == 2 * (64 + 1 + 8_194)
      assert more("Enum.count(1..@a)", "Enum.count(1..@p)") == 2 * 64
      assert more("Enum.empty?(@a..0//-3)", "Enum.empty?(@p..0//-3)") == 2 * 64
      assert more(~S|String.slice("abc", 0..@a)|, ~S|String.slice("abc", 0..@p)|) == 2 * 64

      assert more("Enum.member?(0..@a//@b, @b)", "Enum.member?(0..@p//@q, @q)") ==
               2 * (64 + 1 + 8_194) + 32

      # inspect shows 1,000 digits of a number, and finding them costs a step
      # for every 4 bytes of it. A number of 1,024 bits has 309 digits.
      assert more("inspect(@a)", "inspect(@p)") == 64 + div(1_000 + 4_096, 2) - div(309, 2)
    end

    test "is refused by a text when writing it out is more than one step can be" do
      numbers = Map.merge(@long, @plain)
      dialect = %Dialect{context: for(name <- Map.keys(numbers), do: {name, :any})}
      limits = [compare_parts: 1_000, source_bytes: 1_000] ++ @wide

      assert {:error, error, run} =
               Ampule.run(compile!(~S|"n: #{@a}"|, dialect: dialect),
                 context: numbers,
                 limits: limits
               )

      assert error.reason == :too_much_work

      assert error.message ==
               "\#{} is given more than it can work on in one call: that would be the work " <>
                 "of 56409 steps, and one call can do the work of 2000"

      assert run.steps < 2_000
    end

    test "costs the same in a guard" do
      script = fn guard, a, b ->
        "def f(a, b) when #{guard}, do: 1\ndef f(_a, _b), do: 2\nf(#{a}, #{b})"
      end

      numbers = Map.merge(@long, @plain)

      for {guard, more} <- [
            {"rem(a, b) >= 0", 64 + 1 + 8_194},
            {"div(a, b) >= 0", 64 + 1 + 8_194},
            {"b in 0..a//b", 64 + 1 + 8_194},
            {"b * b > 0", 32 + 2_048},
            {"a - b > 0", 64},
            {"-a < b", 64},
            {"abs(a) > b", 64}
          ] do
        assert {guard,
                steps_with(script.(guard, "@a", "@b"), numbers, @wide) -
                  steps_with(script.(guard, "@p", "@q"), numbers, @wide)} == {guard, more}
      end
    end

    test "costs nothing when it has 1,024 bits or fewer, whatever the limit is" do
      scripts = [
        "@p - @q",
        "@q + (@q - 1)",
        "-@p",
        "abs(-@p)",
        "@q * 1",
        "div(@q, #{bsl(1, 600)}) * #{bsl(1, 500)}",
        "div(@p, @q)",
        "rem(@p, @q)",
        "rem(@p, #{bsl(1, 64)})",
        "@q in 0..@p//@q",
        ~S|"#{@p} and #{@q}"|,
        "to_string(@p)",
        "inspect(@p)",
        "inspect({@p, @q, @p, @q})",
        "Enum.at([1], @p)",
        "Enum.count(1..@p)",
        "Enum.count(0..@p//@q)",
        "Enum.max(1..@p)",
        "Enum.sum(1..#{bsl(1, 500)})",
        "Enum.member?(0..@p//@q, @q)",
        "Enum.to_list(@q..(@q + 5))",
        "Enum.max([@p, @q, @p])",
        "Enum.sort([@p, @q, @p])",
        "Enum.sort_by([@p, @q, @p], fn n -> n end)",
        ~S|String.slice("abc", 0..@p)|,
        "trunc(1.0e300)",
        "def f(a, b) when rem(a, b) >= 0, do: 1\nf(@p, @q)"
      ]

      for script <- scripts do
        assert steps_with(script, @plain, @wide) == steps_with(script, @plain, [])
      end
    end

    # A program keeps the numbers that are written in it, whatever the limit of
    # a run of it is.
    test "costs the same in a run with a limit below that of its program" do
      long = Integer.to_string(@long.a)
      script = "rem(#{long}, #{bsl(1, 64)}) + rem(abs(-#{long}), 3)"
      program = compile!(script, limits: @wide)

      assert {:done, 2, wide} = Ampule.run(program)
      assert {:done, 2, narrow} = Ampule.run(program, limits: [integer_bits: 1_024])
      assert narrow.steps == wide.steps
      # The division, and abs and the other division at 64 steps each.
      assert wide.steps > 64 + 1 + 16_368 + 2 * 64
    end

    test "is still held to the limit" do
      numbers = Map.merge(@long, @plain)
      dialect = %Dialect{context: for(name <- Map.keys(numbers), do: {name, :any})}

      for script <- ["@a + @a", "@a * @b", "-@a - @a", "Enum.sum(0..@a)", "Enum.count(-@a..@a)"] do
        assert {:error, error, _run} =
                 Ampule.run(compile!(script, dialect: dialect), context: numbers, limits: @wide)

        assert error.reason == :number_too_large
      end

      # The largest number of 65,536 bits and the smallest are within it.
      script = "{@a + (@a - 1), -@a - (@a - 1), Enum.count((1 - @a)..(@a - 1))}"
      top = bsl(1, 65_536) - 1

      assert {:done, {^top, bottom, ^top}, _run} =
               Ampule.run(compile!(script, dialect: dialect),
                 context: numbers,
                 limits: [value_parts: 1_000_000] ++ @wide
               )

      assert bottom == -top
    end

    # The limit was turned around for every result, and made anew for every
    # call of the library that gives a whole number: 0.9 µs and 0.3 µs with a
    # limit of 65,536 bits, which made a loop of small numbers 10 times as slow.
    test "takes a run of small numbers no longer for the room that its limit leaves" do
      fastest = fn program, limits ->
        Enum.min(
          for _round <- 1..5 do
            {micros, {:done, _value, _run}} =
              :timer.tc(fn -> Ampule.run(program, limits: limits) end)

            micros
          end
        )
      end

      for step <- ["sum + n", "sum + trunc(1.5)"] do
        program =
          compile!(
            "def down(0, sum), do: sum\ndef down(n, sum), do: down(n - 1, #{step})\ndown(20000, 0)"
          )

        assert fastest.(program, @wide) <= 3 * fastest.(program, []) + 2_000
      end
    end

    # A division of 8 KB by 4 KB takes 0.13 ms. A run of 200,000 steps did
    # 48,000 of them, which took it 2.7 seconds.
    test "leaves a run no more divisions than its steps pay for" do
      script = fn a, b ->
        """
        def f(_a, _b, 0, sum), do: sum
        def f(a, b, times, sum), do: f(a, b, times - 1, sum + rem(a, b))
        f(#{a}, #{b}, 1000, 0)
        """
      end

      numbers = Map.merge(@long, @plain)
      dialect = %Dialect{context: for(name <- Map.keys(numbers), do: {name, :any})}
      limits = [run_steps: 200_000] ++ @wide
      go = &Ampule.run(compile!(&1, dialect: dialect), context: numbers, limits: limits)

      # A thousand divisions of numbers of 1,024 bits are done in the steps of
      # the loop. With numbers of 65,536 bits the run gets to its 24th.
      assert {:done, _sum, plain} = go.(script.("@p", "@q"))
      assert plain.steps < 20_000

      assert {:paused, :budget, run} = go.(script.("@a", "@b"))
      assert run.steps in 200_000..(200_000 + 8_300)
    end
  end

  describe "the steps of a call" do
    test "pause the run when they are used up" do
      program = compile!(count_to(1_000_000))

      assert {:paused, :slice, run} = Ampule.run(program, steps: 1_000)
      assert run.status == :paused
      assert run.steps == 1_000
    end

    test "and the run goes on from there with continue" do
      program = compile!(count_to(500))

      assert {:paused, :slice, run} = Ampule.run(program, steps: 1_000)
      assert {:paused, :slice, run} = Ampule.continue(run, steps: 1_000)
      assert {:paused, :slice, run} = Ampule.continue(run, steps: 2_000)
      assert {:done, 500, run} = Ampule.continue(run, steps: 1_000)
      assert run.steps == 4509
      assert run.status == :done
    end

    test "continue without steps runs to the end" do
      program = compile!(count_to(500))

      assert {:paused, :slice, run} = Ampule.run(program, steps: 7)
      assert {:done, 500, run} = Ampule.continue(run)
      assert run.steps == 4509
    end

    test "a script that ends within its steps is done" do
      # three steps for the script, and one for handing over its result
      assert {:done, 3, run} = "1 + 2" |> compile!() |> Ampule.run(steps: 3)
      assert run.steps == 4
      assert {:paused, :slice, _run} = "1 + 2" |> compile!() |> Ampule.run(steps: 2)
    end

    test "a paused run is a value: going on twice from it gives the same twice" do
      program = compile!(count_to(100))
      {:paused, :slice, run} = Ampule.run(program, steps: 250)

      assert summary(Ampule.continue(run, steps: 300)) ==
               summary(Ampule.continue(run, steps: 300))

      assert summary(Ampule.continue(run)) == summary(Ampule.continue(run))
      assert {:paused, :slice, %{steps: 250}} = {:paused, :slice, run}
    end

    for slices <- [[1], [2], [3, 5], [7], [64], [1, 1000], [999]] do
      test "calls of #{inspect(slices)} steps give what one call gives" do
        for source <- [
              count_to(200),
              "def fact(n), do: (if n <= 1, do: 1, else: n * fact(n - 1))\nfact(60)",
              ~S|def grow(t, n), do: (if n == 0, do: t, else: grow(t <> t, n - 1))| <>
                "\n" <> ~S|grow("ab", 10) == grow("ab", 10)|,
              "f = fn f, n -> if n == 0, do: 0, else: 1 + f.(f, n - 1) end\nf.(f, 50)",
              "def down(n), do: 1 + down(n - 1)\ndown(5)" |> String.replace("1 +", "nil +"),
              "x = 1\ncase x do\n  2 -> 1\nend"
            ] do
          program = compile!(source)
          whole = summary(Ampule.run(program))
          pieces = summary(in_slices(program, unquote(slices)))

          assert pieces == whole
        end
      end
    end
  end

  describe "an operation that costs more than is left" do
    @costly ~S"""
    def grow(text, times) do
      if times == 0, do: text, else: grow(text <> text, times - 1)
    end

    big = grow("0123456789abcdef", 12)
    small = 1 + 1
    "#{small}"
    """

    # The joins cost 2, 4, 8 and so on up to 4,096 steps, about 8,190 together. The
    # last one begins after some 4,230 steps of the run.

    test "is done, and the run stops before the next piece" do
      program = compile!(@costly)
      {:done, "2", whole} = Ampule.run(program)
      assert whole.steps > 8_300

      {:paused, :slice, run} = Ampule.run(program, steps: 4_300)
      assert run.steps > 8_300
      assert run.steps < whole.steps
    end

    test "is paid for by the calls that follow" do
      program = compile!(@costly)
      {:done, "2", whole} = Ampule.run(program)
      {:paused, :slice, run} = Ampule.run(program, steps: 4_300)
      owed = run.steps - 4_300
      assert owed > 4_000

      # A call that brings fewer steps than are owed pays, and does no work.
      assert {:paused, :slice, paying} = Ampule.continue(run, steps: 100)
      assert paying.steps == run.steps
      assert Report.format(Ampule.where(paying)) == Report.format(Ampule.where(run))

      # So the run takes as many calls as its steps ask for, however they are cut.
      calls =
        {:paused, :slice, run}
        |> Stream.iterate(fn
          {:paused, :slice, run} -> Ampule.continue(run, steps: 100)
          outcome -> outcome
        end)
        |> Enum.take_while(&match?({:paused, :slice, _run}, &1))
        |> length()

      assert calls in div(owed, 100)..(div(owed, 100) + 2)

      assert {:done, "2", pieces} = in_slices(program, [100])
      assert pieces.steps == whole.steps
    end

    test "counts towards the budget of the run" do
      program = compile!(@costly)

      assert {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 4_300])
      over = run.steps - 4_300
      assert over > 4_000

      # What was overdrawn is taken from the steps that are granted.
      assert {:paused, :budget, same} = run |> Ampule.grant(steps: over) |> Ampule.continue()
      assert same.steps == run.steps
      assert Report.format(Ampule.where(same)) == Report.format(Ampule.where(run))

      assert {:paused, :budget, more} = same |> Ampule.grant(steps: 1) |> Ampule.continue()
      assert more.steps == same.steps + 1
    end
  end

  # Only a piece of the script looked at the steps, and not a value that comes
  # back to a piece that waits for it. Operations that follow each other in that
  # way, with no piece between them, took a run as far past its steps as they
  # went: 980,077,265 steps for a script of 95 bytes with a limit of 1,000,000.
  describe "operations that follow each other, each with the value of the last" do
    @grow "def grow(list, n), do: (if n == 0, do: list, else: grow(list ++ list, n - 1))\n"

    # A function that calls itself, and does one operation with what comes
    # back, at every one of its calls.
    defp back(operation, deep, made) do
      source =
        @grow <>
          "def back(n, x), do: (if n == 0, do: x, else: #{operation})\n" <>
          "back(#{deep}, #{made})\n0"

      compile!(source, dialect: Toolbox)
    end

    defp run_of(program, opts),
      do: Ampule.run(program, [context: Toolbox.context()] ++ opts)

    defp stands(run), do: run |> Ampule.Run.kept() |> elem(0) |> elem(0)
    defp owes(run), do: run |> Ampule.Run.kept() |> elem(1)

    # What the operations work on: a list of 2 to the power of n elements, or a
    # text of 16 bytes for each of them.
    defp made({:list, power}), do: "grow([1], #{power})"
    defp made({:text, power}), do: ~s|String.duplicate("a", #{16 * Integer.pow(2, power)})|

    @operations [
      {"a command", "keep(back(n - 1, x))", 200, {:list, 11}},
      {"++", "x ++ back(n - 1, x)", 100, {:list, 14}},
      {"a function of the library", "Enum.reverse(back(n - 1, x))", 200, {:list, 14}},
      {"a text with a value in it", ~S|"#{back(n - 1, x)}"|, 200, {:text, 12}},
      {"a match", "^x = back(n - 1, x)", 200, {:list, 12}}
    ]

    for {name, operation, deep, made} <- @operations do
      test "stop when the steps are used up: #{name}" do
        program = back(unquote(operation), unquote(deep), made(unquote(made)))
        {:done, 0, whole} = run_of(program, limits: [run_steps: 100_000_000])

        # All of them together cost far more than the limit, and one costs less
        # than 20,000.
        assert whole.steps > 300_000
        limit = div(whole.steps, 10)

        assert {:paused, :budget, run} = run_of(program, limits: [run_steps: limit])
        assert run.steps in limit..(limit + 20_000)
        assert stands(run) == :back
        assert owes(run) == run.steps - limit

        # The run says where it stands, and goes on from there to the same end.
        assert %Report{kind: :paused, at: %{line: 2, in: "back/2"}} = Ampule.where(run)

        assert {:done, 0, later} =
                 run |> Ampule.grant(steps: 100_000_000) |> Ampule.continue()

        assert later.steps == whole.steps
      end

      test "stop when the steps of a call are used up: #{name}" do
        program = back(unquote(operation), unquote(deep), made(unquote(made)))
        opts = [context: Toolbox.context(), limits: [run_steps: 100_000_000]]
        {:done, 0, whole} = Ampule.run(program, opts)

        # No call takes the run further than one operation past its steps. Only
        # where the run stands and what it owes is kept of every pause: the runs
        # share what they hold, and a list of them is huge when it is copied.
        pauses =
          program
          |> Ampule.run([steps: 5_000] ++ opts)
          |> Stream.iterate(fn
            {:paused, :slice, run} -> Ampule.continue(run, steps: 5_000)
            outcome -> outcome
          end)
          |> Stream.take_while(&match?({:paused, :slice, _run}, &1))
          |> Enum.map(fn {:paused, :slice, run} -> {stands(run), owes(run)} end)

        assert length(pauses) > 50
        assert pauses |> Enum.map(&elem(&1, 1)) |> Enum.max() < 20_000
        assert :back in Enum.map(pauses, &elem(&1, 0))

        assert {:done, 0, pieces} = in_slices(program, [5_000], opts)
        assert pieces.steps == whole.steps
      end
    end

    property "leave no more owed than one of them costs, however the calls are cut" do
      check all {_name, operation, _deep, {kind, _power}} <- member_of(@operations),
                deep <- integer(1..60),
                power <- integer(0..9),
                steps <- integer(20..3_000),
                max_runs: 50 do
        made = made({kind, power})
        opts = [context: Toolbox.context(), limits: [run_steps: 100_000_000]]

        # A run of one round costs the making of the value and one operation,
        # which is more than any one operation of the script.
        {:done, 0, one} = Ampule.run(back(operation, 1, made), opts)

        owed =
          back(operation, deep, made)
          |> Ampule.run([steps: steps] ++ opts)
          |> Stream.iterate(fn
            {:paused, :slice, run} -> Ampule.continue(run, steps: steps)
            outcome -> outcome
          end)
          |> Stream.take_while(&match?({:paused, :slice, _run}, &1))
          |> Enum.reduce(0, fn {:paused, :slice, run}, most -> max(most, owes(run)) end)

        assert owed <= one.steps
      end
    end

    # A call ends past its steps with a value in its hand, and the run has used
    # exactly as many steps as it has. The run in one call owes nothing there
    # and does the next operation. Once, the run in small calls stayed where it
    # was: it stood at another place, and had done less.
    for {name, operation, _deep, {kind, _power}} <- @operations do
      test "end where a run in one call ends, when one of them takes the last step: #{name}" do
        program = back(unquote(operation), 20, made({unquote(kind), 7}))
        opts = [context: Toolbox.context()]
        {:done, 0, all} = Ampule.run(program, opts)

        # The steps of the run at every pause at which a call was past its steps
        # with a value in its hand.
        ends =
          program
          |> Ampule.run([steps: 23] ++ opts)
          |> Stream.iterate(fn
            {:paused, :slice, run} -> Ampule.continue(run, steps: 23)
            outcome -> outcome
          end)
          |> Stream.take_while(&match?({:paused, :slice, _run}, &1))
          |> Enum.flat_map(fn {:paused, :slice, run} ->
            if stands(run) == :back and owes(run) > 0, do: [run.steps], else: []
          end)

        assert length(ends) >= 10

        for steps <- ends do
          limits = [run_steps: steps]
          {:paused, :budget, whole} = run_of(program, limits: limits)
          {:paused, :budget, pieces} = in_slices(program, [23], [limits: limits] ++ opts)

          assert {steps, pieces.steps, stands(pieces), owes(pieces)} ==
                   {steps, whole.steps, stands(whole), owes(whole)}

          assert Report.format(Ampule.where(pieces)) == Report.format(Ampule.where(whole))

          # And both go on to the same end with more steps.
          for run <- [whole, pieces] do
            assert {:done, 0, later} =
                     run |> Ampule.grant(steps: 1_000_000) |> Ampule.continue(steps: 1_000_000)

            assert later.steps == all.steps
          end
        end
      end
    end

    test "leave a run that can be stored where it stands, and read again" do
      program = back("keep(back(n - 1, x))", 20, made({:list, 8}))
      {:done, 0, whole} = run_of(program, [])

      assert {:paused, :slice, run} = run_of(program, steps: div(whole.steps, 2))
      assert stands(run) == :back

      assert {:ok, snapshot} = Ampule.dump(run)
      assert {:ok, loaded} = Ampule.load(snapshot, program)
      assert stands(loaded) == :back
      assert Report.format(Ampule.where(loaded)) == Report.format(Ampule.where(run))
      assert {:done, 0, later} = Ampule.continue(loaded)
      assert later.steps == whole.steps
    end

    test "a script that ends with the operation that takes it past its steps is done" do
      program = compile!(@grow <> "keep(grow([1], 11))", dialect: Toolbox)
      {:done, list, whole} = run_of(program, [])
      assert length(list) == 2_048

      # The command costs more than 8,000, and it starts with 5,000 left.
      assert {:done, ^list, same} = run_of(program, limits: [run_steps: whole.steps - 5_000])
      assert same.steps == whole.steps
    end
  end

  describe "the budget of a run" do
    test "pauses the run when it is used up" do
      program = compile!(count_to(1_000_000))

      assert {:paused, :budget, run} = Ampule.run(program)
      assert run.steps == 1_000_000
      assert run.status == :paused
      assert Ampule.where(run).message == "the steps of this run are used up"
    end

    test "is not renewed by continue" do
      program = compile!(count_to(1_000_000))
      {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 500])

      assert {:paused, :budget, again} = Ampule.continue(run)
      assert {:paused, :budget, ^again} = Ampule.continue(again, steps: 100)
      assert again.steps == 500
      assert Report.format(Ampule.where(again)) == Report.format(Ampule.where(run))
    end

    test "grows with grant" do
      program = compile!(count_to(100))
      {:paused, :budget, run} = Ampule.run(program, limits: [run_steps: 500])

      run = Ampule.grant(run, steps: 300)
      assert run.limits.run_steps == 800
      assert run.steps == 500
      assert {:paused, :budget, run} = Ampule.continue(run)
      assert run.steps == 800

      assert {:done, 100, run} = run |> Ampule.grant(steps: 1_000) |> Ampule.continue()
      assert run.steps == 909
    end

    test "counts the steps of all calls together" do
      program = compile!(count_to(1_000_000))

      assert {:paused, :slice, run} = Ampule.run(program, steps: 400, limits: [run_steps: 1_000])
      assert {:paused, :slice, run} = Ampule.continue(run, steps: 400)
      assert {:paused, :budget, run} = Ampule.continue(run, steps: 400)
      assert run.steps == 1_000
    end

    test "can be set for the dialect, for the program and for the run" do
      source = count_to(1_000_000)
      dialect = %Ampule.Dialect{limits: Ampule.Limits.new(run_steps: 300)}

      assert {:paused, :budget, %{steps: 300}} =
               source |> compile!(dialect: dialect) |> Ampule.run()

      assert {:paused, :budget, %{steps: 200}} =
               source |> compile!(dialect: dialect, limits: [run_steps: 200]) |> Ampule.run()

      assert {:paused, :budget, %{steps: 100}} =
               source |> compile!(dialect: dialect) |> Ampule.run(limits: [run_steps: 100])
    end

    test "a script that ends on its last step is done" do
      assert {:done, 3, _run} = "1 + 2" |> compile!() |> Ampule.run(limits: [run_steps: 3])

      assert {:paused, :budget, _run} =
               "1 + 2" |> compile!() |> Ampule.run(limits: [run_steps: 2])
    end
  end

  describe "a call in tail position" do
    # A loop of 200,000 rounds through each construct that can hold a call in
    # tail position. The run is paused again and again on the way, and what it
    # keeps must stay as small as it was after the first rounds.
    @rounds 200_000

    @loops [
      {"if", "def loop(n) do\n  if n == 0 do\n    0\n  else\n    loop(n - 1)\n  end\nend", 0},
      {"if on one line", "def loop(n), do: (if n == 0, do: 0, else: loop(n - 1))", 0},
      {"if without else", "def loop(n) do\n  if n > 0 do\n    loop(n - 1)\n  end\nend", nil},
      {"case", "def loop(n) do\n  case n do\n    0 -> 0\n    _ -> loop(n - 1)\n  end\nend", 0},
      {"case with a variable",
       "def loop(n) do\n  case n do\n    0 -> 0\n    m -> loop(m - 1)\n  end\nend", 0},
      {"and", "def loop(n), do: n > 0 and loop(n - 1)", false},
      {"or", "def loop(n), do: n == 0 or loop(n - 1)", true},
      {"&&", "def loop(n), do: n > 0 && loop(n - 1)", false},
      {"||", "def loop(n), do: n == 0 || loop(n - 1)", true},
      {"the last statement of a block",
       "def loop(n) do\n  if n == 0 do\n    0\n  else\n    m = n - 1\n    loop(m)\n  end\nend",
       0},
      {"|>", "def loop(n), do: (if n == 0, do: 0, else: (n - 1) |> loop())", 0},
      {"if in case in if",
       "def loop(n) do\n  if true do\n    case n do\n      0 -> 0\n      _ ->\n        if n > 0, do: loop(n - 1), else: 1\n    end\n  end\nend",
       0},
      {"two functions",
       "def loop(n), do: (if n == 0, do: 0, else: pong(n - 1))\ndef pong(n), do: (if n == 0, do: 1, else: loop(n - 1))",
       0},
      {"a function value",
       "def loop(n) do\n  f = fn f, n -> if n == 0, do: 0, else: f.(f, n - 1) end\n  f.(f, n)\nend",
       0},
      {"a function value and a function",
       "def loop(n), do: step(fn f, n -> step(f, n) end, n)\ndef step(f, n), do: (if n == 0, do: 0, else: f.(f, n - 1))",
       0},
      {"unless", "def loop(n) do\n  unless n == 0 do\n    loop(n - 1)\n  else\n    0\n  end\nend",
       0},
      {"cond",
       "def loop(n) do\n  cond do\n    n == 0 -> 0\n    n > 5 -> loop(n - 2)\n    true -> loop(n - 1)\n  end\nend",
       0},
      {"a clause with a guard",
       "def loop(n) do\n  case n do\n    0 -> 0\n    m when m > 5 -> loop(m - 2)\n    m -> loop(m - 1)\n  end\nend",
       0},
      {"the body of with",
       "def loop(n) do\n  with true <- n > 0, m = n - 1 do\n    loop(m)\n  end\nend", false},
      {"the else of with",
       "def loop(n) do\n  with 0 <- n do\n    0\n  else\n    m -> loop(m - 1)\n  end\nend", 0},
      {"the clauses of a function",
       "def loop(0), do: 0\ndef loop(n) when n > 5, do: loop(n - 2)\ndef loop(n), do: loop(n - 1)",
       0},
      {"the clauses of a function value",
       "def loop(n) do\n  f = fn\n    _, 0 -> 0\n    f, n when n > 5 -> f.(f, n - 2)\n    f, n -> f.(f, n - 1)\n  end\n\n  f.(f, n)\nend",
       0},
      {"a function that & made",
       "def loop(n) do\n  next = &loop/1\n  if n == 0, do: 0, else: next.(n - 1)\nend", 0},
      {"what & captures", "def loop(n) do\n  next = &(&1 == 0 || loop(&1 - 1))\n  next.(n)\nend",
       true},
      # Every construct that branches, in one loop.
      {"every branch there is",
       """
       def loop(0), do: 0

       def loop(n) when n > 0 do
         cond do
           rem(n, 7) == 0 ->
             step(n)

           true ->
             case n do
               m when rem(m, 5) == 0 ->
                 unless m < 0, do: loop(m - 1), else: 1

               m ->
                 with true <- m > 0,
                      k when k >= 0 <- m - 1 do
                   if rem(k, 3) == 0, do: k >= 0 and loop(k), else: k < 0 || loop(k)
                 else
                   _ -> loop(0)
                 end
             end
         end
       end

       def step(n), do: (fn m when m > 0 -> loop(m - 1); _ -> 0 end).(n)
       """, 0}
    ]

    for {name, definition, result} <- @loops do
      test "does not deepen the stack: #{name}" do
        program = compile!(unquote(definition) <> "\nloop(#{@rounds})")
        limits = [run_steps: 100_000_000]

        {sizes, outcome} =
          sizes_on_the_way(Ampule.run(program, steps: 50_000, limits: limits), [])

        assert {:done, unquote(result), _run} = outcome
        assert length(sizes) > 10
        assert Enum.max(sizes) < 150
      end
    end

    defp sizes_on_the_way({:paused, :slice, run}, sizes) do
      assert length(Ampule.where(run).stack) <= 2

      sizes_on_the_way(Ampule.continue(run, steps: 50_000), [
        :erts_debug.flat_size(run.state) | sizes
      ])
    end

    defp sizes_on_the_way(outcome, sizes), do: {Enum.reverse(sizes), outcome}

    test "a call that is not in tail position does deepen it, up to the limit" do
      program =
        compile!("def down(n), do: (if n == 0, do: 0, else: 1 + down(n - 1))\ndown(5_000)")

      {:paused, :slice, early} = Ampule.run(program, steps: 1_000)
      {:paused, :slice, late} = Ampule.run(program, steps: 30_000)

      assert :erts_debug.flat_size(late.state) > 10 * :erts_debug.flat_size(early.state)
      assert {:done, 5_000, _run} = Ampule.continue(late)
    end

    test "the main flow is never left behind by a call in tail position" do
      error = error!("def f(x), do: g(x)\ndef g(x), do: x + nil\nf(1)")

      assert error.report.at.in == "g/1"

      assert error.report.stack == [
               %{in: "the main flow", file: nil, module: nil, line: 3, times: 1, through: nil}
             ]
    end
  end
end
