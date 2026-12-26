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
  | `:not_lists`, `:improper_list` | joined two values with `++` that are not both lists, or gave a list a tail that is no list |
  | `:not_a_map`, `:not_a_key` | changed a key of something that is no map, or used a key that cannot be one |
  | `:no_key`, `:no_field` | asked for a key that the map does not have, or for a key of something that is no map |
  | `:no_match` | had a pattern on the left of `=` that did not match |
  | `:no_clause`, `:no_function_clause` | had no clause that matched |
  | `:not_a_function`, `:wrong_arity` | called something that is not a function, or with the wrong number of arguments |
  | `:call_depth` | nested calls deeper than the limit `:call_depth` |
  | `:value_too_large`, `:list_too_large` | asked for a text over the limit `:value_bytes`, or joined a list of more elements than a value may have parts |
  | `:comparison_too_large` | compared values of more parts than the limit `:compare_parts` |
  | `:result_too_large`, `:result_cannot_leave` | ended with a value of more parts than the limit `:value_parts`, or with a function in it |
  | `:bad_argument` | called a command or an effect with an argument that is not of the type of its parameter |
  | `:argument_too_large`, `:argument_cannot_leave` | called a command or an effect with arguments of more parts than the limit `:value_parts`, or with a function in them |
  | `:state_too_large` | asked for an effect while it held more than the limit `:value_parts` allows a run to hold where it waits. `Ampule.dump/2` gives an error with this reason for a paused run that holds as much, and that run can go on. |

  Some errors are not the doing of the script:

  | Reason | What happened |
  |---|---|
  | `:command_failed` | A command raised, threw or exited. The field `:host` of the report says what, for the host developer. |
  | `:bad_result` | A command gave back a value that a script cannot hold, or one that is not of the type it declares. |
  | `:bad_context` | The host started the run with a value of the context that is not of its type. Nothing of the script ran. |
  | `:bad_answer` | The host answered a request with a value that a script cannot hold, or one that is not of the type that the effect declares. |
  | `:no_host` | The script asked for an effect, and nobody answers. Only `Ampule.eval/2` gives this error: a run waits instead. |
  | `:out_of_steps` | The script used up the steps of its run. Only `Ampule.eval/2` gives this error: a run pauses instead. |
  | `:internal` | The interpreter failed. That is a mistake in Ampule. |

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
