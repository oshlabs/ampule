defmodule Ampule.Report do
  @moduledoc ~S"""
  A description of a place in a run: where it is, how it got there, and what the
  variables hold.

  A run that fails carries a report in its `Ampule.Error`, and `Ampule.where/1` gives
  one for a run that is paused.

  A report is plain data of limited size, whatever the script holds. Values of the
  script are in it only as text, and that text is cut off: a variable that holds a
  megabyte of text is shown with its first characters and its size.

  A report can be printed and logged as it is. Text that the script chose is in it
  without the characters that do something to a terminal or to a log: the ends of
  lines, the tab, the escape character and the other control characters, and the
  characters that turn the direction of text around. Where the script wrote one, as
  in a text that it raises, the report has a space.

  ## Examples

      iex> source = ~S\"""
      ...> def count(n) do
      ...>   1 + count(n + 1)
      ...> end
      ...>
      ...> count("one")
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, file: "count.amp")
      iex> {:error, error, _run} = Ampule.run(program)
      iex> error.report.at
      %{file: "count.amp", module: nil, line: 2, column: 15, in: "count/1"}
      iex> error.report.stack
      [%{in: "the main flow", file: "count.amp", module: nil, line: 5, times: 1, through: nil}]
      iex> error.report.variables
      [{"n", ~S("one")}]

  `Ampule.Report.format(error.report, source: source)` gives this text for it:

  ```text
  ** (script error) arithmetic needs numbers, but this is "one" and 1
      count.amp:2:15: in count/1
        |
      2 |   1 + count(n + 1)
        |               ^
      called from the main flow, count.amp:5
      variables there: n = "one"
  ```

  ## Places in script modules

  A place can be in a script module that the script was built from. It then has the
  name of that module, and its file is the one that the loader named for the module:

      iex> loader = fn "Shop" ->
      ...>   {:ok, "defmodule Shop do\n  def total(price, count), do: price * count\nend", file: "shop.amp"}
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|Shop.total("ten", 3)|, %Ampule.Dialect{}, loader: loader)
      iex> {:error, error, _run} = Ampule.run(program)
      iex> error.report.at
      %{file: "shop.amp", module: "Shop", line: 2, column: 38, in: "Shop.total/2"}
      iex> error.report |> Ampule.Report.format(loader: loader) |> String.split("\n") |> Enum.take(5)
      [
        ~S|** (script error) arithmetic needs numbers, but this is "ten" and 3|,
        "    shop.amp:2:38: in Shop.total/2",
        "      |",
        "    2 |   def total(price, count), do: price * count",
        "      |                                      ^"
      ]

  """

  import Ampule.Walk, only: [is_exposed: 1]

  alias Ampule.Door
  alias Ampule.Exposed
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Render
  alias Ampule.Suggest
  alias Ampule.Symbol
  alias Ampule.Type

  defstruct kind: :error,
            message: "",
            hint: nil,
            at: nil,
            stack: [],
            more_calls: 0,
            variables: [],
            waiting: nil,
            host: nil

  @typedoc ~S"""
  A place in a script: the file, the line and the column, and the function it is in,
  such as `"count/1"` or `"the main flow"`.

  `:module` is the name of the script module that the place is in, and `nil` for a
  place in the script itself. The file is then the one that the loader named for
  that module, or `nil`, and the function has the name of the module in front, as in
  `"Routing.weight/2"`.
  """
  @type place :: %{
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          in: String.t()
        }

  @typedoc ~S"""
  A call that had not returned yet: the function the call is written in, the place of
  the call, and how many times in a row the same call was found.

  `:through` is the function of the library that the call went through, such as
  `"Enum.map"`, when what was called is a function that the script gave to the
  library. It is `nil` for a call of a function of the script.
  """
  @type call :: %{
          in: String.t(),
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          times: pos_integer,
          through: String.t() | nil
        }

  @typedoc ~S"""
  Where a script waited when an event reached it: the place of the call of the effect,
  the nearest calls that led there, and how many calls there were beyond those.
  """
  @type waiting :: %{at: place, stack: [call], more_calls: non_neg_integer}

  @typedoc ~S"""
  What happened in the code of the host, for the host developer: one line that says
  it, and the frames of the host's code where it happened, innermost first. A frame
  has the number of arguments of a call and never the arguments.
  """
  @type host :: %{message: String.t(), stack: [String.t()]}

  @typedoc ~S"""
  A report.

  - `:kind`: `:error` for a run that failed, `:waiting` for one that waits for an answer
    of the host, `:paused` for one that can go on at once, `:done` for one that has
    ended.
  - `:message`: what happened, in one sentence.
  - `:hint`: a suggestion, or `nil`.
  - `:at`: the place, or `nil` when there is none, as for a run that has ended.
  - `:stack`: the calls that led there, nearest first. A call that is repeated is one
    entry with a count, and at most 25 calls are looked at.
  - `:more_calls`: how many calls there are beyond those.
  - `:variables`: the variables that can be seen at the place, each with its value as
    text that is cut off. At most 20 are listed.
  - `:waiting`: for a place inside a handler, where the script waited when the event
    came that the handler is for. What the script was doing there is gone, so this is
    all that is left of it: the place, and at most 5 of the calls that led there.
    `nil` otherwise.
  - `:host`: for an error that came out of the code of the host, such as a command
    that raised, what happened there. It is meant for the host developer and not for
    the author of the script, since the message of an exception can give away what is
    inside the host. `format/2` leaves it out unless it is asked for. `nil` otherwise.
  """
  @type t :: %__MODULE__{
          kind: :error | :waiting | :paused | :done,
          message: String.t(),
          hint: String.t() | nil,
          at: place | nil,
          stack: [call],
          more_calls: non_neg_integer,
          variables: [{name :: String.t(), value :: String.t()}],
          waiting: waiting | nil,
          host: host | nil
        }

  @max_calls 25
  @max_calls_of_a_wait 5
  @max_variables 20
  @max_keys_for_a_hint 64
  @excerpt_characters 160
  @raised_bytes 300
  @max_arguments 8

  @doc ~S"""
  The report as text.

  ## Options

  - `:source`: the text of the script. With it, the text shows the line of the script
    with a marker under the place.
  - `:loader`: the function that gives the text of a script module, as
    `Ampule.compile/3` takes it. With it, the text shows the line for a place in a
    module as well. It is asked for the one module that the place is in, and it
    gives the text as it is today: the line is the right one for as long as the
    module has not been edited since the script was compiled.
  - `:host`: `true` to show the part for the host developer as well.

  ## Examples

      iex> source = "price = 100\nprice <> \" euro\""
      iex> {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      iex> {:error, error, _run} = Ampule.run(program)
      iex> text = Ampule.Report.format(error.report)
      iex> String.split(text, "\n")
      [
        ~S|** (script error) <> joins two pieces of text, but this is 100 and " euro"|,
        "    script:2:7: in the main flow",
        "    variables there: price = 100"
      ]

  With `source: source` the same report reads:

  ```text
  ** (script error) <> joins two pieces of text, but this is 100 and " euro"
      script:2:7: in the main flow
        |
      2 | price <> " euro"
        |       ^
      variables there: price = 100
  ```
  """
  @spec format(t, keyword) :: String.t()
  def format(%__MODULE__{} = report, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, source: nil, loader: nil, host: false)
    parts = parts(report, opts)

    lines =
      parts.head ++
        parts.at ++
        Enum.map(report.stack, &call_line/1) ++
        more_lines(report.more_calls) ++
        parts.waiting ++
        variable_lines(report.variables) ++
        parts.host

    Enum.join(lines, "\n")
  end

  @doc false
  # The lines of a report that the text of the details of a run has as well (see
  # Ampule.Run.Details.format/2): what happened, the place, where a handler came
  # in between, and the part for the host developer.
  @spec parts(t, keyword) :: %{
          head: [String.t()],
          at: [String.t()],
          waiting: [String.t()],
          host: [String.t()]
        }
  def parts(%__MODULE__{} = report, opts) when is_list(opts) do
    head =
      case report.kind do
        :error -> "** (script error) " <> report.message
        :paused -> "paused: " <> report.message
        _waiting_or_done -> report.message
      end

    head = if report.hint, do: head <> ", " <> report.hint, else: head

    %{
      head: [head],
      at: at_lines(report.at, opts),
      waiting: waiting_lines(report.waiting),
      host: host_lines(opts[:host] == true && report.host)
    }
  end

  defp at_lines(nil, _opts), do: []

  defp at_lines(at, opts) do
    source = text_of(at.module, opts)
    excerpt = if is_binary(source) and at.line, do: excerpt(source, at.line)
    place_lines(shown(at), at.line, at.column, at.in, excerpt)
  end

  # The text that a place is in: that of the script, or that of a module as the
  # loader has it.
  defp text_of(nil, opts), do: opts[:source]

  defp text_of(module, opts) do
    loader = opts[:loader]

    case is_function(loader, 1) && loader.(module) do
      {:ok, source} -> source
      {:ok, source, _more} -> source
      _none -> nil
    end
  end

  @doc false
  # What the text of a place is called: its file, or else its module.
  @spec shown(%{
          :file => String.t() | nil,
          :module => String.t() | nil,
          optional(atom) => term
        }) :: String.t()
  def shown(%{file: file, module: module}), do: file || module || "script"

  @doc false
  @spec call_line(call) :: String.t()
  def call_line(call) do
    times = if call.times > 1, do: " (#{call.times} times)", else: ""
    place = if call.line, do: ", #{shown(call)}:#{call.line}", else: ""
    through = if call.through, do: ", through #{call.through}", else: ""
    "    called from #{call.in}#{place}#{through}#{times}"
  end

  @doc false
  @spec more_lines(non_neg_integer) :: [String.t()]
  def more_lines(0), do: []
  def more_lines(1), do: ["    ... and 1 more call"]
  def more_lines(count) when is_integer(count), do: ["    ... and #{count} more calls"]

  defp waiting_lines(nil), do: []

  defp waiting_lines(%{at: at, stack: stack, more_calls: more}) do
    [
      "    which handles an event that arrived",
      "    while the script was waiting at #{shown(at)}:#{at.line}, in #{at.in}"
    ] ++ Enum.map(stack, &call_line/1) ++ more_lines(more)
  end

  defp variable_lines([]), do: []

  defp variable_lines(variables) do
    one =
      "    variables there: " <>
        Enum.map_join(variables, ", ", fn {name, value} -> "#{name} = #{value}" end)

    if byte_size(one) <= 110,
      do: [one],
      else: [
        "    variables there:"
        | Enum.map(variables, fn {name, value} -> "        #{name} = #{value}" end)
      ]
  end

  defp host_lines(%{message: message, stack: stack}),
    do: ["    in the host application: " <> message | Enum.map(stack, &("        " <> &1))]

  defp host_lines(_none), do: []

  @doc false
  # The lines that show a place: file, line and column, the function it is in when
  # there is one, and the line of the script with a marker when that is given.
  # Diagnostics use them as well.
  @spec place_lines(
          String.t() | nil,
          pos_integer | nil,
          pos_integer | nil,
          String.t() | nil,
          String.t() | nil
        ) :: [String.t()]
  def place_lines(_file, nil, _column, nil, _excerpt), do: []
  def place_lines(_file, nil, _column, label, _excerpt), do: ["    in #{label}"]

  def place_lines(file, line, column, label, excerpt) do
    column_text = if column, do: ":#{column}", else: ""
    label_text = if label, do: ": in #{label}", else: ""
    first = "    #{file || "script"}:#{line}#{column_text}#{label_text}"

    if excerpt do
      number = Integer.to_string(line)
      pad = String.duplicate(" ", byte_size(number))

      marker =
        if column && column <= @excerpt_characters,
          do: ["    #{pad} |#{String.duplicate(" ", column)}^"],
          else: []

      [first, "    #{pad} |", "    #{number} | #{excerpt}"] ++ marker
    else
      [first]
    end
  end

  @doc false
  # One line of a text, cut off, with every byte that is not text replaced, and
  # with a space for every character that plain/1 takes out. A tab is one of
  # them. So a column counts to the same character of the excerpt as of the
  # line, and the marker stands under it.
  @spec excerpt(binary, pos_integer) :: String.t() | nil
  def excerpt(source, line) when is_binary(source) and is_integer(line) and line > 0 do
    case source |> String.split("\n", parts: line + 1) |> Enum.at(line - 1) do
      nil ->
        nil

      text ->
        text = text |> start(8 * @excerpt_characters) |> String.trim_trailing("\r")
        text = if String.valid?(text), do: text, else: String.replace_invalid(text)
        text |> String.slice(0, @excerpt_characters) |> plain()
    end
  end

  # The first bytes of a line. Elixir finds the characters of a text with far
  # more memory than the text has bytes, and one character can be as long as a
  # line is, so no more of a line goes to it than an excerpt can show.
  defp start(text, bytes) when byte_size(text) <= bytes, do: text

  defp start(text, bytes) do
    case :unicode.characters_to_binary(binary_part(text, 0, bytes)) do
      {:incomplete, whole, _rest} -> whole
      _other -> binary_part(text, 0, bytes)
    end
  end

  # ------------------------------------------------------------ text that can be shown

  @doc false
  # Whether a character must not reach a terminal or a log from the text of a
  # script or of a stored program. Such a character does something where a
  # person expects text: it ends a line, it steers the terminal, or it turns
  # the order around in which the characters after it are shown.
  #
  # These are the control characters, which hold the tab, the ends of lines,
  # the escape character and the forms of its sequences that are one character
  # (U+0000 to U+001F and U+007F to U+009F), the separators of lines and of
  # paragraphs (U+2028 and U+2029), and the characters that set the direction
  # of text (U+061C, U+200E, U+200F, U+202A to U+202E and U+2066 to U+2069).
  #
  # This one function decides it for every text that a script or a stored
  # program chooses: plain/1 makes the text of a report and of a diagnostic
  # with it, and plain?/1 is what the loader holds a stored name to.
  @spec control?(char) :: boolean
  def control?(char)
      when char in 0x00..0x1F or char in 0x7F..0x9F or char in [0x061C, 0x200E, 0x200F] or
             char in 0x2028..0x202E or char in 0x2066..0x2069,
      do: true

  def control?(char) when is_integer(char), do: false

  @doc false
  # Whether a binary is text without such a character.
  @spec plain?(binary) :: boolean
  def plain?(<<char, rest::binary>>) when char >= 0x20 and char < 0x7F, do: plain?(rest)
  def plain?(<<char::utf8, rest::binary>>), do: not control?(char) and plain?(rest)
  def plain?(<<>>), do: true
  def plain?(_not_text), do: false

  @doc false
  # The text with a space in the place of every such character. It is one
  # space for one character, so a column counts to the same character as
  # before. A byte that is not text becomes U+FFFD, the character that stands
  # for one.
  @spec plain(binary) :: String.t()
  def plain(text) when is_binary(text), do: if(plain?(text), do: text, else: spaced(text, ""))

  defp spaced(<<char::utf8, rest::binary>>, plain) do
    if control?(char),
      do: spaced(rest, <<plain::binary, " ">>),
      else: spaced(rest, <<plain::binary, char::utf8>>)
  end

  defp spaced(<<_byte, rest::binary>>, plain), do: spaced(rest, <<plain::binary, 0xFFFD::utf8>>)
  defp spaced(<<>>, plain), do: plain

  # ------------------------------------------------------------ making a report

  @doc false
  # A report about a place in a run. The place is the node, the variables and the
  # continuation of that moment, or nil.
  @spec build(
          Program.t(),
          :error | :waiting | :paused,
          String.t(),
          String.t() | nil,
          {non_neg_integer, map, list} | nil
        ) :: t
  def build(%Program{} = program, kind, message, hint, nil) do
    _ = program
    %__MODULE__{kind: kind, message: message, hint: hint}
  end

  def build(%Program{} = program, kind, message, hint, place) do
    debug = Program.debug(program)
    files = Program.texts(program)

    {_nodes, _functions, layout, shared, _tables} = Program.code(program)
    script_nodes = elem(layout, 0)

    case outside(place, script_nodes) do
      nil ->
        %__MODULE__{kind: kind, message: message, hint: hint}

      {id, env, k} ->
        {calls, more} = stack(k, debug, files, script_nodes, nil, 0, [])

        %__MODULE__{
          kind: kind,
          message: message,
          hint: hint,
          at: place(id, debug, files),
          stack: calls,
          more_calls: more,
          variables: variables(id, env, debug, shared),
          waiting: waiting(List.last(k), debug, files)
        }
    end
  end

  @doc false
  # build/5 for a report that is made from what a script left behind. Should that
  # fail, the failure stays in here, because an exception would carry values of
  # the script with it in its stack trace. The report then has no place.
  @spec made(
          Program.t(),
          :error | :waiting | :paused,
          String.t(),
          String.t() | nil,
          {non_neg_integer, map, list} | nil
        ) :: t
  def made(%Program{} = program, kind, message, hint, place) do
    build(program, kind, message, hint, place)
  rescue
    _exception -> %__MODULE__{kind: kind, message: message, hint: hint}
  catch
    _kind, _reason -> %__MODULE__{kind: kind, message: message, hint: hint}
  end

  @doc false
  # The frame that a handler leaves at the end of its continuation: where the
  # run waited when the event came, read off the continuation of that moment.
  # It keeps the node of the wait and those of the nearest calls of the script.
  @spec took(non_neg_integer, non_neg_integer, list, non_neg_integer) ::
          {:took, non_neg_integer, non_neg_integer, [non_neg_integer], non_neg_integer}
  def took(handler, wait, k, first)
      when is_integer(handler) and is_integer(wait) and is_list(k) and is_integer(first) do
    calls = for {:ret, _env, call} <- k, call < first, do: call
    {kept, more} = Enum.split(calls, @max_calls_of_a_wait)
    {:took, handler, wait, kept, length(more)}
  end

  defp waiting({:took, _handler, wait, calls, more}, debug, files) do
    stack =
      for call <- calls do
        at = place(call, debug, files)
        %{in: at.in, file: at.file, module: at.module, line: at.line, times: 1, through: nil}
      end

    %{at: place(wait, debug, files), stack: fold(stack), more_calls: more}
  end

  defp waiting(_frame, _debug, _files), do: nil

  # A place inside a function of the library is shown as the place of the call
  # that led into the library: that is where the script stands. The code of the
  # library comes after the code of the script, from the node "first" on.
  defp outside({id, _env, _k} = place, first) when id < first, do: place
  defp outside({_id, _env, k}, first), do: caller(k, first)

  defp caller([{:ret, env, call} | k], first) when call < first, do: {call, env, k}
  defp caller([_frame | k], first), do: caller(k, first)
  defp caller([], _first), do: nil

  @doc false
  # The text that a node is written in is that of the function it is in: the
  # script, or one of its modules.
  @spec place(non_neg_integer, map, tuple) :: place
  def place(id, debug, files) when is_integer(id) and is_map(debug) and is_tuple(files) do
    {line, column} = elem(debug.places, id)
    owner = elem(debug.owners, id)
    {file, module} = elem(files, elem(debug.units, owner))
    %{file: file, module: module, line: line, column: column, in: elem(debug.labels, owner)}
  end

  # The calls are read off the continuation: a frame that returns to a caller
  # names the call it belongs to. A call in tail position has taken the place of
  # its caller and left no frame, as in Elixir. The one that does leave a frame
  # is a call from the script into the library.
  #
  # The calls inside the library are not entries. The call of the script that
  # went into the library says which function of the library it went through:
  # the one that made the outermost of those calls.
  defp stack([], _debug, _files, _first, _inside, count, calls),
    do: {fold(Enum.reverse(calls)), max(count - @max_calls, 0)}

  defp stack([{:ret, _env, call} | k], debug, files, first, _inside, count, calls)
       when call >= first,
       do: stack(k, debug, files, first, library(call, debug), count, calls)

  defp stack([{:ret, _env, call} | k], debug, files, first, inside, count, calls)
       when count < @max_calls do
    at = place(call, debug, files)
    entry = Map.merge(Map.delete(at, :column), %{times: 1, through: inside})
    stack(k, debug, files, first, nil, count + 1, [entry | calls])
  end

  defp stack([{:ret, _env, _call} | k], debug, files, first, _inside, count, calls),
    do: stack(k, debug, files, first, nil, count + 1, calls)

  defp stack([_frame | k], debug, files, first, inside, count, calls),
    do: stack(k, debug, files, first, inside, count, calls)

  @doc false
  # The function of the library that a call is written in, as a script calls
  # it: without the number of its arguments, which can be that of a helper.
  @spec library(non_neg_integer, map) :: String.t()
  def library(call, debug) when is_integer(call) and is_map(debug) do
    function = elem(debug.spaces, elem(debug.owners, call))
    debug.labels |> elem(function) |> String.split("/") |> hd()
  end

  # The same call many times over, as in a function that calls itself, is one entry.
  defp fold([]), do: []

  defp fold([call | rest]) do
    {same, rest} = Enum.split_while(rest, &(&1 == call))
    [%{call | times: 1 + length(same)} | fold(rest)]
  end

  defp variables(id, env, debug, shared) do
    id
    |> in_sight(env, debug)
    |> Enum.take(@max_variables)
    |> Enum.map(fn {name, slot} ->
      {String.slice(name, 0, 40), plain(Render.text(Map.fetch!(env, slot), 70, shared))}
    end)
  end

  @doc false
  # The variables that can be read at a node, each with its slot, in the order of
  # their slots. A name is there once.
  @spec in_sight(non_neg_integer, map, map) :: [{name :: String.t(), slot :: non_neg_integer}]
  def in_sight(id, env, debug) when is_integer(id) and is_map(env) and is_map(debug) do
    space = elem(debug.spaces, elem(debug.owners, id))

    debug.slots
    |> Map.get(space, [])
    |> Enum.filter(fn {slot, _name, from, to} ->
      id >= from and id <= to and is_map_key(env, slot)
    end)
    # Of two variables with one name, the one that was bound later hides the
    # other: it can be seen from a later node on. Where one statement has bound
    # the name twice, as a = a = 1 does, both can be seen from the same node
    # on, and the one that was bound later stands in front of the other in
    # what the compiler wrote. Sorted, the one that hides stands in front of
    # the others. A map of the names would find it as well, and names can be
    # made that a map cannot tell apart by their hash, so that it compares
    # each of them with all the others.
    |> Enum.with_index()
    |> Enum.map(fn {{slot, name, from, _to}, index} -> {name, -from, index, slot} end)
    |> Enum.sort()
    |> Enum.dedup_by(fn {name, _from, _index, _slot} -> name end)
    |> Enum.sort_by(fn {_name, _from, _index, slot} -> slot end)
    |> Enum.map(fn {name, _from, _index, slot} -> {name, slot} end)
  end

  # ------------------------------------------------------------ words

  @doc false
  # What went wrong, as a sentence about the script. The values are those the
  # interpreter gave with the reason, and they become text of limited length.
  #
  # The sentence is one line, whatever a script puts into it: a text that it
  # raises and a regular expression that it wrote are shown with a space for
  # every character that plain/1 takes out. A script could otherwise write
  # lines of its own into the log of the host, or steer its terminal.
  @spec words(atom, [term], Limits.t(), Exposed.shared()) :: String.t()
  def words(reason, values, %Limits{} = limits, shared \\ %{}) when is_map(shared),
    do: reason |> sentence(values, limits, shared) |> plain()

  defp sentence(:not_numbers, [a, b], _limits, shared),
    do: "arithmetic needs numbers, but this is #{show(a, shared)} and #{show(b, shared)}"

  defp sentence(:not_a_number, [operator, a], _limits, shared) when is_atom(operator),
    do: "#{operator} needs a number, but this is #{show(a, shared)}"

  defp sentence(:not_whole_numbers, [a, b], _limits, shared),
    do: "div and rem need whole numbers, but this is #{show(a, shared)} and #{show(b, shared)}"

  defp sentence(:division_by_zero, [a], _limits, shared),
    do: "#{show(a, shared)} cannot be divided by zero"

  defp sentence(:number_too_large, [], limits, _shared),
    do: "the result is a whole number of more than #{limits.integer_bits} bits"

  defp sentence(:float_overflow, [], _limits, _shared), do: "the result is too large for a float"

  defp sentence(:not_text, [a, b], _limits, shared),
    do: "<> joins two pieces of text, but this is #{show(a, shared)} and #{show(b, shared)}"

  defp sentence(:not_for_text, [a], _limits, shared),
    do: "#{show(a, shared)} cannot be put into a text with \#{}"

  defp sentence(:not_ordered, [a, b], _limits, shared) do
    "only two numbers or two pieces of text can be ordered, " <>
      "but this is #{show(a, shared)} and #{show(b, shared)}"
  end

  defp sentence(:not_boolean, [:not, a], _limits, shared),
    do: "not needs true or false, but this is #{show(a, shared)}"

  defp sentence(:not_boolean, [word, a], _limits, shared) when word in [:and, :or],
    do: "#{word} needs true or false on its left, but this is #{show(a, shared)}"

  defp sentence(:no_match, [a], _limits, shared),
    do: "the pattern on the left does not match #{show(a, shared)}"

  defp sentence(:no_clause, [a], _limits, shared),
    do: "no clause of this case matches #{show(a, shared)}"

  # The first value is the name of the function, or nil for a function value.
  # The more arguments there are, the less of each is shown.
  defp sentence(:no_function_clause, [name | arguments], _limits, shared)
       when is_list(arguments) do
    function = if is_binary(name), do: name, else: "the function"
    width = arguments |> length() |> max(1) |> then(&div(180, &1)) |> max(20) |> min(60)
    shown = arguments |> Enum.take(@max_arguments) |> Enum.map(&Render.text(&1, width, shared))

    case shown do
      [] ->
        "no clause of #{function} matches a call without arguments"

      [one] ->
        "no clause of #{function} matches the argument #{one}"

      shown ->
        more = if length(arguments) > @max_arguments, do: ", ...", else: ""
        {last, first} = List.pop_at(shown, -1)

        list =
          if more == "",
            do: Enum.join(first, ", ") <> " and " <> last,
            else: Enum.join(shown, ", ")

        "no clause of #{function} matches the arguments #{list}#{more}"
    end
  end

  defp sentence(:no_cond_clause, [], _limits, _shared),
    do: "none of the conditions of this cond is true"

  defp sentence(:no_with_clause, [a], _limits, shared),
    do: "no clause of the else of this with matches #{show(a, shared)}"

  # raise "text": the text is the message, of limited length. words/4 makes
  # one line of it.
  defp sentence(:raised, [text], _limits, _shared) when is_binary(text) do
    cut? = byte_size(text) > @raised_bytes
    start = binary_part(text, 0, min(byte_size(text), @raised_bytes))
    shown = start |> whole_characters(cut?) |> String.replace_invalid()

    cond do
      text == "" -> "the script raised an error without a text"
      cut? -> shown <> "..."
      true -> shown
    end
  end

  defp sentence(:not_whole_bytes, [bits], _limits, _shared) when is_integer(bits),
    do: "this would be #{bits} bits, and a text is made of whole bytes"

  defp sentence(:range_without_step, [first, last], _limits, shared)
       when is_integer(first) and is_integer(last) do
    "#{show(first, shared)}..#{show(last, shared)} would count down, and a range that counts down " <>
      "is written with its step, as in #{show(first, shared)}..#{show(last, shared)}//-1"
  end

  # A function or an operator of the language that was given a value it cannot
  # work on.
  defp sentence(:bad_argument, [name, needs, value], _limits, shared)
       when (is_atom(name) or is_binary(name)) and is_binary(needs),
       do: "#{name} needs #{needs}, but this is #{show(value, shared)}"

  # A function of the library that is one step, and was given more than one
  # step may do.
  defp sentence(:too_much_work, [name, cost, most], _limits, _shared)
       when is_binary(name) and is_integer(cost) and is_integer(most) do
    "#{name} is given more than it can work on in one call: " <>
      "that would be the work of #{cost} steps, and one call can do the work of #{most}"
  end

  defp sentence(:not_a_function, [a], _limits, shared),
    do: "#{show(a, shared)} is not a function, so it cannot be called"

  defp sentence(:wrong_arity, [a, 1], _limits, shared),
    do: "#{show(a, shared)} cannot be called with 1 argument"

  defp sentence(:wrong_arity, [a, count], _limits, shared) when is_integer(count),
    do: "#{show(a, shared)} cannot be called with #{count} arguments"

  defp sentence(:call_depth, [depth], _limits, _shared) when is_integer(depth),
    do: "calls are nested more than #{depth} deep (a function that keeps calling itself?)"

  defp sentence(:value_too_large, [size, limit], _limits, _shared)
       when is_integer(size) and is_integer(limit),
       do: "this text would have #{size} bytes, and a value can have #{limit} at most"

  # What a function of the library gives in one call, counted together.
  defp sentence(:value_too_large, [size, limit, name], _limits, _shared)
       when is_integer(size) and is_integer(limit) and is_binary(name) do
    "what #{name} gives would hold #{size} bytes of text, and what one call gives can hold " <>
      "#{limit} at most"
  end

  defp sentence(:comparison_too_large, [parts], _limits, _shared) when is_integer(parts),
    do: "this comparison goes through more than #{parts} parts"

  defp sentence(:comparison_too_large, [parts, :choice], _limits, _shared) when is_integer(parts),
    do: "the patterns and the guards that are tried here go through more than #{parts} parts"

  defp sentence(:comparison_too_large, [parts, :keys], _limits, _shared) when is_integer(parts),
    do: "the keys that are written here are too long to be looked up in one step"

  defp sentence(:improper_list, [tail], _limits, shared),
    do: "the tail of a list must be a list, but this is #{show(tail, shared)}"

  defp sentence(:not_lists, [a, b], _limits, shared),
    do: "++ and -- work on two lists, but this is #{show(a, shared)} and #{show(b, shared)}"

  defp sentence(:list_too_large, [most], _limits, _shared) when is_integer(most),
    do: "the list on the left of ++ has more than #{most} elements"

  # A function of the library makes or copies no more than that in one step.
  defp sentence(:list_too_large, [most, name], _limits, _shared)
       when is_integer(most) and is_binary(name),
       do: "#{name} makes or copies #{most} elements at most in one call, and this would be more"

  # Whole numbers that do not fit in a word of the machine count by their bytes.
  defp sentence(:list_too_large, [most, name, bytes], _limits, _shared)
       when is_integer(most) and is_binary(name) and is_integer(bytes) do
    "#{name} makes #{most} whole numbers of #{bytes} bytes at most in one call, " <>
      "and this would be more"
  end

  defp sentence(:not_a_key, [key], _limits, shared),
    do:
      "a key of a map is a number, an atom or a text of #{Ampule.Walk.key_bytes()} bytes " <>
        "at the most, but this is #{show(key, shared)}"

  defp sentence(:not_a_map, [value], _limits, shared),
    do: "%{map | key => value} changes a map, but this is #{show(value, shared)}"

  defp sentence(:no_key, [key, map], _limits, shared),
    do: "the map #{Render.text(map, 40, shared)} has no key #{show(key, shared)}"

  defp sentence(:no_field, [%Range{}, key], _limits, shared),
    do: "a range has first, last and step, and no #{show(key, shared)}"

  # A struct of the host has the fields that its dialect lets a script read.
  defp sentence(:no_field, [value, key], _limits, shared) when is_exposed(value) do
    case Exposed.entry(shared, value) do
      %{readable: [], name: name} -> "a script cannot look into a #{name}"
      %{name: name} -> "#{name} has no field #{show(key, shared)}"
      nil -> "#{show(value, shared)} has no field #{show(key, shared)}"
    end
  end

  defp sentence(:no_field, [value, key], _limits, shared),
    do: "#{show(value, shared)} is not a map, so it has no key #{show(key, shared)}"

  defp sentence(:invalid_struct, [name, message], _limits, _shared)
       when is_binary(name) and is_binary(message),
       do: "this is not a valid #{name}: #{message}"

  defp sentence(:cannot_build, [name], _limits, _shared) when is_binary(name),
    do: "a script cannot build or change a #{name} in this dialect"

  defp sentence(:not_a_struct, [module, value], _limits, shared) when is_atom(module) do
    name = inspect(module)
    "%#{name}{struct | field: value} changes a #{name}, but this is #{show(value, shared)}"
  end

  defp sentence(:struct_too_large, [name, parts], _limits, _shared)
       when is_binary(name) and is_integer(parts),
       do:
         "this #{name} would have more than #{parts} parts, and a struct can have that many at most"

  defp sentence(:struct_cannot_hold, [name], _limits, _shared) when is_binary(name),
    do: "a #{name} cannot hold a function or a regular expression"

  defp sentence(:check_failed, [name, _host], _limits, _shared) when is_binary(name),
    do: "the check of #{name} failed inside the host application"

  defp sentence(:text_failed, [name, _host], _limits, _shared) when is_binary(name),
    do: "the text form of #{name} failed inside the host application"

  defp sentence(:result_too_large, [parts], _limits, _shared) when is_integer(parts),
    do: "the script ends with a value of more than #{parts} parts"

  defp sentence(:result_cannot_leave, [a], _limits, shared),
    do:
      "the script ends with #{show(a, shared)}, and neither a function nor a regular expression " <>
        "can leave a script"

  defp sentence(:bad_argument, [label, name, type, value], _limits, shared)
       when is_binary(label) and is_atom(name),
       do: "#{label}: #{name} must be #{Type.words(type)}, but this is #{show(value, shared)}"

  defp sentence(:argument_too_large, [label, name], limits, _shared)
       when is_binary(label) and is_atom(name) do
    "#{label}: up to #{name}, the arguments have more than #{limits.value_parts} parts, " <>
      "and a command cannot be handed that much"
  end

  defp sentence(:argument_cannot_leave, [label, name, value], _limits, shared)
       when is_binary(label) and is_atom(name) do
    "#{label}: #{name} is #{show(value, shared)}, and neither a function nor a regular " <>
      "expression can be handed to a command"
  end

  defp sentence(:argument_too_large, [label, name, :effect], limits, _shared)
       when is_binary(label) and is_atom(name) do
    "#{label}: up to #{name}, the arguments have more than #{limits.value_parts} parts, " <>
      "and the host cannot be handed that much"
  end

  defp sentence(:argument_cannot_leave, [label, name, value, :effect], _limits, shared)
       when is_binary(label) and is_atom(name) do
    "#{label}: #{name} is #{show(value, shared)}, and neither a function nor a regular " <>
      "expression can be handed to the host"
  end

  defp sentence(:bad_argument, [label, name, type, value, :effect], limits, shared),
    do: sentence(:bad_argument, [label, name, type, value], limits, shared)

  defp sentence(:state_too_large, [parts], _limits, _shared) when is_integer(parts) do
    "the script holds more than #{parts} parts in its variables and its calls, " <>
      "which is more than a run can wait with"
  end

  defp sentence(:bad_answer, [label, :type, _host], _limits, _shared) when is_binary(label),
    do: "the host answered #{label} with a value that is not what the dialect declares"

  defp sentence(:bad_answer, [label, refusal, _host], _limits, _shared) when is_binary(label),
    do: "the answer of the host to #{label} cannot be handed to a script: #{Door.words(refusal)}"

  defp sentence(:bad_event, [label, :type, _host], _limits, _shared) when is_binary(label),
    do: "the host sent #{label} with a value that is not what the dialect declares"

  defp sentence(:bad_event, [label, refusal, _host], _limits, _shared) when is_binary(label),
    do:
      "the value that the host sent with #{label} cannot be handed to a script: #{Door.words(refusal)}"

  defp sentence(:command_failed, [_label, _host], _limits, _shared),
    do: "the command failed inside the host application"

  defp sentence(:bad_result, [label, :type, _host], _limits, _shared) when is_binary(label),
    do: "the command #{label} gave a result that is not what its dialect declares"

  defp sentence(:bad_result, [label, refusal, _host], _limits, _shared) when is_binary(label),
    do: "the result of #{label} cannot be handed to a script: #{Door.words(refusal)}"

  defp sentence(_reason, _values, _limits, _shared),
    do: "the interpreter failed. That is a mistake in Ampule, not in the script"

  defp show(value, shared), do: Render.text(value, 60, shared)

  # A text that was cut after a number of bytes, without the bytes of a
  # character that the cut went through.
  defp whole_characters(text, false), do: text

  defp whole_characters(text, true) do
    Enum.find_value(0..3, text, fn drop ->
      part = binary_part(text, 0, max(byte_size(text) - drop, 0))
      if String.valid?(part), do: part
    end)
  end

  @doc false
  # What may help, to be said after the sentence. For a key that a map does not
  # have, that is the key it does have that is most like it: the same name in
  # the other kind, as in "name" for :name, or a name that differs by a letter.
  # Only the keys of a small map are looked at.
  @spec hint(atom, [term], Exposed.shared()) :: String.t() | nil
  def hint(reason, values, shared \\ %{})

  def hint(:no_key, [key, map], shared)
      when is_map(map) and map_size(map) <= @max_keys_for_a_hint do
    name = name_of(key)
    named = for other <- Map.keys(map), text = name_of(other), text != nil, do: {text, other}

    with true <- is_binary(name),
         {_name, other} <- List.keyfind(named, name, 0) || closest(name, named) do
      "did you mean #{plain(show(other, shared))}?"
    else
      _nothing -> nil
    end
  end

  # For a field that a struct does not have: the field that is most like it, or
  # the fields that it has.
  def hint(:no_field, [value, key], shared) when is_exposed(value) do
    name = name_of(key)

    case Exposed.entry(shared, value) do
      %{readable: [_ | _] = readable} ->
        best = is_binary(name) && Suggest.closest(name, Enum.map(readable, &Atom.to_string/1))

        if best,
          do: "did you mean :#{best}?",
          else: "its fields are " <> Enum.map_join(readable, ", ", &inspect/1)

      _other ->
        nil
    end
  end

  def hint(_reason, _values, _shared), do: nil

  @doc false
  # The part for the host developer, for the reasons that have one. It is logged
  # as the rest of a report is, and can have a text of the script in it.
  @spec host(atom, [term]) :: host | nil
  def host(reason, [_name, %{message: _, stack: _} = host])
      when reason in [:command_failed, :check_failed, :text_failed],
      do: plain_host(host)

  def host(reason, [_label, _why, %{message: _, stack: _} = host])
      when reason in [:bad_result, :bad_answer, :bad_event],
      do: plain_host(host)

  def host(_reason, _values), do: nil

  defp plain_host(%{message: message, stack: stack}),
    do: %{message: plain(message), stack: Enum.map(stack, &plain/1)}

  @doc false
  # Which of the values that came with a reason are values of the script, in the
  # order in which the message names them: what the operation that failed was
  # given. The others are words and numbers for the message.
  #
  # A reason that is not here has no such value: what was too large is not there,
  # and what the host gave is not the script's.
  @spec failed_on(atom, [term]) :: [term]
  def failed_on(reason, [a, b])
      when reason in [
             :not_numbers,
             :not_whole_numbers,
             :not_text,
             :not_ordered,
             :not_lists,
             :range_without_step,
             :no_field
           ],
      do: [a, b]

  def failed_on(reason, [a])
      when reason in [
             :division_by_zero,
             :not_for_text,
             :no_match,
             :no_clause,
             :no_with_clause,
             :raised,
             :not_a_function,
             :improper_list,
             :not_a_key,
             :not_a_map,
             :result_cannot_leave
           ],
      do: [a]

  def failed_on(reason, [_word, a]) when reason in [:not_a_number, :not_boolean, :not_a_struct],
    do: [a]

  def failed_on(:wrong_arity, [function, _count]), do: [function]
  def failed_on(:no_key, [key, map]), do: [map, key]
  def failed_on(:no_function_clause, [_name | arguments]), do: arguments
  def failed_on(:bad_argument, [_name, _needs, value]), do: [value]
  def failed_on(:bad_argument, [_label, _name, _type, value]), do: [value]
  def failed_on(:bad_argument, [_label, _name, _type, value, :effect]), do: [value]
  def failed_on(:argument_cannot_leave, [_label, _name, value]), do: [value]
  def failed_on(:argument_cannot_leave, [_label, _name, value, :effect]), do: [value]
  def failed_on(_reason, _values), do: []

  defp closest(name, named) do
    case Suggest.closest(name, Enum.map(named, &elem(&1, 0))) do
      nil -> nil
      best -> List.keyfind(named, best, 0)
    end
  end

  defp name_of(key) when is_binary(key), do: key
  defp name_of(key) when is_atom(key), do: Atom.to_string(key)
  defp name_of(%Symbol{name: name}) when is_binary(name), do: name
  defp name_of(_number), do: nil
end
