defmodule Ampule.Library.Integer do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits

  @table [
    {:native, "parse(text)",
     "Reads a whole number from the start of a text. Gives the number and the rest of the text as a tuple, or `:error` when the text does not start with a number.",
     [
       {~S|Integer.parse("42 apples")|, ~S|{42, " apples"}|},
       {~S|Integer.parse("-7")|, ~S|{-7, ""}|},
       {~S|Integer.parse("apples")|, ":error"}
     ], "1 for every 4 digits, and more for a number of thousands of digits"},
    {:native, "to_string(integer)", "The digits of a whole number as text.",
     [{~S|Integer.to_string(-42)|, ~S|"-42"|}],
     "1 for every 4 digits, and more for a number of thousands of digits"}
  ]

  @moduledoc Docs.page(
               "Integer",
               """
               The functions of the library for whole numbers as text.

               Numbers are read and written in base 10. A number that a text writes is held to
               the limit `:integer_bits` like every other whole number.
               """,
               @table
             )

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: ""}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(:parse, [text], limits) when is_binary(text) do
    case parse(text, limits) do
      {:ok, number, rest, cost} -> {:ok, {number, rest}, cost}
      :error -> {:ok, :error, 1}
      error -> error
    end
  end

  def call(:to_string, [integer], limits) when is_integer(integer),
    do: text(integer, "Integer.to_string", limits)

  def call(function, arguments, _limits), do: Library.refuse("Integer", function, arguments)

  @doc false
  # The whole number at the start of a text: the number, the rest of the text
  # and what reading it cost, or :error when there is none.
  #
  # Reading a number costs the square of its digits, so the digits are counted
  # first, and a number that could not be within the limit is not read at all.
  @spec parse(binary, Limits.t()) ::
          {:ok, integer, binary, non_neg_integer} | :error | Tools.charged_refusal()
  def parse(text, %Limits{} = limits) when is_binary(text) do
    {sign, rest} = sign(text)
    {zeros, rest} = zeros(rest, 0)
    most = div(limits.integer_bits * 30_103, 100_000) + 1

    case digits(rest, 0, most) do
      :over ->
        {:error, :number_too_large, [], bsr(zeros, 2) + most}

      0 when zeros == 0 ->
        :error

      0 ->
        {:ok, 0, rest, bsr(zeros, 2) + 1}

      count ->
        <<digits::binary-size(^count), rest::binary>> = rest
        cost = bsr(zeros, 2) + bsr(count, 2) + div(count * count, 65_536) + 1

        case Tools.whole(sign * :erlang.binary_to_integer(digits), limits) do
          {:ok, number} -> {:ok, number, rest, cost}
          {:error, reason, values} -> {:error, reason, values, cost}
        end
    end
  end

  defp sign(<<"-", rest::binary>>), do: {-1, rest}
  defp sign(<<"+", rest::binary>>), do: {1, rest}
  defp sign(text), do: {1, text}

  defp zeros(<<"0", rest::binary>>, count), do: zeros(rest, count + 1)
  defp zeros(rest, count), do: {count, rest}

  defp digits(<<digit, rest::binary>>, count, most) when digit in ?0..?9 do
    if count < most, do: digits(rest, count + 1, most), else: :over
  end

  defp digits(_rest, count, _most), do: count

  @doc false
  # The digits of a whole number. Writing them costs the square of their number
  # as well, and the size of the number says how many there are going to be.
  @spec text(integer, String.t(), Limits.t()) :: Tools.result()
  def text(integer, name, %Limits{} = limits) when is_integer(integer) do
    digits = div(:erlang.external_size(integer) * 5, 2)
    cost = bsr(digits, 2) + div(digits * digits, 8_192)
    Tools.priced(name, cost, limits, fn -> Integer.to_string(integer) end)
  end
end
