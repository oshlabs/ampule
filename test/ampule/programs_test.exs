defmodule Ampule.ProgramsTest.Weighed do
  @moduledoc false
  # A runner that tells its owner how large it is when it starts.
  use Ampule.Runner

  @impl true
  def init(owner) do
    {:total_heap_size, words} = Process.info(self(), :total_heap_size)
    send(owner, {:born, self(), words * :erlang.system_info(:wordsize)})
    {:ok, owner}
  end

  @impl true
  def handle_effect(request, owner) do
    send(owner, {:effect, self(), request})
    {:wait, owner}
  end

  @impl true
  def handle_outcome(outcome, owner) do
    send(owner, {:outcome, self(), outcome})
    {:stop, owner}
  end
end

defmodule Ampule.ProgramsTest do
  @moduledoc false
  # The storage in which the runners keep their programs. It is one for the whole
  # VM, so these tests run when no other test does.
  use ExUnit.Case, async: false

  alias Ampule.ProgramsTest.Weighed
  alias Ampule.Request
  alias Ampule.Runner
  alias Ampule.Runner.Programs
  alias Ampule.Runner.Server
  alias Ampule.Test.Flow
  alias Ampule.Test.Toolbox

  doctest Ampule.Runner.Programs

  @wait 5_000
  @settings [:shared_bytes, :shared_programs, :shared_pace, :sweep_every]

  setup do
    assert %{programs: 0, bytes: 0, cooling: 0, leaving: 0} = emptied(100)
    calm()

    on_exit(fn ->
      for setting <- @settings, do: Application.delete_env(:ampule, setting)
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
  def forward(_name, measured, meta, test), do: send(test, {:full, Map.merge(measured, meta)})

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

  # The storage looks by itself a minute after a program was stored, and a
  # second after one was refused. A look that a test before this one has left
  # behind would come in the middle of this one, so there is none when a test
  # starts.
  defp calm do
    :sys.replace_state(Programs, fn state ->
      with {timer, _due} <- state.timer, do: Process.cancel_timer(timer)
      if state.pacer, do: Process.cancel_timer(state.pacer)
      %{state | timer: nil, pacer: nil}
    end)
  end

  # A program that no other test has, which waits for the host at once.
  defp program(functions \\ 0) do
    padding = Enum.map_join(1..functions//1, "", &"def f#{&1}(a), do: a + #{&1}\n")
    source = padding <> "ask(\"#{System.unique_integer([:positive])}\") <> \"!\""
    {:ok, program} = Ampule.compile(source, Toolbox)
    program
  end

  defp bytes(program), do: Programs.bytes(program)

  # A program that no other test has, from a script that asks the host at once
  # and has this in front of that.
  defp program_with(source) do
    unique = [:positive] |> System.unique_integer() |> Integer.to_string()

    {:ok, program} =
      Ampule.compile(source <> ~s|\nask("#{String.pad_leading(unique, 12, "0")}")|, Toolbox)

    program
  end

  defp plain_program do
    {:ok, program} = Ampule.compile("1", Toolbox)
    program
  end

  # The most memory that the VM has until it is told to stop looking.
  defp most(seen) do
    receive do
      :stop -> seen
    after
      1 -> most(max(seen, :erlang.memory(:total)))
    end
  end

  # What a copy takes: the words of the term.
  defp copy(program), do: copy_of(program)
  defp copy_of(term), do: :erts_debug.flat_size(term) * :erlang.system_info(:wordsize)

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
    assert_received {:full, %{bytes: ^wanted, stored: ^bytes, why: :bytes}}
    assert_received {:full, %{bytes: ^wanted, stored: ^bytes, why: :bytes}}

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

  # The looks of the storage come by a timer. A test sends what the timer sends.
  defp look, do: send(Programs, :sweep)

  defp until(what, tries \\ 200) do
    cond do
      what.() -> :ok
      tries == 0 -> flunk("it did not come to that in time")
      true -> Process.sleep(10) && until(what, tries - 1)
    end
  end

  test "the storage has no more programs than it may have" do
    Application.put_env(:ampule, :shared_programs, 3)
    programs = for _ <- 1..5, do: program()
    for program <- programs, do: assert(Programs.share(program) == program)

    assert %{programs: 3, most: 3} = Programs.info()
    assert Enum.map(programs, &(Programs.fetch(&1.id) != nil)) == [true, true, true, false, false]
    assert_received {:full, %{why: :programs}}
    assert_received {:full, %{why: :programs}}
    refute_received {:full, _measured}

    # Any other number than a whole one that is not negative is not a setting.
    Application.put_env(:ampule, :shared_programs, :many)
    assert %{most: 10_000} = Programs.info()
    Application.put_env(:ampule, :shared_programs, 0)
    assert %{most: 0} = Programs.info()
  end

  # Taking a program out makes the VM look through every process, so someone
  # who makes many programs must not decide how often that happens.
  test "by itself the storage takes programs out one at a time, a pace apart" do
    Application.put_env(:ampule, :shared_pace, 150)
    programs = for _ <- 1..4, do: program()
    for program <- programs, do: Programs.share(program)

    look()
    assert %{programs: 4, leaving: 0} = Programs.info()
    look()
    started = System.monotonic_time(:millisecond)

    # They go one after the other, and never two within a pace.
    seen =
      for left <- 3..0//-1 do
        until(fn -> Programs.info().programs <= left end)
        assert %{programs: ^left, leaving: ^left} = Programs.info()
        System.monotonic_time(:millisecond) - started
      end

    assert List.last(seen) >= 3 * 150 - 20
    assert List.last(seen) < 3_000
    for [one, next] <- Enum.chunk_every(seen, 2, 1, :discard), do: assert(next - one >= 100)
    assert Enum.all?(programs, &(Programs.fetch(&1.id) == nil))
  end

  # 60,000 small programs with one run each were taken out in one go, in 124 s,
  # and no run of a new program started in that time.
  test "a start does not wait for the programs that go" do
    Application.put_env(:ampule, :shared_pace, 2)
    for _ <- 1..600, do: Programs.share(program())
    assert %{programs: 600} = Programs.info()
    look()
    look()
    until(fn -> Programs.info().leaving in 1..590 end)

    waits =
      for _ <- 1..20 do
        new = program()
        {micros, shared} = :timer.tc(fn -> Programs.share(new) end)
        assert shared == new
        Process.sleep(5)
        micros
      end

    assert Enum.max(waits) < 100_000
    assert Programs.info().leaving > 0
  end

  test "a program that is used again when it is on its way out stays" do
    Application.put_env(:ampule, :shared_pace, 300)
    [one, other, third] = for _ <- 1..3, do: program()
    for program <- [one, other, third], do: Programs.share(program)
    look()
    look()
    until(fn -> Programs.info().programs == 2 end)
    [stays, goes] = Enum.filter([one, other, third], &(Programs.fetch(&1.id) != nil))

    # A runner says that it uses the one, and somebody asks for room for the
    # other, which a process that was about to put it there does.
    assert Programs.claim(stays) == :ok
    assert GenServer.call(Programs, {:room, goes.id, 1}) == :ok
    until(fn -> Programs.info().leaving == 0 end)
    assert %{programs: 2} = Programs.info()
    assert Programs.fetch(stays.id) == stays
    assert Programs.fetch(goes.id) == goes

    assert Programs.release() == :ok
    assert Programs.sweep() == []
    assert Enum.sort(Programs.sweep()) == Enum.sort([stays.id, goes.id])
  end

  # Once, what was stored was never taken out after that: the table went with
  # the process, and the programs stayed in the VM, up to the limit each time.
  test "a storage that was started anew has what was stored, and who uses it" do
    [used, unused, stray] = for _ <- 1..3, do: program(10)
    {runner, _monitor} = start(used)
    assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
    assert Programs.share(unused) == unused

    # A program that the VM has and the table does not.
    :ok = :persistent_term.put({Programs, stray.id}, stray)
    before = Programs.info()
    assert before.programs == 2

    old = Process.whereis(Programs)
    monitor = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^old, :killed}, @wait
    until(fn -> Process.whereis(Programs) not in [nil, old] end)

    assert %{programs: 3, bytes: bytes, cooling: 0, leaving: 0} = Programs.info()
    assert bytes == before.bytes + bytes(stray)
    assert Enum.sort(Programs.stored()) == Enum.sort([used.id, unused.id, stray.id])

    # The runner still has its program, and the others go as programs do.
    assert Programs.sweep() == []
    assert Enum.sort(Programs.sweep()) == Enum.sort([unused.id, stray.id])
    assert Programs.sweep() ++ Programs.sweep() == []
    assert Programs.stored() == [used.id]
    assert :persistent_term.get({Programs, stray.id}, nil) == nil
    assert Runner.reply(runner, 1, "still here") == :ok
    assert_receive {:outcome, ^runner, {:done, "still here!"}}, @wait
  end

  # Findings 1 and 3 of the security report of 2026-12-27.
  describe "what a program is counted as" do
    # In version 0.1.0 a copy of this program was 244.5 MB, and it was counted
    # as that: one script of 23 KB that waited filled the storage, and the
    # programs of all the others were copied into their runners.
    test "is what it takes, for a script with one pattern in 1,000 places" do
      program = program_with(String.duplicate("~r/(?:[a-z]{1000}){4}/\n", 1_000))

      assert bytes(program) < 1_000_000
      assert Programs.place(program) == {:stored, program}
      assert %{programs: 1, bytes: counted} = Programs.info()
      assert counted == bytes(program)
    end

    # The VM keeps a text of more than 64 bytes outside the term that has it,
    # and the words of a copy do not count it. 10,000 programs with a text of
    # 250,000 bytes each were counted as 19 MB and held 2.4 GB.
    test "has the bytes of its texts that are outside of it, and 64 for each" do
      plain = program_with(~s|x = "a"|)
      text = fn size -> program_with(~s|x = "#{String.duplicate("a", size)}"|) end
      large = text.(250_000)

      # Both have the pointer to their text in their words, and no more.
      assert copy(large) == copy(plain)
      assert bytes(large) - bytes(plain) == 249_999
      assert bytes(text.(65)) - bytes(plain) == 64
      assert bytes(plain) - copy(plain) >= 2 * 64 + 1 + 12

      names = Enum.map_join(1..100, "\n", &"#{String.duplicate("v", 90)}#{&1} = #{&1}")
      short = Enum.map_join(1..100, "\n", &"v#{&1} = #{&1}")
      assert bytes(program_with(names)) - bytes(program_with(short)) > 100 * (90 + 64)
    end

    # The compiler of Elixir makes the texts that it reads outside of the term,
    # whatever their size. 2,000 texts of two to five bytes took 128,000 bytes
    # there that were not counted.
    test "has its short texts as well, when they are outside of it" do
      tiny = program_with("x = [" <> Enum.map_join(1..2_000, ", ", &~s|"t#{&1}"|) <> "]")
      assert bytes(tiny) - copy(tiny) > 2_000 * 64

      # A program that was loaded has them in its words.
      {:ok, loaded} = Ampule.Program.load(Ampule.Program.dump(tiny), Toolbox)
      assert bytes(loaded) - copy(loaded) < 1_000
      assert bytes(loaded) < bytes(tiny)
    end

    test "tells a text in the term from one outside by the words that it takes" do
      plain = plain_program()
      counted = fn text -> bytes(%{plain | file: text}) - bytes(%{plain | file: nil}) end
      pointer = copy_of(:binary.copy(<<0>>, 65))

      for size <- [1, 8, 9, 40, 41, 48, 49, 64] do
        inside = :binary.copy(<<0>>, size)
        outside = Enum.reduce(1..size, "", fn _, text -> text <> "a" end)
        assert copy_of(outside) == pointer
        assert counted.(outside) == pointer + size + 64

        # Where both take the same, a text counts as one outside.
        if copy_of(inside) == pointer do
          assert size in 41..48
          assert counted.(inside) == pointer + size + 64
        else
          assert counted.(inside) == copy_of(inside)
        end
      end

      # A text of bits that are no whole bytes is counted as well.
      assert counted.(<<0::size(1_001)>>) == pointer + 126 + 64
    end

    test "holds programs with large texts to the limit of the storage" do
      limit = 2_000_000
      Application.put_env(:ampule, :shared_bytes, limit)
      programs = for _ <- 1..20, do: program_with(~s|x = "#{String.duplicate("a", 250_000)}"|)
      for program <- programs, do: assert(Programs.share(program) == program)

      assert %{programs: stored, bytes: counted} = Programs.info()
      assert stored == 7
      assert counted in (7 * 250_000)..limit
      assert_received {:full, %{why: :bytes}}
    end
  end

  describe "a program that the storage has no room for" do
    test "is told from one that is stored, with the bytes of a copy of it" do
      Application.put_env(:ampule, :shared_programs, 0)
      program = program(40)
      assert Programs.place(program) == {:copied, program, copy(program)}
      assert Programs.share(program) == program
      assert Programs.fetch(program.id) == nil

      Application.delete_env(:ampule, :shared_programs)
      assert Programs.place(program) == {:stored, program}
      assert Programs.place(program) == {:stored, program}
      assert Programs.fetch(program.id) == program
    end

    # The runner was handed the program twice, by itself and in the run, and
    # both were copied into it.
    test "is handed to the runner once" do
      Application.put_env(:ampule, :shared_programs, 0)
      program = program(1_500)
      assert bytes(program) > 500_000

      {:ok, runner} = Runner.start(Weighed, self(), program: program, context: Toolbox.context())
      on_exit(fn -> Process.exit(runner, :kill) end)

      assert_receive {:born, ^runner, born}, @wait
      assert born > div(9 * copy(program), 10)
      assert born < div(16 * copy(program), 10)

      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      assert Runner.reply(runner, 1, "copied") == :ok
      assert_receive {:outcome, ^runner, {:done, "copied!"}}, @wait
    end

    # The copies were made first, and the limit of the worker was looked at
    # when the worker collected its garbage: with a program of 269 MB as a
    # copy the VM held 1.3 GB more for a moment, to end the run for want of
    # memory.
    test "is not copied for a run whose worker may not be as large as a copy" do
      Application.put_env(:ampule, :shared_programs, 0)
      program = program(1_500)
      memory = 200_000
      assert copy(program) > memory

      {:ok, runner} =
        Runner.start(Weighed, self(),
          program: program,
          context: Toolbox.context(),
          memory: memory
        )

      # The runner has the program without its code, and the run has no worker.
      assert_receive {:born, ^runner, born}, @wait
      assert born < 100_000
      assert_receive {:outcome, ^runner, {:error, %Ampule.Error{} = error}}, @wait
      assert error.reason == :out_of_memory

      assert error.message ==
               "the program of the run takes #{copy(program)} bytes as a copy, which is " <>
                 "more than the 200000 bytes that the process of a run may have, and the " <>
                 "storage that the runners share had no room for it"

      assert error.report.message == error.message
      refute_received {:effect, ^runner, _request}

      # Nothing of it is in the storage, least of all the program without its code.
      assert Programs.fetch(program.id) == nil
      assert Programs.stored() == []

      # A mistake in the context is still what such a run ends with. A run that
      # cannot start is handed over without the code of its program, whatever
      # the worker may take.
      for memory <- [memory, 64 * 1024 * 1024] do
        {:ok, runner} =
          Runner.start(Weighed, self(),
            program: program,
            context: %{Toolbox.context() | level: 99},
            memory: memory
          )

        assert_receive {:born, ^runner, born}, @wait
        assert born < 100_000
        assert_receive {:outcome, ^runner, {:error, %Ampule.Error{reason: :bad_context}}}, @wait
      end

      # A snapshot is refused as one that the worker had no memory to read.
      {:waiting, _request, run} = Ampule.run(program, context: Toolbox.context())
      {:ok, snapshot} = Ampule.dump(run)

      assert Runner.start(Weighed, self(), program: program, snapshot: snapshot, memory: memory) ==
               {:error, {:snapshot, :out_of_memory}}

      # With room in the storage the program is in neither process, and the
      # same run works.
      Application.delete_env(:ampule, :shared_programs)

      {:ok, runner} =
        Runner.start(Weighed, self(),
          program: program,
          context: Toolbox.context(),
          memory: memory
        )

      on_exit(fn -> Process.exit(runner, :kill) end)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
    end

    # The storage can lose a program between the start of a runner and the
    # moment that the runner says that it has a run of it. The runner looks
    # again then, with the same rule.
    test "is held to the memory of the worker by one rule, on both sides" do
      program = program(40)
      husk = Ampule.Program.without_code(program)
      {:ok, run} = Ampule.start(program, context: Toolbox.context())
      copied = {:copied, program, 500_000}

      assert {:failed, %Ampule.Error{reason: :out_of_memory} = error, ^husk} =
               Server.fitting({:run, run}, copied, 499_999)

      assert error.message =~ "takes 500000 bytes as a copy, which is more than the 499999 bytes"

      assert Server.fitting({:load, "a snapshot", program, nil, []}, copied, 499_999) ==
               {:failed, {:snapshot, :out_of_memory}, husk}

      # A copy that the worker may have, and a program that is stored, go on.
      assert Server.fitting({:run, run}, copied, 500_000) == {:run, run}
      assert Server.fitting({:run, run}, {:stored, program}, 1) == {:run, run}

      # A run that cannot start for another reason keeps its reason.
      mistake = %Ampule.Error{reason: :bad_context, message: "no", report: nil}
      failed = {:failed, mistake, husk}
      assert Server.fitting(failed, copied, 1) == failed

      # The program without its code is known as the program is, and has what
      # an answer is checked against.
      assert {husk.id, husk.hash, husk.dialect} == {program.id, program.hash, program.dialect}
      assert Ampule.door(husk) == Ampule.door(program)
      assert copy(husk) < copy_of(program.dialect) + 4_000
    end

    # In version 0.1.0 a start with this script made five copies of 244.5 MB,
    # and with 4,000 patterns the VM took 4.7 GB more for 1.8 seconds.
    test "is started without more memory than a few copies of what it is" do
      Application.put_env(:ampule, :shared_programs, 0)
      program = program_with(String.duplicate("~r/(?:[a-z]{1000}){4}/\n", 1_000))
      assert copy(program) < 1_000_000

      before = :erlang.memory(:total)
      watcher = Task.async(fn -> most(before) end)
      {runner, _monitor} = start(program)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait
      send(watcher.pid, :stop)
      assert Task.await(watcher) - before < 16_000_000
    end

    # An answer copied the program into the process that answered: 8.3 ms an
    # answer for a program of 20 MB.
    test "is not copied for an answer or an event" do
      Application.put_env(:ampule, :shared_programs, 0)
      program = program(1_500)
      {runner, _monitor} = start(program)
      assert_receive {:effect, ^runner, %Request{id: 1}}, @wait

      assert {:ok, {names, dialect} = door} = GenServer.call(runner, :door)
      assert door == Ampule.door(program)
      assert dialect == program.dialect
      assert :erts_debug.flat_size(names) < 1_000

      {:memory, before} = Process.info(self(), :memory)
      assert Runner.signal(runner, :poke, 1) == :ok
      assert_receive {:outcome, ^runner, {:done, nil}}, @wait
      {:memory, later} = Process.info(self(), :memory)
      assert later - before < div(copy(program), 2)
    end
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
