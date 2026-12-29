defmodule Ampule.Snapshot do
  @moduledoc false
  # A run as a binary, and back.
  #
  # ## The form
  #
  #     "AMPR", the version of the form (1 byte), 0 or 1 (1 byte),
  #     the hash of the program (32 bytes),
  #     with 1: an HMAC with SHA-256 over all of the rest but that byte (32 bytes),
  #     the state, in the external term format of Erlang
  #
  # The state is where the run stands, the context, the limits and the counters
  # of the run. The program is not in it: a snapshot names its program by the
  # hash, and the host keeps programs. A run that is to be kept when it fails has
  # one element more in its state, which is true.
  #
  # ## A run that failed
  #
  # It is written at the moment it fails, when the host asked for that, and the
  # run keeps the binary in the place of its state (design 10.9). It stands where
  # it failed, so it is written and read like a paused run. With it go the texts
  # of its report that cannot be made again, which are the message, the hint and
  # the part for the host developer, and the values that the operation which
  # failed was given. The rest of the report is made again when the run is read.
  #
  # ## Writing
  #
  # A value of a script is written in a form of its own, for two reasons.
  #
  # An atom is written as its name. What is an atom of the vocabulary today may
  # be a script atom when the snapshot is read, and the other way round, and a
  # name that no vocabulary has must never become an atom of the VM.
  #
  # Writing a value out repeats every part of it that is used in several places,
  # and a script can make that huge out of very little. So the walk that makes
  # the written form counts the parts as it goes and gives up at the limit,
  # before the external term format sees anything.
  #
  #     a number, a text, nil, true, false     as they are
  #     an atom of either kind                 {:a, name}
  #     a list                                 a list
  #     a tuple                                {:t, elements}
  #     a map                                  {:m, [key, value, ...]}
  #     a function value                       {:f, function, arity, [slot, value, ...]}
  #     a regular expression                   {:x, pattern, modifiers}
  #     a range                                {:r, first, last, step}
  #     a struct of the host                   {:s, name, [field, value, ...]},
  #                                            with the name of each field as text
  #
  # A frame of the continuation is written without what the program says anyway:
  # the arguments that are still to be worked on are in the node of the call.
  #
  # ## Reading
  #
  # The host writes its snapshots, and no script author can change one. Reading
  # still takes nothing in a snapshot at its word: what was stored can be
  # damaged, can belong to another program, or can come from a store that the
  # host shares with others. Reading starts with the signature when the host
  # asks for that. Then the binary is gone through before the VM reads it: it
  # holds no atom but the few that a stored run is written with (@names), so
  # the VM is never asked whether a name in it is an atom, and no atom is made.
  # Nothing of what comes out is used before it is checked: every node that the
  # state names exists and is of the kind that its frame needs, every value is
  # one that a script can hold, the counters are numbers, and the whole has no
  # more parts than the limit. What is handed back is made anew from what was
  # read.
  #
  # A struct of the host is held against what the dialect says about it now. One
  # that was stored with other fields than the struct has today goes to the
  # function that the dialect names with upgrade:, and what that gives passes
  # the door like any value of the host. Every struct is then checked by the
  # host's own rule, as it is wherever a struct comes in.
  #
  # Nothing in here raises because of what a snapshot holds.

  import Bitwise, only: [bsl: 2, bsr: 2]
  import Ampule.Walk, only: [is_entry_key: 1, is_exposed: 1, is_key: 1, is_plain_map: 1]

  alias Ampule.Command
  alias Ampule.Door
  alias Ampule.Exposed
  alias Ampule.Function
  alias Ampule.Limits
  alias Ampule.Pattern
  alias Ampule.Pattern.Compiled
  alias Ampule.Program
  alias Ampule.Report
  alias Ampule.Request
  alias Ampule.Run
  alias Ampule.Stored
  alias Ampule.Symbol
  alias Ampule.Type
  alias Ampule.Walk

  @magic "AMPR"
  @format 1

  # No counter and no limit of a stored run is as large as this: a counter of
  # a run ends one below it.
  @most Run.most() + 1

  # Every atom that a stored run holds, by its name: nil, true and false, where
  # the run stands, the kinds of its frames, and the marks of the values that
  # are written in a form of their own. An atom of a script and an atom of the
  # host are not among them: each is written as its name, a text.
  #
  # decode/1 refuses a binary that has any other atom. So a new state of the
  # machine, a new kind of frame and a new mark are written here as well.
  @states [:eval, :effect, :cont, :back, :wait, :failed]
  @frames [:seq, :match, :if, :case, :op1, :op2l, :op2r, :logic, :interp, :build, :field] ++
            [:args, :cargs, :eargs, :largs, :applyf, :applya, :with, :ret, :block, :took]
  @marks [:a, :t, :m, :f, :x, :r, :s, :cut]
  @names Map.new([nil, true, false] ++ @states ++ @frames ++ @marks, &{Atom.to_string(&1), &1})

  # What is kept of the values that an operation failed on: so many at the most,
  # and once one of them did not fit, the others are looked at up to so many
  # parts. A call can have hundreds of arguments, each of them huge as a copy.
  @most_failed_on 255
  @few 64

  # The bytes of a text of a report, and the frames of the host in it. Ampule
  # makes them much shorter, but for a message that has a long type of the
  # dialect in it.
  @text_bytes 10_000
  @most_frames 20

  @typedoc "Why a binary is not a run that can be loaded."
  @type refusal ::
          :not_a_snapshot
          | {:format, non_neg_integer}
          | :bad_signature
          | {:unknown_program, binary}
          | {:damaged, String.t()}
          | {:invalid_struct, String.t()}

  # ------------------------------------------------------------ measuring

  @doc ~S"""
  Counts the parts of what a run holds where it stands: its variables and its
  continuation, as large as they are when the run is copied to another process.

  A frame of the continuation is a part, and so is every node that the frame
  has still to work on: the arguments of a call that come after the one that is
  being worked out, and the elements of a list. In memory those are a piece of
  the program, which the frame points into. A copy has them for itself, once
  for every frame. A function that called itself from the first place of a
  list of 100,000 elements, 9,990 calls deep, was a waiting run of 1.4 MB in
  memory and of 15 GB as a copy, and was counted as 40,000 parts.

  Gives `:over` for more than `cap` parts, without walking further than that.
  """
  @spec measure(map, list, non_neg_integer) :: {:ok, non_neg_integer} | :over
  def measure(env, k, cap) when is_map(env) and is_list(k) and is_integer(cap) do
    with left when is_integer(left) <- variables(:maps.next(:maps.iterator(env)), cap),
         left when is_integer(left) and left >= 0 <- frames(k, left) do
      {:ok, cap - left}
    else
      _over -> :over
    end
  end

  @doc ~S"""
  Counts the parts of the context of a run, as `measure/3` counts what the run
  holds. Each value of a context passed the door within the limit when the run
  began, so this is a number of parts that the host chose.
  """
  @spec context_parts(map) :: non_neg_integer
  def context_parts(context) when is_map(context) do
    :maps.fold(fn _name, value, parts -> parts + @most - held(value, @most) end, 0, context)
  end

  @doc ~S"""
  What is left of a count of parts after a value that a run holds, counted as
  `measure/3` counts it, or `:over` for a value that has more parts than that.
  """
  @spec left_after(term, integer) :: non_neg_integer | :over
  def left_after(value, left) when is_integer(left) do
    case held(value, left) do
      left when is_integer(left) and left >= 0 -> left
      _over -> :over
    end
  end

  # A variable is a part, and so is a frame.
  defp variables(:none, left), do: left
  defp variables(_entry, left) when left <= 0, do: :over

  defp variables({_slot, value, iterator}, left) do
    case held(value, left - 1) do
      left when is_integer(left) -> variables(:maps.next(iterator), left)
      :over -> :over
    end
  end

  defp frames([], left), do: left
  defp frames(_frames, left) when left <= 0, do: :over

  defp frames([frame | rest], left) do
    case frame(frame, left - 1) do
      left when is_integer(left) -> frames(rest, left)
      :over -> :over
    end
  end

  defp frame({:op2r, _id, value}, left), do: held(value, left)
  defp frame({:ret, env, _call}, left), do: variables(:maps.next(:maps.iterator(env)), left)
  defp frame({:interp, _id, rest, parts, _size}, left), do: all(parts, ahead(rest, left))

  defp frame({kind, _id, rest, values}, left)
       when kind in [:build, :args, :cargs, :eargs, :largs],
       do: all(values, ahead(rest, left))

  defp frame({:applya, _id, function, rest, values}, left),
    do: all([function | values], ahead(rest, left))

  defp frame(_frame, left), do: left

  # The nodes that a frame has still to work on, a part each.
  defp ahead([], left), do: left
  defp ahead(_nodes, left) when left <= 0, do: :over
  defp ahead([_node | rest], left), do: ahead(rest, left - 1)

  defp all(_values, :over), do: :over
  defp all([], left), do: left

  defp all([value | values], left) do
    case held(value, left) do
      left when is_integer(left) -> all(values, left)
      :over -> :over
    end
  end

  # The parts of a value, as the counted walk counts them, with one difference:
  # a function value stays inside its run, so it is counted and not refused.
  defp held(_value, left) when left <= 0, do: :over
  defp held(value, left) when is_binary(value), do: left - 1 - bsr(byte_size(value), 3)
  defp held([], left), do: left - 1

  defp held([head | tail], left) do
    case held(head, left - 1) do
      left when is_integer(left) -> held(tail, left)
      :over -> :over
    end
  end

  defp held(value, left) when is_tuple(value),
    do: held_elements(value, 1, tuple_size(value), left - 1)

  defp held(%Symbol{name: name}, left) when is_binary(name),
    do: left - 1 - bsr(byte_size(name), 3)

  defp held(%Function{env: env}, left) when is_map(env),
    do: variables(:maps.next(:maps.iterator(env)), left - 1)

  defp held(%Pattern{source: source}, left) when is_binary(source),
    do: left - 1 - bsr(byte_size(source), 3)

  defp held(%Range{} = range, left), do: left - Walk.range_parts(range)

  defp held(value, left) when is_plain_map(value) or is_exposed(value),
    do: held_entries(:maps.next(:maps.iterator(value)), left - 1)

  defp held(value, left) when is_integer(value), do: left - Walk.whole_parts(value)
  defp held(_value, left), do: left - 1

  defp held_elements(_tuple, index, size, left) when index > size, do: left

  defp held_elements(tuple, index, size, left) do
    case held(:erlang.element(index, tuple), left) do
      left when is_integer(left) -> held_elements(tuple, index + 1, size, left)
      :over -> :over
    end
  end

  defp held_entries(:none, left), do: left

  defp held_entries({key, value, iterator}, left) do
    with left when is_integer(left) <- held(key, left),
         left when is_integer(left) <- held(value, left) do
      held_entries(:maps.next(iterator), left)
    end
  end

  # ------------------------------------------------------------ writing

  @doc ~S"""
  Writes a run that waits or is paused, signed with `key` when there is one.

  Gives `:over` for a run that holds more parts than its limit `:value_parts`
  allows, which can only be a paused one: a run that waits was measured when it
  began to wait.
  """
  @spec dump(Run.t(), binary | nil) :: {:ok, binary} | :over
  def dump(%Run{} = run, key) when is_binary(key) or is_nil(key) do
    case Run.kept(run) do
      {:failed, _report, body} when is_binary(body) ->
        {:ok, seal(run.program.hash, body, key)}

      {:failed, _report, :too_large} ->
        :over

      # A paused run can hold far more than may be written. Its state is counted
      # first, by the walk that builds nothing, so that a run which is refused
      # costs no memory.
      {machine, debt} ->
        if storable?(machine, run.limits.value_parts),
          do: {:ok, seal(run.program.hash, body(run, machine, debt), key)},
          else: :over
    end
  catch
    :over -> :over
  end

  @doc ~S"""
  What a run keeps when it fails: the state in which it failed, as a binary.

  The run has the status and the counters of a failed run. The place is where it
  failed, or `nil` for an error that has none, and the values are those that the
  operation which failed was given (`Ampule.Report.failed_on/2`). A value that does
  not fit beside what the run holds is left out, with a mark in its place.

  Gives `:too_large` for a run that holds more parts than its limit `:value_parts`
  allows, where it failed.
  """
  @spec keep(Run.t(), Report.t(), Run.place() | nil, [term]) :: binary | :too_large
  def keep(%Run{} = run, %Report{} = report, place, values) when is_list(values) do
    cap = run.limits.value_parts

    case held_at(place, cap) do
      {:ok, parts} ->
        values = values |> Enum.take(@most_failed_on) |> fitting(cap - parts, cap)
        body(run, {:failed, place, report, values}, 0)

      :over ->
        :too_large
    end
  rescue
    # Whatever goes wrong here must not take the error of the script with it, nor
    # carry its values out in a stack trace. A run that cannot be written is one
    # that cannot be stored.
    _exception -> :too_large
  catch
    _kind, _reason -> :too_large
  end

  defp held_at(nil, _cap), do: {:ok, 0}
  defp held_at({_id, env, k}, cap), do: measure(env, k, cap)

  # A value that does not fit was counted for nothing, so after the first of
  # them the others are looked at up to a few parts.
  defp fitting([], _left, _most), do: []

  defp fitting([value | values], left, most) do
    looked = min(left, most)

    case left_after(value, looked) do
      :over -> [:cut | fitting(values, left, @few)]
      rest -> [{:ok, value} | fitting(values, left - (looked - rest), most)]
    end
  end

  # A run that waits was measured when it began to wait.
  defp storable?({:wait, _id, _env, _k, _depth}, _cap), do: true
  defp storable?({:eval, _id, env, k, _depth}, cap), do: measure(env, k, cap) != :over

  defp storable?({:effect, _id, values, env, k, _depth}, cap),
    do: storable?(all(values, cap), env, k)

  defp storable?({state, _id, value, env, k, _depth}, cap) when state in [:cont, :back],
    do: storable?(held(value, cap), env, k)

  defp storable?(:over, _env, _k), do: false
  defp storable?(left, env, k), do: measure(env, k, left) != :over

  defp body(run, machine, debt) do
    limits = run.limits
    cap = limits.value_parts

    state =
      {{limits.source_bytes, limits.run_steps, limits.call_depth, limits.value_bytes,
        limits.integer_bits, limits.compare_parts, limits.value_parts}, run.steps, debt,
       counts(run.effects), counts(run.quotas), put_context(Run.context(run), cap),
       put_machine(machine, run.request, cap)}

    # A runner has a way of its own to keep a run, and its snapshots do not say it.
    keep = run.keep_failed == true
    state = if keep, do: Tuple.insert_at(state, tuple_size(state), true), else: state
    :erlang.term_to_binary(state, minor_version: 2)
  end

  defp seal(hash, body, nil), do: <<@magic, @format, 0, hash::binary, body::binary>>

  defp seal(hash, body, key),
    do: <<@magic, @format, 1, hash::binary, mac(key, hash, body)::binary, body::binary>>

  defp mac(key, hash, body), do: :crypto.mac(:hmac, :sha256, key, [@magic, @format, hash, body])

  defp counts(counts),
    do: counts |> Enum.sort() |> Enum.map(fn {name, count} -> {Atom.to_string(name), count} end)

  # Every value of the context passed the door when the run began, each within
  # the limit.
  defp put_context(context, cap) do
    context
    |> Enum.sort()
    |> Enum.flat_map(fn {name, value} ->
      {value, left} = put(value, cap)
      whole!(left)
      [name, value]
    end)
  end

  defp put_machine({:eval, id, env, k, _depth}, _request, cap) do
    {env, left} = put_env(env, cap)
    {k, left} = put_frames(k, left)
    whole!(left)
    {:eval, id, env, k}
  end

  defp put_machine({:effect, id, values, env, k, _depth}, _request, cap) do
    {values, left} = put_all(values, cap)
    {env, left} = put_env(env, left)
    {k, left} = put_frames(k, left)
    whole!(left)
    {:effect, id, values, env, k}
  end

  defp put_machine({state, id, value, env, k, _depth}, _request, cap)
       when state in [:cont, :back] do
    {value, left} = put(value, cap)
    {env, left} = put_env(env, left)
    {k, left} = put_frames(k, left)
    whole!(left)
    {state, id, value, env, k}
  end

  # The arguments of the request were measured apart from what the run holds,
  # when the request was made.
  defp put_machine({:wait, id, env, k, _depth}, %Request{args: args}, cap) do
    {args, left} = put_all(args, cap)
    whole!(left)
    {env, left} = put_env(env, cap)
    {k, left} = put_frames(k, left)
    whole!(left)
    {:wait, id, args, env, k}
  end

  defp put_machine({:failed, place, report, values}, _request, cap) do
    {place, left} = put_place(place, cap)
    {values, left} = put_failed_on(values, left)
    whole!(left)
    {:failed, place, put_report(report), values}
  end

  defp put_place(nil, left), do: {nil, left}

  defp put_place({id, env, k}, left) do
    {env, left} = put_env(env, left)
    {k, left} = put_frames(k, left)
    {{id, env, k}, left}
  end

  defp put_failed_on([], left), do: {[], left}

  defp put_failed_on([:cut | values], left) do
    {values, left} = put_failed_on(values, left)
    {[:cut | values], left}
  end

  defp put_failed_on([{:ok, value} | values], left) do
    {value, left} = put(value, left)
    {values, left} = put_failed_on(values, left)
    {[value | values], left}
  end

  defp put_report(%Report{message: message, hint: hint, host: host}) do
    host = if host, do: {short(host.message), short(Enum.take(host.stack, @most_frames))}
    {short(message), short(hint), host}
  end

  defp short(nil), do: nil
  defp short(texts) when is_list(texts), do: Enum.map(texts, &short/1)
  defp short(text) when byte_size(text) <= @text_bytes, do: text

  defp short(text),
    do: text |> binary_part(0, @text_bytes - 10) |> String.replace_invalid("") |> Kernel.<>("...")

  # The last part can take the count below zero.
  defp whole!(left) when left >= 0, do: :ok
  defp whole!(_left), do: throw(:over)

  defp put_env(env, left), do: put_entries(:maps.next(:maps.iterator(env)), left)

  defp put_entries(:none, left), do: {[], left}
  defp put_entries(_entry, left) when left <= 0, do: throw(:over)

  defp put_entries({slot, value, iterator}, left) do
    {value, left} = put(value, left - 1)
    {rest, left} = put_entries(:maps.next(iterator), left)
    {[slot, value | rest], left}
  end

  defp put_frames([], left), do: {[], left}
  defp put_frames(_frames, left) when left <= 0, do: throw(:over)

  defp put_frames([frame | rest], left) do
    {frame, left} = put_frame(frame, left - 1)
    {rest, left} = put_frames(rest, left)
    {[frame | rest], left}
  end

  defp put_frame({:op2r, id, value}, left) do
    {value, left} = put(value, left)
    {{:op2r, id, value}, left}
  end

  defp put_frame({:ret, env, call}, left) do
    {env, left} = put_env(env, left)
    {{:ret, env, call}, left}
  end

  # The nodes that a frame has still to work on are not written: the node of
  # the frame has them. They are counted, as measure/3 counts them, since the
  # run that is read back holds them again.
  defp put_frame({:interp, id, rest, parts, _size}, left) do
    {parts, left} = put_all(parts, put_ahead(rest, left))
    {{:interp, id, parts}, left}
  end

  defp put_frame({kind, id, rest, values}, left)
       when kind in [:build, :args, :cargs, :eargs, :largs] do
    {values, left} = put_all(values, put_ahead(rest, left))
    {{kind, id, values}, left}
  end

  defp put_frame({:applya, id, function, rest, values}, left) do
    {function, left} = put(function, put_ahead(rest, left))
    {values, left} = put_all(values, left)
    {{:applya, id, function, values}, left}
  end

  defp put_frame(frame, left), do: {frame, left}

  defp put_ahead([], left), do: left
  defp put_ahead(_nodes, left) when left <= 0, do: throw(:over)
  defp put_ahead([_node | rest], left), do: put_ahead(rest, left - 1)

  defp put_all([], left), do: {[], left}

  defp put_all([value | values], left) do
    {value, left} = put(value, left)
    {values, left} = put_all(values, left)
    {[value | values], left}
  end

  defp put(_value, left) when left <= 0, do: throw(:over)
  defp put(value, left) when is_binary(value), do: {value, left - 1 - bsr(byte_size(value), 3)}
  defp put(value, left) when is_integer(value), do: {value, left - Walk.whole_parts(value)}
  defp put(value, left) when is_float(value), do: {value, left - 1}

  defp put(value, left) when value == nil or value == true or value == false,
    do: {value, left - 1}

  defp put(value, left) when is_atom(value), do: {{:a, Atom.to_string(value)}, left - 1}
  defp put([], left), do: {[], left - 1}

  defp put([head | tail], left) do
    {head, left} = put(head, left - 1)
    {tail, left} = put(tail, left)
    {[head | tail], left}
  end

  defp put(value, left) when is_tuple(value) do
    {elements, left} = put_all(Tuple.to_list(value), left - 1)
    {{:t, elements}, left}
  end

  defp put(%Symbol{name: name}, left) when is_binary(name),
    do: {{:a, name}, left - 1 - bsr(byte_size(name), 3)}

  defp put(%Function{index: index, arity: arity, env: env}, left) do
    {env, left} = put_env(env, left - 1)
    {{:f, index, arity, env}, left}
  end

  # A regular expression is written as a script writes it. What the matcher
  # walks is in the program, and is found there again.
  defp put(%Pattern{source: source, modifiers: modifiers}, left),
    do: {{:x, source, modifiers}, left - 1 - bsr(byte_size(source), 3)}

  defp put(%Range{first: first, last: last, step: step} = range, left),
    do: {{:r, first, last, step}, left - Walk.range_parts(range)}

  defp put(value, left) when is_plain_map(value) do
    {entries, left} = put_pairs(:maps.next(:maps.iterator(value)), left - 1)
    {{:m, entries}, left}
  end

  # A struct of the host: its name as a script writes it, and its fields.
  defp put(value, left) when is_exposed(value) do
    {module, fields} = Map.pop(value, :__struct__)
    {entries, left} = put_fields(:maps.next(:maps.iterator(fields)), left - 3)
    {{:s, inspect(module), entries}, left}
  end

  defp put_fields(:none, left), do: {[], left}

  defp put_fields({field, value, iterator}, left) when is_atom(field) do
    {value, left} = put(value, left - 1)
    {rest, left} = put_fields(:maps.next(iterator), left)
    {[Atom.to_string(field), value | rest], left}
  end

  defp put_pairs(:none, left), do: {[], left}

  defp put_pairs({key, value, iterator}, left) do
    {key, left} = put(key, left)
    {value, left} = put(value, left)
    {rest, left} = put_pairs(:maps.next(iterator), left)
    {[key, value | rest], left}
  end

  # ------------------------------------------------------------ reading

  @doc ~S"""
  Reads a run from a binary.

  `program` is the program of the run, or a function that gives the program with
  a hash, or nil when it has none. With a `key`, a snapshot that is not signed
  with that key is refused before anything of it is decoded.
  """
  @spec load(binary, Program.t() | (binary -> Program.t() | nil), binary | nil, keyword) ::
          {:ok, Run.t()} | {:error, refusal}
  def load(snapshot, program, key, limits \\ [])

  def load(<<@magic, @format, signed, hash::binary-size(32), rest::binary>>, program, key, limits)
      when signed in [0, 1] do
    with {:ok, body} <- body(signed, hash, rest, key),
         {:ok, program} <- program(program, hash) do
      # A snapshot whose signature was checked is one that the host wrote, and
      # says itself what the limits of its run are. Any other is held to the
      # limits that the host names here.
      most =
        if signed == 1 and key != nil, do: nil, else: Limits.merge(program.dialect.limits, limits)

      read(body, program, most)
    end
  end

  def load(<<@magic, format, _rest::binary>>, _program, _key, _limits) when format != @format,
    do: {:error, {:format, format}}

  def load(_other, _program, _key, _limits), do: {:error, :not_a_snapshot}

  defp body(0, _hash, body, nil), do: {:ok, body}
  defp body(0, _hash, _body, _key), do: {:error, :bad_signature}
  defp body(1, _hash, <<_mac::binary-size(32), body::binary>>, nil), do: {:ok, body}

  defp body(1, hash, <<mac::binary-size(32), body::binary>>, key) do
    if :crypto.hash_equals(mac, mac(key, hash, body)),
      do: {:ok, body},
      else: {:error, :bad_signature}
  end

  defp body(1, _hash, _short, _key), do: {:error, :not_a_snapshot}

  defp program(%Program{hash: hash} = program, hash), do: {:ok, program}
  defp program(%Program{}, hash), do: {:error, {:unknown_program, hash}}

  defp program(find, hash) when is_function(find, 1) do
    case find.(hash) do
      %Program{hash: ^hash} = program ->
        {:ok, program}

      nil ->
        {:error, {:unknown_program, hash}}

      other ->
        raise ArgumentError,
              "the function given to load/3 gives the program with the hash it is asked for, " <>
                "or nil, got: #{inspect(other, limit: 5)}"
    end
  end

  @spec damaged(String.t()) :: no_return
  defp damaged(why), do: throw({:damaged, why})

  # The checks below refuse with a reason. Should one of them fail in a way that
  # nobody thought of, that is a refusal as well: a snapshot never makes load/3
  # raise.
  defp read(body, %Program{} = program, most) do
    checked(body, program, most)
  rescue
    _exception -> {:error, {:damaged, "it is not a state that Ampule wrote"}}
  catch
    {:damaged, why} -> {:error, {:damaged, why}}
    {:invalid_struct, why} -> {:error, {:invalid_struct, why}}
    _kind, _reason -> {:error, {:damaged, "it is not a state that Ampule wrote"}}
  end

  @spec invalid(String.t(), String.t()) :: no_return
  defp invalid(name, why), do: throw({:invalid_struct, name <> ": " <> why})

  defp checked(body, program, most) do
    {{limits, steps, debt, effects, quotas, context, machine}, keep_failed} = shape(decode(body))
    limits = within(limits(limits), most)
    d = facts(program, limits)

    known = Map.new(program.dialect.effects, &{Atom.to_string(&1.name), &1.name})
    effects = counted(effects, known, "an effect that was asked for")
    {machine, args} = machine(machine, d, limits.value_parts)

    if elem(machine, 0) == :failed and not keep_failed,
      do: damaged("the run failed and was not one to be kept")

    context = context(context, program, d, limits.value_parts)
    if elem(machine, 0) != :failed, do: needed!(program, context)
    steps = count(steps, "the steps")

    kept = %{
      machine: machine,
      debt: owed(count(debt, "the steps that are owed"), steps, limits, program.dialect, most),
      steps: steps,
      effects: effects,
      quotas: counted(quotas, known, "a quota"),
      request: request(machine, args, effects, d)
    }

    run = %{Run.restore(program, limits, context, kept) | keep_failed: keep_failed}
    {:ok, ended(run, machine)}
  end

  # A run that failed gets its report again, and keeps what was read in the form
  # in which it is written. That is written anew: the snapshot can have named
  # limits that the run was not given, and structs of an older shape.
  defp ended(run, {:failed, place, said, values}) do
    report = Report.made(run.program, :error, said.message, said.hint, place)
    report = %{report | host: said.host}
    body = body(run, {:failed, place, report, values}, 0)
    Run.keep(run, :failed, {:failed, report, body}, run.steps)
  end

  defp ended(run, _goes_on), do: run

  @doc ~S"""
  Where a run stood when it failed, out of what it kept: the place, or `nil` for an
  error that had none, and the values that the operation failed on, with `:cut` for
  one that was left out.

  The run was written here, or was checked when it was loaded, so the host is not
  asked again whether it takes the structs. Gives `:error` should it not be a
  state all the same.
  """
  @spec stood(Run.t()) :: {:ok, Run.place() | nil, [{:ok, term} | :cut]} | :error
  def stood(%Run{program: program, limits: limits} = run) do
    {:failed, _report, body} = Run.kept(run)
    {{_, _, _, _, _, _, machine}, true} = shape(decode(body))
    d = facts(program, limits)
    d = %{d | structs: Map.new(d.structs, fn {name, one} -> {name, %{one | check: nil}} end)}
    {{:failed, place, _said, values}, nil} = machine(machine, d, limits.value_parts)
    {:ok, place, values}
  rescue
    _exception -> :error
  catch
    _kind, _reason -> :error
  end

  # What the state of a run is held against: the program, and the limits.
  defp facts(program, limits) do
    {nodes, _functions, layout, names, {patterns, _commands, asks}} = Program.code(program)
    {_script_nodes, _script_functions, _names, blocks, handlers, _modules} = layout

    # A run holds what its script writes out, which is within the limits that
    # the program was compiled with, and what it makes, which is within its own.
    # The two differ when the host gives one run limits of its own. So a value
    # is checked against the larger of the two.
    written = program.dialect.limits

    %{
      nodes: nodes,
      names: names,
      structs:
        for(
          {module, %{name: name} = entry} <- names,
          is_atom(module),
          into: %{},
          do: {name, entry}
        ),
      limits: limits,
      plain: false,
      blocks: for({_name, _key, index} <- blocks, into: %{}, do: {index, true}),
      handlers: for({_event, index} <- handlers, into: %{}, do: {index, true}),
      made: made(nodes),
      patterns: patterns,
      asks: asks,
      bytes: max(limits.value_bytes, written.value_bytes),
      whole: bsl(1, max(limits.integer_bits, written.integer_bits)),
      depth: limits.call_depth
    }
  end

  # The VM is not asked whether a name is an atom: see Ampule.Stored for why.
  defp decode(body) do
    case Stored.read(body, @names, "it has an atom that no run holds") do
      {:ok, term} -> term
      {:error, why} -> damaged(why)
    end
  end

  defp shape({_limits, _steps, _debt, _effects, _quotas, _context, _machine} = state),
    do: {state, false}

  defp shape({limits, steps, debt, effects, quotas, context, machine, true}),
    do: {{limits, steps, debt, effects, quotas, context, machine}, true}

  defp shape(_other), do: damaged("it is not the state of a run")

  defp limits(
         {source_bytes, run_steps, call_depth, value_bytes, integer_bits, compare_parts,
          value_parts}
       ) do
    limits = %Limits{
      source_bytes: source_bytes,
      run_steps: run_steps,
      call_depth: call_depth,
      value_bytes: value_bytes,
      integer_bits: integer_bits,
      compare_parts: compare_parts,
      value_parts: value_parts
    }

    if Limits.valid?(limits), do: limits, else: damaged("a limit is not a limit")
  end

  defp limits(_other), do: damaged("the limits are not limits")

  # The limits of a run whose snapshot nobody signed: none of those that bound
  # what a run holds and what one step does is above what the host allows. They
  # are what keeps the memory of the VM, and whoever wrote the binary chose
  # them. The steps of its whole life are a counter of the run, like the steps
  # that it has used: Ampule.grant/2 raises them for one run.
  @sizes [:source_bytes, :call_depth, :value_bytes, :integer_bits, :compare_parts, :value_parts]

  defp within(limits, nil), do: limits

  defp within(limits, most) do
    Enum.reduce(@sizes, limits, fn name, limits ->
      Map.update!(limits, name, &min(&1, Map.fetch!(most, name)))
    end)
  end

  defp count(count, _what) when is_integer(count) and count >= 0 and count < @most, do: count
  defp count(_other, what), do: damaged("#{what} are not a count")

  # What a run owes it has used, so it owes no more than that. And it owes what
  # its last step cost beyond the steps of its call, so a snapshot whose
  # signature was not checked owes no more than a step can cost, whatever it
  # says. With more, the calls of the host would pay off steps for a long time
  # and the run would not move.
  defp owed(debt, steps, _limits, _dialect, nil), do: min(debt, steps)

  defp owed(debt, steps, limits, dialect, _most),
    do: debt |> min(steps) |> min(one_step(limits, dialect))

  # What one step of a run costs at the most, and some more. The choice of a
  # clause is held to the parts of two comparisons and the bytes of a script
  # (design 9.2), a call of the library and a walk along a list to less than
  # that, and work on a text to its bytes. A call of a command and a request
  # to the host are held to the parts of what they are given and of what
  # comes back, and a command costs what its dialect says on top. So a run
  # owes no more than this by the limits that it ran with, and the number
  # changes nothing for a run that is read with those.
  #
  # A run that is read with lower limits than it ran with can owe more. Its
  # number is lowered as well, and the run is not refused: it goes on some
  # calls sooner than it would have, and uses the steps that it would have
  # used. A refusal would lose that run, and would find out nobody who wrote
  # a snapshot by hand, since a number that passes is as easy to write.
  defp one_step(limits, dialect) do
    dearest = Enum.reduce(dialect.commands, 0, &max(&1.cost, &2))

    2 * limits.compare_parts + limits.source_bytes + limits.value_bytes +
      4 * limits.value_parts + dearest
  end

  # The counters of the effects, by the names that the dialect has now.
  defp counted(counts, known, what) when is_list(counts) do
    counted =
      Map.new(counts, fn
        {name, count}
        when is_map_key(known, name) and is_integer(count) and count > 0 and count < @most ->
          {Map.fetch!(known, name), count}

        _other ->
          damaged("#{what} is not an effect of the dialect with a count")
      end)

    if map_size(counted) == length(counts),
      do: counted,
      else: damaged("#{what} is there twice")
  end

  defp counted(_other, _known, what),
    do: damaged("#{what} is not an effect of the dialect with a count")

  # The functions that the program makes function values of, with the number of
  # their arguments.
  defp made(nodes) do
    for {:fn, index, arity, _kept} <- Tuple.to_list(nodes), into: %{}, do: {index, arity}
  end

  # The values of the context that the dialect still declares, each checked
  # against its type.
  defp context(stored, program, d, cap) do
    types = Map.new(program.dialect.context, fn {name, type} -> {Atom.to_string(name), type} end)
    context(stored, types, d, cap, %{})
  end

  # The program must find every name that it reads. A run that failed reads none
  # any more, and one that failed because its context was refused has none.
  defp needed!(program, context) do
    case Enum.find(program.needs.context, &(not is_map_key(context, &1))) do
      nil -> :ok
      name -> damaged("the context has no value for @#{name}, which the program reads")
    end
  end

  defp context([], _types, _d, _cap, context), do: context

  # A name that the dialect no longer declares is dropped, and its value with
  # it. Nothing of that value comes into the run, so it is not looked at: a
  # snapshot can have any number of such names, and each value would be read
  # with the whole limit of parts.
  defp context([name, _value | rest], types, d, cap, context)
       when is_binary(name) and not is_map_key(types, name),
       do: context(rest, types, d, cap, context)

  defp context([name, value | rest], types, d, cap, context) when is_binary(name) do
    {value, left} = get(value, cap, d)
    full!(left)

    cond do
      is_map_key(context, name) ->
        damaged("the context has a name twice")

      Type.check(Map.fetch!(types, name), value) ->
        context(rest, types, d, cap, Map.put(context, name, value))

      true ->
        damaged("the context has a value for @#{name} that is not of its type")
    end
  end

  defp context(_other, _types, _d, _cap, _context),
    do: damaged("the context is not names with values")

  # Where the run stands. Gives the state of the machine, and for a run that
  # waits the arguments of its request.
  defp machine({:eval, id, env, k}, d, cap) do
    _node = node!(id, d)
    {env, left} = get_env(env, cap, d)
    {k, depth, left} = get_frames(k, left, d)
    full!(left)
    {{:eval, id, env, k, depth}, nil}
  end

  defp machine({:effect, id, values, env, k}, d, cap) do
    {_effect, ids} = effect!(id, d)
    {values, left} = get_all(values, cap, d)
    if length(values) != length(ids), do: damaged("an effect has the wrong number of arguments")
    {env, left} = get_env(env, left, d)
    {k, depth, left} = get_frames(k, left, d)
    full!(left)
    {{:effect, id, values, env, k, depth}, nil}
  end

  defp machine({:cont, id, value, env, k}, d, cap) do
    {{_name, _params, _defaults, type, _savepoint, _label}, _ids} = effect!(id, d)
    {value, left} = get(value, cap, d)
    if not Type.check(type, value), do: damaged("the answer to an effect is not of its type")
    {env, left} = get_env(env, left, d)
    {k, depth, left} = get_frames(k, left, d)
    full!(left)
    {{:cont, id, value, env, k, depth}, nil}
  end

  # A value of the script that is there for a node. The node is the one of the
  # frame that waits for the value.
  defp machine({:back, id, value, env, k}, d, cap) do
    _node = node!(id, d)
    {value, left} = get(value, cap, d)
    {env, left} = get_env(env, left, d)
    {k, depth, left} = get_frames(k, left, d)
    full!(left)

    case k do
      [frame | _rest] when is_tuple(frame) and elem(frame, 1) == id ->
        {{:back, id, value, env, k, depth}, nil}

      _other ->
        damaged("a value is there for a node that does not wait for one")
    end
  end

  defp machine({:wait, id, args, env, k}, d, cap) do
    {{_name, params, _defaults, _type, _savepoint, _label}, _ids} = effect!(id, d)
    {args, left} = get_all(args, cap, d)
    full!(left)

    if not (length(args) == length(params) and
              match?({:ok, _left}, Command.arguments(params, args, cap))),
       do: damaged("the arguments of the request are not what the effect declares")

    {env, left} = get_env(env, cap, d)
    {k, depth, left} = get_frames(k, left, d)
    full!(left)
    {{:wait, id, env, k, depth}, args}
  end

  # Where a run failed can be any node. What it says beside that is text for a
  # report, and values like those of a variable.
  defp machine({:failed, place, said, values}, d, cap) do
    said = said(said)
    {place, left} = get_place(place, cap, d)

    if not few?(values, @most_failed_on),
      do: damaged("what the run failed on is not a list of a few values")

    {values, left} = get_failed_on(values, left, d)
    full!(left)
    {{:failed, place, said, values}, nil}
  end

  defp machine(_other, _d, _cap), do: damaged("it does not say where the run stands")

  defp get_place(nil, left, _d), do: {nil, left}

  defp get_place({id, env, k}, left, d) do
    _node = node!(id, d)
    {env, left} = get_env(env, left, d)
    {k, _depth, left} = get_frames(k, left, d)
    {{id, env, k}, left}
  end

  defp get_place(_other, _left, _d), do: damaged("it does not say where the run failed")

  defp get_failed_on([], left, _d), do: {[], left}

  defp get_failed_on([:cut | values], left, d) do
    {values, left} = get_failed_on(values, left, d)
    {[:cut | values], left}
  end

  defp get_failed_on([value | values], left, d) do
    {value, left} = get(value, left, d)
    {values, left} = get_failed_on(values, left, d)
    {[{:ok, value} | values], left}
  end

  # The texts of a report, which is printed and logged as it is.
  defp said({message, hint, host}) do
    %Report{
      kind: :error,
      message: text!(message),
      hint: if(hint != nil, do: text!(hint)),
      host: if(host != nil, do: said_by_host(host))
    }
  end

  defp said(_other), do: damaged("it does not say what went wrong")

  defp said_by_host({message, frames}) do
    if not few?(frames, @most_frames),
      do: damaged("the frames of the host are not a list of a few")

    %{message: text!(message), stack: Enum.map(frames, &text!/1)}
  end

  defp said_by_host(_other), do: damaged("it does not say what went wrong in the host")

  defp text!(text) do
    if is_binary(text) and byte_size(text) <= @text_bytes and String.valid?(text),
      do: text |> whole() |> Report.plain(),
      else: damaged("a text of the report is not a text within the limit")
  end

  # The request of a run that waits is made again from what the snapshot says:
  # the effect of the node, the arguments, and the number, which is how many
  # requests the run has made.
  defp request({:wait, id, _env, _k, _depth}, args, effects, d) do
    {{name, _params, _defaults, _type, savepoint, _label}, _ids} = effect!(id, d)

    if not is_map_key(effects, name),
      do: damaged("the run waits for an effect that it has not asked for")

    %Request{
      id: effects |> Map.values() |> Enum.sum(),
      effect: name,
      args: args,
      savepoint: savepoint
    }
  end

  defp request(_machine, _args, _effects, _d), do: nil

  # A list of at most so many elements.
  defp few?([], _most), do: true
  defp few?([_one | rest], most) when most > 0, do: few?(rest, most - 1)
  defp few?(_other, _most), do: false

  defp full!(left) when left >= 0, do: :ok
  defp full!(_left), do: damaged("the run holds more parts than its limit")

  defp node!(id, %{nodes: nodes}) when is_integer(id) and id >= 0 and id < tuple_size(nodes),
    do: elem(nodes, id)

  defp node!(_id, _d), do: damaged("it names a node that the program does not have")

  defp effect!(id, d) do
    case node!(id, d) do
      {:effect, number, ids} -> {elem(d.asks, number), ids}
      _other -> damaged("it names a node that is not a call of an effect")
    end
  end

  defp get_env(entries, left, d), do: get_entries(entries, left, d, %{})

  defp get_entries([], left, _d, env), do: {env, left}
  defp get_entries(_entries, left, _d, _env) when left <= 0, do: full!(-1)

  defp get_entries([slot, value | rest], left, d, env)
       when is_integer(slot) and slot >= 0 and slot < @most and not is_map_key(env, slot) do
    {value, left} = get(value, left - 1, d)
    get_entries(rest, left, d, Map.put(env, slot, value))
  end

  defp get_entries(_other, _left, _d, _env),
    do: damaged("the variables are not slots with values")

  # Gives the frames, how deep the calls are nested, and what is left of the count.
  defp get_frames(frames, left, d) do
    {frames, depth, left} = get_frames(frames, left, d, [], 0)
    if depth > d.depth, do: damaged("the calls are nested deeper than the limit")
    {frames, depth, left}
  end

  defp get_frames([], left, _d, frames, depth), do: {:lists.reverse(frames), depth, left}
  defp get_frames(_frames, left, _d, _done, _depth) when left <= 0, do: full!(-1)

  defp get_frames([frame | rest], left, d, frames, depth) do
    {frame, left} = get_frame(frame, left - 1, d)
    depth = if elem(frame, 0) == :ret, do: depth + 1, else: depth

    if elem(frame, 0) in [:took, :block] and rest != [],
      do: damaged("the frame of a block or of a handler is not the last one")

    get_frames(rest, left, d, [frame | frames], depth)
  end

  defp get_frames(_other, _left, _d, _frames, _depth),
    do: damaged("the continuation is not a list of frames")

  defp get_frame({:seq, id, next} = frame, left, d) do
    case node!(id, d) do
      {:seq, ids} when is_integer(next) and next >= 2 and next <= tuple_size(ids) -> {frame, left}
      _other -> damaged("a frame does not fit its node")
    end
  end

  defp get_frame({kind, id} = frame, left, d)
       when kind in [:match, :if, :case, :op1, :op2l, :logic, :field, :applyf] do
    if fits?(kind, node!(id, d)),
      do: {frame, left},
      else: damaged("a frame does not fit its node")
  end

  defp get_frame({:with, id, step} = frame, left, d) do
    case node!(id, d) do
      {:with, steps, _body, _clauses}
      when is_integer(step) and step >= 1 and step <= tuple_size(steps) ->
        {frame, left}

      _other ->
        damaged("a frame does not fit its node")
    end
  end

  defp get_frame({:op2r, id, value}, left, d) do
    if not fits?(:op2l, node!(id, d)), do: damaged("a frame does not fit its node")
    {value, left} = get(value, left, d)
    {{:op2r, id, value}, left}
  end

  defp get_frame({:ret, env, call}, left, d) do
    if not fits?(:ret, node!(call, d)), do: damaged("a frame does not fit its node")
    {env, left} = get_env(env, left, d)
    {{:ret, env, call}, left}
  end

  # The block that the run started at.
  defp get_frame({:block, function} = frame, left, d) do
    if not is_map_key(d.blocks, function), do: damaged("a frame names a block that is not one")
    {frame, left}
  end

  # The handler that the run is in, and where the run waited when the event
  # reached it: the call of an effect, a few of the calls that led there, and
  # how many more there were.
  defp get_frame({:took, function, wait, calls, more} = frame, left, d)
       when is_integer(more) and more >= 0 and more < @most do
    if not is_map_key(d.handlers, function),
      do: damaged("a frame names a handler that is not one")

    _effect = effect!(wait, d)

    if not (few?(calls, 5) and Enum.all?(calls, &fits?(:ret, node!(&1, d)))),
      do: damaged("a frame does not fit its node")

    {frame, left}
  end

  # The pieces of a text that is being put together.
  defp get_frame({:interp, id, parts}, left, d) do
    case node!(id, d) do
      {:interp, ids} when is_list(parts) and length(parts) < length(ids) ->
        {size, left} = pieces(parts, 0, left, d)
        rest = Enum.drop(ids, length(parts) + 1)
        {{:interp, id, rest, Enum.map(parts, &whole/1), size}, get_ahead(rest, left)}

      _other ->
        damaged("a frame does not fit its node")
    end
  end

  defp get_frame({kind, id, values}, left, d)
       when kind in [:build, :args, :cargs, :eargs, :largs] do
    ids = parts!(kind, node!(id, d))
    {values, left} = get_all(values, left, d)

    if length(values) >= length(ids),
      do: damaged("a frame has more values than its node has parts")

    rest = Enum.drop(ids, length(values) + 1)
    {{kind, id, rest, values}, get_ahead(rest, left)}
  end

  defp get_frame({:applya, id, function, values}, left, d) do
    ids = parts!(:applya, node!(id, d))
    {function, left} = get(function, left, d)
    {values, left} = get_all(values, left, d)

    if length(values) >= length(ids),
      do: damaged("a frame has more values than its node has parts")

    rest = Enum.drop(ids, length(values) + 1)
    {{:applya, id, function, rest, values}, get_ahead(rest, left)}
  end

  defp get_frame(_other, _left, _d),
    do: damaged("the continuation has something that is not a frame")

  # The nodes that a frame has still to work on, a part each: see measure/3.
  defp get_ahead([], left), do: left
  defp get_ahead(_nodes, left) when left <= 0, do: full!(-1)
  defp get_ahead([_node | rest], left), do: get_ahead(rest, left - 1)

  defp fits?(:match, {:match, _pattern, _value}), do: true
  defp fits?(:if, {:if, _condition, _then, _otherwise}), do: true
  defp fits?(:case, {:case, _subject, _clauses}), do: true
  defp fits?(:op1, {:op1, _operator, _operand}), do: true
  defp fits?(:op2l, {:op2, _operator, _left, _right}), do: true
  defp fits?(:logic, {logic, _left, _right}), do: logic in [:and, :or, :andalso, :orelse]
  defp fits?(:field, {:field, _map, _key}), do: true
  defp fits?(:applyf, {:apply, _function, _args, _tail?}), do: true
  defp fits?(:ret, {:call, _function, _args, _tail?}), do: true
  defp fits?(:ret, {:apply, _function, _args, _tail?}), do: true
  defp fits?(_kind, _node), do: false

  # The nodes that a frame of this kind works through.
  defp parts!(:build, {kind, ids}) when kind in [:tuple, :list, :cons, :map, :update, :range],
    do: ids

  defp parts!(:build, {kind, ids, _how}) when kind in [:bits, :struct, :restruct], do: ids
  defp parts!(:args, {:call, _function, ids, _tail?}), do: ids
  defp parts!(:cargs, {:command, _command, ids}), do: ids
  defp parts!(:eargs, {:effect, _effect, ids}), do: ids
  defp parts!(:largs, {:lib, _called, ids}), do: ids
  defp parts!(:applya, {:apply, _function, ids, _tail?}), do: ids
  defp parts!(_kind, _node), do: damaged("a frame does not fit its node")

  # Gives the bytes of the pieces together and what is left of the count.
  defp pieces([], size, left, d) when size <= d.bytes, do: {size, left}

  defp pieces([piece | rest], size, left, d) when is_binary(piece) and left > 0,
    do: pieces(rest, size + byte_size(piece), left - 1 - bsr(byte_size(piece), 3), d)

  defp pieces(_other, _size, _left, _d),
    do: damaged("the pieces of a text are not text within the limits")

  defp get_all([], left, _d), do: {[], left}

  defp get_all([value | values], left, d) do
    {value, left} = get(value, left, d)
    {values, left} = get_all(values, left, d)
    {[value | values], left}
  end

  defp get_all(_other, _left, _d), do: damaged("a list of values is not a list")

  # A value, made anew from what was read, with what is left of the count.
  defp get(_term, left, _d) when left <= 0, do: full!(-1)

  defp get(term, left, d) when is_integer(term) do
    if term < d.whole and term > -d.whole,
      do: {term, left - Walk.whole_parts(term)},
      else: damaged("a whole number is over the limit")
  end

  defp get(term, left, _d) when is_float(term), do: {term, left - 1}

  defp get(term, left, d) when is_binary(term) do
    if byte_size(term) <= d.bytes,
      do: {whole(term), left - 1 - bsr(byte_size(term), 3)},
      else: damaged("a text is over the limit")
  end

  defp get(term, left, _d) when term == nil or term == true or term == false,
    do: {term, left - 1}

  defp get({:a, name}, left, d) do
    cond do
      not Symbol.name?(name) -> damaged("an atom has no name")
      is_map_key(d.names, name) -> {Map.fetch!(d.names, name), left - 1}
      true -> {%Symbol{name: whole(name)}, left - 1 - bsr(byte_size(name), 3)}
    end
  end

  defp get([], left, _d), do: {[], left - 1}

  defp get([head | tail], left, d) when is_list(tail) do
    {head, left} = get(head, left - 1, d)
    {tail, left} = get(tail, left, d)
    {[head | tail], left}
  end

  defp get({:t, elements}, left, d) do
    {elements, left} = get_all(elements, left - 1, d)
    {:erlang.list_to_tuple(elements), left}
  end

  defp get({:m, entries}, left, d) do
    {pairs, left} = get_pairs(entries, left - 1, d, [])
    map = :maps.from_list(pairs)

    if map_size(map) == length(pairs),
      do: {map, left},
      else: damaged("a map has a key twice")
  end

  defp get({:f, index, arity, entries}, left, d) do
    if d.plain, do: damaged("a struct holds a function value")

    if not (is_map_key(d.made, index) and Map.fetch!(d.made, index) === arity),
      do: damaged("a function value is of a function that the program does not make")

    {env, left} = get_env(entries, left - 1, d)
    {%Function{index: index, arity: arity, env: env}, left}
  end

  defp get({:x, source, modifiers}, left, d) do
    if d.plain, do: damaged("a struct holds a regular expression")

    # A run holds no other regular expressions than those of its program: only
    # ~r makes one. The value is made of the text that the program has, so that
    # all the values of one pattern share it.
    case Pattern.find(d.patterns, %Pattern{source: source, modifiers: modifiers}) do
      %Compiled{source: source, modifiers: modifiers} ->
        {%Pattern{source: source, modifiers: modifiers}, left - 1 - bsr(byte_size(source), 3)}

      nil ->
        damaged("a regular expression is not one that the program has")
    end
  end

  defp get({:r, first, last, step}, left, d) do
    whole? = fn number -> is_integer(number) and number < d.whole and number > -d.whole end

    if whole?.(first) and whole?.(last) and whole?.(step) and step != 0 do
      range = %Range{first: first, last: last, step: step}
      {range, left - Walk.range_parts(range)}
    else
      damaged("a range is not whole numbers within the limit with a step that is not 0")
    end
  end

  defp get({:s, name, entries}, left, d) when is_binary(name) and is_list(entries) do
    entry = Map.get(d.structs, name) || unknown(name)
    known = Map.new(entry.keys, &{Atom.to_string(&1), &1})

    # What a struct holds goes to code of the host, so it holds no function.
    {pairs, after_it} = get_fields(entries, left - 3, %{d | plain: true}, known, [])
    fields = :maps.from_list(pairs)
    if map_size(fields) != length(pairs), do: damaged("a struct has a field twice")

    if map_size(fields) == map_size(known) and Enum.all?(entry.keys, &is_map_key(fields, &1)),
      do: {accepted(entry, Map.put(fields, :__struct__, entry.module)), after_it},
      else: upgraded(entry, fields, left, d)
  end

  defp get(_other, _left, _d), do: damaged("it holds something that a script cannot hold")

  # The struct of a stored value is one that the dialect shares today.
  @spec unknown(term) :: no_return
  defp unknown(name) do
    if Symbol.name?(name) and byte_size(name) <= 255,
      do: invalid(name, "the dialect does not expose this struct"),
      else: damaged("a struct has no name")
  end

  # The fields of a struct, by their names. Each is a part, as a key of a map is.
  defp get_fields([], left, _d, _known, pairs), do: {pairs, left}

  defp get_fields([field, value | rest], left, d, known, pairs) do
    key =
      case known do
        %{^field => key} -> key
        _other -> old_field(field)
      end

    {value, left} = get(value, left - 1, d)
    get_fields(rest, left, d, known, [{key, value} | pairs])
  end

  defp get_fields(_other, _left, _d, _known, _pairs),
    do: damaged("a struct has a field without a value")

  # A field that the struct had when it was stored and has no longer. Its name
  # stays a text while the struct is read, and the struct is read on like any
  # other. Whether the VM has an atom of that name is not asked here.
  defp old_field(field) do
    if Symbol.name?(field) and byte_size(field) <= 255 and field != "__struct__",
      do: field,
      else: damaged("a field of a struct has no name")
  end

  # A struct that has the fields of today is checked by the host's own rule.
  defp accepted(%{name: name} = entry, struct) do
    case Exposed.check(entry, struct) do
      :ok ->
        struct

      {:refused, message} ->
        invalid(name, message)

      {:failed, host} ->
        invalid(name, "its check failed inside the host application: " <> host.message)
    end
  end

  # A struct that was stored with other fields. What the upgrade of the host
  # makes of it is a value of the host, and passes the door.
  defp upgraded(%{name: name, module: module} = entry, fields, left, d) do
    case Exposed.upgrade(entry, by_atoms(entry, fields)) do
      :none ->
        invalid(name, changed(fields, entry.keys))

      {:failed, host} ->
        invalid(name, "its upgrade failed inside the host application: " <> host.message)

      {:ok, made} ->
        case Door.admit(made, d.names, d.limits) do
          {:ok, struct, parts}
          when is_exposed(struct) and :erlang.map_get(:__struct__, struct) == module ->
            {struct, left - parts}

          {:ok, _other, _parts} ->
            invalid(name, "its upgrade gave something that is not a #{name}")

          {:error, refusal} ->
            invalid(
              name,
              "what its upgrade gave cannot be handed to a script: " <> Door.words(refusal)
            )
        end
    end
  end

  # The fields as the function of the host takes them, by their atoms. That
  # function names the fields that it brings up to date, so their atoms are
  # there, and an atom is never made here. A field whose name is no atom of
  # the VM is one that no code of the host names: its struct is not handed to
  # the function, and is refused like any struct with a field that it does not
  # have now, for the first such field by its name.
  #
  # Without such a function the struct is refused in any case, and the VM is
  # not asked. So neither the words of that refusal nor the time that it takes
  # say which atoms the VM has.
  defp by_atoms(%{upgrade: nil}, fields), do: fields

  defp by_atoms(%{name: name}, fields) do
    pairs = for {field, value} <- fields, do: {atom_of(field), value}

    case for {field, _value} <- pairs, is_binary(field), do: field do
      [] -> Map.new(pairs)
      unnamed -> invalid(name, stored_with(unnamed))
    end
  end

  # The atom of the name of a field, when the VM has that atom.
  defp atom_of(field) when is_atom(field), do: field

  defp atom_of(field) do
    String.to_existing_atom(field)
  rescue
    ArgumentError -> field
  end

  # How the fields of a stored struct differ from those the struct has now.
  defp changed(fields, keys) do
    missing = for key <- keys, not is_map_key(fields, key), do: inspect(key)

    case missing do
      [] -> fields |> Map.keys() |> Enum.filter(&is_binary/1) |> stored_with()
      [one] -> "missing #{one}"
      several -> "missing " <> Enum.join(several, ", ")
    end
  end

  # Names the first, by its name, of the fields that a struct was stored with
  # and does not have now, as a script writes an atom. The words and the order
  # are the same for a name that is an atom of the VM and for one that is not.
  defp stored_with(fields) do
    shown = Ampule.Render.text(%Symbol{name: Enum.min(fields)}, 60)
    "it was stored with the field #{shown}, which the struct does not have now"
  end

  defp get_pairs([], left, _d, pairs), do: {pairs, left}

  defp get_pairs([key, value | rest], left, d, pairs) do
    {key, left} = get(key, left, d)

    if not is_key(key), do: damaged("a map has a key that is not a number, an atom or a text")
    if not is_entry_key(key), do: damaged("a map has a key that is longer than a key can be")

    {value, left} = get(value, left, d)
    get_pairs(rest, left, d, [{key, value} | pairs])
  end

  defp get_pairs(_other, _left, _d, _pairs), do: damaged("a map is not keys with values")

  # A text that is a slice of the snapshot would keep all of it in memory.
  defp whole(text) do
    if :binary.referenced_byte_size(text) > byte_size(text),
      do: :binary.copy(text),
      else: text
  end
end
