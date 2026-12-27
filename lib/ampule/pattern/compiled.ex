defmodule Ampule.Pattern.Compiled do
  @moduledoc false
  # A pattern as the matcher of Ampule.Pattern.Matcher walks it.
  #
  # A program keeps one for every pattern that is written in its script, and
  # Ampule.Pattern.compile/2 makes it. No run holds one: what a run holds is an
  # Ampule.Pattern, which says how the pattern is written.

  @enforce_keys [
    :source,
    :modifiers,
    :code,
    :sets,
    :groups,
    :names,
    :utf,
    :crlf,
    :skip,
    :anchored
  ]
  defstruct [:source, :modifiers, :code, :sets, :groups, :names, :utf, :crlf, :skip, :anchored]

  @typedoc ~S"""
  A compiled pattern: the text between the delimiters of `~r`, the modifiers
  behind it, the instructions of the matcher, the sets of characters that those
  instructions name, the number of groups that capture, the names of the groups
  that have one, whether it works on characters, whether a carriage return and
  a line feed together are one end of a line in it, whether a search skips the
  place between those two, and whether it can match at the start of the text
  only.
  """
  @type t :: %__MODULE__{
          source: binary,
          modifiers: binary,
          code: tuple,
          sets: tuple,
          groups: non_neg_integer,
          names: [{String.t(), pos_integer}],
          utf: boolean,
          crlf: boolean,
          skip: boolean,
          anchored: boolean
        }
end
