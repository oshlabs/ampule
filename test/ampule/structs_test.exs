defmodule Ampule.StructsTest do
  @moduledoc false
  # The structs of the host in a script: what a script can do with one, and what
  # it cannot. test/ampule/struct_host_test.exs has the side of the host, and
  # test/ampule/struct_storage_test.exs what is stored.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Dialplan
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  @caller %URI{user: "alice", host: "example.com"}

  defp value(source, opts \\ []),
    do: value!(source, Keyword.merge([dialect: Dialplan, context: Dialplan.context()], opts))

  defp error(source, opts \\ []),
    do: error!(source, Keyword.merge([dialect: Dialplan, context: Dialplan.context()], opts))

  defp diagnostic(source), do: diagnostic!(source, dialect: Dialplan)

  # The steps that a script takes.
  defp steps(source) do
    {:done, _value, run} =
      source |> compile!(dialect: Dialplan) |> Ampule.run(context: Dialplan.context())

    run.steps
  end

  describe "a script builds a struct" do
    test "with the fields that it writes, and the defaults for the others" do
      assert value(~S|%SIP.URI{host: "example.com"}|) == %URI{host: "example.com"}
      assert value(~S|%SIP.Params{}|) == %Params{}
      assert value(~S|%PBX.Note{}|) == %Note{text: "", tags: []}

      assert value(~S|%SIP.URI{scheme: :sips, user: "bob", host: "a.b", port: 5061}|) ==
               %URI{scheme: :sips, user: "bob", host: "a.b", port: 5061}
    end

    test "with structs inside" do
      assert value(~S|%SIP.URI{host: "a.b", params: %SIP.Params{transport: :tls, ttl: 9}}|) ==
               %URI{host: "a.b", params: %Params{transport: :tls, ttl: 9}}

      assert value(~S|%PBX.Note{tags: [%SIP.Params{}, {@call, @caller}]}|) ==
               %Note{tags: [%Params{}, {%Call{id: 7, secret: "s3cret"}, @caller}]}
    end

    test "from the values of expressions, in the order they are written" do
      source = ~S"""
      host = "example"
      %SIP.URI{host: host <> ".com", port: 5000 + 60, user: if(true, do: "bob")}
      """

      assert value(source) == %URI{user: "bob", host: "example.com", port: 5060}

      assert error(~S|%SIP.URI{host: raise("first"), port: raise("second")}|).message ==
               "first"
    end

    test "and the host is handed a struct of its own module" do
      built = value(~S|%SIP.URI{host: "example.com"}|)

      assert is_struct(built, URI)
      assert URI.valid?(built)
      assert Map.keys(built) == Map.keys(%URI{host: "x"})
    end

    test "that holds what a script holds: an atom of its own is a script atom" do
      assert value(~S|%PBX.Note{tags: [:tcp, :made_up]}|) ==
               %Note{tags: [:tcp, %Symbol{name: "made_up"}]}
    end

    test "and the default of a field that it cannot see stays what it is" do
      assert value(~S|%SIP.Params{transport: :tcp}|) ==
               %Params{transport: :tcp, ttl: nil, source: nil}
    end
  end

  describe "a script reads a struct" do
    test "field by field" do
      assert value("@caller.host") == "example.com"
      assert value("@caller.user") == "alice"
      assert value("@caller.params.transport") == :udp
      assert value("@account.name") == "Alice"
      assert value(~S|%SIP.URI{host: "a.b"}.port|) == 5060
      assert value("uri = @caller\n{uri.scheme, uri.port}") == {:sip, 5060}
    end

    test "in a guard" do
      source = ~S"""
      def secure(uri) when uri.scheme == :sips, do: true
      def secure(uri) when uri.port == 5060, do: :plain
      {secure(@caller), secure(%SIP.URI{@caller | scheme: :sips})}
      """

      assert value(source) == {%Symbol{name: "plain"}, true}
    end

    test "and a field that the struct does not have is an error" do
      error = error("@caller.hots")

      assert error.reason == :no_field
      assert error.message == "SIP.URI has no field :hots"
      assert error.report.hint == "did you mean :host?"

      error = error("@caller.display")

      assert error.message == "SIP.URI has no field :display"
      assert error.report.hint == "its fields are :scheme, :user, :host, :port, :params"
    end

    test "and so is a field of something that is no struct" do
      assert error("@caller.host.size").message ==
               ~S|"example.com" is not a map, so it has no key :size|
    end
  end

  describe "a script changes a struct" do
    test "with the name of the struct" do
      assert value("%SIP.URI{@caller | port: 5061}") == %{@caller | port: 5061}

      assert value(~S'%SIP.URI{@caller | port: 5061, user: "bob"}') ==
               %{@caller | port: 5061, user: "bob"}
    end

    test "and without it, as a map is changed" do
      assert value("%{@caller | port: 5061}") == %{@caller | port: 5061}

      assert value("%{@caller | params: %{@caller.params | transport: :tcp}}") ==
               %{@caller | params: %Params{transport: :tcp}}
    end

    test "and the struct that it had is what it was" do
      source = ~S"""
      first = %PBX.Note{text: "one"}
      second = %{first | text: "two"}
      {first.text, second.text}
      """

      assert value(source) == {"one", "two"}
    end

    test "and what the struct holds out of sight stays in it" do
      caller = %{@caller | params: %Params{source: "transport=udp"}}
      context = Keyword.put(Dialplan.context(), :caller, caller)

      assert value("%{@caller.params | transport: :tcp}", context: context) ==
               %Params{transport: :tcp, source: "transport=udp"}
    end

    test "only when it is that struct" do
      error = error("%SIP.URI{5 | port: 1}")

      assert error.reason == :not_a_struct

      assert error.message ==
               "%SIP.URI{struct | field: value} changes a SIP.URI, but this is 5"

      assert error("%SIP.URI{%SIP.Params{} | port: 1}").message ==
               "%SIP.URI{struct | field: value} changes a SIP.URI, " <>
                 "but this is %SIP.Params{transport: :udp, ttl: nil}"

      assert error("%SIP.URI{%{port: 1} | port: 2}").reason == :not_a_struct
    end

    test "only in the fields that it has" do
      error = error(~S'%{@caller | hots: "x"}')

      assert error.reason == :no_field
      assert error.message == "SIP.URI has no field :hots"
      assert error.report.hint == "did you mean :host?"

      error = error(~S'%{@caller | "host" => "x"}')

      assert error.message == ~S|SIP.URI has no field "host"|
      assert error.report.hint == "its fields are :scheme, :user, :host, :port, :params"

      assert error(~S'key = :host; %{@caller | key => "x", 5 => 1}').message ==
               "SIP.URI has no field 5"

      assert value(~S'key = :host; %{@caller | key => "x.y"}') == %{@caller | host: "x.y"}
    end
  end

  describe "a script matches a struct" do
    test "by its name" do
      source = ~S"""
      case @caller do
        %SIP.Params{} -> :params
        %{host: host} -> {:map, host}
        %SIP.URI{} -> :uri
      end
      """

      assert value(source) == %Symbol{name: "uri"}
    end

    test "and by its fields" do
      source = ~S"""
      %SIP.URI{user: user, params: %SIP.Params{transport: transport}} = @caller
      {user, transport}
      """

      assert value(source) == {"alice", :udp}

      assert value(~S|%SIP.URI{host: "example.com", port: port} = @caller; port|) == 5060

      error = error(~S|%SIP.URI{host: "other"} = @caller|)

      assert error.reason == :no_match

      assert error.message ==
               ~S|the pattern on the left does not match %SIP.URI{scheme: :sip, user: "alice", | <>
                 ~S|host: "example.com", ...}|
    end

    test "with a pinned value, and with a guard" do
      source = ~S"""
      host = "example.com"

      case @caller do
        %SIP.URI{host: ^host, port: port} when port > 6000 -> :high
        %SIP.URI{host: ^host, port: port} -> port
      end
      """

      assert value(source) == 5060
    end

    test "in the parameters of a function" do
      source = ~S"""
      def host(%SIP.URI{host: host}), do: host
      def host(%PBX.Call{}), do: :call
      def host(_other), do: :other

      {host(@caller), host(@call), host(@account), (fn %SIP.URI{port: port} -> port end).(@caller)}
      """

      assert value(source) ==
               {"example.com", %Symbol{name: "call"}, %Symbol{name: "other"}, 5060}
    end

    test "and a pattern of a map does not match it, as a pattern of it matches no map" do
      assert error("%{} = @caller").reason == :no_match
      assert error("%{host: host} = @caller").reason == :no_match
      assert error(~S|%SIP.URI{} = %{host: "example.com"}|).reason == :no_match

      assert error("%SIP.URI{} = @call").message ==
               "the pattern on the left does not match %PBX.Call{}"
    end

    test "with the same struct on both sides of =" do
      assert value(~S|%SIP.Params{transport: t} = %SIP.Params{transport: :tls}; t|) == :tls
    end
  end

  describe "is_struct" do
    test "says whether a value is a struct" do
      source =
        "[is_struct(@caller), is_struct(@call), is_struct(%{}), is_struct(1..2), " <>
          "is_struct(:atom), is_struct(fn -> 1 end), is_struct(nil)]"

      assert value(source) == [true, true, false, false, false, false, false]
    end

    test "says whether a value is a struct with a name" do
      source =
        "[is_struct(@caller, SIP.URI), is_struct(@caller, SIP.Params), is_struct(%{}, SIP.URI), " <>
          "is_struct(@call, PBX.Call), is_struct(1, PBX.Call)]"

      assert value(source) == [true, false, false, true, false]
    end

    test "is a test of a guard" do
      source = ~S"""
      def kind(value) when is_struct(value, SIP.URI), do: :uri
      def kind(value) when is_struct(value), do: :struct
      def kind(value) when is_map(value), do: :map
      def kind(_value), do: :other

      [kind(@caller), kind(@call), kind(%{}), kind(1)]
      """

      assert value(source) ==
               Enum.map(~w(uri struct map other), &%Symbol{name: &1})
    end

    test "takes the name of a struct of the dialect" do
      assert diagnostic("is_struct(@caller, Nope)").message ==
               "struct Nope is not part of this dialect"

      assert diagnostic("name = 1\nis_struct(@caller, name)").message ==
               "is_struct takes the name of a struct as its second argument, " <>
                 "as in is_struct(value, Name)"

      assert diagnostic("is_struct()").message == "undefined function is_struct/0"
    end
  end

  describe "a struct is no map" do
    test "for the tests and the functions of the language" do
      assert value("is_map(@caller)") == false
      assert error("map_size(@caller)").reason == :bad_argument
      assert error("is_map_key(@caller, :host)").reason == :bad_argument
    end

    test "for the library" do
      for call <- [
            "Map.get(@caller, :host)",
            "Map.keys(@caller)",
            "Map.to_list(@caller)",
            "Map.put(@caller, :port, 1)",
            "Map.merge(@caller, %{port: 1})",
            "Enum.to_list(@caller)",
            "Enum.count(@caller)",
            "Map.delete(@call, :id)"
          ] do
        error = error(call)
        assert error.reason in [:bad_argument, :no_function_clause], call
        refute error.message =~ "s3cret"
      end
    end

    test "and cannot be a key of one" do
      assert error("%{@caller => 1}").reason == :not_a_key
      assert error("Map.put(%{}, @call, 1)").reason in [:not_a_key, :bad_argument]
    end

    test "and can be a value of one, an element of a list and of a tuple" do
      assert value("Map.put(%{}, :a, @caller).a.host") == "example.com"
      assert value("{@call, [@caller]}") == {%Call{id: 7, secret: "s3cret"}, [@caller]}

      assert value(~S|Enum.map([@caller, %SIP.URI{host: "b"}], fn uri -> uri.host end)|) ==
               ["example.com", "b"]
    end
  end

  describe "two structs" do
    test "are equal when they are the same struct with the same in it" do
      assert value(~S|%SIP.URI{host: "a"} == %SIP.URI{host: "a"}|) == true
      assert value(~S|%SIP.URI{host: "a"} == %SIP.URI{host: "b"}|) == false
      assert value(~S|%SIP.URI{host: "a"} != %SIP.URI{host: "b"}|) == true
      assert value("@caller == %{@caller | port: 5060}") == true
      assert value("@call == @call") == true
      assert value("%SIP.Params{} == %{transport: :udp, ttl: nil}") == false
      assert value("%PBX.Note{} == %SIP.Params{}") == false
    end

    test "are found in a list" do
      source = ~S"""
      [a, b] = [%PBX.Note{}, %PBX.Note{text: "x"}]
      {a in [b, a], [a, b] -- [a] == [b], length(Enum.uniq([a, b, a])), Enum.member?([b], a)}
      """

      assert value(source) == {true, true, 2, false}
    end

    test "have no order" do
      error = error("@caller < @caller")

      assert error.reason == :not_ordered
      assert error("Enum.sort([@call, @call])").reason == :not_ordered
    end
  end

  describe "the text of a struct" do
    test "is what the host makes of it" do
      assert value(~S|"to #{@caller}"|) == "to sip:alice@example.com:5060;transport=udp"
      assert value("to_string(@caller)") == "sip:alice@example.com:5060;transport=udp"
      assert value(~S|"#{%PBX.Note{text: "hi"}}!"|) == "note: hi!"
    end

    test "is not there for a struct that the dialect names no function for" do
      error = error(~S|"#{%SIP.Params{}}"|)

      assert error.reason == :not_for_text

      assert error.message ==
               ~S|%SIP.Params{transport: :udp, ttl: nil} cannot be put into a text with #{}|

      assert error("to_string(@call)").message ==
               "to_string needs a text, a number or an atom, but this is %PBX.Call{}"
    end

    test "is not what the functions of the library that join texts ask for" do
      assert error(~S|Enum.join([%PBX.Note{text: "hi"}], ",")|).message ==
               "Enum.join needs texts, numbers and atoms to join, " <>
                 ~S|but this is %PBX.Note{text: "hi", tags: []}|
    end

    test "counts against the limit of a text" do
      # The dialect of these tests lets a text have 4096 bytes.
      source = ~S"""
      note = %PBX.Note{text: String.duplicate("a", 2_000)}
      "#{note}#{note}#{note}"
      """

      assert error(source).reason == :value_too_large
    end

    test "costs steps for the struct that the host is handed and for the text" do
      small = steps(~S|note = %PBX.Note{text: "a"}; "#{note}"|)

      large =
        steps(~S|note = %PBX.Note{text: "a", tags: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]}; "#{note}"|)

      # Ten numbers more: twenty parts when the struct is built, twenty when it
      # is handed over for its text, and ten steps to write them.
      assert (large - small) in 50..60
    end
  end

  describe "inspect" do
    test "shows a struct with the fields that a script can read" do
      assert value("inspect(@caller)") ==
               ~S|%SIP.URI{scheme: :sip, user: "alice", host: "example.com", port: 5060, | <>
                 "params: %SIP.Params{transport: :udp, ttl: nil}}"

      assert value("inspect([@call, @account])") ==
               ~S|[%PBX.Call{}, %PBX.Account{name: "Alice", plan: :paid}]|
    end
  end

  describe "a struct that a script cannot look into" do
    test "is kept, compared, matched by its name and handed on" do
      assert value("call = @call\n{call == @call, is_struct(call, PBX.Call)}") == {true, true}
      assert value("%PBX.Call{} = @call\n:ok") == :ok
      assert value("echo(@call)") == %Call{id: 7, secret: "s3cret"}
      assert value("[@call]") == [%Call{id: 7, secret: "s3cret"}]
    end

    test "has no field for a script" do
      error = error("@call.id")

      assert error.reason == :no_field
      assert error.message == "a script cannot look into a PBX.Call"
      assert error.report.hint == nil

      assert diagnostic("%PBX.Call{id: id} = @call").message ==
               "a script cannot look into a PBX.Call"
    end

    test "is not made and not changed by a script" do
      assert diagnostic("%PBX.Call{id: 1}").message ==
               "a script cannot build or change a PBX.Call in this dialect"

      assert diagnostic("%PBX.Call{}").message ==
               "a script cannot build or change a PBX.Call in this dialect"

      assert diagnostic("%PBX.Call{@call | id: 1}").message ==
               "a script cannot build or change a PBX.Call in this dialect"

      error = error("%{@call | id: 9}")

      assert error.reason == :cannot_build
      assert error.message == "a script cannot build or change a PBX.Call in this dialect"
    end

    test "shows nothing of itself" do
      assert value("inspect(@call)") == "%PBX.Call{}"

      error = error("call = @call\n1 + call")

      assert error.message == "arithmetic needs numbers, but this is 1 and %PBX.Call{}"
      assert error.report.variables == [{"call", "%PBX.Call{}"}]
      refute Report.format(error.report) =~ "s3cret"
    end
  end

  describe "a field that the dialect keeps to itself" do
    test "is not read" do
      error = error("@account.password")

      assert error.reason == :no_field
      assert error.message == "PBX.Account has no field :password"
      assert error.report.hint == "its fields are :name, :plan"

      assert error("%SIP.Params{}.source").message == "SIP.Params has no field :source"
    end

    test "is not matched and not set" do
      diagnostic = diagnostic("%PBX.Account{password: password} = @account")

      assert diagnostic.message == "PBX.Account has no field :password"
      assert diagnostic.hint == "its fields are :name, :plan"

      assert diagnostic(~S|%SIP.Params{source: "x"}|).message ==
               "SIP.Params has no field :source"

      assert error(~S'%{@caller.params | source: "x"}').message ==
               "SIP.Params has no field :source"
    end

    test "is not shown" do
      assert value("inspect(@account)") == ~S|%PBX.Account{name: "Alice", plan: :paid}|

      error = error("account = @account\naccount.nam")

      assert error.report.hint == "did you mean :name?"
      assert error.report.variables == [{"account", ~S|%PBX.Account{name: "Alice", plan: :paid}|}]
      refute Report.format(error.report) =~ "hunter2"
    end

    test "is in the struct that the host is handed" do
      assert value("@account") == %Account{name: "Alice", plan: :paid, password: "hunter2"}
    end
  end

  describe "a struct that a script reads and does not make" do
    test "is not built and not changed" do
      assert diagnostic(~S|%PBX.Account{name: "x"}|).message ==
               "a script cannot build or change a PBX.Account in this dialect"

      error = error("%{@account | plan: :free}")

      assert error.reason == :cannot_build
      assert error.message == "a script cannot build or change a PBX.Account in this dialect"
    end
  end

  describe "the check of the host" do
    test "refuses a struct that is not valid, with its message" do
      error = error(~S|%SIP.URI{host: "Bad Host"}|)

      assert error.reason == :invalid_struct
      assert error.message == "this is not a valid SIP.URI: host is a name"
      assert error.report.at.line == 1
      assert error.report.host == nil

      assert error("%SIP.Params{ttl: 0}").message ==
               "this is not a valid SIP.Params: ttl is from 1 to 255"

      assert error("%SIP.URI{host: 5}").message == "this is not a valid SIP.URI: host is a name"
    end

    test "is asked about every change" do
      assert error("%{@caller | port: 0}").message ==
               "this is not a valid SIP.URI: port is from 1 to 65535"

      assert error("%SIP.URI{@caller | port: 70_000}").reason == :invalid_struct
      assert error("%{@caller | params: %{transport: :udp, ttl: nil}}").reason == :invalid_struct
    end

    test "sees an atom that a script made up as what it is" do
      assert error("%SIP.Params{transport: :pigeon}").message ==
               "this is not a valid SIP.Params: transport is :udp, :tcp or :tls"
    end

    test "gives a message of one line that is not long" do
      assert error(~S|%PBX.Note{text: "lines"}|).message ==
               "this is not a valid PBX.Note: one two three"

      message = error(~S|%PBX.Note{text: "long"}|).message

      assert message ==
               "this is not a valid PBX.Note: " <>
                 String.trim(String.duplicate("long ", 40)) <> "..."

      message = error(~S|%PBX.Note{text: "bytes"}|).message

      assert String.valid?(message)
      assert message == "this is not a valid PBX.Note: " <> String.duplicate("é", 100) <> "..."
    end

    test "that fails ends the run, and the host developer reads why" do
      for {text, raised} <- [
            {"raise", "** (ArgumentError) the check raised"},
            {"throw", "** (throw) :thrown"},
            {"exit", "** (exit) :gone"},
            {"other", "the check of PBX.Note gave neither :ok nor {:error, message}"}
          ] do
        error = error(~s|%PBX.Note{text: "#{text}"}|)

        assert error.reason == :check_failed
        assert error.message == "the check of PBX.Note failed inside the host application"
        assert error.report.host.message == raised
        refute Report.format(error.report) =~ raised
      end

      [frame | _] = error(~S|%PBX.Note{text: "raise"}|).report.host.stack
      assert frame =~ "PBX.Note.validate/1"
    end

    test "is not asked about a struct that holds a function" do
      error = error("%SIP.URI{host: fn -> 1 end}")

      assert error.reason == :struct_cannot_hold
      assert error.message == "a SIP.URI cannot hold a function or a regular expression"

      assert error("%PBX.Note{tags: [%{f: &is_atom/1}]}").reason == :struct_cannot_hold
      assert error("%{%PBX.Note{} | tags: {fn -> 1 end}}").reason == :struct_cannot_hold
    end

    test "is not asked about a struct that is too large" do
      source = ~S"""
      a = Enum.to_list(1..200)
      b = [a, a, a, a, a, a, a, a, a, a]
      c = [b, b, b, b, b, b, b, b, b, b]
      %PBX.Note{tags: c}
      """

      error = error(source, limits: [value_parts: 10_000])

      assert error.reason == :struct_too_large

      assert error.message ==
               "this PBX.Note would have more than 10000 parts, " <>
                 "and a struct can have that many at most"
    end

    test "costs a step for every part of the struct" do
      small = steps(~S|%PBX.Note{text: "a"}|)
      large = steps(~S|%PBX.Note{text: "a", tags: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]}|)

      # Ten numbers more: twenty parts of the struct, ten steps to write them,
      # and twenty parts of the result on its way out.
      assert (large - small) in 50..60

      changed = steps(~S'note = %PBX.Note{text: "a"}; %{note | text: "b"}')
      # The struct is measured and checked again: seven parts, and a variable.
      assert (changed - small) in 8..16
    end
  end

  describe "the compiler" do
    test "knows the structs of the dialect" do
      diagnostic = diagnostic(~S|%SIP.URL{host: "a"}|)

      assert diagnostic.message == "struct SIP.URL is not part of this dialect"
      assert diagnostic.hint == "did you mean SIP.URI?"
      assert {diagnostic.line, diagnostic.column} == {1, 1}

      assert diagnostic("%Nope{}").message == "struct Nope is not part of this dialect"
      assert diagnostic("%Nope{} = 1").message == "struct Nope is not part of this dialect"

      assert diagnostic!(~S|%SIP.URI{host: "a"}|).message ==
               "struct SIP.URI is not part of this dialect"
    end

    test "knows their fields" do
      diagnostic = diagnostic(~S|%SIP.URI{hots: "x", host: "a"}|)

      assert diagnostic.message == "SIP.URI has no field :hots"
      assert diagnostic.hint == "did you mean :host?"

      diagnostic = diagnostic("%SIP.URI{display: d} = @caller")

      assert diagnostic.message == "SIP.URI has no field :display"
      assert diagnostic.hint == "its fields are :scheme, :user, :host, :port, :params"

      assert diagnostic(~S|%SIP.URI{host: "a", host: "b"}|).message ==
               "the field :host stands twice"

      assert diagnostic(~S'%SIP.URI{@caller | port: 1, port: 2}').message ==
               "the field :port stands twice"

      assert diagnostic(~S|%SIP.URI{"host" => "a"}|).message ==
               "a field of a struct is written as its name, as in %SIP.URI{name: value}"
    end

    test "knows the fields that must be given" do
      assert diagnostic("%SIP.URI{}").message == "a SIP.URI is built with its field :host"
      assert diagnostic("%SIP.URI{port: 1}").message == "a SIP.URI is built with its field :host"
      assert value("%SIP.URI{} = @caller\n:ok") == :ok
    end

    test "takes a struct with its name, and a name for nothing else" do
      assert diagnostic("x = 1\n%x{}").message ==
               "a struct is written with its name, as in %Name{field: value}"

      assert diagnostic("%SIP.URI{u | port: 1} = @caller").message ==
               "a pattern cannot change a struct"

      diagnostic = diagnostic("uri = SIP.URI")

      assert diagnostic.message == "SIP.URI is the name of a module, and a module is not a value"
      assert diagnostic.hint == "a struct is written with %, as in %SIP.URI{}"

      diagnostic = diagnostic("%{__struct__: String}")

      assert diagnostic.message == "String is the name of a module, and a module is not a value"
      assert diagnostic.hint == nil
    end

    test "writes the key of a struct as an atom of its own, which is not that key" do
      key = %Symbol{name: "__struct__"}

      assert value(":__struct__") == key
      assert value("%{__struct__: 1}") == %{key => 1}
      assert value("[__struct__: 1]") == [{key, 1}]
      refute is_struct(value("%{__struct__: 1}"))

      assert error("@caller.__struct__").message == "SIP.URI has no field :__struct__"
      assert error("%{@caller | __struct__: 1}").reason == :no_field
      assert error("%{__struct__: name} = @caller").reason == :no_match
      assert error(~S'key = "__struct__"; %{@caller | key => 1}').reason == :no_field
    end
  end
end
