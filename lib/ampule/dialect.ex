defmodule Ampule.Dialect do
  @moduledoc ~S"""
  The description of a dialect: what scripts written in it can say.

  A dialect will be declared in a module with `use Ampule.Dialect`. That part is not
  built yet. For now a dialect is this struct, and it says two things: which parts of
  the base language are switched on, and the limits of its scripts.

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

  ## Examples

      iex> dialect = %Ampule.Dialect{features: [:if, :case]}
      iex> {:error, [diagnostic]} = Ampule.compile("double = fn x -> x * 2 end", dialect)
      iex> diagnostic.message
      "fn is switched off in this dialect"

  """

  alias Ampule.Limits

  @default_features [:if, :case, :with, :pipe, :fn, :def, :import, :raise]
  @features @default_features ++ [:regex, :bits]

  defstruct features: @default_features, limits: %Limits{}

  @typedoc "A part of the base language that a dialect can switch on or off."
  @type feature :: :if | :case | :with | :pipe | :fn | :def | :import | :raise | :regex | :bits

  @typedoc "The description of a dialect."
  @type t :: %__MODULE__{features: [feature], limits: Limits.t()}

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
  def fetch!(%__MODULE__{features: features, limits: %Limits{}} = dialect)
      when is_list(features) do
    case features -- @features do
      [] ->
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
end
