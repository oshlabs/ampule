defmodule Ampule.TwoMachinesTest do
  @moduledoc false
  # A run that waits holds nothing of the Erlang VM it runs in: no process, no
  # reference, no function of the host. So it can be stored by one VM and
  # finished by another, on another day or another machine.
  #
  # This test does that. It parks a flow of documents at a review, writes the
  # program and the run to files, and starts a second Erlang VM, which is given
  # nothing but the files. The script that the second VM runs is
  # test/support/finish_flow.exs.
  use ExUnit.Case, async: true

  alias Ampule.Program
  alias Ampule.Request
  alias Ampule.Test.Documents
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  doctest Ampule.Test.Documents

  @moduletag :tmp_dir

  @key "a key that only the host has"

  @flow ~S"""
  def tell(message) do
    notify(@document.owner, "#{@document.title} #{message}")
  end

  case preflight(@document) do
    [] ->
      group = if pages_of(@document) > 100, do: "senior editors", else: "editors"

      case review(@document, group) do
        {:approved, by} ->
          tell("was approved by #{by}")
          {:published, by}

        {:rejected, why} ->
          tell("was rejected: #{why}")
          {:returned, why}
      end

    [first | _more] ->
      tell("cannot be printed: #{first}")
      {:returned, first}
  end
  """

  # The flow up to the review. The tool outside finds nothing.
  defp parked do
    {:ok, program} = Ampule.compile(@flow, Documents, file: "flow.amp")

    outcome =
      program
      |> Ampule.run(context: %{document: Documents.document()})
      |> Ampule.drive(fn
        %Request{effect: :preflight} -> {:reply, []}
        %Request{effect: :review} -> :park
      end)

    {program, outcome}
  end

  test "the flow parks at the review" do
    {_program, outcome} = parked()

    assert {:waiting, %Request{id: 2, effect: :review, savepoint: true} = request, run} = outcome
    assert [%{title: "The plan", pages: 12, owner: "ada@example.com"}, "editors"] = request.args
    assert run.effects == %{preflight: 1, review: 1}
  end

  test "the flow takes its other ways as well" do
    {:ok, program} = Ampule.compile(@flow, Documents)
    start = fn -> Ampule.run(program, context: %{document: Documents.document()}) end

    answers = fn review ->
      fn
        %Request{effect: :preflight, args: [_document, "print"]} -> {:reply, []}
        %Request{effect: :review} -> {:reply, review}
        %Request{effect: :notify} -> {:reply, :ok}
      end
    end

    assert {:done, {:published, "bob"}, _run} =
             Ampule.drive(start.(), answers.({:approved, "bob"}))

    assert {:done, {:returned, "too long"}, _run} =
             Ampule.drive(start.(), answers.({:rejected, "too long"}))

    assert {:waiting, %Request{effect: :notify, args: [_owner, message]}, run} =
             Ampule.drive(start.(), fn
               %Request{effect: :preflight} -> {:reply, ["no bleed", "low resolution"]}
               %Request{effect: :notify} -> :park
             end)

    assert message == "The plan cannot be printed: no bleed"
    assert {:done, {:returned, "no bleed"}, _run} = Ampule.resume(run, :ok)
  end

  test "a run that is parked at a review is stored, and finishes in a second Erlang VM", %{
    tmp_dir: directory
  } do
    {program, {:waiting, _request, run}} = parked()

    {:ok, snapshot} = Ampule.dump(run, sign: @key)
    File.write!(Path.join(directory, "flow.program"), Program.dump(program))
    File.write!(Path.join(directory, "run.snapshot"), snapshot)

    # What the second VM is expected to say is worked out here, from the run
    # that this VM still has.
    {:waiting, _request, here} = Ampule.resume(run, {:approved, "bob"})
    {:done, {:published, "bob"}, here} = Ampule.resume(here, :ok)

    {output, status} =
      System.cmd(
        System.find_executable("elixir"),
        [
          "-pa",
          Path.join(:code.lib_dir(:ampule), "ebin"),
          Path.expand("../support/finish_flow.exs", __DIR__),
          directory,
          @key
        ],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert ["vm: " <> other_vm | lines] = String.split(output, "\n", trim: true)
    assert other_vm != System.pid()

    assert lines == [
             ~S|a cut program: {:error, {:damaged, "it cannot be decoded"}}|,
             ~S|a cut snapshot: {:error, {:damaged, "it cannot be decoded"}}|,
             "a cut snapshot, verified: {:error, :bad_signature}",
             "another key: {:error, :bad_signature}",
             ~S|waits for: 2 review [%{owner: "ada@example.com", pages: 12, title: "The plan"}, "editors"]|,
             "waiting for the host to answer review/2",
             "    flow.amp:9:10: in the main flow",
             ~S|    variables there: group = "editors"|,
             ~S|asks for: 3 notify ["ada@example.com", "The plan was approved by bob"]|,
             ~S|result: {:published, "bob"}|,
             "steps: #{here.steps}"
           ]

    assert byte_size(snapshot) < 500
  end

  # The script of section 4.2 of the design document.
  @dialplan ~S"""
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

  test "a call that rings is stored, and the caller hangs up in a second Erlang VM", %{
    tmp_dir: directory
  } do
    {:ok, program} = Ampule.compile(@dialplan, MyPBX.Dialplan, file: "dialplan.amp")
    context = %{caller: "+31611111111", destination: "+31201234567"}
    alice = %SIP.URI{user: "alice", host: "example.com"}

    {:waiting, %Request{effect: :lookup}, run} =
      Ampule.run(program, entry: {:route, "internal"}, context: context)

    {:waiting, %Request{effect: :ring}, run} = Ampule.resume(run, alice)

    {:ok, snapshot} = Ampule.dump(run)
    File.write!(Path.join(directory, "dialplan.program"), Program.dump(program))
    File.write!(Path.join(directory, "ringing.snapshot"), snapshot)

    # What the second VM is expected to say is worked out here, from the run
    # that this VM still has.
    {:waiting, _request, here} = Ampule.signal(run, :hangup, :caller_left)
    {:done, :ok, done} = Ampule.resume(here, :ok)

    {output, status} =
      System.cmd(
        System.find_executable("elixir"),
        [
          "-pa",
          Path.join(:code.lib_dir(:ampule), "ebin"),
          Path.expand("../support/hang_up.exs", __DIR__),
          directory
        ],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert ["vm: " <> other_vm | lines] = String.split(output, "\n", trim: true)
    assert other_vm != System.pid()

    assert lines == [
             ~S|blocks: [route: "internal"]|,
             "waits for: 2 ring",
             "refused: bad_event, the host sent the event :hangup with a value " <>
               "that is not what the dialect declares",
             ~S|asks for: 3 log ["call from +31611111111 ended: caller_left"]|,
             "waiting for the host to answer log/1",
             "    dialplan.amp:15:3: in the handler on :hangup",
             "    which handles an event that arrived",
             ~S|    while the script was waiting at dialplan.amp:7, in route "internal"|,
             "    variables there: cause = :caller_left",
             "result: :ok",
             "steps: #{done.steps}"
           ]

    # The run that the second VM stored inside the handler comes back, and is
    # the run that this VM has at the same place.
    handling = File.read!(Path.join(directory, "handling.snapshot"))
    assert {:ok, there} = Ampule.load(handling, program)
    assert there == here
    assert {:ok, handling} == Ampule.dump(here)
    assert {:done, :ok, ^done} = Ampule.resume(there, :ok)
    assert byte_size(handling) < 400
  end

  # A script with every kind of work that a run can be in the middle of.
  @busy ~S"""
  def total(list, sum) do
    case list do
      [] -> sum
      [first | rest] -> total(rest, sum + first)
    end
  end

  def label_of(user) do
    name = user.name
    label = if user.age >= 18 and not (name == ""), do: "adult", else: "minor"
    "#{name} (#{label}) #{-user.age}"
  end

  scale = 3
  triple = fn n -> n * scale end
  twice = fn f, n -> f.(f.(n)) end
  user = %{name: ask("name?"), age: pick(20, 40)}
  older = %{user | age: user.age + 1}
  numbers = [triple.(1), add(2, 3) | [total([4, 5, 6], 0)]]
  {first, _rest} = {numbers, :gold}
  flag = (@level > 2 or false) && (nil || true)
  notify(@user, label_of(older))
  checkpoint()
  {first, flag, half(3.0), twice.(triple, 1), 1_000_000_000_000 * 1_000_000_000_000, @tags, older}
  """

  # The run, stopped after every step and at every request, and stored at each
  # stop.
  defp stops(program) do
    first = Ampule.run(program, steps: 1, context: Toolbox.context())

    first
    |> Stream.unfold(fn
      {:paused, :slice, run} = stop ->
        {stop, Ampule.continue(run, steps: 1)}

      {:waiting, request, run} = stop ->
        {stop, Ampule.resume(run, Host.answer(request), steps: 1)}

      {:done, _result, _run} = done ->
        {done, nil}

      nil ->
        nil
    end)
    |> Enum.to_list()
  end

  test "a run that was stored at any of its stops loads in an Erlang VM that has run nothing", %{
    tmp_dir: directory
  } do
    {:ok, program} = Ampule.compile(@busy, Toolbox, file: "busy.amp")
    {stops, [{:done, result, done}]} = Enum.split(stops(program), -1)
    snapshots = for {_kind, _what, run} <- stops, do: elem({:ok, _} = Ampule.dump(run), 1)

    assert length(snapshots) > 150
    assert Enum.count(stops, &match?({:waiting, _request, _run}, &1)) == 4

    File.write!(Path.join(directory, "stops.program"), Program.dump(program))
    File.write!(Path.join(directory, "stops.snapshots"), :erlang.term_to_binary(snapshots))

    {output, status} =
      System.cmd(
        System.find_executable("elixir"),
        [
          "-pa",
          Path.join(:code.lib_dir(:ampule), "ebin"),
          Path.expand("../support/load_stops.exs", __DIR__),
          directory
        ],
        stderr_to_stdout: true
      )

    assert status == 0, output

    shown = inspect(result, custom_options: [sort_maps: true])

    assert String.split(output, "\n", trim: true) == [
             "loaded: #{length(snapshots)} of #{length(snapshots)}",
             "refused: []",
             "the interpreter was in use: false",
             "from the first stop: #{shown} after #{done.steps} steps",
             "from the last stop: #{shown} after #{done.steps} steps"
           ]
  end
end
