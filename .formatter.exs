# Used by "mix format"

# The declarations of a dialect read best without parentheses. An application gets
# them with import_deps: [:ampule] in its own .formatter.exs.
locals_without_parens = [
  defcommand: 2,
  defcommand: 3,
  defeffect: 1,
  defeffect: 2,
  context: 1,
  vocabulary: 1
]

[
  import_deps: [:stream_data],
  inputs: [
    "{mix,.formatter,.credo,.dialyzer_ignore}.exs",
    "{config,lib,test,bench}/**/*.{ex,exs}"
  ],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
