defmodule Ampule.Test.Patterns do
  @moduledoc ~S"""
  Generators of regular expressions, and what the tests need to ask the engine of
  the BEAM about them.

  The patterns are made by the tests, never by a script, so the engine of the BEAM can
  be asked about them. It is still asked with limits, since a pattern that is made at
  random can make that engine try for long: `engine_run/3` and `engine_scan/3`.

  ## The generators

  - `source/0`: the text of a pattern. Most of them are patterns that the matcher of
    Ampule takes, some are not.
  - `modifiers/0`: the modifiers behind a pattern, in any order.
  - `subject/0`: a text to look in, made of the characters that the patterns are
    made of.
  - `trial/0`: a pattern, its modifiers and a text, as a tuple.
  """

  import StreamData

  alias Ampule.Pattern

  # What the patterns and the texts are made of: letters whose other case is
  # outside of ASCII (k and s), letters outside of ASCII with two cases, the
  # ends of a line, blanks and marks.
  @letters ["a", "b", "c", "k", "s", "K", "S", "x", "A", "0", "1", "_"]
  @wide [
    "é",
    "É",
    "ß",
    # Its second byte is 0x85, which the engine takes for a blank with x.
    "Å",
    <<0x212A::utf8>>,
    <<0x017F::utf8>>,
    <<0x0663::utf8>>,
    <<0xA0::utf8>>
  ]
  @marks [" ", "-", ",", "\n", "\r", "\t"]

  @doc "The text of a pattern."
  @spec source() :: StreamData.t(String.t())
  def source do
    map(tree(leaf(), &built/1), fn {text, _atom?} -> text end)
  end

  # A piece of a pattern with whether a count can stand behind it as it is.
  defp leaf do
    frequency([
      {8, map(member_of(@letters), &{&1, true})},
      {2, map(member_of(@wide), &{&1, true})},
      {1, map(member_of([" ", "-", ",", "\n", "\r", "#", <<0x2028::utf8>>]), &{&1, true})},
      {2, map(member_of(~W|. \d \w \s \D \W \S|), &{&1, true})},
      {2, map(member_of(~W|\n \r \t \. \\ \* \x41 \x{e9} \x{212A} \x0a \] \}|), &{&1, true})},
      {3, map(set(), &{&1, true})},
      {2, map(member_of(~W|^ $ \A \z \Z \b \B|), &{&1, false})},
      {1,
       map(
         member_of(
           ~W|\1 \C \y (?=a) (?<=a) (?i) [[:alpha:]] { a++ \x{110000} [:a:] [.a.] [=a=] [.a] [:a]|
         ),
         &{&1, false}
       )}
    ])
  end

  defp set do
    item =
      frequency([
        {5, member_of(@letters ++ [" ", ",", "é", <<0x212A::utf8>>, "\n"])},
        {3, member_of(~W|a-c 0-9 a-z A-Z k-s \x{e0}-\x{ff} \x{100}-\x{2200} é-ü|)},
        {2, member_of(~W|\d \w \s \D \W \S|)},
        {1, member_of(~W|\n \r \] \- \b \\ \x41 [ ^|)}
      ])

    bind(list_of(item, min_length: 1, max_length: 4), fn items ->
      member_of([
        "[" <> Enum.join(items) <> "]",
        "[^" <> Enum.join(items) <> "]",
        "[]" <> Enum.join(items) <> "]",
        "[]-" <> Enum.join(items) <> "]",
        "[^]-" <> Enum.join(items) <> "]",
        "[" <> Enum.join(items) <> "-]"
      ])
    end)
  end

  defp built(inner) do
    frequency([
      {4, map(list_of(inner, min_length: 2, max_length: 3), &{joined(&1, ""), false})},
      {2, map(list_of(inner, min_length: 2, max_length: 3), &{joined(&1, "|"), false})},
      {1, map(inner, fn {text, _} -> {text <> "|", false} end)},
      {3, bind(inner, &group/1)},
      {4, bind(inner, &counted/1)}
    ])
  end

  defp joined(parts, joiner), do: Enum.map_join(parts, joiner, &elem(&1, 0))

  defp group({text, _atom?}) do
    bind(integer(1..40), fn number ->
      member_of([
        {"(" <> text <> ")", true},
        {"(" <> text <> ")", true},
        {"(?:" <> text <> ")", true},
        {"(?<n#{number}>" <> text <> ")", true}
      ])
    end)
  end

  defp counted({text, atom?}) do
    counts = ~W|* + ? *? +? ?? {2} {1,3} {0,2} {2,} {0} {1,2}? {3,}? {0,1}|
    text = if atom?, do: text, else: "(?:" <> text <> ")"
    map(member_of(counts), &{text <> &1, false})
  end

  @doc "The modifiers behind a pattern: some of i, m, s, x and u, in any order."
  @spec modifiers() :: StreamData.t(String.t())
  def modifiers do
    frequency([
      {3, constant("")},
      {2, member_of(~w(i m s x u))},
      {4,
       map(list_of(member_of(~w(i m s x u)), max_length: 4), &(&1 |> Enum.uniq() |> Enum.join()))}
    ])
  end

  @doc "A text to look in."
  @spec subject() :: StreamData.t(binary)
  def subject do
    piece =
      frequency([
        {10, member_of(@letters)},
        {3, member_of(@wide)},
        {3, member_of(@marks)},
        {1, constant("\r\n")},
        {1, member_of(["ab", "aa", "abc", "kk", "a1", "0-1"])}
      ])

    map(list_of(piece, max_length: 12), &Enum.join/1)
  end

  @doc "A pattern, its modifiers and a text to look in."
  @spec trial() :: StreamData.t({String.t(), String.t(), binary})
  def trial, do: tuple({source(), modifiers(), subject()})

  @doc ~S"""
  The options of the engine of the BEAM for the modifiers of a pattern, as Elixir
  gives them to it.

  ## Examples

      iex> Ampule.Test.Patterns.options("iu")
      [:caseless, :unicode, :ucp]

      iex> Ampule.Test.Patterns.options("s")
      [:dotall, {:newline, :anycrlf}]

  """
  @spec options(String.t()) :: [atom | tuple]
  def options(modifiers) when is_binary(modifiers) do
    for <<letter <- modifiers>>, option <- option(letter), do: option
  end

  defp option(?i), do: [:caseless]
  defp option(?m), do: [:multiline]
  defp option(?s), do: [:dotall, {:newline, :anycrlf}]
  defp option(?x), do: [:extended]
  defp option(?u), do: [:unicode, :ucp]

  # The limits under which the engine of the BEAM is asked. A pattern that
  # reaches one is left out of a comparison.
  @limits [:report_errors, {:match_limit, 100_000}, {:match_limit_recursion, 10_000}]

  @doc ~S"""
  What the engine of the BEAM finds first: the places of the whole match and of
  the groups as pairs of a start and a length, `:nomatch`, `:invalid` for a text
  that it does not take, or `:limit` when it gave up.

  ## Examples

      iex> Ampule.Test.Patterns.engine_run("(a)|(b)", "", "xb")
      {:match, [{1, 1}, {-1, 0}, {1, 1}]}

      iex> Ampule.Test.Patterns.engine_run("(a+)+$", "", String.duplicate("a", 40) <> "b")
      :limit

  """
  @spec engine_run(String.t(), String.t(), binary) ::
          {:match, [{integer, integer}]} | :nomatch | :invalid | :limit
  def engine_run(source, modifiers, subject), do: engine(source, modifiers, subject, [])

  @doc ~S"""
  All that the engine of the BEAM finds, each match as `engine_run/3` gives one.

  ## Examples

      iex> Ampule.Test.Patterns.engine_scan("a*", "", "baab")
      {:match, [[{0, 0}], [{1, 2}], [{3, 0}], [{4, 0}]]}

  """
  @spec engine_scan(String.t(), String.t(), binary) ::
          {:match, [[{integer, integer}]]} | :nomatch | :invalid | :limit
  def engine_scan(source, modifiers, subject), do: engine(source, modifiers, subject, [:global])

  defp engine(source, modifiers, subject, more) do
    options = [{:capture, :all, :index}] ++ more ++ @limits ++ options(modifiers)

    case :re.run(subject, source, options) do
      {:error, _limit} -> :limit
      {:match, found} -> {:match, found}
      :nomatch -> :nomatch
    end
  rescue
    ArgumentError -> :invalid
    # When it is asked for all the matches, the engine gives up at a later
    # match with this error and not with a result (seen with Erlang/OTP 29).
    CaseClauseError -> :limit
  end

  @doc ~S"""
  The pattern in another way of writing it that means the same: with a group that
  holds nothing in front of it.

  The engine of the BEAM is wrong about some patterns, and it is asked about this
  way of writing one when it and Ampule's matcher found different things. With
  Erlang/OTP 29.2 it finds no `k` in `"ak"` for `(?:a|^a){0}k`: where a group with
  the count 0 stands at the start and its second part starts with `^`, it looks only
  at the start of the text. With the group in front it looks everywhere.
  `docs/beam-regex-bug.md` has the cause.

  ## Examples

      iex> Ampule.Test.Patterns.again("a|b")
      "(?:)a|b"

      iex> source = "(?:a|^a){0}k"
      iex> Ampule.Test.Patterns.engine_run(Ampule.Test.Patterns.again(source), "", "ak")
      {:match, [{1, 1}]}

  """
  @spec again(String.t()) :: String.t()
  def again(source) when is_binary(source), do: "(?:)" <> source

  @doc ~S"""
  The places of a match of Ampule's matcher in the form of `engine_run/3`: pairs of
  a start and a length, without the groups at the end that took no part.

  ## Examples

      iex> Ampule.Test.Patterns.pairs({1, 2, -1, -1, 1, 2, -1, -1})
      [{1, 1}, {-1, 0}, {1, 1}]

  """
  @spec pairs(Pattern.places()) :: [{integer, integer}]
  def pairs(places) when is_tuple(places) do
    places
    |> Tuple.to_list()
    |> Enum.chunk_every(2)
    |> Enum.map(fn [start, stop] -> if start < 0, do: {-1, 0}, else: {start, stop - start} end)
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == {-1, 0}))
    |> Enum.reverse()
  end
end
