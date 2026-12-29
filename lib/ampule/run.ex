defmodule Ampule.Run do
  @moduledoc ~S"""
  The state of a run.

  Every function of `Ampule` that runs a script returns the run with its outcome,
  and takes it again to go on. A run is plain data. It holds no process, no
  reference and no function of the host, so it can be kept for as long as needed,
  and `Ampule.dump/2` turns it into a binary that can be stored.

  > #### A paused run stays in the process that made it {: .warning}
  >
  > A run holds the values of the script as the BEAM stores them, and a part that is
  > used in several places is stored once. Sending such a value to another process,
  > or writing it out with `:erlang.term_to_binary/1`, repeats that part every time it
  > is used, and a hostile script can make that very large out of very little.
  >
  > A run that **waits** has been measured: what it holds is no larger written out
  > than the limit `:value_parts` allows, so it can be sent. A run that is **paused**
  > has not been measured. `Ampule.dump/2` measures before it writes anything, and is
  > the way to move a paused run or to store it.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {:done, 3, run} = Ampule.run(program)
      iex> {run.status, run.steps}
      {:done, 4}

  """

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Machine
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request

  @enforce_keys [:program, :status, :limits, :state]
  defstruct [
    :program,
    :status,
    :limits,
    :state,
    request: nil,
    steps: 0,
    effects: %{},
    quotas: %{},
    keep_failed: false
  ]

  @typedoc ~S"""
  What a run is doing: `:waiting` when it has asked the host for an effect, `:paused`
  when it can go on at once, `:done` when the script has ended, `:failed` when it
  ended with an error.
  """
  @type status :: :waiting | :paused | :done | :failed

  @typedoc false
  # What is left of a run that failed is the report of its error and, when the
  # host asked for it, the state as a binary, as Ampule.Snapshot writes it. The
  # state itself is not there: a script can make one that is small in memory and
  # huge as a copy, and a run that failed is sent to another process like any
  # other plain data.
  #
  # Only the worker of a runner has it for a moment, as {:held, place, values}: it
  # tells the error first and writes the run after that. Such a run never leaves
  # the worker.
  @type kept ::
          {Machine.state(), debt :: integer}
          | {:done}
          | {:failed, Report.t(), binary | :not_kept | :too_large | {:held, place | nil, [term]}}

  @typedoc false
  @type place :: {node :: non_neg_integer, variables :: map, continuation :: list}

  @typedoc "What the interpreter keeps of a run. A host must not rely on what is inside."
  @opaque state :: {kept, context :: map}

  @typedoc ~S"""
  The state of a run.

  - `:program`: the program it runs.
  - `:status`: see `t:status/0`.
  - `:request`: what a run that waits has asked the host for, and `nil` otherwise.
  - `:steps`: the steps it has used so far.
  - `:effects`: how often it has asked for each effect.
  - `:quotas`: how often it can ask for each effect that has a quota. A run starts with
    the quotas of its dialect, and `Ampule.grant/2` raises them for one run.
  - `:limits`: its limits. `Ampule.grant/2` raises the steps of one run.
  - `:keep_failed`: whether what it holds is kept when it fails, as `Ampule.run/2` was
    told with the option of that name. The process of a run in an `Ampule.Runner` has
    `:later` here, and a host never sees that.
  - `:state`: what the interpreter keeps.

  No counter of a run goes beyond 2^60 - 1. The steps stay at that number, and a run
  that has asked for an effect that often pauses before the next request, as it does
  at a quota. A run does not come near that number by itself: the limit `:run_steps`
  is 10^15 at the most, and every request costs a step. A snapshot that somebody
  changed can say such numbers.
  """
  @type t :: %__MODULE__{
          program: Program.t(),
          status: status,
          request: Request.t() | nil,
          steps: non_neg_integer,
          effects: %{atom => pos_integer},
          quotas: %{atom => pos_integer},
          limits: Limits.t(),
          keep_failed: boolean | :later,
          state: state
        }

  # The state is opaque, so only this module makes a run and reads or changes
  # what the interpreter keeps in it. The rest of the library goes through the
  # functions below.

  # No counter of a run is larger than this: not its steps, and not how often
  # it has asked for an effect. Ampule.Snapshot takes no larger one either, so
  # what is written of a run that was read can be read again.
  @most Integer.pow(2, 60) - 1

  @doc false
  # The largest number that a counter of a run can be.
  @spec most() :: pos_integer
  def most, do: @most

  @doc false
  # A run that has not worked on its script yet. The context is what the host
  # gave it, by name, in the form a script holds values in. The steps are what
  # taking the context in has cost. It starts at the main flow, or at the
  # function of a block.
  @spec new(Program.t(), Limits.t(), map, non_neg_integer, non_neg_integer) :: t
  def new(%Program{} = program, %Limits{} = limits, context, steps, start \\ 0)
      when is_map(context) and is_integer(steps) and is_integer(start) do
    machine = Machine.start(Program.code(program), start)

    %__MODULE__{
      program: program,
      status: :paused,
      limits: limits,
      state: {{machine, 0}, context},
      steps: steps,
      quotas: Dialect.quotas(program.dialect)
    }
  end

  @doc false
  # A run as it was when it was stored: one that is paused, or one that waits
  # with this request.
  @spec restore(Program.t(), Limits.t(), map, map) :: t
  def restore(%Program{} = program, %Limits{} = limits, context, kept)
      when is_map(context) and is_map(kept) do
    %__MODULE__{
      program: program,
      status: if(kept.request, do: :waiting, else: :paused),
      limits: limits,
      state: {{kept.machine, kept.debt}, context},
      steps: kept.steps,
      effects: kept.effects,
      quotas: kept.quotas,
      request: kept.request
    }
  end

  @doc false
  # What the interpreter keeps: for a run that can go on where it stands and the
  # steps that its last call took beyond its own, for a failed run the report
  # and what was kept of it.
  @spec kept(t) :: kept
  def kept(%__MODULE__{state: {kept, _context}}), do: kept

  @doc false
  # The node at which the script of a run that can go on stands, for a report
  # that is made without the run, and nil for a run that has ended.
  #
  # A run that is inside a function of the library stands at the call that led
  # into the library, as in every report: the code of the library has no place
  # in the text of a script. Without this, one run in twenty that a runner lost
  # had a report without a place.
  @spec node(t) :: non_neg_integer | nil
  def node(%__MODULE__{program: program, state: {{machine, _debt}, _context}}) do
    {_nodes, _functions, layout, _shared, _tables} = Program.code(program)
    standing(elem(machine, 1), elem(machine, tuple_size(machine) - 2), elem(layout, 0))
  end

  def node(%__MODULE__{}), do: nil

  defp standing(id, _k, first) when id < first, do: id
  defp standing(_id, [{:ret, _env, call} | _k], first) when call < first, do: call
  defp standing(id, [_frame | k], first), do: standing(id, k, first)
  defp standing(_id, [], _first), do: nil

  @doc false
  # Where a run stands that can go on: the node, the variables of the active
  # function and the continuation. Gives nil for a run that has ended.
  @spec place(t) :: place | nil
  def place(%__MODULE__{state: {{machine, debt}, _context}}) when is_integer(debt) do
    # Every state of the machine has its node in the second place, and ends with
    # the variables, the continuation and the depth of the calls.
    last = tuple_size(machine) - 1
    {elem(machine, 1), elem(machine, last - 2), elem(machine, last - 1)}
  end

  def place(%__MODULE__{}), do: nil

  @doc false
  # The values of the context, which stay as they are for the whole of a run.
  @spec context(t) :: map
  def context(%__MODULE__{state: {_kept, context}}), do: context

  @doc false
  # The steps stay at the largest number that a counter can be. A run that has
  # used that many has used up its budget long before.
  @spec keep(t, status, kept, non_neg_integer) :: t
  def keep(%__MODULE__{state: {_kept, context}} = run, status, kept, steps)
      when is_integer(steps),
      do: %{run | status: status, state: {kept, context}, steps: min(steps, @most), request: nil}

  @doc false
  # The run asks for an effect and waits. The request gets the next number of
  # the run. The caller has seen to it that the run can ask once more.
  @spec wait(t, kept, non_neg_integer, atom, [term], boolean) :: t
  def wait(%__MODULE__{state: {_kept, context}} = run, kept, steps, effect, args, savepoint)
      when is_integer(steps) and is_atom(effect) and is_list(args) do
    effects = Map.update(run.effects, effect, 1, &(&1 + 1))

    request = %Request{
      id: effects |> Map.values() |> Enum.sum(),
      effect: effect,
      args: args,
      savepoint: savepoint
    }

    %{
      run
      | status: :waiting,
        state: {kept, context},
        steps: min(steps, @most),
        effects: effects,
        request: request
    }
  end
end
