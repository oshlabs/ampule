defmodule Ampule.Pattern.Matcher do
  @moduledoc false
  # Looks for a pattern in a text.
  #
  # The matcher goes through the text once, from the left to the right, and
  # follows every way in which the pattern can match side by side: a list of
  # threads, each of which stands at an instruction and has the places that
  # its groups have noted. The list is in the order in which an engine that
  # goes back would try the ways, so the match that is found is the one that
  # such an engine finds, the first that the engine of the BEAM finds as well.
  # There is one thread for each instruction at the most, so the work for one
  # character has a limit that the pattern sets, and the work for a text grows
  # with its length and not faster.
  #
  # What the engine of the BEAM is asked about a character is asked once for
  # that character: the copies of one set that a count makes all ask the same
  # question, and each of them would cost what the question costs. So the work
  # for one character is at most a few steps for each instruction, and one
  # question for each set that is written in the pattern.
  #
  # ## Work in pieces
  #
  # find/6 does a bounded amount of work, counted in instructions that it
  # looked at, and then gives back where it stands: the place in the text, the
  # best match so far, and the threads. That state is made of numbers, tuples
  # and a list, so a run can be stored in the middle of a match. A state that
  # comes back from outside is checked before it is used, and so is the match
  # that comes of it.

  import Bitwise

  alias Ampule.Pattern.Compiled
  alias Ampule.Pattern.Parser

  @typedoc "The places that the groups have noted: a start and an end for each, -1 for none."
  @type places :: tuple

  @typedoc "Where a search stands: the place, the best match so far, the threads."
  @type state :: {non_neg_integer, places | nil, [{non_neg_integer, places}]}

  @word Parser.word_mask()

  @doc false
  # Looks for the first match at or behind the byte `from`. With `retry?` the
  # match has to start at that byte and has to take something, which is how a
  # search goes on behind a match that took nothing. `state` is nil at the
  # start, and afterwards what an earlier call gave back. `budget` is the work
  # after which the call gives up its place. A call that goes on from a state
  # gets through one character of the text at least.
  #
  # Gives the places of the match, :nomatch, the state to go on with, or
  # :invalid for a state or a text that the matcher cannot work on. Each comes
  # with the work that was done.
  @spec find(Compiled.t(), binary, non_neg_integer, boolean, state | nil, pos_integer) ::
          {:match, places, non_neg_integer}
          | {:nomatch, non_neg_integer}
          | {:more, state, non_neg_integer}
          | {:invalid, non_neg_integer}
  def find(%Compiled{code: code, utf: utf?} = pattern, subject, from, retry?, state, budget)
      when is_binary(subject) and is_integer(from) and from >= 0 and from <= byte_size(subject) and
             is_boolean(retry?) and is_integer(budget) do
    size = byte_size(subject)
    slots = 2 * (pattern.groups + 1)
    # A mark for each instruction, and behind them two places for what the
    # engine said about the letters next to an edge of a word.
    seen = :atomics.new(tuple_size(code) + 2, [])
    blank = :erlang.make_tuple(slots, -1)

    m =
      {code, subject, size, utf?, seen, from, retry?, pattern.skip, pattern.anchored, blank,
       pattern.sets}

    # What every call makes before it looks at the text: a mark for each
    # instruction and a place for each group.
    setup = bsr(tuple_size(code), 7) + bsr(slots, 6)

    state |> started(budget, slots, m) |> confirmed(size) |> with_setup(setup)
  end

  def find(_pattern, _subject, _from, _retry?, _state, _budget), do: {:invalid, 1}

  defp with_setup({:match, places, work}, setup), do: {:match, places, work + setup}
  defp with_setup({:more, state, work}, setup), do: {:more, state, work + setup}
  defp with_setup({kind, work}, setup), do: {kind, work + setup}

  # The search from its start, or from where an earlier call left it.
  defp started(nil, budget, _slots, m) do
    {_code, subject, size, utf?, _seen, from, _retry?, _skip?, _anchored?, blank, _sets} = m
    next = char_at(subject, from, size, utf?)
    prev = char_before(subject, from, utf?)
    {threads, work} = add(0, blank, {from, prev, next, 1}, [], 0, m)
    search(:lists.reverse(threads), from, next, nil, 1, work, budget, m)
  end

  defp started({pos, best, threads}, budget, slots, m)
       when is_integer(pos) and pos >= elem(m, 5) and pos <= elem(m, 2) do
    {code, subject, size, utf?, _seen, _from, _retry?, _skip?, _anchored?, _blank, _sets} = m
    checked = sound(threads, best, slots, tuple_size(code))
    next = char_at(subject, pos, size, utf?)

    if checked,
      do: search(threads, pos, next, best, 1, checked, budget + checked, m),
      else: {:invalid, 1}
  end

  defp started(_other, _budget, _slots, _m), do: {:invalid, 1}

  # A state from outside: no more threads than instructions, each at an
  # instruction that is there, each with a slot for every place. Gives the work
  # of looking at it, or false.
  defp sound(threads, best, slots, count) do
    if is_list(threads) and (is_nil(best) or (is_tuple(best) and tuple_size(best) == slots)),
      do: threads(threads, slots, count, 1),
      else: false
  end

  defp threads([], _slots, _count, checked), do: checked

  defp threads([{pc, places} | rest], slots, count, checked)
       when is_integer(pc) and pc >= 0 and pc < count and is_tuple(places) and
              tuple_size(places) == slots and checked <= count,
       do: threads(rest, slots, count, checked + 1)

  defp threads(_other, _slots, _count, _checked), do: false

  @doc false
  # Whether something is the places of a match in a text of that size, for a
  # pattern with that many places.
  @spec valid?(term, pos_integer, non_neg_integer) :: boolean
  def valid?(places, slots, size),
    do: is_tuple(places) and tuple_size(places) == slots and places?(places, slots, size)

  # The places of a match are within the text, each start before its end. The
  # matcher makes no others. A state from outside could.
  defp confirmed({:match, places, work}, size) do
    if places?(places, tuple_size(places), size),
      do: {:match, places, work},
      else: {:invalid, work}
  end

  defp confirmed(other, _size), do: other

  defp places?(_places, 0, _size), do: true

  defp places?(places, index, size) do
    start = :erlang.element(index - 1, places)
    stop = :erlang.element(index, places)

    (pair?(start, stop, size) or (index > 2 and start == -1 and stop == -1)) and
      places?(places, index - 2, size)
  end

  defp pair?(start, stop, size),
    do: is_integer(start) and is_integer(stop) and start >= 0 and start <= stop and stop <= size

  # ------------------------------------------------------------ the search
  #
  # The threads stand at the place pos, in front of the character c. Each
  # thread that takes c goes on behind it, and every way from there to the next
  # character is followed at once (add/6). A thread that stands at the end of
  # the pattern is a match: the threads behind it in the list are ways that an
  # engine which goes back would try later, so they are dropped.

  defp search(_threads, _pos, :invalid, _best, _gen, work, _budget, _m),
    do: {:invalid, work + 1}

  defp search([], _pos, _c, best, _gen, work, _budget, _m) when best != nil,
    do: {:match, best, work}

  # No way is left and nothing was found: that is the end at the end of the
  # text, for a match that has to start where the search started, and for a
  # pattern that can only match at the start of the text.
  defp search([], _pos, c, nil, _gen, work, _budget, m)
       when c == :end or elem(m, 6) or elem(m, 8),
       do: {:nomatch, work}

  defp search(threads, pos, _c, best, _gen, work, budget, _m) when work >= budget,
    do: {:more, {pos, best, threads}, work}

  defp search(threads, _pos, :end, best, _gen, work, _budget, m) do
    case ended(threads, work, m) do
      {nil, work} when is_nil(best) -> {:nomatch, work}
      {nil, work} -> {:match, best, work}
      {places, work} -> {:match, places, work}
    end
  end

  defp search(threads, pos, c, best, gen, work, budget, m) do
    {_code, subject, size, utf?, _seen, _from, retry?, skip?, _anchored?, blank, _sets} = m
    behind = pos + width(c, utf?)
    next = char_at(subject, behind, size, utf?)
    gen = gen + 1
    # Where the threads go on: the place behind c, between c and the next
    # character, in this round of the search.
    at = {behind, c, next, gen}

    case step(threads, c, at, [], work, m, %{}) do
      {:matched, places, threads, work} ->
        search(:lists.reverse(threads), behind, next, places, gen, work, budget, m)

      {threads, work} when best != nil or retry? ->
        search(:lists.reverse(threads), behind, next, best, gen, work, budget, m)

      # A pattern in which a line can end at a carriage return and a line feed
      # together is not tried from between the two, as the engine of the BEAM
      # does not try it there.
      {threads, work} when skip? and c == ?\r and next == ?\n ->
        search(:lists.reverse(threads), behind, next, nil, gen, work + 1, budget, m)

      # No match so far, so the pattern is tried from this place as well,
      # behind every way that started further to the left.
      {threads, work} ->
        {threads, work} = add(0, blank, at, threads, work, m)
        search(:lists.reverse(threads), behind, next, nil, gen, work, budget, m)
    end
  end

  # The threads at the end of the text: the first one that has matched.
  defp ended([], work, _m), do: {nil, work}

  defp ended([{pc, places} | rest], work, m) do
    if elem(elem(m, 0), pc) == :match and counts?(places, m),
      do: {places, work + 1},
      else: ended(rest, work + 1, m)
  end

  # A match that took nothing at the place where the search started does not
  # count when the search goes on behind such a match.
  defp counts?(places, m),
    do: not (elem(m, 6) and elem(places, 0) == elem(m, 5) and elem(places, 1) == elem(m, 5))

  # One step: every thread looks at the character c. asked is what the engine
  # has said about c so far, by the question.
  defp step([], _c, _at, threads, work, _m, _asked), do: {threads, work}

  defp step([{pc, places} | rest], c, at, threads, work, m, asked) do
    case elem(elem(m, 0), pc) do
      :match ->
        if counts?(places, m),
          do: {:matched, places, threads, work + 1},
          else: step(rest, c, at, threads, work + 1, m, asked)

      instruction ->
        {takes?, work, asked} = looked(instruction, c, work, asked, m)

        {threads, work} =
          if takes?, do: add(pc + 1, places, at, threads, work, m), else: {threads, work}

        step(rest, c, at, threads, work, m, asked)
    end
  end

  # Whether an instruction takes a character, and the work of finding that
  # out: one, what going through the ranges of a set costs, or what a question
  # to the engine costs. A question that was asked about this character before
  # costs what finding the answer costs, which grows with its length.
  #
  # A set is in the sets of the pattern, by the number that the instruction has.
  defp looked({:set, number}, c, work, asked, m),
    do: in_set(:erlang.element(number + 1, :erlang.element(11, m)), c, work, asked)

  defp looked(instruction, c, work, asked, _m), do: {accepts?(instruction, c), work + 1, asked}

  defp in_set({_mask, {:ask, question, caseless?, price} = wide}, c, work, asked)
       when c >= 128 do
    case asked do
      %{^wide => answer} ->
        {answer, work + 1 + bsr(byte_size(question), 5), asked}

      _first ->
        answer = ask(question, caseless?, c)
        {answer, work + price, Map.put(asked, wide, answer)}
    end
  end

  defp in_set({_mask, {:ranges, negated?, ranges, price}}, c, work, asked) when c >= 128,
    do: {within?(c, ranges) != negated?, work + price, asked}

  # A byte, and a character of ASCII, has a bit in the mask of a set.
  defp in_set({mask, _wide}, c, work, asked), do: {band(bsr(mask, c), 1) == 1, work + 1, asked}

  defp accepts?({:char, char}, c), do: char == c
  defp accepts?(:any, c), do: c != ?\n
  defp accepts?(:all, _c), do: true
  defp accepts?(_other, _c), do: false

  defp within?(_c, []), do: false
  defp within?(c, [{low, high} | _rest]) when c >= low and c <= high, do: true
  defp within?(c, [_range | rest]), do: within?(c, rest)

  # Follows every way from the instruction pc that takes no character, at a
  # place between two characters, and puts a thread on the list for each
  # instruction that it comes to which takes one. `at` is the place, the
  # character in front of it, the one behind it, and the round of the search.
  # An instruction that was reached in this round before is not gone through
  # again: the way that came first is the one that counts.
  defp add(pc, places, at, threads, work, m) do
    seen = elem(m, 4)
    gen = elem(at, 3)

    if :atomics.get(seen, pc + 1) == gen do
      {threads, work + 1}
    else
      :atomics.put(seen, pc + 1, gen)

      case elem(elem(m, 0), pc) do
        {:jmp, to} ->
          add(to, places, at, threads, work + 1, m)

        {:split, first, second} ->
          {threads, work} = add(first, places, at, threads, work + 1, m)
          add(second, places, at, threads, work, m)

        # Noting a place makes a copy of the places, which is work as well.
        {:save, slot} ->
          work = work + 1 + bsr(tuple_size(places), 3)
          places = :erlang.setelement(slot + 1, places, elem(at, 0))
          add(pc + 1, places, at, threads, work, m)

        {:assert, kind} ->
          held(kind, pc, places, at, threads, work, m)

        _takes_a_character_or_matches ->
          {[{pc, places} | threads], work + 1}
      end
    end
  end

  # A way goes on through a place such as ^ when the place holds here.
  defp held(kind, pc, places, {pos, prev, next, _gen} = at, threads, work, m) do
    work = work + toll(kind, prev, next, m)

    if holds?(kind, pos, prev, next, m),
      do: add(pc + 1, places, at, threads, work, m),
      else: {threads, work}
  end

  # ------------------------------------------------------------ places
  #
  # The kinds that end in _any are those of a pattern with the modifier s, in
  # which a line ends at a carriage return, at a line feed, or at the two
  # together.

  defp holds?(:bos, pos, _prev, _next, _m), do: pos == 0
  defp holds?(:eos, _pos, _prev, next, _m), do: next == :end
  defp holds?(:bol, pos, prev, next, _m), do: pos == 0 or (prev == ?\n and next != :end)
  defp holds?(:eol, _pos, _prev, next, _m), do: next == :end or next == ?\n

  defp holds?(:eosz, pos, _prev, next, m),
    do: next == :end or (next == ?\n and pos + 1 == elem(m, 2))

  defp holds?(:bol_any, pos, prev, next, _m),
    do: pos == 0 or ((prev == ?\n or prev == ?\r) and next != :end)

  defp holds?(:eol_any, _pos, _prev, next, _m), do: next == :end or next == ?\n or next == ?\r

  defp holds?(:eosz_any, pos, _prev, next, m) do
    {_code, subject, size, _utf?, _seen, _from, _retry?, _skip?, _anchored?, _blank, _sets} = m

    next == :end or (pos + 1 == size and (next == ?\n or next == ?\r)) or
      (pos + 2 == size and next == ?\r and :binary.at(subject, pos + 1) == ?\n)
  end

  defp holds?(:wordb, _pos, prev, next, m), do: word?(prev, 1, m) != word?(next, 2, m)
  defp holds?(:nwordb, _pos, prev, next, m), do: word?(prev, 1, m) == word?(next, 2, m)

  # What looking at a place costs: one, or what the questions to the engine
  # cost when the edge of a word is next to a character that is not of ASCII.
  defp toll(kind, prev, next, m) when kind in [:wordb, :nwordb] and elem(m, 3),
    do: 1 + asked(prev, m) + asked(next, m)

  defp toll(_kind, _prev, _next, _m), do: 1

  # What the question about a letter of a word costs, in instructions: it
  # takes about as long as that many. The answers for the two letters that
  # were asked about last are kept, so a pattern with thousands of edges asks
  # twice at a place and not thousands of times.
  defp asked(c, m) when is_integer(c) and c >= 128,
    do: if(is_nil(kept(c, m)), do: 32, else: 0)

  defp asked(_c, _m), do: 0

  # Whether a character is a letter of a word. side is 1 for the character in
  # front of a place and 2 for the one behind it.
  defp word?(c, _side, _m) when not is_integer(c), do: false
  defp word?(c, _side, _m) when c < 128, do: band(bsr(@word, c), 1) == 1
  defp word?(_c, _side, m) when not elem(m, 3), do: false

  defp word?(c, side, m) do
    case kept(c, m) do
      nil ->
        answer = ask("^\\w$", false, c)
        bit = if answer, do: 1, else: 0
        :atomics.put(elem(m, 4), tuple_size(elem(m, 0)) + side, bor(bsl(c + 1, 1), bit))
        answer

      answer ->
        answer
    end
  end

  # What the engine said about a letter, when it is one of the two that were
  # asked about last.
  defp kept(c, m) do
    seen = elem(m, 4)
    count = tuple_size(elem(m, 0))
    first = :atomics.get(seen, count + 1)
    second = :atomics.get(seen, count + 2)

    cond do
      bsr(first, 1) == c + 1 -> band(first, 1) == 1
      bsr(second, 1) == c + 1 -> band(second, 1) == 1
      true -> nil
    end
  end

  # ------------------------------------------------------------ characters

  # The character at a place: a byte, or with u a character, :end behind the
  # last one, and :invalid where the text is no text.
  defp char_at(_subject, pos, size, _utf?) when pos >= size, do: :end
  defp char_at(subject, pos, _size, false), do: :binary.at(subject, pos)

  defp char_at(subject, pos, _size, true) do
    case subject do
      <<_::binary-size(^pos), c::utf8, _::binary>> -> c
      _other -> :invalid
    end
  end

  # The character in front of a place, for the edge of a word and the start of
  # a line.
  defp char_before(_subject, 0, _utf?), do: :start
  defp char_before(subject, pos, false), do: :binary.at(subject, pos - 1)
  defp char_before(subject, pos, true), do: char_before(subject, pos, pos - 1, 4)

  defp char_before(_subject, _pos, _at, 0), do: :invalid
  defp char_before(_subject, _pos, at, _left) when at < 0, do: :invalid

  defp char_before(subject, pos, at, left) do
    length = pos - at

    case subject do
      <<_::binary-size(^at), c::utf8, _::binary>> when byte_size(<<c::utf8>>) == length -> c
      _other -> char_before(subject, pos, at - 1, left - 1)
    end
  end

  @doc false
  # The bytes of a character.
  @spec width(non_neg_integer, boolean) :: 1..4
  def width(_c, false), do: 1
  def width(c, true) when c < 0x80, do: 1
  def width(c, true) when c < 0x800, do: 2
  def width(c, true) when c < 0x10000, do: 3
  def width(_c, true), do: 4

  # Asks the engine of the BEAM about one character: a pattern that the parser
  # wrote from numbers, and a text of four bytes at the most.
  defp ask(question, caseless?, c) do
    options = if caseless?, do: [:unicode, :ucp, :caseless], else: [:unicode, :ucp]
    :re.run(<<c::utf8>>, question, [{:capture, :none} | options]) == :match
  end
end
