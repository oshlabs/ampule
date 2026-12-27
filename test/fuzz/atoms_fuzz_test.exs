defmodule Ampule.AtomsFuzzTest do
  @moduledoc false
  # Atoms are never freed, and the table of atoms is one for the whole VM. With
  # structs a script has more places for a name of its own choosing: the name
  # of a struct, the name of a field, an atom inside a struct. A host hands
  # over terms with such names in them, and loads a snapshot that somebody may
  # have rewritten. None of these names may become an atom, whether the script
  # compiles, is refused, runs or fails.
  #
  # Blocks and handlers add places: the key of a block, the event of a handler
  # and the variable for its value. A host names a block when it starts a run,
  # and sends an event with a value.
  #
  # Script modules add more: the name of a module in an import, in a call and
  # in a function value, which goes to the loader of the host as a text, and
  # every name in the text that the loader gives.
  #
  # Each script is run twice, with one name and then with another, and the
  # atoms are counted around the second run: the first run loads the modules
  # that are used and makes what atoms they make.
  #
  # Not async: nothing else may make atoms while this test counts them.
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Program
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Blocks
  alias Ampule.Test.Dialplan
  alias Ampule.Test.Fuzz
  alias Ampule.Test.StructGenerators
  alias Ampule.Test.Toolbox

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "no name in a script with structs becomes an atom (seed #{seed})" do
      check all template <- StructGenerators.template(),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(25) do
        assert counted(template) == :same, template
      end
    end
  end

  test "no name in any one place becomes an atom" do
    ends =
      for place <- StructGenerators.places() do
        template = StructGenerators.preamble() <> place <> "\nv"
        assert counted(template) == :same, place
        template |> exercise(fresh("ending")) |> String.split(":", parts: 2) |> hd()
      end

    # The places are of every kind: refused by the compiler, failing in a run,
    # and going well.
    assert Enum.count(ends, &(&1 == "refused")) > 10
    assert Enum.count(ends, &(&1 == "failed")) > 10
    assert Enum.count(ends, &(&1 == "done")) > 10
  end

  test "the test notices an atom that is made" do
    # What Ampule must never do with a name of a script.
    mint = &String.to_atom/1

    template = StructGenerators.preamble() <> "v = :NAME"
    assert counted(template) == :same
    assert counted(template, &{exercise(&1, &2), mint.(&2)}) == :more

    block = ~s|mode :NAME do\n  ask("a")\nend|
    assert counted(block, &blocks/2) == :same
    assert counted(block, &{blocks(&1, &2), mint.(&2)}) == :more
  end

  # Scripts of blocks and handlers, each with a name in one place.
  @blocks [
    ~s|mode :NAME do\n  ask("a")\nend|,
    ~s|mode :"NAME and more" do\n  [:NAME, ask("NAME")]\nend|,
    ~s|mode :NAME do\n  NAME = 1\n  NAME + ask(1)\nend|,
    ~s|route "NAME" do\n  ask("NAME")\nend\n\nmode :NAME do\n  notify(:NAME)\nend|,
    ~s|main do\n  ask("a")\nend\n\non :poke, NAME do\n  [NAME, :NAME, ask("b")]\nend|,
    ~s|main do\n  ask("a")\nend\n\non :poke, what do\n  %{NAME: what}.other\nend|,
    ~s|main do\n  ask("a")\nend\n\non :tick do\n  raise "NAME"\nend\n\non :stop do\n  :NAME\nend|,
    ~s|def NAME(x), do: ask(x)\n\nstep 1 do\n  NAME("a")\nend\n\non :stop do\n  NAME(:NAME)\nend|,
    ~s|main do\n  f = fn :NAME -> ask("a") end\n  f.(:NAME)\n  f.(1)\nend|,
    ~s|NAME do\n  1\nend|,
    ~s|NAME :key do\n  1\nend|,
    ~s|mode NAME do\n  1\nend|,
    ~s|mode :NAME, :NAME do\n  1\nend|,
    ~s|mode :NAME do\n  1\nend\n\nmode :NAME do\n  2\nend|,
    ~s|step :NAME do\n  1\nend|,
    ~s|route :NAME do\n  1\nend|,
    ~s|main do\n  1\nend\n\non :NAME do\n  1\nend|,
    ~s|main do\n  1\nend\n\non :NAME, NAME do\n  1\nend|,
    ~s|main do\n  1\nend\n\non :poke, :NAME do\n  1\nend|,
    ~s|main do\n  1\nend\n\non NAME do\n  1\nend|,
    ~s|main do\n  mode(:NAME)\nend|,
    ~s|main do\n  NAME()\nend|,
    ~s|def mode(NAME), do: NAME\n\nmain do\n  1\nend|,
    ~s|main do\n  on :NAME do\n    1\n  end\nend|,
    ~s|NAME = 1|
  ]

  test "no name of a block, of a key or of an event becomes an atom" do
    ends =
      for script <- @blocks do
        assert counted(script, &blocks/2) == :same, script
        script |> blocks(fresh("ending")) |> String.split(":", parts: 2) |> hd()
      end

    assert Enum.frequencies(ends) == %{"refused" => 16, "ran" => 9}
  end

  # Scripts that name a script module, each with a name in one place. The
  # loader of the test has a module for every name, apart from the names that
  # start with Missing, Wrong, Broken and Other.
  @modules [
    ~s|import MNAME\nNAME(1)|,
    ~s|MNAME.NAME(1)|,
    ~s|f = &MNAME.NAME/1\nf.(:NAME)|,
    ~s|import MNAME\nf = &NAME/1\nf.("NAME")|,
    ~s|MNAME.Sub_NAME.NAME(%{})|,
    ~s|MNAME.field(%{NAME: 1})|,
    ~s|MNAME.field(%{other: :NAME})|,
    ~s|def NAME(x), do: MNAME.field(x)\nNAME(:NAME)|,
    ~s|MNAME.missing_NAME(1)|,
    ~s|MNAME.NAME(1, 2)|,
    ~s|MNAME.private_NAME(1)|,
    ~s|import MNAME\nimport ONAME\nNAME(2)|,
    ~s|import MNAME\ndef NAME(x), do: x\nNAME(2)|,
    ~s|import MNAME\nother_NAME(2)|,
    ~s|import NAME|,
    ~s|import :NAME|,
    ~s|import "NAME"|,
    ~s|import MNAME, only: [NAME: 1]|,
    ~s|import MNAME.|,
    ~s|NAME.f(1)|,
    ~s|:NAME.f(1)|,
    ~s|x = MNAME\nx.NAME|,
    ~s|Missing_NAME.f(1)|,
    ~s|import Missing_NAME|,
    ~s|&Missing_NAME.NAME/2|,
    ~s|Wrong_NAME.f(1)|,
    ~s|Broken_NAME.f(1)|,
    ~s|Other_NAME.f(1)|,
    ~s|defmodule MNAME do\n  def NAME, do: 1\nend|,
    ~s|if true do\n  import MNAME\nend|
  ]

  @module ~S"""
  defmodule THIS do
    def NAME(x), do: {:NAME, x, ask("NAME")}
    def field(x), do: x.NAME
    defp private_NAME(x), do: x
    def uses(x), do: private_NAME(x)
  end
  """

  # Scripts with a name in a regular expression or next to one: the name of a
  # group, a name where a pattern has none, a modifier, an option.
  @patterns [
    ~S'Regex.named_captures(~r/(?<NAME>a)(?P<NAME2>b)?/, "ab")',
    ~S'Regex.names(~r/(?<NAME>a)(?<bNAME>b)/)',
    ~S'inspect(~r/NAME(?<NAME>x)/)',
    ~S'~r/a/NAME',
    ~S'Regex.run(~r/(?<NAME>a)\k<NAME>/, "a")',
    ~S'Regex.replace(~r/(?<NAME>a)/, "a", "\\g{NAME}")',
    ~S'"a" =~ ~r/[[:NAME:]]/',
    ~S'"a" =~ ~r/\p{NAME}/u',
    ~S'"a" =~ ~r/(?NAME)/',
    ~S'String.split("a,b", ~r/(?<NAME>,)/, NAME: 1)',
    ~S'Regex.NAME(~r/a/, "a")',
    ~S'Regex.replace(~r/a/, "a", "x", NAME: true)',
    ~S'~r/(?<NAME>a/',
    ~S'~r/(?<NAME>a)(?<NAME>b)/',
    ~S'{~r/(?<NAME>a)/, :NAME}',
    ~S'x = ~r/(?<NAME>a)/; x.NAME',
    ~S'Regex.scan(~r/(?<NAME>a|b)+?/, String.duplicate("ab", 3000))',
    ~S'Regex.named_captures(~r/(?<NAME>a|b)*c/, String.duplicate("ab", 3000))'
  ]

  test "no name of a group and no other name in a regular expression becomes an atom" do
    ends =
      for pattern <- @patterns do
        template = "main do\n  " <> pattern <> "\nend"
        assert counted(template, &blocks/2) == :same, pattern
        template |> blocks(fresh("ending")) |> String.split(":", parts: 2) |> hd()
      end

    # Some of them are refused by the compiler, and some run.
    assert Enum.count(ends, &(&1 == "refused")) > 5
    assert Enum.count(ends, &(&1 == "ran")) > 5
  end

  test "no name of a script module and no name in one becomes an atom" do
    ends =
      for script <- @modules do
        assert counted(script, &modules/2) == :same, script
        script |> modules(fresh("ending")) |> String.split(":", parts: 2) |> hd()
      end

    assert Enum.frequencies(ends) == %{"refused" => 22, "ran" => 8}

    # The two imports of one name are told apart by the module, and are refused.
    assert modules(~s|import MNAME\nimport ONAME\nNAME(2)|, "twice") =~
             "twice/1 is imported from Mtwice and from Otwice"

    # What Ampule must never do with the name of a module.
    mint = &String.to_atom/1
    assert counted(hd(@modules), &{modules(&1, &2), mint.("Elixir.M" <> &2)}) == :more
  end

  # The loader of a host that has a module for every name, with the name of the
  # test in it, and that has no module, another module, a module with a mistake
  # and a module that names a module that is not there for some names.
  defp loader(name) do
    fn
      "Missing" <> _rest ->
        :error

      "Wrong" <> _rest ->
        {:ok, "defmodule Not_#{name} do\nend"}

      "Broken" <> _rest = module ->
        {:ok, "defmodule #{module} do\n  def f(x), do: #{name}\nend", file: name <> ".amp"}

      "Other" <> _rest = module ->
        {:ok, "defmodule #{module} do\n  def f(x), do: Missing_#{name}.g(x)\nend"}

      module ->
        text = @module |> StructGenerators.named(name) |> String.replace("THIS", module)
        {:ok, text, file: name <> ".amp"}
    end
  end

  # Everything that is done with a script that is built from modules and makes
  # text out of it: compiling it, the diagnostic with its place in a module,
  # the list of its modules, storing and loading the program, running it,
  # storing the run where it waits inside a module, and the reports with the
  # line of the module.
  defp modules(template, name) do
    source = StructGenerators.named(template, name)
    loader = loader(name)

    case Ampule.compile(source, Toolbox, file: "atoms.amp", loader: loader) do
      {:error, [diagnostic]} ->
        "refused: " <> inspect(diagnostic.module) <> Diagnostic.format(diagnostic)

      {:ok, program} ->
        stored = Program.dump(program)
        {:ok, program} = Program.load(stored, Toolbox)
        {:error, _refusal} = Program.load(renamed(stored, name), Toolbox)
        outcome = Ampule.run(program, context: Toolbox.context(), steps: 5_000)

        "ran: " <>
          Enum.map_join(program.modules, &"#{&1.name} #{&1.file} ") <>
          in_module(outcome, program, source, loader) <>
          in_module(answered(outcome, name), program, source, loader)
    end
  end

  defp answered({:waiting, _request, run}, name), do: Ampule.resume(run, name)
  defp answered(outcome, _name), do: outcome

  defp in_module({kind, _what, run} = outcome, program, source, loader)
       when kind in [:waiting, :paused] do
    {:ok, snapshot} = Ampule.dump(run)
    {:ok, loaded} = Ampule.load(snapshot, program)
    report = Ampule.where(loaded)
    shown(outcome, source) <> Report.format(report, source: source, loader: loader)
  end

  defp in_module({:error, error, _run}, _program, source, loader),
    do: Report.format(error.report, source: source, loader: loader, host: true)

  defp in_module({:done, value, run}, _program, _source, _loader) do
    shared = Dialect.shared(Toolbox.__dialect__())
    Render.text(value, 200, shared) <> Report.format(Ampule.where(run))
  end

  # Whether there are as many atoms after a script as before it.
  defp counted(template, exercise \\ &exercise/2) do
    exercise.(template, fresh("warm"))
    before = :erlang.system_info(:atom_count)
    exercise.(template, fresh("fresh"))
    if :erlang.system_info(:atom_count) == before, do: :same, else: :more
  end

  defp fresh(tag), do: "#{tag}#{System.unique_integer([:positive])}x"

  # Everything that is done with a script of blocks and makes text out of it:
  # compiling it, storing and loading the program, asking for a block that it
  # has not, running each block that it has, sending events with the name in
  # their values, storing the run inside the handler, and the reports.
  defp blocks(template, name) do
    source = StructGenerators.named(template, name)
    dialect = Blocks.dialect()

    case Ampule.compile(source, dialect, file: "atoms.amp") do
      {:error, [diagnostic]} ->
        "refused: " <> Diagnostic.format(diagnostic)

      {:ok, program} ->
        stored = Program.dump(program)
        {:ok, program} = Program.load(stored, dialect)
        {:error, _refusal} = Program.load(renamed(stored, name), dialect)
        asked = [{:mode, %Symbol{name: name <> "?"}}, {:route, name <> "?"}, {:step, 5}, :main]

        "ran: " <>
          Enum.map_join(asked -- Program.entries(program), &not_there(program, &1)) <>
          Enum.map_join(Program.entries(program), &started(program, &1, source, name))
    end
  end

  defp not_there(program, entry) do
    Ampule.run(program, entry: entry, context: Toolbox.context())
    flunk("the program has no block #{inspect(entry)}, and a run started there")
  rescue
    error in ArgumentError -> error.message
  end

  defp started(program, entry, source, name) do
    symbol = %Symbol{name: name}
    events = [poke: symbol, poke: %{symbol => [name]}, tick: symbol, tick: 3, stop: nil]

    case Ampule.run(program, entry: entry, context: Toolbox.context(), steps: 5_000) do
      {:waiting, _request, run} = outcome ->
        shown(outcome, source) <>
          Enum.map_join(events, fn {event, value} ->
            run |> Ampule.signal(event, value) |> handled(program) |> shown(source)
          end)

      outcome ->
        shown(outcome, source)
    end
  end

  # A run that goes on inside a handler is stored and loaded there.
  defp handled({kind, what, run}, program) when kind in [:waiting, :paused] do
    {:ok, snapshot} = Ampule.dump(run)
    {:ok, loaded} = Ampule.load(snapshot, program)
    {kind, what, loaded}
  end

  defp handled(outcome, _program), do: outcome

  defp shown({:done, value, run}, _source) do
    shared = Dialect.shared(Blocks.dialect())
    Render.text(value, 200, shared) <> Report.format(Ampule.where(run))
  end

  defp shown({:error, error, _run}, source),
    do: Report.format(error.report, source: source, host: true)

  defp shown({_kind, _what, run}, source), do: Report.format(Ampule.where(run), source: source)

  # A stored program with the name for each of its blocks and for the event of
  # each of its handlers, and with the hash of that.
  defp renamed(<<"AMPP", 1, _hash::binary-size(32), body::binary>>, name) do
    {file, {nodes, functions, layout}, debug, modules} = :erlang.binary_to_term(body)
    blocks = for {_name, key, index} <- elem(layout, 3), do: {name, key, index}
    handlers = for {_event, index} <- elem(layout, 4), do: {name, index}
    layout = layout |> put_elem(3, blocks) |> put_elem(4, handlers)
    code = {nodes, functions, layout}
    hash = :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
    # A module that the program was built from gets the name as well.
    modules = for {_name, file, digest} <- modules, do: {name, file, digest}

    <<"AMPP", 1, hash::binary,
      :erlang.term_to_binary({file, code, debug, modules}, minor_version: 2)::binary>>
  end

  # Everything that is done with a script and makes text out of it: compiling
  # it, running it with a host that answers with the name, storing and loading
  # the run, and the report of however it ends.
  defp exercise(template, name) do
    source = StructGenerators.named(template, name)

    case Ampule.compile(source, Dialplan, file: "atoms.amp") do
      {:error, [diagnostic]} ->
        "refused: " <> Diagnostic.format(diagnostic)

      {:ok, program} ->
        outcome = Ampule.run(program, context: StructGenerators.context(), steps: 5_000)
        ended(outcome, {program, source, name}, answers(name))
    end
  end

  defp ended({:waiting, request, run}, {program, source, name} = script, answers) do
    report = Report.format(Ampule.where(run), source: source)
    run = stored(run, program, name)
    {answer, answers} = answer(request, answers)

    outcome =
      case Ampule.resume(run, answer) do
        {:error, %{reason: :bad_answer} = error, _run} ->
          _text = Report.format(error.report, source: source)
          Ampule.resume(run, nil)

        outcome ->
          outcome
      end

    ended(outcome, script, answers) <> report
  end

  defp ended({:done, value, run}, _script, _answers) do
    shared = Dialect.shared(Dialplan.__dialect__())
    "done: " <> Render.text(value, 200, shared) <> Report.format(Ampule.where(run))
  end

  defp ended({:paused, _why, run}, {_program, source, _name}, _answers),
    do: "paused: " <> Report.format(Ampule.where(run), source: source)

  defp ended({:error, error, _run}, {_program, source, _name}, _answers),
    do: "failed: " <> Report.format(error.report, source: source)

  # What a host hands over with a name in it: sound terms and broken ones.
  defp answers(name) do
    symbol = %Symbol{name: name}
    uri = %SIP.URI{host: "a.example"}

    [
      symbol,
      %{symbol => %{uri | user: name}},
      Map.put(uri, name, 1),
      %PBX.Note{text: name, tags: [symbol, %{symbol => symbol}]},
      %{uri | params: symbol},
      {symbol, %{uri | scheme: symbol}}
    ]
  end

  defp answer(%{effect: :ask}, [answer | answers]), do: {answer, answers}
  defp answer(%{effect: :ask}, []), do: {nil, []}
  defp answer(%{effect: :ring}, answers), do: {:busy, answers}
  defp answer(%{effect: :transfer}, answers), do: {:ok, answers}

  # The run as it is loaded from its snapshot. Before that, the snapshot is
  # loaded as somebody could have rewritten it: with the name for a struct, and
  # with the name for a field.
  defp stored(run, program, name) do
    {:ok, snapshot} = Ampule.dump(run)

    for change <- [
          fn _struct, fields -> {"M" <> name, fields} end,
          fn struct, [_first | fields] -> {struct, [{name, 1} | fields]} end,
          fn struct, fields -> {struct, [{name, 1} | fields]} end
        ] do
      {:error, _refusal} = Ampule.load(rewritten(snapshot, change), program)
    end

    {:ok, loaded} = Ampule.load(snapshot, program)
    loaded
  end

  # A snapshot with its structs changed. The function is given the name of a
  # struct and its fields by their names, as they are stored.
  defp rewritten(<<"AMPR", 1, 0, hash::binary-size(32), body::binary>>, change) do
    state = rewrite(:erlang.binary_to_term(body), change)
    <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>
  end

  defp rewrite({:s, name, fields}, change) do
    stored =
      fields
      |> Enum.map(&rewrite(&1, change))
      |> Enum.chunk_every(2)
      |> Enum.map(fn [field, value] -> {field, value} end)

    {name, stored} = change.(name, stored)
    {:s, name, Enum.flat_map(stored, fn {field, value} -> [field, value] end)}
  end

  defp rewrite(term, change) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&rewrite(&1, change)) |> List.to_tuple()

  defp rewrite([head | tail], change), do: [rewrite(head, change) | rewrite(tail, change)]
  defp rewrite(term, _change), do: term
end
