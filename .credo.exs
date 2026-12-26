# Credo's default checks in strict mode, on every Elixir file of the project, plus
# two checks that follow from what Ampule promises.
%{
  configs: [
    %{
      name: "default",
      strict: true,
      files: %{
        included: ["lib/", "test/", "bench/", "mix.exs"],
        excluded: []
      },
      checks: %{
        extra: [
          # Every public function has a spec.
          {Credo.Check.Readability.Specs, []},
          # No atom is ever made from text: a script must not be able to fill the
          # atom table of the VM.
          {Credo.Check.Warning.UnsafeToAtom, []}
        ]
      }
    }
  ]
}
