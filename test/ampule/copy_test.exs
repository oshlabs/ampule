defmodule Ampule.CopyTest.Desk do
  @moduledoc false
  # A dialect with regular expressions, a command whose description is large,
  # and an effect to wait on.
  use Ampule.Dialect, enable: [:regex]

  @doc "Pretends to connect, with every option there is."
  defcommand connect(
               host :: text(max: 50),
               opts :: [
                 timeout: 1..120,
                 secure: boolean,
                 retries: 0..10,
                 proxy: text(max: 50),
                 port: 1..65_535,
                 family: :inet | :inet6,
                 keepalive: boolean,
                 label: text(max: 50)
               ]
             ) :: {:ok, text} | {:error, atom} do
    if host == "", do: {:error, :no_host}, else: {:ok, "#{host} #{length(opts)}"}
  end

  @doc "Waits for the host."
  defeffect pause() :: any

  @doc "Waits for the host, with every option there is."
  defeffect dial(
              number :: text(max: 50),
              opts :: [
                timeout: 1..120,
                secure: boolean,
                retries: 0..10,
                proxy: text(max: 50),
                port: 1..65_535,
                family: :inet | :inet6,
                keepalive: boolean,
                label: text(max: 50)
              ]
            ) :: any
end

defmodule Ampule.CopyTest.Wide do
  @moduledoc false
  # A dialect that allows the largest whole numbers that a dialect can.
  use Ampule.Dialect, limits: [integer_bits: 65_536]

  @doc "Waits for the host."
  defeffect pause() :: any
end

