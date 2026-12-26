defmodule Ampule.Library.Tuple do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits

  @table [
    {:native, "to_list(tuple)", "A list of the elements of a tuple.",
     [{~S|Tuple.to_list({1, "two", 3})|, ~S|[1, "two", 3]|}], "1 for every 4 elements"}
  ]

  @moduledoc Docs.page(
               "Tuple",
               """
               The functions of the library that work on tuples.

               The functions of the language `elem/2` and `tuple_size/1` read a tuple,
               `put_elem/3` changes one, and `List.to_tuple/1` makes one of a list.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: ""}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:to_list, [tuple], limits) when is_tuple(tuple) do
    with :ok <- Tools.room(tuple_size(tuple), "Tuple.to_list", limits),
         do: {:ok, Tuple.to_list(tuple), bsr(tuple_size(tuple), 2)}
  end

  def call(function, arguments, _limits), do: Library.refuse("Tuple", function, arguments)
end
