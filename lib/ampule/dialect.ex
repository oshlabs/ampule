defmodule Ampule.Dialect do
  @moduledoc ~S"""
  The description of a dialect: what scripts written in it can say.

  A dialect will be declared in a module with `use Ampule.Dialect`. That part is not
  built yet. For now a dialect is this struct, and it says three things: which parts
  of the base language are switched on, the limits of its scripts, and its vocabulary.

  `%Ampule.Dialect{}` with nothing changed is the bare language with every feature
  that is on by default.

  ## Features

  | Feature | Constructs | By default |
  |---|---|---|
  | `:if` | `if` | on |
  | `:case` | `case` | on |
  | `:with` | `with` | on |
  | `:pipe` | `\|>` | on |
  | `:fn` | `fn` | on |
  | `:def` | `def` and `defp` | on |
  | `:import` | script modules | on |
  | `:raise` | `raise` | on |
  | `:regex` | `~r` and `=~` | off |
  | `:bits` | `<<value::size(n)>>` | off |

  Values, variables, `=` and the operators are always there. Of the features in the
  table, `:with`, `:import`, `:raise`, `:regex` and `:bits` have nothing behind them yet.

  A dialect without `:fn` and `:def` has no way to repeat anything, so every script
  in it ends.

  ## Vocabulary

  The vocabulary is the list of the atoms that the host code of a dialect uses. A name
  in it is the Elixir atom inside a script and when it comes out of one. Any other
  name is a script atom, which the host sees as an `Ampule.Symbol`. Every vocabulary
  has `nil`, `true`, `false`, `:ok` and `:error`, so those are not listed.

      iex> dialect = %Ampule.Dialect{vocabulary: [:busy]}
      iex> {:ok, program} = Ampule.compile("[:busy, :ok, :later]", dialect)
      iex> {:done, value, _run} = Ampule.run(program)
      iex> value
      [:busy, :ok, %Ampule.Symbol{name: "later"}]

  ## Examples

      iex> dialect = %Ampule.Dialect{features: [:if, :case]}
      iex> {:error, [diagnostic]} = Ampule.compile("double = fn x -> x * 2 end", dialect)
      iex> diagnostic.message
      "fn is switched off in this dialect"

  """

  alias Ampule.Limits

  @default_features [:if, :case, :with, :pipe, :fn, :def, :import, :raise]
  @features @default_features ++ [:regex, :bits]

  @base_vocabulary [nil, true, false, :ok, :error]

  defstruct features: @default_features, limits: %Limits{}, vocabulary: []

  @typedoc "A part of the base language that a dialect can switch on or off."
  @type feature :: :if | :case | :with | :pipe | :fn | :def | :import | :raise | :regex | :bits

  @typedoc "The description of a dialect."
  @type t :: %__MODULE__{features: [feature], limits: Limits.t(), vocabulary: [atom]}

  @doc ~S"""
  Every feature there is, in the order of the table above.

  ## Examples

      iex> Ampule.Dialect.features()
      [:if, :case, :with, :pipe, :fn, :def, :import, :raise, :regex, :bits]

  """
  @spec features() :: [feature, ...]
  def features, do: @features

  @doc false
  # The description behind what Ampule.compile/3 is given: a description, or a module
  # that has one.
  @spec fetch!(module | t) :: t
  def fetch!(%__MODULE__{features: features, limits: %Limits{}, vocabulary: vocabulary} = dialect)
      when is_list(features) and is_list(vocabulary) do
    case features -- @features do
      [] ->
        vocabulary!(vocabulary)
        dialect

      [unknown | _] ->
        raise ArgumentError,
              "#{inspect(unknown)} is not a feature. The features are " <>
                Enum.map_join(@features, ", ", &inspect/1)
    end
  end

  def fetch!(module) when is_atom(module) and not is_nil(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__dialect__, 0) do
      fetch!(module.__dialect__())
    else
      raise ArgumentError, "#{inspect(module)} is not a dialect: it has no __dialect__/0"
    end
  end

  def fetch!(other) do
    raise ArgumentError,
          "a dialect is a module that uses Ampule.Dialect or an %Ampule.Dialect{}, got: #{inspect(other)}"
  end

  # :__struct__ is the one atom that no vocabulary can have. With it, a script
  # could write a map that the host takes for a struct.
  defp vocabulary!(vocabulary) do
    case Enum.find(vocabulary, &(not is_atom(&1) or &1 == :__struct__)) do
      nil ->
        :ok

      :__struct__ ->
        raise ArgumentError, "the atom :__struct__ cannot be in a vocabulary"

      other ->
        raise ArgumentError, "a vocabulary is a list of atoms, got: #{inspect(other)}"
    end
  end

  @doc false
  # The vocabulary by name: the Elixir atom for every name that has one in this
  # dialect.
  @spec names(t) :: %{String.t() => atom}
  def names(%__MODULE__{vocabulary: vocabulary}),
    do: Map.new(@base_vocabulary ++ vocabulary, &{Atom.to_string(&1), &1})
end
