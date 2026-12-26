defmodule Ampule.Test.Docs do
  @moduledoc """
  Ties text that the documentation shows to what the code gives.

  A doctest can check a value, and not text that is printed. Where the documentation
  shows the text of a report in a block, a test makes the same report and asks
  `shown?/2` whether the documentation shows exactly that.
  """

  @doc """
  Whether the documentation of the module, of the module itself or of one of its
  functions and types, shows the text in a block that is marked as `text`.
  """
  @spec shown?(module, String.t()) :: boolean
  def shown?(module, text) when is_atom(module) and is_binary(text) do
    {:docs_v1, _anno, _language, _format, module_doc, _meta, entries} = Code.fetch_docs(module)

    [module_doc | Enum.map(entries, &elem(&1, 3))]
    |> Enum.flat_map(fn
      %{"en" => doc} -> [doc]
      _none -> []
    end)
    |> Enum.any?(&String.contains?(&1, "```text\n" <> text <> "\n```"))
  end
end
