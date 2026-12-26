# Run by Ampule.TwoMachinesTest in an Erlang VM of its own, which has compiled
# no script and run none.
#
# It is given a directory with a stored program and with a run of it that was
# stored at each of its stops. It loads them all before it runs anything, and
# then finishes the run from the first stop and from the last.

[directory] = System.argv()

alias Ampule.Test.Host
alias Ampule.Test.Toolbox

{:ok, program} = Ampule.Program.load(File.read!(Path.join(directory, "stops.program")), Toolbox)

snapshots =
  directory
  |> Path.join("stops.snapshots")
  |> File.read!()
  |> :erlang.binary_to_term([:safe])

loaded = Enum.map(snapshots, &Ampule.load(&1, program))
runs = for {:ok, run} <- loaded, do: run
refused = for {:error, reason} <- loaded, uniq: true, do: reason

IO.puts("loaded: #{length(runs)} of #{length(snapshots)}")
IO.puts("refused: #{inspect(refused, limit: 10, printable_limit: 200)}")
IO.puts("the interpreter was in use: #{:code.is_loaded(Ampule.Machine) != false}")

go_on = fn
  %Ampule.Run{status: :waiting} = run -> Ampule.resume(run, Host.answer(run.request))
  %Ampule.Run{status: :paused} = run -> Ampule.continue(run)
end

show = &inspect(&1, custom_options: [sort_maps: true])

for {name, run} <- [first: List.first(runs), last: List.last(runs)] do
  {:done, result, done} = Host.drive(go_on.(run))
  IO.puts("from the #{name} stop: #{show.(result)} after #{done.steps} steps")
end
