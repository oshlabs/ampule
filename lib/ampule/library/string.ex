defmodule Ampule.Library.String do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Walk

  @table [
    {:native, "length(text)",
     "The number of characters of a text. A character is what a reader takes for one: a letter with its accents counts once.",
     [{~S|String.length("grüße")|, "5"}],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8"},
    {:native, "upcase(text)", "The text in capital letters.",
     [{~S|String.upcase("grüße")|, ~S|"GRÜSSE"|}], "1 for every 2 bytes"},
    {:native, "downcase(text)", "The text in small letters.",
     [{~S|String.downcase("ÀB c")|, ~S|"àb c"|}], "1 for every 2 bytes"},
    {:native, "capitalize(text)",
     "The text with a capital letter as its first character and small letters after it.",
     [{~S|String.capitalize("aMPULE")|, ~S|"Ampule"|}], "1 for every 2 bytes"},
    {:native, "trim(text)", "The text without the whitespace at its start and at its end.",
     [{~S|String.trim("  a b \n")|, ~S|"a b"|}], "1 for every 2 bytes"},
    {:native, "trim_leading(text)", "The text without the whitespace at its start.",
     [{~S|String.trim_leading("  a b ")|, ~S|"a b "|}], "1 for every 2 bytes"},
    {:native, "trim_trailing(text)", "The text without the whitespace at its end.",
     [{~S|String.trim_trailing("  a b ")|, ~S|"  a b"|}], "1 for every 2 bytes"},
    {:native, "split(text)",
     "The words of a text: the pieces between its whitespace, without empty ones.",
     [{~S|String.split(" one  two\nthree ")|, ~S|["one", "two", "three"]|}],
     "1 for every 2 bytes, 1 for every piece, and 1 for every byte of whitespace"},
    {:script, "split(text, pattern, options \\\\ [])",
     "The pieces of a text between the places where a pattern is found. The pattern is a text, a list of texts when there is more than one to split at, or a regular expression, for which this is `Regex.split/3`. The texts of a list have 1,024 bytes together at the most. With `parts: 2` the text is split into that many pieces at most, and with `trim: true` the empty pieces are left out. An empty pattern splits the text into its characters.",
     [
       {~S|String.split("a,b,,c", ",")|, ~S|["a", "b", "", "c"]|},
       {~S|String.split("a,b;c", [",", ";"])|, ~S|["a", "b", "c"]|},
       {~S|String.split("key=a=b", "=", parts: 2)|, ~S|["key", "a=b"]|},
       {~S|String.split("/usr/lib/", "/", trim: true)|, ~S|["usr", "lib"]|},
       {~S|String.split("a1b22c", ~r/\d+/)|, ~S|["a", "b", "c"]|, enable: [:regex]}
     ],
     "1 for every 2 bytes, or 1 for every byte with an empty pattern, and 1 for every piece. With `trim: true`, 1 more for every byte that the pattern took. With a list of texts, 2 more for every byte of them. With a regular expression, what `Regex.split/3` costs"},
    {:script, "replace(text, pattern, replacement)",
     "The text with a replacement at every place where a pattern is found. The pattern is a text, a list of texts that have 1,024 bytes together at the most, or a regular expression, for which this is `Regex.replace/3`.",
     [
       {~S|String.replace("a-b-c", "-", "+")|, ~S|"a+b+c"|},
       {~S|String.replace("a-b_c", ["-", "_"], "")|, ~S|"abc"|},
       {~S|String.replace("+31 (20) 123", ~r/[^0-9]/, "")|, ~S|"3120123"|, enable: [:regex]}
     ],
     "1 for every 2 bytes, or 1 for every byte with an empty pattern, 4 for every place that is replaced, and 1 for every 16 bytes of the result. One call replaces as many places as a list that one call makes has elements. With a list of texts, 2 more for every byte of them. With a regular expression, what `Regex.replace/3` costs"},
    {:script, "match?(text, regex)",
     "Whether a regular expression matches somewhere in a text: `Regex.match?/2` with the text first.",
     [{~S|String.match?("+31201234567", ~r/^\+31/)|, "true", enable: [:regex]}],
     "what `Regex.match?/2` costs"},
    {:native, "contains?(text, pattern)",
     "Whether a text has a pattern in it. With a list of texts, whether it has one of them: the texts of such a list have 1,024 bytes together at the most.",
     [
       {~S|String.contains?("ampule", "pul")|, "true"},
       {~S|String.contains?("ampule", ["x", "y"])|, "false"}
     ], "1 for every 8 bytes. With a list of texts, 2 more for every byte of them"},
    {:native, "starts_with?(text, prefix)",
     "Whether a text starts with another, or with one of a list of texts.",
     [
       {~S|String.starts_with?("ampule", "amp")|, "true"},
       {~S|String.starts_with?("ampule", ["x", "a"])|, "true"}
     ], "1 for every 8 bytes of the prefix, or of every prefix of a list"},
    {:native, "ends_with?(text, suffix)",
     "Whether a text ends with another, or with one of a list of texts.",
     [{~S|String.ends_with?("report.pdf", ".pdf")|, "true"}],
     "1 for every 8 bytes of the suffix, or of every suffix of a list"},
    {:native, "slice(text, range)",
     "The characters of a text from one place to another, counted from 0. A negative place counts from the end.",
     [
       {~S|String.slice("ampule", 1..3)|, ~S|"mpu"|},
       {~S|String.slice("ampule", 2..-1//1)|, ~S|"pule"|}
     ],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8, twice that when a place is counted from the end, and 2 more for every byte when the range has a step"},
    {:native, "slice(text, start, length)",
     "That many characters of a text from a place on, counted from 0. A negative place counts from the end.",
     [
       {~S|String.slice("ampule", 0, 3)|, ~S|"amp"|},
       {~S|String.slice("ampule", -2, 5)|, ~S|"le"|}
     ],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8, and twice that when the place is counted from the end"},
    {:native, "at(text, index)",
     "The character at a place of a text, counted from 0, or `nil` when the text is shorter. A negative place counts from the end.",
     [{~S|String.at("ampule", 2)|, ~S|"p"|}, {~S|String.at("ampule", 9)|, "nil"}],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8, and twice that when the place is counted from the end"},
    {:native, "first(text)", "The first character of a text, or `nil` for an empty one.",
     [{~S|String.first("ampule")|, ~S|"a"|}], "1, and 1 for every 2 bytes of that character"},
    {:native, "last(text)", "The last character of a text, or `nil` for an empty one.",
     [{~S|String.last("ampule")|, ~S|"e"|}],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8"},
    {:native, "pad_leading(text, count, padding \\\\ \" \")",
     "The text with a padding in front of it, so that it has that many characters. A text that is long enough stays as it is. The padding has 256 bytes at most.",
     [
       {~S|String.pad_leading("7", 3, "0")|, ~S|"007"|},
       {~S|String.pad_leading("ampule", 3)|, ~S|"ampule"|}
     ],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8, and 1 for every 4 characters and every 16 bytes of the padding"},
    {:native, "pad_trailing(text, count, padding \\\\ \" \")",
     "The text with a padding after it, so that it has that many characters.",
     [{~S|String.pad_trailing("a", 3, ".")|, ~S|"a.."|}],
     "1 for every 2 bytes, or 2 for every byte of a text that is not valid UTF-8, and 1 for every 4 characters and every 16 bytes of the padding"},
    {:native, "duplicate(text, count)", "The text that many times in a row.",
     [{~S|String.duplicate("ab", 3)|, ~S|"ababab"|}], "1 for every 16 bytes of the result"},
    {:native, "reverse(text)", "The characters of a text from the last to the first.",
     [{~S|String.reverse("ampule")|, ~S|"elupma"|}], "4 for every byte"},
    {:native, "to_integer(text)",
     "The whole number that a text writes in digits. A text that is not one is an error: `Integer.parse/1` is for a text that may not be a number.",
     [
       {~S|String.to_integer("-42")|, "-42"},
       {~S|String.to_integer("4 apples")|, :error,
        ~S|String.to_integer needs a whole number in digits, but this is "4 apples"|}
     ], "1 for every 4 digits, and more for a number of thousands of digits"},
    {:native, "to_float(text)",
     "The float that a text writes, with digits on both sides of its point. A text that is not one is an error: `Float.parse/1` is for a text that may not be a number.",
     [{~S|String.to_float("2.5")|, "2.5"}, {~S|String.to_float("1.0e3")|, "1000.0"}],
     "1 for every 8 bytes"}
  ]

  @moduledoc Docs.page(
               "String",
               """
               The functions of the library that work on text.

               A text is counted in characters as a reader sees them, so a letter with its
               accents is one character, however many bytes it takes. `byte_size/1` of the
               language gives the bytes. A character has less than 4,096 bytes: a text with
               a longer one, a letter under two thousand accents, is refused by the functions
               that go through a text character by character.

               A text can hold bytes that are no characters, as `"\\xFF"` does. The functions
               here do with such a text what Elixir does with it. One thing can differ:
               `upcase/1`, `downcase/1` and `capitalize/1` are given a long text in pieces of
               4,096 bytes, and where a piece ends in 64 bytes or more that are no characters,
               the letter behind them can keep its case where Elixir would change it, or
               change it where Elixir would keep it.

               Elixir takes many times as long to go through the characters of such a text.
               So `length/1`, `last/1`, `at/2`, `slice/2`, `slice/3`, `pad_leading/3` and
               `pad_trailing/3` cost four times as many steps for a text that is not valid
               UTF-8, and one byte that is no character is enough for that. With the default
               limits they refuse such a text of more than 281,072 bytes, or of more than
               140,536 where a place is counted from the end.

               `split/3`, `replace/3` and `match?/2` take a regular expression in a dialect
               that has them, which is one with the feature `:regex`. They then do what the
               functions of `Regex` do, in as many steps: see `Ampule.Library.Regex`.

               What is left out: `String.to_atom/1`, because a script cannot make an atom out
               of text.
               """,
               @table
             )

  # The bytes that the texts of a list to look for have together, at the most.
  @together 1_024

  # What String.split/1 splits at: the whitespace of Unicode that is not there
  # to keep two words together. A test goes through every character that there
  # is and compares.
  @whitespace [" ", "\t", "\n", "\v", "\f", "\r", <<0x85::utf8>>, <<0x1680::utf8>>] ++
                for(point <- 0x2000..0x200A, point != 0x2007, do: <<point::utf8>>) ++
                [<<0x2028::utf8>>, <<0x2029::utf8>>, <<0x205F::utf8>>, <<0x3000::utf8>>]

  # What getting them ready costs: what the same list costs when a script
  # writes it. The BEAM makes its table for them at every call, which takes it
  # 2.6 µs.
  @whitespace_cost 2 * Enum.sum(Enum.map(@whitespace, &byte_size/1)) + length(@whitespace)

  # A pattern that is a regular expression is looked for in many steps, by the
  # functions of Regex. Any other pattern is one step of a function that is
  # written in Elixir.
  #
  # The functions that go round for a search have the name of the function that
  # the script called, as those of Regex have and for the same reason: one
  # function holds the text while the search goes on.
  @script ~S"""
  def split(text, pattern), do: split(text, pattern, [])

  def split(text, pattern, options) do
    if Ampule.regex?(pattern) and is_binary(text) do
      settings = Ampule.regex_split_options(options, "String.split")
      split(pattern, text, settings, "String.split", nil)
    else
      Ampule.string_split(text, pattern, options)
    end
  end

  defp split(regex, text, settings, name, progress) do
    case Ampule.regex_all(regex, text, name, progress) do
      {progress} -> split(regex, text, settings, name, progress)
      matches -> Ampule.regex_split(regex, text, matches, settings, name)
    end
  end

  def replace(text, pattern, replacement) do
    if Ampule.regex?(pattern) and is_binary(text) do
      true = Ampule.regex_replace_options([], replacement, "String.replace")
      replace(pattern, text, replacement, "String.replace", nil)
    else
      Ampule.string_replace(text, pattern, replacement)
    end
  end

  defp replace(regex, text, replacement, name, progress) do
    case Ampule.regex_all(regex, text, name, progress) do
      {progress} -> replace(regex, text, replacement, name, progress)
      matches -> Regex.put(regex, text, matches, replacement, name)
    end
  end

  def match?(text, regex) do
    cond do
      not is_binary(text) ->
        Ampule.refuse("String.match?", "a text as its first argument", text)

      not Ampule.regex?(regex) ->
        Ampule.refuse("String.match?", "a regular expression as its second argument", regex)

      true ->
        match?(regex, text, "String.match?", nil)
    end
  end

  defp match?(regex, text, name, state) do
    case Ampule.regex_first(regex, text, name, state) do
      {state} -> match?(regex, text, name, state)
      found -> found != nil
    end
  end
  """

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: @script}

  @doc false
  @spec call(atom, [term], Ampule.Limits.t()) :: Tools.result()
  def call(:length, [text], limits) when is_binary(text) do
    cost = through(text, limits)

    with {:ok, _place} <- walk(text, cost, "String.length", limits),
         do: {:ok, String.length(text), cost}
  end

  def call(function, [text], limits) when function in [:upcase, :downcase] and is_binary(text) do
    cost = half(text)

    with :ok <- Tools.work(name(function), cost, limits),
         do: Tools.text(cased(text, function, function), cost, limits)
  end

  def call(:capitalize, [text], limits) when is_binary(text) do
    cost = half(text)

    with :ok <- Tools.work("String.capitalize", cost, limits),
         {:ok, _size} <- Tools.first(text, "String.capitalize"),
         do: Tools.text(cased(text, :capitalize, :downcase), cost, limits)
  end

  def call(function, [text], limits)
      when function in [:trim, :trim_leading, :trim_trailing] and is_binary(text),
      do:
        Tools.priced(name(function), half(text), limits, fn -> apply(String, function, [text]) end)

  def call(:split, [text], limits) when is_binary(text),
    do: split(text, @whitespace, true, :infinity, @whitespace_cost, limits)

  def call(:split, [text, pattern], limits) when is_binary(text),
    do: call(:split, [text, pattern, []], limits)

  def call(:split, [text, pattern, options], limits) when is_binary(text) and is_list(options) do
    with {:ok, extra} <- pattern("String.split", pattern, limits),
         {:ok, trim, parts} <- split_options(options) do
      split(text, pattern, trim, parts, extra, limits)
    end
  end

  def call(:replace, [text, pattern, replacement], limits)
      when is_binary(text) and is_binary(replacement) do
    with {:ok, extra} <- pattern("String.replace", pattern, limits),
         cost = split_cost(text, pattern, extra),
         :ok <- Tools.work("String.replace", cost, limits),
         :ok <- characters(text, pattern, "String.replace") do
      replace(text, pattern, replacement, cost, limits)
    end
  end

  def call(:contains?, [text, pattern], limits) when is_binary(text) do
    with {:ok, extra} <- searched("String.contains?", pattern, limits) do
      cost = bsr(byte_size(text), 3) + extra
      Tools.priced("String.contains?", cost, limits, fn -> String.contains?(text, pattern) end)
    end
  end

  def call(:starts_with?, [text, prefix], limits) when is_binary(text) do
    with {:ok, extra} <- texts("String.starts_with?", prefix, limits),
         :ok <- Tools.work("String.starts_with?", extra, limits),
         do: {:ok, String.starts_with?(text, prefix), extra}
  end

  def call(:ends_with?, [text, suffix], limits) when is_binary(text) do
    with {:ok, extra} <- texts("String.ends_with?", suffix, limits),
         :ok <- Tools.work("String.ends_with?", extra, limits),
         do: {:ok, String.ends_with?(text, suffix), extra}
  end

  def call(:slice, [text, %Range{first: first, last: last, step: step}], limits)
      when is_binary(text) and is_integer(first) and is_integer(last) and is_integer(step) and
             step > 0 do
    # Taking every second character looks at them one by one, which is slower.
    more = if step == 1, do: 0, else: 2 * byte_size(text)

    with {:ok, count, cost} <- walks(text, first < 0 or last < 0, more, "String.slice", limits) do
      {:ok, part(text, from_start(first, count), place(last, count), step), cost}
    end
  end

  def call(:slice, [text, %Range{} = range], _limits) when is_binary(text),
    do: {:error, :bad_argument, ["String.slice", "a range that counts up", range]}

  def call(:slice, [text, start, length], limits)
      when is_binary(text) and is_integer(start) and is_integer(length) and length >= 0 do
    with {:ok, count, cost} <- walks(text, start < 0, 0, "String.slice", limits) do
      {:ok, String.slice(text, from_start(start, count), length), cost}
    end
  end

  def call(:at, [text, index], limits) when is_binary(text) and is_integer(index) do
    with {:ok, count, cost} <- walks(text, index < 0, 0, "String.at", limits) do
      place = place(index, count)
      {:ok, if(place >= 0, do: String.at(text, place)), cost}
    end
  end

  def call(:first, [text], _limits) when is_binary(text) do
    with {:ok, size} <- Tools.first(text, "String.first"),
         do: {:ok, if(size > 0, do: binary_part(text, 0, size)), 1 + bsr(size, 1)}
  end

  # Elixir looks for the last character from the start of a text. Here it starts
  # at a place near the end, which is found on the way through the text.
  def call(:last, [text], limits) when is_binary(text) do
    cost = through(text, limits)

    with {:ok, place} <- walk(text, cost, "String.last", limits),
         do: {:ok, String.last(binary_part(text, place, byte_size(text) - place)), cost}
  end

  def call(function, [text, count], limits) when function in [:pad_leading, :pad_trailing],
    do: call(function, [text, count, " "], limits)

  def call(function, [text, count, padding], limits)
      when function in [:pad_leading, :pad_trailing] and is_binary(text) and is_integer(count) and
             count >= 0 and is_binary(padding) do
    if padding == "" or byte_size(padding) > 256 do
      needs = "a padding of 1 to 256 bytes as its third argument"
      {:error, :bad_argument, [name(function), needs, padding]}
    else
      pad(function, text, count, padding, limits)
    end
  end

  def call(:duplicate, [text, count], limits)
      when is_binary(text) and is_integer(count) and count >= 0 do
    size = byte_size(text) * count

    with :ok <- Tools.fits(size, limits),
         do: {:ok, String.duplicate(text, count), bsr(size, 4)}
  rescue
    # An empty text any number of times is within every limit, and Elixir
    # still does not take a count that is larger than the machine counts to.
    ArgumentError ->
      {:error, :bad_argument, ["String.duplicate", "a smaller count", count]}
  end

  def call(:reverse, [text], limits) when is_binary(text) do
    cost = 4 * byte_size(text)

    with :ok <- Tools.work("String.reverse", cost, limits),
         {:ok, turned} <- turned(text, runs(text, byte_size(text), 0, []), byte_size(text), []),
         do: {:ok, turned, cost}
  end

  def call(:to_integer, [text], limits) when is_binary(text) do
    case Library.Integer.parse(text, limits) do
      {:ok, number, "", cost} -> {:ok, number, cost}
      {:error, _reason, _values, _cost} = error -> error
      _other -> {:error, :bad_argument, ["String.to_integer", "a whole number in digits", text]}
    end
  end

  def call(:to_float, [text], limits) when is_binary(text) do
    cost = bsr(byte_size(text), 3)

    with :ok <- Tools.work("String.to_float", cost, limits) do
      {:ok, String.to_float(text), cost}
    end
  rescue
    ArgumentError ->
      needs = "a float in digits, with a point"
      {:error, :bad_argument, ["String.to_float", needs, text]}
  end

  def call(function, arguments, _limits), do: Library.refuse("String", function, arguments)

  defp name(function), do: "String." <> Atom.to_string(function)

  defp half(text), do: bsr(byte_size(text), 1)

  # ------------------------------------------------------------ characters

  # What going through the characters of a text once costs. Elixir takes many
  # times as long for a byte that is no character as for a letter, and leaves
  # more garbage, which a run that holds much pays for in time as well. Whether
  # a text has such a byte is asked only when its work can fit into one step.
  defp through(text, limits) do
    cost = half(text)

    if cost > Tools.step(limits) or String.valid?(text), do: cost, else: 2 * byte_size(text)
  end

  # Before Elixir goes through the characters of a text: the work fits into one
  # step, and no character is too long. Gives a place near the end of the text
  # at which a character starts.
  defp walk(text, cost, name, limits) do
    with :ok <- Tools.work(name, cost, limits), do: Tools.characters(text, name)
  end

  # What going through a text once costs, and twice when a place is counted
  # from its end: then the characters are counted first, and that number is
  # given.
  # A place that is counted from the end of a text of so many characters, as
  # one that is counted from its start. Before the start it is below 0.
  defp place(place, count) when place < 0, do: place + count
  defp place(place, _count), do: place

  # The same for the place where a part starts: a part starts at the start of
  # the text at the earliest.
  defp from_start(place, count), do: max(place(place, count), 0)

  # The characters from one place to another, both counted from the start, and
  # of those every one that the step of the range names.
  defp part(_text, first, last, _step) when last < first, do: ""
  defp part(text, first, last, 1), do: String.slice(text, first, last - first + 1)

  defp part(text, first, last, step),
    do: every(String.slice(text, first, last - first + 1), step, 0, "")

  defp walks(text, from_end?, more, name, limits) do
    once = through(text, limits)
    cost = if from_end?, do: 2 * once + more, else: once + more

    with {:ok, _place} <- walk(text, cost, name, limits),
         do: {:ok, if(from_end?, do: String.length(text), else: 0), cost}
  end

  # Elixir changes the case of a text with some 70 bytes of memory for each of
  # its bytes, so a long text goes to it in pieces. Each letter is changed by
  # itself, whatever stands next to it, so a piece can end between any two. The
  # first piece has all of the first character, which is the one that
  # String.capitalize/1 looks at.
  defp cased(text, first, others), do: cased(text, 0, first, others, [])

  defp cased(text, from, function, others, done) do
    stop = cut(text, from)
    piece = apply(String, function, [binary_part(text, from, stop - from)])

    if stop == byte_size(text),
      do: IO.iodata_to_binary(:lists.reverse([piece | done])),
      else: cased(text, stop, others, others, [piece | done])
  end

  # Where a piece for a function that changes the case ends. Elixir goes
  # through a text by the bytes that a character starts with, and takes the
  # byte behind them along whatever it is: in "\xC3A" it leaves the A as it is.
  # A piece must not end inside such a group. None of them goes on behind a
  # character that is whole, so a piece ends behind the last of those in its
  # last 64 bytes. In a text of characters that is where Tools.piece/2 ends it.
  # A piece that ends in 64 bytes without one character is not looked through
  # further, and then a letter behind it can come out other than in Elixir.
  defp cut(text, from) do
    stop = Tools.piece(text, from)

    if stop == byte_size(text),
      do: stop,
      else: behind(text, stop, max(stop - 64, from + 1), stop)
  end

  defp behind(_text, stop, least, at) when at < least, do: stop

  defp behind(text, stop, least, at) do
    if whole?(text, at), do: at, else: behind(text, stop, least, at - 1)
  end

  # Whether a character ends at a place of a text.
  defp whole?(text, at) do
    case :binary.at(text, at - 1) do
      byte when byte < 0x80 -> true
      byte when byte >= 0xC0 -> false
      _follows -> ends?(text, at, 2) or ends?(text, at, 3) or ends?(text, at, 4)
    end
  end

  defp ends?(text, at, size) when at >= size,
    do: match?(<<_::utf8>>, binary_part(text, at - size, size))

  defp ends?(_text, _at, _size), do: false

  # Elixir turns around each run of characters, and leaves a byte that is no
  # character where it is: "ab\xFFcd" becomes "ba\xFFdc". It does that in a
  # time that grows with the square of the number of such bytes. So the library
  # finds the runs itself, which are given here with the last of them first,
  # and puts what is between them back as it was.
  defp turned(text, [{start, stop} | before], next, done) do
    between = binary_part(text, stop, next - stop)
    run = binary_part(text, start, stop - start)

    with {:ok, places} <- Tools.places(run, "String.reverse") do
      turned(text, before, start, [reversed(run, places, stop - start, []), between | done])
    end
  end

  defp turned(text, [], next, done),
    do: {:ok, IO.iodata_to_binary([binary_part(text, 0, next) | done])}

  # Where the runs of characters of a text start and end, the last run first.
  defp runs(<<_::utf8, rest::binary>>, size, start, found), do: runs(rest, size, start, found)

  defp runs(<<_byte, rest::binary>>, size, start, found) do
    at = size - byte_size(rest) - 1
    runs(rest, size, at + 1, run(start, at, found))
  end

  defp runs(<<>>, size, start, found), do: run(start, size, found)

  defp run(start, stop, found) when stop > start, do: [{start, stop} | found]
  defp run(_start, _stop, found), do: found

  # A run goes to Elixir in pieces, which keeps what Elixir needs for it small:
  # each from one place at which a character starts to the next, the last piece
  # first.
  defp reversed(text, [place | before], stop, done) do
    piece = String.reverse(binary_part(text, place, stop - place))
    reversed(text, before, place, [piece | done])
  end

  defp reversed(_text, [], _stop, done), do: :lists.reverse(done)

  # Every nth character of a text. What is taken grows as a text and not as a
  # list of characters, which would take some 50 bytes for each of them.
  defp every(text, step, left, taken) do
    case String.next_grapheme_size(text) do
      nil ->
        taken

      {size, rest} when left == 0 ->
        every(rest, step, step - 1, <<taken::binary, binary_part(text, 0, size)::binary>>)

      {_size, rest} ->
        every(rest, step, left - 1, taken)
    end
  end

  # ------------------------------------------------------------ patterns

  # What a text is split at: a text, or a list of texts of which none is empty.
  # Gives what getting the pattern ready costs.
  defp pattern(_name, pattern, _limits) when is_binary(pattern),
    do: {:ok, bsr(byte_size(pattern), 3)}

  # No texts to split at: the text stays in one piece.
  defp pattern(_name, [], _limits), do: {:ok, 0}

  defp pattern(name, [_first | _rest] = patterns, limits) do
    case bytes(patterns, 0, Tools.most(limits)) do
      {:ok, bytes, count, true} -> together(name, patterns, bytes, count)
      _other -> not_a_pattern(name, patterns)
    end
  end

  defp pattern(name, other, _limits), do: not_a_pattern(name, other)

  defp not_a_pattern(name, pattern) do
    needs = "a text, or a list of texts that are not empty, as its second argument"
    {:error, :bad_argument, [name, needs, pattern]}
  end

  # To look for the texts of a list all at once, the BEAM makes a table of some
  # 2,000 bytes for every byte of them, in memory that the limit of a run does
  # not count. So the texts of a list have few bytes together, and each of
  # them costs as much as making its part of the table takes.
  defp together(_name, _patterns, bytes, count) when bytes <= @together,
    do: {:ok, 2 * bytes + count}

  defp together(name, patterns, _bytes, _count) do
    needs = "a list of texts that have #{@together} bytes together at the most"
    {:error, :bad_argument, [name, needs, patterns]}
  end

  # What a text is looked for inside another: a text, or a list of texts that
  # the BEAM looks for all at once.
  defp searched(name, list, limits) when is_list(list) do
    case bytes(list, 0, Tools.most(limits)) do
      {:ok, bytes, count, _none_empty?} -> together(name, list, bytes, count)
      :error -> texts(name, list, limits)
    end
  end

  defp searched(name, other, limits), do: texts(name, other, limits)

  # What a text starts or ends with: a text or a list of texts, which are
  # looked at one after the other.
  defp texts(_name, text, _limits) when is_binary(text), do: {:ok, bsr(byte_size(text), 3)}

  defp texts(name, list, limits) when is_list(list) do
    case bytes(list, 0, Tools.most(limits)) do
      {:ok, bytes, count, _none_empty?} ->
        {:ok, bsr(bytes, 3) + count}

      :error ->
        {:error, :bad_argument, [name, "a text or a list of texts as its second argument", list]}
    end
  end

  defp texts(name, other, _limits),
    do: {:error, :bad_argument, [name, "a text or a list of texts as its second argument", other]}

  # The bytes of the texts of a list and their number, and whether none of them
  # is empty. A list that has something else in it, or that is very long, is
  # not a list of patterns.
  defp bytes(list, count, most), do: bytes(list, 0, count, true, most)

  defp bytes([], bytes, count, full?, _most), do: {:ok, bytes, count, full?}

  defp bytes([text | rest], bytes, count, full?, most) when is_binary(text) and count < most,
    do: bytes(rest, bytes + byte_size(text), count + 1, full? and text != "", most)

  defp bytes(_other, _bytes, _count, _full?, _most), do: :error

  # ------------------------------------------------------------ splitting

  # trim: and parts:, the first of each when one is written twice.
  defp split_options(options) do
    with {:ok, count} when count <= 8 <- Walk.count(options, 8),
         {:ok, trim, parts} <- options(:lists.reverse(options), false, :infinity) do
      {:ok, trim, parts}
    else
      _other ->
        needs = "the options trim: true and parts: 2 as its third argument"
        {:error, :bad_argument, ["String.split", needs, options]}
    end
  end

  defp options([], trim, parts), do: {:ok, trim, parts}

  defp options([{key, value} | rest], trim, parts) do
    case {Tools.name(key), value} do
      {"trim", value} when is_boolean(value) ->
        options(rest, value, parts)

      {"parts", value} when is_integer(value) and value > 0 ->
        options(rest, trim, value)

      {"parts", value} ->
        if Tools.name(value) == "infinity", do: options(rest, trim, :infinity), else: :error

      _other ->
        :error
    end
  end

  defp options(_other, _trim, _parts), do: :error

  # A list that one call makes has a number of elements at most, so the text is
  # split into one piece more than that at most: more pieces than that say that
  # there would be too many.
  defp split(text, pattern, trim, parts, extra, limits) do
    most = Tools.most(limits)
    cost = split_cost(text, pattern, extra)
    wanted = if parts == :infinity or parts > most, do: most + 1, else: parts

    with :ok <- Tools.work("String.split", cost, limits),
         :ok <- characters(text, pattern, "String.split") do
      pieces = String.split(text, pattern, trim: trim, parts: wanted)
      count = length(pieces)

      if count > most,
        do: {:error, :list_too_large, [most, "String.split"], cost},
        else: {:ok, pieces, cost + count + left_out(trim, pieces, text)}
    end
  end

  # With trim: true an empty piece is looked for and then left out, so a text of
  # nothing but blanks is a million pieces of work and gives none. How many there
  # were is not known afterwards. They are paid for by the bytes that the pattern
  # took, of which each place has one at the least. That is charged when the work
  # is done, so a text is not refused for it.
  defp left_out(true, pieces, text), do: found(pieces, byte_size(text))
  defp left_out(false, _pieces, _text), do: 0

  # Replacing is splitting at the pattern and joining with the replacement. That
  # way the size of the result is known before it is made, and what is made on
  # the way there has a limit.
  defp replace(text, pattern, replacement, cost, limits) do
    most = Tools.most(limits)
    pieces = String.split(text, pattern, parts: most + 2)
    places = length(pieces) - 1
    size = byte_size(text) - found(pieces, byte_size(text)) + places * byte_size(replacement)
    cost = cost + 4 * places + bsr(max(size, 0), 4)

    cond do
      places > most ->
        {:error, :list_too_large, [most, "String.replace"], cost}

      size > limits.value_bytes ->
        {:error, :value_too_large, [size, limits.value_bytes], cost}

      true ->
        {:ok, pieces |> Enum.intersperse(replacement) |> IO.iodata_to_binary(), cost}
    end
  end

  # Splitting into characters looks for the end of each of them, which costs
  # more than looking for a pattern.
  defp split_cost(text, "", _extra), do: byte_size(text)
  defp split_cost(text, _pattern, extra), do: half(text) + extra

  # Only an empty pattern makes Elixir look for the characters of a text.
  defp characters(text, "", name),
    do: with({:ok, _place} <- Tools.characters(text, name), do: :ok)

  defp characters(_text, _pattern, _name), do: :ok

  # The bytes of the text that the pattern took: what the pieces do not have.
  defp found([], left), do: left
  defp found([piece | rest], left), do: found(rest, left - byte_size(piece))

  # ------------------------------------------------------------ padding

  defp pad(function, text, count, padding, limits) do
    cost = through(text, limits) + bsr(count, 2)

    with {:ok, _place} <- walk(text, cost, name(function), limits),
         missing = max(count - String.length(text), 0),
         rounds = div(missing + String.length(padding) - 1, String.length(padding)),
         made = rounds * byte_size(padding),
         # The characters of the text were counted by then, which is paid for.
         :ok <- Tools.charged(Tools.fits(byte_size(text) + made, limits), cost) do
      # The padding is made by itself, so that the text is gone through once.
      filler = String.pad_leading("", missing, padding)

      # A character of the padding can be 256 bytes, so what is made is paid
      # for by its bytes as well: with the characters alone, a step made a
      # kilobyte.
      {:ok, if(function == :pad_leading, do: filler <> text, else: text <> filler),
       cost + bsr(made, 4)}
    end
  end
end
