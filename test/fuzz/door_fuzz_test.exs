defmodule Ampule.DoorFuzzTest do
  @moduledoc false
  # Whatever a host hands to a script goes through the door, so the door must be
  # right about every term there is. Ampule.Test.DoorChecker was written apart
  # from it and says for a term whether it can go in, as which value, and with
  # how many parts. On random terms the two must agree:
  #
  #   - a term that the checker lets in is let in, as the same value and with
  #     the same number of parts;
  #   - a term that the checker refuses is refused, for one of the checker's
  #     reasons;
  #   - what went in can go in again and is the same, and has the same number of
  #     parts on its way out;
  #   - the door never raises.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Test.DoorChecker
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators

  @moduletag :fuzz
  @moduletag timeout: :infinity

  @vocabularies [[], [:ringing], [:ringing, :busy, :"two words", :"a name of 20 bytes."]]

  @limits [
    [],
    [value_parts: 40],
    [value_parts: 12, value_bytes: 16],
    [value_parts: 5, integer_bits: 16],
    [value_parts: 1_000, value_bytes: 8, integer_bits: 8]
  ]

  for seed <- Fuzz.seeds() do
    property "the door agrees with the checker (seed #{seed})" do
      check all term <- Generators.host_term(),
                vocabulary <- member_of(@vocabularies),
                limits <- member_of(@limits),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(500) do
        names = Dialect.names(%Dialect{vocabulary: vocabulary})
        limits = Limits.new(limits)

        assert agreement(term, names, limits) == :kept,
               "with the vocabulary #{inspect(vocabulary)} and #{inspect(limits)}, " <>
                 "this term:\n\n#{inspect(term, limit: 200)}"
      end
    end
  end

  defp agreement(term, names, limits) do
    case {Door.admit(term, names, limits), DoorChecker.check(term, names, limits)} do
      {{:ok, value, parts}, {:ok, expected, expected_parts}} ->
        Fuzz.first_broken([
          {"the value is another than the checker's", fn -> value !== expected end},
          {"the door counts #{parts} parts, and the checker #{expected_parts}",
           fn -> parts != expected_parts end},
          {"the parts on the way out are others",
           fn -> Door.out(value, limits.value_parts) != {:ok, parts} end},
          {"the value does not go in again as it is",
           fn -> Door.admit(value, names, limits) != {:ok, value, parts} end},
          {"an atom outside of the vocabulary is in the value",
           fn -> not atoms_in_one_form?(value, Map.values(names)) end}
        ])

      {{:error, reason}, {:refused, reasons}} ->
        if reason in reasons,
          do: :kept,
          else: "refused as #{inspect(reason)}, and the checker has #{inspect(reasons)}"

      {{:ok, _value, _parts}, {:refused, reasons}} ->
        "let in, and the checker has #{inspect(reasons)}"

      {{:error, reason}, {:ok, _value, _parts}} ->
        "refused as #{inspect(reason)}, and the checker lets it in"
    end
  end

  # Every atom in the value is one of the vocabulary, and no script atom has a
  # name of the vocabulary.
  defp atoms_in_one_form?(value, vocabulary) when is_atom(value), do: value in vocabulary

  defp atoms_in_one_form?(%Symbol{name: name}, vocabulary),
    do: name not in Enum.map(vocabulary, &Atom.to_string/1)

  defp atoms_in_one_form?(value, vocabulary) when is_list(value),
    do: Enum.all?(value, &atoms_in_one_form?(&1, vocabulary))

  defp atoms_in_one_form?(value, vocabulary) when is_tuple(value),
    do: value |> Tuple.to_list() |> atoms_in_one_form?(vocabulary)

  defp atoms_in_one_form?(%Range{}, _vocabulary), do: true

  defp atoms_in_one_form?(value, vocabulary) when is_map(value),
    do: value |> Map.to_list() |> atoms_in_one_form?(vocabulary)

  defp atoms_in_one_form?(_value, _vocabulary), do: true

  # The property says little when most terms end one way. This counts how the
  # terms of the generator end.
  test "the terms of the generator are let in and refused in every way" do
    names = Dialect.names(%Dialect{vocabulary: [:ringing]})

    ends =
      for term <- Generators.sample(Generators.host_term(), 3_000, 1),
          limits <- @limits do
        case Door.admit(term, names, Limits.new(limits)) do
          {:ok, _value, _parts} -> :ok
          {:error, reason} -> reason
        end
      end

    counts = Enum.frequencies(ends)

    assert Enum.sort(Map.keys(counts)) == [
             :bitstring,
             :function,
             :improper_list,
             :invalid_range,
             :invalid_symbol,
             :map_key,
             :ok,
             :port,
             :process_identifier,
             :reference,
             :same_name_twice,
             :struct,
             :too_large,
             :whole_number_too_large
           ]

    assert counts.ok > length(ends) / 4
    assert counts.same_name_twice > 20
  end
end