defmodule Ampule.CopyTest do
  @moduledoc false
  # What a host does with a program and with a run that waits is copy them: it
  # sends them to another process, starts a process with them, keeps them in a
  # table. In memory a part that is used in several places is there once. A
  # copy has it every time. The limits count what a script makes, so nothing
  # that a script can make may be small in memory and large as a copy.
  #
  # In version 0.1.0 it could. A pattern was compiled in every place of the
  # script that has it, and all of those pointed at the same sets of characters;
  # a value of the script was the compiled pattern; every call of a command held
  # the whole description of the command; and a call that was being worked out
  # held the arguments that were still to come. A script of 23 KB was a program
  # of 244 MB as a copy, and a script of 189 bytes waited with 7 GB.
  use ExUnit.Case, async: true

  import Ampule.Test.Script, only: [weight: 1, held: 1, light?: 1]

  alias Ampule.CopyTest.Desk
  alias Ampule.Program

  # A pattern of 21 bytes that compiles to 4,008 instructions, and one with 60
  # letters beyond ASCII in its set and 4,999 instructions. The sets of the
  # second took 11.8 MB in a copy of the pattern.
  @plain "~r/(?:[a-z]{1000}){4}/"
  @wide "~r/(?:[" <>
          (for(c <- 0x0391..0x03C9, c != 0x03A2, do: <<c::utf8>>)
           |> Enum.take_every(2)
           |> Enum.take(30)
           |> Enum.join()) <>
          (for(c <- 0x0410..0x044F, do: <<c::utf8>>)
           |> Enum.take_every(2)
           |> Enum.take(30)
           |> Enum.join()) <>
          "]{999}){5}/u"

  @megabyte 1_048_576

  defp compile!(source) do
    {:ok, program} = Ampule.compile(source, Desk)
    program
  end

  # What a program takes without its dialect, in memory and as a copy.
  defp program_weight(program), do: weight(%{program | dialect: nil})

  defp tables(program) do
    {_nodes, _functions, _library, _names, {patterns, commands, effects}} = Program.code(program)
    {tuple_size(patterns), tuple_size(commands), tuple_size(effects)}
  end

  describe "a program is about as large as a copy as it is in memory" do
    test "with one pattern in 1,000 places" do
      source = String.duplicate(@plain <> "\n", 1_000) <> "pause()"
      assert byte_size(source) < 24_000

      program = compile!(source)
      assert tables(program) == {1, 0, 1}

      # It was 0.1 MB in memory and 244.5 MB as a copy.
      assert {_memory, copy} = program_weight(program)
      assert copy < @megabyte
      assert light?(program)
    end

    test "with a pattern in 100 places whose set has 60 letters beyond ASCII" do
      source = String.duplicate(@wide <> "\n", 100) <> "pause()"
      assert byte_size(source) < 15_000

      program = compile!(source)
      assert tables(program) == {1, 0, 1}

      # A copy of the pattern alone was 11.8 MB, and this program 1,181 MB.
      assert {_memory, copy} = program_weight(program)
      assert copy < @megabyte
      assert light?(program)
    end

    test "with 150 patterns, each in three places" do
      source =
        Enum.map_join(1..150, "\n", fn n ->
          pattern = "~r/[a-z]{#{n}}/"
          "[#{pattern}, #{pattern}, #{pattern}]"
        end) <> "\npause()"

      program = compile!(source)
      assert tables(program) == {150, 0, 1}
      assert light?(program)
    end

    test "with 2,000 calls of one command and 2,000 of one effect" do
      opts = "timeout: 5, secure: true, retries: 2, port: 80"

      source =
        String.duplicate(~s|connect("a", #{opts})\n|, 2_000) <>
          String.duplicate(~s|dial("1", #{opts})\n|, 2_000) <> "pause()"

      assert byte_size(source) < 262_144

      program = compile!(source)
      assert tables(program) == {0, 1, 2}

      # A copy was 4.5 times what the program took in memory.
      assert {memory, copy} = program_weight(program)
      assert copy <= 1.5 * memory
      assert light?(program)
    end

    test "with plain code up to the limit of a script" do
      functions =
        Enum.map_join(1..4_000, "\n", &"def f#{&1}(a, b), do: [a + #{&1}, {b, :ok, \"#{&1}\"}]")

      source = functions <> "\n" <> Enum.map_join(1..4_000, "\n", &"f#{&1}(1, 2)")
      assert byte_size(source) in 200_000..262_144

      program = compile!(source)
      assert {memory, copy} = program_weight(program)
      assert copy <= 1.5 * memory
      assert light?(program)
    end
  end

  describe "a run that waits is small as a copy" do
    # What a copy of a waiting run takes beyond its program, in bytes.
    defp run_weight(run), do: run |> Map.put(:program, nil) |> weight() |> elem(1)

    defp waiting!(source, options \\ []) do
      assert {:waiting, _request, run} = Ampule.run(compile!(source), options)
      run
    end

    test "with one pattern 600 times in a list" do
      source = "r = " <> @wide <> "\nl = List.duplicate(r, 600)\npause()\nlength(l)"
      assert byte_size(source) < 200

      run = waiting!(source)
      {parts, words} = held(run)

      # It was 7,112 MB, and sending it ended a VM that had 6 GB.
      assert parts < 20_000
      assert words <= 16 * parts
      assert run_weight(run) < @megabyte
    end

    test "with as many patterns as a run can wait with" do
      source = "r = " <> @plain <> "\nl = List.duplicate(r, 24_000)\npause()\nlength(l)"
      run = waiting!(source)
      {parts, words} = held(run)

      assert parts in 80_000..100_000
      assert words <= 16 * parts
      assert run_weight(run) < 16 * @megabyte
    end

    test "inside 90 calls that each have 1,000 elements of a list still to come" do
      source =
        "def f(0), do: pause()\ndef f(n), do: [f(n - 1)" <>
          String.duplicate(",0", 1_000) <> "]\nf(90)"

      run = waiting!(source)
      {parts, words} = held(run)

      # Each of the calls holds the elements that it has not worked out yet,
      # and each of those is counted.
      assert parts > 90_000
      assert words <= 16 * parts
    end

    for {name, body} <- [
          {"the elements of a list", "[f(n - 1)" <> String.duplicate(",0", 1_100) <> "]"},
          {"the elements of a tuple", "{f(n - 1)" <> String.duplicate(",0", 1_100) <> "}"},
          {"the arguments of a call", "g(f(n - 1)" <> String.duplicate(",0", 1_100) <> ")"},
          {"the pieces of a text", ~S|"#{f(n - 1)}| <> String.duplicate(~S|#{0}|, 1_100) <> ~S|"|}
        ] do
      test "and cannot wait with more than the limit in #{name} that are still to come" do
        arguments = Enum.map_join(1..1_101, ",", &"a#{&1}")

        source =
          "def g(#{arguments}), do: a1\n" <>
            "def f(0), do: pause()\ndef f(n), do: " <> unquote(body) <> "\nf(100)"

        # In version 0.1.0 a frame was one part, whatever it held: with 100,000
        # elements and 9,990 calls the run waited with 15 GB as a copy.
        assert {:error, error, _run} = Ampule.run(compile!(source))
        assert error.reason == :state_too_large
      end
    end

    # A number of 32,768 bits, and a list of ranges that each have two of them.
    defp ranges(count) do
      "b = 2\n" <>
        String.duplicate("b = b * b\n", 15) <>
        "l = Enum.map(1..#{count}, fn i -> (b + i)..(b + i + 1) end)\npause()\nlength(l)"
    end

    test "with ranges of the largest numbers that a dialect can allow" do
      {:ok, program} = Ampule.compile(ranges(80), Ampule.CopyTest.Wide)
      assert {:waiting, _request, run} = Ampule.run(program)
      {parts, words} = held(run)

      # A range was four parts, whatever its numbers were: 19,000 of these were
      # 95,517 parts, 151 MB as a copy and 149 MB written out.
      assert parts in 80_000..100_000
      assert words <= 16 * parts

      assert {:ok, snapshot} = Ampule.dump(run)
      assert byte_size(snapshot) < 8 * parts
      assert Ampule.load(snapshot, program) == {:ok, run}

      {:ok, program} = Ampule.compile(ranges(120), Ampule.CopyTest.Wide)
      assert {:error, error, _run} = Ampule.run(program)
      assert error.reason == :state_too_large
    end

    test "and can be sent to another process" do
      source = "r = " <> @wide <> "\nl = List.duplicate(r, 5_000)\npause()\nlength(l)"
      run = waiting!(source)
      test = self()

      receiver =
        spawn(fn ->
          receive do
            {:run, run} ->
              {:memory, bytes} = Process.info(self(), :memory)
              send(test, {:held, bytes, Ampule.resume(run, nil)})
          end
        end)

      send(receiver, {:run, run})

      # It was 59 GB as a copy.
      assert_receive {:held, bytes, {:done, 5_000, _run}}, 5_000
      assert bytes < 8 * @megabyte
    end
  end
end
