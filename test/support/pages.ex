defmodule Ampule.Test.Pages do
  @moduledoc ~S"""
  Runs the examples of a page of the documentation.

  A page is a guide, the README or a notebook of the demo: Markdown with blocks of
  code. The blocks are taken out and run in their order, so that an example which no
  longer works fails a test, and so does a page that shows another result than the
  code gives.

  | Block | What is done with it |
  |---|---|
  | `elixir` | Code of a host. It is evaluated, with the variables of the blocks before it. |
  | `elixir`, after the line `<!-- script -->` | A script. It is run with `Ampule.eval/2`. |
  | `text`, after the line `<!-- result -->` | Must show the value that the block before it gave, as `inspect/2` writes it. The result of a script is shown as its author would write it, with `:name` for an atom that the script made up. |
  | `text`, after the line `<!-- output -->` | Must show the text that the block before it gave: a text as it is, or the message of a script that failed. |
  | a block after the line `<!-- not run -->` | Left alone. |
  | the block of a notebook with `Mix.install` | Left alone. |
  | any other block | Left alone. |

  The line before a script can say more, as the inside of a keyword list:
  `<!-- script: dialect: MyApp.Shop, context: %{price: 100} -->`.

  - `dialect:` a dialect that a block of the page has defined. Without it the script
    is written in the bare language.
  - `enable:` and `context:`, as `Ampule.eval/2` takes them.
  - `compile: true` the script is compiled and not run. That is for a script which
    asks its host for something, or which is made of blocks.
  - `error: true` the script must fail, when it is compiled or when it runs.
  - `lines: true` the lines of the script say what they give, as in
    `div(7, 2)  # => 3`. The script is run up to each such line, and the line must
    give what it says.
  - `as: :source` the blocks of a host after this one have the text of the script in a
    variable of that name, so that a page shows the text once.

  The marks are comments of HTML, so a reader of the page does not see them.

  A page defines modules, and two pages can define a module of the same name. So the
  test of the pages checks each page in an Erlang VM of its own, which runs
  `test/support/check_page.exs`. The text of a page is part of the repository: what
  is evaluated here is never the text of a script author.

  To write the results into a page, in place of what its blocks show now:

      MIX_ENV=test mix run -e 'Ampule.Test.Pages.fill("guides/getting-started.md")'

  """

  alias Ampule.Diagnostic
  alias Ampule.Report

  @typedoc "A block of code of a page."
  @type block :: %{
          kind: :host | :script | :result | :output | :skipped,
          code: String.t(),
          line: pos_integer,
          lines: non_neg_integer,
          options: keyword
        }

  # How a value is written on a page. The keys of a map are in order, so that a
  # page shows the same in every VM.
  @shown [charlists: :as_lists, custom_options: [sort_maps: true]]

  @typep gave :: :nothing | {:value, term} | {:script, term} | {:text, String.t()}

  @typep state :: %{
           file: String.t(),
           binding: keyword,
           gave: gave,
           failures: [String.t()],
           fills: [{block, String.t()}]
         }

  # How much of a failure is told. What failed is code of the page, and what it
  # holds is not known here.
  @told 1_500

  @doc ~S"""
  The blocks of code of a page, in their order.

  ## Examples

      iex> page = "A sum:\n\n<!-- script -->\n```elixir\n1 + 2\n```\n\n<!-- result -->\n```text\n3\n```\n"
      iex> for block <- Ampule.Test.Pages.blocks(page), do: {block.kind, block.code, block.line}
      [{:script, "1 + 2", 5}, {:result, "3", 10}]

  """
  @spec blocks(String.t()) :: [block]
  def blocks(markdown) when is_binary(markdown) do
    markdown |> String.split("\n") |> Enum.with_index(1) |> parse(nil, [])
  end

  defp parse([], _mark, blocks), do: Enum.reverse(blocks)

  defp parse([{"```" <> language, number} | rest], mark, blocks) do
    {code, rest} = Enum.split_while(rest, fn {line, _number} -> line != "```" end)
    code = Enum.map(code, &elem(&1, 0))
    {kind, options} = kind(String.trim(language), mark, code)

    block = %{
      kind: kind,
      code: Enum.join(code, "\n"),
      line: number + 1,
      lines: length(code),
      options: options
    }

    parse(Enum.drop(rest, 1), nil, [block | blocks])
  end

  defp parse([{line, _number} | rest], mark, blocks),
    do: parse(rest, mark(String.trim(line), mark), blocks)

  # A mark holds for the block that comes next, with empty lines between them
  # at the most.
  defp mark("", mark), do: mark
  defp mark("<!--" <> _rest = line, _mark), do: line
  defp mark(_text, _mark), do: nil

  defp kind(_language, "<!-- not run -->", _code), do: {:skipped, []}
  defp kind("elixir", "<!-- script -->", _code), do: {:script, []}
  defp kind("elixir", "<!-- script: " <> rest, _code), do: {:script, options(rest)}
  defp kind("text", "<!-- result -->", _code), do: {:result, []}
  defp kind("text", "<!-- output -->", _code), do: {:output, []}

  defp kind("elixir", _mark, code) do
    if Enum.any?(code, &String.contains?(&1, "Mix.install(")),
      do: {:skipped, []},
      else: {:host, []}
  end

  defp kind(_language, _mark, _code), do: {:skipped, []}

  defp options(rest) do
    {options, _binding} =
      rest |> String.trim_trailing("-->") |> then(&("[" <> &1 <> "]")) |> Code.eval_string()

    options
  end

  @doc """
  Runs the blocks of the page at the path, and gives what is wrong with them: a text
  for each block that fails or that shows something else than was given.
  """
  @spec check(Path.t()) :: [String.t()]
  def check(path) do
    {failures, _filled} = check_text(File.read!(path), path)
    failures
  end

  @doc """
  Runs the blocks of the page at the path and writes into the file what its blocks
  of results and of output are to show. Gives what is wrong apart from that.
  """
  @spec fill(Path.t()) :: [String.t()]
  def fill(path) do
    Code.put_compiler_option(:ignore_module_conflict, true)
    {_failures, filled} = check_text(File.read!(path), path)
    File.write!(path, filled)
    check(path)
  end

  @doc ~S"""
  Runs the blocks of a page that is given as a text. Gives what is wrong with them,
  and the page with the results that its blocks are to show.

  ## Examples

      iex> page = "<!-- script -->\n```elixir\n1 + 2\n```\n<!-- result -->\n```text\n4\n```\n"
      iex> {[failure], filled} = Ampule.Test.Pages.check_text(page, "sum.md")
      iex> failure =~ "sum.md:7: the page shows something else than was given"
      true
      iex> filled
      "<!-- script -->\n```elixir\n1 + 2\n```\n<!-- result -->\n```text\n3\n```\n"

  """
  @spec check_text(String.t(), String.t()) :: {[String.t()], String.t()}
  def check_text(markdown, file) when is_binary(markdown) and is_binary(file) do
    start = %{file: file, binding: [], gave: :nothing, failures: [], fills: []}
    state = markdown |> blocks() |> Enum.reduce(start, &step/2)
    {Enum.reverse(state.failures), filled(markdown, state.fills)}
  end

  @spec step(block, state) :: state
  defp step(%{kind: :host} = block, state) do
    {{value, binding}, diagnostics} =
      Code.with_diagnostics(fn ->
        Code.eval_string(block.code, state.binding, file: state.file, line: block.line)
      end)

    # An example that the compiler warns about is no example to follow.
    Enum.reduce(diagnostics, %{state | binding: binding, gave: {:value, value}}, fn told, state ->
      failed(state, block, "the compiler says about this block: " <> told.message)
    end)
  catch
    kind, reason ->
      text = Exception.format(kind, reason, __STACKTRACE__)
      failed(%{state | gave: :nothing}, block, "this block fails:\n" <> text)
  end

  defp step(%{kind: :script, options: options} = block, state) do
    state = bound(state, options[:as], block.code)

    cond do
      options[:lines] -> lined(block, state)
      options[:compile] -> judged(compiled(block), options[:error] == true, block, state)
      true -> judged(ran(block), options[:error] == true, block, state)
    end
  end

  defp step(%{kind: kind} = block, state) when kind in [:result, :output] do
    case shown(kind, state.gave) do
      {:ok, text} -> compared(block, {String.trim_trailing(block.code), text}, text, state)
      :error -> failed(state, block, "the block before this one gave nothing that it can show")
    end
  end

  defp step(%{kind: :skipped}, state), do: state

  # The text of a script under the name that its mark gives it.
  defp bound(state, nil, _code), do: state

  defp bound(state, name, code) when is_atom(name),
    do: %{state | binding: Keyword.put(state.binding, name, code)}

  # A script whose lines say what they give. Each such line is the end of a
  # statement, and the script up to it is run for it.
  defp lined(block, state) do
    lines = String.split(block.code, "\n")

    lines
    |> Enum.with_index(1)
    |> Enum.reduce(%{state | gave: :nothing}, fn {line, count}, state ->
      case Regex.run(~r/^(.*# => )(.*)$/, line) do
        [_line, start, says] -> said(block, Enum.take(lines, count), {start, says}, state)
        nil -> state
      end
    end)
  end

  defp said(block, lines, {start, says}, state) do
    line = %{block | line: block.line + length(lines) - 1, lines: 1}

    case ran(%{block | code: Enum.join(lines, "\n")}) do
      {:ok, value} ->
        gives = inspect(written(value), @shown)
        compared(line, {says, gives}, start <> gives, state)

      {:failed, text} ->
        failed(state, line, "the script fails at this line:\n" <> text)
    end
  end

  defp compiled(block) do
    case Ampule.compile(block.code, Keyword.get(block.options, :dialect, %Ampule.Dialect{})) do
      {:ok, _program} -> :compiled
      {:error, [first | _more]} -> {:failed, Diagnostic.format(first)}
    end
  end

  defp ran(block) do
    case Ampule.eval(block.code, Keyword.take(block.options, [:dialect, :enable, :context])) do
      {:ok, value} -> {:ok, value}
      {:error, [first | _more]} -> {:failed, Diagnostic.format(first)}
      {:error, %Ampule.Error{report: report}} -> {:failed, Report.format(report)}
    end
  end

  defp judged({:failed, text}, true, _block, state), do: %{state | gave: {:text, text}}

  defp judged({:failed, text}, false, block, state),
    do: failed(%{state | gave: :nothing}, block, "this script fails:\n" <> text)

  defp judged(_worked, true, block, state),
    do: failed(%{state | gave: :nothing}, block, "this script was to fail, and it works")

  defp judged(:compiled, false, _block, state), do: %{state | gave: :nothing}
  defp judged({:ok, value}, false, _block, state), do: %{state | gave: {:script, value}}

  defp shown(:result, {:value, value}),
    do: {:ok, inspect(value, [pretty: true, width: 98] ++ @shown)}

  defp shown(:result, {:script, value}), do: shown(:result, {:value, written(value)})
  defp shown(:output, {:value, text}) when is_binary(text), do: {:ok, String.trim_trailing(text)}
  defp shown(:output, {:text, text}), do: {:ok, String.trim_trailing(text)}
  defp shown(_kind, _gave), do: :error

  # The result of a script as its author would write it: an atom that the script
  # made up is an atom here. A page is a text of the repository and is checked in
  # a VM of its own, so the names on it are few, and they are gone with that VM.
  defp written(%Ampule.Symbol{name: name}) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    String.to_atom(name)
  end

  defp written(list) when is_list(list), do: Enum.map(list, &written/1)

  defp written(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> written() |> List.to_tuple()

  defp written(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {key, value} -> {written(key), written(value)} end)

  defp written(other), do: other

  # What the page says at the lines of the block against what was given, and
  # the text that those lines are to have.
  defp compared(_block, {same, same}, _fill, state), do: state

  defp compared(block, {_says, gives}, fill, state) do
    state = %{state | fills: [{block, fill} | state.fills]}
    failed(state, block, "the page shows something else than was given, which is:\n" <> gives)
  end

  defp failed(state, block, text) do
    failure = String.slice("#{state.file}:#{block.line}: #{text}", 0, @told)
    %{state | failures: [failure | state.failures]}
  end

  # The page with each block that showed something else filled in. The fills
  # come last block first, so the lines before a fill keep their numbers.
  defp filled(markdown, fills) do
    lines = String.split(markdown, "\n")

    fills
    |> Enum.reduce(lines, fn {block, text}, lines ->
      {before, rest} = Enum.split(lines, block.line - 1)
      before ++ String.split(text, "\n") ++ Enum.drop(rest, block.lines)
    end)
    |> Enum.join("\n")
  end

  @doc """
  Checks the page whose path is the one argument, tells what is wrong with it, and
  ends the VM: with status 0 for a page that is right, and with 1 otherwise. It is
  what `test/support/check_page.exs` runs.
  """
  @spec main([String.t()]) :: no_return
  def main([path]) do
    {:ok, _started} = Application.ensure_all_started(:ampule)
    # A page can use a name that a module of the tests has.
    Code.put_compiler_option(:ignore_module_conflict, true)
    failures = check(path)
    failures |> Enum.take(20) |> Enum.each(&IO.puts/1)
    System.halt(if failures == [], do: 0, else: 1)
  end
end
