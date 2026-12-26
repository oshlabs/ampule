defmodule Ampule.DialplanTest do
  @moduledoc false
  # Section 4 of the design document, from its start to its end: the dialect of
  # 4.1 is MyPBX.Dialplan, the script is that of 4.2, and the calls of the host
  # are those of 4.3 to 4.5, as they stand there.
  use ExUnit.Case, async: true

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Report

  @source ~S"""
  route "internal" do
    case lookup(national(@destination)) do
      nil ->
        reject :unallocated_number

      uri ->
        case ring(uri, timeout: 20) do
          :answered -> bridge(uri)
          _ -> voicemail uri.user
        end
    end
  end

  on :hangup, cause do
    log "call from #{@caller} ended: #{cause}"
  end
  """

  # 4.3, up to the place where the phone rings.
  defp ringing do
    {:ok, program} = Ampule.compile(@source, MyPBX.Dialplan, file: "dialplan.amp")

    {:waiting, %Ampule.Request{effect: :lookup, args: ["0201234567"]}, run} =
      Ampule.run(program,
        entry: {:route, "internal"},
        context: %{caller: "+31611111111", destination: "+31201234567"}
      )

    alice = %SIP.URI{user: "alice", host: "example.com"}

    {:waiting, %Ampule.Request{effect: :ring, args: [^alice, [timeout: 20]]}, run} =
      Ampule.resume(run, alice)

    {program, run}
  end

  test "4.1: the dialect is what the module declares" do
    dialect = MyPBX.Dialplan.__dialect__()

    assert dialect.context == [caller: {:text, nil}, destination: {:text, nil}]
    assert [%{name: :route, key: {:name, {:text, nil}}}] = dialect.entries
    assert [%{name: :hangup, value: {:cause, :atom}, doc: "The caller hung up."}] = dialect.events
    assert Enum.map(dialect.effects, & &1.name) == ~w(lookup ring bridge voicemail reject log)a
    assert Enum.map(dialect.commands, & &1.name) == [:national]
    assert Dialect.reference(MyPBX.Dialplan) =~ "### `route name do ... end`"
  end

  test "4.2: a script can say what the dialect has, and nothing else" do
    assert {:ok, _program} = Ampule.compile(@source, MyPBX.Dialplan)

    source = String.replace(@source, "reject :unallocated_number", ~S|File.read!("/etc/passwd")|)
    assert {:error, [diagnostic]} = Ampule.compile(source, MyPBX.Dialplan, file: "dialplan.amp")
    assert diagnostic.message == "module File is not available"
    assert Diagnostic.format(diagnostic) =~ "dialplan.amp:4:12"
  end

  test "4.3: a run goes on until it needs the host" do
    {_program, run} = ringing()

    assert run.status == :waiting

    assert Report.format(Ampule.where(run), source: @source) <> "\n" == ~S"""
           waiting for the host to answer ring/2
               dialplan.amp:7:12: in route "internal"
                 |
               7 |       case ring(uri, timeout: 20) do
                 |            ^
               variables there: uri = %SIP.URI{scheme: :sip, user: "alice", host: "example.com", port: 5060, ...}
           """
  end

  test "4.4: a run is stored and continued" do
    {program, run} = ringing()

    {:ok, snapshot} = Ampule.dump(run)
    # The host writes the binary to its database. The process, or the node, may stop now.

    {:ok, run} = Ampule.load(snapshot, program)
    {:waiting, %Ampule.Request{effect: :bridge}, run} = Ampule.resume(run, :answered)
    {:done, :ok, _run} = Ampule.resume(run, :ok)

    # The run holds a URI, with its parameters in a struct of their own.
    assert byte_size(snapshot) < 1_000
  end

  test "4.4: the stored program runs the stored run" do
    {program, run} = ringing()
    {:ok, snapshot} = Ampule.dump(run)

    {:ok, loaded} = Ampule.Program.load(Ampule.Program.dump(program), MyPBX.Dialplan)
    assert loaded.hash == program.hash
    assert Ampule.Program.entries(loaded) == [route: "internal"]

    {:ok, run} = Ampule.load(snapshot, loaded)

    {:waiting, %Ampule.Request{effect: :voicemail, args: ["alice"]}, run} =
      Ampule.resume(run, :no_answer)

    {:done, :ok, _run} = Ampule.resume(run, :ok)
  end

  test "4.5: an event takes the run over" do
    {program, run} = ringing()

    {:waiting, %Ampule.Request{effect: :log, args: ["call from +31611111111 ended: caller_left"]},
     run} =
      Ampule.signal(run, :hangup, :caller_left)

    assert Report.format(Ampule.where(run), source: @source) <> "\n" == ~S"""
           waiting for the host to answer log/1
               dialplan.amp:15:3: in the handler on :hangup
                  |
               15 |   log "call from #{@caller} ended: #{cause}"
                  |   ^
               which handles an event that arrived
               while the script was waiting at dialplan.amp:7, in route "internal"
               variables there: cause = :caller_left
           """

    # The run is stored and continued inside the handler as well, and the rest
    # of the route block never runs: the run ends with what the handler gives.
    {:ok, snapshot} = Ampule.dump(run)
    {:ok, loaded} = Ampule.load(snapshot, program)
    assert loaded == run
    assert {:done, :ok, run} = Ampule.resume(loaded, :ok)
    assert run.effects == %{lookup: 1, ring: 1, log: 1}
  end

  test "the other endings of the script" do
    {:ok, program} = Ampule.compile(@source, MyPBX.Dialplan)
    context = %{caller: "+31611111111", destination: "0201234567"}

    {:waiting, %{effect: :lookup, args: ["0201234567"]}, run} =
      Ampule.run(program, entry: {:route, "internal"}, context: context)

    assert {:waiting, %{effect: :reject, args: [:unallocated_number]}, rejecting} =
             Ampule.resume(run, nil)

    assert {:done, :ok, _run} = Ampule.resume(rejecting, :ok)

    # A hangup before anybody was found: the handler runs all the same.
    assert {:waiting, %{effect: :log, args: ["call from +31611111111 ended: gave_up"]}, _run} =
             Ampule.signal(run, :hangup, :gave_up)
  end
end
