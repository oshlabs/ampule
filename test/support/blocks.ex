defmodule Ampule.Test.Blocks do
  @moduledoc ~S"""
  The dialect `Ampule.Test.Toolbox` for scripts that are made of blocks: all that
  the toolbox has, and four entries. `dialect/0` gives it.

  The module itself is a dialect with the entries alone.

  ## Examples

      iex> source = "step 2 do\n  add(@level, 2)\nend\n\nmain do\n  now()\nend"
      iex> {:ok, program} = Ampule.compile(source, Ampule.Test.Blocks.dialect())
      iex> Ampule.Program.entries(program)
      [{:step, 2}, :main]
      iex> context = Ampule.Test.Toolbox.context()
      iex> {:done, 5, _run} = Ampule.run(program, entry: {:step, 2}, context: context)
      iex> {:done, "2026-12-26", _run} = Ampule.run(program, entry: :main, context: context)

  """
  use Ampule.Dialect

  alias Ampule.Dialect
  alias Ampule.Test.Toolbox

  @doc "What a run does that is started without anything else."
  entry main()

  @doc "What happens to a call for a kind of number."
  entry route(name :: text(max: 64))

  @doc "One step of a process."
  entry step(number :: -5..5)

  @doc "What is done at a time of the day, or at a time that the script names."
  entry mode(time :: :day | :night | atom)

  @doc "The toolbox with these entries."
  @spec dialect() :: Dialect.t()
  def dialect, do: %{Toolbox.__dialect__() | entries: __dialect__().entries}
end
