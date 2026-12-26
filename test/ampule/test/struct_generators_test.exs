defmodule Ampule.Test.StructGeneratorsTest do
  use ExUnit.Case, async: true

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Test.Dialplan
  alias Ampule.Test.Generators
  alias Ampule.Test.Intact
  alias Ampule.Test.StructGenerators

  doctest Ampule.Test.StructGenerators

  describe "host_term/0" do
    test "gives sound terms that the door lets in, and broken ones that it refuses in every way" do
      shared = Dialect.shared(Dialplan.__dialect__())

      ends =
        for {term, kind} <- Generators.sample(StructGenerators.host_term(), 3_000, 1) do
          case {kind, Door.admit(term, shared, Limits.new())} do
            {:sound, {:ok, _value, _parts}} -> :let_in
            {:broken, {:error, {:struct, _name}}} -> :struct
            {:broken, {:error, reason}} when is_tuple(reason) -> elem(reason, 0)
            {:broken, {:error, reason}} -> reason
          end
        end

      counts = Enum.frequencies(ends)

      assert Enum.sort(Map.keys(counts)) == [
               :bitstring,
               :check_failed,
               :function,
               :improper_list,
               :invalid_struct,
               :let_in,
               :process_identifier,
               :reference,
               :struct,
               :unknown_atom
             ]

      assert counts.let_in > length(ends) / 2
      assert counts.invalid_struct > length(ends) / 10
      assert counts.unknown_atom > 100
      assert counts.check_failed > 30
    end

    test "gives sound terms with structs of every kind, which are what a host could have made" do
      sound =
        for {term, :sound} <- Generators.sample(StructGenerators.host_term(), 1_000, 2), do: term

      for term <- sound, do: assert(Intact.problems(term) == [], inspect(term))

      assert Enum.count(sound, &(Intact.structs(&1) > 0)) > length(sound) / 2

      for module <- [SIP.URI, SIP.Params, PBX.Call, PBX.Account, PBX.Note] do
        assert Enum.any?(sound, &is_struct(&1, module)), inspect(module)
      end
    end
  end

  describe "script/0" do
    test "gives scripts that compile" do
      for source <- Generators.sample(StructGenerators.script(), 500, 3) do
        assert {:ok, _program} = Ampule.compile(source, Dialplan), source
      end
    end

    test "gives the same scripts for the same seed" do
      assert Generators.sample(StructGenerators.script(), 5, 7) ==
               Generators.sample(StructGenerators.script(), 5, 7)

      assert Generators.sample(StructGenerators.script(), 5, 7) !=
               Generators.sample(StructGenerators.script(), 5, 8)
    end
  end

  describe "context/0" do
    test "is one that the dialect takes, with something hidden in every hidden field" do
      context = StructGenerators.context()

      assert {:ok, "alice"} =
               Ampule.eval("@account.name", dialect: Dialplan, context: context)

      assert context[:call].secret =~ "SECRET"
      assert context[:account].password =~ "SECRET"
      assert context[:caller].params.source =~ "SECRET"
    end
  end

  describe "places/0, template/0 and named/2" do
    test "give scripts with a name wherever the template has one" do
      for place <- StructGenerators.places() do
        assert place =~ "NAME" or place =~ "MODULE", place
        named = StructGenerators.named(place, "zebra7")
        refute named =~ "NAME" or named =~ "MODULE", place
        assert named =~ "zebra7", place
      end

      [template] = Generators.sample(StructGenerators.template(), 1, 4)
      assert String.starts_with?(template, StructGenerators.preamble())
      assert String.ends_with?(template, "[u, c, a, p, n, x, v]")
    end
  end
end
