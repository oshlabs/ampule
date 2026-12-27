defmodule Ampule.Test.Toolbox do
  @moduledoc ~S"""
  A dialect for the tests of dialects: commands with every kind of type, commands that
  fail in every way, effects, events, a context and a vocabulary.

  `Ampule.Test.Host` answers its effects.

  A command that says so in its doc sends `{:ran, name, arguments}` to the process it
  runs in, which is the process that runs the script. A test can then see whether the
  body of a command ran.

  ## Examples

      iex> Ampule.eval(~S|repeat("ab", 2) <> now()|, dialect: Ampule.Test.Toolbox, context: Ampule.Test.Toolbox.context())
      {:ok, "abab2026-12-26"}
      iex> receive do
      ...>   {:ran, :repeat, arguments} -> arguments
      ...> end
      ["ab", 2]

  """
  use Ampule.Dialect, enable: [:bits, :regex]

  context user: text(max: 20),
          level: 0..10,
          tags: [atom],
          settings: %{retries: 0..5}

  vocabulary [:gold, :silver]

  @doc "A parcel: something with a count and a name, and anything inside."
  expose(Parcel, build: true, check: &Parcel.check/1, text: &Parcel.text/1)

  @doc "A ticket of the host."
  expose(Ticket, fields: [:serial])

  @doc ~S"""
  A context that the dialect accepts.

  ## Examples

      iex> Ampule.Test.Toolbox.context().level
      3

  """
  @spec context() :: %{user: String.t(), level: 0..10, tags: [atom], settings: map}
  def context, do: %{user: "ada", level: 3, tags: [:gold, :new], settings: %{retries: 2}}

  @doc "Repeats a text. Says that it ran."
  defcommand repeat(piece :: text(max: 100), times :: 0..100) :: text do
    send(self(), {:ran, :repeat, [piece, times]})
    String.duplicate(piece, times)
  end

  @doc "The date of today, which is always the same day."
  defcommand now() :: text do
    "2026-12-26"
  end

  @doc "Adds two small numbers."
  defcommand add(a :: -1000..1000, b :: -1000..1000) :: integer do
    a + b
  end

  @doc "Multiplies a float."
  defcommand scale(x :: float, by :: 1..10 | float) :: float do
    x * by
  end

  @doc "A name for true and for false."
  defcommand flag(on :: boolean) :: :on | :off do
    if on, do: :on, else: :off
  end

  @doc "The rank of a level."
  defcommand rank(level :: :gold | :silver | nil) :: 0..2 do
    case level do
      :gold -> 2
      :silver -> 1
      nil -> 0
    end
  end

  @doc "The name of an atom, with the form it was handed over in."
  defcommand name_of(thing :: atom) :: {atom, text} do
    case thing do
      %Ampule.Symbol{name: name} -> {:script, name}
      atom -> {:host, Atom.to_string(atom)}
    end
  end

  @doc "Pretends to connect. Says that it ran."
  defcommand connect(host :: text(max: 50), opts :: [timeout: 1..120, secure: boolean]) ::
               {:ok, text} | {:error, atom} do
    send(self(), {:ran, :connect, [host, opts]})

    if host == "",
      do: {:error, :no_host},
      else: {:ok, "#{host} in #{Keyword.get(opts, :timeout, 30)}s"}
  end

  @doc "Adds up a list of small numbers."
  defcommand sum(numbers :: [0..100]) :: integer do
    Enum.sum(numbers)
  end

  @doc "Turns a pair around."
  defcommand swap(pair :: {any, any}) :: {any, any} do
    {left, right} = pair
    {right, left}
  end

  @doc "A sentence about a user."
  defcommand describe(user :: %{name: text, age: 0..150}) :: text do
    "#{user.name} is #{user.age}"
  end

  @doc "The number of keys of a map."
  defcommand count_keys(map :: map) :: integer do
    map_size(map)
  end

  @doc "Gives back what it is given. Says that it ran."
  defcommand echo(value :: any) :: any do
    send(self(), {:ran, :echo, [value]})
    value
  end

  @doc "A list of its two arguments. Says that it ran."
  defcommand both(left :: any, right :: any) :: [any] do
    send(self(), {:ran, :both, [left, right]})
    [left, right]
  end

  @doc "Gives back what it is given, and says nothing."
  defcommand keep(value :: any) :: any do
    value
  end

  @doc "A parcel that the host packs, with the length of its name as its count."
  defcommand parcel(name :: text) :: Parcel.t() do
    %Parcel{count: byte_size(name), name: name}
  end

  @doc "The count of a parcel. Fails for a parcel that code of the host could not use."
  defcommand weigh(parcel :: Parcel.t()) :: integer do
    if not Parcel.intact?(parcel), do: raise("the host was handed a broken parcel")
    parcel.count
  end

  @doc "A ticket for somebody, with the length of the name as its serial number."
  defcommand ticket(owner :: text) :: Ticket.t() do
    %Ticket{serial: byte_size(owner), owner: owner}
  end

  @doc "A text in capitals."
  defcommand shout(text :: text) :: text do
    String.upcase(text)
  end

  @doc "Half of a float."
  defcommand half(x :: float) :: float do
    x / 2
  end

  @doc "Does heavy work, and says so."
  defcommand heavy(n :: 0..10) :: 0..10, cost: 50 do
    n
  end

  @doc "Gives back its number, and nothing more."
  defcommand same(n :: 0..1_000_000) :: integer do
    n
  end

  @doc "Raises an ArgumentError with this message."
  defcommand raises(message :: text) :: nil do
    raise ArgumentError, message
  end

  @doc "Throws the value."
  defcommand throws(value :: any) :: nil do
    throw(value)
  end

  @doc "Exits with the value as its reason."
  defcommand exits(reason :: any) :: nil do
    exit(reason)
  end

  @doc "Calls a function that has no clause for its argument."
  defcommand no_clause(value :: any) :: nil do
    only_zero(value)
  end

  defp only_zero(0), do: nil

  @doc "The whole number that a text stands for, with a function of Erlang that fails on anything else."
  defcommand to_number(digits :: text) :: integer do
    :erlang.binary_to_integer(digits)
  end

  @doc "The whole number that a text stands for, plus one."
  defcommand next_number(text :: text) :: integer do
    number = :erlang.binary_to_integer(text)
    number + 1
  end

  @doc "Raises with something in the message that a script writer must not see."
  defcommand secret() :: nil do
    raise "the password is hunter2"
  end

  @doc "Gives back something that a script cannot hold, or that is not what the command declares."
  defcommand gives(what :: atom) :: [any] | {any, any} | atom | integer | text do
    case what do
      %Ampule.Symbol{name: "pid"} -> [self()]
      %Ampule.Symbol{name: "reference"} -> {:ok, make_ref()}
      %Ampule.Symbol{name: "function"} -> [&is_atom/1]
      %Ampule.Symbol{name: "struct"} -> [Date.new!(2026, 12, 26)]
      %Ampule.Symbol{name: "improper"} -> [1 | 2]
      %Ampule.Symbol{name: "bits"} -> [<<1::3>>]
      %Ampule.Symbol{name: "large"} -> Enum.to_list(1..200_000)
      %Ampule.Symbol{name: "number"} -> Integer.pow(2, 2000)
      %Ampule.Symbol{name: "float"} -> 1.5
      %Ampule.Symbol{name: "atom"} -> :an_atom_that_only_the_host_has
      %Ampule.Symbol{name: "slice"} -> binary_part(String.duplicate("abcdefgh", 1_000), 8, 8)
      _other -> :ok
    end
  end

  @doc "Asks the host a question."
  defeffect ask(question :: text(max: 100)) :: text(max: 200)

  @doc "Asks the host for a number between two others."
  defeffect pick(low :: -1000..1000, high :: -1000..1000 \\ 100) :: integer

  @doc "Tells somebody something. One run can do this three times."
  defeffect notify(to :: text(max: 50), message :: text(max: 500) \\ "hello") :: :ok, quota: 3

  @doc "Lets a person look at a document. A run is stored while it waits here."
  defeffect review(document :: map, group :: text(max: 64) \\ "editors") ::
              {:approved, text} | {:rejected, text},
            savepoint: true

  @doc "A place to store the run."
  defeffect checkpoint() :: nil, savepoint: true

  @doc "Hands anything to the host, and takes anything back."
  defeffect fetch(what :: any) :: any

  @doc "Something happened, and this is what."
  defevent poke(what :: any)

  @doc "Time went by: so many seconds."
  defevent tick(seconds :: 0..9)

  @doc "The run is to stop."
  defevent stop()
end
