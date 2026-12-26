# What effects and storing cost.
#
# A loop that asks the host with every round, to see what a request and its
# answer cost on top of the steps around them. A run that waits, written out and
# read back, with little in its variables and with much. A program, stored and
# loaded, next to compiling its text again.
#
#     mix bench bench/storage_bench.exs

defmodule Ampule.Bench.Flow do
  @moduledoc false
  use Ampule.Dialect

  defeffect next(n :: 0..1_000_000) :: 0..1_000_000

  defeffect review(title :: text(max: 200), group :: text(max: 64) \\ "editors") ::
              :approved | :rejected,
            savepoint: true
end

defmodule Ampule.Bench.Storage do
  @moduledoc false

  alias Ampule.Request

  # A request with every round.
  @asks """
  def walk(n, sum) do
    if n == 0, do: sum, else: walk(n - 1, sum + next(n))
  end

  walk(10_000, 0)
  """

  # The same loop without the request.
  @no_asks """
  def walk(n, sum) do
    if n == 0, do: sum, else: walk(n - 1, sum + n)
  end

  walk(10_000, 0)
  """

  # A run that waits with little in hand.
  @small """
  title = "the plan"
  {title, review(title)}
  """

  # A run that waits with 5,000 rows in hand.
  @large """
  def build(n, rows) do
    if n == 0, do: rows, else: build(n - 1, [%{id: n, name: "row", tags: [:new, :open]} | rows])
  end

  rows = build(5_000, [])
  {review("the rows"), rows}
  """

  @doc "The scripts by name, compiled."
  @spec programs() :: %{String.t() => Ampule.Program.t()}
  def programs do
    for {name, source} <- [asks: @asks, no_asks: @no_asks, small: @small, large: @large],
        into: %{} do
      {:ok, program} = Ampule.compile(source, Ampule.Bench.Flow, file: "#{name}.amp")
      {Atom.to_string(name), program}
    end
  end

  @doc "The text of a script."
  @spec source(:large) :: String.t()
  def source(:large), do: @large

  @doc "Runs a program, and answers every request for the next number with that number."
  @spec answered(Ampule.Program.t()) :: term
  def answered(program) do
    {:done, value, _run} =
      program
      |> Ampule.run()
      |> Ampule.drive(fn %Request{effect: :next, args: [n]} -> {:reply, n} end)

    value
  end

  @doc "A run of a program at its first request."
  @spec waiting(Ampule.Program.t()) :: Ampule.Run.t()
  def waiting(program) do
    {:waiting, %Request{effect: :review}, run} = Ampule.run(program)
    run
  end
end

alias Ampule.Bench.Flow
alias Ampule.Bench.Storage
alias Ampule.Program

programs = Storage.programs()
sum = div(10_000 * 10_001, 2)
^sum = Storage.answered(programs["asks"])
{:done, ^sum, _run} = Ampule.run(programs["no_asks"])

key = "a key of the host"
small = Storage.waiting(programs["small"])
large = Storage.waiting(programs["large"])
{:ok, small_snapshot} = Ampule.dump(small)
{:ok, large_snapshot} = Ampule.dump(large)
{:ok, signed_snapshot} = Ampule.dump(large, sign: key)
{:ok, ^small} = Ampule.load(small_snapshot, programs["small"])
{:ok, ^large} = Ampule.load(large_snapshot, programs["large"])
{:ok, ^large} = Ampule.load(signed_snapshot, programs["large"], verify: key)

stored = Program.dump(programs["large"])
{:ok, loaded} = Program.load(stored, Flow)
true = loaded == programs["large"]

IO.puts("a run that waits with little in hand: #{byte_size(small_snapshot)} bytes")
IO.puts("a run that waits with 5,000 rows in hand: #{byte_size(large_snapshot)} bytes")
IO.puts("a program of 6 lines: #{byte_size(stored)} bytes")

Benchee.run(
  %{
    "10,000 requests, each answered by drive/3" => fn -> Storage.answered(programs["asks"]) end,
    "the same loop with the number in place of the request" => fn ->
      {:done, _sum, _run} = Ampule.run(programs["no_asks"])
    end,
    "dump a run that waits with little in hand" => fn -> {:ok, _binary} = Ampule.dump(small) end,
    "load it" => fn -> {:ok, _run} = Ampule.load(small_snapshot, programs["small"]) end,
    "dump a run that waits with 5,000 rows in hand" => fn ->
      {:ok, _binary} = Ampule.dump(large)
    end,
    "load that" => fn -> {:ok, _run} = Ampule.load(large_snapshot, programs["large"]) end,
    "dump it with a signature" => fn -> {:ok, _binary} = Ampule.dump(large, sign: key) end,
    "load it and check the signature" => fn ->
      {:ok, _run} = Ampule.load(signed_snapshot, programs["large"], verify: key)
    end,
    "store a program of 6 lines" => fn -> Program.dump(programs["large"]) end,
    "load that program" => fn -> {:ok, _program} = Program.load(stored, Flow) end,
    "compile its text instead" => fn ->
      {:ok, _program} = Ampule.compile(Storage.source(:large), Flow)
    end
  },
  warmup: 1,
  time: 2,
  print: [configuration: false]
)
