defmodule Ampule.Suggest do
  @moduledoc false
  # "did you mean ...?": the closest of the names that do exist.
  #
  # The work is bounded whatever a script holds: names over 64 bytes are not
  # looked at, and at most 500 candidates are.

  @max_bytes 64
  @max_candidates 500
  @threshold 0.8

  @doc ~S"""
  The candidate that is most like the name, or nil when none is close.
  """
  @spec closest(String.t(), Enumerable.t(String.t())) :: String.t() | nil
  def closest(name, candidates) when is_binary(name) do
    if byte_size(name) <= @max_bytes do
      candidates
      |> Stream.filter(&(is_binary(&1) and byte_size(&1) <= @max_bytes and &1 != name))
      |> Stream.take(@max_candidates)
      |> Enum.reduce({@threshold, nil}, &better(name, &1, &2))
      |> elem(1)
    end
  end

  # Of two candidates that are equally close, the first one stays.
  defp better(name, candidate, {best, found} = so_far) do
    score = String.jaro_distance(name, candidate)

    if score > best or (score == best and found == nil),
      do: {score, candidate},
      else: so_far
  end

  @doc ~S"""
  The words that follow a message: ", did you mean x?" as a hint, or nil.
  """
  @spec hint(String.t(), Enumerable.t(String.t())) :: String.t() | nil
  def hint(name, candidates) do
    case closest(name, candidates) do
      nil -> nil
      best -> "did you mean #{best}?"
    end
  end
end
