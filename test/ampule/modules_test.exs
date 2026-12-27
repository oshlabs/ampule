defmodule Ampule.ModulesTest do
  use ExUnit.Case, async: true

  import Ampule.Test.Script, only: [compile!: 2, diagnostic!: 2]

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Modules
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Test.Blocks
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  # The script modules that a host keeps, by name.
  @routing ~S"""
  defmodule Routing do
    import Numbers

    def target(number) do
      case without_country(number) do
        "020" <> _rest -> "amsterdam"
        _ -> "elsewhere"
      end
    end

    def weight(candidate, load), do: candidate.priority * 10 + load

    def better(a, b, load) do
      first = weight(a, load)
      if first > weight(b, load), do: a, else: b
    end

    defp hidden, do: 42
  end
  """

  # A module for the dialect of the toolbox, which has the effect ask/1.
  @desk ~S"""
  defmodule Desk do
    import Routing

    def confirmed(number) do
      answer = ask("route " <> Numbers.without_country(number) <> "?")
      {target(number), answer}
    end
  end
  """

  @numbers ~S"""
  defmodule Numbers do
    def without_country("+31" <> rest), do: "0" <> rest
    def without_country(other), do: other

    def twice(n), do: n * factor()

    defp factor, do: 2
  end
  """

  @modules %{"Routing" => @routing, "Numbers" => @numbers}
  @with_desk Map.put(@modules, "Desk", @desk)

  defp loader(modules \\ @modules), do: &Map.fetch(modules, &1)

  # A loader that names the file of every module, as a host does that keeps
  # them as files.
  defp files(modules \\ @modules) do
    fn name ->
      with {:ok, text} <- Map.fetch(modules, name),
           do: {:ok, text, file: String.downcase(name) <> ".amp"}
    end
  end

  # A loader that tells the test what it was asked.
  defp telling(modules \\ @modules) do
    test = self()

    fn name ->
      send(test, {:asked, name})
      Map.fetch(modules, name)
    end
  end

  defp asked do
    receive do
      {:asked, name} -> [name | asked()]
    after
      0 -> []
    end
  end

  defp value!(source, opts \\ []) do
    {run, opts} = Keyword.pop(opts, :run, [])
    opts = Keyword.put_new(opts, :loader, loader())

    case source |> compile!(opts) |> Ampule.run(run) do
      {:done, value, _run} -> value
      other -> flunk("expected a result, got: " <> inspect(elem(other, 0)))
    end
  end

  defp message(source, opts \\ []) do
    diagnostic = diagnostic!(source, Keyword.put_new(opts, :loader, loader()))

    if diagnostic.hint,
      do: diagnostic.message <> ", " <> diagnostic.hint,
      else: diagnostic.message
  end

  describe "a script uses a module" do
    test "with import, and calls its functions as its own" do
      assert value!(~s|import Routing\ntarget("+31201234567")|) == "amsterdam"

      assert value!(~s|import Routing\nimport Numbers\n{target("010"), twice(21)}|) ==
               {"elsewhere", 42}
    end

    test "by the name of the module, without import" do
      assert value!(~s|Routing.target("0201234567")|) == "amsterdam"
      assert value!(~s|Numbers.twice(4) + Numbers.twice 1|) == 10
      assert value!(~s|"+3120" \|> Numbers.without_country() \|> Routing.target()|) == "amsterdam"
    end

    test "with a function value of a function of a module" do
      assert value!(~s|Enum.map(["020", "010"], &Routing.target/1)|) == ["amsterdam", "elsewhere"]
      assert value!(~s|import Numbers\nEnum.map([1, 2], &twice/1)|) == [2, 4]
      assert value!(~s|f = &Numbers.twice/1\ng = &Numbers.twice/1\n{f.(1), g.(2)}|) == {2, 4}
    end

    test "from its own functions, its blocks and its handlers" do
      source = ~S"""
      import Numbers

      def local(n), do: twice(n) + Numbers.twice(n)

      local(5)
      """

      assert value!(source) == 20

      blocks = %Dialect{entries: [%{name: :route, key: {:name, {:text, 64}}, doc: nil}]}
      source = ~s|import Routing\n\nroute "a" do\n  target("020")\nend|
      program = compile!(source, dialect: blocks, loader: loader())
      assert {:done, "amsterdam", _run} = Ampule.run(program, entry: {:route, "a"})
    end

    test "and import can stand anywhere at the top level, and twice" do
      assert value!(~s|x = Numbers.twice(1)\nimport Numbers\nimport Numbers\ntwice(x)|) == 4
    end

    test "with a name of several parts" do
      modules = %{"Billing.Rates" => "defmodule Billing.Rates do\n  def vat, do: 21\nend"}

      assert value!("import Billing.Rates\nvat() + Billing.Rates.vat()", loader: loader(modules)) ==
               42
    end

    test "and a module without functions is a module" do
      modules = %{
        "Empty" => "defmodule Empty do\nend",
        "One" => "defmodule One, do: def(f, do: 1)"
      }

      assert value!("import Empty\nimport One\nf()", loader: loader(modules)) == 1
    end
  end

  describe "a module" do
    test "uses other modules, which use others, and each is fetched once" do
      assert value!(~s|Routing.target("+31201")|, loader: telling()) == "amsterdam"
      assert asked() == ["Routing", "Numbers"]

      assert value!(~s|Numbers.twice(1)\nRouting.target("1")\nimport Numbers|, loader: telling()) ==
               "elsewhere"

      assert asked() == ["Numbers", "Routing"]
    end

    test "can use a module that uses it" do
      modules = %{
        "Even" => ~S"""
        defmodule Even do
          import Odd

          def even?(0), do: true
          def even?(n), do: odd?(n - 1)
        end
        """,
        "Odd" => ~S"""
        defmodule Odd do
          def odd?(0), do: false
          def odd?(n), do: Even.even?(n - 1)
        end
        """
      }

      assert value!("{Even.even?(10), Odd.odd?(10)}", loader: loader(modules)) == {true, false}

      # The calls between the two are in tail position: they take no depth.
      assert value!("Even.even?(50_001)", loader: loader(modules)) == false
    end

    test "sees its own functions and those that it imports, and not those of the script" do
      modules = %{"Uses" => "defmodule Uses do\n  def f(n), do: helper(n)\nend"}

      diagnostic =
        diagnostic!("def helper(n), do: n\nUses.f(1)", loader: files(modules), file: "main.amp")

      assert diagnostic.message == "undefined function helper/1"
      assert {diagnostic.module, diagnostic.file} == {"Uses", "uses.amp"}
      assert {diagnostic.line, diagnostic.column} == {2, 17}
      assert diagnostic.excerpt == "  def f(n), do: helper(n)"
    end

    test "keeps its private functions to itself" do
      assert message("Routing.hidden()") == "Routing.hidden/0 is not defined or is private"
      assert message("import Routing\nhidden()") == "undefined function hidden/0"
      assert message("f = &Routing.hidden/0") == "Routing.hidden/0 is not defined or is private"
      assert message("Numbers.factor() + 1") == "Numbers.factor/0 is not defined or is private"
    end

    test "has private functions that another module can have as well" do
      modules = %{
        "A" => "defmodule A do\n  def f, do: {:a, helper()}\n  defp helper, do: 1\nend",
        "B" => "defmodule B do\n  def g, do: {:b, helper()}\n  defp helper, do: 2\nend"
      }

      assert {{_a, 1}, {_b, 2}} =
               value!("import A\nimport B\n{f(), g()}", loader: loader(modules))
    end

    test "means its own function with a name, where the script means another" do
      modules = %{
        "M" => ~S"""
        defmodule M do
          def f(_x), do: :of_the_module
          def get, do: &f/1
          def call, do: f(0)
        end
        """
      }

      source =
        "def f(_x), do: :of_the_script\ng = &f/1\n{g.(0), M.get().(0), f(0), M.call(), M.f(0)}"

      assert value!(source, loader: loader(modules)) ==
               {%Ampule.Symbol{name: "of_the_script"}, %Ampule.Symbol{name: "of_the_module"},
                %Ampule.Symbol{name: "of_the_script"}, %Ampule.Symbol{name: "of_the_module"},
                %Ampule.Symbol{name: "of_the_module"}}
    end

    test "does not hand on what it imports" do
      # Routing imports Numbers, and a script that imports Routing does not.
      assert message(~s|import Routing\nwithout_country("+31")|) ==
               "undefined function without_country/1"
    end

    test "calls the commands and the effects of the dialect and reads the context" do
      modules = %{
        "Desk" => ~S"""
        defmodule Desk do
          def greet(name), do: shout(name) <> " " <> ask("who?") <> " " <> @user
        end
        """
      }

      program = compile!(~s|Desk.greet("hi")|, dialect: Toolbox, loader: loader(modules))

      assert {:done, "HI re: who? ada", _run} =
               program |> Ampule.run(context: Toolbox.context()) |> Host.drive()

      assert program.needs.commands == [{"shout", 1}]
      assert program.needs.effects == [{"ask", 1}]
      assert program.needs.context == ["user"]
    end

    test "is written with the features of the dialect, and def is what it is made of" do
      plain = %Dialect{features: [:import]}
      modules = %{"M" => "defmodule M do\n  def f(n), do: g(n) + 1\n  defp g(n), do: n\nend"}

      assert value!("M.f(1)", dialect: plain, loader: loader(modules)) == 2

      assert message("def f(n), do: n\nf(1)", dialect: plain) ==
               "def is switched off in this dialect"

      # Routing uses case and if.
      diagnostic = diagnostic!(~s|Routing.target("1")|, dialect: plain, loader: loader())
      assert diagnostic.message == "case is switched off in this dialect"
      assert diagnostic.module == "Routing"
    end
  end

  describe "a name without a module" do
    test "that the script defines and a module that it imports defines as well must be told apart" do
      source = "import Numbers\ndef twice(n), do: n + n\ntwice(1)"

      assert message(source) ==
               "twice/1 is defined here and is imported from Numbers as well, " <>
                 "the one of the module is called as Numbers.twice(...)"

      # Nothing is wrong as long as the name is not used without a module.
      assert value!("import Numbers\ndef twice(n), do: n + n + n\nNumbers.twice(1)") == 2
      assert value!("import Numbers\ndef twice(n, m), do: n + m\ntwice(1, 2) + twice(3)") == 9
    end

    test "that two imported modules define must be told apart" do
      modules = %{
        "A" => "defmodule A do\n  def f, do: 1\n  def only_a, do: :a\nend",
        "B" => "defmodule B do\n  def f, do: 2\nend"
      }

      assert message("import A\nimport B\nf()", loader: loader(modules)) ==
               "f/0 is imported from A and from B, say which one is meant, as in A.f(...)"

      assert message("import A\nimport B\n&f/0", loader: loader(modules)) ==
               "f/0 is imported from A and from B, say which one is meant, as in A.f(...)"

      assert value!("import A\nimport B\n{A.f(), B.f(), only_a()}", loader: loader(modules)) ==
               {1, 2, %Ampule.Symbol{name: "a"}}
    end

    test "that is a command or an effect of the dialect is that command or effect" do
      # A function cannot have the name of a command, in a module as in a script.
      modules = %{"M" => "defmodule M do\n  def shout(text), do: text\nend"}
      diagnostic = diagnostic!(~s|M.shout("a")|, dialect: Toolbox, loader: loader(modules))
      assert diagnostic.message =~ "shout"
      assert diagnostic.module == "M"
    end

    test "is suggested from the imported modules" do
      assert message("import Numbers\ntwise(1)") ==
               "undefined function twise/1, did you mean twice/1?"

      assert message("import Numbers\ntwice(1, 2)") ==
               "undefined function twice/2, did you mean twice/1?"

      assert message("Numbers.twise(1)") ==
               "Numbers.twise/1 is not defined or is private, did you mean Numbers.twice/1?"

      assert message("Numbers.twice()") ==
               "Numbers.twice/0 is not defined or is private, did you mean Numbers.twice/1?"
    end

    # The compiler keeps a name of more than 8 bytes by more than the name.
    test "is suggested with a long name as well" do
      assert message(~s|import Numbers\nwithout_contry("1")|) ==
               "undefined function without_contry/1, did you mean without_country/1?"

      assert message("import Numbers\nwithout_country()") ==
               "undefined function without_country/0, did you mean without_country/1?"

      assert message(~s|Numbers.without_contry("1")|) ==
               "Numbers.without_contry/1 is not defined or is private, " <>
                 "did you mean Numbers.without_country/1?"

      assert message("Numbers.without_country()") ==
               "Numbers.without_country/0 is not defined or is private, " <>
                 "did you mean Numbers.without_country/1?"
    end
  end

  describe "import" do
    test "takes the name of a script module and nothing else" do
      assert message("import Routing, only: [target: 1]") ==
               "import takes the name of a module and nothing else, as in import Routing, " <>
                 "a function of a module can also be called with the name of the module, " <>
                 "as in Routing.target(number)"

      assert message(~s|import "../../etc/passwd"|) ==
               "import takes the name of a module, as in import Routing"

      assert message("import routing") ==
               "import takes the name of a module, as in import Routing"

      assert message("import :routing") ==
               "import takes the name of a module, as in import Routing"

      assert message("import Routing do\n  1\nend") =~
               "import takes the name of a module and nothing else, as in import Routing"
    end

    test "is not for the library" do
      assert message("import String") ==
               "import is for script modules, and String is a module of the library, " <>
                 "its functions are called with the name of the module, as in String.name(...)"

      assert message("import Kernel") ==
               "import is for script modules, and Kernel is a module of the library, " <>
                 "its functions are called without the name of a module, as in round(2.5)"
    end

    test "stands at the top level" do
      assert message("if true do\n  import Routing\nend") ==
               "import stands at the top level of a script, beside its functions"

      assert message("def f do\n  import Routing\n  1\nend") ==
               "import stands at the top level of a script, beside its functions"

      assert message("x = import Routing") ==
               "import stands at the top level of a script, beside its functions"
    end

    test "is switched off with the feature, and then the loader is not asked" do
      dialect = %Dialect{features: Dialect.features() -- [:import]}

      assert message("import Routing", dialect: dialect, loader: telling()) ==
               "import is switched off in this dialect"

      assert message(~s|Routing.target("1")|, dialect: dialect, loader: telling()) ==
               "module Routing is not available"

      assert asked() == []
    end

    test "of a module by itself is refused" do
      modules = %{"Self" => "defmodule Self do\n  import Self\n  def f, do: 1\nend"}
      diagnostic = diagnostic!("Self.f()", loader: loader(modules))
      assert diagnostic.message == "a module cannot import itself"
      assert {diagnostic.module, diagnostic.line} == {"Self", 2}
    end
  end

  describe "the loader" do
    test "is asked for every name that is written like the name of a module" do
      for {source, names} <- [
            {"System.halt()", ["System"]},
            {"File.read(\"/etc/passwd\")", ["File"]},
            {"import Code", ["Code"]},
            {"f = &Erlang.halt/0", ["Erlang"]},
            {"A.B.C_d.e()", ["A.B.C_d"]},
            {"X1.f(Y2.g(), fn -> [Z3.h()] end)", ["X1", "Y2", "Z3"]}
          ] do
        assert %Diagnostic{message: "module " <> _rest} = diagnostic!(source, loader: telling())
        assert {source, asked()} == {source, Enum.take(names, 1)}
      end
    end

    test "is not asked for a module of the library, and not for anything else" do
      long = String.duplicate("A", 256)

      for source <- [
            "String.upcase(\"a\")",
            "Kernel.round(1.5)",
            "Enum.map([1], &Integer.to_string/1)",
            ~s|import "../../etc/passwd"|,
            "import routing",
            ~s|import "Routing"|,
            "x = Routing",
            "%Routing{}",
            "x = %{}\nx.target",
            ":Routing.target(1)",
            ~s|:"Elixir.Routing".target(1)|,
            "#{long}.f()",
            "import #{long}",
            "Routing.Sub.É.f()",
            "defmodule Routing do\nend",
            "alias Routing",
            "require Routing",
            "use Routing"
          ] do
        _ = Ampule.compile(source, %Dialect{}, loader: telling())
        assert {source, asked()} == {source, []}
      end
    end

    test "says with :error that it does not have a module" do
      assert message("import Billing") == "module Billing is not available"
      assert message("Billing.rate(1)") == "module Billing is not available"
      assert message("&Billing.rate/1") == "module Billing is not available"

      assert message("Strin.upcase(\"a\")") ==
               "module Strin is not available, did you mean String?"

      # Without a loader a script has no modules.
      diagnostic = diagnostic!("Routing.target(1)", [])
      assert diagnostic.message == "module Routing is not available"
      assert {diagnostic.line, diagnostic.column} == {1, 9}
    end

    test "is not there for a module that a module names" do
      modules = %{"Outer" => "defmodule Outer do\n  def f, do: Inner.g()\nend"}
      diagnostic = diagnostic!("Outer.f()", loader: files(modules), file: "main.amp")
      assert diagnostic.message == "module Inner is not available"
      assert {diagnostic.module, diagnostic.file, diagnostic.line} == {"Outer", "outer.amp", 2}
      assert diagnostic.excerpt == "  def f, do: Inner.g()"

      assert Diagnostic.format(diagnostic) ==
               Enum.join(
                 [
                   "** (compile error) module Inner is not available",
                   "    outer.amp:2:20",
                   "      |",
                   "    2 |   def f, do: Inner.g()",
                   "      |                    ^"
                 ],
                 "\n"
               )
    end

    test "can name the file of a module, and a module without one is called by its name" do
      modules = %{"Broken" => "defmodule Broken do\n  def f, do: nope\nend"}

      named = diagnostic!("Broken.f()", loader: files(modules))
      assert {named.file, named.module} == {"broken.amp", "Broken"}
      assert Diagnostic.format(named) =~ "\n    broken.amp:2:14\n"

      bare = diagnostic!("Broken.f()", loader: loader(modules), file: "main.amp")
      assert {bare.file, bare.module} == {nil, "Broken"}
      assert Diagnostic.format(bare) =~ "\n    Broken:2:14\n"
    end

    test "must give a text or :error" do
      for answer <- [
            nil,
            "defmodule M do\nend",
            {:ok, :text},
            {:ok, ~c"text"},
            {:error, :enoent},
            {:ok, "defmodule M do\nend", "m.amp"},
            {:ok, "defmodule M do\nend", file: :m},
            {:ok, "defmodule M do\nend", file: <<255>>},
            {:ok, "defmodule M do\nend", file: String.duplicate("m", 256)},
            {:ok, "defmodule M do\nend", file: "m.amp", line: 1},
            {:ok, "defmodule M do\nend", []}
          ] do
        error =
          assert_raise ArgumentError, fn ->
            Ampule.compile("M.f()", %Dialect{}, loader: fn _name -> answer end)
          end

        assert error.message =~ "a loader gives {:ok, text} or {:ok, text, file: name}"
        assert error.message =~ "Asked for M, it gave: "
      end

      assert_raise ArgumentError, ~r/the option :loader takes a function of one argument/, fn ->
        Ampule.compile("1", %Dialect{}, loader: %{})
      end

      assert_raise ArgumentError, ~r/the option :loader takes a function of one argument/, fn ->
        Ampule.compile("1", %Dialect{}, loader: fn _name, _more -> :error end)
      end
    end

    test "is asked for 16 modules at the most" do
      assert Modules.most() == 16
      module = fn name -> {:ok, "defmodule #{name} do\n  def f, do: 1\nend"} end
      calls = fn count -> Enum.map_join(1..count, " + ", &"M#{&1}.f()") end

      assert {:ok, program} = Ampule.compile(calls.(16), %Dialect{}, loader: module)
      assert length(program.modules) == 16
      assert {:done, 16, _run} = Ampule.run(program)

      test = self()

      counting = fn name ->
        send(test, {:asked, name})
        module.(name)
      end

      diagnostic = diagnostic!(calls.(17), loader: counting)

      assert diagnostic.message ==
               "a script is built from 16 script modules at the most, and M17 would be one more"

      assert {diagnostic.module, diagnostic.line} == {nil, 1}
      assert String.slice(calls.(17), diagnostic.column - 5, 9) == "M17.f()"
      assert length(asked()) == 16

      # A chain of modules, each of which names the next one, ends in the same way.
      chain = fn "M" <> number ->
        send(test, {:asked, number})
        next = String.to_integer(number) + 1
        {:ok, "defmodule M#{number} do\n  def f, do: M#{next}.f()\nend"}
      end

      diagnostic = diagnostic!("M1.f()", loader: chain)
      assert diagnostic.message =~ "and M17 would be one more"
      assert diagnostic.module == "M16"
      assert length(asked()) == 16
    end

    test "gives texts that count against the size of a script, together with the script" do
      module = fn name ->
        {:ok, "defmodule #{name} do\n  def f, do: 1\n  # #{String.duplicate("x", 400)}\nend"}
      end

      limits = [source_bytes: 1_000]

      assert {:ok, _program} =
               Ampule.compile("A.f() + B.f()", %Dialect{}, loader: module, limits: limits)

      diagnostic = diagnostic!("A.f() + B.f() + C.f()", loader: module, limits: limits)

      assert diagnostic.message ==
               "the script and its modules are larger than 1000 bytes together"

      assert diagnostic.hint == "the module C is the one that goes over"
      assert {diagnostic.module, diagnostic.line, diagnostic.column} == {nil, 1, 19}

      # One module that is larger than a script can be.
      large = fn "Big" -> {:ok, "defmodule Big do\n  # #{String.duplicate("x", 1_000)}\nend"} end
      diagnostic = diagnostic!("Big.f()", loader: large, limits: limits)

      assert diagnostic.message ==
               "the script and its modules are larger than 1000 bytes together"
    end
  end

  describe "the text of a module" do
    defp in_module(text, source \\ "M.f()") do
      diagnostic = diagnostic!(source, loader: fn "M" -> {:ok, text, file: "m.amp"} end)
      assert {diagnostic.module, diagnostic.file} == {"M", "m.amp"}

      {diagnostic.message, diagnostic.line, diagnostic.column}
    end

    test "is one defmodule with the name that it was fetched by" do
      one =
        "a script module is one defmodule with its functions in it, as in defmodule M do ... end"

      assert in_module("") == {one, 1, 1}
      assert in_module("def f, do: 1") == {one, 1, 1}
      assert in_module("x = 1\ndefmodule M do\nend") == {one, 1, 3}
      assert in_module("defmodule M do\nend\n\ndefmodule N do\nend") == {one, 4, 1}
      assert in_module("defmodule M do\nend\nf()") == {one, 3, 1}
      assert in_module("defmodule m do\nend") == {one, 1, 1}
      assert in_module("defmodule M, [] do\nend") == {one, 1, 1}
      assert in_module("defmodule M") == {one, 1, 1}

      assert in_module("defmodule N do\n  def f, do: 1\nend") ==
               {"this is the module N, and it was fetched as M", 1, 11}

      assert in_module("defmodule M.N do\nend") ==
               {"this is the module M.N, and it was fetched as M", 1, 11}
    end

    test "holds functions and imports and nothing else" do
      none = "a script module holds functions, and this is none"

      assert in_module("defmodule M do\n  x = 1\n  def f, do: 1\nend") == {none, 2, 5}
      assert in_module("defmodule M do\n  def f, do: 1\n  f()\nend") == {none, 3, 3}
      assert in_module("defmodule M do\n  @moduledoc \"text\"\nend") == {none, 2, 3}
      assert in_module("defmodule M do\n  on :hangup do\n    1\n  end\nend") == {none, 2, 3}
      assert in_module("defmodule M do\n  defmodule N do\n  end\nend") == {none, 2, 3}
      assert in_module("defmodule M, do: 1") == {none, 1, 18}

      # Clauses where the functions stand are the one form without a place of
      # its own. A fuzz run found that the diagnostic of these could not be made.
      assert in_module("defmodule M do\n  x -> 1\nend") == {none, 2, 3}
      assert {^none, line, column} = in_module("defmodule M do\n-> \nend")
      assert is_integer(line) and is_integer(column)
    end

    test "is checked like the text of a script" do
      assert {"unexpected reserved word: end", _line, _column} =
               in_module("defmodule M do\n  def f, do: (\nend")

      assert in_module("defmodule M do\n  def f, do: y\nend") == {"undefined variable y", 2, 14}

      assert in_module(<<"defmodule M do\n  # ", 255, "\nend">>) ==
               {"the module is not valid UTF-8 text", 2, 5}

      assert {"spawn is not part of the language" <> _rest, 2, 14} =
               in_module("defmodule M do\n  def f, do: spawn(fn -> 1 end)\nend")

      assert in_module("defmodule M do\n  def f, do: 1\n  defp f, do: 2\nend") ==
               {"f/0 is defined with def and with defp", 3, 3}
    end
  end

  describe "a program" do
    test "lists the modules that it was built from, with the digest of each text" do
      program = compile!(~s|Routing.target("1")|, loader: files())

      assert program.modules == [
               %{name: "Routing", file: "routing.amp", digest: :crypto.hash(:sha256, @routing)},
               %{name: "Numbers", file: "numbers.amp", digest: :crypto.hash(:sha256, @numbers)}
             ]

      assert compile!("1 + 2", loader: files()).modules == []

      assert [%{name: "Numbers", file: nil}] =
               compile!("Numbers.twice(1)", loader: loader()).modules
    end

    test "needs import of its dialect, and def only for functions of the script itself" do
      program = compile!("Numbers.twice(1)", loader: loader())
      assert program.needs.features == [:import]

      program = compile!("def f, do: 1\nNumbers.twice(f())", loader: loader())
      assert program.needs.features == [:def, :import]

      # Routing is written with case and if.
      program = compile!(~s|Routing.target("1")|, loader: loader())
      assert program.needs.features == [:if, :case, :import]

      assert compile!("def f, do: 1\nf()", loader: loader()).needs.features == [:def]
    end

    test "is another program when a module does something else, and the same one otherwise" do
      source = ~s|import Routing\ntarget("+31201234567")|
      program = compile!(source, loader: loader())

      edited = String.replace(@numbers, ~s|"0" <> rest|, ~s|"00" <> rest|)
      other = compile!(source, loader: loader(%{@modules | "Numbers" => edited}))
      assert other.hash != program.hash
      assert {:done, "elsewhere", _run} = Ampule.run(other)
      assert {:done, "amsterdam", _run} = Ampule.run(program)

      # A comment and another layout change the text and not what it does.
      laid_out = String.replace(@numbers, "def twice(n)", "# doubles\n\n  def   twice( n )")
      same = compile!(source, loader: files(%{@modules | "Numbers" => laid_out}))
      assert same.hash == program.hash
      assert Enum.map(same.modules, & &1.digest) != Enum.map(program.modules, & &1.digest)

      # The functions of a script are the same code in a module.
      alone = compile!("def f(n), do: n * 2\nf(4)", [])

      split =
        compile!("M.f(4)",
          loader: fn "M" -> {:ok, "defmodule M do\n  def f(n), do: n * 2\nend"} end
        )

      assert {:done, 8, one} = Ampule.run(alone)
      assert {:done, 8, other} = Ampule.run(split)
      assert one.steps == other.steps
      assert alone.hash != split.hash
    end

    test "is stored with its modules, and loaded with them" do
      source = ~s|import Routing\nbetter(%{priority: 1}, %{priority: "high"}, 3)|
      program = compile!(source, loader: files(), file: "dialplan.amp")
      stored = Program.dump(program)

      assert {:ok, loaded} = Program.load(stored, %Dialect{})
      assert loaded.hash == program.hash
      assert loaded.modules == program.modules
      assert loaded.needs == program.needs
      assert Program.dump(loaded) == stored

      # The loaded program needs no loader: it has the code of its modules.
      assert {:error, error, _run} = Ampule.run(loaded)
      assert {:error, same, _run} = Ampule.run(program)
      assert error.report == same.report
      assert error.report.at.file == "routing.amp"

      assert Program.load(stored, %Dialect{features: [:if, :case, :def]}) ==
               {:error, {:missing, [feature: :import]}}
    end

    test "runs a script with its modules through eval/2" do
      assert Ampule.eval("Numbers.twice(@n)", context: %{n: 4}, loader: loader()) == {:ok, 8}
      assert {:error, [diagnostic]} = Ampule.eval("Numbers.twice(1)")
      assert diagnostic.message == "module Numbers is not available"
    end
  end

  describe "a report" do
    @dialplan ~S"""
    import Routing

    def route(candidates) do
      best = Enum.reduce(candidates, fn one, other -> better(one, other, 3) end)
      best.uri
    end

    route([%{priority: 2, uri: "a"}, %{priority: "high", uri: "b"}])
    """

    test "names the place in the module, and the calls that led there" do
      program = compile!(@dialplan, loader: files(), file: "dialplan.amp")
      assert {:error, error, _run} = Ampule.run(program)
      report = error.report

      assert report.at ==
               %{
                 file: "routing.amp",
                 module: "Routing",
                 line: 11,
                 column: 55,
                 in: "Routing.weight/2"
               }

      # The function that route/1 hands to Enum.reduce calls better/3 as the
      # last thing it does, so it is not among the calls that wait.
      assert report.stack == [
               %{
                 in: "Routing.better/3",
                 file: "routing.amp",
                 module: "Routing",
                 line: 14,
                 times: 1,
                 through: nil
               },
               %{
                 in: "route/1",
                 file: "dialplan.amp",
                 module: nil,
                 line: 4,
                 times: 1,
                 through: "Enum.reduce"
               },
               %{
                 in: "the main flow",
                 file: "dialplan.amp",
                 module: nil,
                 line: 8,
                 times: 1,
                 through: nil
               }
             ]

      assert Report.format(report, source: @dialplan, loader: files()) ==
               Enum.join(
                 [
                   ~S|** (script error) arithmetic needs numbers, but this is "high" and 10|,
                   "    routing.amp:11:55: in Routing.weight/2",
                   "       |",
                   "    11 |   def weight(candidate, load), do: candidate.priority * 10 + load",
                   "       |                                                       ^",
                   "    called from Routing.better/3, routing.amp:14",
                   "    called from route/1, dialplan.amp:4, through Enum.reduce",
                   "    called from the main flow, dialplan.amp:8",
                   ~S|    variables there: candidate = %{priority: "high", uri: "b"}, load = 3|
                 ],
                 "\n"
               )

      # Without the loader there is no line of the module to show, and the
      # line of the script with that number is not shown in its place.
      lines = report |> Report.format(source: @dialplan) |> String.split("\n")
      assert Enum.at(lines, 1) == "    routing.amp:11:55: in Routing.weight/2"
      assert Enum.at(lines, 2) == "    called from Routing.better/3, routing.amp:14"

      # A loader that does not have the module any more shows no line either.
      assert Report.format(report, source: @dialplan, loader: fn _name -> :error end) ==
               Report.format(report, source: @dialplan)
    end

    test "has the main flow among the calls when the last thing it does is a call of a module" do
      for source <- ["Numbers.twice(:a)", "import Numbers\ntwice(:a)", "x = 1\nNumbers.twice(:a)"] do
        program = compile!(source, loader: loader())
        assert {:error, error, _run} = Ampule.run(program)
        assert error.report.at.in == "Numbers.twice/1"
        assert [%{in: "the main flow", module: nil}] = error.report.stack
      end

      # A block and a handler are where a run starts, as the main flow is.
      source = ~S"""
      main do
        Numbers.twice(ask("a"))
      end

      on :stop do
        Numbers.twice(:b)
      end
      """

      program = compile!(source, dialect: Blocks.dialect(), loader: loader())

      assert {:waiting, _request, run} =
               Ampule.run(program, entry: :main, context: Toolbox.context())

      assert {:error, error, _run} = Ampule.resume(run, "a")
      assert error.report.at.in == "Numbers.twice/1"
      assert [%{in: "main", module: nil}] = error.report.stack

      assert {:error, error, _run} = Ampule.signal(run, :stop)
      assert error.report.at.in == "Numbers.twice/1"
      assert [%{in: "the handler on :stop", module: nil}] = error.report.stack
    end

    test "calls a module without a file by its name" do
      program = compile!(@dialplan, loader: loader())
      assert {:error, error, _run} = Ampule.run(program)
      assert error.report.at.file == nil
      assert error.report.at.module == "Routing"

      assert error.report |> Report.format() |> String.split("\n") |> Enum.take(3) == [
               ~S|** (script error) arithmetic needs numbers, but this is "high" and 10|,
               "    Routing:11:55: in Routing.weight/2",
               "    called from Routing.better/3, Routing:14"
             ]
    end

    test "says where a run waits inside a module" do
      program = compile!(~s|Desk.confirmed("+3120")|, dialect: Toolbox, loader: files(@with_desk))
      assert {:waiting, request, run} = Ampule.run(program, context: Toolbox.context())
      assert request.args == ["route 020?"]

      report = Ampule.where(run)

      assert %{file: "desk.amp", module: "Desk", line: 5, in: "Desk.confirmed/1"} = report.at

      assert [%{in: "the main flow", file: nil, module: nil, line: 1}] = report.stack
      assert report.variables == [{"number", ~S("+3120")}]
    end

    test "names a function value and a clause that does not match by the module" do
      modules = %{
        "M" => ~S"""
        defmodule M do
          def make, do: fn n -> n + :a end
          def only(1), do: 1
          def capture, do: &only/1
        end
        """
      }

      run = fn source -> source |> compile!(loader: files(modules)) |> Ampule.run() end

      assert {:error, error, _run} = run.("M.make().(1)")
      assert error.report.at.in == "a function in M.make/0"
      assert error.report.at.module == "M"

      assert {:error, error, _run} = run.("M.only(2)")
      assert error.message =~ "M.only/1"

      assert {:error, error, _run} = run.("M.capture().(2)")
      assert error.message =~ "M.only/1"
    end
  end

  describe "a run" do
    test "that waits inside a module is stored, and goes on with the answer" do
      program =
        compile!(~s|Desk.confirmed("+3120")|, dialect: Toolbox, loader: loader(@with_desk))

      assert {:waiting, _request, run} = Ampule.run(program, context: Toolbox.context())
      assert {:ok, snapshot} = Ampule.dump(run)

      assert {:ok, loaded} = program |> Program.dump() |> Program.load(Toolbox)
      assert {:ok, run} = Ampule.load(snapshot, loaded)
      assert {:done, {"amsterdam", "yes"}, _run} = Ampule.resume(run, "yes")
    end

    test "finishes on the modules that it was started with, whatever is edited since" do
      source = ~S"""
      import Desk

      confirmed(@user)
      """

      # The host keeps its scripts, its modules and its programs, and compiles
      # a script when it starts a run of it.
      compile = fn modules ->
        compile!(source, dialect: Toolbox, loader: files(modules), file: "dialplan.amp")
      end

      context = %{Toolbox.context() | user: "+31201234567"}

      old = compile.(@with_desk)
      assert Enum.map(old.modules, & &1.name) == ["Desk", "Routing", "Numbers"]
      assert {:waiting, request, run} = Ampule.run(old, context: context)
      assert request.args == ["route 0201234567?"]
      assert Ampule.where(run).at.in == "Desk.confirmed/1"
      assert {:ok, snapshot} = Ampule.dump(run)
      programs = %{old.hash => Program.dump(old)}

      # Somebody edits Numbers, which Routing imports, which Desk imports:
      # from now on a number keeps a double zero. The script, Desk and Routing
      # are as they were.
      edited = String.replace(@numbers, ~s|"0" <> rest|, ~s|"00" <> rest|)
      assert edited != @numbers
      new = compile.(%{@with_desk | "Numbers" => edited})

      # The same script is now another program, and the list of what it was
      # built from says which text has changed.
      assert new.hash != old.hash

      changed =
        for {was, is} <- Enum.zip(old.modules, new.modules), was.digest != is.digest, do: is.name

      assert changed == ["Numbers"]
      programs = Map.put(programs, new.hash, Program.dump(new))

      # A run that starts now runs the new text.
      assert {:waiting, request, fresh} = Ampule.run(new, context: context)
      assert request.args == ["route 00201234567?"]
      assert {:done, {"elsewhere", "ok"}, _run} = Ampule.resume(fresh, "ok")

      # The run that waited is a run of the old program, and of no other.
      assert Ampule.load(snapshot, new) == {:error, {:unknown_program, old.hash}}

      by_hash = fn hash ->
        with {:ok, stored} <- Map.fetch(programs, hash),
             {:ok, program} <- Program.load(stored, Toolbox),
             do: program,
             else: (_ -> nil)
      end

      assert {:ok, waiting} = Ampule.load(snapshot, by_hash)
      assert waiting.program.hash == old.hash

      # It finishes with the functions that it was compiled with: the old
      # without_country/1 is what target/1 calls after the answer.
      assert {:done, {"amsterdam", "ok"}, _run} = Ampule.resume(waiting, "ok")
    end
  end

  describe "a stored program" do
    @stored_modules %{
      "A" => "defmodule A do\n  def f(n), do: g(n) + 1\n  defp g(n), do: n\nend",
      "B" => "defmodule B do\n  def h(n), do: Enum.map([n], fn m -> m end)\nend"
    }

    @stored_source ~S"""
    def own(n), do: A.f(n)

    main do
      {own(1), B.h(2)}
    end

    step 1 do
      ask("a")
    end

    on :stop do
      :ok
    end
    """

    setup do
      program =
        compile!(@stored_source, dialect: Blocks.dialect(), loader: loader(@stored_modules))

      %{program: program, stored: Program.dump(program)}
    end

    # What a stored program holds, and a stored program with other content: the
    # hash is no secret, and whoever changes the code can make it anew.
    defp content(<<"AMPP", 1, _hash::binary-size(32), body::binary>>),
      do: :erlang.binary_to_term(body)

    defp stored({_file, code, _debug, _modules} = content) do
      hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
      <<"AMPP", 1, hash::binary, :erlang.term_to_binary(content, minor_version: 2)::binary>>
    end

    defp refused(content), do: content |> stored() |> Program.load(Blocks.dialect())

    test "has the functions of its modules after those of its script", %{program: program} do
      {_file, {_nodes, _functions, layout}, debug, modules} = content(Program.dump(program))

      # own/1 is function 1, and then come f/1 and g/1 of A and h/1 of B.
      assert elem(layout, 5) == [{2, 2}, {4, 1}]

      assert debug.labels |> Tuple.to_list() |> Enum.take(5) ==
               ["the main flow", "own/1", "A.f/1", "A.g/1", "B.h/1"]

      # The function that B.h/1 makes is a function of B as well.
      units = Enum.zip(Tuple.to_list(debug.labels), Tuple.to_list(debug.units))
      assert {"a function in B.h/1", 2} in units
      assert {"main", 0} in units and {"the handler on :stop", 0} in units

      assert [{"A", nil, <<_::256>>}, {"B", nil, <<_::256>>}] = modules

      assert {:done, {2, [2]}, _run} =
               Ampule.run(program, entry: :main, context: Toolbox.context())
    end

    test "is refused when its modules are not functions of its script", %{stored: stored} do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)

      with_ranges = fn ranges ->
        {file, {nodes, functions, put_elem(layout, 5, ranges)}, debug, modules}
      end

      script_functions = elem(layout, 1)

      assert {:ok, _program} = refused(with_ranges.([{2, 2}, {4, 1}]))

      for ranges <- [
            [{2, 2}, "nope"],
            [{2, 2}, {4}],
            [{0, 2}, {4, 1}],
            [{2, 2}, {4, -1}],
            [{2, 2.0}, {4, 1}],
            [{4, 1}, {2, 2}],
            [{2, 3}, {4, 1}],
            [{2, 2}, {4, script_functions}],
            [{2, 2}, {script_functions, 1}]
          ] do
        assert {ranges, refused(with_ranges.(ranges))} ==
                 {ranges,
                  {:error,
                   {:damaged, "the functions of a script module are not functions of the script"}}}
      end

      assert refused(with_ranges.("nope")) ==
               {:error, {:damaged, "it does not say where the code of the script ends"}}

      assert refused(with_ranges.(List.duplicate({2, 0}, 17))) ==
               {:error, {:damaged, "it has too many script modules"}}

      # A module that takes in a block of the script.
      {"main", nil, main} = List.keyfind(elem(layout, 3), "main", 0)

      assert refused(with_ranges.([{2, 2}, {4, main - 3}])) ==
               {:error, {:damaged, "a block or a handler is in a script module"}}
    end

    test "is refused when its list of modules is not that of its code", %{stored: stored} do
      {file, code, debug, modules} = content(stored)
      [{"A", nil, digest}, b] = modules
      why = {:error, {:damaged, "its script modules are not those of its code"}}

      assert {:ok, program} = refused({file, code, debug, [{"A", "a.amp", digest}, b]})
      assert [%{name: "A", file: "a.amp"}, %{name: "B", file: nil}] = program.modules

      for changed <- [
            [],
            [b],
            [b, b],
            modules ++ [{"C", nil, digest}],
            [{"a", nil, digest}, b],
            [{5, nil, digest}, b],
            [{"A.", nil, digest}, b],
            [{String.duplicate("A", 256), nil, digest}, b],
            [{"A", 5, digest}, b],
            [{"A", <<255>>, digest}, b],
            [{"A", nil, binary_part(digest, 0, 31)}, b],
            [{"A", nil, "digest"}, b],
            [{"A", nil}, b],
            ["nope", b],
            "nope",
            %{}
          ] do
        assert {changed, refused({file, code, debug, changed})} == {changed, why}
      end

      # The name of a module is not an atom in a VM that loads the program.
      name = "Fresh#{System.unique_integer([:positive])}"
      assert {:ok, program} = refused({file, code, debug, [{name, nil, digest}, b]})
      assert hd(program.modules).name == name
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      assert_raise ArgumentError, fn -> String.to_existing_atom("Elixir." <> name) end
    end

    test "is refused when a function is not in the module that its code says", %{stored: stored} do
      {file, code, debug, modules} = content(stored)

      with_unit = fn at, unit ->
        {file, code, %{debug | units: put_elem(debug.units, at, unit)}, modules}
      end

      for {at, unit, why} <- [
            {2, 0, "a function of a script module is not written in that module"},
            {2, 2, "a function of a script module is not written in that module"},
            {4, 1, "a function of a script module is not written in that module"},
            {1, 3, "a function is in a script module that is not there"},
            {1, -1, "a function is in a script module that is not there"},
            {1, "a", "a function is in a script module that is not there"},
            {0, 1, "a block or a handler is in a script module"}
          ] do
        assert {at, unit, refused(with_unit.(at, unit))} == {at, unit, {:error, {:damaged, why}}}
      end

      # What says where a function is written is not covered by the hash, and
      # a report of a program whose functions are moved is still a report.
      assert {:ok, moved} = refused(with_unit.(1, 2))
      context = Toolbox.context()
      assert {:waiting, _request, run} = Ampule.run(moved, entry: {:step, 1}, context: context)
      assert Report.format(Ampule.where(run)) =~ "in step 1"
    end

    test "cannot call or keep a function that a run starts at", %{stored: stored} do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)
      {"main", nil, main} = List.keyfind(elem(layout, 3), "main", 0)
      {"stop", stop} = List.keyfind(elem(layout, 4), "stop", 0)
      at = Enum.find_index(Tuple.to_list(nodes), &match?({:call, 1, [_argument], _tail?}, &1))
      {:call, 1, [argument], tail?} = elem(nodes, at)

      with_node = fn node ->
        {file, {put_elem(nodes, at, node), functions, layout}, debug, modules}
      end

      assert {:ok, _program} = refused(with_node.({:call, 1, [argument], tail?}))

      assert refused(with_node.({:call, main, [], false})) ==
               {:error, {:damaged, "a call names a block or a handler"}}

      assert refused(with_node.({:call, stop, [], true})) ==
               {:error, {:damaged, "a call names a block or a handler"}}

      assert refused(with_node.({:fn, main, 0, []})) ==
               {:error, {:damaged, "a call names a block or a handler"}}

      assert refused(with_node.({:call, 0, [], false})) ==
               {:error, {:damaged, "a call names a function that is not there"}}
    end

    test "never makes load/3 raise, whatever byte of it is changed", %{stored: stored} do
      for at <- 0..(byte_size(stored) - 1), bit <- [1, 4, 64] do
        <<before::binary-size(^at), byte, rest::binary>> = stored
        changed = <<before::binary, Bitwise.bxor(byte, bit), rest::binary>>

        case Program.load(changed, Blocks.dialect()) do
          {:ok, %Program{}} -> assert at >= 37
          {:error, reason} -> assert is_atom(reason) or is_tuple(reason)
        end
      end
    end
  end
end
