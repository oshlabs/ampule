# Run by Ampule.TwoMachinesTest in an Erlang VM of its own, which is started
# after the run was stored and knows nothing of the VM that stored it.
#
# It is given the directory with the stored program and the stored run of a
# call that rings. The caller hangs up here: the event is sent to the run, the
# handler of the script takes the run over, and the run is stored again as it
# waits inside the handler. It prints what it did, a line for each step.

[directory] = System.argv()

stored_program = File.read!(Path.join(directory, "dialplan.program"))
snapshot = File.read!(Path.join(directory, "ringing.snapshot"))

IO.puts("vm: #{System.pid()}")

{:ok, program} = Ampule.Program.load(stored_program, MyPBX.Dialplan)
{:ok, run} = Ampule.load(snapshot, program)

IO.puts("blocks: #{inspect(Ampule.Program.entries(program))}")
IO.puts("waits for: #{run.request.id} #{run.request.effect}")

# What the event does not take ends a run. This run is left as it is.
{:error, error, _run} = Ampule.signal(run, :hangup, "a text")
IO.puts("refused: #{error.reason}, #{error.message}")

{:waiting, request, run} = Ampule.signal(run, :hangup, :caller_left)

IO.puts("asks for: #{request.id} #{request.effect} #{inspect(request.args)}")
IO.puts(Ampule.Report.format(Ampule.where(run)))

{:ok, handling} = Ampule.dump(run)
File.write!(Path.join(directory, "handling.snapshot"), handling)

{:done, result, run} = Ampule.resume(run, :ok)

IO.puts("result: #{inspect(result)}")
IO.puts("steps: #{run.steps}")
