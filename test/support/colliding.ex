defmodule Ampule.Test.Colliding do
  @moduledoc ~S"""
  Texts that a map of the BEAM cannot tell apart by their hash.

  A map of more than 32 entries finds a key by its hash, which is a number of 64
  bits. The hash has no secret in it, and every step of it can be undone, so
  keys can be made that all have one hash: `texts/2` makes as many as it is asked
  for. A map keeps such keys in one row and goes through that row for each of
  them, so a look into a map of 10,000 of them compares 10,000 keys.

  The tests use these to show that a script which makes such a map pays for
  what the map does (design 9.9).

  The texts are made for the hash of OTP 29 on a machine of 64 bits. Whether
  they still hash the same in the VM that runs the tests is what `in_one_row?/1`
  says, without a look into the VM: a map hands out the keys of one row next to
  each other and in their order, which keys that hash differently do not come
  in.

  ## Examples

      iex> texts = Ampule.Test.Colliding.texts(100)
      iex> {length(Enum.uniq(texts)), byte_size(hd(texts))}
      {100, 16}
      iex> Ampule.Test.Colliding.in_one_row?(texts)
      true

      iex> others = for number <- 1..100, do: <<number::128>>
      iex> Ampule.Test.Colliding.in_one_row?(others)
      false

  """

  import Bitwise

  @mask 0xFFFFFFFFFFFFFFFF
  @c1 0x87C37B91114253D5
  @c2 0x4CF5AD432745937F
  @after_alpha 0x52DCE729
  @after_beta 0x38495AB5

  # What the hash mixes in first for a text, by which it knows the kind of a value.
  @kind 12

  # The numbers that undo the last mixing of the hash: the inverses of
  # 0xFF51AFD7ED558CCD and 0xC4CEB9FE1A85EC53.
  @unmix_1 0x9CB4B2F8129337DB
  @unmix_2 0x4F74430C22A54005

  # Spreads the numbers 1, 2, 3 over all numbers of 64 bits.
  @spread 0x9E3779B97F4A7C15

  @doc ~S"""
  As many texts as asked for, all different and all with one hash. Each is the
  prefix and 16 bytes more. The prefix has a number of bytes that 16 divides.

  With a long prefix the texts are the same for a long way, which is what
  makes comparing two of them slow.

  ## Examples

      iex> [first, second] = Ampule.Test.Colliding.texts(2, String.duplicate("a", 32))
      iex> {byte_size(first), binary_part(second, 0, 32), first == second}
      {48, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", false}

  """
  @spec texts(pos_integer, binary) :: [binary, ...]
  def texts(count, prefix \\ "")
      when is_integer(count) and count > 0 and is_binary(prefix) and
             rem(byte_size(prefix), 16) == 0 do
    bits = 8 * (byte_size(prefix) + 16)
    state = {0, 0} |> alpha(@kind) |> beta(bits) |> blocks(prefix)
    # The hash counts what it mixed in: two words at first, and the words of
    # the text.
    ticks = 4 + div(byte_size(prefix), 8)

    for number <- 1..count do
      {wanted_alpha, wanted_beta} = before_the_end(band(number * @spread, @mask), ticks)
      {word_1, word_2} = last_words(state, wanted_alpha, wanted_beta)
      <<prefix::binary, word_1::little-64, word_2::little-64>>
    end
  end

  @names_file Path.join(__DIR__, "colliding_names.txt")
  @external_resource @names_file
  @names @names_file |> File.read!() |> String.split("\n", trim: true)

  @doc ~S"""
  As many names of variables as asked for, 8,000 at the most, all different and
  all with one hash: a small letter and 15 letters and digits each.

  A name is not made as `texts/2` makes a text, since its bytes are letters,
  digits and `_` and nothing else. These were found by a search, which took 32
  cores a minute and a half: for one first half of a name in 74,000, the second
  half that gives the hash is made of such bytes. They are in
  `test/support/colliding_names.txt`.

  ## Examples

      iex> names = Ampule.Test.Colliding.names(100)
      iex> {length(Enum.uniq(names)), Enum.all?(names, &(&1 =~ ~r/^[a-z][a-zA-Z0-9_]{15}$/))}
      {100, true}
      iex> Ampule.Test.Colliding.in_one_row?(names)
      true

  """
  @spec names(pos_integer) :: [String.t(), ...]
  def names(count) when is_integer(count) and count in 1..8_000, do: Enum.take(@names, count)

  @doc ~S"""
  Whether a map keeps all of these keys in one row: it hands them out in their
  order, one after the other. More than 32 keys are needed for that, since a
  smaller map is a row of keys in any case.

  ## Examples

      iex> Ampule.Test.Colliding.in_one_row?(Ampule.Test.Colliding.texts(40))
      true

  """
  @spec in_one_row?([term, ...]) :: boolean
  def in_one_row?(keys) when is_list(keys) and length(keys) > 32 do
    handed_out = :maps.keys(:maps.from_keys(keys, true))
    handed_out == :lists.sort(handed_out) or handed_out == :lists.reverse(:lists.sort(handed_out))
  end

  # ------------------------------------------------------------ the hash, forwards

  defp blocks(state, <<word_1::little-64, word_2::little-64, rest::binary>>),
    do: state |> alpha(word_1) |> beta(word_2) |> blocks(rest)

  defp blocks(state, <<>>), do: state

  defp alpha({alpha, beta}, word) do
    mixed = times(rotl(times(word, @c1), 31), @c2)
    alpha = rotl(bxor(alpha, mixed), 27)
    {band(times(band(alpha + beta, @mask), 5) + @after_alpha, @mask), beta}
  end

  defp beta({alpha, beta}, word) do
    mixed = times(rotl(times(word, @c2), 33), @c1)
    beta = rotl(bxor(beta, mixed), 31)
    {alpha, band(times(band(beta + alpha, @mask), 5) + @after_beta, @mask)}
  end

  # ------------------------------------------------------------ the hash, backwards

  # The two halves that the hash must have before its last mixing, so that it
  # ends as the hash that all the texts get, which is 0. Every number gives
  # another pair of halves.
  defp before_the_end(number, ticks) do
    # The hash ends as (a + b) xor (a + 2b), which is 0 when b is.
    later_beta = 0
    later_alpha = number
    summed_alpha = unmix(later_alpha)
    summed_beta = unmix(later_beta)
    beta = band(summed_beta - summed_alpha, @mask)
    alpha = band(summed_alpha - beta, @mask)
    {bxor(alpha, ticks), bxor(beta, ticks)}
  end

  # The two words of a text that take the hash from a state to the wanted one.
  defp last_words({alpha, beta}, wanted_alpha, wanted_beta) do
    fifth = inverse(5)

    mixed_1 =
      bxor(rotr(band(times(wanted_alpha - @after_alpha, fifth) - beta, @mask), 27), alpha)

    mixed_2 =
      bxor(rotr(band(times(wanted_beta - @after_beta, fifth) - wanted_alpha, @mask), 31), beta)

    {times(rotr(times(mixed_1, inverse(@c2)), 31), inverse(@c1)),
     times(rotr(times(mixed_2, inverse(@c1)), 33), inverse(@c2))}
  end

  defp unmix(hash) do
    hash = bxor(hash, hash >>> 33)
    hash = times(hash, @unmix_1)
    hash = bxor(hash, hash >>> 33)
    hash = times(hash, @unmix_2)
    bxor(hash, hash >>> 33)
  end

  # ------------------------------------------------------------ numbers of 64 bits

  defp times(a, b), do: band(band(a, @mask) * b, @mask)
  defp rotl(word, by), do: band(bor(word <<< by, word >>> (64 - by)), @mask)
  defp rotr(word, by), do: band(bor(word >>> by, word <<< (64 - by)), @mask)

  # The number that undoes a multiplication by an odd number.
  defp inverse(odd),
    do: Enum.reduce(1..6, odd, fn _round, x -> times(x, band(2 - times(odd, x), @mask)) end)
end
