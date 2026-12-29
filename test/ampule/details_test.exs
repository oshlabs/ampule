defmodule Ampule.DetailsTest.Office do
  @moduledoc false
  # A dialect with a struct that has a field no script can read, an effect to stop
  # at, and an event.
  use Ampule.Dialect, enable: [:regex]

  vocabulary [:free, :paid, :amount]
  context country: text(max: 2), rates: [0..100]
  expose PBX.Account, fields: [:name, :plan]

  @doc "An account, with something in it that no script can read."
  defcommand account() :: PBX.Account.t() do
    %PBX.Account{name: "Ada", plan: :paid, password: "the SECRET of Ada"}
  end

  @doc "Stops the script, until the host says how it goes on."
  defeffect stop(about :: any) :: any

  @doc "Something came."
  defevent arrived(what :: any)
end

defmodule Ampule.DetailsTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Mark
  alias Ampule.Symbol
  alias Ampule.Test.Script

  @office Ampule.DetailsTest.Office
  @context %{country: "XX", rates: [9, 21]}

  # A tuple that is nested in itself 60 times.
  @grow "def grow(value, 0), do: value\ndef grow(value, n), do: grow({value, value}, n - 1)\n"

  # A run that waits at the first stop of a script.
  defp waiting(source, opts \\ []) do
    program = compile!(source, Keyword.merge([dialect: @office, file: "office.amp"], opts))
    assert {:waiting, _request, run} = Ampule.run(program, context: @context)
    run
  end

  defp paused(source, opts) do
    program = compile!(source, dialect: @office, file: "office.amp")
    assert {:paused, _why, run} = Ampule.run(program, [context: @context] ++ opts)
    run
  end

  defp details(run, opts \\ []) do
    assert {:ok, %Details{} = details} = Ampule.details(run, opts)
    details
  end

  # The variables of the nearest call, by name.
  defp values(run, opts \\ []) do
    [nearest | _callers] = details(run, opts).calls
    Map.new(nearest.variables, &{&1.name, &1.value})
  end

  describe "the calls" do
    test "are all there with what they hold, the nearest first" do
      run =
        waiting(~S"""
        def outer(a) do
          b = a + 1
          c = inner(b)
          c <> "!"
        end

        def inner(n) do
          text = "n is #{n}"
          stop(text)
          text
        end

        list = [1, 2]
        x = outer(1)
        {x, list}
        """)

      place = %{file: "office.amp", module: nil, through: nil}

      assert details(run).calls == [
               Map.merge(place, %{
                 in: "inner/1",
                 line: 9,
                 column: 3,
                 variables: [
                   %{name: "n", value: 2, visible: true},
                   %{name: "text", value: "n is 2", visible: true}
                 ]
               }),
               Map.merge(place, %{
                 in: "outer/1",
                 line: 3,
                 column: 7,
                 variables: [
                   %{name: "a", value: 1, visible: true},
                   %{name: "b", value: 2, visible: true}
                 ]
               }),
               Map.merge(place, %{
                 in: "the main flow",
                 line: 14,
                 column: 5,
                 variables: [%{name: "list", value: [1, 2], visible: true}]
               })
             ]

      assert details(run).more_calls == 0
    end

    test "come with the report of the run" do
      run = waiting("x = 1\nstop(x)\nx")
      assert details(run).report == Ampule.where(run)

      run = paused("def forever(n), do: forever(n + 1)\nforever(0)", steps: 100)
      assert details(run).report == Ampule.where(run)
    end

    test "say through which function of the library they went" do
      run = waiting("Enum.map([1, 2], fn x ->\n  Enum.each([x], fn y -> stop(y) end)\nend)")

      assert [
               %{line: 2, through: nil},
               %{line: 2, through: "Enum.each"},
               %{line: 1, through: "Enum.map", in: "the main flow"}
             ] = details(run).calls
    end

    test "stand at the call that led into the library when the run stands inside of it" do
      source = "numbers = Enum.to_list(1..200)\nEnum.sum(Enum.map(numbers, fn n -> n end))"
      program = compile!(source, dialect: @office)

      inside =
        for steps <- 205..400//5,
            {:paused, _why, run} <- [Ampule.run(program, context: @context, steps: steps)],
            [%{through: through, in: "the main flow"} = call | _] <- [details(run).calls],
            through != nil,
            do: {through, call.line, Ampule.where(run).at.line}

      assert {"Enum.map", 2, 2} in inside
    end

    test "are 50 at the most, or as many as asked for, and the others are counted" do
      source = "def down(0), do: stop(:end)\ndef down(n), do: [n | down(n - 1)]\ndown(120)"
      run = waiting(source)

      assert %{calls: calls, more_calls: 72} = details(run)
      assert length(calls) == 50
      assert [%{variables: []}, %{variables: [%{name: "n", value: 1}]} | _] = calls

      assert %{calls: [_nearest], more_calls: 121} = details(run, calls: 1)
      assert %{calls: calls, more_calls: 0} = details(run, calls: 1_000)
      assert length(calls) == 122
      assert List.last(calls).in == "the main flow"
    end

    test "with more variables than the values may have parts are counted and not given" do
      names = Enum.map_join(1..30, "\n", &"  v#{&1} = n")
      source = "def down(n) do\n#{names}\n  [n | down(n - 1)]\nend\ndown(40)"
      run = paused(source, steps: 2_000, limits: [value_parts: 100])

      details = details(run)
      assert Enum.sum(for call <- details.calls, do: length(call.variables)) <= 100
      assert length(details.calls) in 3..5

      # None of the others is forgotten.
      nearest = details(run, calls: 1)
      assert length(details.calls) + details.more_calls == 1 + nearest.more_calls
      assert nearest.more_calls > 10
    end

    test "in a script module say so" do
      loader = fn "Shop" ->
        {:ok, "defmodule Shop do\n  def total(price) do\n    stop(price)\n    price\n  end\nend",
         file: "shop.amp"}
      end

      run = waiting("total = Shop.total(5)\ntotal", loader: loader)

      assert [
               %{in: "Shop.total/1", module: "Shop", file: "shop.amp", line: 3},
               %{in: "the main flow", module: nil, file: "office.amp", line: 1}
             ] = details(run).calls

      assert Details.format(details(run), loader: loader) =~ "    3 |     stop(price)\n"
    end
  end

  describe "the variables" do
    test "that cannot be read at the place come last and say so" do
      run =
        waiting("""
        a = 1
        if a == 1 do
          b = 2
          b + 1
        end
        c = 3
        stop(c)
        """)

      assert [%{variables: variables}] = details(run).calls

      assert variables == [
               %{name: "a", value: 1, visible: true},
               %{name: "c", value: 3, visible: true},
               %{name: "b", value: 2, visible: false}
             ]
    end

    test "with one name are visible once, with the value that a report shows" do
      run = waiting("x = 1\nif true do\n  x = 2\n  stop(x)\nend")

      assert [%{variables: variables}] = details(run).calls

      assert variables == [
               %{name: "x", value: 2, visible: true},
               %{name: "x", value: 1, visible: false}
             ]

      assert details(run).report.variables == [{"x", "2"}]

      # A name that is bound again in its own block has one value.
      run = waiting("x = 1\nx = x + 1\nstop(x)")
      assert [%{variables: [%{name: "x", value: 2, visible: true}]}] = details(run).calls
    end

    test "of two blocks that are over are all there, in the order in which they were bound" do
      source =
        "if true do\n  x = 1\n  b = x\n  b\nend\nif true do\n  x = 2\n  a = x\n  a\nend\nstop(1)"

      assert [%{variables: variables}] = details(waiting(source)).calls

      assert variables == [
               %{name: "x", value: 1, visible: false},
               %{name: "b", value: 1, visible: false},
               %{name: "x", value: 2, visible: false},
               %{name: "a", value: 2, visible: false}
             ]
    end
  end

  describe "the values" do
    test "have the form in which a result leaves a script" do
      run =
        waiting(~S"""
        order = %{:amount => 5000, :status => :blocked, "note" => {1.5, nil, true}}
        plan = :paid
        span = 1..9//2
        stop(1)
        {order, plan, span}
        """)

      assert values(run) == %{
               "order" => %{
                 :amount => 5000,
                 %Symbol{name: "status"} => %Symbol{name: "blocked"},
                 "note" => {1.5, nil, true}
               },
               "plan" => :paid,
               "span" => 1..9//2
             }
    end

    test "have a mark in the place of a field that scripts cannot read" do
      run = waiting("who = [account()]\nstop(1)\nwho")

      assert values(run) == %{
               "who" => [
                 %PBX.Account{
                   name: "Ada",
                   plan: :paid,
                   password: %Mark{kind: :hidden, text: "#Hidden"}
                 }
               ]
             }

      assert :binary.match(:erlang.term_to_binary(details(run)), "SECRET") == :nomatch

      assert values(run, hidden: true) == %{
               "who" => [%PBX.Account{name: "Ada", plan: :paid, password: "the SECRET of Ada"}]
             }
    end

    test "have a mark for a function value, with its place and what it holds" do
      run =
        waiting("""
        rate = 21
        who = account()
        tax = fn price -> price * rate end
        both = %{f: fn -> {tax, who} end}
        total = &Enum.sum/1
        stop(1)
        {tax, both, total}
        """)

      %{"tax" => tax, "both" => both, "total" => total} = values(run)

      assert tax == %Mark{
               kind: :function,
               text: "#Function<fn/1 at office.amp:3:7>",
               variables: [%{name: "rate", value: 21, visible: true}]
             }

      assert [{%Symbol{name: "f"}, %Mark{kind: :function, variables: kept}}] = Map.to_list(both)

      # They are in the order in which the script binds them.
      assert [%{name: "who", value: who}, %{name: "tax", value: ^tax}] = kept
      assert %PBX.Account{password: %Mark{kind: :hidden}} = who

      assert total == %Mark{kind: :function, text: "#Function<&Enum.sum/1 at office.amp:5:9>"}
    end

    test "have a mark for a regular expression, as it is written" do
      run = waiting("pattern = ~r/a+\\/b/i\nstop(1)\npattern")
      assert values(run) == %{"pattern" => %Mark{kind: :regex, text: "~r/a+\\/b/i"}}
    end

    test "that do not fit have a mark, and the others are there" do
      source =
        @grow <>
          """
          def forever(n), do: forever(n + 1)
          small = [1, 2, 3]
          big = grow(1, 60)
          after_it = "still here"
          x = forever(0)
          x
          """

      run = paused(source, steps: 2_000)
      assert {:error, %{reason: :state_too_large}} = Ampule.dump(run)

      details = details(run)
      assert [%{in: "forever/1"}, %{variables: [small, big, after_it]}] = details.calls
      assert small.value == [1, 2, 3]
      assert after_it.value == "still here"
      assert %Mark{kind: :too_large, text: "{{{{" <> _ = text, variables: []} = big.value
      assert String.length(text) <= 210

      # What was a copy of 2^60 parts is as small as it looks.
      assert :erts_debug.flat_size(details) < 1_000
    end

    test "share the limit from the nearest call outwards" do
      source = """
      def inner(list) do
        near = list
        x = forever(near)
        {x, near}
      end

      def forever(n), do: forever(n)
      list = Enum.to_list(1..40)
      far = [list, list]
      x = inner(list)
      {x, far}
      """

      run = paused(source, steps: 1_000, limits: [value_parts: 150])

      # Each list is 81 parts, and a variable is one: the first fits, and nothing
      # after it is as small as what is left.
      assert [%{in: "forever/1", variables: [n]}, inner, main] = details(run).calls
      assert n.value == Enum.to_list(1..40)
      assert length(inner.variables ++ main.variables) == 4
      assert Enum.all?(inner.variables ++ main.variables, &match?(%{value: %Mark{}}, &1))
    end

    test "do not hold on to the text that a script cut them out of" do
      run =
        waiting("""
        text = String.duplicate("0123456789", 20_000)
        start = String.slice(text, 0, 100)
        text = nil
        stop(1)
        {start, text}
        """)

      assert %{"start" => start, "text" => nil} = values(run)
      assert byte_size(start) == 100
      assert :binary.referenced_byte_size(start) <= 200
    end

    test "are the same after the run was stored and loaded" do
      run =
        waiting("""
        who = account()
        f = fn x -> {x, who} end
        list = Enum.map(1..50, fn n -> %{n: n, text: "number"} end)
        y = Enum.map([1], fn n -> stop(n) end)
        {f, list, y}
        """)

      {:ok, snapshot} = Ampule.dump(run)
      {:ok, loaded} = Ampule.load(snapshot, run.program)

      assert details(loaded) == details(run)
      assert details(loaded, hidden: true) == details(run, hidden: true)
    end

    test "of the context are there by name" do
      assert details(waiting("stop(@country)")).context == [{"country", "XX"}, {"rates", [9, 21]}]
    end
  end

  # A script can hold thousands of variables, each of them small in memory and
  # huge as a copy. Every one of them is counted, and that count has a limit.
  test "many values that do not fit are not each counted to the limit" do
    names = Enum.map_join(1..5_000, "\n", &"v#{&1} = big")

    source =
      @grow <> "def forever(n), do: forever(n)\nbig = grow(1, 60)\n#{names}\nx = forever(1)\nx"

    run = paused(source, steps: 60_000)

    {work, details} = Script.work(fn -> details(run) end)
    assert [_forever, %{variables: variables}] = details.calls
    assert length(variables) == 5_001
    assert Enum.all?(variables, &match?(%{value: %Mark{kind: :too_large}}, &1))
    assert Enum.count(variables, &(&1.value.text != "...")) == 1_000

    # One count to the limit is 100,000 parts, and there are 5,001 values.
    assert work < 10_000_000
  end

  test "a run of which nothing is left has no details" do
    {:done, 3, run} = Ampule.run(compile!("1 + 2"))
    assert Ampule.details(run) == {:error, :ended}

    {:error, _error, run} = Ampule.run(compile!("1 + nil"))
    assert Ampule.details(run) == {:error, :not_kept}
  end

  test "an option that does not exist, or has no meaning, is refused" do
    run = waiting("stop(1)")

    assert_raise ArgumentError, ~r/unknown keys \[:depth\]/, fn ->
      Ampule.details(run, depth: 1)
    end

    assert_raise ArgumentError, "the option :calls takes a whole number above 0, got: 0", fn ->
      Ampule.details(run, calls: 0)
    end

    assert_raise ArgumentError, "the option :hidden takes true or false, got: :yes", fn ->
      Ampule.details(run, hidden: :yes)
    end

    assert_raise ArgumentError, "the option :width takes a whole number above 0, got: 0", fn ->
      Details.format(details(run), width: 0)
    end

    assert_raise ArgumentError, ~r/unknown keys \[:color\]/, fn ->
      Details.format(details(run), color: true)
    end
  end

  describe "format/2" do
    test "shows every call with its variables, and the context" do
      source = """
      def total(order, f) do
        tax = div(order.amount * 21, 100)
        Enum.map([1, 2], fn x -> {f, stop({x, tax})} end)
      end

      base = 7
      total(%{amount: 5000, who: account()}, fn x -> x + base end) ++ [base]
      """

      assert Details.format(details(waiting(source)), source: source) == """
             waiting for the host to answer stop/1
                 office.amp:3:32: in a function in total/2
                   |
                 3 |   Enum.map([1, 2], fn x -> {f, stop({x, tax})} end)
                   |                                ^
                     f = #Function<fn/1 at office.amp:7:40 with base = 7>
                     tax = 1050
                     x = 1
                 called from total/2, office.amp:3, through Enum.map
                     order = %{amount: 5000, who: %PBX.Account{name: "Ada", password: #Hidden, plan: :paid}}
                     f = #Function<fn/1 at office.amp:7:40 with base = 7>
                     tax = 1050
                 called from the main flow, office.amp:7
                     base = 7
                 context:
                     country = "XX"
                     rates = [9, 21]\
             """
    end

    test "cuts a value at the width" do
      run = waiting("text = String.duplicate(\"a\", 5_000)\nstop(1)\ntext")
      lines = fn opts -> run |> details() |> Details.format(opts) |> String.split("\n") end

      assert Enum.at(lines.([]), 2) ==
               ~s|        text = "#{String.duplicate("a", 998)}"... (5000 bytes)|

      assert Enum.at(lines.(width: 10), 2) == ~s|        text = "aaaaaaaa"... (5000 bytes)|
    end

    test "says how many calls are left out" do
      source = "def down(0), do: stop(1)\ndef down(n), do: [n | down(n - 1)]\ndown(9)"
      text = source |> waiting() |> details(calls: 3) |> Details.format()
      assert text =~ "\n    ... and 8 more calls\n"
    end

    test "says where the script waited when an event came" do
      source = "on :arrived, what do\n  stop(what)\nend\n\nx = 1\nstop(x)"
      {:waiting, _request, run} = source |> waiting() |> Ampule.signal(:arrived, "post")

      assert run |> details() |> Details.format() == """
             waiting for the host to answer stop/1
                 office.amp:2:3: in the handler on :arrived
                     what = "post"
                 which handles an event that arrived
                 while the script was waiting at office.amp:6, in the main flow
                 context:
                     country = "XX"
                     rates = [9, 21]\
             """
    end

    test "holds no character that steers a terminal" do
      run =
        waiting(~S"""
        text = "\e[2J\u{202E}abc\x07"
        map = %{"k\e" => text, f: ~r/\x07/}
        stop(1)
        {text, map}
        """)

      text = Details.format(details(run))
      assert text |> String.split("\n") |> Enum.all?(&Report.plain?/1)
      assert text =~ "        text = "
      assert text =~ "        map = %{"
    end

    test "cuts what a function value holds as well" do
      run = waiting("list = Enum.to_list(1..500)\nf = fn -> list end\nstop(1)\nf")
      %{"f" => mark} = values(run)
      text = Render.shown(mark, 60)

      assert "#Function<fn/0 at office.amp:2:5 with list = [1, 2, 3" <> _ = text
      assert String.ends_with?(text, "...]>")
      assert String.length(text) <= 70
    end

    test "shows a function value without what it holds where there is no room for that" do
      file = String.duplicate("dir/", 30) <> "p.amp"
      run = waiting("base = 7\nf = fn x -> x + base end\nstop(1)\nf", file: file)
      %{"f" => mark} = values(run)

      assert Render.shown(mark, 1_000) == "#Function<fn/1 at #{file}:2:5 with base = 7>"
      assert Render.shown(mark, 40) == "#Function<fn/1 at dir/dir/dir/dir/dir/di..."
      assert Render.shown(mark, byte_size(mark.text) + 6) == mark.text
    end

    test "cuts a long name, of a variable and of what a function value holds" do
      long = String.duplicate("n", 200)
      run = waiting("#{long} = 7\nf = fn x -> x + #{long} end\nstop(1)\nf")
      lines = run |> details() |> Details.format(width: 60) |> String.split("\n")

      assert Enum.at(lines, 2) == "        #{String.duplicate("n", 40)} = 7"

      assert Enum.at(lines, 3) ==
               "        f = #Function<fn/1 at office.amp:2:5 with #{String.duplicate("n", 18)}...>"
    end
  end
end
