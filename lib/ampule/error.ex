defmodule Ampule.Error do
  @moduledoc ~S"""
  An error that ended a run.

  A run that fails returns `{:error, error, run}`. The error has a reason for
  programs, a message for people, and a report that says where it happened.

  It is an exception, so a host can raise it, and `Exception.message/1` works on it.

  ## Reasons

  | Reason | The script |
  |---|---|
  | `:not_numbers`, `:not_a_number`, `:not_whole_numbers` | did arithmetic on something that is not a number |
  | `:division_by_zero` | divided by zero |
  | `:number_too_large` | made a whole number over the limit `:integer_bits` |
  | `:float_overflow` | made a number that does not fit into a float |
  | `:not_text`, `:not_for_text` | joined or filled a text with something that cannot be text |
  | `:not_ordered` | used `<`, `<=`, `>` or `>=` on something other than two numbers or two texts |
  | `:not_boolean` | gave `and`, `or` or `not` something other than `true` or `false` |
  | `:no_match` | had a pattern on the left of `=` that did not match |
  | `:no_clause`, `:no_function_clause` | had no clause that matched |
  | `:not_a_function`, `:wrong_arity` | called something that is not a function, or with the wrong number of arguments |
  | `:call_depth` | nested calls deeper than the limit `:call_depth` |
  | `:value_too_large` | asked for a text over the limit `:value_bytes` |
  | `:comparison_too_large` | compared values of more parts than the limit `:compare_parts` |
  | `:result_cannot_leave` | ended with a value that cannot leave a script |
  | `:internal` | did nothing wrong: the interpreter failed |

  ## Examples

      iex> {:ok, program} = Ampule.compile("10 / 0", %Ampule.Dialect{})
      iex> {:error, error, _run} = Ampule.run(program)
      iex> error.reason
      :division_by_zero
      iex> Exception.message(error)
      "10 cannot be divided by zero"

  """

  alias Ampule.Report

  @enforce_keys [:reason, :message, :report]
  defexception [:reason, :message, :report]

  @typedoc "An error that ended a run."
  @type t :: %__MODULE__{reason: atom, message: String.t(), report: Report.t()}
end
