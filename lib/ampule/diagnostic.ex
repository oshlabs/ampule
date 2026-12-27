defmodule Ampule.Diagnostic do
  @moduledoc ~S"""
  Something the compiler found in a script.

  `Ampule.compile/3` returns a list of these when a script cannot be compiled. Each
  has a place in the text, a message, and where there is one a suggestion.

  ## Examples

      iex> source = "total = 1\ntotl + 1"
      iex> {:error, [diagnostic]} = Ampule.compile(source, %Ampule.Dialect{}, file: "sum.amp")
      iex> {diagnostic.message, diagnostic.hint}
      {"undefined variable totl", "did you mean total?"}
      iex> {diagnostic.file, diagnostic.line, diagnostic.column, diagnostic.excerpt}
      {"sum.amp", 2, 1, "totl + 1"}

  `Ampule.Diagnostic.format(diagnostic)` gives this text for it:

  ```text
  ** (compile error) undefined variable totl, did you mean total?
      sum.amp:2:1
        |
      2 | totl + 1
        | ^
  ```
  """

  @enforce_keys [:message]
  defstruct severity: :error,
            message: nil,
            hint: nil,
            file: nil,
            module: nil,
            line: nil,
            column: nil,
            excerpt: nil

  @typedoc ~S"""
  A finding of the compiler.

  - `:severity`: `:error` for a script that cannot be compiled. Warnings come later.
  - `:message`: what is wrong, in one sentence.
  - `:hint`: a suggestion, such as the closest name that does exist, or `nil`.
  - `:file`: the name given to `Ampule.compile/3` with `file:`, or `nil`. For a
    finding in a script module it is the name that the loader gave for the file of
    that module, or `nil`.
  - `:module`: the name of the script module that the finding is in, or `nil` for
    the script itself.
  - `:line` and `:column`: the place in the text, counted from 1, or `nil` for a finding
    about the script as a whole.
  - `:excerpt`: that line of the script or of the module, cut off after 160 characters,
    or `nil`. A character of the line that does something to a terminal or to a log
    is a space in it: a tab, the escape character and the other control characters,
    and the characters that turn the direction of text around. So `:column` counts to
    the same character of the excerpt as of the line.

  The message and the hint have a space for such a character as well, so a diagnostic
  can be printed and logged as it is, whatever the script holds.
  """
  @type t :: %__MODULE__{
          severity: :error | :warning,
          message: String.t(),
          hint: String.t() | nil,
          file: String.t() | nil,
          module: String.t() | nil,
          line: pos_integer | nil,
          column: pos_integer | nil,
          excerpt: String.t() | nil
        }

  @doc ~S"""
  The diagnostic as text: the message, the place, and the line of the script with a
  marker under the place.

  A script that was compiled without a name for its file is called `script`, and a
  script module whose file has no name is called by its own name.

  ## Examples

      iex> {:error, [diagnostic]} = Ampule.compile("1 +", %Ampule.Dialect{})
      iex> diagnostic |> Ampule.Diagnostic.format() |> String.split("\n")
      [
        "** (compile error) syntax error: the text ends where more is expected",
        "    script:1:3",
        "      |",
        "    1 | 1 +",
        "      |   ^"
      ]

  """
  @spec format(t) :: String.t()
  def format(%__MODULE__{} = diagnostic) do
    kind = if diagnostic.severity == :warning, do: "warning", else: "compile error"
    hint = if diagnostic.hint, do: ", " <> diagnostic.hint, else: ""
    head = "** (#{kind}) " <> diagnostic.message <> hint

    place =
      Ampule.Report.place_lines(
        diagnostic.file || diagnostic.module || "script",
        diagnostic.line,
        diagnostic.column,
        nil,
        diagnostic.excerpt
      )

    Enum.join([head | place], "\n")
  end
end
