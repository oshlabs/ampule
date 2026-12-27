defmodule Ampule.StepsTest do
  @moduledoc false
  # Counting steps, pausing, going on, and the two budgets.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Ampule.Test.Script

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
