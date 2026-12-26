defmodule Ampule.Program do
  @moduledoc ~S"""
  A compiled script.

  `Ampule.compile/3` makes one. A program is immutable data, and any number of runs
  can use the same program at the same time.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{}, file: "sum.amp")
      iex> program.file
      "sum.amp"
      iex> byte_size(program.hash)
      32

  The hash says what a program does. It does not change when a script is laid out
  differently or gets a comment, and it does change with the meaning of the script:

      iex> {:ok, one} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {:ok, same} = Ampule.compile("1    +    2  # three", %Ampule.Dialect{})
      iex> {:ok, other} = Ampule.compile("1 + 3", %Ampule.Dialect{})
      iex> {one.hash == same.hash, one.hash == other.hash}
      {true, false}

  """

  alias Ampule.Compiler
  alias Ampule.Diagnostic
  alias Ampule.Dialect

  # The version of the form of the code, which is part of what the hash covers.
  @format 1

  @enforce_keys [:hash, :dialect, :code, :debug]
  defstruct [:hash, :dialect, :file, :code, :debug, warnings: [], format: @format]

  @typedoc "The code of a program. A host must not rely on what is inside."
  @opaque code :: {nodes :: tuple, functions :: tuple, main :: non_neg_integer, names :: map}

  @typedoc "What error reports need: places in the text and names. A host must not rely on what is inside."
  @opaque debug :: map

  @typedoc ~S"""
  A compiled script.

  - `:hash`: the identity of the program, 32 bytes. It covers what the program does,
    and neither the places in the text nor the names of variables and functions.
  - `:dialect`: the dialect the script was compiled for. Its limits are the limits of
    the runs of this program, unless a run is given others.
  - `:file`: the name that diagnostics and reports show for the script.
  - `:code` and `:debug`: the compiled script and what error reports need.
  - `:warnings`: findings that did not stop the compilation. Always empty for now.
  - `:format`: the version of the form of this struct.
  """
  @type t :: %__MODULE__{
          hash: <<_::256>>,
          dialect: Dialect.t(),
          file: String.t() | nil,
          code: code,
          debug: debug,
          warnings: [Diagnostic.t()],
          format: pos_integer
        }

  # The code and the debug information are opaque, so only this module makes a
  # program and takes one apart. The rest of the library goes through the three
  # functions below.

  @doc false
  @spec new(Dialect.t(), String.t() | nil, tuple, map) :: t
  def new(%Dialect{} = dialect, file, code, debug) when is_tuple(code) and is_map(debug) do
    # The compiler gives the code with every atom of the script as its name, and
    # every command as its name. That is what the hash covers, so a program is the
    # same program in every dialect that has what it uses. What runs has each
    # name in its form for this dialect.
    linked = Compiler.link(code, Dialect.names(dialect), Dialect.calls(dialect))
    %__MODULE__{hash: hash(code), dialect: dialect, file: file, code: linked, debug: debug}
  end

  # Before it is linked, the code holds tuples, lists, numbers, text and a fixed
  # set of atoms, and no maps, so its external form is the same wherever it is made.
  defp hash(code),
    do: :crypto.hash(:sha256, :erlang.term_to_binary({@format, code}, minor_version: 2))

  @doc false
  @spec code(t) :: {nodes :: tuple, functions :: tuple, main :: non_neg_integer, names :: map}
  def code(%__MODULE__{code: code}), do: code

  @doc false
  @spec debug(t) :: map
  def debug(%__MODULE__{debug: debug}), do: debug
end
