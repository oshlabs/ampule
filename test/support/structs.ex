defmodule SIP.Params do
  @moduledoc false
  # The parameters of a SIP URI, for the tests of structs. The field source is
  # one that the dialect of the tests keeps to itself.

  defstruct transport: :udp, ttl: nil, source: nil

  @type t :: %__MODULE__{
          transport: :udp | :tcp | :tls,
          ttl: 1..255 | nil,
          source: String.t() | nil
        }

  @spec validate(term) :: :ok | {:error, String.t()}
  def validate(%__MODULE__{transport: transport, ttl: ttl, source: source}) do
    cond do
      transport not in [:udp, :tcp, :tls] -> {:error, "transport is :udp, :tcp or :tls"}
      not (is_nil(ttl) or (is_integer(ttl) and ttl in 1..255)) -> {:error, "ttl is from 1 to 255"}
      not (is_nil(source) or is_binary(source)) -> {:error, "source is a text"}
      true -> :ok
    end
  end

  def validate(_other), do: {:error, "this is not the parameters of a URI"}
end

defmodule SIP.URI do
  @moduledoc false
  # A SIP URI, for the tests of structs: a struct with a struct inside, with a
  # key that must be given, and with a rule about its content.

  alias SIP.Params

  @enforce_keys [:host]
  defstruct scheme: :sip, user: nil, host: nil, port: 5060, params: %Params{}

  @type t :: %__MODULE__{
          scheme: :sip | :sips,
          user: String.t() | nil,
          host: String.t(),
          port: 1..65_535,
          params: Params.t()
        }

  @doc "Whether a term is a URI that host code can use as it is."
  @spec valid?(term) :: boolean
  def valid?(term), do: validate(term) == :ok

  @spec validate(term) :: :ok | {:error, String.t()}
  def validate(%__MODULE__{} = uri) when map_size(uri) == 6 do
    cond do
      uri.scheme not in [:sip, :sips] -> {:error, "scheme is :sip or :sips"}
      not (is_nil(uri.user) or name?(uri.user)) -> {:error, "user is a name or nil"}
      not name?(uri.host) -> {:error, "host is a name"}
      not (is_integer(uri.port) and uri.port in 1..65_535) -> {:error, "port is from 1 to 65535"}
      not is_struct(uri.params, Params) -> {:error, "params are the parameters of a URI"}
      true -> Params.validate(uri.params)
    end
  end

  def validate(_other), do: {:error, "this is not a URI"}

  # A name is a short text of letters, digits, dots and dashes: nothing that
  # could start a header of its own.
  defp name?(text) when is_binary(text) and byte_size(text) in 1..64 do
    for <<char <- text>>, reduce: true do
      name? -> name? and (char in ?a..?z or char in ?0..?9 or char in [?., ?-])
    end
  end

  defp name?(_other), do: false

  @spec to_string(t) :: String.t()
  def to_string(%__MODULE__{} = uri) do
    user = if uri.user, do: uri.user <> "@", else: ""
    "#{uri.scheme}:#{user}#{uri.host}:#{uri.port};transport=#{uri.params.transport}"
  end

  @doc """
  Brings a URI that was stored in an older shape up to date: such a URI kept
  its transport in a field of its own.
  """
  @spec upgrade(map) :: term
  def upgrade(%{host: "raises"}), do: raise(ArgumentError, "the upgrade raised")
  def upgrade(%{host: "other"}), do: %Params{}
  def upgrade(%{host: "invalid"} = old), do: upgrade(%{old | host: "Not A Name"})

  def upgrade(%{transport: transport} = old) do
    fields = old |> Map.delete(:transport) |> Map.put(:params, %Params{transport: transport})
    struct!(__MODULE__, fields)
  end

  def upgrade(old), do: struct!(__MODULE__, Map.put_new(old, :port, 5060))
end

defmodule PBX.Call do
  @moduledoc false
  # A call that lives in the host. A script holds it and cannot look into it.

  defstruct [:id, :secret]

  @type t :: %__MODULE__{id: pos_integer, secret: String.t()}

  @spec validate(term) :: :ok | {:error, String.t()}
  def validate(%__MODULE__{id: id, secret: secret})
      when is_integer(id) and id > 0 and is_binary(secret),
      do: :ok

  def validate(_other), do: {:error, "this is not a call of the host"}
end

defmodule PBX.Account do
  @moduledoc false
  # An account. A script reads its name and its plan, cannot see its password,
  # and cannot make or change one.

  defstruct [:name, :plan, :password]

  @type t :: %__MODULE__{name: String.t(), plan: :free | :paid, password: String.t()}
end

defmodule PBX.Note do
  @moduledoc false
  # A struct whose functions fail when they are asked to.

  defstruct text: "", tags: []

  @type t :: %__MODULE__{text: String.t(), tags: [term]}

  @spec validate(term) :: term
  def validate(%__MODULE__{text: "raise"}), do: raise(ArgumentError, "the check raised")
  def validate(%__MODULE__{text: "throw"}), do: throw(:thrown)
  def validate(%__MODULE__{text: "exit"}), do: exit(:gone)
  def validate(%__MODULE__{text: "other"}), do: :maybe
  def validate(%__MODULE__{text: "long"}), do: {:error, String.duplicate("long ", 100)}
  def validate(%__MODULE__{text: "lines"}), do: {:error, "one\ntwo\n\n  three"}
  def validate(%__MODULE__{text: "bytes"}), do: {:error, String.duplicate("é", 150)}
  def validate(%__MODULE__{text: text}) when is_binary(text), do: :ok
  def validate(_other), do: {:error, "text is a text"}

  @spec to_string(t) :: term
  def to_string(%__MODULE__{text: "no text"}), do: :none
  def to_string(%__MODULE__{text: "bad text"}), do: raise(ArgumentError, "the text raised")
  def to_string(%__MODULE__{text: "huge text"}), do: String.duplicate("a", 5_000)
  def to_string(%__MODULE__{text: text}), do: "note: " <> text
