defmodule Ampule.DialectTest do
  @moduledoc false
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Test.Toolbox

  # Compiles a module with the given body, and gives the module.
  defp declare(body) do
    name = "Ampule.DialectTest.Declared#{System.unique_integer([:positive])}"

    {{:module, module, _binary, _result}, _binding} =
      Code.eval_string("defmodule #{name} do\n#{body}\nend", [], file: "declared.ex")

    module
  end

  # What the compiler says about a module that it refuses, and the line.
  defp refused(body) do
    error = assert_raise CompileError, fn -> declare(body) end
    {error.description, error.line}
  end

  describe "a dialect module" do
    test "has its description" do
      dialect = Toolbox.__dialect__()

      assert %Dialect{module: Toolbox, atoms: :any, limits: %Limits{}} = dialect

      assert dialect.features ==
               [:if, :case, :with, :pipe, :fn, :def, :import, :raise, :bits, :regex]

      assert Dialect.fetch!(Toolbox) == dialect
      assert Dialect.fetch!(dialect) == dialect

      assert dialect.context == [
               user: {:text, 20},
               level: {:integer, 0, 10},
               tags: {:list, :atom},
               settings: {:map, [retries: {:integer, 0, 5}]}
             ]

      assert %{
               name: :repeat,
               params: [piece: {:text, 100}, times: {:integer, 0, 100}],
               result: {:text, nil},
               cost: 0,
               doc: "Repeats a text. Says that it ran.",
               module: Toolbox
             } = hd(dialect.commands)

      assert %{name: :heavy, cost: 50} = Enum.find(dialect.commands, &(&1.name == :heavy))
    end

    test "has the atoms of its types and the ones it lists in its vocabulary" do
      assert Toolbox.__dialect__().vocabulary ==
               [
                 :age,
                 :approved,
                 :count,
                 :gold,
                 :inside,
                 :name,
                 :off,
                 :on,
                 :poke,
                 :rejected,
                 :retries,
                 :secure,
                 :serial,
                 :silver,
                 :stop,
                 :tick,
                 :timeout
               ]

      names = Dialect.names(Toolbox.__dialect__())
      assert names["timeout"] == :timeout
      assert names["gold"] == :gold
      assert names["ok"] == :ok
      assert names["approved"] == :approved
      assert map_size(names) == 17 + 5
      refute is_map_key(names, "host")
    end

    test "has every command as a function with its doc and a spec" do
      assert Toolbox.add(1, 2) == 3
      assert Toolbox.flag(true) == :on
      assert Toolbox.now() == "2026-12-26"

      {:docs_v1, _, :elixir, _, _, _, docs} = Code.fetch_docs(Toolbox)

      doc = fn name, arity ->
        Enum.find_value(docs, fn
          {{:function, ^name, ^arity}, _, _, %{"en" => text}, _} -> text
          {{:function, ^name, ^arity}, _, _, other, _} -> other
          _other -> nil
        end)
      end

      assert doc.(:add, 2) == "Adds two small numbers."
      assert doc.(:__dialect__, 0) == :hidden

      {:ok, specs} = Code.Typespec.fetch_specs(Toolbox)

      spec = fn name, arity ->
        {_key, [spec]} = List.keyfind(specs, {name, arity}, 0)
        name |> Code.Typespec.spec_to_quoted(spec) |> Macro.to_string()
      end

      assert spec.(:add, 2) == "add(-1000..1000, -1000..1000) :: integer()"
      assert spec.(:now, 0) == "now() :: String.t()"
      assert spec.(:flag, 1) == "flag(boolean()) :: :on | :off"
      assert spec.(:rank, 1) == "rank(:gold | :silver | nil) :: 0..2"
      assert spec.(:name_of, 1) == "name_of(atom() | Ampule.Symbol.t()) :: {atom(), String.t()}"
      assert spec.(:sum, 1) == "sum([0..100]) :: integer()"

      assert spec.(:connect, 2) ==
               "connect(String.t(), timeout: 1..120, secure: boolean()) :: " <>
                 "{:ok, String.t()} | {:error, atom()}"

      assert spec.(:describe, 1) ==
               "describe(%{:name => String.t(), :age => 0..150, optional(term()) => term()}) :: String.t()"
    end

    test "has the reference in its documentation, after its own words" do
      {:docs_v1, _, :elixir, _, %{"en" => moduledoc}, _, _} = Code.fetch_docs(Toolbox)

      assert String.starts_with?(moduledoc, "A dialect for the tests of dialects")
      [_own, reference] = String.split(moduledoc, "## Reference for script authors\n\n")
      assert String.starts_with?(reference, "### Context\n\nA script reads these values")
      assert reference =~ "#### `repeat(piece :: text(max: 100), times :: 0..100) :: text`"
      assert reference =~ "\n\n### Limits\n\n"
    end

    test "can be declared in every form that a declaration has" do
      module =
        declare(
          ~S'''
          use Ampule.Dialect

          context first: text
          context second: 0..9, third?: boolean

          vocabulary [:a, :b]
          vocabulary [:c]

          defcommand now :: text do
            "now"
          end

          defcommand short(a :: text), do: a
          defcommand short(a :: text, _unused :: any) :: text, do: a

          defcommand number(digits :: text) :: integer | nil do
            String.to_integer(digits)
          rescue
            ArgumentError -> nil
          end

          defcommand costly() :: nil, cost: 7, do: nil
          '''
          |> String.replace(
            "defcommand short(a :: text), do: a",
            "defcommand short(a :: text) :: text, do: a"
          )
        )

      dialect = module.__dialect__()
      assert dialect.context == [first: {:text, nil}, second: {:integer, 0, 9}, third?: :boolean]
      assert dialect.vocabulary == [:a, :b, :c]

      assert Dialect.locals_without_parens(module) ==
               [now: 0, short: 1, short: 2, number: 1, costly: 0]

      context = %{first: "x", second: 1, third?: true}
      eval = fn source -> Ampule.eval(source, dialect: module, context: context) end

      assert eval.("now()") == {:ok, "now"}
      assert eval.(~S|short("a") <> short("b", 1)|) == {:ok, "ab"}
      assert eval.(~S|[number("12"), number("x")]|) == {:ok, [12, nil]}
      assert eval.("costly()") == {:ok, nil}
      assert eval.("@third?") == {:ok, true}
    end

    @tag :tmp_dir
    test "without a moduledoc gets the reference as its documentation, and a hidden one stays hidden",
         %{tmp_dir: tmp_dir} do
      # Documentation is read from a compiled file, so the modules go to disk.
      # A module that is compiled while the tests run has none unless asked for.
      previous = Code.get_compiler_option(:docs)
      Code.put_compiler_option(:docs, true)
      on_exit(fn -> Code.put_compiler_option(:docs, previous) end)

      moduledoc = fn body ->
        name = "Ampule.DialectTest.Documented#{System.unique_integer([:positive])}"

        [{module, binary}] =
          Code.compile_string("defmodule #{name} do\n#{body}\nend", "documented.ex")

        path = Path.join(tmp_dir, "#{module}.beam")
        File.write!(path, binary)
        {:docs_v1, _, :elixir, _, moduledoc, _, _} = Code.fetch_docs(path)
        moduledoc
      end

      assert %{"en" => "## Reference for script authors\n\n### Language\n\n" <> _rest} =
               moduledoc.("use Ampule.Dialect")

      assert %{
               "en" => "Words of its own.\n\n## Reference for script authors\n\n### Language" <> _
             } =
               moduledoc.(~s(@moduledoc "Words of its own.\\n"\nuse Ampule.Dialect))

      assert %{"en" => "After the use.\n\n## Reference for script authors\n\n### Language" <> _} =
               moduledoc.(~s(use Ampule.Dialect\n@moduledoc "After the use."))

      assert moduledoc.("@moduledoc false\nuse Ampule.Dialect") == :hidden
    end
  end

  describe "the options of use Ampule.Dialect" do
    test "choose the features" do
      assert declare("use Ampule.Dialect, features: [:if, :case]").__dialect__().features ==
               [:if, :case]

      assert declare("use Ampule.Dialect, features: []").__dialect__().features == []

      assert declare("use Ampule.Dialect, enable: [:regex, :if]").__dialect__().features ==
               [:if, :case, :with, :pipe, :fn, :def, :import, :raise, :regex]

      module = declare("use Ampule.Dialect, features: [:if]")

      assert diagnostic!("fn x -> x end", dialect: module).message ==
               "fn is switched off in this dialect"
    end

    test "set the limits of the runs" do
      module = declare("use Ampule.Dialect, limits: [run_steps: 50, call_depth: 3]")
      assert %Limits{run_steps: 50, call_depth: 3} = module.__dialect__().limits

      program = compile!("def loop(n), do: loop(n + 1)\nloop(0)", dialect: module)
      assert {:paused, :budget, run} = Ampule.run(program)
      assert run.steps == 50
    end

    test "can be computed when the module is compiled" do
      module =
        declare("""
        @steps 10 * 10
        use Ampule.Dialect, limits: [run_steps: @steps]
        """)

      assert module.__dialect__().limits.run_steps == 100
    end

    for {options, message} <- [
          {"feature: [:if]",
           "use Ampule.Dialect has no option :feature. Its options are :features, :enable, :library, :limits and :atoms"},
          {"library: [String, File]",
           "File is not a module of the library. Its modules are String, Integer, Float, List, Tuple, Map, Keyword, Enum, Regex"},
          {"library: String",
           "the option :library is :all or a list of modules of the library, as in library: [String, Map]"},
          {"library: [\"String\"]",
           "\"String\" is not a module of the library. Its modules are String, Integer, Float, List, Tuple, Map, Keyword, Enum, Regex"},
          {"features: [:if], enable: [:regex]",
           "give :features for exactly these features, or :enable for the default set and more, and not both"},
          {"features: [:loops]",
           ":loops is not a feature. The features are :if, :case, :with, :pipe, :fn, :def, :import, :raise, :regex, :bits"},
          {"enable: :regex", "features are given as a list, as in enable: [:regex]"},
          {"atoms: :none", "the option :atoms is :any or :declared, got: :none"},
          {"limits: [depth: 5]",
           ":depth is not a limit. The limits are :call_depth, :compare_parts, :integer_bits, :run_steps, :source_bytes, :value_bytes and :value_parts"},
          {"limits: [run_steps: 0]",
           "the limit :run_steps must be a whole number above 0, got: 0"},
          {":fast", "the options of use Ampule.Dialect are a keyword list"}
        ] do
      test "refuse #{options}" do
        assert {unquote(message), _line} = refused("use Ampule.Dialect, #{unquote(options)}")
      end
    end
  end

  describe "a feature that is switched off" do
    test "takes its constructs away, and each says so with its own word" do
      all = %Dialect{features: Dialect.features()}

      for {feature, word, source} <- [
            {:if, "if", "if true, do: 1"},
            {:if, "unless", "unless true, do: 1"},
            {:if, "cond", "cond do\n  true -> 1\nend"},
            {:case, "case", "case 1 do\n  _ -> 1\nend"},
            {:with, "with", "with 1 <- 1, do: 2"},
            {:pipe, "|>", "1 |> abs()"},
            {:fn, "fn", "fn -> 1 end"},
            {:fn, "&", "&(&1 + 1)"},
            {:fn, "&", "&abs/1"},
            {:def, "def", "def f(), do: 1"},
            {:def, "def", "defp f(), do: 1"},
            {:raise, "raise", ~S|raise "x"|},
            {:bits, "<<>>", "<<1>>"},
            {:bits, "<<>>", "<<a>> = 1"}
          ] do
        without = %Dialect{features: Dialect.features() -- [feature]}

        assert {:ok, _program} = Ampule.compile(source, all)

        assert diagnostic!(source, dialect: without).message ==
                 "#{word} is switched off in this dialect"
      end
    end

    test "leaves what is always there" do
      bare = [dialect: %Dialect{features: []}]

      assert value!("abs(-1)", bare) == 1
      assert value!("1 in [1] and 1 === 1", bare) == true
      assert value!("[a: 1][:a]", bare) == 1
      assert value!("1..2", bare) == 1..2
      assert value!("[1, 2] -- [1]", bare) == [2]
      assert value!("{a, _} = {1, 2}\na", bare) == 1
    end
  end

  describe "defcommand" do
    for {declaration, message} <- [
          {~S|defcommand now() do "x" end|,
           "now/0: a command says what it gives, as in defcommand now(...) :: text do"},
          {~S|defcommand now do "x" end|,
           "now/0: a command says what it gives, as in defcommand now(...) :: text do"},
          {~S|defcommand repeat(piece, times :: 0..9) :: text do piece end|,
           "repeat/2: give piece a type, as in piece :: text. A parameter that takes anything says so with any"},
          {~S|defcommand repeat(piece :: text, times :: integer) :: text do piece end|,
           "repeat/2: give a range for times, for example 0..10_000"},
          {~S|defcommand sum(numbers :: [integer]) :: integer do 0 end|,
           "sum/1: give a range for numbers, for example 0..10_000"},
          {"defcommand pick(from :: {text, integer} | nil) :: nil do nil end",
           "pick/1: give a range for from, for example 0..10_000"},
          {~S|defcommand f(a :: string) :: text do a end|,
           "f/1: a: string is not a type of a signature. Write text"},
          {~S|defcommand f(a :: text) :: string do a end|,
           "f/1: the result: string is not a type of a signature. Write text"},
          {~S|defcommand f(a :: text \\ "x") :: text do a end|,
           "f/1: a parameter of a command has no default"},
          {~S|defcommand f({a, b} :: any) :: text do a end|,
           "f/1: a parameter is written as name :: type"},
          {~S|defcommand f(a :: text, a :: text) :: text do a end|,
           "f/2: two parameters have the same name"},
          {~S|defcommand if(a :: text) :: text do a end|,
           "a command cannot have the name if, which is a word of the language"},
          {~S|defcommand spawn(a :: text) :: text do a end|,
           "a command cannot have the name spawn, which is a word of the language"},
          {~S|defcommand div(a :: 0..9, b :: 1..9) :: integer do a end|,
           "a command cannot have the name div, which is a word of the language"},
          {~S|defcommand length(a :: any) :: integer do a end|,
           "a command cannot have the name length, which is a word of the language"},
          {~S|defcommand is_list(a :: any, b :: any) :: any do {a, b} end|,
           "a command cannot have the name is_list, which is a word of the language"},
          {~S|defcommand raise(a :: text) :: text do a end|,
           "a command cannot have the name raise, which is a word of the language"},
          {~S|defcommand unless(a :: text) :: text do a end|,
           "a command cannot have the name unless, which is a word of the language"},
          {~S|defcommand f() :: text, price: 5 do "x" end|,
           "f/0: the one option of a command is cost: with a whole number of steps, as in cost: 50"},
          {~S|defcommand f() :: text, cost: -1 do "x" end|,
           "f/0: the one option of a command is cost: with a whole number of steps, as in cost: 50"},
          {~S|defcommand f() :: text, cost: 1.5 do "x" end|,
           "f/0: the one option of a command is cost: with a whole number of steps, as in cost: 50"},
          {~S|defcommand 5 do nil end|,
           "a command is declared with its name, its parameters and its result, as in " <>
             "defcommand repeat(piece :: text, times :: 0..100) :: text do"},
          {~S|defcommand f() :: text, cost: 1|, "f/0: a command has a body, as in do ... end"},
          {"defcommand f() :: text do \"a\" end\ndefcommand g() :: text do \"b\" end\ndefcommand f() :: nil do nil end",
           "the command f/0 is declared twice"}
        ] do
      test "refuses #{declaration}" do
        assert {message, line} = refused("use Ampule.Dialect\n#{unquote(declaration)}")
        assert message == unquote(message)
        assert line in [3, 5]
      end
    end

    test "names the line of the declaration that is wrong" do
      assert {_message, 4} =
               refused("use Ampule.Dialect\n\ndefcommand f(a :: text) :: string do a end")

      assert {"the command f/0 is declared twice", 5} =
               refused("""
               use Ampule.Dialect
               defcommand f() :: text, do: "a"
               defcommand g() :: text, do: "b"
               defcommand f() :: nil, do: nil
               """)
    end

    test "allows a whole number without a range where the host makes the value" do
      module =
        declare("""
        use Ampule.Dialect
        context count: integer
        defcommand big() :: integer, do: 1_000_000_000_000
        defcommand open(value :: any, map :: map) :: [integer], do: [map_size(map), value]
        """)

      assert Ampule.eval("[@count, big()] ++ open(5, %{})",
               dialect: module,
               context: %{count: -7}
             ) ==
               {:ok, [-7, 1_000_000_000_000, 0, 5]}
    end
  end

  describe "context" do
    for {declaration, message} <- [
          {"context :caller",
           "the context is declared as names with types, as in context caller: text"},
          {"context []",
           "the context is declared as names with types, as in context caller: text"},
          {"context caller: string",
           "context caller: string is not a type of a signature. Write text"},
          {"context Caller: text",
           ":Caller cannot be a name of the context: a script reads it as @name, so it is written like a variable"},
          {~S|context "two words": text|,
           ~S|:"two words" cannot be a name of the context: a script reads it as @name, so it is written like a variable|},
          {"context a: text\ncontext b: text, a: atom", "the context has :a twice"}
        ] do
      test "refuses #{declaration}" do
        assert {unquote(message), _line} = refused("use Ampule.Dialect\n#{unquote(declaration)}")
      end
    end
  end

  describe "vocabulary" do
    test "refuses what is no atom, and :__struct__" do
      assert {~S(a vocabulary is a list of atoms, got: "b"), _line} =
               refused(~S|use Ampule.Dialect
vocabulary [:a, "b"]|)

      assert {"the atom :__struct__ cannot be in a vocabulary", _line} =
               refused("use Ampule.Dialect\nvocabulary [:a, :__struct__]")
    end

    test "can be computed when the module is compiled" do
      module =
        declare("""
        use Ampule.Dialect
        @transports [:udp, :tcp]
        vocabulary @transports ++ [:tls]
        """)

      assert module.__dialect__().vocabulary == [:tcp, :tls, :udp]

      assert Ampule.eval("[:tls, :sctp]", dialect: module) ==
               {:ok, [:tls, %Ampule.Symbol{name: "sctp"}]}
    end
  end

  describe "a description written by hand" do
    test "has the atoms of its types in its names" do
      dialect = %Dialect{
        context: [state: {:union, [{:literal, :open}, {:literal, :closed}]}],
        vocabulary: [:busy]
      }

      assert Dialect.names(dialect) |> Map.keys() |> Enum.sort() ==
               ["busy", "closed", "error", "false", "nil", "ok", "open", "true"]

      assert Ampule.eval("[@state, :closed, :busy, :other]",
               dialect: dialect,
               context: %{state: :open}
             ) ==
               {:ok, [:open, :closed, :busy, %Ampule.Symbol{name: "other"}]}
    end

    for {change, message} <- [
          {[features: [:if, :loops]], ":loops is not a feature. The features are"},
          {[features: :if], ":if is not a feature. The features are"},
          {[atoms: :none], "atoms: is :any or :declared, got: :none"},
          {[limits: [run_steps: 5]],
           "limits: is an %Ampule.Limits{} as Ampule.Limits.new/1 makes it, got: [run_steps: 5]"},
          {[limits: %Ampule.Limits{integer_bits: 100_000}],
           "limits: is an %Ampule.Limits{} as Ampule.Limits.new/1 makes it, got: %Ampule.Limits{"},
          {[vocabulary: :busy], "a vocabulary is a list of atoms, got: :busy"},
          {[vocabulary: [:busy, "free"]], ~S(a vocabulary is a list of atoms, got: "free")},
          {[vocabulary: [:__struct__]], "the atom :__struct__ cannot be in a vocabulary"},
          {[context: %{a: :any}], "context: is a list of names with their types"},
          {[context: [a: :string]], "context: is a list of names with their types"},
          {[context: [{"a", :any}]], "context: is a list of names with their types"},
          {[commands: [:repeat]], "commands: is a list of commands"},
          # A whole number from a script has a range, as defcommand asks for.
          {[
             commands: [
               %{name: :f, params: [a: :integer], result: :any, cost: 0, module: Toolbox}
             ]
           ], "f/1: give a range for a, for example 0..10_000"},
          {[
             commands: [
               %{
                 name: :f,
                 params: [a: {:text, 9}, b: {:list, :integer}],
                 result: :any,
                 cost: 0,
                 module: Toolbox
               }
             ]
           ], "f/2: give a range for b, for example 0..10_000"},
          {[
             effects: [
               %{
                 name: :pick,
                 params: [low: :integer],
                 defaults: [],
                 result: :integer,
                 quota: nil,
                 savepoint: false
               }
             ]
           ], "pick/1: give a range for low, for example 0..10_000"},
          {[
             commands: [
               %{name: :f, params: [a: :nothing], result: :any, cost: 0, module: Toolbox}
             ]
           ], "commands: is a list of commands"}
        ] do
      test "is refused with #{inspect(change)}" do
        dialect = struct!(Dialect, unquote(Macro.escape(change)))
        error = assert_raise ArgumentError, fn -> Ampule.compile("1", dialect) end
        assert String.starts_with?(error.message, unquote(message)), error.message
      end
    end

    test "can have commands, which are functions of any module" do
      dialect = %Dialect{
        commands: [
          %{
            name: :upcase,
            params: [text: {:text, 20}],
            result: {:text, nil},
            cost: 0,
            doc: nil,
            module: String
          }
        ]
      }

      assert Ampule.eval(~S|upcase("abc")|, dialect: dialect) == {:ok, "ABC"}
      assert Dialect.locals_without_parens(dialect) == [upcase: 1]
    end

    test "is not a module without a description" do
      assert_raise ArgumentError, "String is not a dialect: it has no __dialect__/0", fn ->
        Ampule.compile("1", String)
      end

      assert_raise ArgumentError, ~r/^a dialect is a module that uses Ampule.Dialect/, fn ->
        Ampule.compile("1", "Toolbox")
      end
    end
  end

  describe "atoms: :declared" do
    setup do
      module =
        declare("""
        use Ampule.Dialect, atoms: :declared
        vocabulary [:busy, :ringing, :name]
        defcommand state() :: :idle | :busy, do: :idle
        defcommand other() :: atom, do: :something_else
        """)

      %{module: module}
    end

    test "lets a script use the atoms of the vocabulary", %{module: module} do
      eval = &Ampule.eval(&1, dialect: module)

      assert eval.("[:busy, :idle, :ok, nil, true]") == {:ok, [:busy, :idle, :ok, nil, true]}
      assert eval.("%{name: 1}.name") == {:ok, 1}
      assert eval.("[name: 1]") == {:ok, [name: 1]}

      assert eval.("case state() do\n  :idle -> %{name: :ringing}\n  :busy -> nil\nend") ==
               {:ok, %{name: :ringing}}
    end

    test "refuses any other atom when the script is compiled", %{module: module} do
      for {source, name, hint, place} <- [
            {":bussy", "bussy", "did you mean :busy?", {1, 1}},
            {"x = 1\n[:busy, :free]", "free", nil, {2, 9}},
            {"%{nmae: 1}", "nmae", "did you mean :name?", {1, 3}},
            {"%{\n  name: 1,\n  nmae: 2\n}", "nmae", "did you mean :name?", {3, 3}},
            {"[colour: 1]", "colour", nil, {1, 2}},
            {"m = %{name: 1}\nm.nam", "nam", "did you mean :name?", {2, 3}},
            {"case state() do\n  :idel -> 1\nend", "idel", "did you mean :idle?", {2, 3}},
            {"%{nme: x} = %{name: 1}\nx", "nme", "did you mean :name?", {1, 3}},
            {~S|:"two words"|, ~S|"two words"|, nil, {1, 1}}
          ] do
        diagnostic = diagnostic!(source, dialect: module)

        assert diagnostic.message ==
                 "the atom :#{name} is not part of this dialect, and a script cannot make up atoms in it"

        assert diagnostic.hint == hint
        assert {diagnostic.line, diagnostic.column} == place
      end
    end

    test "still hands a script the atoms of the host that are not in the vocabulary", %{
      module: module
    } do
      assert Ampule.eval("other()", dialect: module) ==
               {:ok, %Ampule.Symbol{name: "something_else"}}
    end
  end

  describe "reference/1" do
    test "describes a dialect for the people who write scripts in it" do
      module =
        declare(~S'''
        use Ampule.Dialect, features: [:if, :case], limits: [run_steps: 5_000]

        context today: text, visits: 0..1_000
        vocabulary [:weekend]

        @doc """
        The number of the weekday, 1 for Monday.
        """
        defcommand weekday(date :: text(max: 10)) :: 1..7 do
          date |> Date.from_iso8601!() |> Date.day_of_week()
        end

        defcommand lookup(key :: any, opts :: [deep: boolean]) :: {:ok, any} | :error, cost: 20 do
          if opts[:deep], do: {:ok, key}, else: :error
        end
        ''')

      assert Dialect.reference(module) ==
               ~S"""
               ## Context

               A script reads these values with `@name`.

               - `@today :: text`
               - `@visits :: 0..1000`

               ## Commands

               ### `weekday(date :: text(max: 10)) :: 1..7`

               The number of the weekday, 1 for Monday.

               ### `lookup(key :: any, opts :: [deep: boolean]) :: {:ok, any} | :error`

               A call costs 20 steps on top of the size of what is handed over.

               A whole number inside `key` has no range.

               ## Language

               Values, variables, patterns, guards, ranges, the operators, the commands, the effects and the context are always there.

               Functions of the language: `abs`, `byte_size`, `div`, `elem`, `hd`, `is_atom`, `is_binary`, `is_boolean`, `is_float`, `is_function`, `is_integer`, `is_list`, `is_map`, `is_map_key`, `is_nil`, `is_number`, `is_struct`, `is_tuple`, `length`, `map_size`, `rem`, `tl`, `tuple_size`.

               Switched on: `if`, `unless`, `cond`, `case`.

               Switched off: `with`, `|>`, `fn`, `&`, `def` and `defp`, script modules, `raise`, `~r`, `=~` and the module `Regex`, `<<>>`.

               The host application knows the atoms `:deep`, `:weekend`. A script can make up others of its own.

               ## Library

               A script calls the functions of the library by the names that they have in Elixir. `Ampule.Library` describes each of them.

               Without a module: `ceil`, `floor`, `inspect`, `max`, `min`, `put_elem`, `round`, `then`, `to_string`, `trunc`.

               Modules: `String`, `Integer`, `Float`, `List`, `Tuple`, `Map`, `Keyword`, `Enum`.

               ## Limits

               | Limit | At most |
               |---|---|
               | The text of a script | 262144 bytes |
               | The steps of a run | 5000 |
               | Calls inside calls | 10000 deep |
               | A text | 1048576 bytes |
               | A whole number | 1024 bits |
               | The parts that one comparison looks at | 300000 |
               | The parts of a value that goes to the host or comes from it | 100000 |
               | The elements that one function of the library makes or copies | 65536 |
               | The work of one function of the library | 562144 steps |
               """
               |> String.trim_trailing()
    end

    test "leaves out what a dialect does not have" do
      reference = Dialect.reference(%Dialect{})

      assert String.starts_with?(reference, "## Language\n\n")
      refute reference =~ "## Context"
      refute reference =~ "## Commands"
      refute reference =~ "Switched off: `with`"
      assert reference =~ "Switched off: `~r`, `=~` and the module `Regex`, `<<>>`."
      assert reference =~ "A script can make up atoms of its own."
    end

    test "says which modules of the library a script can call" do
      reference = Dialect.reference(%Dialect{library: ["String", "Map"]})
      assert reference =~ "\n\nModules: `String`, `Map`.\n\n"

      assert reference =~
               "\n\nNot there: `Integer`, `Float`, `List`, `Tuple`, `Keyword`, `Enum`.\n\n"

      reference = Dialect.reference(%Dialect{library: []})
      refute reference =~ "Modules: "
      assert reference =~ "Without a module: `ceil`, `floor`, `inspect`"

      # The limits of the library follow from those of the dialect.
      reference = Dialect.reference(%Dialect{limits: Ampule.Limits.new(value_bytes: 1_600)})

      assert reference =~
               "| The elements that one function of the library makes or copies | 100 |"
    end

    test "says which atoms there are when a script cannot make up its own" do
      reference =
        Dialect.reference(%Dialect{
          atoms: :declared,
          vocabulary: [:busy],
          features: Dialect.features()
        })

      assert reference =~
               "A script can use the atoms `:busy`, `:error`, `false`, `nil`, `:ok`, `true`, and no others."

      refute reference =~ "Switched off"
    end
  end
end
