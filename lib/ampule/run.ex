defmodule Ampule.Run do
  @moduledoc ~S"""
  The state of a run.

  Every function of `Ampule` that runs a script returns the run with its outcome,
  and takes it again to go on. A run is plain data. It holds no process, no
  reference and no function of the host, so it can be kept for as long as needed.

  > #### Keep a paused run in the process that made it {: .warning}
  >
  > A paused run holds the values of the script as the BEAM stores them, and a part
  > that is used in several places is stored once. Sending the run to another process,
  > or writing it out with `:erlang.term_to_binary/1`, repeats such a part every time it
  > is used, and a hostile script can make that very large out of very little.
  > Storing a run in a way that measures it first is not built yet.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {:done, 3, run} = Ampule.run(program)
      iex> {run.status, run.steps}
      {:done, 4}

  """

  alias Ampule.Limits
  alias Ampule.Machine
  alias Ampule.Program
  alias Ampule.Report

  @enforce_keys [:program, :status, :limits, :state]
  defstruct [:program, :status, :limits, :state, steps: 0]

  @typedoc ~S"""
  What a run is doing: `:paused` when it can go on, `:done` when the script has
  ended, `:failed` when it ended with an error.
  """
  @type status :: :paused | :done | :failed

  @typedoc false
  @type kept :: {Machine.state(), debt :: integer} | {:done} | {:failed, Report.t()}

  @typedoc "What the interpreter keeps of a run. A host must not rely on what is inside."
  @opaque state :: {kept, context :: map}

  @typedoc ~S"""
  The state of a run.

  - `:program`: the program it runs.
  - `:status`: see `t:status/0`.
  - `:steps`: the steps it has used so far.
  - `:limits`: its limits. `Ampule.grant/2` raises the steps of a paused run.
  - `:state`: what the interpreter keeps.
  """
  @type t :: %__MODULE__{
          program: Program.t(),
          status: status,
          steps: non_neg_integer,
          limits: Limits.t(),
          state: state
        }

  # The state is opaque, so only this module makes a run and reads or changes
  # what the interpreter keeps in it. The rest of the library goes through the
  # functions below.

  @doc false
  # A run that has not worked on its script yet. The context is what the host
  # gave it, by name, in the form a script holds values in. The steps are what
  # taking the context in has cost.
  @spec new(Program.t(), Limits.t(), map, non_neg_integer) :: t
  def new(%Program{} = program, %Limits{} = limits, context, steps)
      when is_map(context) and is_integer(steps) do
    machine = Machine.start(Program.code(program))

    %__MODULE__{
      program: program,
      status: :paused,
      limits: limits,
      state: {{machine, 0}, context},
      steps: steps
    }
  end

  @doc false
  # What the interpreter keeps: for a paused run where it stands and the steps
  # that its last call took beyond its own, for a failed run the report.
  @spec kept(t) :: kept
  def kept(%__MODULE__{state: {kept, _context}}), do: kept

  @doc false
  # The values of the context, which stay as they are for the whole of a run.
  @spec context(t) :: map
  def context(%__MODULE__{state: {_kept, context}}), do: context

  @doc false
  @spec keep(t, status, kept, non_neg_integer) :: t
  def keep(%__MODULE__{state: {_kept, context}} = run, status, kept, steps)
      when is_integer(steps),
      do: %{run | status: status, state: {kept, context}, steps: steps}
end
