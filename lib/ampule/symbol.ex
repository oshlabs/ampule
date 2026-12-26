defmodule Ampule.Symbol do
  @moduledoc ~S"""
  A script atom, as host code sees it.

  A script author writes atoms wherever Elixir has them: `:ringing`, `%{tries: 0}`,
  `[timeout: 20]`. Inside Ampule every such name is kept in one of two forms.

  - A name in the vocabulary of the dialect is the Elixir atom of that name. The
    vocabulary always has `nil`, `true`, `false`, `:ok` and `:error`, and a dialect
    adds the atoms that its host code uses.
  - Any other name is a script atom: a piece of plain data that holds the name as
    text. It is garbage-collected like a text. It never enters the atom table of the
    VM, so a script cannot fill that table, whatever names it makes up.

  A script cannot tell the two forms apart. Host code is handed the Elixir atom for a
  name in the vocabulary, and this struct for any other name:

      iex> {:ok, program} = Ampule.compile("{:ok, :ringing}", %Ampule.Dialect{})
      iex> {:done, value, _run} = Ampule.run(program)
      iex> value
      {:ok, %Ampule.Symbol{name: "ringing"}}

  A dialect that has the name in its vocabulary gets the atom:

      iex> dialect = %Ampule.Dialect{vocabulary: [:ringing]}
      iex> {:ok, program} = Ampule.compile("{:ok, :ringing}", dialect)
      iex> {:done, value, _run} = Ampule.run(program)
      iex> value
      {:ok, :ringing}

  As text, a script atom is its name:

      iex> to_string(%Ampule.Symbol{name: "ringing"})
      "ringing"

  """

  @enforce_keys [:name]
  defstruct [:name]

  @typedoc "A script atom: its name, as text of at most 255 characters."
  @type t :: %__MODULE__{name: String.t()}

  @doc false
  # Whether a text can be the name of a script atom: what Elixir accepts as the
  # name of an atom.
  @spec name?(term) :: boolean
  def name?(name) when is_binary(name) and byte_size(name) <= 1020,
    do: String.valid?(name) and characters(name, 0) <= 255

  def name?(_other), do: false

  defp characters(<<_character::utf8, rest::binary>>, count), do: characters(rest, count + 1)
  defp characters(<<>>, count), do: count
end

defimpl String.Chars, for: Ampule.Symbol do
  @spec to_string(Ampule.Symbol.t()) :: String.t()
  def to_string(%{name: name}) when is_binary(name), do: name
end
