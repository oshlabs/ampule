defmodule Ampule.ProgramsTest do
  @moduledoc false
  # The storage in which the runners keep their programs. It is one for the whole
  # VM, so these tests run when no other test does.
  use ExUnit.Case, async: false

  alias Ampule.Request
  alias Ampule.Runner
  alias Ampule.Runner.Programs
  alias Ampule.Test.Flow
  alias Ampule.Test.Toolbox

  @wait 5_000

  setup do
    assert %{programs: 0, bytes: 0, cooling: 0} = emptied(100)

    on_exit(fn ->
      Application.delete_env(:ampule, :shared_bytes)
      :telemetry.detach("ampule-programs-test")
    end)

    :telemetry.attach(
      "ampule-programs-test",
      [:ampule, :programs, :full],
      &__MODULE__.forward/4,
      self()
    )
  end

  @doc false
  @spec forward([atom], map, map, pid) :: term
  def forward(_name, measured, _meta, test), do: send(test, {:full, measured})

  # Three sweeps leave nothing: the first finds what the tests before have left
  # unused, the second takes it out, and the third stops counting it. A runner
  # of a test before this one can take a moment to end after its test has, and
  # holds its program until then, so the storage is given five seconds.
  defp emptied(tries) do
    for _ <- 1..3, do: Programs.sweep()

    case Programs.info() do
      %{programs: programs} = info when programs == 0 or tries == 0 ->
        info

      _info ->
        Process.sleep(50)
        emptied(tries - 1)
    end
  end

  # A program that no other test has, which waits for the host at once.
  defp program(functions \\ 0) do
    padding = Enum.map_join(1..functions//1, "", &"def f#{&1}(a), do: a + #{&1}\n")
    source = padding <> "ask(\"#{System.unique_integer([:positive])}\") <> \"!\""
    {:ok, program} = Ampule.compile(source, Toolbox)
    program
  end

  defp bytes(program), do: :erts_debug.flat_size(program) * :erlang.system_info(:wordsize)

  defp start(program, effect \\ fn _request -> :wait end) do
    flow = [owner: self(), effect: effect]
    {:ok, runner} = Runner.start(Flow, flow, program: program, context: Toolbox.context())
    on_exit(fn -> Process.exit(runner, :kill) end)
    {runner, Process.monitor(runner)}
  end

  defp ended(runner, monitor) do
    assert_receive {:DOWN, ^monitor, :process, ^runner, _reason}, @wait
  end

  test "a program is stored once, and what it takes is counted" do
    one = program()
    other = program(40)

    shared = Programs.share(one)
    assert shared == one
    assert Programs.fetch(one.id) == one
    assert Programs.stored() == [one.id]
    assert %{programs: 1, bytes: bytes, cooling: 0} = Programs.info()
    assert bytes == bytes(one)

    # The same program again, and one that is equal to it.
    assert Programs.share(shared) == one
    assert Programs.share(:erlang.binary_to_term(:erlang.term_to_binary(one))) == one
    assert %{programs: 1, bytes: ^bytes} = Programs.info()

    assert Programs.share(other) == other
    assert Enum.sort(Programs.stored()) == Enum.sort([one.id, other.id])
    assert %{programs: 2, bytes: both} = Programs.info()
    assert both == bytes(one) + bytes(other)
  end

  test "the stored program is the one that costs nothing to hand over" do
    program = program(1_500)
    shared = Programs.share(program)
    test = self()

    heap = fn term ->
      spawn(fn ->
        receive do
          {:take, _term} -> send(test, {:heap, Process.info(self(), :total_heap_size)})
        end
      end)
      |> send({:take, term})

      assert_receive {:heap, {:total_heap_size, words}}, @wait
      words * :erlang.system_info(:wordsize)
    end

    assert bytes(program) > 500_000
    assert heap.(program) > 500_000
    assert heap.(shared) < 100_000
  end

  test "a program is one for all the runs of it, and is taken out when the last of them is over" do
    program = program()
    again = :erlang.binary_to_term(:erlang.term_to_binary(program))
    {first, one} = start(program)
    {second, two} = start(again)
    assert_receive {:effect, ^first, %Request{id: 1}}, @wait
    assert_receive {:effect, ^second, %Request{id: 1}}, @wait
    assert Programs.stored() == [program.id]

    # However often it is looked at, a program that has a run stays.
    assert Programs.sweep() ++ Programs.sweep() ++ Programs.sweep() == []
    assert {:ok, _snapshot} = Runner.park(first)
    ended(first, one)
    assert Programs.sweep() ++ Programs.sweep() == []
    assert Programs.stored() == [program.id]

    # Without a run it stays for one look, and goes at the next. A runner that
    # was killed did not say that it is done with the program.
    Process.exit(second, :kill)
    ended(second, two)
    assert Programs.sweep() == []
    assert Programs.fetch(program.id) == program
    assert Programs.sweep() == [program.id]
    assert Programs.fetch(program.id) == nil
    assert Programs.stored() == []

    # What was taken out counts until the next sweep.
    bytes = bytes(program)
    assert %{programs: 0, bytes: 0, cooling: ^bytes} = Programs.info()
    assert Programs.sweep() == []
    assert %{programs: 0, bytes: 0, cooling: 0} = Programs.info()

    # And the program is put there again for its next run.
    {third, _three} = start(program, fn _request -> {:reply, "back"} end)
    assert_receive {:outcome, ^third, {:done, "back!"}}, @wait
    assert Programs.stored() == [program.id]
  end

  test "a program that is used again before the second look stays" do
    program = program()
    {first, one} = start(program, fn _request -> {:reply, "one"} end)
    ended(first, one)
    assert Programs.sweep() == []

    {second, two} = start(program)
    assert_receive {:effect, ^second, %Request{id: 1}}, @wait
    assert Programs.sweep() == []
    Process.exit(second, :kill)
    ended(second, two)

    # It was used at the last look, so it has one more look to go.
    assert Programs.sweep() == []
    assert Programs.sweep() == [program.id]
  end

  test "a program that there is no room for is not stored, and its runs work all the same" do
    one = program()
    other = program()
    Application.put_env(:ampule, :shared_bytes, bytes(one) + 100)
    assert %{limit: limit} = Programs.info()
    assert limit == bytes(one) + 100

    {first, _one} = start(one)
    {second, _two} = start(other)
    assert_receive {:effect, ^first, %Request{id: 1}}, @wait
    assert_receive {:effect, ^second, %Request{id: 1}}, @wait

    assert Programs.stored() == [one.id]
    assert Programs.fetch(other.id) == nil
    assert %{programs: 1, bytes: bytes} = Programs.info()
    assert bytes == bytes(one)

    # Asked twice: by the one who started the runner, and by the runner.
    wanted = bytes(other)
    assert_received {:full, %{bytes: ^wanted, stored: ^bytes}}
    assert_received {:full, %{bytes: ^wanted, stored: ^bytes}}

    # The run goes on with its own program, and so does the one who answers it.
    assert Runner.signal(second, :poke, 1) == :ok
    assert_receive {:outcome, ^second, {:done, nil}}, @wait
    assert Runner.reply(first, 1, "yes") == :ok
    assert_receive {:outcome, ^first, {:done, "yes!"}}, @wait

    {third, _three} = start(other)
    assert_receive {:effect, ^third, %Request{id: 1}}, @wait
    assert Runner.reply(third, 1, "no room, and an answer") == :ok
    assert_receive {:outcome, ^third, {:done, "no room, and an answer!"}}, @wait
  end

  test "however many programs there are, they take no more than the limit" do
    limit = 2 * 1024 * 1024
    Application.put_env(:ampule, :shared_bytes, limit)
    programs = for _ <- 1..150, do: program(20)
    assert bytes(hd(programs)) * 150 > 2 * limit

    for program <- programs, do: assert(Programs.share(program) == program)

    assert %{programs: stored, bytes: bytes} = Programs.info()
    assert bytes <= limit
    assert stored == length(Programs.stored())
    assert stored in 10..140
    assert Enum.count(programs, &(Programs.fetch(&1.id) != nil)) == stored

    # What is taken out makes no room before the next sweep.
    assert Programs.sweep() == []
    assert length(Programs.sweep()) == stored
    assert %{programs: 0, bytes: 0, cooling: ^bytes} = Programs.info()
    late = program(20)
    assert Programs.share(late) == late
    assert Programs.fetch(late.id) == nil

    assert Programs.sweep() == []
    assert Programs.share(late) == late
    assert Programs.fetch(late.id) == late
  end

  test "a storage without room looks again within a second, and makes room" do
    one = program()
    other = program()
    Application.put_env(:ampule, :shared_bytes, bytes(one) + 100)

    assert Programs.share(one) == one
    assert Programs.share(other) == other
    assert Programs.fetch(other.id) == nil

    # Nobody uses the first program. One look finds that, and the next takes it
    # out. Each comes a second after a program was refused.
    Process.sleep(1_200)
    assert Programs.fetch(one.id) == one
    assert Programs.share(other) == other
    assert Programs.fetch(other.id) == nil
    Process.sleep(1_200)
    assert Programs.fetch(one.id) == nil

    # The first program still counts, until one more look.
    assert Programs.share(other) == other
    assert Programs.fetch(other.id) == nil
    Process.sleep(1_200)
    assert Programs.share(other) == other
    assert Programs.fetch(other.id) == other
  end

  test "the VM tells how full its area for such terms is" do
    assert %{area: area, limit: limit} = Programs.info()
    assert limit == 256 * 1024 * 1024

    # Not every VM tells. This one is expected to: the tests run on a 64-bit VM.
    # What is used is counted in the pieces that the VM takes from the area, so
    # it does not grow with every program.
    assert {total, used} = area
    assert total >= 2 * limit
    assert used > 0 and used < div(total, 2)
  end
end
