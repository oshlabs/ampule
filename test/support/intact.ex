defmodule Ampule.Test.Intact do
  @moduledoc ~S"""
  Says what is wrong with a value that a script hands to the host of
  `Ampule.Test.Dialplan`.

  Code of a host uses a struct as it is: it reads the port of a URI as a number, and
  takes a call for one of its own calls. So a script must never hand over a struct that
  the host would not have made itself, and the fuzz test of structs holds every value
  that leaves a script to that. This module knows what such a value is. It was written
  apart from Ampule and looks at a term with Elixir alone.

  It also knows what a script cannot have: what is in a field that the dialect hides.
  The hosts of the fuzz tests put the word SECRET into every such field, and into
  nothing else. So that word outside of a hidden field is something that got out, and a
  call or an account without it is one that the host did not make.

  ## Examples

      iex> Ampule.Test.Intact.problems([%SIP.URI{host: "example.com"}, {1, "two"}])
      []

      iex> Ampule.Test.Intact.problems(%{uri: %SIP.URI{host: "example.com", port: 0}})
      ["a SIP.URI whose port is not one"]

      iex> Ampule.Test.Intact.problems(%PBX.Call{id: 7, secret: "made by a script"})
      ["a PBX.Call whose secret is not one"]

      iex> Ampule.Test.Intact.problems({:ok, "the SECRET of call 7"})
      ["a text with something hidden in it"]

  """

  alias Ampule.Dialect
  alias Ampule.Symbol
  alias Ampule.Test.Dialplan
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  # The fields of each struct of the dialect, as its defstruct has them.
  @fields %{
    URI => [:host, :params, :port, :scheme, :user],
    Params => [:source, :transport, :ttl],
    Call => [:id, :secret],
    Account => [:name, :password, :plan],
    Note => [:tags, :text]
  }

  # The texts for which the check of a note does not say :ok.
  @refused_notes ~w(raise throw exit other long lines bytes)

  @doc ~S"""
  What is wrong with a value that the host was handed, each thing once, or `[]`.

  ## Examples

      iex> Ampule.Test.Intact.problems(%PBX.Note{text: "fine", tags: [:tcp, %{1 => 2..3}]})
      []

      iex> note = %PBX.Note{text: "fine", tags: [self(), %SIP.Params{ttl: 0}]}
      iex> Ampule.Test.Intact.problems(note)
      ["something that is not data", "a SIP.Params whose ttl is not one"]

      iex> Ampule.Test.Intact.problems(Map.put(%PBX.Note{}, :extra, 1))
      ["a PBX.Note with other fields than it has"]

      iex> Ampule.Test.Intact.problems([~D[2026-12-26], %Ampule.Symbol{name: "tcp"}])
      ["a struct Date, which the dialect does not expose", "a script atom with the name of an atom of the vocabulary"]

  """
  @spec problems(term) :: [String.t()]
  def problems(term), do: term |> wrong() |> Enum.uniq()

  @doc ~S"""
  The number of structs of the dialect in a value.

  ## Examples

      iex> Ampule.Test.Intact.structs([%SIP.URI{host: "example.com"}, %{1 => %PBX.Note{}}])
      3

  """
  @spec structs(term) :: non_neg_integer
  def structs(term) when is_list(term), do: structs_of_list(term)
  def structs(term) when is_tuple(term), do: structs_of_list(Tuple.to_list(term))

  def structs(%{__struct__: module} = term) when is_map_key(@fields, module),
    do: 1 + structs_of_list(Map.values(Map.delete(term, :__struct__)))

  def structs(%{__struct__: _other}), do: 0
  def structs(term) when is_map(term), do: structs_of_list(Map.values(term))
  def structs(_term), do: 0

  defp structs_of_list([head | tail]), do: structs(head) + structs_of_list(tail)
  defp structs_of_list(_end), do: 0

  @doc ~S"""
  Starts to watch what code of the host is handed in this process.

  The commands of `Ampule.Test.Dialplan` show their arguments to `witness/1`, which
  does nothing in a process that does not watch.

  ## Examples

      iex> Ampule.Test.Intact.watch()
      iex> dialplan = [dialect: Ampule.Test.Dialplan, context: Ampule.Test.Dialplan.context()]
      iex> Ampule.eval(~S|echo(%SIP.URI{host: "example.com"}).port|, dialplan)
      {:ok, 5060}
      iex> Ampule.Test.Intact.seen()
      {2, []}

  """
  @spec watch() :: :ok
  def watch do
    Process.put(__MODULE__, {0, []})
    :ok
  end

  @doc ~S"""
  Looks at a value that code of the host was handed, when the process watches.

  ## Examples

      iex> Ampule.Test.Intact.witness(%PBX.Call{id: 0, secret: nil})
      :ok
      iex> Ampule.Test.Intact.seen()
      {0, []}

  """
  @spec witness(term) :: :ok
  def witness(value) do
    case Process.get(__MODULE__) do
      nil ->
        :ok

      {structs, problems} ->
        Process.put(__MODULE__, {structs + structs(value), wrong(value) ++ problems})
    end

    :ok
  end

  @doc ~S"""
  What `witness/1` has seen since `watch/0`: the number of structs of the dialect, and
  what was wrong, each thing once.

  ## Examples

      iex> Ampule.Test.Intact.watch()
      iex> Ampule.Test.Intact.witness([%PBX.Call{id: 0, secret: nil}, %PBX.Note{}])
      iex> Ampule.Test.Intact.seen()
      {2, ["a PBX.Call whose id is not one", "a PBX.Call whose secret is not one"]}

  """
  @spec seen() :: {structs :: non_neg_integer, problems :: [String.t()]}
  def seen do
    {structs, problems} = Process.get(__MODULE__, {0, []})
    {structs, Enum.uniq(problems)}
  end

  # ------------------------------------------------------------ what is wrong

  defp wrong(term) when is_binary(term) do
    if String.contains?(term, "SECRET"), do: ["a text with something hidden in it"], else: []
  end

  defp wrong(term) when is_number(term) or is_atom(term), do: []
  defp wrong([head | tail]) when is_list(tail), do: wrong(head) ++ wrong(tail)
  defp wrong([_head | _tail]), do: ["a list that does not end in a list"]
  defp wrong([]), do: []
  defp wrong(term) when is_tuple(term), do: wrong(Tuple.to_list(term))

  defp wrong(%{__struct__: Symbol} = symbol) do
    cond do
      map_size(symbol) != 2 or not is_binary(Map.get(symbol, :name)) ->
        ["a script atom that is not a name"]

      is_map_key(vocabulary(), symbol.name) ->
        ["a script atom with the name of an atom of the vocabulary"]

      true ->
        wrong(symbol.name)
    end
  end

  defp wrong(%{__struct__: Range} = range) do
    numbers = for field <- [:first, :last, :step], do: Map.get(range, field)

    if map_size(range) == 4 and Enum.all?(numbers, &is_integer/1) and range.step != 0,
      do: [],
      else: ["a range that is not one"]
  end

  defp wrong(%{__struct__: module} = struct) when is_map_key(@fields, module) do
    if Enum.sort(Map.keys(struct)) == [:__struct__ | Map.fetch!(@fields, module)],
      do: of_struct(struct),
      else: ["a #{inspect(module)} with other fields than it has"]
  end

  defp wrong(%{__struct__: module}) when is_atom(module),
    do: ["a struct #{inspect(module)}, which the dialect does not expose"]

  defp wrong(%{__struct__: _other}), do: ["a struct without a name"]

  defp wrong(term) when is_map(term),
    do: Enum.flat_map(term, fn {key, value} -> wrong(key) ++ wrong(value) end)

  defp wrong(_term), do: ["something that is not data"]

  # What the host counts on in each struct. A field that the dialect hides is
  # not looked into for what it hides: it may hold it.
  defp of_struct(%URI{} = uri) do
    rules("SIP.URI",
      scheme: uri.scheme in [:sip, :sips],
      user: uri.user == nil or name?(uri.user),
      host: name?(uri.host),
      port: is_integer(uri.port) and uri.port >= 1 and uri.port <= 65_535,
      params: is_struct(uri.params, Params)
    ) ++ wrong(uri.user) ++ wrong(uri.host) ++ wrong(uri.params)
  end

  defp of_struct(%Params{} = params) do
    rules("SIP.Params",
      transport: params.transport in [:udp, :tcp, :tls],
      ttl:
        params.ttl == nil or (is_integer(params.ttl) and params.ttl >= 1 and params.ttl <= 255),
      source: params.source == nil or hidden?(params.source)
    )
  end

  # A call and an account are made by the host alone.
  defp of_struct(%Call{} = call) do
    rules("PBX.Call", id: is_integer(call.id) and call.id > 0, secret: hidden?(call.secret))
  end

  defp of_struct(%Account{} = account) do
    rules("PBX.Account",
      name: is_binary(account.name),
      plan: account.plan in [:free, :paid],
      password: hidden?(account.password)
    ) ++ wrong(account.name)
  end

  defp of_struct(%Note{} = note) do
    rules("PBX.Note", text: is_binary(note.text) and note.text not in @refused_notes) ++
      wrong(note.text) ++ wrong(note.tags)
  end

  defp rules(name, rules) do
    for {field, false} <- rules, do: "a #{name} whose #{field} is not one"
  end

  defp name?(text), do: is_binary(text) and Regex.match?(~r/\A[a-z0-9.-]{1,64}\z/, text)

  defp hidden?(text), do: is_binary(text) and String.contains?(text, "SECRET")

  defp vocabulary, do: Dialect.names(Dialplan.__dialect__())
end
