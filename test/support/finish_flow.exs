# Run by Ampule.TwoMachinesTest in an Erlang VM of its own, which is started
# after the run was stored and knows nothing of the VM that stored it.
#
# It is given the directory with the stored program and the stored run, and the
# key that the run was signed with. It loads both, answers the review, finishes
# the run, and prints what it did, a line for each step.

[directory, key] = System.argv()

stored_program = File.read!(Path.join(directory, "flow.program"))
snapshot = File.read!(Path.join(directory, "run.snapshot"))

IO.puts("vm: #{System.pid()}")

# What is damaged is refused, with a reason and without an exception.
cut = binary_part(snapshot, 0, byte_size(snapshot) - 1)

IO.puts(
  "a cut program: #{inspect(Ampule.Program.load(binary_part(stored_program, 0, 60), Ampule.Test.Documents))}"
)

{:ok, program} = Ampule.Program.load(stored_program, Ampule.Test.Documents)

IO.puts("a cut snapshot: #{inspect(Ampule.load(cut, program))}")
IO.puts("a cut snapshot, verified: #{inspect(Ampule.load(cut, program, verify: key))}")
IO.puts("another key: #{inspect(Ampule.load(snapshot, program, verify: key <> "?"))}")

{:ok, run} = Ampule.load(snapshot, program, verify: key)

# The keys of a map are printed in an order that differs from one VM to the
# next, unless they are sorted.
show = &inspect(&1, custom_options: [sort_maps: true])

IO.puts("waits for: #{run.request.id} #{run.request.effect} #{show.(run.request.args)}")
IO.puts(Ampule.Report.format(Ampule.where(run)))

{:waiting, request, run} = Ampule.resume(run, {:approved, "bob"})

IO.puts("asks for: #{request.id} #{request.effect} #{show.(request.args)}")

{:done, result, run} = Ampule.resume(run, :ok)

IO.puts("result: #{inspect(result)}")
IO.puts("steps: #{run.steps}")
