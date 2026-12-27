defmodule Ampule.Modules do
  @moduledoc false
  # The script modules of a script: found, fetched and parsed before the script
  # is compiled.
  #
  # A script names a module in an import line, in a call such as
  # Routing.target(x) and in &Routing.target/1. The loader of the host is asked
  # for the text of every such name that is written like the name of a module
  # and is no module of the library. A module names others in the same ways, and
  # those are fetched as well, each once, in the order in which they are named.
  #
  # The loader is code of the host, and what it is asked depends on the text of
  # a script. So the questions are few: a script is built from 16 modules at
  # the most, a name that the loader does not have ends the compilation, and a
  # name is 255 bytes at the most. The texts count against the limit for the
  # size of a script, together with the script.
  #
  # A module is one defmodule with imports and functions in it. What comes out
  # of here is the body of each, which the compiler makes part of the program.

  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Suggest
  alias Ampule.Syntax

  @most 16
  @name_bytes 255

  @typedoc ~S"""
  A module as it was fetched: its name, its text, the name of its file when the
  loader gave one, the digest of its text, and the imports and functions in it.
  """
  @type loaded :: %{
          name: String.t(),
          source: String.t(),
          file: String.t() | nil,
          digest: binary,
          body: [Syntax.form()]
        }

  @typedoc "The module that a mistake is in: its name, its text and the name of its file."
  @type unit :: %{name: String.t(), source: String.t(), file: String.t() | nil}

  @typedoc "What is wrong, where, and in which module. For the script itself the module is nil."
  @type error :: {Syntax.position() | nil, String.t(), String.t() | nil, unit | nil}

  @doc "How many script modules a script can be built from."
  @spec most() :: pos_integer
  def most, do: @most

  @doc ~S"""
  Whether a text is written like the name of a script module, as Routing or
  Billing.Rates are, and is 255 bytes long at the most.
  """
  @spec name?(term) :: boolean
  def name?(name) when is_binary(name) and byte_size(name) <= @name_bytes,
    do: name |> String.split(".") |> Enum.all?(&part?/1)

  def name?(_other), do: false

  defp part?(<<first, rest::binary>>) when first in ?A..?Z, do: rest?(rest)
  defp part?(_other), do: false

  defp rest?(<<>>), do: true

  defp rest?(<<character, rest::binary>>)
       when character in ?a..?z or character in ?A..?Z or character in ?0..?9 or
              character == ?_,
       do: rest?(rest)

  defp rest?(_other), do: false

  @doc ~S"""
  Fetches the modules that the forms of a script name, and those that they name.

  The number is the size of the script in bytes. Without a loader nothing is
  fetched, and the compiler says which module is not there.

  Raises ArgumentError when the loader gives something that is neither a text
  nor :error.
  """
  @spec load([Syntax.form()], Ampule.loader() | nil, non_neg_integer, Limits.t()) ::
          {:ok, [loaded]} | {:error, error}
  def load(_forms, nil, _bytes, %Limits{}), do: {:ok, []}

  def load(forms, loader, bytes, %Limits{} = limits)
      when is_list(forms) and is_function(loader, 1) and is_integer(bytes) do
    state = %{loader: loader, limits: limits, bytes: bytes, loaded: [], names: %{}}
    {:ok, fetch(named(forms, nil), state)}
  catch
    {:module_error, error} -> {:error, error}
  end

  # The names that wait to be fetched, each with the place where it is written
  # and the module that it is written in.
  defp fetch([], state), do: Enum.reverse(state.loaded)

  defp fetch([{name, at, from} | queue], state) do
    cond do
      is_map_key(state.names, name) ->
        fetch(queue, state)

      map_size(state.names) >= @most ->
        fail(
          at,
          "a script is built from #{@most} script modules at the most, " <>
            "and #{name} would be one more",
          nil,
          from
        )

      true ->
        module = asked(name, at, from, state)

        state = %{
          state
          | names: Map.put(state.names, name, true),
            loaded: [module | state.loaded],
            bytes: state.bytes + byte_size(module.source)
        }

        fetch(queue ++ named(module.body, Map.take(module, [:name, :source, :file])), state)
    end
  end

  defp asked(name, at, from, state) do
    case state.loader.(name) do
      {:ok, source} when is_binary(source) ->
        fetched(name, source, nil, {at, from}, state)

      {:ok, source, [file: file]} when is_binary(source) and is_binary(file) ->
        if not (String.valid?(file) and byte_size(file) <= @name_bytes),
          do: unusable(name, "a name of a file that is no text of #{@name_bytes} bytes or fewer")

        fetched(name, source, file, {at, from}, state)

      :error ->
        best = Suggest.closest(name, Library.modules())
        fail(at, "module #{name} is not available", best && "did you mean #{best}?", from)

      other ->
        unusable(name, inspect(other, limit: 5, printable_limit: 60))
    end
  end

  @spec unusable(String.t(), String.t()) :: no_return
  defp unusable(name, given) do
    raise ArgumentError,
          "a loader gives {:ok, text} or {:ok, text, file: name} for a module that it has " <>
            "and :error for one that it has not. Asked for #{name}, it gave: " <> given
  end

  defp fetched(name, source, file, {at, from}, state) do
    if state.bytes + byte_size(source) > state.limits.source_bytes do
      fail(
        at,
        "the script and its modules are larger than #{state.limits.source_bytes} bytes together",
        "the module #{name} is the one that goes over",
        from
      )
    end

    %{
      name: name,
      source: source,
      file: file,
      digest: :crypto.hash(:sha256, source),
      body: body(%{name: name, source: source, file: file}, state.limits)
    }
  end

  # What stands inside the defmodule of a text: imports and functions.
  defp body(%{name: name, source: source} = unit, limits) do
    case Syntax.parse(source, limits, "module") do
      {:ok, [{:call, _at, "defmodule", [{:other, name_at, {:module, names}}], [{"do", body}]}]} ->
        written = Enum.join(names, ".")

        if written != name do
          fail(
            name_at,
            "this is the module #{cut(written)}, and it was fetched as #{name}",
            nil,
            unit
          )
        end

        body |> statements() |> Enum.map(&member!(&1, unit))

      {:ok, forms} ->
        fail(
          place(forms),
          "a script module is one defmodule with its functions in it, " <>
            "as in defmodule #{name} do ... end",
          nil,
          unit
        )

      {:error, {at, message, hint}} ->
        fail(at, message, hint, unit)
    end
  end

  defp statements({:block, _at, forms}), do: forms
  defp statements(nil), do: []
  defp statements(form), do: [form]

  defp member!({:def, _at, _kind, _name, _parameters, _guard, _body} = definition, _unit),
    do: definition

  defp member!({:call, _at, "import", _args, _blocks} = import, _unit), do: import

  defp member!(form, unit) do
    fail(
      position(form),
      "a script module holds functions, and this is none",
      "what is done when a script runs stands in the script, or in a function",
      unit
    )
  end

  # Clauses where the functions of a module stand, as in defmodule M do x -> 1 end,
  # are the one form without a place of its own: they have that of the first.
  defp position({:clauses, [clause | _rest]}), do: elem(clause, 1)
  defp position(form), do: elem(form, 1)

  # The place of what stands where the one defmodule should: the second form,
  # or the first one when that is no defmodule.
  defp place([{:call, _at, "defmodule", _args, _blocks}, second | _rest]), do: elem(second, 1)
  defp place([first | _rest]), do: elem(first, 1)
  defp place([]), do: {1, 1}

  # The names of modules in forms, in the order in which they are written, each
  # with its place. A name of the library is none of them, and neither is one
  # that is not written like the name of a module.
  defp named(forms, from) do
    for {names, at} <- forms |> found([]) |> Enum.reverse(),
        name = Enum.join(names, "."),
        name?(name) and name != "Kernel" and name not in Library.modules(),
        do: {name, at, from}
  end

  defp found({:remote, at, {:module, _module_at, names}, _name, args, _brackets?}, found),
    do: found(args, [{names, at} | found])

  defp found({:capture, at, {:remote, {:module, _at, names}, _name, _arity}}, found),
    do: [{names, at} | found]

  defp found({:call, at, "import", [{:other, _at, {:module, names}} | rest], _blocks}, found),
    do: found(rest, [{names, at} | found])

  # A form is made of tuples and lists, and nothing that a script writes out is
  # one of the two inside a form.
  defp found(form, found) when is_tuple(form), do: form |> Tuple.to_list() |> found(found)
  defp found([first | rest], found), do: found(rest, found(first, found))
  defp found(_other, found), do: found

  # A name in a message, cut to a length that fits a line.
  defp cut(name) when byte_size(name) <= 60, do: name
  defp cut(name), do: String.slice(name, 0, 57) <> "..."

  @spec fail(Syntax.position() | nil, String.t(), String.t() | nil, map | nil) :: no_return
  defp fail(at, message, hint, unit), do: throw({:module_error, {at, message, hint, unit}})
end