end

defmodule Parcel do
  @moduledoc false
  # A struct for the scripts of the fuzz tests. Its check is about kinds alone,
  # so a script without mistakes of kind builds one that is valid, and Elixir,
  # which has the same struct, builds the same.

  defstruct count: 0, name: "parcel", inside: nil

  @type t :: %__MODULE__{count: integer, name: String.t(), inside: term}

  @spec check(term) :: :ok | {:error, String.t()}
  def check(%__MODULE__{count: count, name: name}) when is_integer(count) and is_binary(name),
    do: :ok

  def check(_other), do: {:error, "count is a whole number and name is a text"}

  @spec text(t) :: String.t()
  def text(%__MODULE__{count: count, name: name}), do: "#{name} (#{count})"

  @doc "Whether a term is a parcel that code of the host can use as it is."
  @spec intact?(term) :: boolean
  def intact?(%__MODULE__{} = parcel),
    do: map_size(parcel) == 4 and check(parcel) == :ok and data?(parcel.inside)

  def intact?(_other), do: false

  # What a parcel holds is data: no function, and no value of Ampule's own that
  # is not a script atom or a range.
  defp data?(term) when is_function(term) or is_pid(term) or is_reference(term), do: false
  defp data?(%Ampule.Symbol{name: name}), do: is_binary(name)
  defp data?(%Range{}), do: true
  defp data?(%__MODULE__{} = parcel), do: intact?(parcel)
  defp data?(%Ticket{}), do: true
  defp data?(%{__struct__: _other}), do: false
  defp data?(term) when is_map(term), do: Enum.all?(term, &data?/1)
  defp data?(term) when is_tuple(term), do: data?(Tuple.to_list(term))
  defp data?([head | tail]), do: data?(head) and data?(tail)
  defp data?(_term), do: true
end

defimpl String.Chars, for: Parcel do
  # The text that the dialect of the tests gives a parcel, for Elixir.
  def to_string(parcel), do: Parcel.text(parcel)
end

defmodule Ticket do
  @moduledoc false
  # A struct that a script reads and cannot make, with a field that the dialect
  # of the tests keeps to itself.

  defstruct [:serial, :owner]

  @type t :: %__MODULE__{serial: integer, owner: String.t()}
end

defmodule Ampule.Test.Dialplan do
  @moduledoc false
  # A dialect with structs, for the tests.

  use Ampule.Dialect, limits: [run_steps: 100_000, value_bytes: 4_096]

  alias Ampule.Test.Intact
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  # :udp and :sip are in the vocabulary already: they are defaults of fields.
  vocabulary [:tcp, :tls, :sips, :free, :paid]

  context caller: URI.t(), call: Call.t(), account: Account.t()

  @doc "A SIP URI."
  expose(URI,
    build: true,
    check: &URI.validate/1,
    text: &URI.to_string/1,
    upgrade: &URI.upgrade/1
  )

  @doc "The parameters of a URI."
  expose(Params, build: true, check: &Params.validate/1, fields: [:transport, :ttl])

  @doc "A call."
  expose(Call, fields: [], check: &Call.validate/1)

  expose(Account, fields: [:name, :plan])

  @doc "A note."
  expose(Note, build: true, check: &Note.validate/1, text: &Note.to_string/1)

  @doc "The URI of a user of this system."
  defcommand lookup(user :: text(max: 64)) :: URI.t() | nil do
    if user == "nobody", do: nil, else: %URI{user: user, host: "example.com"}
  end

  @doc "Whether a URI asks for a secure transport."
  defcommand secure?(uri :: URI.t()) :: boolean do
    Intact.witness(uri)
    true = URI.valid?(uri)
    uri.scheme == :sips
  end

  @doc "Anything, as the host sees it."
  defcommand echo(value :: any) :: any do
    Intact.witness(value)
    value
  end

  @doc "The account that a call belongs to."
  defcommand owner(call :: Call.t()) :: Account.t() do
    Intact.witness(call)

    %Account{name: "owner of #{call.id}", plan: :paid, password: call.secret}
  end

  @doc "Something that is not what it should be."
  defcommand broken(how :: text) :: any do
    uri = %URI{host: "example.com"}

    case how do
      "port" -> %{uri | port: 0}
      "missing" -> Map.delete(uri, :port)
      "extra" -> Map.put(uri, :extra, 1)
      "foreign" -> ~D[2026-01-01]
      "nested" -> [%{inside: %{uri | params: %Params{ttl: 0}}}]
      "pid" -> %{uri | user: self()}
      "atom" -> %Account{name: "x", plan: :platinum, password: "y"}
      "inside" -> {:platinum, %Note{tags: [%{platinum: 1}]}}
      "check" -> %Note{text: "raise"}
    end
  end

  @doc "Rings a URI."
  defeffect ring(uri :: URI.t(), options :: [timeout: 1..120] \\ []) :: :answered | :busy

  @doc "Hands a call over."
  defeffect transfer(call :: Call.t(), to :: URI.t()) :: :ok

  @doc "Asks the host for anything."
  defeffect ask(question :: text) :: any

  @doc "What a run of the tests is started with."
  @spec context() :: keyword
  def context do
    [
      caller: %URI{user: "alice", host: "example.com"},
      call: %Call{id: 7, secret: "s3cret"},
      account: %Account{name: "Alice", plan: :paid, password: "hunter2"}
    ]
  end
end
