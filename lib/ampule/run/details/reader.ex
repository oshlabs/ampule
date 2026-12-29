defmodule Ampule.Run.Details.Reader do
  @moduledoc false
  # Makes the details of a run out of its state and its program.
  #
  # A run holds the values of a script as the BEAM stores them, where a part that
  # is used in several places is stored once. A tuple that is nested in itself 60
  # times takes 180 words there, and 2^60 parts when somebody walks through it,
  # copies it or sends it. The details are there to be walked through and to be
  # sent. So every value is counted before anything is made of it, with the walk
  # that counts a run before it is written, and one that does not fit gets a mark.
  #
  # ## What the work is bounded by
  #
  #   - Together the values have as many parts as the limit :value_parts says,
  #     from the nearest call outwards. A variable is a part by itself.
  #   - A value that does not fit was counted for nothing, up to all that was
  #     left, and a script can hold thousands of those. So that work has a count
  #     of its own, of ten times the limit. When it is used up, a value is looked
  #     at up to 64 parts, and one that has more gets a mark.
  #   - A mark is larger than many a value. The first characters are there for
  #     the first 1,000 values that do not fit, and "..." for the others.
  #   - The variables of all calls are no more than the limit :value_parts. A call
  #     that would bring more is counted with those that are not shown. The
  #     nearest call is always there: the text of the script bounds how many
  #     variables one call has.

  import Ampule.Walk, only: [is_exposed: 1, is_plain_map: 1]

  alias Ampule.Door
  alias Ampule.Exposed
  alias Ampule.Function
  alias Ampule.Pattern
  alias Ampule.Program
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Run
  alias Ampule.Run.Details
  alias Ampule.Run.Details.Mark
  alias Ampule.Snapshot

  # How many times the limit is walked for values that do not fit, the parts
  # that a value is looked at for after that, the values that have a text in
  # their mark, and the characters of such a text.
  @spare 10
  @few 64
  @texts 1_000
  @text 200

  @hidden %Mark{kind: :hidden, text: "#Hidden"}
  @cut %Mark{kind: :too_large, text: "..."}

  @doc ~S"""
  The details of a run that stands at a place, or that failed there. The report is
  the one that `Ampule.where/1` gives for the run.

  A run that failed has the values that the operation failed on, with `:cut` for one
  that was left out. An error without a place, such as one of the context, has `nil`
  for it, and no calls.
  """
  @spec read(
          Run.t(),
          Run.place() | nil,
          [{:ok, term} | :cut],
          Report.t(),
          pos_integer,
          boolean
        ) :: Details.t()
  def read(%Run{} = run, place, failed_on, %Report{} = report, most, hidden)
      when is_list(failed_on) and is_integer(most) and is_boolean(hidden) do
    look = look(run.program, hidden)
    cap = run.limits.value_parts
    {calls, more} = place |> open(look) |> Enum.split(most)
    {calls, beyond} = within(calls, cap, look)
    # What a failed run holds was counted when it was kept, so all of it fits.
    {failed_on, count} = Enum.map_reduce(failed_on, count(cap), &failed_on(&1, &2, look))
    {calls, _count} = Enum.map_reduce(calls, count, &call(&1, &2, look))

    %Details{
      report: report,
      calls: calls,
      more_calls: beyond + length(more),
      failed_on: failed_on,
      context: context(Run.context(run), cap, look)
    }
  end

  defp failed_on(:cut, count, _look), do: {@cut, count}

  # A variable is a part by itself, and this value is in none.
  defp failed_on({:ok, value}, %{left: left} = count, look),
    do: value(value, %{count | left: left + 1}, look)

  # What stays the same while a run is read.
  defp look(program, hidden) do
    {nodes, _functions, layout, shared, _tables} = Program.code(program)
    debug = Program.debug(program)
    files = Program.texts(program)
    first = elem(layout, 0)
    written = written(nodes, first, debug, files)

    %{
      debug: debug,
      files: files,
      first: first,
      shared: shared,
      hidden: hidden,
      written: written,
      # Function values keep their variables by slot. The names are looked up in
      # a table that is made once: made anew for each of them, it took 300 ms for
      # a run that holds many.
      names: if(written == %{}, do: %{}, else: Map.new(debug.slots, &by_slot/1))
    }
  end

  # The text for the function values of each function: where it was written. It
  # is made once for each, because a run can hold tens of thousands of values of
  # one function. Every &name/2 of a script is a value of one function, which is
  # the first of them.
  defp written(nodes, first, debug, files) do
    for id <- 0..(first - 1)//1, {:fn, index, arity, _kept} <- [elem(nodes, id)], reduce: %{} do
      %{^index => _text} = written -> written
      written -> Map.put(written, index, written_at(id, index, arity, debug, files))
    end
  end

  defp written_at(id, index, arity, debug, files) do
    place = Report.place(id, debug, files)

    what =
      case elem(debug.labels, index) do
        "&" <> _name = capture -> capture
        _a_function_in -> "fn/#{arity}"
      end

    Report.plain("#Function<#{what} at #{Report.shown(place)}:#{place.line}:#{place.column}>")
  end

  defp by_slot({space, entries}),
    do: {space, Map.new(entries, fn {slot, name, _from, _to} -> {slot, name} end)}

  defp count(cap), do: %{left: cap, spare: @spare * cap, texts: @texts}

  # ------------------------------------------------------------ the calls

  # The calls of the script that have not returned, the nearest first: the node,
  # the variables and the function of the library that the call went through.
  # The place where the run stands is read as if a call from there had to return.
  #
  # The calls inside the library are left out, as in a report. Of those between
  # two calls of the script, the outermost says what the script had called.
  defp open(nil, _look), do: []
  defp open({id, env, k}, look), do: open([{:ret, env, id} | k], nil, look)

  defp open([], _through, _look), do: []

  defp open([{:ret, _env, id} | k], _through, %{first: first} = look) when id >= first,
    do: open(k, Report.library(id, look.debug), look)

  defp open([{:ret, env, id} | k], through, look),
    do: [{id, env, through} | open(k, nil, look)]

  defp open([_frame | k], through, look), do: open(k, through, look)

  # The variables that a call holds: first those that can be read at its place,
  # which are the ones of a report, and then the others.
  #
  # A variable that is written down twice is there once. The doubles are found
  # by sorting, as in Report.in_sight/3, and not with a map of the names: a
  # script can choose names that a map cannot tell apart by their hash.
  defp names({id, env, through}, %{debug: debug}) do
    seen = Report.in_sight(id, env, debug)
    slots = MapSet.new(seen, fn {_name, slot} -> slot end)
    space = elem(debug.spaces, elem(debug.owners, id))

    others =
      for {slot, name, _from, _to} <- Map.get(debug.slots, space, []),
          is_map_key(env, slot) and not MapSet.member?(slots, slot),
          do: {slot, name}

    names =
      for({name, slot} <- seen, do: {name, slot, true}) ++
        for {slot, name} <- Enum.dedup(Enum.sort(others)), do: {name, slot, false}

    {id, env, through, names}
  end

  # The calls with their variables, for as long as those are no more than the
  # limit together, and how many calls there are beyond.
  defp within(calls, cap, look) do
    {given, _left} =
      Enum.reduce_while(calls, {[], cap}, fn call, {given, left} ->
        call = names(call, look)
        left = left - length(elem(call, 3))

        if left < 0 and given != [],
          do: {:halt, {given, left}},
          else: {:cont, {[call | given], left}}
      end)

    {Enum.reverse(given), length(calls) - length(given)}
  end

  defp call({id, env, through, names}, count, look) do
    {variables, count} =
      Enum.map_reduce(names, count, fn {name, slot, visible}, count ->
        {value, count} = value(Map.fetch!(env, slot), count, look)
        {%{name: name, value: value, visible: visible}, count}
      end)

    call = id |> Report.place(look.debug, look.files) |> Map.put(:through, through)
    {Map.put(call, :variables, variables), count}
  end

  defp context(context, cap, look) do
    {values, _count} =
      context
      |> :maps.to_list()
      |> List.keysort(0)
      |> Enum.map_reduce(count(cap), fn {name, value}, count ->
        {value, count} = value(value, count, look)
        {{name, value}, count}
      end)

    values
  end

  # ------------------------------------------------------------ the values

  defp value(value, %{left: left, spare: spare} = count, look) do
    # A variable is a part, whatever it holds.
    most = if spare > 0, do: left - 1, else: min(left - 1, @few)

    case Snapshot.left_after(value, most) do
      :over ->
        {too_large(value, count, look),
         %{count | spare: spare - max(most, 0), texts: max(count.texts - 1, 0)}}

      rest ->
        {given(value, look), %{count | left: left - 1 - (most - rest)}}
    end
  end

  defp too_large(_value, %{texts: 0}, _look), do: @cut

  defp too_large(value, _count, look),
    do: %Mark{kind: :too_large, text: Report.plain(Render.text(value, @text, look.shared))}

  # A value in the form in which a result leaves the script, with its marks. It
  # was counted, so all of it can be gone through.
  defp given([head | tail], look), do: [given(head, look) | given(tail, look)]

  defp given(value, look) when is_tuple(value),
    do: value |> Tuple.to_list() |> given(look) |> List.to_tuple()

  # The map is made in one go: putting in one key after the other can be made
  # slow with keys that hash the same.
  defp given(value, look) when is_plain_map(value) do
    value
    |> :maps.to_list()
    |> Enum.map(fn {key, value} -> {Door.leave(key), given(value, look)} end)
    |> :maps.from_list()
  end

  defp given(%Function{} = function, look), do: function(function, look)

  defp given(%Pattern{} = pattern, _look),
    do: %Mark{kind: :regex, text: Report.plain(Pattern.written(pattern))}

  defp given(value, look) when is_exposed(value) do
    readable =
      case Exposed.entry(look.shared, value) do
        %{readable: readable} -> readable
        nil -> []
      end

    :maps.map(
      fn
        :__struct__, module ->
          module

        field, value ->
          if look.hidden or field in readable, do: given(value, look), else: @hidden
      end,
      value
    )
  end

  # Numbers, texts, atoms of both kinds and ranges.
  defp given(value, _look), do: Door.leave(value)

  defp function(%Function{index: index, arity: arity, env: env}, look) do
    names = Map.get(look.names, elem(look.debug.spaces, index), %{})

    variables =
      for {slot, value} <- env |> :maps.to_list() |> List.keysort(0),
          %{^slot => name} <- [names],
          do: %{name: name, value: given(value, look), visible: true}

    # A function value of the library has no place in the text of a script.
    text = Map.get(look.written, index, "#Function<fn/#{arity}>")
    %Mark{kind: :function, text: text, variables: variables}
  end
end
