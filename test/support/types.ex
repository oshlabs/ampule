defmodule Ampule.Test.Types do
  @moduledoc ~S"""
  Types of a signature for property tests: a generator of types, generators of values
  for a type, and a second check of a value against a type.

  `fits?/2` was written apart from the check of the library, in another way, so that a
  slip in one of them shows as a difference between the two.

  ## Examples

      iex> Ampule.Test.Types.fits?({:list, {:integer, 0, 9}}, [1, 2, 3])
      true

      iex> Ampule.Test.Types.fits?({:list, {:integer, 0, 9}}, [1, 20, 3])
      false

  """

  import StreamData

  alias Ampule.Symbol

  @names [:timeout, :retry, :name, :mode]
  @atoms [:busy, :ringing, :ok, nil, true, false]

  @doc """
  A type, in the form that the declarations of a dialect give it.

  ## Examples

      iex> types = Ampule.Test.Generators.sample(Ampule.Test.Types.type(), 100, 1)
      iex> Enum.all?(types, &Ampule.Type.valid?/1)
      true

  """
  @spec type() :: StreamData.t(Ampule.Dialect.type())
  def type do
    leaf =
      frequency([
        {2, constant(:any)},
        {1, constant(:integer)},
        {4,
         map(tuple({integer(-20..20), integer(0..30)}), fn {low, more} ->
           {:integer, low, low + more}
         end)},
        {2, constant(:float)},
        {2, constant(:boolean)},
        {2, constant(:atom)},
        {4, map(member_of(@atoms), &{:literal, &1})},
        {2, constant({:text, nil})},
        {2, map(integer(1..12), &{:text, &1})},
        {1, constant(:map)}
      ])

    leaf
    |> tree(fn inner ->
      frequency([
        {3, map(inner, &list/1)},
        {2, map(named(inner), &{:options, &1})},
        {3, map(list_of(inner, max_length: 3), &{:tuple, &1})},
        {2, map(named(inner), &{:map, &1})},
        {3, map(list_of(inner, min_length: 2, max_length: 3), &union/1)}
      ])
    end)
    |> scale(&min(&1, 30))
  end

  defp named(inner) do
    bind(list_of(member_of(@names), min_length: 1, max_length: 3), fn names ->
      names = Enum.uniq(names)
      map(list_of(inner, length: length(names)), &Enum.zip(names, &1))
    end)
  end

  # Elixir reads [{:busy, any}] and [busy: any] as the same text, and the library
  # reads both as options. So a list of pairs that start with a name is no type
  # that a declaration can give.
  defp list({:tuple, [{:literal, name}, type]}), do: {:options, [{name, type}]}
  defp list(type), do: {:list, type}

  # As the library has it: no union inside a union, and no type twice.
  defp union(types) do
    flat =
      types
      |> Enum.flat_map(fn
        {:union, inner} -> inner
        type -> [type]
      end)
      |> Enum.uniq()

    case flat do
      [one] -> one
      several -> {:union, several}
    end
  end

  @doc """
  A value that is of the type, in the form a script holds it in.

  ## Examples

      iex> values = Ampule.Test.Generators.sample(Ampule.Test.Types.fitting({:integer, 3, 5}), 20, 1)
      iex> Enum.all?(values, &(&1 in 3..5))
      true

  """
  @spec fitting(Ampule.Dialect.type()) :: StreamData.t(term)
  def fitting(:any), do: value()
  def fitting(:integer), do: integer()
  def fitting({:integer, low, high}), do: integer(low..high)
  def fitting(:float), do: float()
  def fitting(:boolean), do: boolean()
  def fitting(:atom), do: one_of([member_of(@atoms), constant(%Symbol{name: "made_up"})])
  def fitting({:literal, atom}), do: constant(atom)
  def fitting({:text, nil}), do: string(:printable, max_length: 20)
  def fitting({:text, max}), do: map(binary(max_length: max), & &1)
  def fitting({:list, type}), do: list_of(fitting(type), max_length: 4)
  def fitting({:tuple, types}), do: map(fixed_list(Enum.map(types, &fitting/1)), &List.to_tuple/1)
  def fitting(:map), do: map(list_of(tuple({key(), value()}), max_length: 3), &Map.new/1)
  def fitting({:union, types}), do: one_of(Enum.map(types, &fitting/1))

  def fitting({:options, pairs}) do
    bind(list_of(member_of(pairs), max_length: length(pairs)), fn chosen ->
      chosen = Enum.uniq_by(chosen, &elem(&1, 0))
      fixed_list(for {name, type} <- chosen, do: map(fitting(type), &{name, &1}))
    end)
  end

  def fitting({:map, fields}) do
    needed = fixed_list(for {name, type} <- fields, do: map(fitting(type), &{name, &1}))

    map(tuple({needed, list_of(tuple({key(), value()}), max_length: 2)}), fn {needed, more} ->
      Map.merge(Map.new(more), Map.new(needed))
    end)
  end

  @doc """
  A value of any kind that a script can hold, small, and without a function.

  ## Examples

      iex> values = Ampule.Test.Generators.sample(Ampule.Test.Types.value(), 200, 1)
      iex> Enum.any?(values, &is_list/1) and Enum.any?(values, &is_binary/1)
      true

  """
  @spec value() :: StreamData.t(term)
  def value do
    leaf =
      frequency([
        {5, integer(-30..60)},
        {2, float()},
        {4, string(:alphanumeric, max_length: 14)},
        {5, member_of(@atoms)},
        {2, map(member_of(["busy", "made_up", "timeout"]), &%Symbol{name: &1})},
        {1, constant([])}
      ])

    leaf
    |> tree(fn inner ->
      frequency([
        {3, list_of(inner, max_length: 3)},
        {3, map(list_of(inner, max_length: 3), &List.to_tuple/1)},
        {2, list_of(tuple({member_of(@names ++ [:other]), inner}), max_length: 3)},
        {2, map(list_of(tuple({key(), inner}), max_length: 3), &Map.new/1)}
      ])
    end)
    |> scale(&min(&1, 30))
  end

  defp key do
    one_of([
      member_of(@names),
      member_of(["name", "k"]),
      integer(0..3),
      constant(%Symbol{name: "made_up"})
    ])
  end

  @doc """
  Whether a value of a script is of a type: the second opinion.

  ## Examples

      iex> Ampule.Test.Types.fits?({:options, [retry: {:integer, 0, 5}]}, retry: 3)
      true

      iex> Ampule.Test.Types.fits?({:options, [retry: {:integer, 0, 5}]}, retry: 3, retry: 4)
      false

      iex> Ampule.Test.Types.fits?({:literal, :busy}, %Ampule.Symbol{name: "busy"})
      false

  """
  @spec fits?(Ampule.Dialect.type(), term) :: boolean
  def fits?(:any, _value), do: true
  def fits?(:integer, value), do: is_integer(value)
  def fits?({:integer, low, high}, value), do: is_integer(value) and value in low..high//1
  def fits?(:float, value), do: is_float(value)
  def fits?(:boolean, value), do: value in [true, false] and is_atom(value)
  def fits?(:atom, value), do: is_atom(value) or match?(%Symbol{}, value)
  def fits?({:literal, atom}, value), do: is_atom(value) and value == atom
  def fits?({:text, nil}, value), do: is_binary(value)
  def fits?({:text, most}, value), do: is_binary(value) and byte_size(value) <= most
  def fits?({:list, inner}, value), do: is_list(value) and Enum.all?(value, &fits?(inner, &1))
  def fits?(:map, value), do: is_map(value) and not is_struct(value)
  def fits?({:union, inner}, value), do: Enum.any?(inner, &fits?(&1, value))

  def fits?({:tuple, inner}, value) do
    is_tuple(value) and tuple_size(value) == length(inner) and
      inner |> Enum.zip(Tuple.to_list(value)) |> Enum.all?(fn {t, v} -> fits?(t, v) end)
  end

  def fits?({:map, fields}, value) do
    fits?(:map, value) and
      Enum.all?(fields, fn {name, inner} ->
        Map.has_key?(value, name) and fits?(inner, Map.fetch!(value, name))
      end)
  end

  def fits?({:options, pairs}, value) do
    is_list(value) and Enum.all?(value, &match?({name, _} when is_atom(name), &1)) and
      Enum.all?(value, fn {name, v} ->
        Keyword.has_key?(pairs, name) and fits?(Keyword.fetch!(pairs, name), v)
      end) and length(Enum.uniq_by(value, &elem(&1, 0))) == length(value)
  end
end
