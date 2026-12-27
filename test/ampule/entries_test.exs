defmodule Ampule.EntriesTest.Flows do
  @moduledoc false
  use Ampule.Dialect

  context level: 0..10

  vocabulary [:weekend]

  @doc "What a run does when nothing else is said."
  entry main()

  @doc "What happens to a call for a kind of number."
  entry route(name :: text(max: 16))

  entry step(number :: -5..5)
  entry mode(time :: :day | :night)
  entry tag(name :: atom)

  defevent poke(what :: any)
  defevent stop()

  defeffect ask(question :: text(max: 100)) :: any

  defcommand double(n :: -100..100) :: integer do
    n * 2
  end
end

defmodule Ampule.EntriesTest do
  @moduledoc false
  # Entries: the declaration, the blocks of a script, and a run that starts at
  # one of them.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.EntriesTest.Flows
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Host

  @source ~S"""
  def twice(n), do: double(n)

  main do
    twice(@level)
  end

  route "internal" do
    x = ask("who?")
    {x, twice(1)}
  end

  step -2 do
    1 + nil
  end

  mode :night do
    fail(3)
  end

  tag :weekend do
    :weekend
  end

  tag :holiday do
    fn -> 1 end
  end

  defp fail(n), do: n + nil
  """

  @context [context: %{level: 4}]

  defp program(source \\ @source), do: compile!(source, dialect: Flows, file: "flows.amp")

  defp start(entry, source \\ @source),
    do: Ampule.run(program(source), [entry: entry] ++ @context)

  defp message(source), do: diagnostic!(source, dialect: Flows).message

  # Compiles a dialect module with the given body, and gives the module.
  defp declare(body) do
    name = "Ampule.EntriesTest.Declared#{System.unique_integer([:positive])}"
    source = "defmodule #{name} do\nuse Ampule.Dialect\n#{body}\nend"
    {{:module, module, _binary, _result}, _binding} = Code.eval_string(source, [], file: "d.ex")
    module
  end

  # What the compiler says about a dialect module that it refuses.
  defp refused(body) do
    assert_raise(CompileError, fn -> declare(body) end).description
  end

  describe "entry" do
    test "describes the blocks of the scripts of a dialect" do
      assert Flows.__dialect__().entries == [
               %{name: :main, key: nil, doc: "What a run does when nothing else is said."},
               %{
                 name: :route,
                 key: {:name, {:text, 16}},
                 doc: "What happens to a call for a kind of number."
               },
               %{name: :step, key: {:number, {:integer, -5, 5}}, doc: nil},
               %{name: :mode, key: {:time, {:union, [literal: :day, literal: :night]}}, doc: nil},
               %{name: :tag, key: {:name, :atom}, doc: nil}
             ]
    end

    test "takes a name alone for a block without a key" do
      assert declare("entry main").__dialect__().entries == [%{name: :main, key: nil, doc: nil}]
      assert declare("entry main()").__dialect__().entries == [%{name: :main, key: nil, doc: nil}]
    end

    test "puts the atoms of the type of a key into the vocabulary" do
      assert Flows.__dialect__().vocabulary == [:day, :night, :poke, :stop, :weekend]
      assert Dialect.names(Flows.__dialect__())["night"] == :night
    end

    test "has a key that a script can write out" do
      for type <- [
            "text",
            "text(max: 5)",
            "integer",
            "0..9",
            "atom",
            ":a | :b",
            ":a | 1..3 | text"
          ] do
        assert [%{name: :route}] = declare("entry route(key :: #{type})").__dialect__().entries
      end

      for type <- ["float", "[text]", "text | nil", "boolean", "any", "map", "{text, text}"] do
        assert refused("entry route(key :: #{type})") ==
                 "route: key: the key of a block is written out in a script, so its type is " <>
                   "text, a range of whole numbers, atom, or some atoms such as :inbound | :outbound"
      end
    end

    for {declaration, message} <- [
          {"entry route(name)", "route: give name a type, as in name :: text"},
          {"entry route(a :: text, b :: text)", "route: an entry has one key at the most"},
          {"entry route(name :: text) :: :ok",
           "an entry is declared with its name and the type of its key, as in entry route(name :: text)"},
          {~S|entry "route"|,
           "an entry is declared with its name and the type of its key, as in entry route(name :: text)"},
          {~S|entry route(name :: text \\ "a")|, "route: a parameter is written as name :: type"},
          {"entry route(1)", "route: a parameter is written as name :: type"},
          {"entry route(name :: nope)",
           "route: name: nope is not a type of a signature. The types are any, integer, " <>
             "a range such as 0..100, float, boolean, atom, text, text(max: n), nil, an atom such " <>
             "as :ok, [type], [name: type], {type, type}, map, %{name: type}, Module.t() for a " <>
             "struct, and type | type"},
          {"entry if()", "an entry cannot have the name if, which is a word of the language"},
          {"entry on()", "an entry cannot have the name on, which is a word of the language"},
          {"entry spawn()",
           "an entry cannot have the name spawn, which is a word of the language"},
          {"entry route?()",
           ":route? cannot be the name of an entry: a script writes it before a block, " <>
             "so it is written like the name of a function"},
          {"entry route()\nentry route(name :: text)", "the entry route is declared twice"},
          {"defeffect route(name :: text) :: :ok\nentry route()",
           "route is declared as an entry and as an effect"},
          {"entry route()\ndefcommand route(n :: 0..9) :: integer do\n n\nend",
           "route is declared as an entry and as a command"}
        ] do
      test "refuses #{inspect(declaration)}" do
        assert refused(unquote(declaration)) == unquote(message)
      end
    end

    test "is looked at when a description is written by hand" do
      for entries <- [
            :nope,
            [:nope],
            [%{name: "route", key: nil}],
            [%{name: :if, key: nil}],
            [%{name: :route?, key: nil}],
            [%{name: :route, key: {:name, :float}}],
            [%{name: :route, key: :text}]
          ] do
        assert_raise ArgumentError,
                     "entries: is a list of entries, as the declaration entry makes them",
                     fn -> Ampule.compile("1", %Dialect{entries: entries}) end
      end

      dialect = %Dialect{entries: [%{name: :route, key: {:name, {:text, 9}}, doc: nil}]}
      assert {:ok, program} = Ampule.compile("route \"a\" do\n  1\nend", dialect)
      assert {:done, 1, _run} = Ampule.run(program, entry: {:route, "a"})
    end

    test "is described in the reference" do
      reference = Dialect.reference(Flows)
      [before, rest] = String.split(reference, "## Blocks\n\n", parts: 2)
      [blocks, _after] = String.split(rest, "\n\n## Context", parts: 2)

      refute before =~ "##"

      assert blocks ==
               String.trim_trailing(~S"""
               A script is made of blocks, and the host application starts a run at one of them. Functions and handlers stand beside the blocks.

               ### `main do ... end`

               What a run does when nothing else is said.

               A script has this block once.

               ### `route name do ... end`

               What happens to a call for a kind of number.

               `name` is a text of at most 16 bytes, written out. A script can have many of these blocks, each with another `name`.

               ### `step number do ... end`

               `number` is a whole number from -5 to 5, written out. A script can have many of these blocks, each with another `number`.

               ### `mode time do ... end`

               `time` is :day or :night, written out. A script can have many of these blocks, each with another `time`.

               ### `tag name do ... end`

               `name` is an atom, written out. A script can have many of these blocks, each with another `name`.
               """)

      refute Dialect.reference(%Dialect{}) =~ "## Blocks"
    end

    test "gives the formatter the blocks to write without parentheses" do
      assert Dialect.locals_without_parens(Flows) ==
               [double: 1, ask: 1, main: 1, route: 2, step: 2, mode: 2, tag: 2, on: 2, on: 3]
    end
  end

  describe "a block" do
    test "is where a run starts" do
      assert {:done, 8, _run} = start(:main)
      assert {:done, :weekend, _run} = start({:tag, :weekend})

      assert {:waiting, %{effect: :ask, args: ["who?"]}, run} = start({:route, "internal"})
      assert {:done, {"ada", 2}, _run} = Ampule.resume(run, "ada")
    end

    test "has a key of each kind that is written out" do
      source = ~S"""
      route "a\tb" do
        :text
      end

      route "ünï" do
        :more_text
      end

      step 0 do
        :zero
      end

      step -5 do
        :negative
      end

      mode :day do
        :host_atom
      end

      tag :weekend do
        :atom_of_the_vocabulary
      end

      tag :"two words" do
        :script_atom
      end
      """

      program = program(source)

      assert Program.entries(program) == [
               {:route, "a\tb"},
               {:route, "ünï"},
               {:step, 0},
               {:step, -5},
               {:mode, :day},
               {:tag, :weekend},
               {:tag, %Symbol{name: "two words"}}
             ]

      for {entry, name} <- Enum.zip(Program.entries(program), ~w(text more_text zero negative
            host_atom atom_of_the_vocabulary script_atom)) do
        assert {:done, %Symbol{name: ^name}, _run} =
                 Ampule.run(program, [entry: entry] ++ @context)
      end
    end

    test "sees the functions of the script and the context, and no variable of another block" do
      source = ~S"""
      main do
        y = helper(@level)
        y + 1
      end

      defp helper(n), do: n * 10

      step 1 do
        helper(1)
      end
      """

      assert {:done, 41, _run} = start(:main, source)
      assert {:done, 10, _run} = start({:step, 1}, source)

      assert message("main do\n  y = 1\nend\n\nstep 1 do\n  y\nend") == "undefined variable y"
    end

    test "gives nil when it is empty, and the value of its last statement otherwise" do
      assert {:done, nil, _run} = start(:main, "main do\nend")
      assert {:done, 2, _run} = start(:main, "main do\n  1\n  2\nend")
      assert {:done, 3, _run} = start(:main, "main(do: 3)")
    end

    test "can stand in a script without any other" do
      assert Program.entries(program("def f(), do: 1")) == []
      assert Program.entries(program("")) == []
      assert Program.entries(program("on :stop do\n  1\nend")) == []
    end

    for {source, message, hint} <- [
          {"x = 1",
           "this stands outside of a block, and a script of this dialect has no main flow",
           "what a script does is written inside a block, as in main do ... end"},
          {"main do\n  1\nend\n\n2",
           "this stands outside of a block, and a script of this dialect has no main flow",
           "what a script does is written inside a block, as in main do ... end"},
          {"x = main do\n  1\nend",
           "this stands outside of a block, and a script of this dialect has no main flow",
           "what a script does is written inside a block, as in main do ... end"},
          {"main do\n  1\nend\n\nmain do\n  2\nend", "the block main is written twice", nil},
          {"tag :a do\n  1\nend\n\ntag :a do\n  2\nend", "the block tag :a is written twice",
           nil},
          {~s|route "a" do\n  1\nend\n\nroute "a" do\n  2\nend|,
           ~s|the block route "a" is written twice|, nil},
          {"step 1 do\n  1\nend\n\nstep 1 do\n  2\nend", "the block step 1 is written twice",
           nil},
          {"main \"x\" do\n  1\nend", "a main block has no key",
           "it is written as main do ... end"},
          {"route do\n  1\nend", "a route block has a key, which says which one it is",
           "it is written as route ... do ... end"},
          {~s|route "a", "b" do\n  1\nend|, "a route block has one key", nil},
          {"route \"a\"", "a route block is written with do ... end", nil},
          {"route \"a\" do\n  1\nelse\n  2\nend", "a route block is written with do ... end",
           nil},
          # compile/3 raised for these before version 0.1.0.
          {"main do\n  x -> 1\nend",
           "a main block holds what the script does, and this one holds clauses with ->",
           "clauses with -> stand inside case, cond, with and fn"},
          {"route \"a\" do\n  1 -> 1\n  _ -> 2\nend",
           "a route block holds what the script does, and this one holds clauses with ->",
           "clauses with -> stand inside case, cond, with and fn"},
          {"route name do\n  1\nend",
           "the key of a route block is written out: a text, a whole number or an atom", nil},
          {"route \"a#{"\#{@level}"}\" do\n  1\nend",
           "the key of a route block is written out: a text, a whole number or an atom", nil},
          {"step 1.5 do\n  1\nend",
           "the key of a step block is written out: a text, a whole number or an atom", nil},
          {"step 1 + 1 do\n  1\nend",
           "the key of a step block is written out: a text, a whole number or an atom", nil},
          {"tag nil do\n  1\nend",
           "the key of a tag block is written out: a text, a whole number or an atom", nil},
          {"tag true do\n  1\nend",
           "the key of a tag block is written out: a text, a whole number or an atom", nil},
          {"route \"#{String.duplicate("a", 48)}\" do\n  1\nend",
           "the key of a route block is a text of at most 16 bytes, and this is " <>
             "\"#{String.duplicate("a", 38)}\"... (48 bytes)", nil},
          {"route 5 do\n  1\nend",
           "the key of a route block is a text of at most 16 bytes, and this is 5", nil},
          {"step 9 do\n  1\nend",
           "the key of a step block is a whole number from -5 to 5, and this is 9", nil},
          {"mode :noon do\n  1\nend",
           "the key of a mode block is :day or :night, and this is :noon", nil},
          {"mode \"day\" do\n  1\nend",
           "the key of a mode block is :day or :night, and this is \"day\"", nil},
          {"main do\n  step 1 do\n    1\n  end\nend",
           "a step block stands at the top level of a script, beside its functions", nil},
          {"def f() do\n  main do\n    1\n  end\nend",
           "a main block stands at the top level of a script, beside its functions", nil},
          {"main do\n  step(1)\nend",
           "step is a block of this dialect, and a block cannot be called",
           "what two blocks share goes into a function"},
          {"def f(), do: main()\n\nmain do\n  f()\nend",
           "main is a block of this dialect, and a block cannot be called",
           "what two blocks share goes into a function"},
          {"def main(), do: 1",
           "a function cannot have the name main, which is a block of this dialect", nil},
          {"defp route(a, b), do: a + b",
           "a function cannot have the name route, which is a block of this dialect", nil}
        ] do
      test "is refused as #{inspect(source)}" do
        diagnostic = diagnostic!(unquote(source), dialect: Flows)
        assert {diagnostic.message, diagnostic.hint} == {unquote(message), unquote(hint)}
      end
    end

    test "is no piece of the language in a dialect without entries" do
      assert diagnostic!("main do\n  1\nend").message ==
               "this piece of syntax is not part of the language"

      assert value!("main = 2\nmain + 1") == 3
      assert value!("def main(), do: 4\nmain()") == 4
    end

    test "says where the mistake is" do
      diagnostic = diagnostic!("main do\n  1\nend\n\nstep 9 do\n  2\nend", dialect: Flows)
      assert {diagnostic.line, diagnostic.column} == {5, 6}

      diagnostic = diagnostic!("main do\n  1\nend\n\n  main do\n  2\nend", dialect: Flows)
      assert {diagnostic.line, diagnostic.column} == {5, 3}
    end
  end

  describe "Ampule.Program.entries/1" do
    test "lists the blocks in the order of the script, as run/2 takes them" do
      assert Program.entries(program()) == [
               :main,
               {:route, "internal"},
               {:step, -2},
               {:mode, :night},
               {:tag, :weekend},
               {:tag, %Symbol{name: "holiday"}}
             ]
    end

    test "is empty for a script with a main flow" do
      assert Program.entries(compile!("1 + 2")) == []
    end

    test "is the same for a stored program" do
      program = program()
      assert {:ok, loaded} = Program.load(Program.dump(program), Flows)
      assert Program.entries(loaded) == Program.entries(program)
      assert loaded == program
    end
  end

  describe "Ampule.run/2 with :entry" do
    test "takes each block as entries/1 lists it" do
      program = program()

      endings =
        for entry <- Program.entries(program) do
          case Ampule.run(program, [entry: entry] ++ @context) do
            {:done, value, _run} -> value
            {:waiting, request, _run} -> request.effect
            {:error, error, _run} -> error.reason
          end
        end

      assert endings == [8, :ask, :not_numbers, :not_numbers, :weekend, :result_cannot_leave]
    end

    test "takes the atom of a key in both of its forms" do
      source = "tag :weekend do\n  1\nend\n\ntag :holiday do\n  2\nend"

      assert {:done, 1, _run} = start({:tag, :weekend}, source)
      assert {:done, 1, _run} = start({:tag, %Symbol{name: "weekend"}}, source)
      assert {:done, 2, _run} = start({:tag, %Symbol{name: "holiday"}}, source)
      # The host has this atom, the vocabulary does not: it is the name that counts.
      assert {:done, 2, _run} = start({:tag, :holiday}, source)
    end

    test "raises for a dialect with entries and no entry" do
      assert_raise ArgumentError,
                   "the scripts of this dialect are made of blocks, so a run is started with " <>
                     "the option :entry. This program has :main, {:route, \"internal\"}, " <>
                     "{:step, -2}, {:mode, :night}, {:tag, :weekend} and 1 more",
                   fn -> Ampule.run(program(), @context) end

      assert_raise ArgumentError,
                   "the scripts of this dialect are made of blocks, so a run is started with " <>
                     "the option :entry. This program has no blocks",
                   fn -> Ampule.run(program("def f(), do: 1"), @context) end
    end

    test "raises for a block that the program does not have" do
      program = program("main do\n  1\nend\n\nroute \"a\" do\n  2\nend")

      for {entry, shown} <- [
            {{:route, "b"}, ~S|{:route, "b"}|},
            {:route, ":route"},
            {{:main, 1}, "{:main, 1}"},
            {{:route, nil}, "{:route, nil}"},
            {{:route}, "{:route}"},
            {"main", ~S|"main"|},
            {{"route", "a"}, ~S|{"route", "a"}|},
            {:step, ":step"},
            {{:route, String.duplicate("x", 5_000)},
             ~s|{:route, "#{String.duplicate("x", 60)}" <> ...}|},
            {Enum.to_list(1..1_000), "[1, 2, 3, 4, 5, ...]"}
          ] do
        assert_raise ArgumentError,
                     "this program has no block #{shown}. This program has :main, {:route, \"a\"}",
                     fn -> Ampule.run(program, [entry: entry] ++ @context) end
      end
    end

    test "raises for a dialect without entries" do
      assert_raise ArgumentError,
                   "the scripts of this dialect have a main flow and no blocks, " <>
                     "so a run takes no option :entry",
                   fn -> Ampule.run(compile!("1"), entry: :main) end
    end

    test "is an option of eval/2 as well" do
      source = "main do\n  @level + 1\nend"
      assert Ampule.eval(source, dialect: Flows, entry: :main, context: %{level: 1}) == {:ok, 2}

      assert_raise ArgumentError, ~r/^this program has no block :other\./, fn ->
        Ampule.eval(source, dialect: Flows, entry: :other, context: %{level: 1})
      end
    end

    test "runs a block in calls of a few steps like a main flow" do
      source = ~S"""
      def count(0, total), do: total
      def count(n, total), do: count(n - 1, total + n)

      step 3 do
        [count(50, 0), ask("more?"), count(20, 0)]
      end
      """

      program = program(source)
      whole = Host.drive(Ampule.run(program, [entry: {:step, 3}] ++ @context))
      assert {:done, [1275, "re: more?", 210], run} = whole

      for slices <- [[1], [7, 3], [50]] do
        sliced =
          in_slices(program, slices,
            entry: {:step, 3},
            context: %{level: 4},
            answer: &Host.answer/1
          )

        assert {:done, [1275, "re: more?", 210], sliced_run} = sliced
        assert sliced_run.steps == run.steps
      end
    end
  end

  describe "a report" do
    test "names the block" do
      {:waiting, _request, run} = start({:route, "internal"})

      assert Report.format(Ampule.where(run), source: @source) <> "\n" == ~S"""
             waiting for the host to answer ask/1
                 flows.amp:8:7: in route "internal"
                   |
                 8 |   x = ask("who?")
                   |       ^
             """

      {:error, error, _run} = start({:step, -2})

      assert error.report.at == %{
               file: "flows.amp",
               module: nil,
               line: 13,
               column: 5,
               in: "step -2"
             }
    end

    test "has the block as the first of the calls" do
      {:error, error, _run} = start({:mode, :night})

      assert Report.format(error.report, source: @source) <> "\n" == ~S"""
             ** (script error) arithmetic needs numbers, but this is 3 and nil
                 flows.amp:28:21: in fail/1
                    |
                 28 | defp fail(n), do: n + nil
                    |                     ^
                 called from mode :night, flows.amp:17
                 variables there: n = 3
             """
    end

    test "is at the last statement of the block for a result that cannot leave" do
      {:error, error, _run} = start({:tag, %Symbol{name: "holiday"}})

      assert error.reason == :result_cannot_leave

      assert Report.format(error.report, source: @source) <> "\n" == ~S"""
             ** (script error) the script ends with #Function<fn/0>, and neither a function nor a regular expression can leave a script
                 flows.amp:25:3: in tag :holiday
                    |
                 25 |   fn -> 1 end
                    |   ^
             """

      source = "main do\n  1\nend\n\nstep 2 do\n  x = 1\n  Enum.to_list(1..@level)\nend"
      program = program(source)

      assert {:error, error, _run} =
               Ampule.run(program,
                 entry: {:step, 2},
                 context: %{level: 9},
                 limits: [value_parts: 5]
               )

      assert error.reason == :result_too_large
      assert %{line: 7, in: "step 2"} = error.report.at
    end

    test "shows a long key cut off" do
      dialect = %Dialect{entries: [%{name: :route, key: {:name, {:text, nil}}, doc: nil}]}
      source = "route \"#{String.duplicate("long ", 30)}\" do\n  1 + nil\nend"
      {:ok, program} = Ampule.compile(source, dialect)
      [entry] = Program.entries(program)
      {:error, error, _run} = Ampule.run(program, entry: entry)

      assert error.report.at.in ==
               ~S|route "long long long long long long long lon"... (150 bytes)|
    end
  end

  describe "a stored program with blocks" do
    test "says which entries it needs" do
      assert program().needs.entries ==
               [{"main", false}, {"mode", true}, {"route", true}, {"step", true}, {"tag", true}]

      assert program("def f(), do: 1").needs.entries == []
    end

    test "is refused by a dialect that does not have its entries" do
      stored = Program.dump(program("main do\n  1\nend\n\nroute \"a\" do\n  2\nend"))

      assert Program.load(stored, %Dialect{}) ==
               {:error, {:missing, [{:entry, "main"}, {:entry, "route"}]}}

      # The same name is not the same entry when one has a key and the other has none.
      keyed = %Dialect{
        entries: [
          %{name: :main, key: {:name, {:text, nil}}, doc: nil},
          %{name: :route, key: nil, doc: nil}
        ]
      }

      assert Program.load(stored, keyed) ==
               {:error, {:missing, [{:entry, "main"}, {:entry, "route"}]}}

      fitting = %Dialect{
        entries: [
          %{name: :route, key: {:name, {:text, nil}}, doc: nil},
          %{name: :main, key: nil, doc: nil},
          %{name: :other, key: nil, doc: nil}
        ]
      }

      assert {:ok, loaded} = Program.load(stored, fitting)
      assert Program.entries(loaded) == [:main, {:route, "a"}]
      assert {:done, 2, _run} = Ampule.run(loaded, entry: {:route, "a"})
    end

    test "has a hash that covers the blocks and their keys" do
      hash = fn source -> program(source).hash end
      one = ~s|route "a" do\n  1\nend\n\nroute "b" do\n  2\nend|

      assert hash.(one) == hash.(~s|route "a" do\n  1\nend\nroute("b") do 2 end|)
      refute hash.(one) == hash.(~s|route "a" do\n  1\nend\n\nroute "c" do\n  2\nend|)
      refute hash.(one) == hash.(~s|route "b" do\n  1\nend\n\nroute "a" do\n  2\nend|)
      refute hash.("step 1 do\n  1\nend") == hash.("step 2 do\n  1\nend")
      refute hash.("tag :a do\n  1\nend") == hash.("tag :b do\n  1\nend")
      refute hash.("route \"1\" do\n  1\nend") == hash.("step 1 do\n  1\nend")
    end

    test "is refused when its blocks are not what the compiler makes" do
      stored = Program.dump(program("main do\n  1\nend\n\nroute \"a\" do\n  2\nend"))

      # The hash is no secret: whoever changes the code can make the hash anew.
      forge = fn change ->
        <<"AMPP", 1, _hash::binary-size(32), body::binary>> = stored
        {file, {nodes, functions, layout}, debug, modules} = :erlang.binary_to_term(body)
        code = {nodes, functions, change.(layout)}
        hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
        content = :erlang.term_to_binary({file, code, debug, modules}, minor_version: 2)
        <<"AMPP", 1, hash::binary, content::binary>>
      end

      assert {:ok, _program} = Program.load(forge.(& &1), Flows)

      for {change, why} <- [
            {&put_elem(&1, 3, [{"main", nil, 1}, {"main", nil, 2}]), "a block is there twice"},
            {&put_elem(&1, 3, [{"main", nil, 1}, {"route", "a", 1}]),
             "two blocks or handlers are one function"},
            {&put_elem(&1, 3, [{"main", nil, 0}]),
             "a block or a handler is not a function of the script"},
            {&put_elem(&1, 3, [{"main", 1.5, 1}]),
             "the key of a block is not a text, a whole number or an atom"},
            {&put_elem(&1, 3, [{"main", nil}]), "a block is not a name, a key and a function"},
            {&put_elem(&1, 4, [{"stop", 1}, {"stop", 2}]), "an event has two handlers"},
            {&put_elem(&1, 4, [{"stop", 1}]), "two blocks or handlers are one function"}
          ] do
        assert Program.load(forge.(change), Flows) == {:error, {:damaged, why}}
      end
    end
  end

  describe "a call in a block" do
    test "leaves its mark on the stack, also as the last thing the block does" do
      source = "main do\n  fail(1)\nend\n\ndefp fail(n), do: n + nil"
      {:error, error, _run} = start(:main, source)

      assert [%{in: "main", line: 2}] = error.report.stack
    end
  end
end
