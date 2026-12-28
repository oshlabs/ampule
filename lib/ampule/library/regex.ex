defmodule Ampule.Library.Regex do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Function
  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Pattern.Compiled
  alias Ampule.Pattern.Matcher
  alias Ampule.Walk

  @search "1 for every instruction of the pattern that the search looks at: a few for every character of the text that it goes through, and more for a pattern with many ways to match. A long search is many steps, so a run can pause in the middle of it"

  @table [
    {:script, "match?(regex, text)", "Whether a regular expression matches somewhere in a text.",
     [
       {~S|Regex.match?(~r/^\+31/, "+31201234567")|, "true"},
       {~S|Regex.match?(~r/^\d+$/, "12a")|, "false"}
     ], @search},
    {:script, "run(regex, text)",
     "The first match of a regular expression in a text: a list with what the whole of it matched and what each group matched, or `nil` when there is none. A group that took no part gives `\"\"`, and the groups behind the last one that took part are left out.",
     [
       {~S|Regex.run(~r/^\+(\d{2})(\d+)$/, "+31201234567")|,
        ~S|["+31201234567", "31", "201234567"]|},
       {~S|Regex.run(~r/(a)?(b)/, "b")|, ~S|["b", "", "b"]|},
       {~S|Regex.run(~r/x/, "abc")|, "nil"}
     ], "1 for every group, and " <> @search},
    {:script, "named_captures(regex, text)",
     "What the groups with a name matched in the first match, as a map from the names to the texts, or `nil` when there is no match.",
     [
       {~S|Regex.named_captures(~r/^(?<user>[^@]+)@(?<host>.+)$/, "ann@example.com")|,
        ~S|%{"host" => "example.com", "user" => "ann"}|},
       {~S|Regex.named_captures(~r/(?<digit>\d)/, "abc")|, "nil"}
     ], "1 for every name, and " <> @search},
    {:script, "scan(regex, text)",
     "All the matches of a regular expression in a text, each as `run/2` gives it. A match starts where the one before it ended.",
     [
       {~S|Regex.scan(~r/\d+/, "10 apples, 20 pears")|, ~S|[["10"], ["20"]]|},
       {~S|Regex.scan(~r/(\w)=(\d)/, "a=1 b=2")|, ~S|[["a=1", "a", "1"], ["b=2", "b", "2"]]|}
     ], "1 for every match and every group of it, and " <> @search},
    {:script, "replace(regex, text, replacement, options \\\\ [])",
     "The text with a replacement in the place of every match. In a replacement that is a text, `\\\\1` stands for what the first group matched, `\\\\0` for the whole match, and `\\\\g{10}` is a number between braces. A replacement that is a function is called for every match with what the whole of it matched, and with what the groups matched when it has more parameters, and gives the text to put there. With `global: false` only the first match is replaced.",
     [
       {~S|Regex.replace(~r/[^0-9]/, "+31 (20) 123", "")|, ~S|"3120123"|},
       {~S|Regex.replace(~r/(\w+)@(\w+)/, "ann@home", "\\2 has \\1")|, ~S|"home has ann"|},
       {~S|Regex.replace(~r/\d+/, "a1b22", fn digits -> "<" <> digits <> ">" end)|,
        ~S|"a<1>b<22>"|},
       {~S|Regex.replace(~r/a/, "banana", "o", global: false)|, ~S|"bonana"|}
     ],
     "1 for every match and every piece of the replacement, 1 for every 16 bytes of the result, and " <>
       @search},
    {:script, "split(regex, text, options \\\\ [])",
     "The pieces of a text between the matches of a regular expression. With `parts: 2` the text is split into that many pieces at most, and with `trim: true` the empty pieces are left out.",
     [
       {~S|Regex.split(~r/\s*,\s*/, "a , b,c")|, ~S|["a", "b", "c"]|},
       {~S|Regex.split(~r/-/, "a-b-c", parts: 2)|, ~S|["a", "b-c"]|},
       {~S|Regex.split(~r/,/, ",a,,b,", trim: true)|, ~S|["a", "b"]|}
     ], "1 for every match, and " <> @search},
    {:native, "source(regex)", "The pattern of a regular expression, as it was written.",
     [{~S|Regex.source(~r/a+b/i)|, ~S|"a+b"|}], "1"},
    {:native, "names(regex)",
     "The names of the groups of a regular expression that have one, in the order of the alphabet.",
     [{~S|Regex.names(~r/(?<year>\d+)-(?<month>\d+)/)|, ~S|["month", "year"]|}],
     "1 for every name"}
  ]

  # A search goes on in calls that each do a piece of it, and a run can pause
  # and be stored between two of them. The function that goes round is one
  # with the name of the function that the script called: a call from a
  # function of the library to one of its own name takes its place, and any
  # other call leaves a frame behind, with all that the caller holds. So one
  # function holds the text while the search goes on, and a run that is stored
  # in the middle has the text once.
  @script ~S"""
  def match?(regex, text), do: match?(regex, text, "Regex.match?", nil)

  defp match?(regex, text, name, state) do
    case Ampule.regex_first(regex, text, name, state) do
      {state} -> match?(regex, text, name, state)
      found -> found != nil
    end
  end

  def run(regex, text), do: run(regex, text, nil)

  defp run(regex, text, state) do
    case Ampule.regex_first(regex, text, "Regex.run", state) do
      {state} -> run(regex, text, state)
      nil -> nil
      places -> Ampule.regex_captures(regex, text, places, "Regex.run")
    end
  end

  def named_captures(regex, text), do: named_captures(regex, text, nil)

  defp named_captures(regex, text, state) do
    case Ampule.regex_first(regex, text, "Regex.named_captures", state) do
      {state} -> named_captures(regex, text, state)
      nil -> nil
      places -> Ampule.regex_named(regex, text, places, "Regex.named_captures")
    end
  end

  def scan(regex, text), do: scan(regex, text, nil)

  defp scan(regex, text, progress) do
    case Ampule.regex_all(regex, text, "Regex.scan", progress) do
      {progress} -> scan(regex, text, progress)
      matches -> Ampule.regex_scan(regex, text, matches, "Regex.scan")
    end
  end

  def split(regex, text), do: split(regex, text, [])

  def split(regex, text, options) do
    settings = Ampule.regex_split_options(options, "Regex.split")
    split(regex, text, settings, "Regex.split", nil)
  end

  defp split(regex, text, settings, name, progress) do
    case Ampule.regex_all(regex, text, name, progress) do
      {progress} -> split(regex, text, settings, name, progress)
      matches -> Ampule.regex_split(regex, text, matches, settings, name)
    end
  end

  def replace(regex, text, replacement), do: replace(regex, text, replacement, [])

  def replace(regex, text, replacement, options) do
    global? = Ampule.regex_replace_options(options, replacement, "Regex.replace")
    replace(regex, text, replacement, "Regex.replace", global?, nil)
  end

  defp replace(regex, text, replacement, name, true, progress) do
    case Ampule.regex_all(regex, text, name, progress) do
      {progress} -> replace(regex, text, replacement, name, true, progress)
      matches -> put(regex, text, matches, replacement, name)
    end
  end

  defp replace(regex, text, replacement, name, false, state) do
    case Ampule.regex_first(regex, text, name, state) do
      {state} -> replace(regex, text, replacement, name, false, state)
      nil -> put(regex, text, [], replacement, name)
      places -> put(regex, text, [places], replacement, name)
    end
  end

  defp matches(text, right) when is_binary(text) and is_binary(right),
    do: String.contains?(text, right)

  defp matches(text, right) when is_binary(text) do
    if Ampule.regex?(right),
      do: matches(right, text, "=~", nil),
      else: Ampule.refuse("=~", "a regular expression or a text on its right", right)
  end

  defp matches(text, _right), do: Ampule.refuse("=~", "a text on its left", text)

  defp matches(regex, text, name, state) do
    case Ampule.regex_first(regex, text, name, state) do
      {state} -> matches(regex, text, name, state)
      found -> found != nil
    end
  end

  defp put(regex, text, matches, replacement, name) do
    if is_function(replacement) do
      arguments = Ampule.regex_arguments(regex, text, matches, replacement, name)
      Ampule.regex_put(regex, text, matches, each(replacement, arguments, []), name)
    else
      Ampule.regex_replace(regex, text, matches, replacement, name)
    end
  end

  defp each(_function, [], made), do: made

  defp each(function, [arguments | rest], made),
    do: each(function, rest, [call(function, arguments) | made])

  defp call(function, [a]), do: function.(a)
  defp call(function, [a, b]), do: function.(a, b)
  defp call(function, [a, b, c]), do: function.(a, b, c)
  defp call(function, [a, b, c, d]), do: function.(a, b, c, d)
  defp call(function, [a, b, c, d, e]), do: function.(a, b, c, d, e)
  defp call(function, [a, b, c, d, e, f]), do: function.(a, b, c, d, e, f)
  defp call(function, [a, b, c, d, e, f, g]), do: function.(a, b, c, d, e, f, g)
  defp call(function, [a, b, c, d, e, f, g, h]), do: function.(a, b, c, d, e, f, g, h)
  """

  @moduledoc Docs.page(
               "Regex",
               """
               Regular expressions: what a script does with the patterns that it writes with `~r`.

               The module, `~r` and the operator `=~` come with the feature `:regex` of a dialect,
               which is switched off unless the dialect says `enable: [:regex]`.

               ## What a pattern can have

               A pattern is written as in Elixir: `~r/^\\+31(\\d{2})(\\d+)$/`, with the modifiers
               `i` (no difference between small and capital letters), `m` (`^` and `$` at every
               line), `s` (`.` takes the end of a line as well), `x` (blanks and comments in the
               pattern do not count) and `u` (the pattern works on characters and not on bytes)
               behind it. It can have characters and sets of them (`[a-z]`, `[^0-9]`, `\\d`,
               `\\w`, `\\s` and their opposites, `.`), groups (`(...)`, `(?:...)` and
               `(?<name>...)`), `|`, the counts `*`, `+`, `?` and `{2,5}`, each also in the form
               that takes as little as it can (`*?`), and the places `^`, `$`, `\\A`, `\\z`,
               `\\Z`, `\\b` and `\\B`. What it finds is what the same pattern finds in Elixir.

               ## What it cannot have

               Ampule looks for a pattern with a matcher of its own, which goes through the text
               once and never goes back. That is what makes the time of a search grow with the
               length of the text and not faster, whatever the pattern is, and what lets a run
               pause in the middle of a search. A function that looks for every match starts a
               search behind each one, and each search can go to the end of the text: `scan`,
               `replace` and `split` took 3 million steps for `~r/(?:|a*c)/` in a text of
               1,000 times `a`, and 48 million in one of 4,000. Those steps are counted like any
               others. The price is what such a matcher cannot do, and a script that asks for it
               does not compile:

               - asking for what a group matched, as in `(a)\\1`
               - looking ahead and behind, as in `a(?=b)`
               - a count around something that can match nothing, as in `(a*)*`
               - `\\C`, named sets such as `[:alpha:]`, and `\\p{...}`
               - a value in the pattern, as in `~r/\#{x}/`: a pattern is written out

               A pattern is #{Pattern.source_bytes()} bytes long at the most, and a count such as
               `{1000}` cannot make it larger than #{Pattern.instructions()} instructions of the
               matcher. A regular expression stays inside its script: it cannot be handed to a
               command or be the result of a run.

               ## What comes back

               What a function of this module gives holds no more text than one value can have:
               the pieces of one call are counted together. One call finds as many matches as a
               list that one call of the library makes has elements, which is 65,536 with the
               default limits. For `scan/2` that number holds the matches and the pieces of
               every match together. A call that would give more ends the run with an error, and
               it does so before it makes what it would give. A pattern with the modifier `u`
               needs a text of valid UTF-8.

               ## What is left out

               `Regex.compile/2` and `Regex.escape/1`, because a pattern is written out and
               not made from a text, and the options `capture:`, `return:`, `offset:`,
               `include_captures:` and `on:`.
               """,
               @table,
               enable: [:regex]
             )

  # The work that one call of the matcher does before it gives its place back
  # to the script, which calls again. This is what a step of a search costs at
  # the most, and so how late a run can be that is asked to pause.
  @chunk 16_384

  # The group that a replacement names when it names one that no pattern has.
  @far 1_000_000

  # What the functions of this module call, and a script cannot: the search in
  # pieces, and what is made of the places that it finds.
  @internal [
    regex?: 1,
    regex_first: 4,
    regex_all: 4,
    regex_captures: 4,
    regex_named: 4,
    regex_scan: 4,
    regex_split_options: 2,
    regex_split: 5,
    regex_replace_options: 3,
    regex_replace: 5,
    regex_arguments: 5,
    regex_put: 5
  ]

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: @script}

  @doc false
  @spec __internal__() :: keyword(pos_integer)
  def __internal__, do: @internal

  @internal_names Map.new(@internal, fn {name, _arity} -> {name, true} end)

  @doc false
  # What the machine calls: the functions of the table that are written in
  # Elixir, and those that the script of this module calls as
  # Ampule.regex_first and so on.
  #
  # `patterns` are the patterns of the program, as Ampule.Pattern.table/1 made
  # them. A regular expression among the arguments says how one of them is
  # written, and what the matcher walks is taken from the program.
  @spec call(atom, [term], Limits.t(), tuple) :: Tools.result()
  def call(:source, [%Pattern{source: source}], _limits, _patterns), do: {:ok, source}

  def call(:names, [%Pattern{} = regex], _limits, patterns) do
    case Pattern.find(patterns, regex) do
      %Compiled{names: names} ->
        {:ok, names |> Enum.map(&elem(&1, 0)) |> Enum.sort(), length(names)}

      nil ->
        foreign("Regex.names", regex)
    end
  end

  def call(function, arguments, limits, patterns) when is_map_key(@internal_names, function),
    do: internal(function, arguments, limits, patterns)

  def call(function, arguments, _limits, _patterns),
    do: Library.refuse("Regex", function, arguments)

  # The error for a regular expression that the program does not have. A run
  # holds no such value: only ~r makes one, and what ~r writes is in the
  # program.
  defp foreign(name, regex),
    do: {:error, :bad_argument, [name, "a regular expression that this script writes", regex]}

  # The functions that the script of this module calls as Ampule.regex_first
  # and so on. A stored program can call them with anything, so each looks at
  # all that it is given: a match that the script hands back is checked against
  # the text before a piece is taken out of it.
  defp internal(:regex?, [value], _limits, _patterns), do: {:ok, is_struct(value, Pattern)}

  # The first match, in pieces of work: the places of the match, nil, or the
  # state to call again with, in a tuple of its own.
  defp internal(:regex_first, [regex, text, name, state] = arguments, _limits, patterns)
       when is_binary(name) do
    with {:ok, compiled, extra} <- start(regex, text, name, state, patterns) do
      case Pattern.first(compiled, text, state, @chunk) do
        {:match, places, work} -> {:ok, places, work + extra}
        {:nomatch, work} -> {:ok, nil, work + extra}
        {:more, state, work} -> {:ok, {state}, work + extra}
        {:invalid, work} -> damaged(:regex_first, arguments, work)
      end
    end
  end

  # All the matches, in pieces of work: the list of their places, or what to
  # call again with, in a tuple of its own.
  defp internal(:regex_all, [regex, text, name, progress] = arguments, limits, patterns)
       when is_binary(name) do
    with {:ok, compiled, extra} <- start(regex, text, name, progress, patterns) do
      # A match keeps two places for the whole of it and two for each group of
      # the pattern, until the search is done. So what counts as the elements
      # that one call makes are the matches times the groups.
      most = div(Tools.most(limits), compiled.groups + 1)

      case Pattern.all(compiled, text, progress, @chunk, most) do
        {:done, matches, work} -> {:ok, matches, work + extra}
        {:more, progress, work} -> {:ok, {progress}, work + extra}
        {:over, work} -> {:error, :list_too_large, [Tools.most(limits), name], work + extra}
        {:invalid, work} -> damaged(:regex_all, arguments, work)
      end
    end
  end

  # The options of Regex.split/3 as the function works with them: the number
  # of pieces, with 0 for any number, and whether empty pieces are left out.
  defp internal(:regex_split_options, [options, name], _limits, _patterns)
       when is_binary(name) do
    with {:ok, count} when count <= 8 <- Walk.count(options, 8),
         {:ok, parts, trim} <- split_options(:lists.reverse(options), 0, false) do
      {:ok, {parts, trim}}
    else
      _other ->
        needs = "the options trim: true and parts: 2 as its third argument"
        {:error, :bad_argument, [name, needs, options]}
    end
  end

  # Whether Regex.replace/4 replaces every match, after a look at what it is
  # to put there.
  defp internal(:regex_replace_options, [options, replacement, name], _limits, _patterns)
       when is_binary(name) do
    with true <- replacement?(replacement),
         {:ok, count} when count <= 8 <- Walk.count(options, 8),
         {:ok, global?} <- replace_options(:lists.reverse(options), true) do
      {:ok, global?}
    else
      false ->
        needs = "a text or a function with one to eight parameters as its replacement"
        {:error, :bad_argument, [name, needs, replacement]}

      _other ->
        {:error, :bad_argument, [name, "the option global: false as its last argument", options]}
    end
  end

  # What is made of the matches of a search works with the pattern of the
  # program that its first argument names.
  defp internal(function, [%Pattern{} = regex | _rest] = arguments, limits, patterns) do
    case Pattern.find(patterns, regex) do
      nil -> damaged(function, arguments, 0)
      compiled -> made(function, compiled, arguments, limits)
    end
  end

  defp internal(function, arguments, _limits, _patterns), do: damaged(function, arguments, 0)

  # What Regex.run/2 gives for a match.
  defp made(:regex_captures, compiled, [_regex, text, places, name] = arguments, limits)
       when is_binary(text) and is_binary(name) do
    if Matcher.valid?(places, slots(compiled), byte_size(text)) do
      count = shown(places)

      with :ok <- held(sum(places, count, 0), name, limits),
           do: {:ok, texts(text, places, 0, count), count}
    else
      damaged(:regex_captures, arguments, 0)
    end
  end

  # What Regex.named_captures/2 gives for a match.
  defp made(
         :regex_named,
         %Compiled{names: names} = compiled,
         [_regex, text, places, name] = arguments,
         limits
       )
       when is_binary(text) and is_binary(name) do
    if Matcher.valid?(places, slots(compiled), byte_size(text)) do
      pairs = for {group, index} <- names, do: {group, piece(text, places, index)}
      size = pairs |> Enum.map(&byte_size(elem(&1, 1))) |> Enum.sum()
      with :ok <- held(size, name, limits), do: {:ok, Map.new(pairs), length(names)}
    else
      damaged(:regex_named, arguments, 0)
    end
  end

  # What Regex.scan/2 gives for the matches.
  defp made(:regex_scan, compiled, [_regex, text, matches, name] = arguments, limits)
       when is_binary(text) and is_binary(name) do
    with {:ok, count, cost} <-
           found(compiled, text, matches, name, limits, :regex_scan, arguments),
         pieces = matches |> Enum.map(&shown/1) |> Enum.sum(),
         :ok <- Tools.room(count + pieces, name, limits),
         size = matches |> Enum.map(&sum(&1, shown(&1), 0)) |> Enum.sum(),
         :ok <- held(size, name, limits) do
      {:ok, Enum.map(matches, &texts(text, &1, 0, shown(&1))), cost}
    end
  end

  # What Regex.split/3 gives for the matches.
  defp made(
         :regex_split,
         compiled,
         [_regex, text, matches, {parts, trim}, name] = arguments,
         limits
       )
       when is_binary(text) and is_binary(name) and is_integer(parts) and parts >= 0 and
              is_boolean(trim) do
    with {:ok, count, cost} <-
           found(compiled, text, matches, name, limits, :regex_split, arguments),
         # There is one piece more than there are matches.
         :ok <- Tools.room(count + 1, name, limits) do
      # An empty text is one empty piece, whatever the pattern finds in it.
      pieces =
        cond do
          text != "" -> split(matches, text, 0, parts, trim)
          trim -> []
          true -> [""]
        end

      {:ok, pieces, cost}
    end
  end

  # What Regex.replace/4 gives for the matches and a replacement that is a text.
  defp made(
         :regex_replace,
         compiled,
         [_regex, text, matches, replacement, name] = arguments,
         limits
       )
       when is_binary(text) and is_binary(replacement) and is_binary(name) do
    # Reading the replacement is work for every byte of it, so that is asked
    # for before it is read.
    reading = bsr(byte_size(replacement), 1)

    with :ok <- Tools.work(name, reading, limits),
         {:ok, parts} <- read(template(replacement, name, limits), reading),
         {:ok, count, cost} <-
           read(
             found(compiled, text, matches, name, limits, :regex_replace, arguments),
             reading
           ),
         work = cost + count * (length(parts) + 1) + reading,
         :ok <- Tools.charged(Tools.work(name, work, limits), reading + cost),
         size = byte_size(text) - taken(matches, 0) + filled(matches, parts, 0),
         :ok <- Tools.charged(Tools.fits(size, limits), work) do
      {:ok, filled_in(text, 0, matches, parts, <<>>), work + bsr(size, 4)}
    end
  end

  # What a function that replaces is called with for each of the matches: what
  # the whole of it matched and what the groups matched, as many as the
  # function has parameters.
  defp made(
         :regex_arguments,
         compiled,
         [_regex, text, matches, %Function{arity: arity}, name] = arguments,
         limits
       )
       when is_binary(text) and is_binary(name) and arity in 1..8 do
    with {:ok, count, cost} <-
           found(compiled, text, matches, name, limits, :regex_arguments, arguments),
         :ok <- Tools.room(count * (arity + 1), name, limits),
         size = matches |> Enum.map(&sum(&1, min(arity, shown(&1)), 0)) |> Enum.sum(),
         :ok <- held(size, name, limits) do
      {:ok, Enum.map(matches, &texts(text, &1, 0, arity)), cost + count * arity}
    end
  end

  # What Regex.replace/4 gives for the matches and what a function made for
  # each of them, the last one first.
  defp made(
         :regex_put,
         compiled,
         [_regex, text, matches, made, name] = arguments,
         limits
       )
       when is_binary(text) and is_binary(name) do
    with {:ok, count, cost} <-
           found(compiled, text, matches, name, limits, :regex_put, arguments),
         {:ok, bytes} <- texts?(made, count, 0, name, arguments),
         size = byte_size(text) - taken(matches, 0) + bytes,
         :ok <- Tools.fits(size, limits) do
      {:ok, put_in(text, 0, matches, :lists.reverse(made), <<>>), cost + count + bsr(size, 4)}
    end
  end

  defp made(function, _compiled, arguments, _limits), do: damaged(function, arguments, 0)

  # The error for what only a stored program that was changed can ask for.
  defp damaged(function, arguments, cost),
    do:
      {:error, :bad_argument, ["Ampule.#{function}", "other arguments than these", arguments],
       cost}

  # ------------------------------------------------------------ the search

  # What a search starts with: a regular expression and a text. A pattern with
  # the modifier u works on characters, so its text has to be made of them.
  # That is looked at once, when the search starts.
  #
  # Gives the pattern of the program that the regular expression names, which
  # is what the matcher walks, and what the look at the text cost.
  defp start(%Pattern{} = regex, text, name, state, patterns) when is_binary(text) do
    case Pattern.find(patterns, regex) do
      %Compiled{utf: utf?} = compiled ->
        cost = bsr(byte_size(text), 3)

        cond do
          state != nil or not utf? ->
            {:ok, compiled, 0}

          String.valid?(text) ->
            {:ok, compiled, cost}

          true ->
            needs = "a text of valid UTF-8 for a regular expression with the modifier u"
            {:error, :bad_argument, [name, needs, text], cost}
        end

      nil ->
        foreign(name, regex)
    end
  end

  defp start(regex, text, name, _state, _patterns),
    do: Tools.refuse(name, ["regex", "text"], [regex, text])

  defp slots(%Compiled{groups: groups}), do: 2 * (groups + 1)

  # The matches that a search found, as the script hands them back: no more
  # than one call can work on, each with places inside the text, and each
  # behind the one before it. Gives their number and what looking at them cost.
  defp found(compiled, text, matches, name, limits, function, arguments) do
    with {:ok, count} <- Tools.count(matches, name, limits),
         cost = count * (compiled.groups + 2),
         :ok <- Tools.work(name, cost, limits) do
      if in_order?(matches, slots(compiled), byte_size(text), 0),
        do: {:ok, count, cost},
        else: damaged(function, arguments, cost)
    end
  end

  defp in_order?([], _slots, _size, _from), do: true

  defp in_order?([places | rest], slots, size, from) do
    Matcher.valid?(places, slots, size) and elem(places, 0) >= from and
      in_order?(rest, slots, size, elem(places, 1))
  end

  # ------------------------------------------------------------ pieces

  # The number of groups that a match shows, the whole of it among them: up to
  # the last one that took part.
  defp shown(places), do: shown(places, tuple_size(places))
  defp shown(places, slots) when elem(places, slots - 2) >= 0, do: div(slots, 2)
  defp shown(places, slots), do: shown(places, slots - 2)

  # The bytes that the first groups of a match hold together.
  defp sum(_places, 0, sum), do: sum
  defp sum(places, count, sum), do: sum(places, count - 1, sum + span(places, count - 1))

  # The bytes that one group of a match holds.
  defp span(places, index) do
    case elem(places, 2 * index) do
      start when start < 0 -> 0
      start -> elem(places, 2 * index + 1) - start
    end
  end

  # What one call gives holds no more text than one value can have.
  defp held(size, name, limits) do
    if size <= limits.value_bytes,
      do: :ok,
      else: {:error, :value_too_large, [size, limits.value_bytes, name]}
  end

  # What the groups from one number up to another matched. A group that took
  # no part, and one that the pattern does not have, gives "".
  defp texts(_text, _places, index, count) when index >= count, do: []

  defp texts(text, places, index, count),
    do: [piece(text, places, index) | texts(text, places, index + 1, count)]

  defp piece(text, places, index) when 2 * index + 1 < tuple_size(places) do
    case elem(places, 2 * index) do
      start when start < 0 -> ""
      start -> binary_part(text, start, elem(places, 2 * index + 1) - start)
    end
  end

  defp piece(_text, _places, _index), do: ""

  # ------------------------------------------------------------ splitting
  #
  # As Regex.split/3 of Elixir does it: a match that takes nothing at a place
  # where a piece has just ended does not split, and the last piece is what is
  # left when the number of pieces is reached.

  defp split_options([], parts, trim), do: {:ok, parts, trim}

  defp split_options([{key, value} | rest], parts, trim) do
    case {Tools.name(key), value} do
      {"trim", value} when is_boolean(value) ->
        split_options(rest, parts, value)

      {"parts", value} when is_integer(value) and value > 0 ->
        split_options(rest, value, trim)

      {"parts", value} ->
        if Tools.name(value) == "infinity", do: split_options(rest, 0, trim), else: :error

      _other ->
        :error
    end
  end

  defp split_options(_other, _parts, _trim), do: :error

  defp split(_matches, text, offset, _left, true) when byte_size(text) <= offset, do: []
  defp split(_matches, text, offset, 1, _trim), do: [rest(text, offset)]
  defp split([], text, offset, _left, _trim), do: [rest(text, offset)]

  defp split([places | more], text, offset, left, trim) do
    start = elem(places, 0)
    stop = elem(places, 1)

    cond do
      start < offset ->
        split(more, text, offset, left, trim)

      start == offset and (trim or (offset != 0 and stop == start)) ->
        split(more, text, stop, left, trim)

      true ->
        [binary_part(text, offset, start - offset) | split(more, text, stop, left - 1, trim)]
    end
  end

  defp rest(text, offset), do: binary_part(text, offset, byte_size(text) - offset)

  # ------------------------------------------------------------ replacing

  defp replacement?(replacement) when is_binary(replacement), do: true
  defp replacement?(%Function{arity: arity}), do: arity in 1..8
  defp replacement?(_other), do: false

  defp replace_options([], global?), do: {:ok, global?}

  defp replace_options([{key, value} | rest], _global?) when is_boolean(value) do
    if Tools.name(key) == "global", do: replace_options(rest, value), else: :error
  end

  defp replace_options(_other, _global?), do: :error

  # A call that is refused after the replacement was read has that to pay for:
  # a replacement of a megabyte was read in 21 ms, for nothing.
  defp read({:error, reason, values}, reading), do: {:error, reason, values, reading}
  defp read(other, _reading), do: other

  # A replacement as its pieces: a text, and the number of a group for \1,
  # \g{1} and \0. Two backslashes are one, and any other backslash is itself.
  # A replacement has no more pieces than a list that one call makes has
  # elements.
  defp template(replacement, name, limits) do
    case template(replacement, <<>>, [], Tools.most(limits)) do
      :error ->
        needs = "a replacement in which \\g{ is followed by a number and }"
        {:error, :bad_argument, [name, needs, replacement]}

      :over ->
        {:error, :list_too_large, [Tools.most(limits), name]}

      parts ->
        {:ok, parts}
    end
  end

  defp template(_rest, _text, _parts, left) when left < 0, do: :over
  defp template(<<>>, text, parts, _left), do: :lists.reverse(text(text, parts))

  defp template(<<?\\, ?g, ?{, rest::binary>>, text, parts, left) when rest != <<>> do
    case digits(rest, 0, 0) do
      {number, count, <<?}, rest::binary>>} when count > 0 ->
        template(rest, <<>>, [number | text(text, parts)], left - 2)

      _other ->
        :error
    end
  end

  defp template(<<?\\, ?\\, rest::binary>>, text, parts, left),
    do: template(rest, <<text::binary, ?\\>>, parts, left)

  defp template(<<?\\, digit, rest::binary>>, text, parts, left) when digit in ?0..?9 do
    {number, _count, rest} = digits(rest, digit - ?0, 1)
    template(rest, <<>>, [number | text(text, parts)], left - 2)
  end

  defp template(<<byte, rest::binary>>, text, parts, left),
    do: template(rest, <<text::binary, byte>>, parts, left)

  defp text(<<>>, parts), do: parts
  defp text(text, parts), do: [text | parts]

  # A number that is written out. One that is larger than any group there can
  # be stays that large, however many digits it has.
  defp digits(<<digit, rest::binary>>, number, count) when digit in ?0..?9,
    do: digits(rest, min(number * 10 + digit - ?0, @far), count + 1)

  defp digits(rest, number, count), do: {number, count, rest}

  # The bytes that the matches take out of the text.
  defp taken([], sum), do: sum
  defp taken([places | rest], sum), do: taken(rest, sum + elem(places, 1) - elem(places, 0))

  # The bytes that a replacement puts into the text for the matches.
  defp filled([], _parts, sum), do: sum

  defp filled([places | rest], parts, sum) do
    count = shown(places)

    size =
      Enum.reduce(parts, 0, fn
        part, size when is_binary(part) -> size + byte_size(part)
        group, size when group < count -> size + span(places, group)
        _group, size -> size
      end)

    filled(rest, parts, sum + size)
  end

  # The text with the pieces of a replacement in the place of every match. It
  # is made piece by piece at the end of one text, so that nothing is kept
  # besides what is given back.
  defp filled_in(text, from, [], _parts, made), do: <<made::binary, rest(text, from)::binary>>

  defp filled_in(text, from, [places | more], parts, made) do
    made = <<made::binary, binary_part(text, from, elem(places, 0) - from)::binary>>
    made = fill(text, places, shown(places), parts, made)
    filled_in(text, elem(places, 1), more, parts, made)
  end

  defp fill(_text, _places, _count, [], made), do: made

  defp fill(text, places, count, [part | parts], made) when is_binary(part),
    do: fill(text, places, count, parts, <<made::binary, part::binary>>)

  defp fill(text, places, count, [group | parts], made) when group < count,
    do: fill(text, places, count, parts, <<made::binary, piece(text, places, group)::binary>>)

  defp fill(text, places, count, [_group | parts], made),
    do: fill(text, places, count, parts, made)

  # The text with what a function made in the place of every match.
  defp put_in(text, from, [], [], made), do: <<made::binary, rest(text, from)::binary>>

  defp put_in(text, from, [places | more], [new | rest], made) do
    kept = binary_part(text, from, elem(places, 0) - from)
    put_in(text, elem(places, 1), more, rest, <<made::binary, kept::binary, new::binary>>)
  end

  # What a function made for the matches: a text for each of them. Gives their
  # bytes together.
  defp texts?([], 0, bytes, _name, _arguments), do: {:ok, bytes}

  defp texts?([text | rest], left, bytes, name, arguments) when is_binary(text) and left > 0,
    do: texts?(rest, left - 1, bytes + byte_size(text), name, arguments)

  defp texts?([other | _rest], left, _bytes, name, _arguments) when left > 0,
    do: {:error, :bad_argument, [name, "a function that gives a text as its replacement", other]}

  defp texts?(_other, _left, _bytes, _name, arguments), do: damaged(:regex_put, arguments, 0)
end
