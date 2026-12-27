defmodule Ampule.Stored do
  @moduledoc false
  # A stored run and a stored program are each a term in the form in which the
  # VM writes one, and somebody else may have written the binary. This module
  # reads such a binary.
  #
  # The VM is not asked whether a name is an atom. With the option :safe it
  # reads a name that is an atom and refuses one that is none, and it would do
  # so for any name that whoever wrote the binary chose. The refusal, what a
  # load does after it, or the time that it takes would then tell which atoms
  # the VM knows, and the names of the modules of the host are among them.
  #
  # So the binary is gone through before the VM reads it. A stored run and a
  # stored program each hold a few atoms of their own and no other: what a
  # script calls an atom is written as its name, a text. The name of any other
  # atom is refused where it stands, with the same words whether the VM knows
  # the name or not. What is not a number, a text, an atom, a tuple, a list or
  # a map cannot be decoded: a process, a reference and a function have the
  # name of a node or of a module in them.

  @doc ~S"""
  Reads the term of a binary that holds no atom but those of `names`, a map
  with the name of each atom as a key. No atom is made.

  Gives the term, or what is wrong in a few words. `foreign` is what is wrong
  with a binary that has another atom.
  """
  @spec read(binary, %{String.t() => term}, String.t()) :: {:ok, term} | {:error, String.t()}
  def read(<<131, 80, _rest::binary>>, _names, _foreign), do: {:error, "it is compressed"}

  def read(<<131, term::binary>> = body, names, foreign) do
    case names(term, 1, names) do
      :ok -> decode(body)
      :foreign -> {:error, foreign}
      :error -> {:error, "it cannot be decoded"}
    end
  end

  def read(body, _names, _foreign) when is_binary(body), do: {:error, "it cannot be decoded"}

  # What the VM makes of a binary whose atoms are known to be atoms.
  defp decode(body) do
    case :erlang.binary_to_term(body, [:safe, :used]) do
      {term, used} when used == byte_size(body) -> {:ok, term}
      {_term, _used} -> {:error, "there are bytes after its end"}
    end
  rescue
    ArgumentError -> {:error, "it cannot be decoded"}
  end

  # Goes through the terms that a binary begins with, in the form in which the
  # VM writes a term. Gives :ok when they are numbers, texts, tuples, lists,
  # maps and atoms of `names`, :foreign at the first other atom, and :error at
  # anything else.
  #
  # `terms` is the number of terms that are still to come. A tuple, a list
  # and a map put their elements on it, so nothing is kept for how deep the
  # terms are inside each other. What comes after the last term is not looked
  # at: the VM does not read it. Every clause begins with the binary, so that
  # the VM goes through it in one piece and makes no binary for each step.
  defp names(<<_rest::binary>>, 0, _names), do: :ok

  # A whole number: of one byte, of four bytes, and larger ones.
  defp names(<<97, _byte, rest::binary>>, terms, names), do: names(rest, terms - 1, names)
  defp names(<<98, _number::32, rest::binary>>, terms, names), do: names(rest, terms - 1, names)

  defp names(<<110, size, _sign, _digits::binary-size(size), rest::binary>>, terms, names),
    do: names(rest, terms - 1, names)

  defp names(<<111, size::32, _sign, _digits::binary-size(size), rest::binary>>, terms, names),
    do: names(rest, terms - 1, names)

  # A float.
  defp names(<<70, _float::64, rest::binary>>, terms, names), do: names(rest, terms - 1, names)

  # A binary, and a list of bytes, which is written like one.
  defp names(<<109, size::32, _bytes::binary-size(size), rest::binary>>, terms, names),
    do: names(rest, terms - 1, names)

  defp names(<<107, size::16, _bytes::binary-size(size), rest::binary>>, terms, names),
    do: names(rest, terms - 1, names)

  # A tuple, the empty list, a list with what follows its last element, and a
  # map with a key and a value for each entry.
  defp names(<<104, size, rest::binary>>, terms, names),
    do: names(rest, terms - 1 + size, names)

  defp names(<<105, size::32, rest::binary>>, terms, names),
    do: names(rest, terms - 1 + size, names)

  defp names(<<106, rest::binary>>, terms, names), do: names(rest, terms - 1, names)
  defp names(<<108, size::32, rest::binary>>, terms, names), do: names(rest, terms + size, names)

  defp names(<<116, size::32, rest::binary>>, terms, names),
    do: names(rest, terms - 1 + 2 * size, names)

  # An atom, with the length of its name in one byte or in two. Ampule writes
  # a name in UTF-8, and so does every VM that is asked for this form.
  defp names(<<119, size, name::binary-size(size), rest::binary>>, terms, names) do
    if is_map_key(names, name), do: names(rest, terms - 1, names), else: :foreign
  end

  defp names(<<118, size::16, name::binary-size(size), rest::binary>>, terms, names) do
    if is_map_key(names, name), do: names(rest, terms - 1, names), else: :foreign
  end

  defp names(_other, _terms, _names), do: :error
end
