defmodule Ampule.Regex do
  @moduledoc ~S"""
  A regular expression of the host on a text from a script, for the commands of a dialect.

  A script has regular expressions of its own, which Ampule looks for with a matcher
  that cannot be made slow (`Ampule.Library.Regex`). A command is code of the host, and
  uses `Regex` as any Elixir code does. That is safe for a pattern and a text that the
  host wrote. It is not safe when the text comes from a script: the engine of the BEAM
  tries one way after the other, and for some patterns a text can be written that makes
  it try for seconds, or use hundreds of megabytes that no limit of a process counts.

  The functions here call that engine with a guard around it:

  - the text has a size limit, `:max_bytes`
  - the engine gives up after a number of tries, `:match_limit`, and at a depth,
    `:depth_limit`, and says so: it never answers "no match" for a search that it gave up
  - the search runs in a process of its own, which is stopped after `:timeout`
    milliseconds, and which has a limit on its memory, `:memory`
  - what was matched comes back as pieces of the text itself, so nothing is copied
  - a pattern with `\C` in it is refused, since that takes half a character

  Each of them gives `{:ok, result}` with what the function of the same name in `Regex`
  gives, or `{:error, reason}`. A command decides what an error means for the script:

      defcommand area(number :: text) :: text | nil do
        case Ampule.Regex.run(~r/^\+31(\d{2})/, number) do
          {:ok, [_whole, area]} -> area
          _no_match_or_refused -> nil
        end
      end

  ## Options

  | Option | Default | |
  |---|---|---|
  | `:max_bytes` | 65,536 | the size of the text |
  | `:match_limit` | 100,000 | the tries of the engine from one place in the text |
  | `:depth_limit` | 10,000 | how deep the engine goes, which is what its memory grows with |
  | `:timeout` | 100 | milliseconds for the whole search |
  | `:memory` | 8,388,608 | bytes for the search and for the places that it finds |

  The limit on the tries counts from every place in the text anew, so on its own it does
  not bound the time of a search. The timeout does.
  """

  @typedoc "Why a search has no result."
  @type reason ::
          :text_too_long
          | :invalid_text
          | :match_limit
          | :depth_limit
          | :timeout
          | :too_large

  @typedoc "The limits of one search: see the table of the module."
  @type option ::
          {:max_bytes, pos_integer}
          | {:match_limit, pos_integer}
          | {:depth_limit, pos_integer}
          | {:timeout, pos_integer}
          | {:memory, pos_integer}

  @defaults [
    max_bytes: 65_536,
    match_limit: 100_000,
    depth_limit: 10_000,
    timeout: 100,
    memory: 8 * 1024 * 1024
  ]

  @doc ~S"""
  Whether a regular expression matches somewhere in a text.

  ## Examples

      iex> Ampule.Regex.match(~r/^\+31/, "+31201234567")
      {:ok, true}

      iex> Ampule.Regex.match(~r/^\d+$/, "12a")
      {:ok, false}

  A search that the engine gives up is an error, and not "no match":

      iex> Ampule.Regex.match(~r/^(a+)+$/, String.duplicate("a", 30) <> "b")
      {:error, :match_limit}

  """
  @spec match(Regex.t(), binary, [option]) :: {:ok, boolean} | {:error, reason}
  def match(%Regex{} = regex, text, options \\ []) when is_binary(text) and is_list(options) do
    with {:ok, found} <- search(regex, text, [{:capture, :first, :index}], options),
         do: {:ok, found != nil}
  end

  @doc ~S"""
  The first match of a regular expression in a text, as `Regex.run/2` gives it: a list
  with what the whole of it matched and what each group matched, or `nil`.

  ## Examples

      iex> Ampule.Regex.run(~r/^\+(\d{2})(\d+)$/, "+31201234567")
      {:ok, ["+31201234567", "31", "201234567"]}

      iex> Ampule.Regex.run(~r/x/, "abc")
      {:ok, nil}

      iex> Ampule.Regex.run(~r/a/, String.duplicate("a", 100_000))
      {:error, :text_too_long}

      iex> Ampule.Regex.run(~r/a/, String.duplicate("a", 100_000), max_bytes: 200_000)
      {:ok, ["a"]}

  A text that makes the pattern slow is stopped:

      iex> slow = String.duplicate("a", 60_000) <> "b"
      iex> Ampule.Regex.run(~r/(a?){10}a{10}b/, slow, timeout: 20)
      {:error, :timeout}

  """
  @spec run(Regex.t(), binary, [option]) :: {:ok, [binary] | nil} | {:error, reason}
  def run(%Regex{} = regex, text, options \\ []) when is_binary(text) and is_list(options) do
    with {:ok, found} <- search(regex, text, [{:capture, :all, :index}], options),
         do: {:ok, found && pieces(text, found)}
  end

  @doc ~S"""
  What the groups with a name matched in the first match, as `Regex.named_captures/2`
  gives it: a map from the names to the texts, or `nil`.

  ## Examples

      iex> Ampule.Regex.named_captures(~r/^(?<user>[^@]+)@(?<host>.+)$/, "ann@example.com")
      {:ok, %{"host" => "example.com", "user" => "ann"}}

      iex> Ampule.Regex.named_captures(~r/(?<digit>\d)/, "abc")
      {:ok, nil}

  """
  @spec named_captures(Regex.t(), binary, [option]) ::
          {:ok, %{String.t() => binary} | nil} | {:error, reason}
  def named_captures(%Regex{} = regex, text, options \\ [])
      when is_binary(text) and is_list(options) do
    names = Regex.names(regex)

    with {:ok, found} <- search(regex, text, [{:capture, names, :index}], options),
         do: {:ok, found && Map.new(Enum.zip(names, pieces(text, found)))}
  end

  @doc ~S"""
  All the matches of a regular expression in a text, as `Regex.scan/2` gives them.

  ## Examples

      iex> Ampule.Regex.scan(~r/\d+/, "10 apples, 20 pears")
      {:ok, [["10"], ["20"]]}

      iex> Ampule.Regex.scan(~r/(\w)=(\d)/, "a=1 b=2")
      {:ok, [["a=1", "a", "1"], ["b=2", "b", "2"]]}

  More matches than the memory of the search has room for are an error:

      iex> Ampule.Regex.scan(~r/a*?/, String.duplicate("a", 60_000), memory: 100_000)
      {:error, :too_large}

  """
  @spec scan(Regex.t(), binary, [option]) :: {:ok, [[binary]]} | {:error, reason}
  def scan(%Regex{} = regex, text, options \\ []) when is_binary(text) and is_list(options) do
    with {:ok, found} <- search(regex, text, [:global, {:capture, :all, :index}], options),
         do: {:ok, Enum.map(found || [], &pieces(text, &1))}
  end

  # What was matched, as pieces of the text. A group that took no part has
  # the place -1.
  defp pieces(text, places) do
    for {start, length} <- places do
      if start < 0, do: "", else: binary_part(text, start, length)
    end
  end

  # The places that the engine finds, nil for no match, or why there is no
  # answer.
  defp search(regex, text, capture, options) do
    limits = Keyword.validate!(options, @defaults)
    Enum.each(limits, &limit!/1)
    safe!(Regex.source(regex))

    if byte_size(text) > limits[:max_bytes],
      do: {:error, :text_too_long},
      else: guarded(Regex.re_pattern(regex), text, capture, limits)
  end

  defp limit!({_name, value}) when is_integer(value) and value > 0, do: :ok

  defp limit!({name, value}) do
    raise ArgumentError,
          "the option #{inspect(name)} is a whole number over 0, got: #{inspect(value, limit: 5)}"
  end

  # \C takes one byte, which can be half of a character.
  defp safe!(<<?\\, ?C, _rest::binary>>) do
    raise ArgumentError,
          "a pattern with \\C in it cannot be used here: it takes one byte, " <>
            "which can be half of a character"
  end

  defp safe!(<<?\\, _escaped, rest::binary>>), do: safe!(rest)
  defp safe!(<<_byte, rest::binary>>), do: safe!(rest)
  defp safe!(<<>>), do: :ok

  # The search, in a process of its own: it has a limit on its memory, and
  # another process stops it when its time is up. That one does not depend on
  # the caller, so a search does not go on when its caller is gone.
  defp guarded(pattern, text, capture, limits) do
    run = [
      :report_errors,
      {:match_limit, limits[:match_limit]},
      {:match_limit_recursion, limits[:depth_limit]} | capture
    ]

    words = div(limits[:memory], :erlang.system_info(:wordsize))
    heap = %{size: words, kill: true, error_logger: false}

    caller = self()
    answer = make_ref()

    {worker, monitor} =
      :erlang.spawn_opt(fn -> send(caller, {answer, engine(text, pattern, run)}) end, [
        :monitor,
        {:max_heap_size, heap}
      ])

    timeout = limits[:timeout]

    _watch =
      spawn(fn ->
        watched = Process.monitor(worker)

        receive do
          {:DOWN, ^watched, :process, _pid, _reason} -> :ok
        after
          timeout -> Process.exit(worker, :timeout)
        end
      end)

    receive do
      # What the search found comes before the news of its end.
      {^answer, found} ->
        Process.demonitor(monitor, [:flush])
        found

      {:DOWN, ^monitor, :process, _pid, :timeout} ->
        {:error, :timeout}

      # The limit on its memory stops a process in this way.
      {:DOWN, ^monitor, :process, _pid, :killed} ->
        {:error, :too_large}

      # Nothing else ends a search. Should something, the caller hears of it
      # and does not wait for ever. What the search was given is not shown.
      {:DOWN, ^monitor, :process, _pid, _other} ->
        raise "the search for a regular expression ended in a way that was not expected"
    end
  end

  defp engine(text, pattern, run) do
    answer(:re.run(text, pattern, run))
  rescue
    # A text that is not valid UTF-8, for a pattern that works on characters.
    ArgumentError ->
      {:error, :invalid_text}

    # In a search for all the matches, the engine gives up at a later match
    # with this error and not with a result (seen with Erlang/OTP 29).
    error in CaseClauseError ->
      answer(error.term)
  end

  defp answer({:match, found}), do: {:ok, found}
  # A match of a pattern for which no places were asked.
  defp answer(:match), do: {:ok, []}
  defp answer(:nomatch), do: {:ok, nil}
  defp answer({:error, :match_limit}), do: {:error, :match_limit}
  defp answer({:error, :match_limit_recursion}), do: {:error, :depth_limit}
  defp answer(_other), do: {:error, :invalid_text}
end
