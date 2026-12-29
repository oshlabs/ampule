defmodule Ampule.Run.Details do
  @moduledoc ~S"""
  A look into a run: every call that has not returned, with the values that its
  variables hold.

  `Ampule.where/1` says in a few lines where a run stands, with the variables of one
  call as short texts. Whoever looks for a mistake often needs more: what the callers
  held, and all of a value. `Ampule.details/2` gives that, for a run that waits or is
  paused, and for one that failed after it was started with `keep_failed: true`. All of
  them can have been stored and loaded in between.

  > #### Details hold the values of the script {: .warning}
  >
  > A report is made to be logged and to be shown to the author of a script. Details
  > have the values themselves, with whatever personal data is in them. So `inspect/2`
  > shows none of them, and showing them is a decision that the host makes, with
  > `format/2` or with code of its own.

  ## Examples

      iex> source = ~S\"""
      ...> def total(order, rate) do
      ...>   tax = div(order.amount * rate, 100)
      ...>   approve("order of #{order.name}", order.amount + tax)
      ...>   order.amount + tax
      ...> end
      ...>
      ...> order = %{name: "Ada", amount: 5000}
      ...> sum = total(order, 21)
      ...> sum + 1
      ...> \"""
      iex> defmodule Orders do
      ...>   use Ampule.Dialect
      ...>   vocabulary [:amount, :name]
      ...>   defeffect approve(what :: text, amount :: 0..1_000_000) :: :ok
      ...> end
      iex> {:ok, program} = Ampule.compile(source, Orders, file: "order.amp")
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:ok, details} = Ampule.details(run)
      iex> for call <- details.calls, do: {call.in, call.line}
      [{"total/2", 3}, {"the main flow", 8}]
      iex> [nearest, _caller] = details.calls
      iex> for variable <- nearest.variables, do: {variable.name, variable.value}
      [{"order", %{amount: 5000, name: "Ada"}}, {"rate", 21}, {"tax", 1050}]
      iex> inspect(details)
      "#Ampule.Run.Details<waiting, 2 calls>"

  `Ampule.Run.Details.format(details, source: source)` gives this text for it:

  ```text
  waiting for the host to answer approve/2
      order.amp:3:3: in total/2
        |
      3 |   approve("order of #{order.name}", order.amount + tax)
        |   ^
          order = %{amount: 5000, name: "Ada"}
          rate = 21
          tax = 1050
      called from the main flow, order.amp:8
          order = %{amount: 5000, name: "Ada"}
  ```

  ## A run that failed

  The message of an error shows the values that an operation could not work on, and
  shows them cut. Often no variable has them. `:failed_on` has them as they were:

      iex> source = ~S\"""
      ...> def shipping(country) do
      ...>   %{country: country, status: :blocked, reason: "no carrier delivers to this country"}
      ...> end
      ...>
      ...> case shipping("XX") do
      ...>   %{status: :open} -> :ok
      ...> end
      ...> \"""
      iex> dialect = %Ampule.Dialect{vocabulary: [:blocked, :country, :ok, :open, :reason, :status]}
      iex> {:ok, program} = Ampule.compile(source, dialect, file: "ship.amp")
      iex> {:error, _error, run} = Ampule.run(program, keep_failed: true)
      iex> {:ok, details} = Ampule.details(run)
      iex> details.failed_on
      [%{country: "XX", reason: "no carrier delivers to this country", status: :blocked}]
      iex> inspect(details)
      "#Ampule.Run.Details<failed, 1 call>"

  ## What is not there

  A run does not have these any more, so its details do not have them: the value that a
  name had before a statement bound it again, a call in tail position, whose place the
  next call has taken, and the way by which the script came to where it is.

  A run that is paused can stand between two steps with a value in its hand: the
  arguments of an effect that it has not asked for yet, or a value that a function is
  about to give back. The run and its snapshot have that value, and the details do not.
  """

  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Run.Details.Mark

  @enforce_keys [:report, :calls]
  defstruct [:report, :calls, more_calls: 0, failed_on: [], context: []]

  @typedoc ~S"""
  A value of the script, in the form in which the result of a script comes to the
  host: a name of the vocabulary is an atom, any other name an `Ampule.Symbol`, and a
  struct of the host is that struct. An `Ampule.Run.Details.Mark` stands where a value
  cannot be given, also inside of another value.
  """
  @type value ::
          number
          | boolean
          | nil
          | atom
          | String.t()
          | [value]
          | tuple
          | map
          | struct
          | Ampule.Symbol.t()
          | Mark.t()

  @typedoc ~S"""
  A variable. It is not `:visible` when it cannot be read at the place of its call:
  because the branch that bound it is over, or because another variable of that name
  hides it.
  """
  @type variable :: %{name: String.t(), value: value, visible: boolean}

  @typedoc ~S"""
  A call that has not returned: the function it is in, and the place in it where the
  script stands, or from where it called the next function. `:through` is the function
  of the library that lies in between, as `Enum.map` does when the script stands in the
  function that it handed over. The variables that can be read at the place come first,
  in the order in which the script binds them.
  """
  @type call :: %{
          in: String.t(),
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          through: String.t() | nil,
          variables: [variable]
        }

  @typedoc ~S"""
  The details of a run.

  - `:report`: the report that `Ampule.where/1` gives for the run.
  - `:calls`: the calls that have not returned, the nearest first and the main flow
    last. Each is there by itself, also when a function calls itself many times. There
    is none for a run that could not start.
  - `:more_calls`: how many calls there are beyond those.
  - `:failed_on`: for a run that failed, the values of the script that the operation
    could not work on, in the order in which the message names them. The arguments of a
    call that no clause takes are there one by one, and at most 255 of them. A value
    that did not fit beside what the run held has a mark in its place. The list is empty
    for a run that has not failed, and for an error that is not about a value, such as
    calls that are nested too deep.
  - `:context`: the values that the script reads with `@name`, in the order of their
    names.
  """
  @type t :: %__MODULE__{
          report: Report.t(),
          calls: [call],
          more_calls: non_neg_integer,
          failed_on: [value],
          context: [{name :: String.t(), value}]
        }

  @doc ~S"""
  The details as text, for a person to read.

  Values are written as a script writes them. A struct is shown with all of its fields,
  and a field that scripts cannot read as `#Hidden`, unless the details were made with
  `hidden: true`. The name of a variable is cut after 40 characters, as in a report. The
  text holds no character that steers a terminal.

  ## Options

  - `:source`, `:loader` and `:host`: as for `Ampule.Report.format/2`.
  - `:width`: the most characters of one value, 1,000 when it is not given.

  ## Examples

      iex> source = ~S\"""
      ...> names = ["Ada", "Grace"]
      ...> if true do
      ...>   first = hd(names)
      ...>   first <> "!"
      ...> end
      ...> ask(names)
      ...> \"""
      iex> defmodule Asking do
      ...>   use Ampule.Dialect
      ...>   defeffect ask(names :: [text]) :: any
      ...> end
      iex> {:ok, program} = Ampule.compile(source, Asking)
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:ok, details} = Ampule.details(run)
      iex> details |> Ampule.Run.Details.format(source: source) |> String.split("\n")
      [
        "waiting for the host to answer ask/1",
        "    script:6:1: in the main flow",
        "      |",
        "    6 | ask(names)",
        "      | ^",
        ~S|        names = ["Ada", "Grace"]|,
        ~S|        first = "Ada" (cannot be read here)|
      ]

  """
  @spec format(t, keyword) :: String.t()
  def format(%__MODULE__{report: report} = details, opts \\ []) when is_list(opts) do
    opts = Keyword.validate!(opts, source: nil, loader: nil, host: false, width: 1_000)
    width = width!(opts[:width])
    parts = Report.parts(report, opts)

    lines =
      parts.head ++
        parts.at ++
        calls(details.calls, width) ++
        Report.more_lines(details.more_calls) ++
        parts.waiting ++
        failed_on(details.failed_on, width) ++
        context(details.context, width) ++
        parts.host

    Enum.map_join(lines, "\n", &Report.plain/1)
  end

  defp width!(width) when is_integer(width) and width > 0, do: width

  defp width!(other) do
    raise ArgumentError,
          "the option :width takes a whole number above 0, got: #{inspect(other)}"
  end

  # The place of the nearest call is that of the report, which stands above its
  # variables with the line of the script.
  defp calls([], _width), do: []

  defp calls([nearest | callers], width) do
    inside = if nearest.through, do: ["    inside #{nearest.through}"], else: []

    inside ++
      variables(nearest.variables, width) ++
      Enum.flat_map(callers, fn call ->
        [Report.call_line(Map.put(call, :times, 1)) | variables(call.variables, width)]
      end)
  end

  defp variables(variables, width) do
    for %{name: name, value: value, visible: visible} <- variables do
      hint = if visible, do: "", else: " (cannot be read here)"
      "        #{String.slice(name, 0, 40)} = #{Render.shown(value, width)}#{hint}"
    end
  end

  defp failed_on([], _width), do: []
  defp failed_on([value], width), do: ["    failed on: #{Render.shown(value, width)}"]

  defp failed_on(values, width),
    do: ["    failed on:" | for(value <- values, do: "        #{Render.shown(value, width)}")]

  defp context([], _width), do: []

  defp context([{name, value}], width),
    do: ["    context: #{name} = #{Render.shown(value, width)}"]

  defp context(values, width) do
    [
      "    context:"
      | for({name, value} <- values, do: "        #{name} = #{Render.shown(value, width)}")
    ]
  end
end
