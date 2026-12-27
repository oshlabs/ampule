defmodule Ampule.Test.CollidingTest do
  use ExUnit.Case, async: false

  alias Ampule.Test.Colliding

  doctest Ampule.Test.Colliding

  test "the texts are all different, and a map keeps them in one row" do
    for {count, prefix} <- [{33, ""}, {5_000, ""}, {300, String.duplicate("p", 4_096)}] do
      texts = Colliding.texts(count, prefix)

      assert length(Enum.uniq(texts)) == count
      assert Enum.all?(texts, &(byte_size(&1) == byte_size(prefix) + 16))
      assert Enum.all?(texts, &String.starts_with?(&1, prefix))
      assert Colliding.in_one_row?(texts)
    end
  end

  test "texts of another kind are not in one row" do
    refute Colliding.in_one_row?(for number <- 1..5_000, do: "a text with the number #{number}")
  end

  # What the price of a long key in a large map is there for (design 9.9). When
  # this fails, the BEAM has another hash or keeps such keys another way: then
  # the texts are to be made anew, or the price can go.
  test "the BEAM goes through the row for the last of them" do
    made = Colliding.texts(4_096)
    other = for number <- 1..4_096, do: <<number::128>>

    assert looks(made) > 20 * looks(other)
  end

  # The time of 200 looks for the last key of a map of these keys, in
  # microseconds: the best of a few rounds.
  defp looks(keys) do
    map = Map.new(keys, &{&1, 1})
    last = List.last(Enum.sort(keys))

    times =
      for _round <- 1..5 do
        {micros, 200} = :timer.tc(fn -> found(200, last, map, 0) end)
        micros
      end

    max(Enum.min(times), 1)
  end

  defp found(0, _key, _map, sum), do: sum

  defp found(count, key, map, sum),
    do: found(count - 1, key, map, sum + :erlang.map_get(key, map))
end
