defmodule Ampule.Test.IntactTest do
  use ExUnit.Case, async: true

  alias Ampule.Symbol
  alias Ampule.Test.Intact
  alias Ampule.Test.StructGenerators

  doctest Ampule.Test.Intact

  # The fuzz test of structs is as good as what Intact notices, so what it
  # says is written out here by hand.
  describe "problems/1" do
    test "has nothing to say about what a host could have made" do
      context = StructGenerators.context()

      for term <- [
            1,
            2.5,
            "text",
            :tcp,
            nil,
            [],
            {},
            %{},
            1..3,
            %Symbol{name: "zebra"},
            context[:caller],
            context[:call],
            context[:account],
            %PBX.Note{text: "fine", tags: [context[:call], %{"k" => [context[:account]]}]},
            %PBX.Note{text: "fine", tags: 5},
            %{%Symbol{name: "__struct__"} => %Symbol{name: "Elixir.PBX.Call"}, 1 => 2},
            [context[:caller] | [context[:call]]]
          ] do
        assert Intact.problems(term) == [], inspect(term)
      end
    end

    test "says what is wrong with a struct" do
      uri = %SIP.URI{host: "example.com"}
      call = %PBX.Call{id: 7, secret: "SECRET of call 7"}
      account = %PBX.Account{name: "alice", plan: :paid, password: "SECRET of alice"}

      for {term, problem} <- [
            {%{uri | scheme: :tcp}, "a SIP.URI whose scheme is not one"},
            {%{uri | user: ""}, "a SIP.URI whose user is not one"},
            {%{uri | host: "Not A Name"}, "a SIP.URI whose host is not one"},
            {%{uri | host: nil}, "a SIP.URI whose host is not one"},
            {%{uri | port: 65_536}, "a SIP.URI whose port is not one"},
            {%{uri | port: "5060"}, "a SIP.URI whose port is not one"},
            {%{uri | params: nil}, "a SIP.URI whose params is not one"},
            {%{uri | params: %SIP.Params{transport: :sip}},
             "a SIP.Params whose transport is not one"},
            {%SIP.Params{ttl: 256}, "a SIP.Params whose ttl is not one"},
            {%SIP.Params{source: "made by a script"}, "a SIP.Params whose source is not one"},
            {%{call | id: 0}, "a PBX.Call whose id is not one"},
            {%{call | secret: "made by a script"}, "a PBX.Call whose secret is not one"},
            {%{account | plan: :platinum}, "a PBX.Account whose plan is not one"},
            {%{account | password: "made by a script"},
             "a PBX.Account whose password is not one"},
            {%{account | name: 5}, "a PBX.Account whose name is not one"},
            {%PBX.Note{text: "raise"}, "a PBX.Note whose text is not one"},
            {%PBX.Note{text: 5}, "a PBX.Note whose text is not one"},
            {Map.delete(uri, :port), "a SIP.URI with other fields than it has"},
            {Map.put(call, :extra, 1), "a PBX.Call with other fields than it has"},
            {~D[2026-12-26], "a struct Date, which the dialect does not expose"},
            {%Parcel{}, "a struct Parcel, which the dialect does not expose"},
            {%{__struct__: 1}, "a struct without a name"}
          ] do
        assert problem in Intact.problems(term), inspect(term)
        assert problem in Intact.problems([1, %{"k" => {term}}]), inspect(term)
        assert problem in Intact.problems(%PBX.Note{tags: [term]}), inspect(term)
      end
    end

    test "says what is wrong with anything else" do
      for {term, problem} <- [
            {self(), "something that is not data"},
            {make_ref(), "something that is not data"},
            {&is_atom/1, "something that is not data"},
            {<<1::3>>, "something that is not data"},
            {[1 | 2], "a list that does not end in a list"},
            {%Symbol{name: 1}, "a script atom that is not a name"},
            {Map.put(%Symbol{name: "zebra"}, :more, 1), "a script atom that is not a name"},
            {%Symbol{name: "tcp"}, "a script atom with the name of an atom of the vocabulary"},
            {%Symbol{name: "nil"}, "a script atom with the name of an atom of the vocabulary"},
            {%Range{first: 1, last: 2, step: 0}, "a range that is not one"},
            {%{__struct__: Range, first: 1}, "a range that is not one"}
          ] do
        assert Intact.problems(term) == [problem], inspect(term)
        assert Intact.problems(%{1 => [term]}) == [problem], inspect(term)
      end
    end

    test "finds what a hidden field holds wherever it is not hidden" do
      secret = "the SECRET of call 7"
      problem = "a text with something hidden in it"

      for term <- [
            secret,
            [secret],
            {1, secret},
            %{secret => 1},
            %{1 => secret},
            %Symbol{name: secret},
            %PBX.Note{text: secret},
            %PBX.Note{tags: [secret]},
            %PBX.Account{name: secret, plan: :paid, password: secret},
            %SIP.URI{host: "example.com", user: secret}
          ] do
        assert problem in Intact.problems(term), inspect(term)
      end

      # A hidden field holds it, and that is where it belongs.
      assert Intact.problems(%PBX.Call{id: 7, secret: secret}) == []
      assert Intact.problems(%SIP.Params{source: secret}) == []
    end
  end

  describe "watch/0, witness/1 and seen/0" do
    test "count the structs and keep what is wrong, for the process that watches" do
      assert Intact.witness(%PBX.Call{id: 0, secret: nil}) == :ok
      assert Intact.seen() == {0, []}

      assert Intact.watch() == :ok
      Intact.witness([%SIP.URI{host: "example.com"}, %PBX.Note{}])
      Intact.witness(%PBX.Call{id: 0, secret: "SECRET"})
      Intact.witness(%PBX.Call{id: -1, secret: "SECRET"})
      assert Intact.seen() == {5, ["a PBX.Call whose id is not one"]}

      assert Intact.watch() == :ok
      assert Intact.seen() == {0, []}
    end

    test "see what the commands of the dialect are handed" do
      Intact.watch()

      source = ~S"""
      uri = %SIP.URI{host: "example.com"}
      {echo([uri, @call]), secure?(uri), owner(@call).name}
      """

      assert {:ok, {[%SIP.URI{}, %PBX.Call{}], false, "owner of 7"}} =
               Ampule.eval(source,
                 dialect: Ampule.Test.Dialplan,
                 context: StructGenerators.context()
               )

      # A URI with its parameters and a call, a URI with its parameters, a call.
      assert Intact.seen() == {6, []}
    end
  end
end
