ExUnit.start()

# ExUnit picks a new seed each time its configuration is read, until one is set.
# Setting it here gives the fuzz tests one seed that is the same while the test
# files load and while they run, and that ExUnit prints. "mix test --seed N"
# has set it before this file runs.
if Application.get_env(:ex_unit, :seed) == nil do
  ExUnit.configure(seed: :rand.uniform(1_000_000) - 1)
end
