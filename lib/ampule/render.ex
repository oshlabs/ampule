defmodule Ampule.Render do
  @moduledoc false
  # Text for a value of a script, for a person to read.
  #
  # The text is never much longer than the budget, and making it never costs
  # more than about that many steps, whatever the value is. Reports use nothing
  # else to show a value: Elixir's inspect is bounded by default as well, but one
  # option makes it walk through everything, and a report must not depend on
  # nobody ever passing that option.

  alias Ampule.Function

  @doc ~S"""
  The value as text of about `budget` characters at most.
  """
  @spec text(term, pos_integer) :: String.t()
  def text(value, budget \\ 80) when is_integer(budget) and budget > 0 do
    {iodata, _left} = render(value, budget)
    IO.iodata_to_binary(iodata)
  end

  # The second part of what comes back is the room that is left. -1 says that
  # the text was cut.
  defp render(value, left) when is_integer(value), do: cut(Integer.to_string(value), left)
  defp render(value, left) when is_float(value), do: cut(Float.to_string(value), left)

  defp render(value, left) when is_boolean(value) or is_nil(value),
    do: cut(Atom.to_string(value), left)

  defp render(value, left) when is_binary(value) do
    shown = min(byte_size(value), max(left - 2, 1))
    start = binary_part(value, 0, shown)

    if shown < byte_size(value) do
      {[inspect(whole_characters(start, start, 3)), "... (#{byte_size(value)} bytes)"], -1}
    else
      text = inspect(start)
      {text, max(left - byte_size(text), 0)}
    end
  end

  defp render(%Function{arity: arity}, left) when is_integer(arity),
    do: cut("#Function<fn/#{arity}>", left)

  defp render(_value, left), do: cut("#Value", left)

  defp cut(text, left) when byte_size(text) <= left, do: {text, left - byte_size(text)}
  defp cut(text, left), do: {[binary_part(text, 0, max(left, 1)), "..."], -1}

  # A cut can fall inside a character of more than one byte. Step back, three
  # bytes at most, until the text is whole again. A text that is not whole then
  # was not text before the cut, and is shown as it is.
  defp whole_characters(start, shorter, steps_back) do
    cond do
      String.valid?(shorter) ->
        shorter

      steps_back == 0 or byte_size(shorter) == 0 ->
        start

      true ->
        whole_characters(start, binary_part(shorter, 0, byte_size(shorter) - 1), steps_back - 1)
    end
  end
end
