defmodule Ampule.StructHostTest.Dated do
  @moduledoc false
  defstruct day: ~D[2026-01-01]
end

defmodule Ampule.StructHostTest.Wide do
  @moduledoc false
  # A default with more atoms in it than a dialect looks for.
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defstruct list: Enum.map(1..1_200, &{:"wide_#{&1}", &1})
end

defmodule Ampule.StructHostTest.Odd do
  @moduledoc false
  # A default that is the one atom which no vocabulary can have.
  defstruct kind: :__struct__, id: 0
end

defmodule Ampule.StructHostTest.Even do
  @moduledoc false
  defstruct kind: :plain, id: 0
end

defmodule Ampule.StructHostTest do
  @moduledoc false
  # The structs of the host, on the side of the host: the declaration, what the
  # host hands to a script and what it is handed.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Error
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Symbol
  alias Ampule.Test.Dialplan
  alias Ampule.Type
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  @caller %URI{user: "alice", host: "example.com"}
  @context Dialplan.context()

  defp value(source, opts \\ []),
    do: value!(source, Keyword.merge([dialect: Dialplan, context: @context], opts))

  defp error(source, opts \\ []),
    do: error!(source, Keyword.merge([dialect: Dialplan, context: @context], opts))

  defp start(source, context \\ @context),
    do: source |> compile!(dialect: Dialplan, file: "plan.amp") |> Ampule.run(context: context)

  defp shared, do: Dialect.shared(Dialplan.__dialect__())

  defp admit(term), do: Door.admit(term, shared(), Dialplan.__dialect__().limits)

  # Compiles a dialect module with the given body, and gives the module.
  defp declare(body) do
    name = "Ampule.StructHostTest.Declared#{System.unique_integer([:positive])}"
    source = "defmodule #{name} do\nuse Ampule.Dialect\n#{body}\nend"
    {{:module, module, _binary, _result}, _binding} = Code.eval_string(source, [], file: "d.ex")
    module
  end

  # What the compiler says about a dialect module that it refuses.
  defp refused(body) do
    assert_raise(CompileError, fn -> declare(body) end).description
  end

  describe "expose" do
    test "describes the struct in the dialect" do
      [uri, params, call, account, note] = Dialplan.__dialect__().structs

      assert uri == %{
               module: URI,
               name: "SIP.URI",
               fields: [scheme: :sip, user: nil, host: nil, port: 5060, params: %Params{}],
               required: [:host],
               readable: [:scheme, :user, :host, :port, :params],
               build: true,
               check: &URI.validate/1,
               text: &URI.to_string/1,
               upgrade: &URI.upgrade/1,
               doc: "A SIP URI."
             }

      assert %{name: "SIP.Params", readable: [:transport, :ttl], build: true} = params
      assert Keyword.keys(params.fields) == [:transport, :ttl, :source]
      assert %{name: "PBX.Call", readable: [], build: false, text: nil, upgrade: nil} = call
      assert %{name: "PBX.Account", readable: [:name, :plan], check: nil, doc: nil} = account
      assert %{name: "PBX.Note", required: [], build: true} = note
    end

    test "reads the struct through the aliases of the module" do
      module =
        declare("""
        alias SIP.URI
        alias SIP.Params, as: Parameters
        expose URI
        expose Parameters, fields: [:ttl]
        context caller: URI.t() | nil
        """)

      assert Enum.map(module.__dialect__().structs, & &1.name) == ["SIP.URI", "SIP.Params"]
      assert module.__dialect__().context == [caller: {:union, [{:struct, URI}, {:literal, nil}]}]

      assert Ampule.eval("@caller.params.ttl", dialect: module, context: [caller: @caller]) ==
               {:ok, nil}
    end

    test "brings the fields that a script can read and the atoms of the defaults into the vocabulary" do
      names = Dialect.names(Dialplan.__dialect__())

      for atom <- [:scheme, :host, :transport, :name, :plan, :text, :sip, :udp] do
        assert names[Atom.to_string(atom)] == atom
      end

      for hidden <- ~w(source id secret password) do
        refute is_map_key(names, hidden)
      end
    end

    test "takes a module that has a struct" do
      assert refused("expose String") == "String is not a struct: the module has no defstruct"

      # The compiler of Elixir says that there is no such module.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_raise CompileError, fn -> declare("expose Ampule.StructHostTest.NoSuchModule") end
      end)
    end

    test "takes the options that it has" do
      assert refused("expose SIP.URI, as: URI") ==
               "SIP.URI: expose has no option :as. " <>
                 "Its options are :build, :check, :fields, :text and :upgrade"

      assert refused("expose SIP.URI, [1]") ==
               "SIP.URI: the options of expose are a keyword list, as in build: true"

      assert refused("expose SIP.URI, build: 1") == "SIP.URI: build: takes true or false"

      assert refused("expose SIP.URI, fields: [:display]") ==
               "SIP.URI: fields: lists :display, which is no field of the struct"

      assert refused("expose SIP.URI, fields: :host") ==
               "SIP.URI: fields: takes a list of the fields that a script can read"
    end

    test "takes functions of the host that are written as &Module.name/1" do
      for option <- ["check: fn uri -> uri end", "check: &Map.get/2", "check: :validate"] do
        assert refused("expose SIP.URI, #{option}") ==
                 "SIP.URI: check: takes a function of a module with one parameter, " <>
                   "as in check: &SIP.URI.validate/1"
      end

      assert refused("expose SIP.URI, text: 1") ==
               "SIP.URI: text: takes a function of a module with one parameter, " <>
                 "as in text: &SIP.URI.to_string/1"

      assert refused("expose SIP.URI, upgrade: fn old -> old end") ==
               "SIP.URI: upgrade: takes a function of a module with one parameter, " <>
                 "as in upgrade: &SIP.URI.upgrade/1"
    end

    test "lets scripts build a struct only with a check, and with every field that must be given" do
      assert refused("expose SIP.Params\nexpose SIP.URI, build: true") ==
               "SIP.URI: a struct that scripts can build needs check:, a function of the host " <>
                 "that says whether a struct is valid, as in check: &SIP.URI.validate/1"

      assert refused(
               "expose SIP.Params\n" <>
                 "expose SIP.URI, build: true, check: &SIP.URI.validate/1, fields: [:user]"
             ) ==
               "SIP.URI: a script could not build one, because :host must be given " <>
                 "and is not among fields:"
    end

    test "takes a struct once" do
      assert refused("expose SIP.Params\nexpose SIP.Params, fields: []") ==
               "the struct SIP.Params is exposed twice"
    end

    test "needs the structs that its defaults hold" do
      assert refused("expose SIP.URI") ==
               "the default of SIP.URI.params cannot be handed to a script: " <>
                 "it holds a struct SIP.Params, which the dialect does not expose"

      assert refused("expose Ampule.StructHostTest.Dated") ==
               "the default of Ampule.StructHostTest.Dated.day cannot be handed to a script: " <>
                 "it holds a struct Date, which the dialect does not expose"
    end

    test "needs the atoms of a default in the vocabulary, and finds those of a default that is not large" do
      assert refused("expose Ampule.StructHostTest.Wide") =~
               ~r/^the default of Ampule.StructHostTest.Wide.list cannot be handed to a script: it holds a Ampule.StructHostTest.Wide with the atom :wide_\d+, which the vocabulary of the dialect does not have$/
    end

    test "does not bring :__struct__ into the vocabulary with a default" do
      assert refused("expose Ampule.StructHostTest.Odd") ==
               "the atom :__struct__ cannot be in a vocabulary, " <>
                 "and the default of a field of a struct holds it"
    end

    test "is needed for a struct that a type names" do
      assert refused("context caller: SIP.URI.t()") ==
               "SIP.URI.t() is a struct that this dialect does not expose"

      assert refused("defcommand first(list :: [SIP.Params.t()]) :: any, do: hd(list)") ==
               "SIP.Params.t() is a struct that this dialect does not expose"

      assert refused("defeffect ring(uri :: text) :: SIP.Params.t() | nil") ==
               "SIP.Params.t() is a struct that this dialect does not expose"
    end

    test "leaves the name is_struct to the language" do
      assert refused("defcommand is_struct(value :: any) :: boolean, do: is_map(value)") ==
               "a command cannot have the name is_struct, which is a word of the language"
    end
  end

  describe "a description that somebody wrote by hand" do
    setup do
      dialect = Dialplan.__dialect__()

      change = fn name, change ->
        structs = Enum.map(dialect.structs, &if(&1.name == name, do: change.(&1), else: &1))
        %{dialect | structs: structs}
      end

      %{dialect: dialect, change: change}
    end

    defp fetch_error(dialect),
      do: Exception.message(assert_raise(ArgumentError, fn -> Dialect.fetch!(dialect) end))

    test "is taken when it is what expose makes", %{dialect: dialect} do
      assert Dialect.fetch!(dialect) == dialect
      assert Dialect.fetch!(%{dialect | module: nil}) == %{dialect | module: nil}
    end

    test "has structs of the shape that expose makes", %{dialect: dialect, change: change} do
      message = "structs: is a list of structs, as the declaration expose makes them"

      assert fetch_error(%{dialect | structs: :none}) == message
      assert fetch_error(%{dialect | structs: [:none]}) == message
      assert fetch_error(%{dialect | structs: [%{module: URI}]}) == message

      assert fetch_error(change.("SIP.URI", &%{&1 | name: "URI"})) ==
               "URI: this is not a struct as the declaration expose makes it"

      assert fetch_error(%{dialect | structs: dialect.structs ++ [hd(dialect.structs)]}) ==
               "the struct SIP.URI is exposed twice"

      assert fetch_error(change.("SIP.URI", &%{&1 | module: String})) ==
               "String is not a struct: the module has no defstruct"
    end

    test "does not bring :__struct__ into the vocabulary with a default" do
      even = declare("expose Ampule.StructHostTest.Even").__dialect__()
      assert Dialect.fetch!(even) == even
      [exposed] = even.structs

      # The struct as expose would describe it, and a vocabulary without the
      # atom: what a script can write is the vocabulary by name, which has the
      # atoms among the defaults as well.
      odd = %{
        exposed
        | module: Ampule.StructHostTest.Odd,
          name: "Ampule.StructHostTest.Odd",
          fields: [kind: :__struct__, id: 0]
      }

      by_hand = %{even | module: nil, structs: [odd], vocabulary: [:id, :kind]}

      assert fetch_error(by_hand) ==
               "the atom :__struct__ cannot be in a vocabulary, " <>
                 "and the default of a field of a struct holds it"

      assert_raise ArgumentError, fn -> Ampule.compile("%{__struct__: :id}", by_hand) end
    end

    test "has the struct as its module has it now", %{change: change} do
      message =
        "the struct SIP.URI is not what it was when its dialect was compiled. " <>
          "Compile the dialect again"

      assert fetch_error(change.("SIP.URI", &%{&1 | fields: Keyword.delete(&1.fields, :port)})) ==
               message

      assert fetch_error(change.("SIP.URI", &%{&1 | fields: Keyword.put(&1.fields, :port, 1)})) ==
               message

      assert fetch_error(change.("SIP.URI", &%{&1 | required: []})) == message
    end

    test "has the options that expose takes", %{change: change} do
      assert fetch_error(change.("SIP.URI", &%{&1 | readable: [:display]})) ==
               "SIP.URI: fields: lists :display, which is no field of the struct"

      assert fetch_error(change.("SIP.URI", &%{&1 | check: nil})) =~
               "SIP.URI: a struct that scripts can build needs check:"

      assert fetch_error(change.("SIP.URI", &%{&1 | check: fn _uri -> :ok end})) =~
               "SIP.URI: check: takes a function of a module with one parameter"
    end

    test "names functions that there are", %{change: change} do
      # Written so that the compiler does not look for them.
      no_such = Function.capture(URI, :no_such, 1)
      nowhere = Function.capture(NoSuch.Module, :text, 1)

      assert fetch_error(change.("SIP.URI", fn uri -> %{uri | check: no_such} end)) ==
               "SIP.URI: check: names &SIP.URI.no_such/1, and there is no such function"

      assert fetch_error(change.("PBX.Note", fn note -> %{note | text: nowhere} end)) ==
               "PBX.Note: text: names &NoSuch.Module.text/1, and there is no such function"
    end

    test "exposes the structs that its types name", %{dialect: dialect} do
      without = %{dialect | structs: Enum.reject(dialect.structs, &(&1.name == "PBX.Account"))}

      assert fetch_error(without) ==
               "PBX.Account.t() is a struct that this dialect does not expose"
    end
  end

  describe "the type of a struct" do
    test "is written as the type of the module" do
      assert Type.parse(quote(do: SIP.URI.t()), __ENV__) == {:ok, {:struct, URI}}
      assert Type.parse(quote(do: URI.t()), __ENV__) == {:ok, {:struct, URI}}

      assert Type.parse(quote(do: [Params.t()] | nil), __ENV__) ==
               {:ok, {:union, [{:list, {:struct, Params}}, {:literal, nil}]}}

      assert Type.parse(quote(do: String.t()), __ENV__) ==
               {:error, "String.t() is written as text"}
    end

    test "is shown as it is written" do
      assert Type.format({:struct, URI}) == "SIP.URI.t()"
      assert Type.words({:struct, URI}) == "a struct SIP.URI"
      assert Type.format({:union, [{:struct, Call}, {:literal, nil}]}) == "PBX.Call.t() | nil"
    end

    test "takes that struct and nothing else" do
      assert Type.check({:struct, URI}, @caller)
      refute Type.check({:struct, URI}, %Params{})
      refute Type.check({:struct, URI}, %{host: "example.com"})
      refute Type.check({:struct, URI}, 1..2)
      refute Type.check({:struct, URI}, nil)
      assert Type.check({:list, {:struct, Params}}, [%Params{}])
    end

    test "is valid for a module, and names its struct" do
      assert Type.valid?({:struct, URI})
      refute Type.valid?({:struct, nil})
      refute Type.valid?({:struct, "SIP.URI"})

      assert Type.structs({:tuple, [{:struct, URI}, {:list, {:struct, Params}}, :any]}) ==
               [URI, Params]

      assert Type.structs(:any) == []
    end
  end

  describe "the door" do
    test "lets a struct of the dialect in as the struct that it is" do
      assert admit(@caller) == {:ok, @caller, 22}
      assert admit(%Params{}) == {:ok, %Params{}, 9}
      assert admit([%Call{id: 7, secret: "s3cret"}]) == {:ok, [%Call{id: 7, secret: "s3cret"}], 9}
    end

    test "counts a struct as the map that it is" do
      {:ok, _value, parts} = admit(%Note{text: "hello", tags: [1, 2]})

      assert {:ok, _map, ^parts} = admit(%{0 => 0, text: "hello", tags: [1, 2]})
      assert Door.out(%Note{text: "hello", tags: [1, 2]}, 100) == {:ok, parts}
    end

    test "refuses a struct that the dialect does not expose" do
      assert admit(~D[2026-01-01]) == {:error, {:struct, "Date"}}
      assert admit(%Note{tags: [MapSet.new()]}) == {:error, {:struct, "MapSet"}}
    end

    test "refuses a struct that has not the fields of its module" do
      assert admit(Map.delete(@caller, :port)) ==
               {:error, {:invalid_struct, "SIP.URI", "without its field :port"}}

      assert admit(Map.put(@caller, :display, "Alice")) ==
               {:error,
                {:invalid_struct, "SIP.URI",
                 "with a field :display that the struct does not have"}}

      assert admit(Map.put(@caller, "port", 1)) ==
               {:error,
                {:invalid_struct, "SIP.URI",
                 ~S|with a field "port" that the struct does not have|}}

      assert admit(%{__struct__: URI}) ==
               {:error, {:invalid_struct, "SIP.URI", "without its field :scheme"}}

      assert Door.words({:invalid_struct, "SIP.URI", "without its field :port"}) ==
               "it holds a SIP.URI without its field :port"
    end

    test "refuses a struct that the check of the host refuses" do
      assert admit(%{@caller | port: 0}) ==
               {:error,
                {:invalid_struct, "SIP.URI", "that its check refuses: port is from 1 to 65535"}}

      assert admit({:ok, [%{@caller | params: %Params{ttl: 0}}]}) ==
               {:error,
                {:invalid_struct, "SIP.Params", "that its check refuses: ttl is from 1 to 255"}}

      assert admit(%{@caller | params: nil}) ==
               {:error,
                {:invalid_struct, "SIP.URI",
                 "that its check refuses: params are the parameters of a URI"}}
    end

    test "says so when the check of the host fails" do
      assert {:error, {:check_failed, "PBX.Note", host} = refusal} = admit(%Note{text: "raise"})

      assert host.message == "** (ArgumentError) the check raised"
      assert hd(host.stack) =~ "PBX.Note.validate/1"

      assert Door.words(refusal) ==
               "it holds a PBX.Note whose check failed inside the host application"

      assert Door.host(refusal, "it gave") ==
               %{
                 message:
                   "it gave: it holds a PBX.Note whose check failed inside the host application: " <>
                     "** (ArgumentError) the check raised",
                 stack: host.stack
               }
    end

    test "refuses what a struct cannot hold either" do
      assert admit(%{@caller | user: self()}) == {:error, :process_identifier}
      assert admit(%Note{tags: [&is_atom/1]}) == {:error, :function}
      assert admit(%Note{tags: Enum.to_list(1..200_000)}) == {:error, :too_large}
    end

    test "makes no script atom inside a struct: an atom that the vocabulary does not have is refused" do
      assert admit([:platinum]) == {:ok, [%Symbol{name: "platinum"}], 4}

      refusal = {:unknown_atom, "PBX.Account", ":platinum"}

      assert admit(%Account{name: "x", plan: :platinum, password: "y"}) == {:error, refusal}

      assert Door.words(refusal) ==
               "it holds a PBX.Account with the atom :platinum, " <>
                 "which the vocabulary of the dialect does not have"

      assert admit(%Note{tags: [%{platinum: 1}]}) ==
               {:error, {:unknown_atom, "PBX.Note", ":platinum"}}

      # Scripts do not see the secret of a call, and a message shows nothing
      # of it either: not what it holds, and not its name.
      hidden = {:unknown_atom, "PBX.Call", nil}

      assert admit(%Call{id: 1, secret: :"not a text"}) == {:error, hidden}
      assert admit(%Call{id: 1, secret: [%{deep: [:inside]}]}) == {:error, hidden}

      assert Door.words(hidden) ==
               "it holds a PBX.Call with an atom that the vocabulary of the dialect does not " <>
                 "have, in a field that scripts do not see"

      # A struct inside such a field is not named either.
      assert admit(%Call{id: 1, secret: %Account{name: "x", plan: :platinum, password: "y"}}) ==
               {:error, hidden}

      assert admit(Map.delete(%Call{id: 1, secret: "s"}, :secret)) ==
               {:error, {:invalid_struct, "PBX.Call", "without one of its fields"}}
    end

    test "lets a script atom that the host hands back stay one inside a struct" do
      note = %Note{tags: [%Symbol{name: "made_up"}, %Symbol{name: "tcp"}]}

      assert admit(note) == {:ok, %Note{tags: [%Symbol{name: "made_up"}, :tcp]}, 11}
    end

    test "hands the check a struct with its values in the form of a script" do
      # A range and a script atom are what a script holds, so the check sees them.
      assert admit(%Note{text: "x", tags: [1..3, %Symbol{name: "a"}]}) ==
               {:ok, %Note{text: "x", tags: [1..3, %Symbol{name: "a"}]}, 14}
    end
  end

  describe "the context" do
    test "hands structs to a script" do
      assert value("{@caller.host, @account.plan, is_struct(@call, PBX.Call)}") ==
               {"example.com", :paid, true}
    end

    test "takes the struct that it declares" do
      context = Keyword.put(@context, :caller, %Params{})

      assert {:error, %Error{reason: :bad_context} = error, _run} = start("1", context)

      assert error.message ==
               "the run cannot start: @caller must be a struct SIP.URI, " <>
                 "and the host gave %SIP.Params{transport: :udp, ttl: nil}"

      context = Keyword.put(@context, :caller, %{host: "example.com"})

      assert {:error, %Error{reason: :bad_context}, _run} = start("1", context)
    end

    test "takes a struct that the check of the host lets in" do
      context = Keyword.put(@context, :caller, %{@caller | host: "Not A Name"})

      assert {:error, %Error{reason: :bad_context} = error, _run} = start("1", context)

      assert error.message ==
               "the run cannot start: @caller cannot be handed to a script: " <>
                 "it holds a SIP.URI that its check refuses: host is a name"

      context = Keyword.put(@context, :call, %Call{id: 0, secret: "x"})

      assert {:error, %Error{message: message}, _run} = start("1", context)

      assert message ==
               "the run cannot start: @call cannot be handed to a script: " <>
                 "it holds a PBX.Call that its check refuses: this is not a call of the host"
    end

    test "takes an atom inside a struct that the vocabulary has" do
      context = Keyword.put(@context, :account, %Account{name: "x", plan: :gold, password: "y"})

      assert {:error, %Error{reason: :bad_context} = error, _run} = start("1", context)

      assert error.message ==
               "the run cannot start: @account cannot be handed to a script: it holds a " <>
                 "PBX.Account with the atom :gold, which the vocabulary of the dialect does not have"
    end
  end

  describe "a command" do
    test "is handed the struct that a script made, as a struct of the host" do
      assert value(~S|secure?(%SIP.URI{host: "a.b", scheme: :sips})|) == true
      assert value("secure?(@caller)") == false
      assert value(~S|echo(%SIP.URI{host: "a.b"})|) == %URI{host: "a.b"}
      assert value("echo([@call, @account])") == [@context[:call], @context[:account]]
    end

    test "gives a struct to a script" do
      assert value(~S|lookup("bob")|) == %URI{user: "bob", host: "example.com"}
      assert value(~S|lookup("bob").user|) == "bob"
      assert value(~S|lookup("nobody")|) == nil
      assert value("owner(@call).name") == "owner of 7"

      assert value("echo(owner(@call))") ==
               %Account{name: "owner of 7", plan: :paid, password: "s3cret"}
    end

    test "takes the struct that it declares" do
      error = error("secure?(%SIP.Params{})")

      assert error.reason == :bad_argument

      assert error.message ==
               "secure?/1: uri must be a struct SIP.URI, " <>
                 "but this is %SIP.Params{transport: :udp, ttl: nil}"

      assert error(~S|secure?(%{host: "a"})|).reason == :bad_argument
      assert error("owner(@caller)").message =~ "owner/1: call must be a struct PBX.Call"
    end

    test "is refused a result that is no valid struct" do
      for {how, words, more} <- [
            {"port", "it holds a SIP.URI that its check refuses: port is from 1 to 65535", ""},
            {"missing", "it holds a SIP.URI without its field :port", ""},
            {"extra", "it holds a SIP.URI with a field :extra that the struct does not have", ""},
            {"foreign", "it holds a struct Date, which the dialect does not expose", ""},
            {"nested", "it holds a SIP.Params that its check refuses: ttl is from 1 to 255", ""},
            {"pid", "it holds a process identifier", ""},
            {"atom",
             "it holds a PBX.Account with the atom :platinum, " <>
               "which the vocabulary of the dialect does not have", ""},
            {"inside",
             "it holds a PBX.Note with the atom :platinum, " <>
               "which the vocabulary of the dialect does not have", ""},
            {"check", "it holds a PBX.Note whose check failed inside the host application",
             ": ** (ArgumentError) the check raised"}
          ] do
        error = error(~s|broken("#{how}")|)

        assert error.reason == :bad_result
        assert error.message == "the result of broken/1 cannot be handed to a script: " <> words

        assert error.report.host.message ==
                 "broken/1 gave a value that a script cannot hold: " <> words <> more
      end

      assert [frame | _] = error(~S|broken("check")|).report.host.stack
      assert frame =~ "PBX.Note.validate/1"
    end
  end

  describe "an effect" do
    test "hands the host the structs of a script" do
      source = ~S"""
      uri = %SIP.URI{@caller | user: "bob"}
      answer = ring(uri, timeout: 30)
      {answer, transfer(@call, uri)}
      """

      assert {:waiting, %Request{effect: :ring, args: args}, run} = start(source)
      assert args == [%URI{user: "bob", host: "example.com"}, [timeout: 30]]

      assert {:waiting, %Request{effect: :transfer, args: args}, run} = Ampule.resume(run, :busy)
      assert args == [%Call{id: 7, secret: "s3cret"}, %URI{user: "bob", host: "example.com"}]

      assert {:done, {:busy, :ok}, _run} = Ampule.resume(run, :ok)
    end

    test "takes the struct that it declares" do
      error = error("ring(@caller.params)")

      assert error.reason == :bad_argument
      assert error.message =~ "ring/2: uri must be a struct SIP.URI"
    end

    test "is answered with a struct" do
      assert {:waiting, _request, run} = start(~S|ask("who?").host|)
      assert {:done, "b.c", _run} = Ampule.resume(run, %URI{host: "b.c"})
    end

    test "is not answered with a struct that is not valid" do
      assert {:waiting, _request, run} = start(~S|ask("who?")|)

      assert {:error, %Error{reason: :bad_answer} = error, _run} =
               Ampule.resume(run, %URI{host: "Not A Name"})

      assert error.message ==
               "the answer of the host to ask/1 cannot be handed to a script: " <>
                 "it holds a SIP.URI that its check refuses: host is a name"

      assert error.report.host == %{
               message:
                 "the answer to ask/1 is a value that a script cannot hold: " <>
                   "it holds a SIP.URI that its check refuses: host is a name",
               stack: []
             }

      assert {:error, %Error{reason: :bad_answer} = error, _run} =
               Ampule.resume(run, %Note{text: "raise"})

      assert error.report.host.message =~ "** (ArgumentError) the check raised"
      assert error.report.host.stack != []
      refute Report.format(error.report) =~ "the check raised"

      assert {:error, %Error{reason: :bad_answer}, _run} = Ampule.resume(run, ~D[2026-01-01])
    end
  end

  describe "the result of a script" do
    test "is the struct of the host" do
      assert {:done, %URI{} = uri, _run} = start(~S|%SIP.URI{host: "example.com", user: "alice"}|)
      assert uri == @caller
      assert URI.valid?(uri)
    end

    test "is counted as what it is" do
      {:done, _value, with_struct} = start("%SIP.Params{}")
      {:done, _value, with_number} = start("%SIP.Params{}\n1")

      # Nine parts of the struct against one of the number.
      assert (with_struct.steps - with_number.steps) in 6..9
    end
  end

  describe "the reference" do
    test "describes the structs for the people who write scripts" do
      reference = Dialect.reference(Dialplan)
      [_before, structs] = String.split(reference, "## Structs\n\n", parts: 2)
      [structs, _after] = String.split(structs, "\n\n## Commands", parts: 2)

      assert structs ==
               String.trim_trailing(~S"""
               ### `%SIP.URI{}`

               A SIP URI.

               A script can read its fields, match on it, build one with `%SIP.URI{field: value}` and change one with `%{value | field: value}`.

               - `scheme`, by default `:sip`
               - `user`
               - `host`, which must be given
               - `port`, by default `5060`
               - `params`, by default `%SIP.Params{transport: :udp, ttl: nil}`

               It has a text form, for `"#{value}"` and `to_string/1`.

               ### `%SIP.Params{}`

               The parameters of a URI.

               A script can read its fields, match on it, build one with `%SIP.Params{field: value}` and change one with `%{value | field: value}`.

               - `transport`, by default `:udp`
               - `ttl`

               ### `%PBX.Call{}`

               A call.

               A script can keep one, compare it and hand it on, and cannot look into it or make one.

               ### `%PBX.Account{}`

               A script can read its fields and match on it, and cannot make or change one.

               - `name`
               - `plan`

               ### `%PBX.Note{}`

               A note.

               A script can read its fields, match on it, build one with `%PBX.Note{field: value}` and change one with `%{value | field: value}`.

               - `text`, by default `""`
               - `tags`, by default `[]`

               It has a text form, for `"#{value}"` and `to_string/1`.
               """)
    end

    test "names the structs in the signatures, and shows nothing that the dialect keeps to itself" do
      reference = Dialect.reference(Dialplan)

      assert reference =~ "- `@caller :: SIP.URI.t()`"
      assert reference =~ "### `lookup(user :: text(max: 64)) :: SIP.URI.t() | nil`"
      assert reference =~ "### `transfer(call :: PBX.Call.t(), to :: SIP.URI.t()) :: :ok`"

      for hidden <- ~w(source secret password) do
        refute reference =~ hidden
      end

      assert reference =~
               "The host application knows the atoms `:answered`, `:busy`, `:free`, `:host`, " <>
                 "`:name`, `:paid`, `:params`, `:plan`, `:port`, `:scheme`, `:sip`, `:sips`, " <>
                 "`:tags`, `:tcp`, `:text`, `:timeout`, `:tls`, `:transport`, `:ttl`, `:udp`, " <>
                 "`:user`. A script can make up others of its own."
    end

    test "has no part about structs for a dialect without them" do
      refute Dialect.reference(%Dialect{}) =~ "Structs"
    end
  end
end
