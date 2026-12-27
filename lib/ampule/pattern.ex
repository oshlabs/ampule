defmodule Ampule.Pattern do
  @moduledoc false
  # A regular expression of a script.
  #
  # A pattern from a script never reaches the regular expression engine of the
  # BEAM: that engine tries one way after the other, and some patterns make it
  # try for longer than anything else in a run may take. A pattern is compiled
  # for the matcher of Ampule.Pattern.Matcher, which follows all the ways side
  # by side and so takes a time that grows in a straight line with the text.
  # The price is that a pattern cannot ask for the text that a group matched
  # (a backreference), and cannot look ahead or behind.
  #
  # The value is sealed: no operation of the language looks inside one or
  # makes one, apart from ~r.
  #
  # A pattern without the modifier u works on bytes, as it does in Elixir, and
  # one with it on characters.
  #
  # ## The value, and what the matcher walks
  #
  # What a run holds of a pattern is how it is written: its text and its
  # modifiers. What the matcher walks, an Ampule.Pattern.Compiled, is kept by
  # the program, once for every pattern that is written in the script, and a
  # search takes it from there (find/2).
  #
  # So a pattern weighs in a run what Ampule.Walk counts for it, however many
  # variables and elements of lists hold it. In version 0.1.0 a run held the
  # instructions themselves. In memory every holder pointed to the one term of
  # the program. A copy has no such sharing: a run that waited with a list of
  # 600 patterns, of a script of 189 bytes, was 7 GB the moment it was sent to
  # another process, and that ended the VM.

  alias Ampule.Pattern.Compiled
  alias Ampule.Pattern.Matcher
  alias Ampule.Pattern.Parser

  @enforce_keys [:source, :modifiers]
  defstruct [:source, :modifiers]

  @typedoc ~S"""
  A regular expression as a run holds it: the text between the delimiters of
  `~r`, and the modifiers behind it.
  """
  @type t :: %__MODULE__{source: binary, modifiers: binary}

  @typedoc "The places of a match: a start and an end for the whole and for each group."
  @type places :: Matcher.places()

  @typedoc ~S"""
  Where a search for all the matches stands: the place to look from, whether the
  next match has to start there and take something, the matches so far with the
  last one first, their number, and where the matcher stands.
  """
  @type progress ::
          {non_neg_integer, boolean, [places], non_neg_integer, Matcher.state() | nil}

  @typedoc "What is wrong with a pattern: where, counted in bytes, the message and a hint."
  @type problem :: {non_neg_integer | nil, String.t(), String.t() | nil}

  # The limits of one pattern. A pattern is small, since it is written out in
  # a script. What it compiles to is not, when it has counts in it: a{1000}
  # is a thousand instructions.
  @source_bytes 256
  @instructions 5_000

  # The matcher follows one thread for each instruction at the most, and each
  # thread has the places of all the groups. This bounds the two together.
  @thread_slots 100_000

  @doc false
  @spec source_bytes() :: pos_integer
  def source_bytes, do: @source_bytes

  @doc false
  @spec instructions() :: pos_integer
  def instructions, do: @instructions

  @doc false
  # The instructions that the patterns of one program take together, at the
  # most. A program keeps every pattern as the matcher walks it, and that is
  # larger than the text of the pattern.
  @spec program_instructions() :: pos_integer
  def program_instructions, do: 20_000

  @doc false
  # Compiles the text of a pattern with its modifiers. It never raises.
  @spec compile(binary, binary) :: {:ok, Compiled.t()} | {:error, problem}
  def compile(source, modifiers) when is_binary(source) and is_binary(modifiers) do
    with :ok <- sized(source),
         {:ok, flags} <- flags(modifiers),
         {:ok, tree, groups, names, breaks?} <- Parser.parse(source, flags),
         :ok <- fits(tree, groups) do
      {numbered, {_count, sets}} = numbered(tree, {0, []})
      {body, _next} = emit(numbered, 1, [{:save, 0}])
      code = [:match, {:save, 1} | body] |> :lists.reverse() |> List.to_tuple()

      {:ok,
       %Compiled{
         source: source,
         modifiers: modifiers,
         code: code,
         sets: sets |> :lists.reverse() |> List.to_tuple(),
         groups: groups,
         names: names,
         utf: flags.utf,
         # With the modifier s a line ends at a carriage return, at a line feed
         # or at the two together. A pattern that names neither of them is
         # not tried from between the two, and neither is one that can only
         # start at the start of a line.
         crlf: flags.dotall,
         skip: flags.dotall and (not breaks? or (flags.multiline and startline?(tree))),
         # A pattern of which every way starts at the start of the text is
         # not tried from any other place.
         anchored: starts?(tree, [:bos])
       }}
    end
  end

  # Whether every way through a pattern starts with ^. The engine of the BEAM
  # looks for such a pattern at the starts of lines only.
  defp startline?(tree), do: starts?(tree, [:bol, :bol_any])

  # Whether every way through a pattern starts with a place of these kinds.
  defp starts?({:assert, kind}, kinds), do: kind in kinds
  defp starts?({:cat, [first | _rest]}, kinds), do: starts?(first, kinds)
  defp starts?({:alt, trees}, kinds), do: Enum.all?(trees, &starts?(&1, kinds))
  defp starts?({:group, _index, tree}, kinds), do: starts?(tree, kinds)
  defp starts?({:repeat, min, _max, _greedy?, tree}, kinds), do: min > 0 and starts?(tree, kinds)
  defp starts?(_other, _kinds), do: false

  defp sized(source) when byte_size(source) > @source_bytes do
    {:error,
     {nil,
      "a pattern is #{@source_bytes} bytes long at the most, and this one has #{byte_size(source)}",
      nil}}
  end

  defp sized(_source), do: :ok

  @doc false
  # What the modifiers behind a pattern switch on.
  @spec flags(binary) :: {:ok, Parser.flags()} | {:error, problem}
  def flags(modifiers) do
    flags = %{caseless: false, multiline: false, dotall: false, extended: false, utf: false}
    flags(modifiers, flags)
  end

  @modifiers %{?i => :caseless, ?m => :multiline, ?s => :dotall, ?x => :extended, ?u => :utf}

  defp flags(<<>>, flags), do: {:ok, flags}

  defp flags(<<letter, rest::binary>>, flags) when is_map_key(@modifiers, letter) do
    name = Map.fetch!(@modifiers, letter)

    if Map.fetch!(flags, name),
      do: {:error, {nil, "the modifier #{<<letter>>} is written twice", nil}},
      else: flags(rest, %{flags | name => true})
  end

  defp flags(<<other, _rest::binary>>, _flags) when other in ?A..?Z or other in ?a..?z do
    {:error,
     {nil, "the modifier #{<<other>>} is not supported", "the modifiers are i, m, s, x and u"}}
  end

  defp flags(_other, _flags), do: {:error, {nil, "the modifiers of a pattern are letters", nil}}

  defp fits(tree, groups) do
    count = size(tree) + 3

    cond do
      count > @instructions ->
        {:error,
         {nil,
          "this pattern needs #{grouped(count)} instructions, and the limit is #{grouped(@instructions)}",
          "a count such as {1000} repeats everything that it stands behind"}}

      count * (groups + 1) * 2 > @thread_slots ->
        {:error,
         {nil,
          "this pattern has #{groups} groups and needs #{grouped(count)} instructions, " <>
            "which is too much together",
          "a group that is written as (?:...) does not keep what it matched"}}

      true ->
        :ok
    end
  end

  # A number with a comma between its thousands.
  defp grouped(number) do
    number
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc false
  # A pattern as a script writes it: ~r/pattern/modifiers, with a backslash in
  # front of every / in it, and the ends of lines as \n and \r, so that it is
  # one line. This is how a pattern is shown. It is not how one is stored: with
  # the modifier x, a comment ends at the end of a line and not at \n.
  @spec written(t | Compiled.t()) :: String.t()
  def written(%{source: source, modifiers: modifiers}),
    do: IO.iodata_to_binary(["~r/", written(source, []), "/", modifiers])

  defp written(<<?\\, ?/, rest::binary>>, acc), do: written(rest, [acc, "\\/"])
  defp written(<<?\\, c, rest::binary>>, acc), do: written(rest, [acc, ?\\, c])
  defp written(<<?/, rest::binary>>, acc), do: written(rest, [acc, "\\/"])
  defp written(<<?\n, rest::binary>>, acc), do: written(rest, [acc, "\\n"])
  defp written(<<?\r, rest::binary>>, acc), do: written(rest, [acc, "\\r"])
  defp written(<<?\t, rest::binary>>, acc), do: written(rest, [acc, "\\t"])
  defp written(<<c, rest::binary>>, acc), do: written(rest, [acc, c])
  defp written(<<>>, acc), do: acc

  # ------------------------------------------------------------ the patterns of a program

  @doc false
  # What a program keeps of the patterns that are written in it: each of them
  # once, compiled, in the order of their texts and modifiers. Every one of
  # them is a pattern that compile/2 takes.
  #
  # They are put in order, and not into a map by their texts. A script chooses
  # those texts, and can choose them so that a map takes them all for the same
  # until it has compared them one by one.
  @spec table([{binary, binary}]) :: tuple
  def table(written) when is_list(written) do
    written
    |> Enum.sort()
    |> Enum.dedup()
    |> Enum.map(fn {source, modifiers} ->
      {:ok, compiled} = compile(source, modifiers)
      compiled
    end)
    |> List.to_tuple()
  end

  @doc false
  # The pattern of a program that is written as a value is, or nil when the
  # program has none. `patterns` is what table/1 made. The look is a search
  # in what is in order: a dozen comparisons for the most patterns that a
  # program can have.
  @spec find(tuple, t) :: Compiled.t() | nil
  def find(patterns, %__MODULE__{source: source, modifiers: modifiers}) when is_tuple(patterns),
    do: find(patterns, {source, modifiers}, 0, tuple_size(patterns) - 1)

  defp find(patterns, written, low, high) when low <= high do
    middle = div(low + high, 2)
    %Compiled{source: source, modifiers: modifiers} = compiled = elem(patterns, middle)
    there = {source, modifiers}

    cond do
      written == there -> compiled
      written < there -> find(patterns, written, low, middle - 1)
      true -> find(patterns, written, middle + 1, high)
    end
  end

  defp find(_patterns, _written, _low, _high), do: nil

  # ------------------------------------------------------------ searching

  @doc false
  # The first match of a pattern in a text, in pieces of work: see
  # Ampule.Pattern.Matcher.find/6.
  @spec first(Compiled.t(), binary, Matcher.state() | nil, pos_integer) ::
          {:match, places, non_neg_integer}
          | {:nomatch, non_neg_integer}
          | {:more, Matcher.state(), non_neg_integer}
          | {:invalid, non_neg_integer}
  def first(%Compiled{} = pattern, subject, state, budget),
    do: Matcher.find(pattern, subject, 0, false, state, budget)

  @doc false
  # All the matches of a pattern in a text, in pieces of work. `progress` is
  # nil at the start, and afterwards what an earlier call gave back. `most`
  # is the number of matches over which the search gives up.
  #
  # The matches are those that the engine of the BEAM finds when it is asked
  # for all of them: behind a match that took nothing, it looks for one at the
  # same place that takes something, and only then moves on by a character.
  @spec all(Compiled.t(), binary, progress | nil, pos_integer, non_neg_integer) ::
          {:done, [places], non_neg_integer}
          | {:more, progress, non_neg_integer}
          | {:over, non_neg_integer}
          | {:invalid, non_neg_integer}
  def all(%Compiled{} = pattern, subject, progress, budget, most)
      when is_binary(subject) and is_integer(budget) and is_integer(most) do
    cond do
      is_nil(progress) -> all(pattern, subject, {0, false, [], 0, nil}, 0, budget, most)
      progress?(progress) -> all(pattern, subject, progress, 0, budget, most)
      true -> {:invalid, 1}
    end
  end

  # Whether something could be where a search stands. The matcher looks at its
  # own part of it.
  defp progress?({from, retry?, found, count, _state}),
    do:
      is_integer(from) and from >= 0 and is_boolean(retry?) and is_list(found) and
        is_integer(count) and count >= 0

  defp progress?(_other), do: false

  defp all(_pattern, subject, {from, false, found, _count, nil}, work, _budget, _most)
       when from > byte_size(subject),
       do: done(found, work + 1)

  defp all(_pattern, _subject, {_from, _retry?, _found, _count, nil} = progress, work, budget, _)
       when work >= budget,
       do: {:more, progress, work}

  defp all(pattern, subject, {from, retry?, found, count, state}, work, budget, most) do
    case Matcher.find(pattern, subject, from, retry?, state, max(budget - work, 1)) do
      {:more, state, more} ->
        {:more, {from, retry?, found, count, state}, work + more}

      {:invalid, more} ->
        {:invalid, work + more}

      # Nothing that takes a character starts where the last match took none:
      # the search goes on one character further.
      {:nomatch, more} when retry? ->
        next = {forward(pattern, subject, from), false, found, count, nil}
        all(pattern, subject, next, work + more + 1, budget, most)

      {:nomatch, more} ->
        done(found, work + more)

      {:match, _places, more} when count >= most ->
        {:over, work + more}

      {:match, places, more} ->
        start = elem(places, 0)
        stop = elem(places, 1)
        next = {stop, stop == start, [places | found], count + 1, nil}
        all(pattern, subject, next, work + more + 1, budget, most)
    end
  end

  # The matches in the order in which they were found. A list that came back
  # from outside may have no end.
  defp done(found, work) do
    if ended?(found),
      do: {:done, :lists.reverse(found), work},
      else: {:invalid, work}
  end

  defp ended?([_match | rest]), do: ended?(rest)
  defp ended?(rest), do: rest == []

  # The place one character on. With the modifier s, a carriage return and a
  # line feed together are one step.
  defp forward(%Compiled{crlf: true} = pattern, subject, from) do
    case subject do
      <<_::binary-size(^from), ?\r, ?\n, _::binary>> -> from + 2
      _other -> forward(%{pattern | crlf: false}, subject, from)
    end
  end

  defp forward(%Compiled{utf: true}, subject, from) do
    case subject do
      <<_::binary-size(^from), c::utf8, _::binary>> -> from + Matcher.width(c, true)
      _other -> from + 1
    end
  end

  defp forward(_pattern, _subject, from), do: from + 1

  @doc false
  # The first match, for a caller that does not pause: the places, or nil.
  # :invalid is for a text that a pattern with the modifier u cannot work on.
  @spec run(Compiled.t(), binary) :: {:ok, places | nil} | :invalid
  def run(%Compiled{} = pattern, subject) when is_binary(subject),
    do: run(pattern, subject, nil)

  defp run(pattern, subject, state) do
    case first(pattern, subject, state, 1_000_000) do
      {:match, places, _work} -> {:ok, places}
      {:nomatch, _work} -> {:ok, nil}
      {:more, state, _work} -> run(pattern, subject, state)
      {:invalid, _work} -> :invalid
    end
  end

  @doc false
  # All the matches, for a caller that does not pause.
  @spec scan(Compiled.t(), binary) :: {:ok, [places]} | :invalid
  def scan(%Compiled{} = pattern, subject) when is_binary(subject),
    do: scan(pattern, subject, nil)

  defp scan(pattern, subject, progress) do
    # Every place of a text can have a match that takes nothing and one that
    # takes something.
    case all(pattern, subject, progress, 1_000_000, 2 * byte_size(subject) + 2) do
      {:done, matches, _work} -> {:ok, matches}
      {:more, progress, _work} -> scan(pattern, subject, progress)
      {_invalid_or_over, _work} -> :invalid
    end
  end

  # ------------------------------------------------------------ instructions
  #
  #     {:char, c}          this character
  #     {:set, number}      one of a set of characters, by its number in the sets
  #     :any, :all          any character but a newline, any character
  #     {:assert, kind}     a place: the start, the end, the edge of a word
  #     {:split, a, b}      go on at a, and at b as well, a first
  #     {:jmp, a}           go on at a
  #     {:save, n}          note the place in slot n
  #     :match              the pattern has matched
  #
  # A set of characters is in the sets of the pattern, as its mask and what it
  # takes beyond ASCII, and an instruction has its number there. A count writes
  # an instruction for every time that it repeats a set, and a set can be large:
  # one that names 60 letters beyond ASCII weighs 2.4 KB. In memory all those
  # instructions were one term, and in a copy of the pattern each had a set of
  # its own, so that a pattern of 140 bytes was 11.8 MB when it was sent to
  # another process. With the number, an instruction weighs the same wherever
  # it is.
  #
  # The number of instructions that a tree compiles to. It is worked out before
  # anything is made, so a pattern that is too large costs nothing.
  @spec size(Parser.tree()) :: non_neg_integer
  defp size(:empty), do: 0
  defp size({:cat, trees}), do: Enum.reduce(trees, 0, &(size(&1) + &2))
  defp size({:alt, [tree]}), do: size(tree)
  defp size({:alt, [tree | rest]}), do: 2 + size(tree) + size({:alt, rest})
  defp size({:group, _index, tree}), do: 2 + size(tree)
  defp size({:repeat, 0, :inf, _greedy?, tree}), do: size(tree) + 2
  defp size({:repeat, min, :inf, _greedy?, tree}), do: size(tree) * min + 1
  defp size({:repeat, min, max, _greedy?, tree}), do: size(tree) * max + (max - min)
  defp size(_one), do: 1

  # The instructions of a tree, the last one first, and the place behind them.
  defp emit(:empty, pc, code), do: {code, pc}

  defp emit({:cat, trees}, pc, code) do
    Enum.reduce(trees, {code, pc}, fn tree, {code, pc} -> emit(tree, pc, code) end)
  end

  defp emit({:alt, [tree]}, pc, code), do: emit(tree, pc, code)

  defp emit({:alt, [tree | rest]} = alt, pc, code) do
    other = pc + size(tree) + 2
    {code, _pc} = emit(tree, pc + 1, [{:split, pc + 1, other} | code])
    emit({:alt, rest}, other, [{:jmp, pc + size(alt)} | code])
  end

  defp emit({:group, index, tree}, pc, code) do
    {code, pc} = emit(tree, pc + 1, [{:save, 2 * index} | code])
    {[{:save, 2 * index + 1} | code], pc + 1}
  end

  defp emit({:repeat, 0, :inf, greedy?, tree}, pc, code) do
    behind = pc + size(tree) + 2
    {code, _pc} = emit(tree, pc + 1, [split(pc + 1, behind, greedy?) | code])
    {[{:jmp, pc} | code], behind}
  end

  defp emit({:repeat, min, :inf, greedy?, tree}, pc, code) do
    {code, pc} = copies(tree, min - 1, pc, code)
    {code, behind} = emit(tree, pc, code)
    {[split(pc, behind + 1, greedy?) | code], behind + 1}
  end

  defp emit({:repeat, min, max, greedy?, tree} = repeat, pc, code) do
    behind = pc + size(repeat)
    {code, pc} = copies(tree, min, pc, code)

    Enum.reduce(1..(max - min)//1, {code, pc}, fn _one, {code, pc} ->
      emit(tree, pc + 1, [split(pc + 1, behind, greedy?) | code])
    end)
  end

  defp emit(one, pc, code), do: {[one | code], pc + 1}

  # A count around something that makes no instruction makes none either, and
  # is not gone through: (?:){1000} three deep would be gone through a thousand
  # million times for nothing.
  defp copies(tree, count, pc, code) do
    if size(tree) == 0,
      do: {code, pc},
      else: Enum.reduce(1..count//1, {code, pc}, fn _one, {code, pc} -> emit(tree, pc, code) end)
  end

  # The tree with a number in the place of every set, and the sets in the
  # order of their numbers, the last one first.
  defp numbered({:set, mask, wide}, {count, sets}),
    do: {{:set, count}, {count + 1, [{mask, wide} | sets]}}

  defp numbered({kind, trees}, sets) when kind in [:cat, :alt] do
    {trees, sets} = Enum.map_reduce(trees, sets, &numbered/2)
    {{kind, trees}, sets}
  end

  defp numbered({:group, index, tree}, sets) do
    {tree, sets} = numbered(tree, sets)
    {{:group, index, tree}, sets}
  end

  defp numbered({:repeat, min, max, greedy?, tree}, sets) do
    {tree, sets} = numbered(tree, sets)
    {{:repeat, min, max, greedy?, tree}, sets}
  end

  defp numbered(other, sets), do: {other, sets}

  # Going on is tried first by a count that takes all it can get, and last by
  # one that takes as little as it can.
  defp split(on, behind, true), do: {:split, on, behind}
  defp split(on, behind, false), do: {:split, behind, on}
end
