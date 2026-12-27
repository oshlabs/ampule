defmodule Ampule.Library.Float do
  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits

  @table [
    {:native, "parse(text)",
     "Reads a number from the start of a text as a float. Gives the float and the rest of the text as a tuple, or `:error` when the text does not start with a number. A number that is written with more than 1,024 bytes is an error.",
     [
       {~S|Float.parse("2.5 kg")|, ~S|{2.5, " kg"}|},
       {~S|Float.parse("7")|, ~S|{7.0, ""}|},
       {~S|Float.parse("kg")|, ":error"}
     ], "2 for every byte of the number"},
    {:native, "to_string(float)",
     "A float as text, with the fewest digits that say which one it is.",
     [{~S|Float.to_string(2.50)|, ~S|"2.5"|}], "2"},
    {:native, "round(float, precision \\\\ 0)",
     "The float that is nearest to another and has that many digits after its point, 15 at most. The result is a float: `round/1` gives a whole number.",
     [{~S|Float.round(2.567, 1)|, "2.6"}, {~S|Float.round(2.5)|, "3.0"}], "2"},
    {:native, "floor(float, precision \\\\ 0)",
     "The largest float with that many digits after its point that is not above another.",
     [{~S|Float.floor(2.567, 2)|, "2.56"}, {~S|Float.floor(-2.5)|, "-3.0"}], "2"},
    {:native, "ceil(float, precision \\\\ 0)",
     "The smallest float with that many digits after its point that is not below another.",
     [{~S|Float.ceil(2.561, 2)|, "2.57"}, {~S|Float.ceil(2.1)|, "3.0"}], "2"}
  ]

  @moduledoc Docs.page(
               "Float",
               """
               The functions of the library for floats.

               They work on floats alone, as in Elixir: a whole number is given to
               `round/1` and its neighbours, which are functions of the language.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: ""}

  # The longest number that Float.parse/1 reads. A float has 17 digits that
  # count, and the longest that Elixir writes out in full has 325.
  @digits 1_024

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:parse, [text], limits) when is_binary(text) do
    bytes = number_bytes(text, 0)

    # Elixir reads a float with some 60 bytes of memory for each of its digits,
    # and goes through them more than once.
    if bytes > @digits do
      needs = "a text that starts with a number of #{@digits} bytes at most"
      {:error, :bad_argument, ["Float.parse", needs, text]}
    else
      Tools.priced("Float.parse", 2 * bytes + 1, limits, fn -> Float.parse(text) end)
    end
  end

  def call(:to_string, [float], _limits) when is_float(float),
    do: {:ok, Float.to_string(float), 2}

  def call(function, [float], limits) when function in [:round, :floor, :ceil],
    do: call(function, [float, 0], limits)

  def call(function, [float, precision], _limits)
      when function in [:round, :floor, :ceil] and is_float(float) and is_integer(precision) and
             precision >= 0 and precision <= 15,
      do: {:ok, apply(Float, function, [float, precision]), 2}

  def call(function, arguments, _limits), do: Library.refuse("Float", function, arguments)

  # The bytes at the start of a text that can belong to a number, counted as
  # far as it matters: one more than the longest number has.
  defp number_bytes(<<byte, rest::binary>>, count)
       when count <= @digits and (byte in ?0..?9 or byte in [?., ?e, ?E, ?+, ?-]),
       do: number_bytes(rest, count + 1)

  defp number_bytes(_rest, count), do: count
end
