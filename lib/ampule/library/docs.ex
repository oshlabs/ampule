defmodule Ampule.Library.Docs do
  @moduledoc false
  # The table of a module of the library, and the page that is made of it.
  #
  # A module of the library lists its functions in one table. A row is
  #
  #     {kind, signature, what it gives, examples}
  #     {kind, signature, what it gives, examples, what it costs}
  #
  # The kind is :native for a function that is written in Elixir, and :script for
  # one that is written in the language of scripts. The signature is the call as
  # the documentation shows it, such as "get(map, key, default \\ nil)". An
  # example is {script, value} with both as text, or {script, :error, message}.
  # One that needs a feature which is switched off by default says so, as in
  # {script, value, enable: [:regex]}.
  #
  # The examples are doctests of the page, so each of them is run. A test runs
  # every one of them in Elixir as well, where it has to give the same.

  @typedoc "A function of the library, as the registry and the pages hold it."
  @type entry :: %{
          kind: :native | :script,
          name: String.t(),
          signature: String.t(),
          parameters: [String.t()],
          arities: [non_neg_integer],
          doc: String.t(),
          examples: [tuple],
          steps: String.t() | nil
        }

  @doc "The rows of a table as entries."
  @spec entries([tuple]) :: [entry]
  def entries(table) when is_list(table), do: Enum.map(table, &entry/1)

  defp entry({kind, signature, doc, examples}), do: entry({kind, signature, doc, examples, nil})

  defp entry({kind, signature, doc, examples, steps})
       when kind in [:native, :script] and is_binary(signature) and is_binary(doc) and
              is_list(examples) do
    [name, rest] = String.split(signature, "(", parts: 2)
    inside = String.trim_trailing(rest, ")")
    parameters = if inside == "", do: [], else: String.split(inside, ", ")
    optional = Enum.count(parameters, &String.contains?(&1, "\\\\"))
    most = length(parameters)

    %{
      kind: kind,
      name: name,
      signature: signature,
      parameters: Enum.map(parameters, &(&1 |> String.split(" ") |> hd())),
      arities: Enum.to_list((most - optional)..most),
      doc: doc,
      examples: examples,
      steps: steps
    }
  end

  @doc ~S"""
  The functions among the parameters of a clause, as its guard asks for them
  with `is_function(name, count)`: the place of each, counted from 1, and the
  number of its parameters.
  """
  @spec callbacks([tuple], tuple | nil) :: [{pos_integer, non_neg_integer}]
  def callbacks(parameters, guard) when is_list(parameters) do
    wanted = wanted(guard, %{})

    for {{:variable, _at, name}, place} <- Enum.with_index(parameters, 1),
        is_map_key(wanted, name),
        do: {place, Map.fetch!(wanted, name)}
  end

  defp wanted(
         {:call, _at, "is_function", [{:variable, _, name}, {:literal, _, count}], _},
         found
       ),
       do: Map.put(found, name, count)

  defp wanted(form, found) when is_tuple(form), do: wanted(Tuple.to_list(form), found)
  defp wanted(forms, found) when is_list(forms), do: Enum.reduce(forms, found, &wanted/2)
  defp wanted(_other, found), do: found

  @doc ~S"""
  The page of a module: what it is about, and every function with what it gives,
  what it costs and its examples.
  """
  @spec page(String.t() | nil, String.t(), [tuple], keyword) :: String.t()
  def page(module, intro, table, options \\ []) when is_binary(intro) and is_list(table) do
    # The examples of a module that comes with a feature switch that feature on.
    options =
      case Keyword.get(options, :enable) do
        nil -> ""
        features -> ", enable: " <> inspect(features)
      end

    functions =
      table
      |> entries()
      |> Enum.map_join("\n\n", &section(module, &1, options))

    String.trim(intro) <> "\n\n" <> functions <> "\n"
  end

  defp section(module, entry, options) do
    prefix = if module, do: module <> ".", else: ""

    [
      "## `#{prefix}#{entry.signature}`",
      entry.doc,
      steps(entry),
      Enum.map_join(entry.examples, "\n", &example(&1, options))
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp steps(%{steps: nil, kind: :script}),
    do: "It is written in the language of scripts, and costs the steps of what it does."

  defp steps(%{steps: nil}), do: nil
  defp steps(%{steps: steps}), do: "Steps: " <> steps <> "."

  defp example({script, value}, options) when is_binary(script) and is_binary(value),
    do: "    iex> Ampule.eval(#{quoted(script)}#{options})\n    {:ok, #{value}}"

  defp example({script, value, [enable: features]}, _options),
    do: example({script, value}, ", enable: " <> inspect(features))

  defp example({script, :error, message}, options)
       when is_binary(script) and is_binary(message) do
    "    iex> {:error, error} = Ampule.eval(#{quoted(script)}#{options})\n" <>
      "    iex> error.message\n" <>
      "    #{inspect(message)}"
  end

  # The script as Elixir writes a text that is taken as it stands, between two
  # marks that it does not have itself.
  defp quoted(script) do
    mark = Enum.find(["|", "/", "'"], &(not String.contains?(script, &1)))

    if String.contains?(script, "\n") or mark == nil do
      lines = script |> String.split("\n") |> Enum.map_join("\n", &("    ...> " <> &1))
      "~S\"\"\"\n" <> lines <> "\n    ...> \"\"\""
    else
      "~S" <> mark <> script <> mark
    end
  end
end
