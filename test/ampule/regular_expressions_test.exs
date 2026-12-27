defmodule Ampule.RegularExpressionsTest do
  @moduledoc false
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Program
  alias Ampule.Test.Toolbox

  @regex %Dialect{features: Dialect.features()}

  # The same with room for a search in a megabyte of text.
  @long_run %{@regex | limits: Limits.new(run_steps: 100_000_000)}

  defp value(source, opts \\ []), do: value!(source, Keyword.merge([dialect: @regex], opts))

  defp message(source, opts \\ []),
    do: error!(source, Keyword.merge([dialect: @regex], opts)).message

  defp refused(source, dialect \\ @regex) do
    diagnostic = diagnostic!(source, dialect: dialect)
    {diagnostic.line, diagnostic.column, diagnostic.message}
  end

  describe "~r" do
    test "writes a regular expression, with any delimiter that Elixir has" do
      assert value(~S'inspect(~r/a+b/i)') == "~r/a+b/i"
      assert value(~S'inspect(~r|a/b|)') == ~S'~r/a\/b/'
      assert value(~S'inspect(~r"a+"u)') == "~r/a+/u"
      assert value(~S'inspect(~r(a[bc]))') == "~r/a[bc]/"
      assert value(~S'inspect(~r{a+}x)') == "~r/a+/x"
      assert value(~S'inspect(~r<a[0-9]>)') == "~r/a[0-9]/"
      assert value(~S'Regex.source(~r/\//)') == "/"
      assert value(~s'x = ~r"""\n  a+\n  b\n  """x\ninspect(x)') == ~S'~r/a+\nb\n/x'
    end

    test "is refused with a place in the pattern when the pattern is not one" do
      assert refused(~S'x = ~r/(ab)\1/') ==
               {1, 12, "asking for what a group matched, as in \\1, is not supported"}

      assert refused(~S'x = ~r/a(?=b)/') == {1, 9, "looking ahead is not supported"}
      assert refused(~s'y = 1\nx = ~r/ab\\/c(/') == {2, 13, "this ( has no )"}
      assert refused(~s'x = ~r"""\n  ab\n  c(d\n  """x') == {3, 4, "this ( has no )"}
      assert refused(~S'x = ~r{a(?<n>b)(?<n>c)}') == {1, 16, "two groups have the name n"}
      assert refused(~S'x = ~r/é語(/u') == {1, 10, "this ( has no )"}
    end

    test "is refused at the sigil for what has no place in the pattern" do
      assert refused(~S'x = ~r/abc/q') == {1, 5, "the modifier q is not supported"}
      assert refused(~S'x = ~r/abc/ii') == {1, 5, "the modifier i is written twice"}

      assert refused(~S'x = ~r/(a{1000}){1000}/') ==
               {1, 5, "this pattern needs 1,002,003 instructions, and the limit is 5,000"}

      long = "x = ~r/" <> String.duplicate("a", 257) <> "/"

      assert refused(long) ==
               {1, 5, "a pattern is 256 bytes long at the most, and this one has 257"}
    end

    test "cannot be put together from pieces" do
      assert refused(~S'x = ~r/#{1}/') ==
               {1, 5, "a pattern is written out: ~r cannot have \#{} in it"}

      assert refused(~S'x = ~r/a#{"b"}c/i') ==
               {1, 5, "a pattern is written out: ~r cannot have \#{} in it"}

      assert refused(~S'Regex.compile("a")') ==
               {1, 7, "Regex.compile/1 is not a function of the library"}

      assert refused(~S'Regex.compile!("a")') ==
               {1, 7, "Regex.compile!/1 is not a function of the library"}

      assert refused(~S'~R/a/') == {1, 1, "this piece of syntax is not part of the language"}
    end

    test "all the patterns of a script together have a limit" do
      # Four of these are 16,012 instructions, and five are 20,015.
      one = fn letter -> "Regex.match?(~r/(?:#{letter}{1000}){4}b/, \"\")" end
      four = Enum.map_join(~w(a b c d), "\n", one)
      assert %Program{} = compile!(four, dialect: @regex)

      assert {5, 14, "the patterns of this script are too large together: " <> rest} =
               refused(four <> "\n" <> one.("e"))

      assert rest == "they need more than 20000 instructions"

      # The same pattern twice is one pattern.
      same = Enum.map_join(1..8, "\n", fn _ -> one.("a") end)
      assert %Program{} = compile!(same, dialect: @regex)
    end
  end

  describe "a regular expression" do
    test "is a value that can be kept, handed on and compared" do
      assert value(~S'%{a: ~r/a/}.a |> Regex.source()') == "a"
      assert value(~S'[~r/a/, ~r/b/] |> Enum.map(&Regex.source/1)') == ["a", "b"]

      assert value(~S'f = fn r -> Regex.match?(r, "abc") end; {f.(~r/b/), f.(~r/x/)}') ==
               {true, false}

      assert value(~S'~r/a/ == ~r/a/')
      assert value(~S'~r/a/ === ~r/a/')
      assert value(~S'~r|a| == ~r/a/')
      refute value(~S'~r/a/ == ~r/a/i')
      refute value(~S'~r/a/im == ~r/a/mi')
      refute value(~S'~r/a/ == "a"')
      assert value(~S'~r/a/ in [~r/b/, ~r/a/]')

      # It is not written in a guard.
      assert refused(~S'case ~r/a/ do x when x == ~r/a/ -> 1; _ -> 2 end') ==
               {1, 27, "this cannot stand in a guard"}
    end

    test "is none of the other kinds of value, and nothing looks inside it" do
      kinds = ~w(is_binary is_tuple is_list is_function is_atom is_map is_struct is_number is_nil)

      for kind <- kinds do
        refute value("#{kind}(~r/a/)"), kind
      end

      assert message(~S'r = ~r/a/; r.source') == "~r/a/ is not a map, so it has no key :source"

      assert message(~S'%{source: s} = ~r/a/; s') ==
               "the pattern on the left does not match ~r/a/"

      assert message(~S'Map.get(~r/a/, :source)') ==
               "Map.get needs a map as its first argument, but this is ~r/a/"

      assert message(~S'tuple_size(~r/a/)') =~ "but this is ~r/a/"

      assert message(~S'to_string(~r/a/)') ==
               "to_string needs a text, a number or an atom, but this is ~r/a/"

      assert message(~S'"#{~r/a/}"') == "~r/a/ cannot be put into a text with \#{}"

      assert message(~S'%{~r/a/ => 1}') ==
               "a key of a map is a number, an atom or a text of 1024 bytes at the most, but this is ~r/a/"

      assert message(~S'~r/a/ < ~r/b/') ==
               "only two numbers or two pieces of text can be ordered, but this is ~r/a/ and ~r/b/"

      assert refused(~S'%Regex{} = ~r/a/') == {1, 1, "struct Regex is not part of this dialect"}
    end

    test "cannot leave a script" do
      assert message(~S'~r/a/') ==
               "the script ends with ~r/a/, and neither a function nor a regular expression can leave a script"

      assert message(~S'{:ok, [~r/a/i]}') ==
               "the script ends with {:ok, [~r/a/i]}, and neither a function nor a regular expression can leave a script"
    end

    test "cannot go to a command or to the host" do
      dialect = %{Toolbox.__dialect__() | features: Dialect.features()}
      context = Toolbox.context()

      assert error!(~S'add(~r/a/, 1)', dialect: dialect, context: context).message =~
               "regular expression"

      assert error!(~S'ask(~r/a/)', dialect: dialect, context: context).message =~
               "regular expression"

      assert error!(~S'notify(@user, [~r/a/])', dialect: dialect, context: context).message =~
               "regular expression"
    end

    test "cannot come into a script" do
      pattern = %Pattern{source: "a", modifiers: ""}
      dialect = %{@regex | context: [given: :any]}
      program = compile!("is_binary(@given)", dialect: dialect)
      assert {:error, error, _run} = Ampule.run(program, context: %{given: pattern})

      assert error.message ==
               "the run cannot start: @given cannot be handed to a script: " <>
                 "it holds a struct Ampule.Pattern, which the dialect does not expose"
    end

    test "is shown as it is written" do
      assert value(~S'inspect([~r/a\nb/x, ~r/é/u])') == ~S'[~r/a\nb/x, ~r/é/u]'
      assert message(~S'raise ~r/a/') == "raise needs a text, but this is ~r/a/"
      pattern = %Pattern{source: "a/b", modifiers: "i"}
      assert inspect(pattern) == ~S'#Ampule.Pattern<~r/a\/b/i>'
      {:ok, compiled} = Pattern.compile("a/b", "i")
      assert inspect(compiled) == ~S'#Ampule.Pattern.Compiled<~r/a\/b/i>'
    end
  end

  describe "=~" do
    test "says whether a regular expression matches somewhere in a text" do
      assert value(~S'"+31201234567" =~ ~r/^\+31(\d{2})(\d+)$/')
      refute value(~S'"+32201234567" =~ ~r/^\+31/')
      assert value(~S'x = "abc"; r = ~r/B/i; x =~ r')

      assert value(~S'if "a1" =~ ~r/\d/, do: :digits, else: :none') == %Ampule.Symbol{
               name: "digits"
             }
    end

    test "says whether a text is in a text" do
      assert value(~S'"abc" =~ "b"')
      assert value(~S'"abc" =~ ""')
      refute value(~S'"abc" =~ "x"')
    end

    test "needs a text on its left and a regular expression or a text on its right" do
      assert message(~S'1 =~ ~r/a/') == "=~ needs a text on its left, but this is 1"

      assert message(~S'"a" =~ 1') ==
               "=~ needs a regular expression or a text on its right, but this is 1"

      assert message(~S'~r/a/ =~ "a"') == "=~ needs a text on its left, but this is ~r/a/"
    end

    test "cannot stand in a guard" do
      assert refused(~S'case "x" do v when v =~ ~r/x/ -> 1; _ -> 2 end') ==
               {1, 22, "this cannot stand in a guard"}
    end

    test "points at itself in a trace" do
      error = error!(~s'x = 1\nx =~ ~r/a/', dialect: @regex)
      assert {error.report.at.line, error.report.at.column} == {2, 3}
    end
  end

  describe "the functions of String" do
    test "take a regular expression where Elixir's take one" do
      assert value(~S'String.split("a1b22c", ~r/\d+/)') == ["a", "b", "c"]
      assert value(~S'String.split("a1b22c", ~r/\d+/, parts: 2)') == ["a", "b22c"]
      assert value(~S'String.split("1a1b22c", ~r/\d+/, trim: true)') == ["a", "b", "c"]
      assert value(~S'String.replace("a-b-c", ~r/-/, "+")') == "a+b+c"

      assert value(~S'String.replace("ann@home", ~r/(\w+)@(\w+)/, "\\2 has \\1")') ==
               "home has ann"

      assert value(~S'String.replace("a1b22", ~r/\d/, fn d -> d <> d end)') == "a11b2222"
      assert value(~S'String.match?("abc", ~r/b/)')
      refute value(~S'String.match?("abc", ~r/x/)')
      assert value(~S'"a-b" |> String.split(~r/-/) |> Enum.map(&String.upcase/1)') == ["A", "B"]
      assert value(~S'Enum.filter(["a1", "b"], &String.match?(&1, ~r/\d/))') == ["a1"]
      assert value(~S'f = &String.match?/2; f.("a", ~r/a/)')
    end

    test "say their own name when they are called with something else" do
      assert message(~S'String.split("a1b", ~r/\d+/, parts: 0)') ==
               "String.split needs the options trim: true and parts: 2 as its third argument, but this is [parts: 0]"

      assert message(~S'String.replace("a-b", ~r/-/, 1)') ==
               "String.replace needs a text or a function with one to eight parameters as its replacement, but this is 1"

      assert message(~S'String.replace(1, ~r/-/, "")') ==
               "String.replace needs a text as its first argument, but this is 1"

      assert message(~S'String.split(1, ~r/a/)') ==
               "String.split needs a text as its first argument, but this is 1"

      assert message(~S'String.match?("abc", "b")') ==
               ~S'String.match? needs a regular expression as its second argument, but this is "b"'

      assert message(~S'String.match?(1, ~r/b/)') ==
               "String.match? needs a text as its first argument, but this is 1"
    end

    test "work as before with a pattern that is a text, in a dialect without regular expressions too" do
      for dialect <- [%Dialect{}, @regex] do
        assert value!(~S'String.split("a,b", ",")', dialect: dialect) == ["a", "b"]
        assert value!(~S'String.split(" a  b ")', dialect: dialect) == ["a", "b"]

        assert value!(~S'String.split("a,b;c", [",", ";"], parts: 2)', dialect: dialect) == [
                 "a",
                 "b;c"
               ]

        assert value!(~S'String.replace("a-b", "-", "+")', dialect: dialect) == "a+b"

        assert error!(~S'String.replace("a-b", "-", fn x -> x end)', dialect: dialect).message ==
                 "String.replace needs a text as its third argument, but this is #Function<fn/1>"

        assert error!(~S'String.split("a", 1)', dialect: dialect).message =~ "String.split needs"
      end
    end
  end

  describe "the limits of a call" do
    test "what one call gives holds no more text than a value can have" do
      # Three groups that each took the whole text.
      script = ~S'Regex.run(~r/(((a*)))/, String.duplicate("a", 300_000)) |> length()'

      assert message(script, dialect: @long_run) ==
               "what Regex.run gives would hold 1200000 bytes of text, and what one call gives can hold 1048576 at most"

      script =
        ~S'Regex.scan(~r/(((a+)))b/, String.duplicate(String.duplicate("a", 99) <> "b", 3_000)) |> length()'

      assert message(script, dialect: @long_run) ==
               "what Regex.scan gives would hold 1191000 bytes of text, and what one call gives can hold 1048576 at most"

      script = ~S'Regex.run(~r/(a*)/, String.duplicate("a", 500_000)) |> length()'
      assert value(script, dialect: @long_run) == 2
    end

    test "one call finds no more matches than a list that one call makes has elements" do
      for call <- [
            "Regex.scan(~r//, text)",
            "Regex.split(~r//, text)",
            ~S'Regex.replace(~r//, text, "-")'
          ] do
        "Regex." <> name = hd(String.split(call, "("))
        script = "text = String.duplicate(\"a\", 70_000)\n" <> call

        assert message(script, dialect: @long_run) ==
                 "Regex.#{name} makes or copies 65536 elements at most in one call, and this would be more"
      end

      # What Regex.scan/2 gives is a list for every match and a text for every
      # group in it: these are the elements that it makes.
      scan = fn count -> "Regex.scan(~r/a/, String.duplicate(\"a\", #{count})) |> length()" end
      assert value(scan.(32_000), dialect: @long_run) == 32_000

      assert message(scan.(33_000), dialect: @long_run) ==
               "Regex.scan makes or copies 65536 elements at most in one call, and this would be more"

      split = ~S'Regex.split(~r/,/, String.duplicate("a,", 60_000)) |> length()'
      assert value(split, dialect: @long_run) == 60_001
    end

    test "a text that is put together is no longer than a value can be" do
      assert message(~S'Regex.replace(~r/a/, "aaa", fn x -> String.duplicate(x, 600_000) end)') ==
               "this text would have 1800000 bytes, and a value can have 1048576 at most"

      script = ~S'Regex.replace(~r/a/, String.duplicate("a", 60_000), String.duplicate("b", 20))'

      assert message(script, dialect: @long_run) ==
               "this text would have 1200000 bytes, and a value can have 1048576 at most"

      script = ~S'Regex.replace(~r/(a+)/, String.duplicate("a", 600_000), "\\1\\1")'

      assert message(script, dialect: @long_run) ==
               "this text would have 1200000 bytes, and a value can have 1048576 at most"
    end

    test "a pattern with the modifier u needs a text that is made of characters" do
      assert message(~S'Regex.run(~r/é+/u, <<255>>)') ==
               "Regex.run needs a text of valid UTF-8 for a regular expression with the modifier u, but this is <<255>>"

      assert message(~S'<<255>> =~ ~r/é+/u') ==
               "=~ needs a text of valid UTF-8 for a regular expression with the modifier u, but this is <<255>>"

      assert value(~S'Regex.run(~r/./, <<255>>)') == [<<255>>]
    end
  end

  describe "a long search" do
    @long ~S'{Regex.match?(~r/(a|b)*c/, String.duplicate("ab", 200_000)), Regex.run(~r/b+$/, String.duplicate("ab", 100_000) <> "bb")}'

    test "pauses when the steps of a run are used up, and goes on" do
      program = compile!(@long, dialect: @long_run)
      assert {:paused, :slice, run} = Ampule.run(program, steps: 100_000)
      # A piece of a search is one step of a run, and costs what it did.
      assert run.steps in 100_000..120_000
      assert {:done, {false, ["bbb"]}, done} = Ampule.continue(run)
      assert {:done, {false, ["bbb"]}, at_once} = Ampule.run(program)
      assert done.steps == at_once.steps
      assert done.steps > 2_000_000

      # With the steps that a run has by default, it pauses for good.
      assert {:paused, :budget, run} = Ampule.run(compile!(@long, dialect: @regex))
      assert run.steps in 1_000_000..1_020_000
    end

    test "can be stored in the middle and goes on from what was stored" do
      program = compile!(@long, dialect: @long_run)
      assert {:done, expected, at_once} = Ampule.run(program)
      {outcome, stops} = stored_at_every_stop(Ampule.run(program, steps: 150_000), program, 0)
      assert {:done, ^expected, run} = outcome
      assert stops > 10
      assert run.steps == at_once.steps
    end

    defp stored_at_every_stop({:paused, :slice, run}, program, stops) do
      # The text is in the snapshot once: one function holds it while the
      # search goes on.
      assert {:ok, snapshot} = Ampule.dump(run)
      assert byte_size(snapshot) < 410_000
      assert {:ok, loaded} = Ampule.load(snapshot, program)
      assert loaded == run
      stored_at_every_stop(Ampule.continue(loaded, steps: 150_000), program, stops + 1)
    end

    defp stored_at_every_stop(outcome, _program, stops), do: {outcome, stops}

    test "costs what the matcher did, whatever the pattern and the text" do
      # The patterns that take an engine which goes back longer than anything.
      for source <- ["^(a+)+$", "(a|aa)+$", "(a?){20}a{20}b"] do
        script = "Regex.match?(~r/#{source}/, String.duplicate(\"a\", 5_000) <> \"!\")"
        program = compile!(script, dialect: @long_run)
        {micros, outcome} = :timer.tc(fn -> Ampule.run(program) end)
        assert {:done, false, run} = outcome
        assert run.steps < 2_000_000, source
        assert micros < 2_000_000, source
      end
    end
  end

  describe "a dialect" do
    test "has no regular expressions unless it switches them on" do
      assert refused(~S'"a" =~ ~r/a/', %Dialect{}) == {1, 5, "=~ is switched off in this dialect"}
      assert refused(~S'x = ~r/a/', %Dialect{}) == {1, 5, "~r is switched off in this dialect"}

      assert refused(~S'Regex.run(1, 2)', %Dialect{}) ==
               {1, 7, "the module Regex is switched off in this dialect"}

      assert refused(~S'&Regex.run/2', %Dialect{}) ==
               {1, 1, "the module Regex is switched off in this dialect"}

      assert diagnostic!(~S'Regex.run(1, 2)').hint ==
               "it works on the patterns that ~r writes, which are switched off as well"
    end

    test "can have them without the module Regex" do
      narrow = %Dialect{features: Dialect.features(), library: ["String"]}
      assert value!(~S'"a" =~ ~r/a/', dialect: narrow)
      assert value!(~S'String.split("a1b", ~r/\d/)', dialect: narrow) == ["a", "b"]
      assert value!(~S'String.match?("a", ~r/a/)', dialect: narrow)
      assert value!(~S'String.replace("a", ~r/a/, "b")', dialect: narrow) == "b"

      assert refused(~S'Regex.run(~r/a/, "a")', narrow) ==
               {1, 7, "the module Regex of the library is switched off in this dialect"}
    end

    test "says in its reference what it has" do
      defmodule WithRegex do
        use Ampule.Dialect, features: [:regex]
      end

      defmodule WithoutRegex do
        use Ampule.Dialect
      end

      assert Dialect.reference(WithRegex) =~ "the module `Regex`"
      assert Dialect.reference(WithRegex) =~ "`Enum`, `Regex`."
      assert Dialect.reference(WithoutRegex) =~ "Switched off: `~r`, `=~` and the module `Regex`"
      refute Dialect.reference(WithoutRegex) =~ "`Enum`, `Regex`"
    end
  end

  describe "what a program needs" do
    test "has the feature for ~r, for =~ and for the functions of Regex" do
      needs = fn source -> compile!(source, dialect: @regex).needs end
      assert needs.(~S'"a" =~ ~r/a/').features == [:regex]
      assert needs.(~S'"a" =~ ~r/a/').library == []
      assert needs.(~S'"a" =~ "a"').features == [:regex]
      assert needs.(~S'x = ~r/a/; 1').features == [:regex]
      assert needs.(~S'Regex.run(~r/a/, "a")').library == ["Regex"]
      assert needs.(~S'String.match?("a", ~r/a/)').library == ["String"]
      # The functions of String lead to those of Regex, and need nothing for it.
      assert needs.(~S'String.split("a,b", ",")').features == []
      assert needs.(~S'String.split("a,b", ",")').library == ["String"]
    end

    test "is what a dialect is asked for when a stored program is loaded" do
      program = compile!(~S'Regex.replace(~r/\d/, "a1", "#")', dialect: @regex)
      stored = Program.dump(program)
      assert {:ok, loaded} = Program.load(stored, @regex)
      assert loaded == program
      assert {:done, "a#", _run} = Ampule.run(loaded)
      assert Program.load(stored, %Dialect{}) == {:error, {:missing, [feature: :regex]}}

      assert Program.load(stored, %{@regex | library: ["String"]}) ==
               {:error, {:missing, [library: "Regex"]}}
    end
  end

  describe "Ampule.eval/2" do
    test "has regular expressions with enable:" do
      assert Ampule.eval(~S'"a" =~ ~r/a/', enable: [:regex]) == {:ok, true}
      assert {:error, [%Ampule.Diagnostic{}]} = Ampule.eval(~S'"a" =~ ~r/a/')
      assert Ampule.eval(~S'<<1, 2>> == <<1, 2>>', enable: [:bits]) == {:ok, true}
    end

    test "says what is wrong with what it is given" do
      assert_raise ArgumentError, ~r/:regexp is not a feature/, fn ->
        Ampule.eval("1", enable: [:regexp])
      end

      assert_raise ArgumentError, ~r/enable/, fn -> Ampule.eval("1", enable: :regex) end

      assert_raise ArgumentError, ~r/dialect/, fn ->
        Ampule.eval("1", enable: [:regex], dialect: %Dialect{})
      end
    end
  end

  describe "what was stored and then changed" do
    # A stored program with other code and the hash of that code, and a stored
    # run with another state, as somebody could make them who can write where
    # the host keeps them.
    defp forged_program(program, change) do
      <<"AMPP", 1, _hash::binary-size(32), body::binary>> = Program.dump(program)
      {file, code, debug, modules} = :erlang.binary_to_term(body)
      code = change.(code)
      hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
      content = :erlang.term_to_binary({file, code, debug, modules}, minor_version: 2)
      <<"AMPP", 1, hash::binary, content::binary>>
    end

    defp forged_run(run, change) do
      {:ok, <<"AMPR", 1, 0, hash::binary-size(32), body::binary>>} = Ampule.dump(run)
      state = rewritten(:erlang.binary_to_term(body), change)
      <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>
    end

    # A term with other parts where a function gives one.
    defp rewritten(term, change) do
      case change.(term) do
        {:new, new} -> new
        :keep when is_list(term) -> Enum.map(term, &rewritten(&1, change))
        :keep when is_tuple(term) -> rewritten_tuple(term, change)
        :keep -> term
      end
    end

    defp rewritten_tuple(tuple, change),
      do: tuple |> Tuple.to_list() |> Enum.map(&rewritten(&1, change)) |> List.to_tuple()

    defp with_pattern({nodes, functions, layout}, new) do
      at = Enum.find_index(Tuple.to_list(nodes), &match?({:regex, _source, _modifiers}, &1))
      {put_elem(nodes, at, new), functions, layout}
    end

    test "a program with a pattern that is none is refused" do
      program = compile!(~S'Regex.run(~r/(a|b)*c/, "abc")', dialect: @regex)
      pattern = %Pattern{source: "a", modifiers: ""}

      for {node, message} <- [
            {{:regex, "(", ""}, "it has a pattern that Ampule cannot work with"},
            {{:regex, "a", "q"}, "it has a pattern that Ampule cannot work with"},
            {{:regex, "a\\1", ""}, "it has a pattern that Ampule cannot work with"},
            {{:regex, String.duplicate("a", 300), ""},
             "it has a pattern that Ampule cannot work with"},
            {{:regex, "(a{1000}){1000}", ""}, "it has a pattern that Ampule cannot work with"},
            {{:regex, :a, ""}, "a pattern is not a text with its modifiers"},
            {{:regex, "a", nil}, "a pattern is not a text with its modifiers"},
            {{:regex, "a"}, "it has something that is not a node"},
            {{:lit, pattern}, "a value that is written out is not a number or a text"}
          ] do
        stored = forged_program(program, &with_pattern(&1, node))
        assert Program.load(stored, @regex) == {:error, {:damaged, message}}, inspect(node)
      end

      # Another pattern is another program.
      stored = forged_program(program, &with_pattern(&1, {:regex, "b", "i"}))
      assert {:ok, loaded} = Program.load(stored, @regex)
      assert {:done, ["b"], _run} = Ampule.run(loaded)
    end

    test "a program whose patterns are too large together is refused" do
      # Five patterns of 3,903 instructions each, and then one of them larger.
      one = fn letter -> "Regex.match?(~r/(?:#{letter}{975}){4}b/, \"\")" end
      program = compile!(Enum.map_join(~w(a b c d e), "\n", one), dialect: @regex)
      assert {:ok, _program} = Program.load(Program.dump(program), @regex)

      stored = forged_program(program, &with_pattern(&1, {:regex, "(?:a{999}){4}b{990}", ""}))

      assert Program.load(stored, @regex) ==
               {:error, {:damaged, "its patterns are too large together"}}
    end

    @search ~S'Regex.run(~r/(a|b)*c/, String.duplicate("ab", 10000) <> "c")'

    test "a run with a regular expression that its program has not is refused" do
      program = compile!(@search, dialect: @regex)
      assert {:paused, :slice, run} = Ampule.run(program, steps: 20_000)

      for other <- [{:x, "zzz", ""}, {:x, "(a|b)*c", "i"}, {:x, 1, 2}] do
        stored =
          forged_run(run, fn
            {:x, _source, _modifiers} -> {:new, other}
            _other -> :keep
          end)

        assert Ampule.load(stored, program) ==
                 {:error, {:damaged, "a regular expression is not one that the program has"}}
      end
    end

    @optional ~S'Regex.run(~r/(x)?(?:a|b)*c/, String.duplicate("ab", 10000) <> "c")'

    test "a run whose search stands somewhere else ends with an error or with a match in the text" do
      program = compile!(@optional, dialect: @regex)
      assert {:paused, :slice, run} = Ampule.run(program, steps: 20_000)
      # A group at the end that took nothing is left out, as in Elixir.
      assert {:done, [whole], _run} = Ampule.continue(run)
      assert byte_size(whole) == 20_001

      # The threads of the matcher, each at an instruction with the places of
      # its groups, are in the state as {:t, [instruction, {:t, places}]}.
      thread = fn change ->
        fn
          {:t, [at, {:t, [_, _, _, _] = places}]} when is_integer(at) ->
            {:new, change.(at, places)}

          _other ->
            :keep
        end
      end

      outcome = fn change ->
        assert {:ok, loaded} = Ampule.load(forged_run(run, change), program)
        Ampule.continue(loaded)
      end

      damaged = [
        # Threads that the matcher could not have: it says so at once.
        thread.(fn _at, places -> {:t, [99, {:t, places}]} end),
        thread.(fn _at, places -> {:t, [-1, {:t, places}]} end),
        thread.(fn at, _places -> {:t, [at, {:t, [0, 1]}]} end),
        thread.(fn at, _places -> {:t, [at, 7]} end),
        thread.(fn at, _places -> {:t, [at, {:t, [900_000, -1, -1, -1]}]} end),
        # Places for a group that are not in the text: it says so when the
        # match is found that has them.
        thread.(fn at, _places -> {:t, [at, {:t, [0, -1, 5, 900_000]}]} end),
        thread.(fn at, _places -> {:t, [at, {:t, [0, -1, 9, 3]}]} end),
        thread.(fn at, _places -> {:t, [at, {:t, [0, -1, "a", nil]}]} end)
      ]

      for change <- damaged do
        assert {:error, error, _run} = outcome.(change)
        assert error.reason == :bad_argument
        assert error.message =~ "Ampule.regex_first needs other arguments than these"
      end

      # Places that could be those of a group give a match that is in the text.
      in_text = thread.(fn at, _places -> {:t, [at, {:t, [0, -1, 2, 5]}]} end)
      assert {:done, [^whole, "aba"], _run} = outcome.(in_text)

      # And so does a match that the search could have found before.
      found = fn
        {:t, [place, nil, threads]} when is_integer(place) and is_list(threads) ->
          {:new, {:t, [place, {:t, [0, 5, 0, 1]}, []]}}

        _other ->
          :keep
      end

      assert {:done, ["ababa", "a"], _run} = outcome.(found)
    end
  end
end
