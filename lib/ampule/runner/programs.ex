defmodule Ampule.Runner.Programs do
  @moduledoc false
  # The programs of the runs that have a runner, in storage that all processes
  # share.
  #
  # A program can be large, and every run of it needs it in two processes: its
  # runner and its worker. Handed over as a value it would be copied into each of
  # them: 1.1 ms and 1.8 MB for a program of 19,209 nodes. So a program is put
  # into :persistent_term once, and what the processes hold is the term that is
  # stored there. The VM does not copy such a term when it is sent or when a
  # process is started with it, whatever its size: starting a process with it
  # took 1 µs, and the heap of that process stayed at 1,864 bytes.
  #
  # A program is known here by its :id, which covers all of it. Its hash covers
  # what it does: two programs with one hash can have two dialects, and show
  # other places in their reports.
  #
  # ## The room is limited
  #
  # The VM keeps these terms in an area of its own, which has a fixed size: 1 GB,
  # unless the VM is started with another (+MIscs). A VM that cannot put a term
  # there ends, with all that runs in it. The fuzz tests of the runner did that:
  # some 6,000 programs, each for one run, in half a minute.
  #
  # So this process says whether there is room for a program, and a program that
  # there is no room for is not stored. Its runs work all the same: they are
  # handed the program as a value, and pay for the copies. There is room when
  #
  #   - the storage has fewer programs than it may have: 10,000, unless the
  #     application says otherwise (config :ampule, shared_programs: n),
  #   - the programs that are stored, and those that were taken out since the
  #     last sweep, take less than the limit of this storage together: 256 MB
  #     unless the application says otherwise (config :ampule, shared_bytes: n),
  #     and a quarter of the area of the VM at the most, and
  #   - the area of the VM is less than half full with the program in it, by
  #     what the VM says of it. Other code puts terms there as well.
  #
  # The last of these is the one that holds whatever happens. The VM gives the
  # room of a term back some time after the term was taken out, when it has
  # asked every process, and until then this storage can only guess: with 20,000
  # processes, 500 MB of programs were given back in five seconds. What the VM
  # tells about its area is not part of its documented interface. So where it
  # tells nothing that can be read, nothing is stored at all.
  #
  # With these, the area holds at most half of its size when a program is let
  # in, and the programs that were let in and are not there yet: at most three
  # quarters.
  #
  # ## What a program is counted as
  #
  # The bytes of a copy of it, and the bytes of its texts that the VM keeps
  # outside of the term: see bytes/1. Both are what the program takes here.
  #
  # The VM keeps a term in its area as the term is in memory, so a part that the
  # program has once and uses in two places is there once, and a copy has it
  # twice. A program has few such parts, since the compiler keeps what many
  # places need in tables, so the copy is the right count, or a little high. A
  # constant of a module, as the dialect is, is copied into the area for every
  # program that points to it, and a copy has that as well.
  #
  # A text of more than 64 bytes is outside of the term that has it, and the
  # texts that the compiler of Elixir reads from a script are, whatever their
  # size. A count of words sees eight words for each, and not the text. 10,000
  # programs that each had a text of 250,000 bytes were counted as 19 MB and
  # held 2.4 GB for as long as they were stored, which is hours for so many.
  # Such a text takes its bytes in the VM, to the next eight, and 56 more:
  # measured with texts of 65 to 100,000 bytes.
  #
  # ## Taking a program out
  #
  # Taking a term out is what costs, and it costs the whole VM. The VM then looks
  # through the memory of every process for the term: 0.2 ms of processor time
  # for each megabyte that the processes hold, measured as 285 ms for one term
  # with 1.5 GB in 100 processes, and 1.3 s with 6 GB. A process that holds the
  # term gets a copy of its own: with 200 holders of a term of 1.7 MB the memory
  # of the processes grew by 196 MB.
  #
  # So a program is taken out only when no runner uses it, and not at once: it
  # stays for a sweep after the one that first found it unused, because the next
  # run of a script often follows the last one. A sweep comes once a minute, and
  # a second after a program was refused for want of room.
  #
  # And the programs go one at a time, with a second between two of them unless
  # the application says otherwise (config :ampule, shared_pace: milliseconds).
  # Someone who writes scripts decides how many programs there are, and each of
  # them is taken out one day. Without the pace, 60,000 small programs that had
  # one run each were taken out in one go, which took this process 124 s, and
  # no run of a new program could start in that time. With it, what all the
  # scripts together can make the VM do is one look through its processes a
  # second. The storage is full for longer then, and the programs that find no
  # room are copied.
  #
  # Nothing breaks when a program is taken out too early. The processes that
  # hold it keep a copy, and the next runner puts it in again.
  #
  # A runner says that it uses a program by writing a row into a table, with no
  # message to this process, so starting a run of a program that is stored does
  # not wait in a queue here. A runner that ends takes its row out. A sweep takes
  # out the rows of runners that were killed.
  #
  # ## The table
  #
  # The table belongs to the process that started the application, and not to
  # this one. When this process is started anew, the table tells what is stored
  # and who uses it. A program that the VM has and the table does not is put
  # into the table then, and goes like any other.

  use GenServer

  alias Ampule.Program

  @table __MODULE__
  @default_sweep_ms 60_000
  @crowded_sweep_ms 1_000
  @default_pace_ms 1_000
  @default_bytes 256 * 1024 * 1024
  @default_programs 10_000

  # What the VM needs to keep one text outside of a term, in bytes, with the
  # bytes that it adds to a text to come to the next eight: 56 to 63.
  @outside 64

  @typedoc false
  @type state :: %{
          timer: {reference, due :: integer} | nil,
          programs: non_neg_integer,
          stored: non_neg_integer,
          cooling: non_neg_integer,
          leaving: :queue.queue(binary),
          pacer: reference | nil,
          last: integer | nil
        }

  @typedoc "Where a program is: in the storage, or with the one who has it, who copies it."
  @type placed :: {:stored, Program.t()} | {:copied, Program.t(), bytes :: non_neg_integer}

  @typedoc "How full the area of the VM for such terms is, where the VM tells."
  @type area :: {total :: pos_integer, used :: non_neg_integer} | :unknown

  @doc false
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) when is_list(opts),
    do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Makes the table of the storage when there is none. It belongs to the calling
  process.

  The application calls this before it starts the process of the storage, so
  the table is there for as long as the application runs.
  """
  @spec table() :: :ok
  def table do
    case :ets.whereis(@table) do
      :undefined ->
        options = [:named_table, :public, :set, read_concurrency: true, write_concurrency: true]
        @table = :ets.new(@table, options)
        :ok

      _table ->
        :ok
    end
  end

  @doc """
  The program as the shared storage has it, which is put there when it is not and
  there is room for it.

  The result is the same program. When it comes from the storage it costs nothing
  to hand to a process, and when there was no room it is the program that was
  given.
  """
  @spec share(Program.t()) :: Program.t()
  def share(%Program{} = program) do
    case place(program) do
      {:stored, shared} -> shared
      {:copied, program, _bytes} -> program
    end
  end

  @doc """
  Does what `share/1` does, and says which of the two it was: `{:stored, program}`
  with the program of the storage, or `{:copied, program, bytes}` with the program
  that was given, when there was no room.

  Such a program is copied into every process that is handed it, and the bytes
  are those of one copy: the words of the program. Its texts are not in them,
  since a process shares those with the others. So a caller can tell what a copy
  costs before it makes one.
  """
  @spec place(Program.t()) :: placed
  def place(%Program{id: id} = program) do
    key = {__MODULE__, id}

    case :persistent_term.get(key, nil) do
      nil ->
        running!()
        copy = copy(program)

        case GenServer.call(__MODULE__, {:room, id, copy + texts(program)}, :infinity) do
          :ok ->
            :ok = :persistent_term.put(key, program)
            {:stored, :persistent_term.get(key, program)}

          :full ->
            {:copied, program, copy}
        end

      shared ->
        {:stored, shared}
    end
  end

  @doc """
  What a program takes in the storage, in bytes: the words of a copy of it, and
  for each of its texts that the VM keeps outside of the term the bytes of that
  text and 64 more.

  It is not less than the program takes there. It can be more: a part that the
  program has once and uses in two places is counted twice.

  ## Examples

      iex> {:ok, small} = Ampule.compile(~S|"a"|, %Ampule.Dialect{})
      iex> {:ok, large} = Ampule.compile(~s|"#{String.duplicate("a", 5_000)}"|, %Ampule.Dialect{})
      iex> Ampule.Runner.Programs.bytes(large) - Ampule.Runner.Programs.bytes(small)
      4999

  """
  @spec bytes(Program.t()) :: non_neg_integer
  def bytes(%Program{} = program), do: copy(program) + texts(program)

  defp copy(program), do: :erts_debug.flat_size(program) * :erlang.system_info(:wordsize)

  # The dialect is a constant of its module, and its texts are those of the
  # module, whoever points to them.
  defp texts(program) do
    # The bits of a word, and the words of a pointer to a text outside.
    vm = {8 * :erlang.system_info(:wordsize), :erts_debug.flat_size(:binary.copy(<<0>>, 65))}
    texts(Map.from_struct(%{program | dialect: nil}), vm, 0)
  end

  # The bytes of the texts in a term that the VM keeps outside of it, with what
  # it needs to keep each. The bytes of a text are what it takes in the storage:
  # one that has room to grow, as a text has that was made by adding to it,
  # loses that room when the VM copies it into its area, and no text of a
  # program is a piece of a longer text, which the tests hold the compiler to.
  @spec texts(term, {pos_integer, pos_integer}, non_neg_integer) :: non_neg_integer
  defp texts(term, vm, sum) when is_bitstring(term) do
    if outside?(term, vm), do: sum + byte_size(term) + @outside, else: sum
  end

  defp texts([head | tail], vm, sum), do: texts(tail, vm, texts(head, vm, sum))
  defp texts(term, vm, sum) when is_tuple(term), do: texts_in(term, tuple_size(term), vm, sum)

  defp texts(term, vm, sum) when is_map(term),
    do: :maps.fold(fn key, value, sum -> texts(value, vm, texts(key, vm, sum)) end, sum, term)

  defp texts(_term, _vm, sum), do: sum

  defp texts_in(_tuple, 0, _vm, sum), do: sum

  defp texts_in(tuple, index, vm, sum),
    do: texts_in(tuple, index - 1, vm, texts(:erlang.element(index, tuple), vm, sum))

  # A text of more than 64 bytes is never in the term that has it. A shorter one
  # that is there takes two words and its bits. One that takes anything else is
  # a pointer to a text outside, and so is one that takes what such a pointer
  # takes: with words of 64 bits a text of 41 to 48 bytes takes eight words in
  # both ways, and is counted as one outside.
  defp outside?(text, _vm) when byte_size(text) > 64, do: true

  defp outside?(text, {bits, pointer}) do
    words = :erts_debug.flat_size(text)
    words == pointer or words != 2 + div(bit_size(text) + bits - 1, bits)
  end

  @doc """
  Says that the calling process is the runner of a run of this program, until
  `release/0` or the end of the process.

  A program that was on its way out stays.
  """
  @spec claim(Program.t()) :: :ok
  def claim(%Program{id: id}) do
    running!()
    true = :ets.insert(@table, {self(), id})
    _stored? = :ets.update_element(@table, {:program, id}, {2, 0})
    :ok
  end

  @doc "Takes back what `claim/1` said."
  @spec release() :: :ok
  def release do
    if :ets.whereis(@table) != :undefined, do: :ets.delete(@table, self())
    :ok
  end

  @doc "The program with this `:id`, when the storage has it."
  @spec fetch(binary) :: Program.t() | nil
  def fetch(id) when is_binary(id), do: :persistent_term.get({__MODULE__, id}, nil)

  @doc "The `:id` of every program in the storage."
  @spec stored() :: [binary]
  def stored do
    running!()
    :ets.select(@table, [{{{:program, :"$1"}, :_, :_}, [], [:"$1"]}])
  end

  @doc """
  Looks which programs no runner uses, now and not at a time of its own choice,
  and takes out at once what is to go, without the pace.

  A program that was unused at the sweep before as well is taken out. Gives the
  `:id` of each program that was taken out.
  """
  @spec sweep() :: [binary]
  def sweep, do: GenServer.call(__MODULE__, :sweep, :infinity)

  @doc """
  How full the storage is: the number of programs in it and their bytes, how many
  of them are on their way out, the bytes of the programs that were taken out
  since the last sweep, the limits, and the size of the area of the VM with what
  is used of it, where the VM tells.
  """
  @spec info() :: %{
          programs: non_neg_integer,
          bytes: non_neg_integer,
          leaving: non_neg_integer,
          cooling: non_neg_integer,
          limit: non_neg_integer,
          most: non_neg_integer,
          area: area
        }
  def info, do: GenServer.call(__MODULE__, :info, :infinity)

  @doc """
  What the VM tells about its area for such terms, read from what
  `:erlang.system_info({:allocator, :erts_mmap})` gives.

  ## Examples

      iex> sizes = [sizes: [total: 1_073_741_824, used: 7_340_032]]
      iex> Ampule.Runner.Programs.area(default_mmap: [], literal_mmap: [supercarrier: sizes])
      {1_073_741_824, 7_340_032}
      iex> Ampule.Runner.Programs.area(default_mmap: [])
      :unknown
      iex> Ampule.Runner.Programs.area(literal_mmap: [supercarrier: [sizes: [total: 0, used: 0]]])
      :unknown
      iex> Ampule.Runner.Programs.area(false)
      :unknown

  """
  @spec area(term) :: area
  def area(info) do
    with true <- is_list(info),
         {:literal_mmap, area} when is_list(area) <- List.keyfind(info, :literal_mmap, 0),
         {:supercarrier, carrier} when is_list(carrier) <- List.keyfind(area, :supercarrier, 0),
         {:sizes, sizes} when is_list(sizes) <- List.keyfind(carrier, :sizes, 0),
         {:total, total} when is_integer(total) and total > 0 <- List.keyfind(sizes, :total, 0),
         {:used, used} when is_integer(used) and used >= 0 <- List.keyfind(sizes, :used, 0) do
      {total, used}
    else
      _other -> :unknown
    end
  end

  @doc """
  Whether a program of so many bytes can be let in, and when not, what there is
  no room in: `:programs` for their number, `:bytes` for the limit of the storage,
  `:area` for the area of the VM, and `:no_reading` when the VM does not tell how
  full its area is.

  ## Examples

      iex> area = {1_000_000, 400_000}
      iex> Ampule.Runner.Programs.room(%{programs: 3, held: 2_000}, 500, {10, 2_500}, area)
      :ok
      iex> Ampule.Runner.Programs.room(%{programs: 10, held: 2_000}, 500, {10, 2_500}, area)
      {:full, :programs}
      iex> Ampule.Runner.Programs.room(%{programs: 3, held: 2_001}, 500, {10, 2_500}, area)
      {:full, :bytes}
      iex> Ampule.Runner.Programs.room(%{programs: 3, held: 0}, 100_001, {10, 900_000}, area)
      {:full, :area}
      iex> Ampule.Runner.Programs.room(%{programs: 0, held: 0}, 1, {10, 2_500}, :unknown)
      {:full, :no_reading}

  The limit of the storage is a quarter of the area at the most:

      iex> area = {1_000_000, 400_000}
      iex> Ampule.Runner.Programs.room(%{programs: 0, held: 250_000}, 1, {10, 900_000}, area)
      {:full, :bytes}
      iex> Ampule.Runner.Programs.room(%{programs: 0, held: 249_999}, 1, {10, 900_000}, area)
      :ok

  """
  @spec room(
          %{programs: non_neg_integer, held: non_neg_integer},
          non_neg_integer,
          {most :: non_neg_integer, limit :: non_neg_integer},
          area
        ) :: :ok | {:full, :programs | :bytes | :area | :no_reading}
  def room(_counted, _bytes, _limits, :unknown), do: {:full, :no_reading}

  def room(%{programs: programs, held: held}, bytes, {most, limit}, {total, used}) do
    cond do
      programs >= most -> {:full, :programs}
      held + bytes > min(limit, div(total, 4)) -> {:full, :bytes}
      used + bytes > div(total, 2) -> {:full, :area}
      true -> :ok
    end
  end

  defp running! do
    if :ets.whereis(@table) == :undefined do
      raise ArgumentError,
            "Ampule.Runner needs the application :ampule to be started. " <>
              "It is, when ampule is a dependency of the application that runs"
    end

    :ok
  end

  # ------------------------------------------------------------ the process

  @impl true
  def init(_opts) do
    :ok = table()
    {programs, stored} = found()

    state = %{
      timer: nil,
      programs: programs,
      stored: stored,
      cooling: 0,
      leaving: :queue.new(),
      pacer: nil,
      last: nil
    }

    {:ok, if(programs > 0, do: armed(state, every()), else: state)}
  end

  # What is stored when this process starts: nothing, when the application has
  # just started. A process that was started anew finds the rows of the table,
  # and the programs that the VM has. A program that was on its way out is
  # looked at again.
  defp found do
    for {{__MODULE__, id}, program} <- :persistent_term.get(), is_binary(id) do
      :ets.insert_new(@table, {{:program, id}, 0, bytes(program)})
    end

    rows = :ets.select(@table, [{{{:program, :"$1"}, :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    for {id, _bytes} <- rows, do: :ets.update_element(@table, {:program, id}, {2, 0})
    {length(rows), rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()}
  end

  @impl true
  def handle_call({:room, id, bytes}, _from, state) do
    counted = %{programs: state.programs, held: state.stored + state.cooling}

    cond do
      # Another process asked first, and puts the same program there. It stays
      # when it was on its way out.
      :ets.update_element(@table, {:program, id}, {2, 0}) ->
        {:reply, :ok, state}

      (full = room(counted, bytes, {most(), limit()}, literal_area())) != :ok ->
        measured = %{bytes: bytes, stored: state.stored}
        :telemetry.execute([:ampule, :programs, :full], measured, %{why: elem(full, 1)})
        {:reply, :full, armed(state, @crowded_sweep_ms)}

      true ->
        true = :ets.insert(@table, {{:program, id}, 0, bytes})
        state = %{state | programs: state.programs + 1, stored: state.stored + bytes}
        {:reply, :ok, armed(state, every())}
    end
  end

  def handle_call(:sweep, _from, state) do
    {gone, state} = state |> looked() |> taken(:all, [])
    {:reply, :lists.reverse(gone), paced(state)}
  end

  def handle_call(:info, _from, state) do
    info = %{
      programs: state.programs,
      bytes: state.stored,
      leaving: :queue.len(state.leaving),
      cooling: state.cooling,
      limit: limit(),
      most: most(),
      area: literal_area()
    }

    {:reply, info, state}
  end

  @impl true
  def handle_info(:sweep, state), do: {:noreply, paced(looked(%{state | timer: nil}))}

  # One program goes, and the next one a pace later.
  def handle_info(:leave, state) do
    {_gone, state} = taken(%{state | pacer: nil}, :one, [])
    {:noreply, paced(state)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp every, do: setting(:sweep_every, @default_sweep_ms, 1)
  defp pace, do: setting(:shared_pace, @default_pace_ms, 0)
  defp limit, do: setting(:shared_bytes, @default_bytes, 0)
  defp most, do: setting(:shared_programs, @default_programs, 0)

  defp setting(name, default, least) do
    case Application.get_env(:ampule, name, default) do
      value when is_integer(value) and value >= least -> value
      _other -> default
    end
  end

  defp literal_area do
    area(:erlang.system_info({:allocator, :erts_mmap}))
  catch
    _kind, _reason -> :unknown
  end

  # A sweep is due after so many milliseconds at the latest, for as long as there
  # is a program to look at. A sweep that is due sooner stays.
  defp armed(state, within) do
    due = System.monotonic_time(:millisecond) + within

    case state.timer do
      {_timer, sooner} when sooner <= due ->
        state

      {timer, _later} ->
        _left = Process.cancel_timer(timer)
        %{state | timer: {Process.send_after(self(), :sweep, within), due}}

      nil ->
        %{state | timer: {Process.send_after(self(), :sweep, within), due}}
    end
  end

  # The next program on its way out goes a pace after the last one went.
  defp paced(%{pacer: nil} = state) do
    if :queue.is_empty(state.leaving) do
      state
    else
      now = System.monotonic_time(:millisecond)
      wait = if state.last == nil, do: 0, else: max(state.last + pace() - now, 0)
      %{state | pacer: Process.send_after(self(), :leave, wait)}
    end
  end

  defp paced(state), do: state

  # A look at every program. What was taken out before this look has been given
  # back by now, as far as this storage can tell. A program that no runner used
  # at this look and at the one before is on its way out from here on.
  defp looked(state) do
    used = used()
    programs = :ets.select(@table, [{{{:program, :"$1"}, :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    going = for {id, idle} <- programs, idle != :leaving, not stays?(id, idle, used), do: id
    leaving = Enum.reduce(going, state.leaving, &:queue.in/2)
    state = %{state | cooling: 0, leaving: leaving}
    if state.programs > :queue.len(leaving), do: armed(state, every()), else: state
  end

  # The programs, each by its :id, that a runner that is alive uses. The row of a
  # runner that is not is taken out.
  defp used do
    @table
    |> :ets.select([{{:"$1", :"$2"}, [{:is_pid, :"$1"}], [{{:"$1", :"$2"}}]}])
    |> Enum.reduce(MapSet.new(), fn {pid, id}, used ->
      if Process.alive?(pid) do
        MapSet.put(used, id)
      else
        true = :ets.delete(@table, pid)
        used
      end
    end)
  end

  # Whether the program stays. One that is used starts anew. One that is not
  # stays for one more sweep, and is on its way out at the next.
  defp stays?(id, idle, used) do
    cond do
      MapSet.member?(used, id) -> :ets.update_element(@table, {:program, id}, {2, 0})
      idle == 0 -> :ets.update_element(@table, {:program, id}, {2, 1})
      true -> not :ets.update_element(@table, {:program, id}, {2, :leaving})
    end
  end

  # Takes out the programs that are on their way out: all of them, or the first
  # one. A program that a runner has claimed meanwhile is not on its way out any
  # more, and stays.
  defp taken(state, how, gone) do
    case :queue.out(state.leaving) do
      {:empty, _leaving} ->
        {gone, state}

      {{:value, id}, leaving} ->
        case out(%{state | leaving: leaving}, id) do
          {:gone, state} when how == :one -> {[id | gone], state}
          {:gone, state} -> taken(state, how, [id | gone])
          {:stays, state} -> taken(state, how, gone)
        end
    end
  end

  defp out(state, id) do
    case :ets.lookup(@table, {:program, id}) do
      [{_key, :leaving, bytes}] ->
        true = :ets.delete(@table, {:program, id})
        _erased = :persistent_term.erase({__MODULE__, id})

        {:gone,
         %{
           state
           | programs: max(state.programs - 1, 0),
             stored: max(state.stored - bytes, 0),
             cooling: state.cooling + bytes,
             last: System.monotonic_time(:millisecond)
         }}

      _stays_or_is_gone ->
        {:stays, state}
    end
  end
end
