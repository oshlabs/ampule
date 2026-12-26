defmodule Ampule.Limits do
  @moduledoc ~S"""
  The limits of compiling a script and of running it.

  A dialect sets the limits for its scripts, and a host can set others for one
  compilation or one run. Every limit is a whole number above 0.

  | Limit | Bounds | When it is reached | Default |
  |---|---|---|---|
  | `:source_bytes` | the size of the text of a script | compile error | 262,144 |
  | `:run_steps` | the steps of the whole life of a run | the run pauses with `:budget` | 1,000,000 |
  | `:call_depth` | how deep calls that are not tail calls are nested | script error | 10,000 |
  | `:value_bytes` | the size of what one operation makes: a text, or the part of a list that `++` copies, at 16 bytes for an element | script error, before it is made | 1,048,576 |
  | `:integer_bits` | the size of a whole number | script error | 1,024 |
  | `:compare_parts` | the parts that one `==` or `!=` walks through | script error | 300,000 |
  | `:value_parts` | the parts of a value that leaves a script or enters one | script error | 100,000 |

  The parts of a value are what somebody finds who walks through all of it: one for a
  number or an atom, one for every element of a list and one for its end, one for a
  tuple or a map and those of what is in it, and one for a text and for every 8 bytes
  of it.

  A run that reaches `:run_steps` still has its whole state: `Ampule.grant/2` raises
  the limit for that run, and `Ampule.continue/2` lets it go on. The other limits of
  running are caps. A script that reaches one has asked for something that cannot be
  done, and its run ends with an error.

  ## Examples

      iex> Ampule.Limits.new(run_steps: 50_000).run_steps
      50000

      iex> Ampule.Limits.new().call_depth
      10000

  """

  defstruct source_bytes: 262_144,
            run_steps: 1_000_000,
            call_depth: 10_000,
            value_bytes: 1_048_576,
            integer_bits: 1024,
            compare_parts: 300_000,
            value_parts: 100_000

  @typedoc "The limits, as described in the documentation of this module."
  @type t :: %__MODULE__{
          source_bytes: pos_integer,
          run_steps: pos_integer,
          call_depth: pos_integer,
          value_bytes: pos_integer,
          integer_bits: pos_integer,
          compare_parts: pos_integer,
          value_parts: pos_integer
        }

  @doc ~S"""
  Makes limits from the defaults and the values given.

  Raises `ArgumentError` for a name that is not a limit and for a value that is not a
  whole number above 0.

  ## Examples

      iex> limits = Ampule.Limits.new(call_depth: 100, integer_bits: 64)
      iex> {limits.call_depth, limits.integer_bits, limits.run_steps}
      {100, 64, 1000000}

      iex> Ampule.Limits.new(call_depth: 0)
      ** (ArgumentError) the limit :call_depth must be a whole number above 0, got: 0

  """
  @spec new(keyword | t) :: t
  def new(values \\ []), do: merge(%__MODULE__{}, values)

  @doc ~S"""
  Changes some of the limits and keeps the others.

  Raises `ArgumentError` like `new/1`.

  ## Examples

      iex> limits = Ampule.Limits.new(call_depth: 100)
      iex> Ampule.Limits.merge(limits, run_steps: 500).call_depth
      100

      iex> Ampule.Limits.merge(Ampule.Limits.new(), depth: 5)
      ** (ArgumentError) :depth is not a limit. The limits are :call_depth, :compare_parts, :integer_bits, :run_steps, :source_bytes, :value_bytes and :value_parts

  """
  @spec merge(t, keyword | t) :: t
  def merge(%__MODULE__{}, %__MODULE__{} = limits), do: limits

  def merge(%__MODULE__{} = limits, values) when is_list(values) do
    Enum.reduce(values, limits, fn
      {name, value}, limits when is_atom(name) ->
        put(limits, name, value)

      other, _limits ->
        raise ArgumentError, "limits are given as a keyword list, got: #{inspect(other)}"
    end)
  end

  def merge(%__MODULE__{}, other) do
    raise ArgumentError,
          "limits are given as a keyword list or as %Ampule.Limits{}, got: #{inspect(other)}"
  end

  defp put(limits, name, value) do
    cond do
      not is_map_key(limits, name) or name == :__struct__ ->
        names = limits |> Map.from_struct() |> Map.keys() |> Enum.sort() |> Enum.map(&inspect/1)
        {last, first} = List.pop_at(names, -1)

        raise ArgumentError,
              "#{inspect(name)} is not a limit. The limits are #{Enum.join(first, ", ")} and #{last}"

      not (is_integer(value) and value > 0) ->
        raise ArgumentError,
              "the limit #{inspect(name)} must be a whole number above 0, got: #{inspect(value)}"

      true ->
        Map.put(limits, name, value)
    end
  end
end
