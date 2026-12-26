defmodule Ampule.Function do
  @moduledoc false
  # A function value of a script, as the interpreter holds it: the number of the
  # function in the table of its program, and the variables it keeps.
  #
  # It is a struct of Ampule's own so that it is sealed: no operation of the
  # language can build one or look inside one. It never leaves a run.

  @enforce_keys [:index, :arity, :env]
  defstruct [:index, :arity, :env]

  @type t :: %__MODULE__{index: non_neg_integer, arity: non_neg_integer, env: map}
end
