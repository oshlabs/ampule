defmodule Ampule.Test.DoorCheckerTest do
  use ExUnit.Case, async: true

  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Test.DoorChecker

  doctest Ampule.Test.DoorChecker

  # The checker is what the door is held to, so what it says is written out here
  # by hand for one term of every kind.
  test "lets a range in as four parts" do
    assert DoorChecker.check(1..2, %{}, Limits.new()) == {:ok, 1..2, 4}
    assert DoorChecker.check([9..0//-3], %{}, Limits.new()) == {:ok, [9..0//-3], 6}
    assert DoorChecker.check(1..2, %{}, Limits.new(value_parts: 3)) == {:refused, [:too_large]}
  end

  test "names every reason that a term has" do
    limits = Limits.new(value_bytes: 8, integer_bits: 16)
    port = :erlang.list_to_port(~c"#Port<0.1>")

    for {term, reasons} <- [
          {65_536, [:whole_number_too_large]},
          {-65_536, [:whole_number_too_large]},
          {"123456789", [:too_large]},
          {<<1::3>>, [:bitstring]},
          {[1 | 2], [:improper_list]},
          {%{[1] => 1}, [:map_key]},
          {%{{1} => 1}, [:map_key]},
          {%{%{} => 1}, [:map_key]},
          {%{:a => 1, %Symbol{name: "a"} => 2}, [:same_name_twice]},
          {%Symbol{name: 1}, [:invalid_symbol]},
          {%Symbol{name: <<255>>}, [:invalid_symbol]},
          {%Symbol{name: String.duplicate("é", 256)}, [:invalid_symbol]},
          {Map.put(%Symbol{name: "a"}, :more, 1), [:invalid_symbol]},
          {%{__struct__: Symbol}, [:invalid_symbol]},
          {~D[2026-12-26], [{:struct, "Date"}]},
          {%{__struct__: 1}, [{:struct, nil}]},
          {1..65_536, [:invalid_range]},
          {%Range{first: 1, last: 2, step: 0}, [:invalid_range]},
          {%Range{first: 1.0, last: 2, step: 1}, [:invalid_range]},
          {Map.put(1..2, :more, 1), [:invalid_range]},
          {%{__struct__: Range, first: 1}, [:invalid_range]},
          {%{(1..2) => 1}, [:map_key]},
          {self(), [:process_identifier]},
          {make_ref(), [:reference]},
          {port, [:port]},
          {&is_atom/1, [:function]},
          {[{self(), 65_536}, %{1 => make_ref()}, [3 | <<1::1>>]],
           [:improper_list, :process_identifier, :reference, :whole_number_too_large]}
        ] do
      assert DoorChecker.check(term, %{}, limits) == {:refused, reasons}
    end
  end

  test "gives the value in the form of a script, and its parts" do
    names = %{"ok" => :ok, "nil" => nil}
    limits = Limits.new()

    for {term, value, parts} <- [
          {1, 1, 1},
          {65_535, 65_535, 1},
          {1.5, 1.5, 1},
          {"12345678", "12345678", 2},
          {:ok, :ok, 1},
          {nil, nil, 1},
          {:other, %Symbol{name: "other"}, 1},
          {%Symbol{name: "ok"}, :ok, 1},
          {%Symbol{name: "a name of 20 bytes."}, %Symbol{name: "a name of 20 bytes."}, 3},
          {[], [], 1},
          {[:ok, [:a]], [:ok, [%Symbol{name: "a"}]], 7},
          {{}, {}, 1},
          {{:a, 1}, {%Symbol{name: "a"}, 1}, 3},
          {%{}, %{}, 1},
          {%{:a => :ok, 1 => [2]}, %{%Symbol{name: "a"} => :ok, 1 => [2]}, 7}
        ] do
      assert DoorChecker.check(term, names, limits) == {:ok, value, parts}
    end
  end

  test "says that a term is too large by its parts in the form of a script" do
    names = %{"a name of 20 bytes." => :"a name of 20 bytes."}
    long = :"a name of 20 bytes."

    assert DoorChecker.check([long], %{}, Limits.new(value_parts: 4)) == {:refused, [:too_large]}
    assert {:ok, _value, 5} = DoorChecker.check([long], %{}, Limits.new(value_parts: 5))
    assert {:ok, [^long], 3} = DoorChecker.check([long], names, Limits.new(value_parts: 3))
  end

  describe "with the structs of a dialect" do
    defp structs do
      %{
        SIP.URI => &SIP.URI.validate/1,
        SIP.Params => &SIP.Params.validate/1,
        PBX.Account => nil,
        PBX.Note => &PBX.Note.validate/1
      }
    end

    defp names do
      for atom <- [nil, :sip, :sips, :udp, :tcp, :paid],
          into: %{},
          do: {Atom.to_string(atom), atom}
    end

    test "lets a struct in as the map that it is" do
      uri = %SIP.URI{host: "example.com"}

      # 3 for the struct, a part for each of its 5 fields, 3 values of one part,
      # a text of 11 bytes, which is 2, and the parameters, which are 3 + 3 + 3.
      assert DoorChecker.check(uri, names(), Limits.new(), structs()) == {:ok, uri, 22}
      assert {:refused, [:too_large]} = DoorChecker.check(uri, names(), limits(21), structs())
      assert {:ok, ^uri, 22} = DoorChecker.check(uri, names(), limits(22), structs())
    end

    test "gives a name of the vocabulary in its one form" do
      uri = %SIP.URI{host: "example.com", scheme: %Symbol{name: "sips"}}

      assert {:ok, %SIP.URI{scheme: :sips}, 22} =
               DoorChecker.check(uri, names(), Limits.new(), structs())
    end

    test "names every reason that a struct has" do
      uri = %SIP.URI{host: "example.com"}
      account = %PBX.Account{name: "alice", plan: :paid, password: "x"}

      for {term, reasons} <- [
            {%{uri | port: 0}, [{:invalid_struct, "SIP.URI"}]},
            {%{uri | params: %SIP.Params{ttl: 0}}, [{:invalid_struct, "SIP.Params"}]},
            {Map.delete(uri, :port), [{:invalid_struct, "SIP.URI"}]},
            {Map.put(uri, :extra, 1), [{:invalid_struct, "SIP.URI"}]},
            {Map.put(uri, :extra, self()), [:process_identifier, {:invalid_struct, "SIP.URI"}]},
            {%{account | plan: :platinum}, [{:unknown_atom, "PBX.Account", ":platinum"}]},
            {%{account | name: %{free: [:"two words"]}},
             [
               {:unknown_atom, "PBX.Account", ":\"two words\""},
               {:unknown_atom, "PBX.Account", ":free"}
             ]},
            {%PBX.Note{tags: [%{uri | user: :somebody}]},
             [{:unknown_atom, "SIP.URI", ":somebody"}]},
            {%PBX.Note{text: "raise"}, [{:check_failed, "PBX.Note"}]},
            {%PBX.Note{text: "throw"}, [{:check_failed, "PBX.Note"}]},
            {%PBX.Note{text: "exit"}, [{:check_failed, "PBX.Note"}]},
            {%PBX.Note{text: "other"}, [{:check_failed, "PBX.Note"}]},
            {%PBX.Note{text: "long"}, [{:invalid_struct, "PBX.Note"}]},
            {%PBX.Note{tags: [~D[2026-12-26]]}, [{:struct, "Date"}]},
            {%PBX.Call{id: 7, secret: "x"}, [{:struct, "PBX.Call"}]},
            {[%{uri | port: 0}, %PBX.Note{tags: [make_ref()]}],
             [:reference, {:invalid_struct, "SIP.URI"}]}
          ] do
        assert DoorChecker.check(term, names(), Limits.new(), structs()) == {:refused, reasons}
      end
    end

    test "lets an atom outside of the vocabulary be a script atom where no struct is around it" do
      account = %PBX.Account{name: "alice", plan: :paid, password: "x"}

      assert {:ok, [%Symbol{name: "platinum"}, ^account], _parts} =
               DoorChecker.check([:platinum, account], names(), Limits.new(), structs())
    end

    defp limits(parts), do: Limits.new(value_parts: parts)
  end
end
