defmodule Ampule.Library.Kernel do
  import Bitwise, only: [bsr: 2]

  alias Ampule.Exposed
  alias Ampule.Library
  alias Ampule.Library.Docs
  alias Ampule.Library.Tools
  alias Ampule.Limits
  alias Ampule.Render

  @table [
    {:native, "round(number)", "The whole number that is nearest to a number.",
     [{"round(2.5)", "3"}, {"round(-2.4)", "-2"}], "1"},
    {:native, "trunc(number)", "The whole part of a number.",
     [{"trunc(2.9)", "2"}, {"trunc(-2.9)", "-2"}], "1"},
    {:native, "floor(number)", "The largest whole number that is not above a number.",
     [{"floor(2.9)", "2"}, {"floor(-2.1)", "-3"}], "1"},
    {:native, "ceil(number)", "The smallest whole number that is not below a number.",
     [{"ceil(2.1)", "3"}, {"ceil(-2.9)", "-2"}], "1"},
    {:native, "min(first, second)",
     "The smaller of two numbers, or of two texts the one that comes first. Of two that are equal it gives the first.",
     [{"min(3, 2.5)", "2.5"}, {~S|min("pear", "apple")|, ~S|"apple"|}],
     "1, and 1 for every 8 bytes of text that is compared"},
    {:native, "max(first, second)",
     "The larger of two numbers, or of two texts the one that comes last. Of two that are equal it gives the first.",
     [
       {"max(3, 2.5)", "3"},
       {~S|max(1, "one")|, :error,
        ~S|only two numbers or two pieces of text can be ordered, but this is 1 and "one"|}
     ], "1, and 1 for every 8 bytes of text that is compared"},
    {:native, "put_elem(tuple, index, value)",
     "A tuple with another value at one of its places, counted from 0.",
     [{~S|put_elem({1, 2, 3}, 0, "one")|, ~S|{"one", 2, 3}|}],
     "1 for every 8 elements of the tuple"},
    {:native, "to_string(value)",
     "A text, a number or an atom as text, as `\#{}` puts it into a text. `nil` is the empty text.",
     [{"to_string(42)", ~S|"42"|}, {"to_string(:ok)", ~S|"ok"|}, {"to_string(nil)", ~S|""|}],
     "1 for every 16 bytes, and for a whole number what `Integer.to_string/1` costs"},
    {:native, "inspect(value)",
     "A value as a script writes it, as text. A value that takes more than about 1,000 characters is cut, and so is what lies more than 16 lists, tuples or maps deep: the text says so with `...`.",
     [
       {~S|inspect(%{name: "ada", tags: [:a, :b]})|, ~S|"%{name: \"ada\", tags: [:a, :b]}"|},
       {~S|inspect("a text")|, ~S|"\"a text\""|}
     ],
     "1 for every 2 bytes of the result, and 1 for every 4 bytes of a whole number of more than 1,024 bits that the text has only the start of"},
    {:script, "then(value, function)",
     "Calls a function with a value, and gives what the function gives. It lets a function value stand in a chain of `|>`.",
     [{"21 |> then(fn n -> n * 2 end)", "42"}]}
  ]

  @script ~S"""
  def then(value, function) when is_function(function, 1), do: function.(value)
  """

  @moduledoc Docs.page(
               nil,
               """
               The functions of the library that are called without a module.

               They are part of the language. No dialect can leave them out, and neither a
               function of a script nor a command of a dialect can have the name of one. The
               functions that a guard can use, such as `length/1` and `is_list/1`, are described
               with the language, in `Ampule.Dialect`.
               """,
               @table
             )

  # The characters that inspect/1 shows of a value before it cuts.
  @shown 1_000

  @doc false
  @spec __library__() :: %{functions: [Docs.entry()], script: String.t()}
  def __library__, do: %{functions: Docs.entries(@table), script: @script}

  @doc false
  @spec call(atom, [term], Limits.t()) :: Tools.result()
  def call(function, [number], _limits)
      when function in [:round, :trunc, :floor, :ceil] and is_integer(number),
      do: {:ok, number}

  def call(:round, [number], limits) when is_float(number), do: Tools.whole(round(number), limits)
  def call(:trunc, [number], limits) when is_float(number), do: Tools.whole(trunc(number), limits)
  def call(:floor, [number], limits) when is_float(number), do: Tools.whole(floor(number), limits)
  def call(:ceil, [number], limits) when is_float(number), do: Tools.whole(ceil(number), limits)

  # Of two that are equal, both give the first, as in Elixir.
  def call(:min, [first, second], _limits) when is_number(first) and is_number(second),
    do: {:ok, if(second < first, do: second, else: first)}

  def call(:max, [first, second], _limits) when is_number(first) and is_number(second),
    do: {:ok, if(second > first, do: second, else: first)}

  def call(:min, [first, second], _limits) when is_binary(first) and is_binary(second),
    do: {:ok, if(second < first, do: second, else: first), shared(first, second)}

  def call(:max, [first, second], _limits) when is_binary(first) and is_binary(second),
    do: {:ok, if(second > first, do: second, else: first), shared(first, second)}

  def call(function, [first, second], _limits) when function in [:min, :max],
    do: {:error, :not_ordered, [first, second]}

  def call(:put_elem, [tuple, index, value], _limits)
      when is_tuple(tuple) and is_integer(index) and index >= 0 and index < tuple_size(tuple),
      do: {:ok, put_elem(tuple, index, value), bsr(tuple_size(tuple), 3)}

  def call(:put_elem, [tuple, index, _value], _limits)
      when is_tuple(tuple) and is_integer(index) do
    needs =
      if tuple_size(tuple) == 0,
        do: "a tuple that is not empty",
        else: "an index from 0 to #{tuple_size(tuple) - 1} as its second argument"

    {:error, :bad_argument,
     ["put_elem", needs, if(tuple_size(tuple) == 0, do: tuple, else: index)]}
  end

  def call(function, [value], limits) when function in [:to_string, :inspect],
    do: show(function, [value], %{}, limits)

  def call(function, arguments, _limits), do: Library.refuse("Kernel", function, arguments)

  @doc false
  # to_string and inspect, with what the dialect shares with its scripts: a
  # struct of the host is shown as its dialect says.
  @spec show(:to_string | :inspect, [term], Exposed.shared(), Limits.t()) :: Tools.result()
  def show(:to_string, [value], shared, limits) do
    case Exposed.text(shared, value, limits) do
      :none -> as_text(value, limits)
      result -> result
    end
  end

  def show(:inspect, [value], shared, _limits) do
    # The room that the value took is the text and what looking into its
    # large maps took.
    {text, room} = Render.measured(value, @shown, shared)
    {:ok, text, 1 + bsr(max(room, byte_size(text)), 1)}
  end

  def show(function, arguments, _shared, _limits),
    do: Library.refuse("Kernel", function, arguments)

  # Comparing two texts looks at the bytes that they share.
  defp shared(first, second), do: bsr(min(byte_size(first), byte_size(second)), 3)

  defp as_text(text, _limits) when is_binary(text), do: {:ok, text}

  defp as_text(integer, limits) when is_integer(integer),
    do: Library.Integer.text(integer, "to_string", limits)

  defp as_text(float, _limits) when is_float(float), do: {:ok, Float.to_string(float), 2}
  defp as_text(nil, _limits), do: {:ok, ""}
  defp as_text(boolean, _limits) when is_boolean(boolean), do: {:ok, Atom.to_string(boolean)}

  defp as_text(value, _limits) do
    case Tools.name(value) do
      nil -> {:error, :bad_argument, ["to_string", "a text, a number or an atom", value]}
      name -> {:ok, name}
    end
  end
end
