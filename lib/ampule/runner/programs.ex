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
  #   - the programs that are stored, and those that were taken out at the last
  #     sweep, take less than the limit of this storage together, 256 MB unless
  #     the application says otherwise (config :ampule, shared_bytes: n), and
  #   - the area of the VM is less than half full with the program in it, by
  #     what the VM says of it. Other code puts terms there as well.
  #
  # A program that was taken out counts for one more sweep, because the VM gives
  # its memory back later, when it has asked every process: 150 terms of 2.4 MB
  # were gone 200 ms after they were taken out, with 2,000 processes.
  #
  # ## Taking a program out
  #
  # Taking a term out is what costs. The VM then asks every process whether it
  # holds the term, and a process that does gets a copy of its own: 0.6 ms for
  # each term with 20,000 processes, and with 200 holders of a term of 1.7 MB
  # the memory of the processes grew by 196 MB. So a program is taken out only
  # when no runner uses it, and not at once: it stays for a sweep after the one
  # that first found it unused, because the next run of a script often follows
  # the last one. A sweep comes once a minute, and a second after a program
  # was refused for want of room. Nothing breaks when a program is taken out too
  # early. The processes that hold it keep a copy, and the next runner puts it in
  # again.
  #
  # A runner says that it uses a program by writing a row into a table, with no
  # message to this process, so starting a run of a program that is stored does
  # not wait in a queue here. A runner that ends takes its row out. A sweep takes
  # out the rows of runners that were killed.

  use GenServer

  alias Ampule.Program

  @table __MODULE__
  @default_sweep_ms 60_000
  @crowded_sweep_ms 1_000
  @default_bytes 256 * 1024 * 1024

  @typedoc false
  @type state :: %{
          every: pos_integer,
          timer: {reference, due :: integer} | nil,
          stored: non_neg_integer,
          cooling: non_neg_integer
        }

  @doc false
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) when is_list(opts),
    do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  The program as the shared storage has it, which is put there when it is not and
  there is room for it.

  The result is the same program. When it comes from the storage it costs nothing
  to hand to a process, and when there was no room it is the program that was
  given.
  """
  @spec share(Program.t()) :: Program.t()
  def share(%Program{id: id} = program) do
    key = {__MODULE__, id}

    case :persistent_term.get(key, nil) do
      nil ->
        running!()
        bytes = :erts_debug.flat_size(program) * :erlang.system_info(:wordsize)

        case GenServer.call(__MODULE__, {:room, id, bytes}, :infinity) do
          :ok ->
            :ok = :persistent_term.put(key, program)
            :persistent_term.get(key, program)

          :full ->
            program
        end

      shared ->
        shared
    end
  end

  @doc """
  Says that the calling process is the runner of a run of this program, until
  `release/0` or the end of the process.
  """
  @spec claim(Program.t()) :: :ok
  def claim(%Program{id: id}) do
    running!()
    true = :ets.insert(@table, {self(), id})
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
  Looks which programs no runner uses, now and not at a time of its own choice.

  A program that was unused at the sweep before as well is taken out. Gives the
  `:id` of each program that was taken out.
  """
  @spec sweep() :: [binary]
  def sweep, do: GenServer.call(__MODULE__, :sweep, :infinity)

  @doc """
  How full the storage is: the number of programs in it and their bytes, the
  bytes of the programs that were taken out at the last sweep, the limit, and
  the size of the area of the VM with what is used of it, where the VM tells.
  """
  @spec info() :: %{
          programs: non_neg_integer,
          bytes: non_neg_integer,
          cooling: non_neg_integer,
          limit: non_neg_integer,
          area: {total :: pos_integer, used :: non_neg_integer} | :unknown
        }
  def info, do: GenServer.call(__MODULE__, :info, :infinity)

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
  def init(opts) do
    every = Keyword.get(opts, :sweep_every, Application.get_env(:ampule, :sweep_every))

    _table =
      :ets.new(@table, [
        :named_table,
        :public,
        :set,
        read_concurrency: true,
        write_concurrency: true
      ])

    {:ok, %{every: every || @default_sweep_ms, timer: nil, stored: 0, cooling: 0}}
  end

  @impl true
  def handle_call({:room, id, bytes}, _from, state) do
    cond do
      # Another process asked first, and puts the same program there.
      :ets.member(@table, {:program, id}) ->
        {:reply, :ok, state}

      state.stored + state.cooling + bytes > limit() or not room_in_the_vm?(bytes) ->
        measured = %{bytes: bytes, stored: state.stored}
        :telemetry.execute([:ampule, :programs, :full], measured, %{})
        {:reply, :full, armed(state, @crowded_sweep_ms)}

      true ->
        true = :ets.insert(@table, {{:program, id}, 0, bytes})
        {:reply, :ok, armed(%{state | stored: state.stored + bytes}, state.every)}
    end
  end

  def handle_call(:sweep, _from, state) do
    {gone, state} = swept(state)
    {:reply, gone, state}
  end

  def handle_call(:info, _from, state) do
    info = %{
      programs: :ets.select_count(@table, [{{{:program, :_}, :_, :_}, [], [true]}]),
      bytes: state.stored,
      cooling: state.cooling,
      limit: limit(),
      area: literal_area()
    }

    {:reply, info, state}
  end

  @impl true
  def handle_info(:sweep, state) do
    {_gone, state} = swept(%{state | timer: nil})
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp limit do
    case Application.get_env(:ampule, :shared_bytes, @default_bytes) do
      bytes when is_integer(bytes) and bytes >= 0 -> bytes
      _other -> @default_bytes
    end
  end

  # Whether the area in which the VM keeps these terms stays less than half full
  # with so many bytes more. What the VM tells about that area is not part of its
  # documented interface. Where it tells nothing that can be read, the limit of
  # this storage is the one bound.
  defp room_in_the_vm?(bytes) do
    case literal_area() do
      {total, used} -> used + bytes <= div(total, 2)
      :unknown -> true
    end
  end

  defp literal_area do
    with info when is_list(info) <- :erlang.system_info({:allocator, :erts_mmap}),
         {:literal_mmap, area} when is_list(area) <- List.keyfind(info, :literal_mmap, 0),
         {:supercarrier, carrier} when is_list(carrier) <- List.keyfind(area, :supercarrier, 0),
         {:sizes, sizes} when is_list(sizes) <- List.keyfind(carrier, :sizes, 0),
         {:total, total} when is_integer(total) <- List.keyfind(sizes, :total, 0),
         {:used, used} when is_integer(used) <- List.keyfind(sizes, :used, 0) do
      {total, used}
    else
      _other -> :unknown
    end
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

  # What was taken out at the sweep before has been given back by now. What is
  # taken out at this one counts until the next.
  defp swept(state) do
    used = used()
    programs = :ets.select(@table, [{{{:program, :"$1"}, :"$2", :"$3"}, [], [:"$$"]}])

    gone =
      for [id, idle, bytes] <- programs, not looked_at(id, idle, bytes, used), do: {id, bytes}

    freed = gone |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    state = %{state | stored: max(state.stored - freed, 0), cooling: freed}
    state = if length(gone) < length(programs), do: armed(state, state.every), else: state
    {Enum.map(gone, &elem(&1, 0)), state}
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
  # stays for one more sweep, and is taken out at the next.
  defp looked_at(id, idle, bytes, used) do
    cond do
      MapSet.member?(used, id) ->
        true = :ets.insert(@table, {{:program, id}, 0, bytes})

      idle == 0 ->
        true = :ets.insert(@table, {{:program, id}, 1, bytes})

      true ->
        true = :ets.delete(@table, {:program, id})
        _erased = :persistent_term.erase({__MODULE__, id})
        false
    end
  end
end
