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
  | `:not_ordered` | used `<`, `<=`, `>` or `>=` on something other than two numbers or two texts, or had the library put such values in order, as with `Enum.sort/1` or `max/2` |
  | `:not_boolean` | gave `and`, `or` or `not` something other than `true` or `false` |
  | `:not_lists`, `:improper_list` | used `++` or `--` on two values that are not both lists, or gave a list a tail that is no list |
  | `:not_a_map`, `:not_a_key` | changed a key of something that is no map, or used a key that cannot be one: a key is a number, an atom, or a text of 1,024 bytes at the most |
  | `:no_key`, `:no_field` | asked for a key that the map does not have, for a key of something that is no map, or for a field that a struct does not have or that its dialect keeps to itself |
  | `:invalid_struct` | built or changed a struct into one that the host says is not valid. The message has the reason that the host gives. |
  | `:cannot_build` | built or changed a struct that its dialect lets a script only read or hold |
  | `:not_a_struct` | wrote `%Name{value \| field: 1}` with a value that is not that struct |
  | `:struct_too_large`, `:struct_cannot_hold` | made a struct of more parts than the limit `:value_parts`, or put a function into one |
  | `:no_match` | had a pattern on the left of `=` that did not match |
  | `:no_clause`, `:no_function_clause`, `:no_with_clause` | had no clause that matched: in a `case`, in a function, in the `else` of a `with` |
  | `:no_cond_clause` | had a `cond` of which no condition was true |
  | `:raised` | ended the run with `raise`. The message is the text it gave, on one line and up to 300 bytes of it. |
  | `:not_whole_bytes` | put bits together with `<<>>` that are not whole bytes |
  | `:range_without_step` | wrote a range that counts down without its step, as in `3..1` |
  | `:not_a_function`, `:wrong_arity` | called something that is not a function, or with the wrong number of arguments |
  | `:call_depth` | nested calls deeper than the limit `:call_depth` |
  | `:value_too_large`, `:list_too_large` | asked for a text over the limit `:value_bytes`, or for more elements than one operation makes or copies: with `++`, or in one call of a function of the library |
  | `:too_much_work` | gave a function of the library more than it can work on in one call, which is what one step may cost, or asked `length/1` or `list[key]` to walk a list that is longer than that |
  | `:comparison_too_large` | compared values of more parts than the limit `:compare_parts` in one comparison, or did more of such work than one step may: in the patterns and guards that one choice of a clause tried, or with the keys of one map that is written out |
  | `:result_too_large`, `:result_cannot_leave` | ended with a value of more parts than the limit `:value_parts`, or with a function in it |
  | `:bad_argument` | called a command or an effect with an argument that is not of the type of its parameter, or gave a function of the library, or a function or an operator of the language, such as `length` or `in`, a value it cannot work on |
  | `:argument_too_large`, `:argument_cannot_leave` | called a command or an effect with arguments of more parts than the limit `:value_parts`, or with a function in them |
  | `:state_too_large` | asked for an effect while it held more than the limit `:value_parts` allows a run to hold where it waits. `Ampule.dump/2` gives an error with this reason for a paused run that holds as much, and that run can go on, and for a run that held as much when it failed. |

  Some errors are not the doing of the script:

  | Reason | What happened |
  |---|---|
  | `:command_failed` | A command raised, threw or exited. The field `:host` of the report says what, for the host developer. |
  | `:check_failed`, `:text_failed` | A function that the dialect names for a struct, as its `:check` or its `:text`, raised, threw or exited, or gave something that it must not give. The field `:host` of the report says what, for the host developer. |
  | `:bad_result` | A command gave back a value that a script cannot hold, or one that is not of the type it declares. |
  | `:bad_context` | The host started the run with a value of the context that is not of its type. Nothing of the script ran. |
  | `:bad_answer` | The host answered a request with a value that a script cannot hold, or one that is not of the type that the effect declares. |
  | `:bad_event` | The host sent an event with a value that a script cannot hold, or one that is not of the type that the event declares. |
  | `:no_host` | The script asked for an effect, and nobody answers. Only `Ampule.eval/2` gives this error: a run waits instead. |
  | `:out_of_steps` | The script used up the steps of its run. Only `Ampule.eval/2` gives this error: a run pauses instead. |
  | `:internal` | The interpreter failed. That is a mistake in Ampule. |

  A struct of the host is a value that a script cannot hold when the dialect does not
  expose it, when it is not as its `defstruct` has it, when the check of the host
  refuses it, and when it has an atom in it that the vocabulary of the dialect does not
  have.

  A run that `Ampule.Runner` owns can end with three more. They are errors of the
  process that the run was in, and the run itself did not come to an end: the report
  has the place where the run stood when its process reported last, and no variables.

  | Reason | What happened |
  |---|---|
  | `:out_of_memory` | The process of the run was killed. That is what the VM does with a process that takes more memory than the option `:memory` of the runner gives it, whether a script took it or a command of the dialect. |
  | `:stalled` | The process of the run did not report for longer than the option `:watchdog` of the runner allows, as with a command that does not return, and the runner ended it. |
  | `:worker_failed` | The process of the run ended in another way, which only code of the host can make it do. |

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
