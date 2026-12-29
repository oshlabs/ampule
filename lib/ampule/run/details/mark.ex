defmodule Ampule.Run.Details.Mark do
  @moduledoc ~S"""
  What stands in the details of a run where a value cannot be given.

  `Ampule.details/2` gives the values of a script as they are. Where it cannot, the
  value, or the part of it, has a mark in its place. The `:kind` says why:

  - `:too_large`: the value did not fit in what is left of the count of parts (see
    `Ampule.details/2`). `:text` has its first characters, 200 at the most, or `...`.
  - `:hidden`: a field of a struct that scripts cannot read. With `hidden: true` the
    details have its value.
  - `:function`: a function value. `:text` says where in the script it was written, and
    `:variables` has the variables that it holds.
  - `:regex`: a regular expression. `:text` has it as a script writes it.

  The text is on one line, and holds no character that steers a terminal.

  ## Examples

      iex> source = ~S\"""
      ...> rate = 21
      ...> tax = fn price -> div(price * rate, 100) end
      ...> checkpoint()
      ...> tax.(200)
      ...> \"""
      iex> defmodule Billing do
      ...>   use Ampule.Dialect
      ...>   defeffect checkpoint() :: :ok
      ...> end
      iex> {:ok, program} = Ampule.compile(source, Billing, file: "bill.amp")
      iex> {:waiting, _request, run} = Ampule.run(program)
      iex> {:ok, details} = Ampule.details(run)
      iex> [%{variables: [_rate, %{name: "tax", value: mark}]}] = details.calls
      iex> {mark.kind, mark.text, mark.variables}
      {:function, "#Function<fn/1 at bill.amp:2:7>", [%{name: "rate", value: 21, visible: true}]}

  """

  @enforce_keys [:kind]
  defstruct [:kind, text: "", variables: []]

  @typedoc "Why there is no value, what can be said of it, and what a function value holds."
  @type t :: %__MODULE__{
          kind: :too_large | :hidden | :function | :regex,
          text: String.t(),
          variables: [Ampule.Run.Details.variable()]
        }
end
