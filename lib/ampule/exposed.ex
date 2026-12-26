defmodule Ampule.Exposed do
  @moduledoc false
  # The structs of the host that a dialect shares with its scripts.
  #
  # In a script such a struct is the struct itself, with its values in the form
  # a script holds them in. So the host is handed real structs of its own
  # modules, and nothing is converted on the way out.
  #
  # A struct is sealed in the way the values of Ampule's own are: it is a map
  # with the key :__struct__, an atom that no script can write and no
  # vocabulary can have, and every operation on maps refuses a map that has it.
  # What a script can do with a struct goes through this module, which looks at
  # what the dialect says about it:
  #
  #   - it reads the fields that the dialect lets it read, and no other;
  #   - it builds one and changes one only where the dialect says build: true,
  #     and what it made is measured and then checked by the function of the
  #     host that the dialect names, before any other code of the host sees it;
  #   - it gets the text form that the dialect names a function for.
  #
  # The functions of the host that run here are code of the dialect author. What
  # they raise is caught, and becomes text for the host developer, as with a
  # command.

  import Ampule.Walk, only: [is_exposed: 1]

  alias Ampule.Command
  alias Ampule.Limits
  alias Ampule.Report
  alias Ampule.Walk

  @typedoc ~S"""
  What a run knows about a struct: its module, its name as a script writes it,
  its fields, those that a script can read, the struct with its defaults in the
  form a script holds them in, whether a script can build and change one, and
  the functions of the host that check one, give its text and bring a stored
  one up to date.
  """
  @type t :: %{
          module: module,
          name: String.t(),
          keys: [atom],
          readable: [atom],
          required: [atom],
          template: map,
          build: boolean,
          check: (term -> term) | nil,
          text: (term -> term) | nil,
          upgrade: (term -> term) | nil
        }

  @typedoc "What a dialect shares: its atoms by their names, and its structs by their modules."
  @type shared :: %{optional(String.t()) => atom, optional(module) => t}

  # A message of a check is one line of this many bytes at most.
  @max_message 200

  @doc ~S"""
  What the dialect says about the struct that a value is, or `nil` for a value
  that is no struct of the dialect.
  """
  @spec entry(shared, term) :: t | nil
  def entry(shared, value) when is_exposed(value) and is_map(shared),
    do: find(shared, :erlang.map_get(:__struct__, value))

  def entry(_shared, _value), do: nil

  @doc ~S"""
  What the dialect says about the struct of a module, or `nil`.
  """
  @spec find(shared, term) :: t | nil
  def find(shared, module) when is_atom(module) do
    case shared do
      %{^module => %{module: ^module} = entry} -> entry
      _none -> nil
    end
  end

  def find(_shared, _module), do: nil

  @doc ~S"""
  Reads a field of a struct.
  """
  @spec read(shared, map, term) :: {:ok, term} | {:error, :no_field, [term]}
  def read(shared, struct, key) do
    case entry(shared, struct) do
      %{readable: readable} when is_atom(key) ->
        if key in readable,
          do: {:ok, :erlang.map_get(key, struct)},
          else: {:error, :no_field, [struct, key]}

      _other ->
        {:error, :no_field, [struct, key]}
    end
  end

  @doc ~S"""
  Builds a struct from the values of the fields that a script wrote. The fields
  are those of the struct, as the compiler has seen to.

  Gives the struct and what making it cost, or the reason why there is none.
  """
  @spec build(t, [atom], [term], Limits.t()) ::
          {:ok, map, non_neg_integer} | {:error, atom, [term], non_neg_integer}
  def build(%{build: true, template: template} = entry, keys, values, %Limits{} = limits) do
    # The compiler has seen to the fields that must be given. A program that was
    # stored before the struct got such a field has not.
    case entry.required -- keys do
      [] ->
        valid(entry, put(keys, values, template), limits)

      [missing | _] ->
        {:error, :invalid_struct, [entry.name, "it is built with its field #{inspect(missing)}"],
         0}
    end
  end

  def build(%{name: name}, _keys, _values, _limits), do: {:error, :cannot_build, [name], 0}

  defp put([], [], struct), do: struct

  defp put([key | keys], [value | values], struct),
    do: put(keys, values, :maps.put(key, value, struct))

  @doc ~S"""
  Changes fields of a struct. The pairs come as a key, its value, the next key,
  and so on, and a key can be anything.
  """
  @spec change(shared, map, [term], Limits.t()) ::
          {:ok, map, non_neg_integer} | {:error, atom, [term], non_neg_integer}
  def change(shared, struct, pairs, %Limits{} = limits) do
    case entry(shared, struct) do
      %{build: true, readable: readable} = entry ->
        case changed(pairs, struct, readable) do
          {:ok, struct} -> valid(entry, struct, limits)
          {:error, key} -> {:error, :no_field, [struct, key], 0}
        end

      %{name: name} ->
        {:error, :cannot_build, [name], 0}

      nil ->
        {:error, :internal, [], 0}
    end
  end

  defp changed([], struct, _readable), do: {:ok, struct}

  defp changed([key, value | pairs], struct, readable) do
    if is_atom(key) and key in readable,
      do: changed(pairs, :maps.put(key, value, struct), readable),
      else: {:error, key}
  end

  # What a script made is measured, as everything is that the code of the host
  # is handed, and then it is checked by the host's own rule.
  defp valid(%{name: name} = entry, struct, limits) do
    case Walk.size(struct, limits.value_parts) do
      {:ok, parts} ->
        case check(entry, struct) do
          :ok -> {:ok, struct, parts}
          {:refused, message} -> {:error, :invalid_struct, [name, message], parts}
          {:failed, host} -> {:error, :check_failed, [name, host], parts}
        end

      :over ->
        {:error, :struct_too_large, [name, limits.value_parts], limits.value_parts}

      :sealed ->
        {:error, :struct_cannot_hold, [name], 0}
    end
  end

  @doc ~S"""
  Asks the host whether a struct is a valid one.

  The struct has the shape of its `defstruct` and is of a known size. The
  message of a refusal is for the author of the script, as one line. Anything
  else that the function of the host does is a failure of the host, described
  for its developer.
  """
  @spec check(t, map) :: :ok | {:refused, String.t()} | {:failed, Report.host()}
  def check(%{check: nil}, _struct), do: :ok

  def check(%{check: check, name: name}, struct) do
    case check.(struct) do
      :ok ->
        :ok

      {:error, message} when is_binary(message) ->
        {:refused, line(message)}

      _other ->
        {:failed,
         %{message: "the check of #{name} gave neither :ok nor {:error, message}", stack: []}}
    end
  catch
    kind, reason -> {:failed, Command.host(kind, reason, __STACKTRACE__)}
  end

  @doc ~S"""
  The text form of a struct, for `"#{value}"` and `to_string/1`.

  Gives `:none` for a value that is no struct, and for a struct that the dialect
  names no function for.
  """
  @spec text(shared, term, Limits.t()) ::
          {:ok, String.t(), non_neg_integer} | {:error, atom, [term], non_neg_integer} | :none
  def text(shared, value, %Limits{} = limits) do
    case entry(shared, value) do
      %{text: text, name: name} when text != nil -> text(text, name, value, limits)
      _other -> :none
    end
  end

  defp text(text, name, struct, limits) do
    # A struct that a script holds was measured when it came to be.
    parts =
      case Walk.size(struct, limits.value_parts) do
        {:ok, parts} -> parts
        _other -> limits.value_parts
      end

    case call(text, struct) do
      {:ok, made} when is_binary(made) and byte_size(made) <= limits.value_bytes ->
        {:ok, :binary.copy(made), parts + div(byte_size(made), 8)}

      {:ok, _other} ->
        host = %{
          message:
            "the text function of #{name} gave something that is not a text of " <>
              "#{limits.value_bytes} bytes at most",
          stack: []
        }

        {:error, :text_failed, [name, host], parts}

      {:failed, host} ->
        {:error, :text_failed, [name, host], parts}
    end
  end

  @doc ~S"""
  Brings a stored struct of an older shape up to date, with the function of the
  host that the dialect names for that. The old struct is handed over as a map
  of its fields.
  """
  @spec upgrade(t, map) :: {:ok, term} | {:failed, Report.host()} | :none
  def upgrade(%{upgrade: nil}, _old), do: :none
  def upgrade(%{upgrade: upgrade}, old), do: call(upgrade, old)

  defp call(function, argument) do
    {:ok, function.(argument)}
  catch
    kind, reason -> {:failed, Command.host(kind, reason, __STACKTRACE__)}
  end

  # One line of limited length: a message could otherwise write lines of its
  # own into a report.
  defp line(message) do
    start = binary_part(message, 0, min(byte_size(message), @max_message))
    start = if String.valid?(start), do: start, else: String.replace_invalid(start, "")
    words = start |> String.split() |> Enum.join(" ")
    if byte_size(message) > @max_message, do: words <> "...", else: words
  end
end
