defmodule Ampule.Test.Documents do
  @moduledoc ~S"""
  A dialect for a flow of documents: a document is checked by a tool outside, goes to
  a group of people for review, and its owner is told what became of it. A map stands
  in the place of the document.

  The effects are what a host does for such a flow, and the review can take days. A
  test answers them with fixed values.

  ## Examples

      iex> source = ~S\"""
      ...> case review(@document, "editors") do
      ...>   {:approved, by} -> {:published, by}
      ...>   {:rejected, why} -> {:returned, why}
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, Ampule.Test.Documents)
      iex> context = %{document: Ampule.Test.Documents.document()}
      iex> {:waiting, request, run} = Ampule.run(program, context: context)
      iex> {request.effect, request.savepoint}
      {:review, true}
      iex> {:done, {:published, "bob"}, _run} = Ampule.resume(run, {:approved, "bob"})

  """
  use Ampule.Dialect

  context document: %{title: text(max: 200), pages: 0..10_000, owner: text(max: 200)}

  vocabulary [:published, :returned]

  @doc ~S"""
  A document that the dialect accepts.

  ## Examples

      iex> Ampule.Test.Documents.document().pages
      12

  """
  @spec document() :: %{title: String.t(), pages: 0..10_000, owner: String.t()}
  def document, do: %{title: "The plan", pages: 12, owner: "ada@example.com"}

  @doc "The number of pages of a document."
  defcommand pages_of(document :: map) :: integer do
    Map.get(document, :pages, 0)
  end

  @doc "Lets a tool outside check a document before it is printed. Gives the problems it found."
  defeffect preflight(document :: map, profile :: text(max: 40) \\ "print") :: [text(max: 200)]

  @doc "Asks a group of people to review a document. A run is stored while it waits here."
  defeffect review(document :: map, group :: text(max: 64)) ::
              {:approved, text} | {:rejected, text},
            savepoint: true

  @doc "Sends a message to somebody."
  defeffect notify(to :: text(max: 200), message :: text(max: 2_000)) :: :ok, quota: 10
end
