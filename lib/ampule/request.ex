defmodule Ampule.Request do
  @moduledoc ~S"""
  What a script asks the host to do: an effect and its arguments.

  A run that reaches a call of an effect stops, and the function that ran it returns
  `{:waiting, request, run}`. The host does what the effect stands for and gives the
  answer to `Ampule.resume/3`. The request is also in the run, as `run.request`, for a
  host that loads a stored run and has to find out what it waits for.

  ## Examples

      iex> defmodule MyApp.Rooms do
      ...>   use Ampule.Dialect
      ...>   defeffect book(room :: text(max: 40), hours :: 1..8 \\ 1) :: :booked | :taken
      ...> end
      iex> {:ok, program} = Ampule.compile(~S|book("blue")|, MyApp.Rooms)
      iex> {:waiting, request, run} = Ampule.run(program)
      iex> request
      %Ampule.Request{id: 1, effect: :book, args: ["blue", 1], savepoint: false}
      iex> run.request == request
      true
      iex> {:done, :taken, _run} = Ampule.resume(run, :taken)

  """

  @enforce_keys [:id, :effect, :args]
  defstruct [:id, :effect, :args, savepoint: false]

  @typedoc ~S"""
  A request.

  - `:id`: the number of the request in its run: 1 for the first, 2 for the second, and
    so on. A run that starts again from a stored state asks again for what it asked
    after that state was stored, with the same numbers. A host that must not do
    something twice remembers the run and this number.
  - `:effect`: the name of the effect.
  - `:args`: the arguments, one for every parameter of the effect. They were checked
    against the types of the parameters, and together they have no more parts than
    the limit `:value_parts`. A name that the vocabulary of the dialect does not have
    is an `Ampule.Symbol`.
  - `:savepoint`: whether the dialect declares the effect with `savepoint: true`: the
    run is to be stored before the host does what is asked.
  """
  @type t :: %__MODULE__{
          id: pos_integer,
          effect: atom,
          args: [term],
          savepoint: boolean
        }
end
