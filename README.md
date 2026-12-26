# Ampule

Ampule is an Elixir library for running scripts written by people an application does not trust.
The application defines a small language for its own domain, on top of a base language that looks
like Elixir. A script can use only what that language offers, gets exact limits on processor time
and memory, and can be stopped wherever it waits, stored, and continued later.

**Status:** design stage. Nothing is built yet. See the [design](docs/design.md) and the
[plan](docs/plan.md).

## Installation

If [available in Hex](https://hex.pm/docs/publish), the package can be installed
by adding `ampule` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:ampule, "~> 0.1.0"}
  ]
end
```

Documentation can be generated with [ExDoc](https://github.com/elixir-lang/ex_doc)
and published on [HexDocs](https://hexdocs.pm). Once published, the docs can
be found at <https://hexdocs.pm/ampule>.

