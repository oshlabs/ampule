defmodule Ampule.Type do
  @moduledoc false
  # The types of a signature: of the parameters and the result of a command, and
  # of the values of the context.
  #
  # A dialect author writes a type the way a typespec is written:
  #
  #     any                    any value that can pass the door
  #     0..100                 a whole number in that range
  #     integer                any whole number
  #     float
  #     boolean, nil, :name    these atoms
  #     atom                   any atom, of the vocabulary or made up by a script
  #     text, text(max: 64)    a text, of at most that many bytes
  #     [type]                 a list of values of that type
  #     [name: type, ...]      options: only these keys, each at most once
  #     {type, type}           a tuple
  #     map, %{name: type}     any map, or a map that has at least these keys
  #     Module.t()             a struct that the dialect exposes
  #     a | b                  a value that either type accepts
  #
  # parse/2 takes the quoted form of what was written and gives the type as plain
  # data. The rest of this module works on that data: check/2 says whether a
  # value of a script is of a type, format/1 writes a type as it was written,
  # words/1 says it in words for a message, atoms/1 lists the atoms written in
  # it, which belong to the vocabulary, and spec/2 gives the typespec for the
  # function of a command.
  #
  # A value is checked in the form a script holds it in. So :atom accepts an
  # atom of Elixir and a script atom, and a name that is written in a type is
  # compared as the Elixir atom, which it is in every dialect that has the type.

  import Ampule.Walk, only: [is_exposed: 1, is_plain_map: 1]

  alias Ampule.Symbol

  @type t ::
          :any
          | :integer
          | {:integer, integer, integer}
          | :float
          | :boolean
          | :atom
          | {:literal, atom}
          | {:text, pos_integer | nil}
          | {:list, t}
          | {:options, [{atom, t}, ...]}
          | {:tuple, [t]}
          | :map
          | {:map, [{atom, t}, ...]}
          | {:struct, module}
          | {:union, [t, ...]}

  @named %{
    any: :any,
    integer: :integer,
    float: :float,
    boolean: :boolean,
    atom: :atom,
    map: :map
  }

  # What somebody who knows typespecs may write, and what it is called here.
  @other_names %{
    string: "text",
    binary: "text",
    bitstring: "text",
    charlist: "text",
    str: "text",
    term: "any",
    number: "float, or a range such as 0..100, or both with |",
    int: "a range such as 0..100",
    pos_integer: "a range such as 1..100",
    non_neg_integer: "a range such as 0..100",
    neg_integer: "a range such as -100..-1",
    bool: "boolean",
    list: "[any]",
    keyword: "[name: type]",
    tuple: "{type, type}"
  }

  @the_types "any, integer, a range such as 0..100, float, boolean, atom, text, text(max: n), " <>
               "nil, an atom such as :ok, [type], [name: type], {type, type}, map, " <>
               "%{name: type}, Module.t() for a struct, and type | type"

  # ------------------------------------------------------------ from what is written

  @doc ~S"""
  The type that a quoted piece of a signature stands for, or what is wrong with
  it, in words.

  The name of a module in it, as in `SIP.URI.t()`, is read where the signature
  stands: `env` says what its aliases mean.
  """
  @spec parse(Macro.t(), Macro.Env.t() | nil) :: {:ok, t} | {:error, String.t()}
  def parse(quoted, env \\ nil) do
    {:ok, quoted |> modules(env) |> type()}
  catch
    {:not_a_type, message} -> {:error, message}
  end

  @spec no(String.t()) :: no_return
  defp no(message), do: throw({:not_a_type, message})

  # Every name of a module as the module that it is.
  defp modules(quoted, nil), do: quoted

  defp modules(quoted, env) do
    Macro.prewalk(quoted, fn
      {:__aliases__, _meta, _parts} = name -> Macro.expand(name, env)
      other -> other
    end)
  end

  defp type({:text, _meta, args}) when is_atom(args) or args == [], do: {:text, nil}
  defp type({:text, _meta, [[max: max]]}) when is_integer(max) and max > 0, do: {:text, max}

  defp type({:text, _meta, _args}),
    do: no("text takes one option, a number of bytes above 0, as in text(max: 64)")

  defp type({name, _meta, args}) when is_map_key(@named, name) and (is_atom(args) or args == []),
    do: Map.fetch!(@named, name)

  defp type({:.., _meta, [low, high]}) do
    case {whole(low), whole(high)} do
      {{:ok, low}, {:ok, high}} when low <= high -> {:integer, low, high}
      _other -> no("a range is two whole numbers, the lower one first, as in 0..100")
    end
  end

  defp type({:..//, _meta, _args}), do: no("a range in a type has no step")

  defp type({:|, _meta, [left, right]}) do
    case Enum.uniq(alternatives(type(left)) ++ alternatives(type(right))) do
      [one] -> one
      several -> {:union, several}
    end
  end

  defp type({:%{}, _meta, []}), do: :map

  defp type({:%{}, _meta, pairs}) when is_list(pairs) do
    if named?(pairs),
      do: {:map, named(pairs, "a key of a map")},
      else: no("a map type names keys that are atoms, as in %{name: text}")
  end

  defp type({:{}, _meta, elements}) when is_list(elements),
    do: {:tuple, Enum.map(elements, &type/1)}

  defp type({{:., _, [{:__aliases__, _, [:String]}, :t]}, _meta, []}),
    do: no("String.t() is written as text")

  defp type({{:., _, [{:__aliases__, _, parts}, :t]}, _meta, []}) when is_list(parts) do
    no(
      "#{Enum.map_join(parts, ".", &to_string/1)}.t() is the type of a struct, " <>
        "and stands in a signature of a dialect module"
    )
  end

  defp type({{:., _, [String, :t]}, _meta, []}), do: no("String.t() is written as text")

  defp type({{:., _, [module, :t]}, _meta, []})
       when is_atom(module) and module not in [nil, true, false],
       do: {:struct, module}

  defp type({name, _meta, args}) when is_atom(name) and (is_atom(args) or is_list(args)) do
    case @other_names do
      %{^name => ours} -> no("#{name} is not a type of a signature. Write #{ours}")
      _unknown -> no("#{name} is not a type of a signature. The types are #{@the_types}")
    end
  end

  # A tuple of two is written out in a quoted form as it is.
  defp type({left, right}), do: {:tuple, [type(left), type(right)]}

  defp type(:__struct__), do: no("the atom :__struct__ cannot be in a signature")
  defp type(atom) when is_atom(atom), do: {:literal, atom}

  defp type([]), do: no("[] is not a type. A list of anything is [any]")

  defp type([element] = list) do
    if named?(list), do: {:options, named(list, "an option")}, else: {:list, type(element)}
  end

  defp type(list) when is_list(list) do
    if named?(list),
      do: {:options, named(list, "an option")},
      else:
        no(
          "a list type has one type inside, as in [text], or names with types, as in [retry: 0..5]"
        )
  end

  defp type(number) when is_integer(number),
    do: no("a whole number in a type is a range, as in #{number}..#{number}")

  defp type(_other), do: no("this is not a type of a signature. The types are #{@the_types}")

  defp whole(number) when is_integer(number), do: {:ok, number}
  defp whole({:-, _meta, [number]}) when is_integer(number), do: {:ok, -number}
  defp whole({:+, _meta, [number]}) when is_integer(number), do: {:ok, number}
  defp whole(_other), do: :error

  defp alternatives({:union, types}), do: types
  defp alternatives(type), do: [type]

  defp named?(pairs),
    do: Enum.all?(pairs, &match?({name, _type} when is_atom(name), &1))

  defp named(pairs, what) do
    names = Keyword.keys(pairs)

    cond do
      :__struct__ in names -> no("the atom :__struct__ cannot be in a signature")
      names != Enum.uniq(names) -> no("#{what} is named once, and #{twice(names)} stands twice")
      true -> Enum.map(pairs, fn {name, quoted} -> {name, type(quoted)} end)
    end
  end

  defp twice(names), do: names |> Kernel.--(Enum.uniq(names)) |> hd() |> inspect()

  @doc ~S"""
  Whether a term is a type as parse/1 gives it. For a description of a dialect
  that was written by hand.
  """
  @spec valid?(term) :: boolean
  def valid?(type) when type in [:any, :integer, :float, :boolean, :atom, :map], do: true
  def valid?({:integer, low, high}), do: is_integer(low) and is_integer(high) and low <= high
  def valid?({:literal, atom}), do: is_atom(atom) and atom != :__struct__
  def valid?({:text, max}), do: is_nil(max) or (is_integer(max) and max > 0)
  def valid?({:list, type}), do: valid?(type)
  def valid?({:tuple, types}), do: is_list(types) and Enum.all?(types, &valid?/1)
  def valid?({:union, types}), do: is_list(types) and types != [] and Enum.all?(types, &valid?/1)
  def valid?({:struct, module}), do: is_atom(module) and module not in [nil, true, false]

  def valid?({kind, pairs}) when kind in [:options, :map] do
    is_list(pairs) and pairs != [] and
      Enum.all?(pairs, fn
        {name, type} -> is_atom(name) and name != :__struct__ and valid?(type)
        _other -> false
      end)
  end

  def valid?(_other), do: false

  # ------------------------------------------------------------ a value against a type

  @doc ~S"""
  Whether a value, in the form a script holds it in, is of the type.

  It never raises, whatever the value is, and it looks at no more of the value
  than the type names.
  """
  @spec check(t, term) :: boolean
  def check(:any, _value), do: true

  def check({:integer, low, high}, value),
    do: is_integer(value) and value >= low and value <= high

  def check(:integer, value), do: is_integer(value)
  def check(:float, value), do: is_float(value)
  def check(:boolean, value), do: is_boolean(value)
  def check(:atom, value), do: is_atom(value) or is_struct(value, Symbol)
  def check({:literal, atom}, value), do: value === atom
  def check({:text, nil}, value), do: is_binary(value)
  def check({:text, max}, value), do: is_binary(value) and byte_size(value) <= max
  def check({:list, type}, value), do: all?(value, type)
  def check({:options, pairs}, value), do: options?(value, pairs, [])

  def check({:tuple, types}, value),
    do: is_tuple(value) and tuple_size(value) == length(types) and elements?(types, value, 1)

  def check(:map, value), do: is_plain_map(value)
  def check({:map, fields}, value), do: is_plain_map(value) and fields?(fields, value)

  # What a script holds as a struct has the shape of that struct: the door and
  # the struct syntax make no other.
  def check({:struct, module}, value),
    do: is_exposed(value) and :erlang.map_get(:__struct__, value) == module

  def check({:union, types}, value), do: Enum.any?(types, &check(&1, value))
  def check(_type, _value), do: false

  defp all?([], _type), do: true
  defp all?([value | rest], type), do: check(type, value) and all?(rest, type)
  defp all?(_not_a_list, _type), do: false

  # Options are pairs of a name and a value. Each name is one of those that the
  # type has, and stands once.
  defp options?([], _pairs, _seen), do: true

  defp options?([{name, value} | rest], pairs, seen) when is_atom(name) do
    case List.keyfind(pairs, name, 0) do
      {_name, type} ->
        name not in seen and check(type, value) and options?(rest, pairs, [name | seen])

      nil ->
        false
    end
  end

  defp options?(_other, _pairs, _seen), do: false

  defp elements?([], _tuple, _index), do: true

  defp elements?([type | types], tuple, index),
    do: check(type, :erlang.element(index, tuple)) and elements?(types, tuple, index + 1)

  defp fields?([], _map), do: true

  defp fields?([{name, type} | fields], map) do
    case map do
      %{^name => value} -> check(type, value) and fields?(fields, map)
      _missing -> false
    end
  end

  # ------------------------------------------------------------ a type as text

  @doc ~S"""
  The type as a dialect author writes it.
  """
  @spec format(t) :: String.t()
  def format(type) when type in [:any, :integer, :float, :boolean, :atom, :map],
    do: Atom.to_string(type)

  def format({:integer, low, high}), do: "#{low}..#{high}"
  def format({:literal, atom}), do: inspect(atom)
  def format({:text, nil}), do: "text"
  def format({:text, max}), do: "text(max: #{max})"
  def format({:list, type}), do: "[#{format(type)}]"
  def format({:options, pairs}), do: "[#{pairs(pairs)}]"
  def format({:tuple, types}), do: "{#{Enum.map_join(types, ", ", &format/1)}}"
  def format({:map, fields}), do: "%{#{pairs(fields)}}"
  def format({:struct, module}), do: inspect(module) <> ".t()"
  def format({:union, types}), do: Enum.map_join(types, " | ", &format/1)

  defp pairs(pairs),
    do: Enum.map_join(pairs, ", ", fn {name, type} -> "#{key(name)}: #{format(type)}" end)

  # A name as it stands before a colon: name, or "any other name".
  defp key(name) do
    case inspect(name) do
      ":" <> written -> written
      written -> written
    end
  end

  @doc ~S"""
  The type in words, for the sentence "... must be ...".
  """
  @spec words(t) :: String.t()
  def words(:any), do: "any value"
  def words(:integer), do: "a whole number"
  def words({:integer, same, same}), do: "the number #{same}"
  def words({:integer, low, high}), do: "a whole number from #{low} to #{high}"
  def words(:float), do: "a float"
  def words(:boolean), do: "true or false"
  def words(:atom), do: "an atom"
  def words({:literal, atom}), do: inspect(atom)
  def words({:text, nil}), do: "a text"
  def words({:text, max}), do: "a text of at most #{max} bytes"
  def words(:map), do: "a map"
  def words({:struct, module}), do: "a struct " <> inspect(module)

  def words({:union, types} = union) do
    if Enum.all?(types, &simple?/1) do
      {last, first} = List.pop_at(Enum.map(types, &words/1), -1)
      Enum.join(first, ", ") <> " or " <> last
    else
      "of the form " <> format(union)
    end
  end

  def words(type), do: "of the form " <> format(type)

  defp simple?({kind, _}) when kind in [:list, :options, :tuple, :map, :union], do: false
  defp simple?(_type), do: true

  # ------------------------------------------------------------ what a type holds

  @doc ~S"""
  The atoms that are written in a type: the names that stand for themselves, and
  the names of options and of keys. They belong to the vocabulary of the dialect.
  """
  @spec atoms(t) :: [atom]
  def atoms({:literal, atom}), do: [atom]
  def atoms({:list, type}), do: atoms(type)
  def atoms({kind, types}) when kind in [:tuple, :union], do: Enum.flat_map(types, &atoms/1)

  def atoms({kind, pairs}) when kind in [:options, :map],
    do: Enum.flat_map(pairs, fn {name, type} -> [name | atoms(type)] end)

  def atoms(_type), do: []

  @doc ~S"""
  The structs that are written in a type. A dialect that has the type exposes
  them.
  """
  @spec structs(t) :: [module]
  def structs({:struct, module}), do: [module]
  def structs(type), do: Enum.flat_map(inner(type), &structs/1)

  @doc ~S"""
  Whether the type shows a whole number without a range.
  """
  @spec unranged?(t) :: boolean
  def unranged?(:integer), do: true
  def unranged?(type), do: Enum.any?(inner(type), &unranged?/1)

  @doc ~S"""
  Whether a value of the type can carry a whole number that no range covers,
  inside a part that the type leaves open: any, or a map.
  """
  @spec open?(t) :: boolean
  def open?(type) when type in [:any, :map], do: true
  def open?({:map, _fields}), do: true
  def open?(type), do: Enum.any?(inner(type), &open?/1)

  defp inner({:list, type}), do: [type]
  defp inner({kind, types}) when kind in [:tuple, :union], do: types
  defp inner({kind, pairs}) when kind in [:options, :map], do: Keyword.values(pairs)
  defp inner(_type), do: []

  # ------------------------------------------------------------ a typespec

  @doc ~S"""
  The typespec for a value of the type as host code sees it, in quoted form.

  A value that comes from a script can be a script atom where the type says
  atom. A value that the host makes is an atom of Elixir there.
  """
  @spec spec(t, :from_script | :from_host) :: Macro.t()
  def spec(:any, _from), do: quote(do: term())
  def spec(:integer, _from), do: quote(do: integer())
  def spec({:integer, same, same}, _from), do: number(same)
  def spec({:integer, low, high}, _from), do: {:.., [], [number(low), number(high)]}
  def spec(:float, _from), do: quote(do: float())
  def spec(:boolean, _from), do: quote(do: boolean())
  def spec(:atom, :from_script), do: quote(do: atom() | Ampule.Symbol.t())
  def spec(:atom, :from_host), do: quote(do: atom())
  def spec({:literal, atom}, _from), do: atom
  def spec({:text, _max}, _from), do: quote(do: String.t())
  def spec({:list, type}, from), do: [spec(type, from)]
  def spec({:tuple, types}, from), do: {:{}, [], Enum.map(types, &spec(&1, from))}
  def spec(:map, _from), do: quote(do: map())
  def spec({:struct, module}, _from), do: quote(do: unquote(module).t())
  def spec({:union, types}, from), do: either(Enum.map(types, &spec(&1, from)))

  def spec({:options, pairs}, from),
    do: [either(Enum.map(pairs, fn {name, type} -> {name, spec(type, from)} end))]

  def spec({:map, fields}, from) do
    required = for {name, type} <- fields, do: {{:required, [], [name]}, spec(type, from)}
    {:%{}, [], required ++ [{{:optional, [], [quote(do: term())]}, quote(do: term())}]}
  end

  # A typespec has no number below zero, it has the minus sign and the number.
  defp number(number) when number < 0, do: {:-, [], [-number]}
  defp number(number), do: number

  defp either([one]), do: one
  defp either([first | rest]), do: {:|, [], [first, either(rest)]}
end
