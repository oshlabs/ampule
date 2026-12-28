defmodule Ampule.Test.Generators do
  @moduledoc ~S"""
  Generators of scripts for property tests and fuzz tests.

  - `expression/0` gives a script without mistakes, in the part of the language that
    means the same in Elixir. A test can ask Elixir what such a script should give.
  - `script/0` gives a script as a careless or hostile author might write it: with
    functions that call themselves, with values that grow, and now and then with a
    value of the wrong kind. It has handlers for events as well.
  - `blocks/0` gives such a script for a dialect whose scripts are made of blocks.
  - `modular/1` gives a script of one of the two with its functions in script modules,
    `built/1` gives a script that is built from modules one time in two, and `hidden/1`
    one that calls a private function of a module.
  - `event/0` gives an event of the toolbox with a value, as a host might send it.
  - `noise/0` gives text made of pieces of Elixir in no order.
  - `damaged/1` gives a script of `script/0` with changes at a few random places, and
    `damaged_modules/0` a script with a module that has gone wrong.
  - `limits/0` and `slices/0` give limits for a run and the steps of its calls.
  - `host_term/0` gives a term as a host might hand it to a script.
  - `sample/3` gives the same values of a generator every time it is asked.

  Every operation of the language is in `expression/0` and in `script/0`. An operation
  that is added to the language is added here.

  The scripts of `expression/0` and `script/0` are written in the dialect
  `Ampule.Test.Toolbox`. Both call its commands, and those of `script/0` read its
  context as well, so a run of one needs the context of `Ampule.Test.Toolbox.context/0`.
  Both ask for its effects, which `Ampule.Test.Host` answers. The scripts of `blocks/0`
  are written in the dialect of `Ampule.Test.Blocks.dialect/0`, which is the toolbox
  with entries.

  ## Kinds

  An expression is made for a kind of value: a whole number, a float, a text, true or
  false, nil, a function of one whole number, an atom, a list of whole numbers, a
  tuple of a whole number and a text, or a map with a count and a name. That is what
  lets the generated
  scripts get somewhere: a script of random pieces fails at its first operation.
  `script/0` takes a value of another kind now and then, so that mistakes are found in
  the middle of a run and not only at its start.
  """

  import StreamData

  alias Ampule.Symbol

  defstruct vars: %{}, calls: [], call_weight: 0, sloppy: nil, more: 0

  @typep kind :: :int | :float | :text | :bool | :null | :fun | :atom | :list | :pair | :map
  @typep context :: %__MODULE__{
           vars: %{optional(kind) => [String.t()]},
           calls: [{String.t(), [kind], kind}],
           call_weight: non_neg_integer,
           sloppy: pos_integer | nil,
           more: non_neg_integer
         }

  @kinds [:int, :float, :text, :bool, :null, :fun, :atom, :list, :pair, :map]

  # The kinds that have a text form, for "#{value}".
  @kinds_with_text [:int, :float, :text, :bool, :null, :atom]

  # The kinds a variable of a block can have: every kind but a function.
  @kinds_of_data [:int, :float, :text, :bool, :atom, :list, :pair, :map]

  # The functions that every script of script/0 defines.
  @calls [
    {"loop", [:int, :int], :int},
    {"deep", [:int], :int},
    {"grow", [:text, :int], :text},
    {"tower", [:fun, :int], :fun},
    {"ping", [:int], :int},
    {"pong", [:int], :int},
    {"mix", [:int, :int], :int},
    {"total", [:list], :int},
    {"build", [:int, :list], :list},
    {"double", [:list, :int], :list},
    {"nest", [:pair, :int], :pair},
    {"swell", [:text, :int], :text},
    {"tell", [:int], :atom},
    {"sign", [:int], :atom},
    {"tally", [:list, :int], :int},
    {"back", [:list, :int], :list},
    {"square", [:int, :int], :int}
  ]

  # ------------------------------------------------------------ scripts

  @doc """
  A script that is one expression after a few variables, without mistakes of kind.

  It can still divide by zero.
  """
  @spec expression() :: StreamData.t(String.t())
  def expression do
    context = %__MODULE__{vars: variables_of_the_preamble()}

    sized(fn size ->
      map(fixed_list([preamble(), any_kind(depth(size), context)]), fn [preamble, expression] ->
        preamble <> expression <> "\n"
      end)
    end)
  end

  @doc """
  A script with functions, loops, values that grow, and sometimes a mistake. Beside
  its main flow it has handlers for some of the events of the toolbox, or for none.

  One of its functions, `square/2`, squares a whole number for 11 rounds at the most,
  and its bits double each time: after 8 to 10 rounds the number has more than 1,024
  bits, which is the default limit. With `more`, it squares for so many rounds more.
  That is for runs with a higher limit: with 8 more, a script that calls the function
  makes a number of more than 1,024 bits nearly every time.

      iex> [source] = Ampule.Test.Generators.sample(Ampule.Test.Generators.script(8), 1, 1)
      iex> source =~ "squared(i, rem(abs(n), 12) + 8)"
      true
  """
  @spec script(non_neg_integer) :: StreamData.t(String.t())
  def script(more \\ 0) when is_integer(more) and more >= 0 do
    bind(member_of([nil, 40, 12]), fn sloppy ->
      context = %__MODULE__{calls: @calls, sloppy: sloppy, more: more}
      sized(&script(depth(&1), context))
    end)
  end

  defp script(depth, context),
    do: map(script_parts(depth, context), fn {defs, rest} -> Enum.join(defs) <> rest end)

  # The parts of a script: its functions, a text for each, and the rest.
  defp script_parts(depth, context) do
    map(
      fixed_list([definitions(depth, context), main(depth, context), handlers(depth, context)]),
      fn [defs, main, handlers] -> {defs, main <> handlers} end
    )
  end

  @doc """
  A script that is made of blocks, for the dialect of `Ampule.Test.Blocks.dialect/0`:
  the functions of `script/0`, one to four blocks with keys of every kind, and
  handlers. Each block is a flow like the main flow of `script/0`.

      iex> [source] = Ampule.Test.Generators.sample(Ampule.Test.Generators.blocks(), 1, 1)
      iex> {:ok, program} = Ampule.compile(source, Ampule.Test.Blocks.dialect())
      iex> Ampule.Program.entries(program) != []
      true
  """
  @spec blocks() :: StreamData.t(String.t())
  def blocks do
    bind(member_of([nil, 40, 12]), fn sloppy ->
      context = %__MODULE__{calls: @calls, sloppy: sloppy}
      sized(&blocks(depth(&1), context))
    end)
  end

  defp blocks(depth, context),
    do: map(blocks_parts(depth, context), fn {defs, rest} -> Enum.join(defs) <> rest end)

  defp blocks_parts(depth, context) do
    # A block that came twice is written once. Asking for blocks that all
    # differ would fail now and then: there are few of them to choose from.
    bind(list_of(block_start(), min_length: 1, max_length: 4), fn starts ->
      [definitions(depth, context), handlers(depth, context)]
      |> Enum.concat(starts |> Enum.uniq() |> Enum.map(&block(&1, depth, context)))
      |> fixed_list()
      |> map(fn [defs, handlers | blocks] -> {defs, Enum.join(blocks) <> handlers} end)
    end)
  end

  # The script modules that the functions of a script are put in.
  @modules ["Alpha", "Beta.Gamma", "Tools_2"]

  @doc """
  A script of `script/0`, or one of `blocks/0` for `:blocks`, with its functions in
  script modules. It gives three things: the script as it is, with its functions; the
  same script without them, which imports the modules; and those modules by name, as
  a loader has them.

  The two scripts do the same, step for step. Each function is in one of three
  modules, and each module imports the other two. About half of the functions are
  called by the name of their module wherever they are called, as in
  `Alpha.loop(1, 2)`, and the others without it. A function that only its own
  module names is written with `defp` there.

      iex> [{script, split, modules}] = Ampule.Test.Generators.sample(Ampule.Test.Generators.modular(), 1, 1)
      iex> {:ok, _program} = Ampule.compile(script, Ampule.Test.Toolbox)
      iex> {:ok, program} = Ampule.compile(split, Ampule.Test.Toolbox, loader: &Map.fetch(modules, &1))
      iex> for module <- program.modules, do: module.name
      ["Alpha", "Beta.Gamma", "Tools_2"]
  """
  @spec modular(:script | :blocks) ::
          StreamData.t({String.t(), String.t(), %{String.t() => String.t()}})
  def modular(kind \\ :script) when kind in [:script, :blocks] do
    bind(member_of([nil, 40, 12]), fn sloppy ->
      context = %__MODULE__{calls: @calls, sloppy: sloppy}
      sized(&modular(kind, depth(&1), context))
    end)
  end

  defp modular(kind, depth, context) do
    parts =
      if kind == :script,
        do: script_parts(depth, context),
        else: blocks_parts(depth, context)

    # For every function the module that it is put in, and whether it is
    # called by the name of that module.
    place = fixed_list([member_of(@modules), boolean()])

    bind(parts, fn {defs, rest} ->
      map(list_of(place, length: length(defs)), &split(defs, rest, &1))
    end)
  end

  # The functions of a script, each in the module that is named for it.
  defp split(defs, rest, places) do
    functions =
      for {text, [module, by_name?]} <- Enum.zip(defs, places) do
        [_whole, name] = Regex.run(~r/\Adefp? (\w+)\(/, text)
        %{name: name, module: module, by_name?: by_name?, text: text}
      end

    # Every function of a script can call its private functions. In a module
    # they are for that module alone. So a function is written with defp in
    # its module when nothing outside of that module names it, whatever it is
    # in the script. One that is called by the name of its module is public,
    # as in Elixir, even where only its own module calls it.
    functions =
      for function <- functions do
        outside = for other <- functions, other.module != function.module, do: other.text
        private? = not function.by_name? and not named?(function.name, [rest | outside])
        Map.put(function, :private?, private?)
      end

    by_name = for %{by_name?: true} = function <- functions, do: {function.name, function.module}

    modules =
      Map.new(@modules, fn module ->
        imports = for other <- @modules, other != module, do: "  import #{other}\n"

        texts =
          for %{module: ^module} = function <- functions,
              do: function |> written() |> by_name(by_name)

        {module, "defmodule #{module} do\n#{imports}\n#{texts}end\n"}
      end)

    imports = Enum.map_join(@modules, &"import #{&1}\n")
    {Enum.join(defs) <> rest, imports <> "\n" <> by_name(rest, by_name), modules}
  end

  # The text of a function with def or with defp in front of each of its
  # clauses.
  defp written(%{name: name, text: text, private?: private?}) do
    word = if private?, do: "defp", else: "def"
    String.replace(text, ~r/^defp? #{name}\(/m, "#{word} #{name}(")
  end

  # Whether one of the texts calls the function of that name, or makes a
  # function value of it. The texts are those of a script that has all of its
  # functions in it, so no name of a module stands in front.
  defp named?(name, texts),
    do: Enum.any?(texts, &(&1 =~ ~r/(?<!\w)(?<!\w\.)#{name}\(|&#{name}\//))

  # A text with the calls of some functions, and the function values of them,
  # written with the name of the module. Where a function is defined its name
  # stays as it is.
  defp by_name(text, functions) do
    Enum.reduce(functions, text, fn {function, module}, text ->
      text
      |> String.replace(
        ~r/(?<![\w&:])(?<!\w\.)(?<!def )(?<!defp )#{function}\(/,
        "#{module}.#{function}("
      )
      |> String.replace("&#{function}/", "&#{module}.#{function}/")
    end)
  end

  @doc """
  A script of `modular/1` with one mistake in its modules: a function that is
  called from outside of its module is written with `defp` there.

  Gives the script that imports its functions, the modules, and the module and
  the name of that function. No such script compiles.

      iex> [{_script, modules, {module, name}}] =
      ...>   Ampule.Test.Generators.sample(Ampule.Test.Generators.hidden(), 1, 1)
      iex> modules[module] =~ "defp " <> name <> "("
      true
  """
  @spec hidden(:script | :blocks) ::
          StreamData.t({String.t(), %{String.t() => String.t()}, {String.t(), String.t()}})
  def hidden(kind \\ :script) do
    kind
    |> modular()
    |> bind(fn {_script, split, modules} -> hidden(split, modules) end)
    # A small script may call no function from outside of its module: about
    # one in three of the smallest do not.
    |> filter(&(&1 != nil), 100)
  end

  defp hidden(split, modules) do
    case called_from_outside(split, modules) do
      [] ->
        constant(nil)

      functions ->
        map(member_of(functions), fn {module, name} ->
          text = String.replace(modules[module], ~r/^def #{name}\(/m, "defp #{name}(")
          {split, %{modules | module => text}, {module, name}}
        end)
    end
  end

  # The public functions of the modules that the script or another module
  # names: with the name of the module or without it, in a call or as a
  # function value.
  defp called_from_outside(split, modules) do
    prefix = "(?:" <> Enum.map_join(@modules, "|", &Regex.escape/1) <> ")\\."

    for module <- @modules,
        [_whole, name] <- Enum.uniq(Regex.scan(~r/^def (\w+)\(/m, modules[module])),
        outside = [split | for(other <- @modules, other != module, do: modules[other])],
        mention = ~r/(?<![\w&])(?<!\w\.)#{name}\(|#{prefix}#{name}\(|&(?:#{prefix})?#{name}\//,
        Enum.any?(outside, &(&1 =~ mention)),
        do: {module, name}
  end

  @doc """
  A script with the modules that it is built from: one time in two a script of
  `script/0`, or of `blocks/0` for `:blocks`, with no modules, and otherwise the script
  of `modular/1` that imports its functions, with its modules.

      iex> scripts = Ampule.Test.Generators.sample(Ampule.Test.Generators.built(), 20, 1)
      iex> scripts |> Enum.map(fn {_script, modules} -> map_size(modules) end) |> Enum.uniq() |> Enum.sort()
      [0, 3]
  """
  @spec built(:script | :blocks) :: StreamData.t({String.t(), %{String.t() => String.t()}})
  def built(kind \\ :script) when kind in [:script, :blocks] do
    whole = if kind == :script, do: script(), else: blocks()

    one_of([
      map(whole, &{&1, %{}}),
      map(modular(kind), fn {_script, split, modules} -> {split, modules} end)
    ])
  end

  # The name of a block with its key, as a script writes them.
  defp block_start do
    one_of([
      constant("main"),
      map(member_of(["internal", "support", "", "é→", "two words"]), &"route #{inspect(&1)}"),
      map(integer(-5..5), &"step #{&1}"),
      map(member_of([:day, :night, :gold, :ok, :weekend, :"two words"]), &"mode #{inspect(&1)}")
    ])
  end

  defp block(start, depth, context),
    do: map(flow(depth, context, %{}, ""), &"#{start} do\n#{&1}end\n\n")

  @doc """
  An event of the toolbox with the value that comes with it, as `Ampule.signal/3`
  takes them. Most values are what the event declares, and some are not: a number
  out of its range, a value where there is none, or something that no script can
  hold.

      iex> events = Ampule.Test.Generators.sample(Ampule.Test.Generators.event(), 100, 1)
      iex> events |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()
      [:poke, :stop, :tick]
  """
  @spec event() :: StreamData.t({:poke | :tick | :stop, term})
  def event do
    frequency([
      {4, tuple({constant(:poke), poked()})},
      {3, tuple({constant(:tick), frequency([{6, integer(0..9)}, {1, integer(-3..14)}])})},
      {3, tuple({constant(:stop), constant(nil)})},
      {1, tuple({member_of([:tick, :stop]), host_term()})}
    ])
  end

  # What comes with a poke: mostly what a handler can do something with.
  defp poked do
    frequency([
      {3, integer(-50..50)},
      {2, string(:alphanumeric, max_length: 10)},
      {2, list_of(integer(-9..9), max_length: 6)},
      {3, host_term()}
    ])
  end

  @doc """
  Text made of pieces of Elixir, with a few bytes that are no text at all.
  """
  @spec noise() :: StreamData.t(binary)
  def noise do
    piece = frequency([{150, member_of(pieces())}, {1, binary(max_length: 6)}])
    between = member_of(["", " ", " ", "\n"])

    map(list_of(fixed_list([piece, between]), max_length: 40), &IO.iodata_to_binary/1)
  end

  @doc """
  A script of `script/0` after one to three changes: bytes taken out, put in, replaced
  or repeated at random places, or the end cut off. With a generator of texts, it is
  a text of that generator that is changed.
  """
  @spec damaged(StreamData.t(binary)) :: StreamData.t(binary)
  def damaged(texts \\ script()) do
    change =
      fixed_list([
        member_of([:delete, :insert, :replace, :repeat, :cut]),
        integer(0..1000),
        integer(1..12),
        one_of([member_of(pieces()), binary(max_length: 4)])
      ])

    map(fixed_list([texts, list_of(change, min_length: 1, max_length: 3)]), fn [text, changes] ->
      Enum.reduce(changes, text, &damage/2)
    end)
  end

  @doc """
  A script of `modular/1` with its modules, one of which has gone wrong: its text is
  changed at a few random places, or it holds pieces of Elixir in no order where its
  functions were, or it is such pieces and nothing else.
  """
  @spec damaged_modules() :: StreamData.t({String.t(), %{String.t() => binary}})
  def damaged_modules do
    bind(fixed_list([modular(), member_of(@modules)]), fn [{_script, split, modules}, name] ->
      wrong =
        one_of([
          damaged(constant(Map.fetch!(modules, name))),
          damaged(constant(Map.fetch!(modules, name))),
          map(noise(), &"defmodule #{name} do\n#{&1}\nend\n"),
          noise()
        ])

      map(wrong, &{split, Map.put(modules, name, &1)})
    end)
  end

  @doc """
  Limits for a run, small enough that a script reaches them soon.
  """
  @spec limits() :: StreamData.t(keyword)
  def limits do
    member_of([
      [run_steps: 20_000],
      [run_steps: 5_000, call_depth: 50],
      [run_steps: 30_000, call_depth: 300, value_bytes: 4_096, integer_bits: 128],
      [run_steps: 20_000, value_bytes: 2_000, compare_parts: 30, value_parts: 40],
      [
        run_steps: 500,
        call_depth: 10,
        value_bytes: 64,
        integer_bits: 16,
        compare_parts: 5,
        value_parts: 6
      ]
    ])
  end

  @doc """
  The steps of the calls of a run, to be used one after the other and again from the
  first.
  """
  @spec slices() :: StreamData.t([pos_integer, ...])
  def slices do
    list_of(frequency([{3, integer(1..50)}, {2, integer(50..2_000)}]),
      min_length: 1,
      max_length: 4
    )
  end

  @doc """
  A term as a host might hand it to a script.

  Most of it is data that can go in: numbers, text, atoms and script atoms, in lists,
  tuples and maps. Now and then there is something in it that cannot: a process
  identifier, a function, a struct, a list that does not end in a list, bits that are
  not whole bytes, a key of a map that is a list, a script atom with a name that is
  not text. The atoms and the script atoms have their names from one small set, so
  that a map often has one name in both forms.

      iex> terms = Ampule.Test.Generators.sample(Ampule.Test.Generators.host_term(), 200, 1)
      iex> Enum.any?(terms, &is_map/1) and Enum.any?(terms, &is_list/1)
      true
  """
  @spec host_term() :: StreamData.t(term)
  def host_term do
    # The size of a tree grows with the number of the run, and a fuzz run has
    # many. Past this size a term only gets larger, not different.
    scale(host_tree(), &min(&1, 60))
  end

  defp host_tree do
    tree(host_leaf(), fn inner ->
      frequency([
        {4, list_of(inner, max_length: 5)},
        {3, map(list_of(inner, max_length: 4), &List.to_tuple/1)},
        {4, map(list_of(tuple({host_key(), inner}), max_length: 4), &Map.new/1)},
        {1, map(tuple({list_of(inner, min_length: 1, max_length: 3), host_leaf()}), &improper/1)},
        {1, map(tuple({inner, inner}), fn {key, value} -> %{key => value} end)},
        {1, map(inner, &%{__struct__: &1})}
      ])
    end)
  end

  @host_atoms [
    nil,
    true,
    false,
    :ok,
    :error,
    :ringing,
    :busy,
    :"two words",
    :"a name of 20 bytes."
  ]
  @host_names ["ok", "error", "nil", "ringing", "busy", "two words", "other", "", "é→", "1234567"]

  defp host_leaf do
    frequency([
      {10, integer(-100..100)},
      {2,
       member_of([
         255,
         256,
         -256,
         65_535,
         65_536,
         -65_536,
         Integer.pow(2, 64),
         Integer.pow(2, 2000)
       ])},
      {4, float()},
      {8, string(:printable, max_length: 12)},
      {2, binary(max_length: 20)},
      {1, map(binary(min_length: 12, max_length: 40), &binary_part(&1, 2, byte_size(&1) - 4))},
      {10, member_of(@host_atoms)},
      {8, map(member_of(@host_names), &%Symbol{name: &1})},
      {2, constant([])},
      {1, not_data()}
    ])
  end

  defp host_key do
    frequency([
      {4, integer(-3..3)},
      {1, member_of([1.0, 2.5])},
      {4, member_of(["", "a", "key", "a key of 20 bytes..."])},
      {1, member_of([String.duplicate("k", 1_024), String.duplicate("k", 1_025)])},
      {6, member_of(@host_atoms)},
      {6, map(member_of(@host_names), &%Symbol{name: &1})}
    ])
  end

  # What a script may not hold.
  defp not_data do
    one_of([
      map(constant(nil), fn nil -> self() end),
      map(constant(nil), fn nil -> make_ref() end),
      constant(:erlang.list_to_port(~c"#Port<0.1>")),
      member_of([&is_atom/1, &Enum.map/2]),
      map(binary(max_length: 3), &<<&1::binary, 1::3>>),
      member_of([
        1..3,
        -5..5//2,
        9..0//-3,
        1..70_000,
        %Range{first: 1, last: 3, step: 0},
        %Range{first: 1.5, last: 3, step: 1},
        Map.put(1..3, :more, 1),
        %{__struct__: Range, first: 1},
        ~D[2026-12-26],
        MapSet.new([1]),
        %Ampule.Function{index: 0, arity: 0, env: %{}}
      ]),
      member_of([
        %Symbol{name: :ringing},
        %Symbol{name: nil},
        %Symbol{name: <<255>>},
        %Symbol{name: String.duplicate("a", 256)},
        %Symbol{name: String.duplicate("é", 255) <> "a"},
        Map.put(%Symbol{name: "ok"}, :more, 1),
        %{__struct__: Symbol}
      ])
    ])
  end

  defp improper({elements, tail}),
    do: elements |> Enum.reverse() |> Enum.reduce(tail, &[&1 | &2])

  @doc """
  The values that a generator gives for a seed: the same ones every time.

  A test that counts what the generators reach uses it, so that it finds the same
  on every run.

      iex> sample = Ampule.Test.Generators.sample(Ampule.Test.Generators.script(), 3, 1)
      iex> sample == Ampule.Test.Generators.sample(Ampule.Test.Generators.script(), 3, 1)
      true
      iex> Enum.all?(sample, &is_binary/1)
      true
  """
  @spec sample(StreamData.t(value), pos_integer, integer) :: [value] when value: term
  def sample(generator, count, seed) when is_integer(count) and count > 0 and is_integer(seed) do
    generator = resize(generator, 60)

    # One value at a time, each from a seed of its own. A generator keeps the
    # ways to shrink a value beside the value, which for one script is megabytes:
    # a list of 400 scripts made in one go took 3.5 GB.
    for index <- 1..count do
      generator
      |> seeded(seed * 1_000_003 + index)
      |> Enum.at(0)
    end
  end

  # ------------------------------------------------------------ the parts of a script

  defp depth(size), do: min(div(size, 15) + 1, 4)

  defp preamble do
    map(
      fixed_list([
        literal(:int),
        literal(:int),
        literal(:float),
        literal(:text),
        literal(:text),
        literal(:bool),
        literal(:atom),
        literal(:list),
        literal(:pair),
        literal(:map)
      ]),
      fn [i, j, x, s, t, p, k, l, d, m] ->
        "i = #{i}\nj = #{j}\nx = #{x}\ns = #{s}\nt = #{t}\np = #{p}\n" <>
          "k = #{k}\nl = #{l}\nd = #{d}\nm = #{m}\n"
      end
    )
  end

  defp variables_of_the_preamble do
    %{
      int: ["i", "j"],
      float: ["x"],
      text: ["s", "t"],
      bool: ["p"],
      atom: ["k"],
      list: ["l"],
      pair: ["d"],
      map: ["m"]
    }
  end

  # The functions that every script defines, a text for each.
  defp definitions(depth, context) do
    in_function = %{context | call_weight: 1}
    with_vars = fn vars -> %{in_function | vars: Map.new(vars)} end

    [
      # a loop of calls in tail position
      map(of_kind(:int, depth, with_vars.(int: ["n", "acc"])), fn step ->
        "def loop(n, acc) do\n  if n <= 0 do\n    acc\n  else\n    loop(n - 1, #{step})\n  end\nend\n\n"
      end),
      # calls that do not return until the last one has
      map(
        fixed_list([
          of_kind(:int, depth, with_vars.(int: ["n"])),
          of_kind(:int, depth, with_vars.(int: ["n"]))
        ]),
        fn [last, each] ->
          "def deep(n) do\n  if n <= 0 do\n    #{last}\n  else\n    #{each} + deep(n - 1)\n  end\nend\n\n"
        end
      ),
      # a text that grows
      map(of_kind(:text, depth, with_vars.(text: ["t"], int: ["n"])), fn next ->
        "def grow(t, n) do\n  if n <= 0, do: t, else: grow(#{next}, n - 1)\nend\n\n"
      end),
      # function values that keep function values: each keeps the one before it
      # twice, so a tower of n has 2 to the power of n parts and is small in memory
      map(of_kind(:int, depth, with_vars.(int: ["q"], fun: ["f", "g"])), fn body ->
        "def tower(f, n) do\n  if n <= 0 do\n    f\n  else\n    g = f\n" <>
          "    tower(fn q -> if q > #{body}, do: f.(q - 1), else: g.(q + 1) end, n - 1)\n" <>
          "  end\nend\n\n"
      end),
      # two functions that call each other
      map(of_kind(:int, depth, with_vars.(int: ["n"])), fn body ->
        "def ping(n) do\n  case n do\n    0 -> 0\n    _ -> pong(n - 1) + #{body}\n  end\nend\n\n"
      end),
      map(of_kind(:int, depth, with_vars.(int: ["n"])), fn body ->
        "defp pong(n), do: (n < 1 && #{body}) || ping(n - 1)\n\n"
      end),
      # a function for some arguments only
      map(of_kind(:int, depth, with_vars.(int: ["b"])), fn body ->
        "def only(true, b), do: #{body}\n\n"
      end),
      # anything at all
      map(any_kind(depth, with_vars.(int: ["a", "b"])), fn body ->
        "def mix(a, b) do\n  #{body}\nend\n\n"
      end),
      # a walk through a list, one call for every element
      map(of_kind(:int, depth, with_vars.(int: ["h"], list: ["rest"])), fn each ->
        "def total(l) do\n  case l do\n    [] -> 0\n    [h | rest] -> #{each} + total(rest)\n  end\nend\n\n"
      end),
      # a list that grows by an element with every round
      map(of_kind(:int, depth, with_vars.(int: ["n"], list: ["acc"])), fn element ->
        "def build(n, acc) do\n  if n <= 0, do: acc, else: build(n - 1, [#{element} | acc])\nend\n\n"
      end),
      # a list that doubles with every round
      constant("def double(l, n) do\n  if n <= 0, do: l, else: double(l ++ l, n - 1)\nend\n\n"),
      # a value that holds itself twice with every round: after n rounds it has 2
      # to the power of n parts, and is small in memory
      constant("def nest(d, n) do\n  if n <= 0, do: d, else: nest({d, d}, n - 1)\nend\n\n"),
      # a text that doubles with every round
      constant(
        "def swell(t, n) do\n  if n <= 0, do: t, else: swell(t <> \"-\" <> t, n - 1)\nend\n\n"
      ),
      # clauses with guards
      map(of_kind(:atom, depth, with_vars.(int: ["n"])), fn other ->
        "def sign(n) when n > 0 and rem(n, 2) == 0, do: :ok\n" <>
          "def sign(0), do: :busy\ndef sign(n) when is_integer(n), do: #{other}\n\n"
      end),
      # a walk through a list in tail position, with a clause for every case
      map(of_kind(:int, depth, with_vars.(int: ["h", "acc"], list: ["rest"])), fn step ->
        "def tally([], acc), do: acc\n" <>
          "def tally([h | rest], acc) when h > 0, do: tally(rest, #{step})\n" <>
          "def tally([_ | rest], acc), do: tally(rest, acc - 1)\n\n"
      end),
      # operations that follow each other, each with the value of the last: the
      # calls come back one after the other, and no piece of the script is
      # between one operation and the next
      map(
        member_of([
          "keep(back(l, n - 1))",
          "Enum.reverse(back(l, n - 1))",
          "l ++ back(l, n - 1)",
          "^l = back(l, n - 1)",
          "tl([0 | back(l, n - 1)])"
        ]),
        fn each -> "def back(l, n) do\n  if n <= 0, do: l, else: #{each}\nend\n\n" end
      ),
      # a whole number that is squared with every round, for 11 rounds at the
      # most and as many more as the scripts are asked for: its bits double
      # each time. After 8 to 10 rounds it is over the default limit for whole
      # numbers, and a run with a higher limit goes on with it
      constant(
        "def square(i, n), do: squared(i, rem(abs(n), 12) + #{context.more})\n\n" <>
          "defp squared(i, n) do\n  if n <= 0, do: i, else: squared(i * i + 1, n - 1)\nend\n\n"
      ),
      # a request to the host with every round, of an effect that has a quota
      map(of_kind(:text, depth, with_vars.(int: ["n"])), fn message ->
        "def tell(n) do\n  if n <= 0 do\n    :ok\n  else\n    notify(\"ada\", #{message})\n" <>
          "    tell(n - 1)\n  end\nend\n\n"
      end)
    ]
    |> fixed_list()
  end

  # The events of the toolbox that a script can have a handler for: how the
  # handler starts, the variables that it is given, by kind, and the lines that
  # take the value of the event into the variables of the flow.
  @handlers %{
    poke:
      {"on :poke, what do\n", %{},
       "i = if is_integer(what), do: what, else: i\n" <>
         "s = if is_binary(what), do: what, else: s\n" <>
         "l = if is_list(what), do: what, else: l\n"},
    tick: {"on :tick, seconds do\n", %{int: ["seconds"]}, ""},
    stop: {"on :stop do\n", %{}, ""}
  }

  @handled [
    [],
    [],
    [:poke],
    [:poke],
    [:tick],
    [:stop],
    [:poke, :tick],
    [:stop, :poke],
    [:tick, :stop],
    [:poke, :tick, :stop],
    [:stop, :tick, :poke]
  ]

  # Handlers for some of the events of the toolbox, or for none. Each is a flow
  # of its own, like the main flow, with the value of its event.
  defp handlers(depth, context) do
    bind(member_of(@handled), fn events ->
      events
      |> Enum.map(fn event ->
        {start, given, lines} = Map.fetch!(@handlers, event)
        map(flow(depth, context, given, lines), &"\n#{start}#{&1}end\n")
      end)
      |> fixed_list()
      |> map(&Enum.join/1)
    end)
  end

  defp main(depth, context), do: flow(depth, context, %{}, "")

  # What a script does from a start to an end: the main flow, a block, or a
  # handler. It can be given variables, by kind, and lines that stand after
  # those of the preamble.
  defp flow(depth, context, given, lines) do
    vars =
      variables_of_the_preamble()
      |> Map.put(:fun, ["f"])
      |> Map.merge(given, fn _kind, own, more -> own ++ more end)

    context = %{context | call_weight: 6, vars: vars}

    statement =
      one_of([
        map(of_kind(:int, depth, context), &"i = #{&1}\n"),
        map(of_kind(:text, depth, context), &"s = #{&1}\n"),
        map(of_kind(:fun, depth, context), &"f = #{&1}\n"),
        map(of_kind(:bool, depth, context), &"p = #{&1}\n"),
        map(of_kind(:atom, depth, context), &"k = #{&1}\n"),
        map(of_kind(:list, depth, context), &"l = #{&1}\n"),
        map(of_kind(:pair, depth, context), &"d = #{&1}\n"),
        map(of_kind(:map, depth, context), &"m = #{&1}\n"),
        map(any_kind(depth, context), &"#{&1}\n")
      ])

    # One flow in four asks the host before it does anything else: a run then
    # waits while it has all of its steps left, with the variables of the
    # preamble. That is where an event reaches most runs.
    first = frequency([{3, constant("")}, {1, constant("s = ask(t)\n")}])

    map(
      fixed_list([
        preamble(),
        first,
        literal(:fun),
        list_of(statement, max_length: 3),
        any_kind(depth, context)
      ]),
      fn [preamble, first, function, statements, last] ->
        preamble <>
          lines <> first <> "f = #{function}\n" <> Enum.join(statements) <> last <> "\n"
      end
    )
  end

  # ------------------------------------------------------------ expressions

  defp any_kind(depth, %{sloppy: nil} = context),
    do: bind(member_of(@kinds -- [:fun]), &exactly(&1, depth, context))

  defp any_kind(depth, context), do: bind(member_of(@kinds), &exactly(&1, depth, context))

  # An expression of a kind that is data: of any kind but a function.
  defp any_data(depth, context),
    do: bind(member_of(@kinds_of_data), &of_kind(&1, depth, context))

  # An expression of the kind, or with a mistake in it: of any kind.
  @spec of_kind(kind, non_neg_integer, context) :: StreamData.t(String.t())
  defp of_kind(kind, depth, %{sloppy: nil} = context), do: exactly(kind, depth, context)

  defp of_kind(kind, depth, %{sloppy: sloppy} = context) do
    bind(
      frequency([{sloppy, constant(kind)}, {1, member_of(@kinds)}]),
      &exactly(&1, depth, context)
    )
  end

  defp exactly(kind, depth, context) when depth <= 0, do: leaf(kind, context)

  defp exactly(kind, depth, context) do
    calls = for {name, arguments, ^kind} <- context.calls, do: {:call, name, arguments}
    failing = shapes_that_can_fail(kind, context)
    refusing = commands_that_can_refuse(kind, context) ++ effects_that_can_refuse(kind, context)

    # A shape that can fail is rare: a script has many expressions, and it gets
    # nowhere when one in ten of them ends it.
    shape =
      frequency(
        [{300, member_of(shapes(kind, context))}] ++
          if(calls == [] or context.call_weight == 0,
            do: [],
            else: [{40 * context.call_weight, member_of(calls)}]
          ) ++
          if(failing == [], do: [], else: [{8, member_of(failing)}]) ++
          if(refusing == [], do: [], else: [{6, member_of(refusing)}])
      )

    frequency([{1, leaf(kind, context)}, {5, bind(shape, &shape(&1, kind, depth - 1, context))}])
  end

  defp leaf(kind, context) do
    case Map.get(context.vars, kind, []) do
      [] -> literal(kind)
      names -> one_of([literal(kind), member_of(names)])
    end
  end

  defp literal(:int) do
    one_of([
      integer(-20..20),
      integer(-1_000..1_000),
      member_of([0, 1, 2, 255, 65_536, 1_000_000])
    ])
    |> map(&number/1)
  end

  defp literal(:float),
    do: map(member_of([0.0, 0.5, 1.5, 2.0, -3.25, 100.0, 0.1, 1.0e10, -0.75, 1.0e308]), &number/1)

  defp literal(:text) do
    [?a..?z, ?A..?Z, ?0..?9, ?\s, ?_, ?é, ?→]
    |> string(max_length: 10)
    |> map(&("\"" <> &1 <> "\""))
  end

  defp literal(:bool), do: member_of(["true", "false"])
  defp literal(:null), do: constant("nil")
  defp literal(:fun), do: member_of(["(fn q0 -> q0 end)", "(fn q0 -> q0 + 1 end)"])

  # :ok and :error are in the vocabulary of every dialect, and the others are not.
  defp literal(:atom), do: member_of([":ok", ":error", ":busy", ":ringing", ":\"two words\""])

  defp literal(:list) do
    map(list_of(integer(-9..9), max_length: 4), fn numbers ->
      "[" <> Enum.map_join(numbers, ", ", &number/1) <> "]"
    end)
  end

  defp literal(:pair),
    do:
      map(fixed_list([literal(:int), literal(:text)]), fn [count, name] ->
        "{#{count}, #{name}}"
      end)

  defp literal(:map) do
    map(fixed_list([literal(:int), literal(:text)]), fn [count, name] ->
      "%{count: #{count}, name: #{name}}"
    end)
  end

  defp number(number) when number < 0, do: "(#{number})"
  defp number(number), do: "#{number}"

  # The shapes an expression of a kind can have. Those of every kind first.
  defp shapes(kind, context) do
    [:if, :if_on_one_line, :block, :bound_twice, :or_else, :and_also, :case_of_atom] ++
      [:same_twice] ++
      [:unless, :cond, :with_pair, :with_guard, :with_plain, :case_guard, :guard_in] ++
      [:guard_alternatives, :guard_field, :fn_clauses] ++
      shapes_of(kind, context) ++
      structs_of(kind) ++
      library_of(kind) ++
      commands_of(kind) ++ effects_of(kind, context) ++ context_of(kind, context)
  end

  # What a script does with the structs of the dialect. Elixir has the same
  # structs, and the check of a parcel is about kinds alone, so Elixir can run
  # these as well.
  defp structs_of(:fun), do: []

  defp structs_of(:int) do
    [:parcel_count, :parcel_changed, :parcel_matched, :parcel_guarded, :parcel_weighed] ++
      [:parcel_of_host, :ticket_number, :parcel_inside, :parcel_handed]
  end

  defp structs_of(:text), do: [:parcel_name, :parcel_text, :parcel_inside, :parcel_handed]
  defp structs_of(:bool), do: [:parcel_is, :parcel_same, :parcel_inside, :parcel_handed]
  defp structs_of(_kind), do: [:parcel_inside, :parcel_handed]

  # Calls into the library.
  defp library_of(:int), do: [:lib_count, :lib_fold, :lib_number, :lib_regex_count]
  defp library_of(:float), do: [:lib_float]
  defp library_of(:text), do: [:lib_text, :lib_text_of, :lib_joined, :lib_regex_text]
  defp library_of(:bool), do: [:lib_test, :lib_regex_test]
  defp library_of(:null), do: [:lib_nothing]
  defp library_of(:atom), do: [:lib_atom]
  defp library_of(:list), do: [:lib_list, :lib_list_each, :lib_sorted, :lib_regex_list]
  defp library_of(:pair), do: [:lib_pair]
  defp library_of(:map), do: [:lib_map]
  defp library_of(:fun), do: [:lib_fun]

  # Calls of effects with arguments that are never refused. The host of the
  # tests answers each the same way every time, and has each as a function, so
  # Elixir can run these as well.
  defp effects_of(:fun, _context), do: []
  defp effects_of(:int, _context), do: [:fetched, :picked]
  defp effects_of(:text, _context), do: [:fetched, :asked]
  defp effects_of(:null, _context), do: [:fetched, :checkpoint]
  # A run can notify three times. In a script with loops that would end most runs.
  defp effects_of(:atom, %{calls: []}), do: [:fetched, :notified]
  defp effects_of(_kind, _context), do: [:fetched]

  # Calls of effects that refuse some values of the right kind, that a run can
  # only make so often, or that hand the host what cannot be handed over. They
  # are for script/0 alone.
  defp effects_that_can_refuse(_kind, %{calls: []}), do: []
  defp effects_that_can_refuse(:int, _context), do: [:effect_pick]
  defp effects_that_can_refuse(:text, _context), do: [:effect_ask]
  defp effects_that_can_refuse(:atom, _context), do: [:effect_notify]
  defp effects_that_can_refuse(:bool, _context), do: [:effect_review]
  defp effects_that_can_refuse(:fun, _context), do: [:effect_fetch_function]
  defp effects_that_can_refuse(:pair, _context), do: [:effect_fetch_nest]
  defp effects_that_can_refuse(_kind, _context), do: []

  # Calls of commands that take every value of a kind. The commands are functions
  # of a module, so Elixir can run these as well.
  defp commands_of(:fun), do: []
  defp commands_of(:int), do: [:kept, :count_keys]
  defp commands_of(:float), do: [:kept, :half]
  defp commands_of(:text), do: [:kept, :shout, :now]
  defp commands_of(:atom), do: [:kept, :flag]
  defp commands_of(:pair), do: [:kept, :swap_twice]
  defp commands_of(_kind), do: [:kept]

  # The values of the context, which only a script can read.
  defp context_of(_kind, %{calls: []}), do: []
  defp context_of(:int, _context), do: [:level, :retries, :guard_context]
  defp context_of(:text, _context), do: [:user, :guard_context]
  defp context_of(:bool, _context), do: [:tags, :guard_context]
  defp context_of(_kind, _context), do: [:guard_context]

  # Calls of commands that refuse some values of the right kind, that fail in the
  # code of the host, or that give back what a script cannot hold. They are for
  # script/0 alone.
  defp commands_that_can_refuse(_kind, %{calls: []}), do: []

  defp commands_that_can_refuse(:int, _context),
    do: [
      :command_add,
      :command_same,
      :command_sum,
      :command_heavy,
      :command_rank,
      :command_number
    ]

  defp commands_that_can_refuse(:null, _context),
    do: [:command_raises, :command_throws, :command_exits, :command_no_clause]

  defp commands_that_can_refuse(:atom, _context), do: [:command_gives]
  defp commands_that_can_refuse(:fun, _context), do: [:command_keep_function]
  defp commands_that_can_refuse(:pair, _context), do: [:command_keep_nest]
  defp commands_that_can_refuse(_kind, _context), do: []

  defp shapes_of(:int, context) do
    [
      :add,
      :subtract,
      :multiply,
      :div,
      :rem,
      :minus,
      :plus,
      :case,
      :apply,
      :pipe,
      :pipe_div,
      :head,
      :second,
      :first_of_pair,
      :count_of_map,
      :count_by_case,
      :count_by_pin,
      :pin,
      :length,
      :abs,
      :tuple_size,
      :map_size,
      :byte_size,
      :elem_first,
      :head_by_hd,
      :access_count,
      :access_options,
      :range_parts,
      :capture_add,
      :capture_two,
      :capture_named,
      :bits_first_byte,
      :bits_number,
      :bits_signed,
      :bits_little,
      :bits_point,
      :bits_sized,
      :bits_made_little,
      :bits_made_point,
      :access_missing,
      :long_keys
    ] ++ call_value(context)
  end

  defp shapes_of(:float, _context), do: [:divide, :float_add, :float_multiply, :minus, :abs]

  defp shapes_of(:text, _context) do
    [
      :join,
      :twice,
      :interpolate,
      :case_of_text,
      :rest_of_text,
      :second_of_pair,
      :name_of_map,
      :elem_second,
      :access_name,
      :bits_letter,
      :bits_join,
      :bits_start
    ]
  end

  defp shapes_of(:bool, _context) do
    [
      :less,
      :less_or_equal,
      :greater,
      :greater_or_equal,
      :equal,
      :not_equal,
      :same_text,
      :text_before,
      :same_bool,
      :same_atom,
      :same_list,
      :same_pair,
      :same_map,
      :and,
      :or,
      :not,
      :bang,
      :exactly_equal,
      :not_exactly_equal,
      :member,
      :not_member,
      :in_range,
      :in_stepped_range,
      :is_a,
      :has_key,
      :is_function_of,
      :same_range
    ]
  end

  defp shapes_of(:null, _context), do: [:if_without_else]
  defp shapes_of(:fun, %{calls: []}), do: [:fn, :capture_fun]
  defp shapes_of(:fun, _context), do: [:fn, :capture_fun, :capture_def]
  defp shapes_of(:atom, _context), do: [:other_atom]

  defp shapes_of(:list, _context),
    do: [:list_of, :cons, :concat, :tail, :without, :tail_by_tl, :capture_cons]

  defp shapes_of(:pair, _context), do: [:pair_of, :whole_pair, :capture_pair]
  defp shapes_of(:map, _context), do: [:map_of, :map_with_more, :change_count, :change_name]

  # Shapes that are right in their kinds and still fail for some values: a pattern
  # that does not match, a function called with an argument too many, a comparison
  # of two large values. They are for script/0 alone, because expression/0 gives
  # scripts that Elixir can run as well.
  defp shapes_that_can_fail(_kind, %{calls: []}), do: []

  defp shapes_that_can_fail(:int, _context) do
    failing_anywhere() ++
      [:match_literal, :one_too_many, :only_for_true, :missing_key, :range_down] ++
      [:head_of_any, :elem_outside, :length_of_number, :access_of_number, :bits_of_text] ++
      [:bits_odd_size, :lib_failing_int] ++
      [:parcel_of_wrong_kind, :parcel_from_pair, :parcel_without_field, :ticket_changed]
  end

  defp shapes_that_can_fail(:bool, _context) do
    failing_anywhere() ++
      [:same_function, :same_nest, :pinned_nest, :and_with_number, :member_of_number] ++
      [:member_of_nest, :guard_on_nest, :lib_failing_bool, :lib_regex_failing]
  end

  defp shapes_that_can_fail(:text, _context) do
    failing_anywhere() ++
      [:join_with_atom, :text_of_list, :bits_odd, :bits_huge, :lib_failing_text] ++
      [:ticket_owner, :parcel_of_wrong_kind]
  end

  defp shapes_that_can_fail(:fun, _context), do: [:parcel_with_function | failing_anywhere()]
  defp shapes_that_can_fail(:pair, _context), do: [:parcel_with_nest | failing_anywhere()]

  defp shapes_that_can_fail(:list, _context) do
    failing_anywhere() ++
      [:tail_that_is_no_list, :concat_with_number, :without_number, :tail_of_any] ++
      [:lib_failing_list]
  end

  defp shapes_that_can_fail(:map, _context) do
    failing_anywhere() ++
      [:change_missing_key, :change_what_is_no_map, :key_that_is_a_list, :lib_failing_map]
  end

  defp shapes_that_can_fail(_kind, _context), do: failing_anywhere()

  # What can fail whatever the kind of its value is.
  defp failing_anywhere do
    [:case_without_rest, :raise, :cond_without_true, :with_without_clause, :fn_without_clause] ++
      [:lib_too_much]
  end

  # f.(x) needs a function value, which expression/0 has none of.
  defp call_value(%{sloppy: nil, vars: vars}) when not is_map_key(vars, :fun), do: []
  defp call_value(_context), do: [:call_value]

  defp shape(:if, kind, depth, context) do
    three(:bool, kind, kind, depth, context, fn condition, first, second ->
      "(if #{condition} do\n  #{first}\nelse\n  #{second}\nend)"
    end)
  end

  defp shape(:if_on_one_line, kind, depth, context) do
    three(:bool, kind, kind, depth, context, fn condition, first, second ->
      "(if #{condition}, do: #{first}, else: #{second})"
    end)
  end

  defp shape(:if_without_else, _kind, depth, context) do
    two(:bool, :null, depth, context, fn condition, first ->
      "(if #{condition} do\n  #{first}\nend)"
    end)
  end

  defp shape(:block, kind, depth, context) do
    bind(member_of(@kinds_of_data), fn kind_of_variable ->
      name = "v#{depth}"
      inner = with_variable(context, kind_of_variable, name)

      map(
        fixed_list([of_kind(kind_of_variable, depth, context), of_kind(kind, depth, inner)]),
        fn [value, body] -> "(#{name} = #{value}\n#{body})" end
      )
    end)
  end

  # A statement that binds its name twice. The compiler binds the variable
  # that the name had again, after a new one for the match on the right, so
  # what error reports need names one variable twice. The name is bound once
  # more after that, and then stands for a value that the new variable does
  # not have.
  defp shape(:bound_twice, kind, depth, context) do
    bind(member_of(@kinds_of_data), fn kind_of_variable ->
      name = "v#{depth}"
      inner = with_variable(context, kind_of_variable, name)

      map(
        fixed_list([
          of_kind(kind_of_variable, depth, context),
          of_kind(kind_of_variable, depth, inner),
          of_kind(kind_of_variable, depth, inner),
          of_kind(kind, depth, inner)
        ]),
        fn [first, second, third, body] ->
          "(#{name} = #{first}\n#{name} = #{name} = #{second}\n#{name} = #{third}\n#{body})"
        end
      )
    end)
  end

  defp shape(:or_else, kind, depth, context) do
    map(fixed_list([member_of(["nil", "false"]), of_kind(kind, depth, context)]), fn [left, right] ->
      "(#{left} || #{right})"
    end)
  end

  defp shape(:and_also, kind, depth, context) do
    bind(
      member_of([:int, :float, :text, :atom, :list, :pair, :map]),
      fn kind_that_counts_as_true ->
        two(kind_that_counts_as_true, kind, depth, context, &"(#{&1} && #{&2})")
      end
    )
  end

  # ---- the other branches

  defp shape(:unless, kind, depth, context) do
    bind(boolean(), fn one_line? ->
      three(:bool, kind, kind, depth, context, &unless_text(one_line?, &1, &2, &3))
    end)
  end

  defp shape(:cond, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:bool, depth, context),
        of_kind(kind, depth, context),
        of_kind(:bool, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [one, first, other, second, third] ->
        "(cond do\n  #{one} -> #{first}\n  #{other} -> #{second}\n  true -> #{third}\nend)"
      end
    )
  end

  # A cond of which no condition may hold.
  defp shape(:cond_without_true, kind, depth, context) do
    three(:bool, kind, kind, depth, context, fn condition, first, second ->
      "(cond do\n  #{condition} -> #{first}\n  not #{condition} and #{condition} -> #{second}\nend)"
    end)
  end

  defp shape(:with_pair, kind, depth, context) do
    name = "v#{depth}"
    inner = with_variable(context, :int, name)

    map(
      fixed_list([
        of_kind(:pair, depth, context),
        of_kind(:bool, depth, context),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, context)
      ]),
      fn [pair, condition, body, otherwise] ->
        "(with {#{name}, _} <- #{pair},\n     true <- #{condition} do\n  #{body}\n" <>
          "else\n  _ -> #{otherwise}\nend)"
      end
    )
  end

  defp shape(:with_guard, kind, depth, context) do
    name = "v#{depth}"
    other = "w#{depth}"

    map(
      fixed_list([
        of_kind(:int, depth, context),
        literal(:int),
        of_kind(kind, depth, with_variable(context, :int, name)),
        of_kind(kind, depth, with_variable(context, :int, other))
      ]),
      fn [number, limit, body, otherwise] ->
        "(with #{name} when #{name} > #{limit} <- #{number} do\n  #{body}\n" <>
          "else\n  #{other} -> #{otherwise}\nend)"
      end
    )
  end

  # Steps that always match, and one that is no step but an expression.
  defp shape(:with_plain, kind, depth, context) do
    name = "v#{depth}"
    other = "w#{depth}"
    inner = context |> with_variable(:int, name) |> with_variable(:int, other)

    two_of(of_kind(:int, depth, context), of_kind(kind, depth, inner), fn number, body ->
      "(with #{name} <- #{number},\n     #{other} = #{name} + 1 do\n  #{body}\nend)"
    end)
  end

  # A with whose else has no clause for what does not match.
  defp shape(:with_without_clause, kind, depth, context) do
    three(:int, kind, kind, depth, context, fn number, body, otherwise ->
      "(with 0 <- #{number} do\n  #{body}\nelse\n  1 -> #{otherwise}\nend)"
    end)
  end

  # A guard that reads the context, and one that builds a tuple and a list.
  defp shape(:guard_context, kind, depth, context) do
    name = "v#{depth}"
    inner = with_variable(context, :int, name)

    map(
      fixed_list([
        of_kind(:int, depth, context),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, context)
      ]),
      fn [subject, first, second, third] ->
        "(case #{subject} do\n  #{name} when #{name} > @level or @user == \"\" -> #{first}\n" <>
          "  #{name} when {#{name}, 0} != {0, #{name}} and [#{name}] != [1] -> #{second}\n" <>
          "  _ -> #{third}\nend)"
      end
    )
  end

  defp shape(:case_guard, kind, depth, context) do
    name = "v#{depth}"
    inner = with_variable(context, :int, name)

    map(
      fixed_list([
        of_kind(:int, depth, context),
        literal(:int),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, context)
      ]),
      fn [subject, limit, first, second, third] ->
        "(case #{subject} do\n  #{name} when #{name} > #{limit} -> #{first}\n" <>
          "  #{name} when is_integer(#{name}) and rem(#{name}, 2) == 0 and " <>
          "{#{name}, 1} != {1, #{name}} -> #{second}\n" <>
          "  _ -> #{third}\nend)"
      end
    )
  end

  defp shape(:guard_in, kind, depth, context) do
    name = "v#{depth}"
    small = integer(-9..9)

    map(
      fixed_list([
        of_kind(:int, depth, context),
        ordered(small),
        ordered(small),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, {one, other}, {low, high}, first, second, third] ->
        "(case #{subject} do\n  #{name} when #{name} in [#{one}, #{other}, 100] -> #{first}\n" <>
          "  #{name} when #{name} not in #{low}..#{high} -> #{second}\n" <>
          "  _ -> #{third}\nend)"
      end
    )
  end

  defp shape(:guard_field, kind, depth, context) do
    name = "v#{depth}"
    inner = with_variable(context, :map, name)

    map(
      fixed_list([
        of_kind(:map, depth, context),
        literal(:int),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, context)
      ]),
      fn [subject, limit, first, second, third] ->
        "(case #{subject} do\n  #{name} when #{name}.count > #{limit} -> #{first}\n" <>
          "  #{name} when #{name}.name == \"\" or #{name}.missing -> #{second}\n" <>
          "  _ -> #{third}\nend)"
      end
    )
  end

  # A guard that cannot be worked out for most values, which counts as one
  # that does not hold, beside one that can.
  defp shape(:guard_alternatives, kind, depth, context) do
    name = "v#{depth}"

    map(
      fixed_list([
        any_kind(depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, first, second, third] ->
        "(case #{subject} do\n" <>
          "  #{name} when length(#{name}) > 1 when is_binary(#{name}) -> #{first}\n" <>
          "  #{name} when hd(#{name}) > 0 or map_size(#{name}) == 2 -> #{second}\n" <>
          "  _ -> #{third}\nend)"
      end
    )
  end

  defp shape(:fn_clauses, kind, depth, context) do
    name = "q#{depth}"
    inner = with_variable(context, :int, name)

    map(
      fixed_list([
        of_kind(kind, depth, context),
        of_kind(kind, depth, inner),
        of_kind(kind, depth, context),
        of_kind(:int, depth, context)
      ]),
      fn [first, second, third, argument] ->
        "(fn\n  0 -> #{first}\n  #{name} when #{name} > 0 -> #{second}\n  _ -> #{third}\nend)" <>
          ".(#{argument})"
      end
    )
  end

  defp shape(:fn_without_clause, kind, depth, context) do
    two(kind, :int, depth, context, fn body, argument ->
      "(fn\n  0 -> #{body}\n  1 -> #{body}\nend).(#{argument})"
    end)
  end

  defp shape(:raise, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"raise(#{&1})")

  # ---- commands and the context

  defp shape(:kept, kind, depth, context), do: map(of_kind(kind, depth, context), &"keep(#{&1})")

  defp shape(:count_keys, _kind, depth, context),
    do: map(of_kind(:map, depth, context), &"count_keys(#{&1})")

  defp shape(:half, _kind, depth, context),
    do: map(of_kind(:float, depth, context), &"half(#{&1})")

  defp shape(:shout, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"shout(#{&1})")

  defp shape(:now, _kind, _depth, _context), do: constant("now()")

  defp shape(:flag, _kind, depth, context),
    do: map(of_kind(:bool, depth, context), &"flag(#{&1})")

  defp shape(:swap_twice, _kind, depth, context),
    do: map(of_kind(:pair, depth, context), &"swap(swap(#{&1}))")

  defp shape(:level, _kind, _depth, _context), do: constant("@level")
  defp shape(:retries, _kind, _depth, _context), do: constant("@settings.retries")
  defp shape(:user, _kind, _depth, _context), do: constant("@user")

  defp shape(:tags, _kind, depth, context),
    do: map(of_kind(:atom, depth, context), &"(@tags == [#{&1}])")

  defp shape(:command_add, _kind, depth, context),
    do: two(:int, :int, depth, context, &"add(#{&1}, #{&2})")

  defp shape(:command_same, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"same(#{&1})")

  defp shape(:command_sum, _kind, depth, context),
    do: map(of_kind(:list, depth, context), &"sum(#{&1})")

  defp shape(:command_heavy, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"heavy(#{&1})")

  defp shape(:command_rank, _kind, _depth, _context),
    do: map(member_of([":gold", ":silver", "nil", ":bronze"]), &"rank(#{&1})")

  defp shape(:command_number, _kind, depth, context) do
    one_of([
      map(integer(0..99), &~s|next_number("#{&1}")|),
      map(of_kind(:text, depth, context), &"next_number(#{&1})")
    ])
  end

  defp shape(:command_raises, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"raises(#{&1})")

  defp shape(:command_throws, _kind, depth, context),
    do: map(any_kind(depth, context), &"throws(#{&1})")

  defp shape(:command_exits, _kind, depth, context),
    do: map(any_kind(depth, context), &"exits(#{&1})")

  defp shape(:command_no_clause, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"no_clause(#{&1})")

  defp shape(:command_gives, _kind, _depth, _context) do
    ~w(:other :atom :slice :pid :reference :function :struct :improper :bits :large :number :float)
    |> member_of()
    |> map(&"gives(#{&1})")
  end

  defp shape(:command_keep_function, _kind, depth, context),
    do: map(of_kind(:fun, depth, context), &"keep(#{&1})")

  # A value that holds itself twice with every round: far too large to hand
  # over after a few rounds.
  defp shape(:command_keep_nest, _kind, depth, context) do
    map(fixed_list([of_kind(:pair, depth, context), integer(1..40)]), fn [pair, rounds] ->
      "keep(nest(#{pair}, #{rounds}))"
    end)
  end

  # ---- structs

  defp shape(:parcel_count, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"%Parcel{count: #{&1}}.count")

  defp shape(:parcel_name, _kind, depth, context) do
    one_of([
      map(of_kind(:text, depth, context), &"%Parcel{name: #{&1}}.name"),
      map(of_kind(:text, depth, context), &"parcel(#{&1}).name")
    ])
  end

  # Both ways to change a struct: as a map is changed, and with its name.
  defp shape(:parcel_changed, _kind, depth, context) do
    two(:text, :int, depth, context, fn name, count ->
      "%Parcel{%{%Parcel{name: #{name}} | count: #{count}} | name: \"changed\"}.count"
    end)
  end

  defp shape(:parcel_matched, _kind, depth, context) do
    two(:int, :text, depth, context, fn count, name ->
      "(fn %Parcel{count: c#{depth}, name: _} -> c#{depth} end)" <>
        ".(%Parcel{count: #{count}, name: #{name}})"
    end)
  end

  defp shape(:parcel_guarded, _kind, depth, context) do
    parcel = map(of_kind(:int, depth, context), &"%Parcel{count: #{&1}}")
    name = "p#{depth}"

    map(
      fixed_list([one_of([parcel, any_kind(depth, context)]), of_kind(:int, depth, context)]),
      fn [value, otherwise] ->
        "(case #{value} do\n" <>
          "%Parcel{} = #{name} when is_struct(#{name}, Parcel) and #{name}.count > 0 -> " <>
          "#{name}.count\n" <>
          "#{name} when is_struct(#{name}) -> 0\n" <>
          "_ -> #{otherwise}\nend)"
      end
    )
  end

  defp shape(:parcel_weighed, _kind, depth, context) do
    map(
      fixed_list([of_kind(:int, depth, context), any_data(depth, context)]),
      fn [count, inside] -> "weigh(%Parcel{count: #{count}, inside: #{inside}})" end
    )
  end

  defp shape(:parcel_of_host, _kind, depth, context) do
    two(:text, :text, depth, context, fn first, name ->
      "%{parcel(#{first}) | name: #{name}}.count"
    end)
  end

  defp shape(:ticket_number, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"ticket(#{&1}).serial")

  defp shape(:parcel_text, _kind, depth, context) do
    two(:int, :text, depth, context, fn count, name ->
      "(\"\#{%Parcel{count: #{count}, name: #{name}}}\" <> to_string(parcel(#{name})))"
    end)
  end

  defp shape(:parcel_is, _kind, depth, context) do
    map(
      fixed_list([
        member_of(["is_struct(VALUE)", "is_struct(VALUE, Parcel)", "is_struct(VALUE, Ticket)"]),
        one_of([
          any_kind(depth, context),
          map(of_kind(:int, depth, context), &"%Parcel{count: #{&1}}"),
          map(of_kind(:text, depth, context), &"ticket(#{&1})")
        ])
      ]),
      fn [test, value] -> String.replace(test, "VALUE", value) end
    )
  end

  defp shape(:parcel_same, _kind, depth, context) do
    two(:int, :int, depth, context, fn one, other ->
      "(%Parcel{count: #{one}} == %Parcel{count: #{other}} or " <>
        "parcel(\"parcel\") != %Parcel{count: #{one}})"
    end)
  end

  # A parcel holds a value of any kind but a function, and gives it back.
  defp shape(:parcel_inside, kind, depth, context),
    do: map(of_kind(kind, depth, context), &"%Parcel{inside: #{&1}}.inside")

  # The host is handed a parcel, by a command and by an effect, and hands it back.
  defp shape(:parcel_handed, kind, depth, context) do
    map(
      fixed_list([member_of(["keep", "fetch"]), of_kind(kind, depth, context)]),
      fn [through, inside] -> "#{through}(%Parcel{inside: #{inside}}).inside" end
    )
  end

  defp shape(:parcel_of_wrong_kind, :int, depth, context),
    do: map(of_kind(:text, depth, context), &"%Parcel{count: #{&1}}.count")

  defp shape(:parcel_of_wrong_kind, :text, depth, context),
    do: map(of_kind(:int, depth, context), &"%Parcel{name: #{&1}}.name")

  defp shape(:parcel_from_pair, _kind, depth, context) do
    two(:pair, :int, depth, context, fn pair, count ->
      "%Parcel{#{pair} | count: #{count}}.count"
    end)
  end

  defp shape(:parcel_without_field, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"%{%Parcel{} | size: #{&1}}.count")

  defp shape(:ticket_changed, _kind, depth, context) do
    two(:text, :int, depth, context, fn owner, number ->
      "%{ticket(#{owner}) | serial: #{number}}.serial"
    end)
  end

  defp shape(:ticket_owner, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"ticket(#{&1}).owner")

  defp shape(:parcel_with_function, _kind, depth, context),
    do: map(of_kind(:fun, depth, context), &"%Parcel{inside: #{&1}}.inside")

  # A value that holds itself twice with every round is soon too large for a
  # struct to hold.
  defp shape(:parcel_with_nest, _kind, depth, context) do
    map(fixed_list([of_kind(:pair, depth, context), integer(1..40)]), fn [pair, rounds] ->
      "%Parcel{inside: nest(#{pair}, #{rounds})}.inside"
    end)
  end

  # ---- effects

  defp shape(:fetched, kind, depth, context),
    do: map(of_kind(kind, depth, context), &"fetch(#{&1})")

  defp shape(:asked, _kind, _depth, _context), do: map(literal(:text), &"ask(#{&1})")

  defp shape(:picked, _kind, _depth, _context) do
    small = integer(-1_000..1_000)

    one_of([
      map(small, &"pick(#{number(&1)})"),
      map(fixed_list([small, small]), fn [low, high] ->
        "pick(#{number(low)}, #{number(high)})"
      end)
    ])
  end

  defp shape(:checkpoint, _kind, _depth, _context), do: constant("checkpoint()")
  defp shape(:notified, _kind, _depth, _context), do: map(literal(:text), &"notify(#{&1})")

  defp shape(:effect_pick, _kind, depth, context),
    do: two(:int, :int, depth, context, &"pick(#{&1}, #{&2})")

  defp shape(:effect_ask, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"ask(#{&1})")

  defp shape(:effect_notify, _kind, depth, context),
    do: two(:text, :text, depth, context, &"notify(#{&1}, #{&2})")

  defp shape(:effect_review, _kind, depth, context) do
    map(of_kind(:map, depth, context), fn document ->
      "(case review(#{document}) do\n  {:approved, _} -> true\n  {:rejected, _} -> false\nend)"
    end)
  end

  defp shape(:effect_fetch_function, _kind, depth, context),
    do: map(of_kind(:fun, depth, context), &"fetch(#{&1})")

  defp shape(:effect_fetch_nest, _kind, depth, context) do
    map(fixed_list([of_kind(:pair, depth, context), integer(1..40)]), fn [pair, rounds] ->
      "fetch(nest(#{pair}, #{rounds}))"
    end)
  end

  # ---- the operators

  defp shape(:add, _kind, depth, context), do: two(:int, :int, depth, context, &"(#{&1} + #{&2})")

  defp shape(:subtract, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} - #{&2})")

  defp shape(:multiply, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} * #{&2})")

  defp shape(:div, _kind, depth, context),
    do: two(:int, :int, depth, context, &"div(#{&1}, #{&2})")

  defp shape(:rem, _kind, depth, context),
    do: two(:int, :int, depth, context, &"rem(#{&1}, #{&2})")

  defp shape(:minus, kind, depth, context), do: map(of_kind(kind, depth, context), &"(-#{&1})")
  defp shape(:plus, kind, depth, context), do: map(of_kind(kind, depth, context), &"(+#{&1})")

  defp shape(:divide, _kind, depth, context),
    do:
      map(fixed_list([number_of(depth, context), number_of(depth, context)]), fn [a, b] ->
        "(#{a} / #{b})"
      end)

  defp shape(:float_add, _kind, depth, context),
    do:
      map(fixed_list([of_kind(:float, depth, context), number_of(depth, context)]), fn [a, b] ->
        "(#{a} + #{b})"
      end)

  defp shape(:float_multiply, _kind, depth, context),
    do:
      map(fixed_list([number_of(depth, context), of_kind(:float, depth, context)]), fn [a, b] ->
        "(#{a} * #{b})"
      end)

  # ---- the functions of the language

  defp shape(:length, _kind, depth, context),
    do: map(of_kind(:list, depth, context), &"length(#{&1})")

  defp shape(:abs, kind, depth, context), do: map(of_kind(kind, depth, context), &"abs(#{&1})")

  defp shape(:tuple_size, _kind, depth, context),
    do: map(of_kind(:pair, depth, context), &"tuple_size(#{&1})")

  defp shape(:map_size, _kind, depth, context),
    do: map(of_kind(:map, depth, context), &"map_size(#{&1})")

  defp shape(:byte_size, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"byte_size(#{&1})")

  defp shape(:elem_first, _kind, depth, context),
    do: map(of_kind(:pair, depth, context), &"elem(#{&1}, 0)")

  defp shape(:elem_second, _kind, depth, context),
    do: map(of_kind(:pair, depth, context), &"elem(#{&1}, 1)")

  defp shape(:head_by_hd, _kind, depth, context) do
    name = "v#{depth}"

    two(:list, :int, depth, context, fn list, otherwise ->
      "(case #{list} do\n  [] -> #{otherwise}\n  #{name} -> hd(#{name}) + length(tl(#{name}))\nend)"
    end)
  end

  defp shape(:tail_by_tl, _kind, depth, context) do
    name = "v#{depth}"

    map(of_kind(:list, depth, context), fn list ->
      "(#{name} = #{list}\nif #{name} == [], do: #{name}, else: tl(#{name}))"
    end)
  end

  defp shape(:access_count, _kind, depth, context),
    do: map(of_kind(:map, depth, context), &"(#{&1})[:count]")

  defp shape(:access_name, _kind, depth, context),
    do: map(of_kind(:map, depth, context), &"(#{&1})[:name]")

  defp shape(:access_options, _kind, depth, context) do
    two(:int, :text, depth, context, fn count, name ->
      "(([name: #{name}, count: #{count}, count: 0])[:count] + (nil[:count] || 0))"
    end)
  end

  # Each of the tests, three or four at a time, so that few scripts reach them all.
  defp shape(:is_a, _kind, depth, context) do
    name = "v#{depth}"

    tests =
      member_of([
        "(is_integer(VALUE) or (is_float(VALUE) != is_number(VALUE)))",
        "(is_binary(VALUE) or (is_atom(VALUE) and not is_boolean(VALUE)) or is_nil(VALUE))",
        "(is_list(VALUE) or (is_tuple(VALUE) != is_map(VALUE)) or is_function(VALUE))"
      ])

    map(fixed_list([tests, any_kind(depth, context)]), fn [tests, value] ->
      "(#{name} = #{value}\n#{String.replace(tests, "VALUE", name)})"
    end)
  end

  defp shape(:has_key, _kind, depth, context) do
    map(
      fixed_list([
        of_kind(:map, depth, context),
        member_of([":count", ":missing", "7", "\"more\""])
      ]),
      fn [map, key] -> "is_map_key(#{map}, #{key})" end
    )
  end

  defp shape(:is_function_of, _kind, depth, context) do
    map(
      fixed_list([member_of(["(fn q0 -> q0 end)", "(&(&1 + &2))", "(&abs/1)"]), integer(0..2)]),
      fn [function, arity] -> "is_function(#{function}, #{arity})" end
    )
    |> then(
      &one_of([&1, map(any_kind(depth, context), fn value -> "is_function(#{value}, 1)" end)])
    )
  end

  # ---- === and !==, in, -- and ranges

  defp shape(:exactly_equal, _kind, depth, context), do: numbers(depth, context, "===")
  defp shape(:not_exactly_equal, _kind, depth, context), do: numbers(depth, context, "!==")

  defp shape(:member, _kind, depth, context),
    do: two(:int, :list, depth, context, &"(#{&1} in #{&2})")

  defp shape(:not_member, _kind, depth, context) do
    three(:atom, :atom, :atom, depth, context, fn atom, one, other ->
      "(#{atom} not in [#{one}, #{other}, 1.0, \"ok\"])"
    end)
  end

  defp shape(:in_range, _kind, depth, context) do
    small = integer(-20..20)

    two_of(number_of(depth, context), ordered(small), fn number, {low, high} ->
      "(#{number} in #{number(low)}..#{number(high)})"
    end)
  end

  defp shape(:in_stepped_range, _kind, depth, context) do
    map(
      fixed_list([
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        member_of([-7, -3, -2, -1, 1, 2, 3, 7])
      ]),
      fn [number, first, last, step] -> "(#{number} in #{first}..#{last}//#{step})" end
    )
  end

  defp shape(:same_range, _kind, depth, context) do
    step = member_of([-2, -1, 1, 2])

    map(
      fixed_list([of_kind(:int, depth, context), of_kind(:int, depth, context), step, step]),
      fn [first, last, one, other] ->
        "(#{first}..#{last}//#{one} == #{first}..#{last}//#{other})"
      end
    )
  end

  defp shape(:range_parts, _kind, depth, context) do
    name = "v#{depth}"

    map(
      fixed_list([
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        member_of([-3, -1, 1, 2])
      ]),
      fn [first, last, step] ->
        "(#{name} = #{first}..#{last}//#{step}\n#{name}.first - #{name}.last + #{name}.step)"
      end
    )
  end

  # first..last without a step, which must not count down.
  defp shape(:range_down, _kind, depth, context) do
    name = "v#{depth}"
    two(:int, :int, depth, context, &"(#{name} = #{&1}..#{&2}\n#{name}.last)")
  end

  defp shape(:without, _kind, depth, context),
    do: two(:list, :list, depth, context, &"(#{&1} -- #{&2})")

  # ---- &

  defp shape(:capture_add, _kind, depth, context) do
    two_of(leaf(:int, context), of_kind(:int, depth, context), &"(&(&1 + #{&1})).(#{&2})")
  end

  defp shape(:capture_two, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(&(&2 - &1 * 2)).(#{&1}, #{&2})")

  defp shape(:capture_named, _kind, depth, context) do
    one_of([
      map(of_kind(:int, depth, context), &"(&abs/1).(#{&1})"),
      map(of_kind(:list, depth, context), &"(&length/1).(#{&1})"),
      map(of_kind(:int, depth, context), &"(&rem/2).(#{&1}, 7)")
    ])
  end

  defp shape(:capture_fun, _kind, _depth, context) do
    one_of([
      map(leaf(:int, context), &"(&(&1 * 2 - #{&1}))"),
      constant("(&abs/1)"),
      constant("(& &1)")
    ])
  end

  # The functions of the script itself, as values.
  defp shape(:capture_def, _kind, _depth, _context),
    do: member_of(["(&deep/1)", "(&ping/1)", "(&pong/1)"])

  defp shape(:capture_pair, _kind, depth, context) do
    two_of(leaf(:text, context), of_kind(:int, depth, context), &"(&{&1, #{&1}}).(#{&2})")
  end

  defp shape(:capture_cons, _kind, depth, context) do
    two_of(leaf(:list, context), of_kind(:int, depth, context), &"(&[&1 | #{&1}]).(#{&2})")
  end

  # ---- <<...>>

  # An expression in brackets, because <<<< and >>>> are read as other operators.
  defp shape(:bits_letter, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"(<<rem(#{&1}, 26) + 97>>)")

  defp shape(:bits_join, _kind, depth, context) do
    name = "v#{depth}"

    two(:text, :text, depth, context, fn one, other ->
      "(#{name} = #{one}\n<<#{name}::binary-size(0), #{name}::binary, \"-\", (#{other})::binary>>)"
    end)
  end

  defp shape(:bits_start, _kind, depth, context) do
    name = "v#{depth}"

    map(of_kind(:text, depth, context), fn text ->
      "(case #{text} do\n  <<#{name}::binary-size(2), _::binary>> -> #{name}\n" <>
        "  #{name} -> #{name}\nend)"
    end)
  end

  defp shape(:bits_first_byte, _kind, depth, context) do
    name = "v#{depth}"

    two(:text, :int, depth, context, fn text, otherwise ->
      "(case #{text} do\n  <<\"a\", #{name}, _::binary>> -> #{name}\n" <>
        "  <<#{name}, _::binary>> -> #{name}\n  _ -> #{otherwise}\nend)"
    end)
  end

  defp shape(:bits_number, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:int, depth, context), &"(<<#{name}::16>> = <<#{&1}::size(16)>>\n#{name})")
  end

  defp shape(:bits_signed, _kind, depth, context) do
    name = "v#{depth}"
    other = "w#{depth}"

    map(of_kind(:int, depth, context), fn number ->
      "(<<#{name}::signed-size(4), #{other}::4>> = <<#{number}>>\n#{name} * #{other})"
    end)
  end

  # The number is in a variable first: a text that is written out cannot be
  # marked as integer, and a script with a mistake of kind must still compile.
  defp shape(:bits_little, _kind, depth, context) do
    name = "v#{depth}"

    map(of_kind(:int, depth, context), fn number ->
      "(#{name} = #{number}\n<<#{name}::little-signed-size(24)>> = " <>
        "<<#{name}::integer-big-size(24)>>\n#{name})"
    end)
  end

  # A size that is worked out, and a size that the pattern itself reads.
  defp shape(:bits_sized, _kind, depth, context) do
    name = "v#{depth}"
    size = "w#{depth}"

    two(:text, :int, depth, context, fn text, otherwise ->
      "(#{name} = #{text}\ncase <<byte_size(#{name})::size(8 * 2), #{name}::binary>> do\n" <>
        "  <<#{size}::16, _::binary-size(#{size})>> -> #{size}\n  _ -> #{otherwise}\nend)"
    end)
  end

  defp shape(:bits_point, _kind, depth, context) do
    name = "v#{depth}"

    two(:text, :int, depth, context, fn text, otherwise ->
      "(case #{text} do\n  <<#{name}::utf8, _::binary>> -> #{name}\n  _ -> #{otherwise}\nend)"
    end)
  end

  # A number that is written with its lowest byte first, and a character that
  # is made from a number.
  defp shape(:bits_made_little, _kind, depth, context) do
    low = "v#{depth}"
    high = "w#{depth}"

    map(of_kind(:int, depth, context), fn number ->
      "(#{low} = #{number}\n<<#{low}, #{high}>> = <<#{low}::little-size(16)>>\n" <>
        "#{low} + #{high} * 256)"
    end)
  end

  defp shape(:bits_made_point, _kind, depth, context) do
    name = "v#{depth}"

    map(of_kind(:int, depth, context), fn number ->
      "(#{name} = rem(abs(#{number}), 2000) + 48\nbyte_size(<<#{name}::utf8>>))"
    end)
  end

  # ---- the same, for values that they fail for

  defp shape(:head_of_any, _kind, depth, context),
    do: map(of_kind(:list, depth, context), &"hd(#{&1})")

  defp shape(:tail_of_any, _kind, depth, context),
    do: map(of_kind(:list, depth, context), &"tl(#{&1})")

  defp shape(:elem_outside, _kind, depth, context),
    do: two(:pair, :int, depth, context, &"elem(#{&1}, #{&2})")

  defp shape(:length_of_number, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"length(#{&1})")

  defp shape(:access_of_number, _kind, depth, context),
    do: two(:int, :atom, depth, context, &"(#{&1})[#{&2}]")

  defp shape(:member_of_number, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} in #{&2})")

  defp shape(:without_number, _kind, depth, context),
    do: two(:list, :int, depth, context, &"(#{&1} -- #{&2})")

  # A value with more parts than can be counted, looked for in a list.
  defp shape(:member_of_nest, _kind, depth, context) do
    map(fixed_list([of_kind(:pair, depth, context), integer(1..70)]), fn [pair, rounds] ->
      "(nest(#{pair}, #{rounds}) in [1, nest(#{pair}, #{rounds})])"
    end)
  end

  # The same comparison in a guard, where going over a limit ends the run too.
  defp shape(:guard_on_nest, _kind, depth, context) do
    name = "v#{depth}"
    other = "w#{depth}"

    map(fixed_list([of_kind(:pair, depth, context), integer(1..70)]), fn [pair, rounds] ->
      "(#{name} = nest(#{pair}, #{rounds})\ncase nest(#{pair}, #{rounds}) do\n" <>
        "  #{other} when #{other} == #{name} -> true\n  _ -> false\nend)"
    end)
  end

  defp shape(:bits_of_text, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"byte_size(<<(#{&1})>>)")

  defp shape(:bits_odd_size, _kind, depth, context),
    do: two(:int, :int, depth, context, &"byte_size(<<#{&1}::size(abs(#{&2}))>>)")

  defp shape(:bits_odd, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(<<#{&1}::size(#{&2})>>)")

  defp shape(:bits_huge, _kind, depth, context),
    do: map(of_kind(:int, depth, context), &"(<<0::size(#{&1} * 8_000_000)>>)")

  defp shape(:case, kind, depth, context) do
    name = "v#{depth}"

    bind(boolean(), fn named? ->
      # The last clause takes any value, with a name for it or without.
      {pattern, inner} =
        if named?, do: {name, with_variable(context, :int, name)}, else: {"_", context}

      map(
        fixed_list([
          of_kind(:int, depth, context),
          literal(:int),
          of_kind(kind, depth, context),
          of_kind(kind, depth, inner)
        ]),
        fn [subject, literal, first, second] ->
          "(case #{subject} do\n  #{literal} -> #{first}\n  #{pattern} -> #{second}\nend)"
        end
      )
    end)
  end

  defp shape(:case_without_rest, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:int, depth, context),
        integer(-2..2),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, literal, first, second] ->
        "(case #{subject} do\n  #{literal} -> #{first}\n  #{literal + 1} -> #{second}\nend)"
      end
    )
  end

  defp shape(:match_literal, _kind, depth, context) do
    map(fixed_list([integer(-2..2), of_kind(:int, depth, context)]), fn [literal, value] ->
      "(#{literal} = #{value})"
    end)
  end

  defp shape(:only_for_true, _kind, depth, context),
    do: two(:bool, :int, depth, context, &"only(#{&1}, #{&2})")

  defp shape(:one_too_many, _kind, depth, context),
    do: two(:fun, :int, depth, context, &"#{&1}.(#{&2}, 1)")

  # The same expression twice gives two values that are equal part for part, which
  # is the comparison that costs the most.
  defp shape(:same_function, _kind, depth, context) do
    one_of([
      map(of_kind(:fun, depth, context), &"(#{&1} == #{&1})"),
      map(fixed_list([of_kind(:fun, depth, context), integer(1..12)]), fn [function, rounds] ->
        "(tower(#{function}, #{rounds}) == tower(#{function}, #{rounds}))"
      end),
      map(fixed_list([of_kind(:text, depth, context), integer(1..12)]), fn [text, rounds] ->
        "(grow(#{text}, #{rounds}) == grow(#{text}, #{rounds}))"
      end)
    ])
  end

  defp shape(:case_of_text, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:text, depth, context),
        literal(:text),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, literal, first, second] ->
        "(case #{subject} do\n  #{literal} -> #{first}\n  _ -> #{second}\nend)"
      end
    )
  end

  defp shape(:apply, _kind, depth, context) do
    name = "q#{depth}"
    inner = with_variable(context, :int, name)

    map(fixed_list([of_kind(:int, depth, inner), of_kind(:int, depth, context)]), fn [
                                                                                       body,
                                                                                       argument
                                                                                     ] ->
      "(fn #{name} -> #{body} end).(#{argument})"
    end)
  end

  defp shape(:pipe, _kind, depth, context) do
    name = "q#{depth}"
    inner = with_variable(context, :int, name)

    map(fixed_list([of_kind(:int, depth, inner), of_kind(:int, depth, context)]), fn [
                                                                                       body,
                                                                                       argument
                                                                                     ] ->
      "(#{argument} |> (fn #{name} -> #{body} end).())"
    end)
  end

  defp shape(:pipe_div, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} |> div(#{&2}))")

  defp shape(:call_value, _kind, depth, context),
    do: two(:fun, :int, depth, context, &"#{&1}.(#{&2})")

  defp shape(:fn, _kind, depth, context) do
    name = "q#{depth}"
    map(of_kind(:int, depth, with_variable(context, :int, name)), &"(fn #{name} -> #{&1} end)")
  end

  defp shape({:call, name, kinds}, _kind, depth, context) do
    kinds
    |> Enum.map(&of_kind(&1, depth, context))
    |> fixed_list()
    |> map(&"#{name}(#{Enum.join(&1, ", ")})")
  end

  defp shape(:join, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} <> #{&2})")

  # In a loop this is a text that doubles with every round.
  defp shape(:twice, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"(#{&1} <> #{&1})")

  defp shape(:interpolate, _kind, depth, context) do
    plain = string([?a..?z, ?\s, ?é], max_length: 6)

    map(fixed_list([plain, with_text(depth, context), plain]), fn [before, value, later] ->
      "\"" <> before <> "\#{" <> value <> "}" <> later <> "\""
    end)
  end

  # ---- atoms, lists, tuples and maps

  defp shape(:case_of_atom, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:atom, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, first, second, third] ->
        "(case #{subject} do\n  :ok -> #{first}\n  :busy -> #{second}\n  _ -> #{third}\nend)"
      end
    )
  end

  # A name that stands twice in a pattern.
  defp shape(:same_twice, kind, depth, context) do
    name = "v#{depth}"

    map(
      fixed_list([
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [one, other, first, second] ->
        "(case {#{one}, #{other}} do\n  {#{name}, #{name}} -> #{first}\n  _ -> #{second}\nend)"
      end
    )
  end

  defp shape(:head, _kind, depth, context) do
    name = "v#{depth}"

    two(:list, :int, depth, context, fn list, otherwise ->
      "(case #{list} do\n  [#{name} | _] -> #{name}\n  [] -> #{otherwise}\nend)"
    end)
  end

  defp shape(:second, _kind, depth, context) do
    name = "v#{depth}"

    two(:list, :int, depth, context, fn list, otherwise ->
      "(case #{list} do\n  [_, #{name} | _] -> #{name}\n  _ -> #{otherwise}\nend)"
    end)
  end

  defp shape(:first_of_pair, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:pair, depth, context), &"({#{name}, _} = #{&1}\n#{name})")
  end

  defp shape(:second_of_pair, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:pair, depth, context), &"(case #{&1} do\n  {_, #{name}} -> #{name}\nend)")
  end

  # The map is in a variable first: map.count after an atom that is written out
  # would be the call of a function in a module.
  defp shape(:count_of_map, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:map, depth, context), &"(#{name} = #{&1}\n#{name}.count)")
  end

  defp shape(:name_of_map, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:map, depth, context), &"(#{name} = #{&1}\n#{name}.name)")
  end

  defp shape(:count_by_case, _kind, depth, context) do
    name = "v#{depth}"

    two(:map, :int, depth, context, fn map, otherwise ->
      "(case #{map} do\n  %{count: #{name}, name: \"\"} -> #{name}\n" <>
        "  %{:count => #{name}} -> #{name} + 1\n  _ -> #{otherwise}\nend)"
    end)
  end

  defp shape(:count_by_pin, _kind, depth, context) do
    key = "v#{depth}"
    name = "w#{depth}"

    two(:map, :int, depth, context, fn map, otherwise ->
      "(#{key} = :count\ncase #{map} do\n  %{^#{key} => #{name}} -> #{name}\n  _ -> #{otherwise}\nend)"
    end)
  end

  defp shape(:pin, _kind, depth, context) do
    name = "v#{depth}"

    map(
      fixed_list([
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        of_kind(:int, depth, context),
        of_kind(:int, depth, context)
      ]),
      fn [pinned, subject, first, second] ->
        "(#{name} = #{pinned}\ncase #{subject} do\n  ^#{name} -> #{first}\n  _ -> #{second}\nend)"
      end
    )
  end

  defp shape(:rest_of_text, _kind, depth, context) do
    name = "v#{depth}"

    bind(member_of(["a", "ab", "é", " "]), fn start ->
      map(of_kind(:text, depth, context), fn text ->
        "(case #{text} do\n  \"#{start}\" <> #{name} -> #{name}\n  #{name} -> #{name}\nend)"
      end)
    end)
  end

  defp shape(:other_atom, _kind, depth, context) do
    name = "v#{depth}"

    map(of_kind(:atom, depth, context), fn atom ->
      "(case #{atom} do\n  :ok -> :busy\n  :\"two words\" -> :error\n  #{name} -> #{name}\nend)"
    end)
  end

  defp shape(:list_of, _kind, depth, context) do
    map(list_of(of_kind(:int, depth, context), min_length: 1, max_length: 3), fn elements ->
      "[" <> Enum.join(elements, ", ") <> "]"
    end)
  end

  defp shape(:cons, _kind, depth, context),
    do: two(:int, :list, depth, context, &"[#{&1} | #{&2}]")

  defp shape(:concat, _kind, depth, context),
    do: two(:list, :list, depth, context, &"(#{&1} ++ #{&2})")

  defp shape(:tail, _kind, depth, context) do
    name = "v#{depth}"

    map(
      of_kind(:list, depth, context),
      &"(case #{&1} do\n  [_ | #{name}] -> #{name}\n  [] -> []\nend)"
    )
  end

  defp shape(:pair_of, _kind, depth, context),
    do: two(:int, :text, depth, context, &"{#{&1}, #{&2}}")

  # pattern = pattern
  defp shape(:whole_pair, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:pair, depth, context), &"(case #{&1} do\n  {_, _} = #{name} -> #{name}\nend)")
  end

  defp shape(:map_of, _kind, depth, context),
    do: two(:int, :text, depth, context, &"%{count: #{&1}, name: #{&2}}")

  defp shape(:map_with_more, _kind, depth, context) do
    three(:int, :int, :text, depth, context, fn more, count, name ->
      "%{\"more\" => #{more}, 7 => {}, :count => #{count}, name: #{name}}"
    end)
  end

  defp shape(:change_count, _kind, depth, context),
    do: two(:map, :int, depth, context, &"%{#{&1} | count: #{&2}}")

  defp shape(:change_name, _kind, depth, context),
    do: two(:map, :text, depth, context, &"%{#{&1} | :name => #{&2}}")

  defp shape(:same_atom, _kind, depth, context),
    do: two(:atom, :atom, depth, context, &"(#{&1} == #{&2})")

  defp shape(:same_list, _kind, depth, context),
    do: two(:list, :list, depth, context, &"(#{&1} == #{&2})")

  defp shape(:same_pair, _kind, depth, context),
    do: two(:pair, :pair, depth, context, &"(#{&1} != #{&2})")

  defp shape(:same_map, _kind, depth, context),
    do: two(:map, :map, depth, context, &"(#{&1} == #{&2})")

  # A key that a map does not have, read with [].
  defp shape(:access_missing, _kind, depth, context) do
    name = "v#{depth}"

    two(:map, :int, depth, context, fn map, otherwise ->
      "(#{name} = #{map}\n#{name}[:missing] || #{name}[\"a key that no map has\"] || #{otherwise})"
    end)
  end

  # A map of 70 long keys that is read, changed and matched in each way that
  # the language has. A look into a large map with a long key has a price of
  # its own (design 9.9), and this is where the scripts pay it.
  defp shape(:long_keys, _kind, depth, context) do
    map = "v#{depth}"
    key = "w#{depth}"

    two(:int, :int, depth, context, fn number, other ->
      String.trim_trailing("""
      (#{map} = Map.new(1..70, fn n -> {"a long key with the number " <> Integer.to_string(n), n} end)
      #{key} = "a long key with the number " <> Integer.to_string(rem(abs(#{number}), 80))
      #{map} = Map.put(#{map}, "another long key", #{other})
      #{map} = %{#{map} | "another long key" => 1 + Map.fetch!(#{map}, "another long key")}
      #{map} = Map.delete(#{map}, "a long key with the number 3")
      case #{map} do
        %{^#{key} => found} when is_map_key(#{map}, #{key}) -> found + #{map}["another long key"]
        large when large.a_name_that_no_map_has == 1 -> 0
        _ -> map_size(#{map}) + Map.get(#{map}, #{key}, 0)
      end)
      """)
    end)
  end

  # ---- what fails for some values

  defp shape(:missing_key, _kind, depth, context) do
    name = "v#{depth}"
    map(of_kind(:map, depth, context), &"(#{name} = #{&1}\n#{name}.missing)")
  end

  defp shape(:change_missing_key, _kind, depth, context),
    do: two(:map, :int, depth, context, &"%{#{&1} | missing: #{&2}}")

  defp shape(:change_what_is_no_map, _kind, depth, context),
    do: two(:list, :int, depth, context, &"%{#{&1} | count: #{&2}}")

  defp shape(:key_that_is_a_list, _kind, depth, context) do
    three(:list, :int, :text, depth, context, fn key, count, name ->
      "%{#{key} => 1, count: #{count}, name: #{name}}"
    end)
  end

  defp shape(:join_with_atom, _kind, depth, context),
    do: two(:text, :atom, depth, context, &"(#{&1} <> #{&2})")

  defp shape(:text_of_list, _kind, depth, context),
    do: map(of_kind(:list, depth, context), &("\"\#{" <> &1 <> "}\""))

  defp shape(:and_with_number, _kind, depth, context),
    do: two(:int, :bool, depth, context, &"(#{&1} and #{&2})")

  defp shape(:tail_that_is_no_list, _kind, depth, context),
    do: two(:int, :int, depth, context, &"[#{&1} | #{&2}]")

  defp shape(:concat_with_number, _kind, depth, context),
    do: two(:list, :int, depth, context, &"(#{&1} ++ #{&2})")

  # Two values that are equal part for part, with more parts than can be counted.
  defp shape(:same_nest, _kind, depth, context) do
    map(fixed_list([of_kind(:pair, depth, context), integer(1..70)]), fn [pair, rounds] ->
      "(nest(#{pair}, #{rounds}) == nest(#{pair}, #{rounds}))"
    end)
  end

  defp shape(:pinned_nest, _kind, depth, context) do
    name = "v#{depth}"

    map(fixed_list([of_kind(:pair, depth, context), integer(1..70)]), fn [pair, rounds] ->
      "(#{name} = nest(#{pair}, #{rounds})\ncase nest(#{pair}, #{rounds}) do\n" <>
        "  ^#{name} -> true\n  {#{name}, #{name}} -> false\nend)"
    end)
  end

  defp shape(:less, _kind, depth, context), do: numbers(depth, context, "<")
  defp shape(:less_or_equal, _kind, depth, context), do: numbers(depth, context, "<=")
  defp shape(:greater, _kind, depth, context), do: numbers(depth, context, ">")
  defp shape(:greater_or_equal, _kind, depth, context), do: numbers(depth, context, ">=")
  defp shape(:equal, _kind, depth, context), do: numbers(depth, context, "==")
  defp shape(:not_equal, _kind, depth, context), do: numbers(depth, context, "!=")

  defp shape(:same_text, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} == #{&2})")

  defp shape(:text_before, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} < #{&2})")

  defp shape(:same_bool, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} != #{&2})")

  defp shape(:and, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} and #{&2})")

  defp shape(:or, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} or #{&2})")

  defp shape(:not, _kind, depth, context), do: map(of_kind(:bool, depth, context), &"(not #{&1})")
  defp shape(:bang, _kind, depth, context), do: map(any_kind(depth, context), &"(!#{&1})")

  # ---- the library
  #
  # Calls that take every value of their kinds and mean the same in Elixir. A
  # map goes through them with keys that have one order here and there.

  defp shape(:lib_count, _kind, depth, context) do
    one_of([
      map(of_kind(:text, depth, context), &"String.length(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.count(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.sum(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.max([0 | #{&1}])"),
      map(of_kind(:list, depth, context), &"Enum.min([0 | #{&1}])"),
      map(of_kind(:list, depth, context), &"length(Enum.uniq(#{&1}))"),
      map(of_kind(:map, depth, context), &"Map.get(#{&1}, :count)"),
      map(of_kind(:map, depth, context), &"Map.fetch!(#{&1}, :count)"),
      two(:list, :int, depth, context, &"Enum.count(#{&1}, fn q -> q > #{&2} end)"),
      two(:list, :int, depth, context, &"Enum.at(#{&1}, 0, #{&2})"),
      two(:int, :int, depth, context, &"max(#{&1}, #{&2})"),
      two(:int, :int, depth, context, &"min(#{&1}, #{&2})")
    ])
  end

  defp shape(:lib_fold, _kind, depth, context) do
    one_of([
      two(:list, :int, depth, context, &"Enum.reduce(#{&1}, #{&2}, fn q, sum -> sum + q end)"),
      map(of_kind(:list, depth, context), &"Enum.reduce([1 | #{&1}], fn q, sum -> sum - q end)"),
      map(of_kind(:int, depth, context), &"Enum.reduce(1..5, #{&1}, fn q, sum -> sum + q end)"),
      map(of_kind(:int, depth, context), &"Enum.reduce(9..1//-3, #{&1}, &(&1 + &2))"),
      map(
        of_kind(:list, depth, context),
        &"(#{&1} |> Enum.map(fn q -> q * 2 end) |> Enum.sum())"
      ),
      map(of_kind(:list, depth, context), &"List.first(#{&1}, 0)"),
      map(of_kind(:list, depth, context), &"List.last(#{&1}, 0)"),
      map(of_kind(:text, depth, context), &"Enum.count(String.split(#{&1}))"),
      map(of_kind(:list, depth, context), &"Enum.find_index([0 | #{&1}], fn q -> q == 0 end)"),
      map(of_kind(:list, depth, context), &"Enum.find(#{&1}, 0, fn q -> q > 3 end)"),
      map(
        of_kind(:list, depth, context),
        &"Enum.reduce(#{&1}, 0, fn q, sum -> sum + fetch(q) end)"
      ),
      map(of_kind(:int, depth, context), &"then(#{&1}, fn q -> q + 1 end)")
    ])
  end

  defp shape(:lib_number, _kind, depth, context) do
    one_of([
      map(of_kind(:float, depth, context), &"round(#{&1})"),
      map(of_kind(:float, depth, context), &"trunc(#{&1})"),
      map(of_kind(:float, depth, context), &"floor(#{&1})"),
      map(of_kind(:float, depth, context), &"ceil(#{&1})"),
      map(of_kind(:int, depth, context), &"round(#{&1})"),
      map(of_kind(:int, depth, context), &"String.to_integer(Integer.to_string(#{&1}))"),
      map(
        of_kind(:int, depth, context),
        &"elem(Integer.parse(to_string(#{&1}) <> \" left\"), 0)"
      ),
      map(of_kind(:text, depth, context), &"byte_size(String.upcase(#{&1}))"),
      two(:list, :int, depth, context, &"Enum.count(Enum.take(#{&1}, #{&2}))"),
      two(:list, :int, depth, context, &"Enum.count(Enum.drop(#{&1}, #{&2}))")
    ])
  end

  defp shape(:lib_float, _kind, depth, context) do
    one_of([
      map(of_kind(:float, depth, context), &"Float.round(#{&1}, 2)"),
      map(of_kind(:float, depth, context), &"Float.floor(#{&1})"),
      map(of_kind(:float, depth, context), &"Float.ceil(#{&1}, 1)"),
      map(of_kind(:float, depth, context), &"String.to_float(Float.to_string(#{&1}))"),
      map(of_kind(:float, depth, context), &"elem(Float.parse(Float.to_string(#{&1})), 0)"),
      map(of_kind(:float, depth, context), &"Enum.sum([#{&1}, 0.5])"),
      map(of_kind(:float, depth, context), &"Enum.max([#{&1}, 1.5])"),
      two(:float, :float, depth, context, &"max(#{&1}, #{&2})"),
      two(:float, :float, depth, context, &"min(#{&1}, #{&2})")
    ])
  end

  defp shape(:lib_text, _kind, depth, context) do
    one_of([
      bind(
        member_of(~w(upcase downcase capitalize trim trim_leading trim_trailing reverse)),
        fn name -> map(of_kind(:text, depth, context), &"String.#{name}(#{&1})") end
      ),
      two(:text, :text, depth, context, &"String.replace(#{&1}, \"a\", #{&2})"),
      two(:text, :text, depth, context, &~s|String.replace(#{&1}, ["e", " "], #{&2})|),
      map(of_kind(:text, depth, context), &"String.slice(#{&1}, 1, 3)"),
      map(of_kind(:text, depth, context), &"String.slice(#{&1}, 0..2)"),
      map(of_kind(:text, depth, context), &"String.duplicate(#{&1}, 2)"),
      map(of_kind(:text, depth, context), &"String.pad_leading(#{&1}, 5, \"0\")"),
      map(of_kind(:text, depth, context), &"String.pad_trailing(#{&1}, 4)"),
      map(of_kind(:text, depth, context), &"(#{&1} |> String.trim() |> String.upcase())"),
      map(of_kind(:text, depth, context), &"(String.first(#{&1}) || \"\")"),
      map(of_kind(:text, depth, context), &"(String.last(#{&1}) || \"\")"),
      two(:text, :text, depth, context, &"max(#{&1}, #{&2})")
    ])
  end

  defp shape(:lib_text_of, _kind, depth, context) do
    # Elixir shows a list of small numbers as characters, and a text in full
    # however long it is, so what is shown here is small and has neither.
    shown = bind(member_of([:int, :float, :bool, :null, :atom]), &of_kind(&1, depth, context))

    one_of([
      map(with_text(depth, context), &"to_string(#{&1})"),
      map(shown, &"inspect(#{&1})"),
      map(of_kind(:int, depth, context), &"Integer.to_string(#{&1})"),
      map(of_kind(:float, depth, context), &"Float.to_string(#{&1})")
    ])
  end

  defp shape(:lib_joined, _kind, depth, context) do
    one_of([
      two(:list, :text, depth, context, &"Enum.join(#{&1}, #{&2})"),
      two(:text, :text, depth, context, &"Enum.join([#{&1}, #{&2}], \", \")"),
      map(of_kind(:list, depth, context), &"Enum.map_join(#{&1}, \"-\", fn q -> q + 1 end)"),
      map(of_kind(:list, depth, context), &"Enum.map_join(#{&1}, &Integer.to_string/1)"),
      map(of_kind(:text, depth, context), &~s|Enum.join(String.split(#{&1}, " "), "+")|),
      map(
        of_kind(:text, depth, context),
        &"(#{&1} |> String.split() |> Enum.map(&String.capitalize/1) |> Enum.join(\" \"))"
      ),
      map(
        fixed_list([literal(:text), literal(:text)]),
        fn [one, other] -> "Enum.map_join([#{one}, #{other}], fn q -> ask(q) end)" end
      )
    ])
  end

  defp shape(:lib_test, _kind, depth, context) do
    one_of([
      two(:text, :text, depth, context, &"String.contains?(#{&1}, #{&2})"),
      two(:text, :text, depth, context, &"String.starts_with?(#{&1}, #{&2})"),
      two(:text, :text, depth, context, &"String.ends_with?(#{&1}, [\"a\", #{&2}])"),
      two(:list, :int, depth, context, &"Enum.member?(#{&1}, #{&2})"),
      map(of_kind(:list, depth, context), &"Enum.empty?(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.all?(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.any?(#{&1})"),
      map(of_kind(:map, depth, context), &"Map.has_key?(#{&1}, :count)"),
      map(of_kind(:map, depth, context), &"Map.has_key?(#{&1}, \"count\")"),
      map(of_kind(:int, depth, context), &"Keyword.has_key?([level: #{&1}], :level)"),
      two(:list, :int, depth, context, &"Enum.any?(#{&1}, fn q -> q > #{&2} end)"),
      two(:list, :int, depth, context, &"Enum.all?(#{&1}, fn q -> q < #{&2} end)"),
      map(of_kind(:list, depth, context), &"Enum.all?(#{&1}, &is_integer/1)"),
      map(
        of_kind(:text, depth, context),
        &"Enum.any?(String.split(#{&1}), fn q -> q == \"a\" end)"
      )
    ])
  end

  # Regular expressions. The patterns are written here, and are ones that the
  # engine of the BEAM goes through as fast as the matcher of Ampule does, so
  # Elixir can be asked what a script with one gives.
  @regexes [
    ~S"~r/a/",
    ~S"~r/[0-9]+/",
    ~S"~r/\s+/",
    ~S"~r/^(\w)(\w*)/",
    ~S"~r/e|o/i",
    ~S"~r/(a)|(b)/",
    ~S"~r//",
    ~S"~r/[aeiou]/",
    ~S"~r/\bq/",
    ~S"~r/.$/m",
    ~S"~r/x*/",
    ~S"~r{-|,}",
    ~S"~r/ a | b /x",
    ~S"~r/./s"
  ]

  @named ~S"~r/(?<first>\w)(?<rest>\w*)/"

  defp shape(:lib_regex_test, _kind, depth, context) do
    one_of([
      searched(depth, context, &"(#{&2} =~ #{&1})"),
      searched(depth, context, &"Regex.match?(#{&1}, #{&2})"),
      searched(depth, context, &"String.match?(#{&2}, #{&1})"),
      searched(depth, context, &"(Regex.run(#{&1}, #{&2}) == nil)"),
      two(:text, :text, depth, context, &"(#{&1} =~ #{&2})"),
      # Two regular expressions that are written the same are equal in a
      # script, and in Elixir they are not: there each is a value of its own.
      # One is equal to itself in both.
      map(regex(), &"(fn q -> q == q end).(#{&1})"),
      map(regex(), &"(fn q -> q != q end).(#{&1})"),
      map(fixed_list([regex(), regex()]), fn [one, other] ->
        "(Regex.source(#{one}) != Regex.source(#{other}))"
      end)
    ])
  end

  defp shape(:lib_regex_text, _kind, depth, context) do
    one_of([
      searched(depth, context, &~s|Regex.replace(#{&1}, #{&2}, "-")|),
      searched(depth, context, &~s|String.replace(#{&2}, #{&1}, "")|),
      searched(depth, context, &"Regex.replace(#{&1}, #{&2}, fn q -> String.upcase(q) end)"),
      searched(depth, context, &~s|Regex.replace(#{&1}, #{&2}, "<\\\\0>", global: false)|),
      searched(depth, context, &~s|Enum.join(Regex.split(#{&1}, #{&2}), "+")|),
      searched(depth, context, &~s|Enum.join(String.split(#{&2}, #{&1}, trim: true), ",")|),
      searched(depth, context, &~s'hd(Regex.run(#{&1}, #{&2}) || ["none"])'),
      searched(depth, context, &~s|Enum.map_join(Regex.scan(#{&1}, #{&2}), "/", &hd/1)|),
      map(regex(), &"Regex.source(#{&1})"),
      map(
        of_kind(:text, depth, context),
        &~s'Map.get(Regex.named_captures(#{@named}, #{&1}) || %{}, "rest", "none")'
      ),
      map(
        of_kind(:text, depth, context),
        &~s|Regex.replace(#{@named}, #{&1}, fn _all, first, rest -> rest <> first end)|
      )
    ])
  end

  defp shape(:lib_regex_count, _kind, depth, context) do
    one_of([
      searched(depth, context, &"length(Regex.scan(#{&1}, #{&2}))"),
      searched(depth, context, &"length(String.split(#{&2}, #{&1}))"),
      searched(depth, context, &"length(Regex.run(#{&1}, #{&2}) || [])"),
      searched(depth, context, &"length(Regex.split(#{&1}, #{&2}, parts: 2))"),
      map(
        of_kind(:text, depth, context),
        &"map_size(Regex.named_captures(#{@named}, #{&1}) || %{})"
      ),
      constant("length(Regex.names(#{@named}))")
    ])
  end

  defp shape(:lib_regex_list, _kind, depth, context) do
    one_of([
      searched(depth, context, &"Enum.map(Regex.split(#{&1}, #{&2}), &byte_size/1)"),
      searched(depth, context, &"Enum.map(Regex.scan(#{&1}, #{&2}), &length/1)"),
      searched(depth, context, &"Enum.map(String.split(#{&2}, #{&1}, parts: 2), &byte_size/1)")
    ])
  end

  # Searches that take many steps, so that a run pauses and is stored in the
  # middle of one, and calls that are refused.
  defp shape(:lib_regex_failing, _kind, depth, context) do
    one_of([
      constant(~S'Regex.match?(~r/(a|b)*c/, String.duplicate("ab", 4000))'),
      constant(~S|(String.duplicate("a", 3000) =~ ~r/^(a+)+$/)|),
      constant(~S|(Regex.scan(~r/(a)(b)?/, String.duplicate("ab", 2000)) == [])|),
      constant(~S|(Regex.replace(~r/\w/u, String.duplicate("é", 2000), "\\0\\0") == "")|),
      constant(~S|(Regex.scan(~r//, String.duplicate("a", 70000)) == [])|),
      constant(~S|(Regex.run(~r/é/u, <<255>>) == nil)|),
      map(any_kind(depth, context), &"Regex.match?(~r/a/, #{&1})"),
      map(any_kind(depth, context), &"(#{&1} =~ ~r/a/)"),
      map(any_kind(depth, context), &~s|Regex.match?(#{&1}, "a")|),
      map(any_kind(depth, context), &~s|("a" =~ #{&1})|),
      map(any_kind(depth, context), &~s|(String.split("a b", #{&1}) == [])|),
      map(
        of_kind(:text, depth, context),
        &~s|(Regex.replace(~r/a/, #{&1}, fn _q -> 1 end) == "")|
      ),
      map(of_kind(:text, depth, context), &"(Regex.split(~r/a/, #{&1}, parts: 0) == [])"),
      map(of_kind(:text, depth, context), &~s|(Regex.replace(~r/a/, #{&1}, "\\\\g{x}") == "")|),
      constant("(inspect(~r/a/) == ~r/a/)"),
      constant("(%{~r/a/ => 1} == %{})"),
      constant("is_map(~r/a/)")
    ])
  end

  defp shape(:lib_nothing, _kind, depth, context) do
    one_of([
      constant("List.first([])"),
      map(of_kind(:list, depth, context), &"Enum.find(#{&1}, fn _q -> false end)"),
      map(of_kind(:list, depth, context), &"Enum.at(#{&1}, 99)"),
      map(of_kind(:map, depth, context), &"Map.get(#{&1}, :missing)"),
      map(of_kind(:text, depth, context), &"String.at(#{&1}, 99)")
    ])
  end

  defp shape(:lib_atom, _kind, depth, context) do
    one_of([
      map(of_kind(:list, depth, context), &"Enum.each(#{&1}, fn q -> q + 1 end)"),
      map(of_kind(:list, depth, context), &"Enum.each(#{&1}, fn q -> fetch(q) end)"),
      map(of_kind(:map, depth, context), &"Map.fetch(#{&1}, :missing)"),
      map(of_kind(:text, depth, context), &"Float.parse(\"x\" <> #{&1})"),
      map(of_kind(:atom, depth, context), &"Keyword.get([state: #{&1}], :state)"),
      map(of_kind(:atom, depth, context), &"Map.get(%{state: #{&1}}, :state)"),
      map(of_kind(:atom, depth, context), &"Enum.at([#{&1}], 0)"),
      map(of_kind(:atom, depth, context), &"List.last([:ok, #{&1}])")
    ])
  end

  defp shape(:lib_list, _kind, depth, context) do
    one_of([
      bind(
        member_of(~w(Enum.reverse Enum.sort Enum.uniq Enum.to_list)),
        fn name -> map(of_kind(:list, depth, context), &"#{name}(#{&1})") end
      ),
      map(of_kind(:list, depth, context), &"Enum.sort(#{&1}, :desc)"),
      map(of_kind(:list, depth, context), &"List.flatten([#{&1}, [#{&1}]])"),
      map(of_kind(:list, depth, context), &"Enum.concat([#{&1}, 1..3])"),
      bind(
        member_of(~w(Enum.take Enum.drop List.delete List.delete_at)),
        fn name -> two(:list, :int, depth, context, &"#{name}(#{&1}, #{&2})") end
      ),
      two(:list, :int, depth, context, &"List.insert_at(#{&1}, #{&2}, 0)"),
      two(:list, :int, depth, context, &"List.replace_at(#{&1}, #{&2}, 0)"),
      two(:list, :list, depth, context, &"Enum.concat(#{&1}, #{&2})"),
      two(:list, :list, depth, context, &"Enum.reverse(#{&1}, #{&2})"),
      map(of_kind(:int, depth, context), &"List.duplicate(#{&1}, 3)"),
      map(of_kind(:pair, depth, context), &"Tuple.to_list(put_elem(#{&1}, 1, 0))"),
      map(of_kind(:map, depth, context), &"Map.values(Map.take(#{&1}, [:count]))"),
      map(of_kind(:text, depth, context), &"Enum.map(String.split(#{&1}), &String.length/1)")
    ])
  end

  defp shape(:lib_list_each, _kind, depth, context) do
    one_of([
      map(of_kind(:list, depth, context), &"Enum.map(#{&1}, fn q -> q * 2 end)"),
      map(of_kind(:list, depth, context), &"Enum.map(#{&1}, &(&1 + 1))"),
      map(of_kind(:list, depth, context), &"Enum.filter(#{&1}, fn q -> q > 0 end)"),
      map(of_kind(:list, depth, context), &"Enum.reject(#{&1}, fn q -> rem(q, 2) == 0 end)"),
      map(of_kind(:list, depth, context), &"Enum.flat_map(#{&1}, fn q -> [q, q] end)"),
      map(of_kind(:list, depth, context), &"Enum.take_while(#{&1}, fn q -> q < 5 end)"),
      map(of_kind(:list, depth, context), &"Enum.drop_while(#{&1}, fn q -> q < 0 end)"),
      map(of_kind(:list, depth, context), &"elem(Enum.split_with(#{&1}, fn q -> q > 0 end), 1)"),
      map(
        of_kind(:list, depth, context),
        &"(#{&1} |> Enum.with_index() |> Enum.map(fn {q, at} -> q + at end))"
      ),
      two(
        :list,
        :list,
        depth,
        context,
        &"(Enum.zip(#{&1}, #{&2}) |> Enum.map(fn {a, b} -> a - b end))"
      ),
      map(
        of_kind(:list, depth, context),
        &"(#{&1} |> Enum.chunk_every(2) |> Enum.map(&Enum.sum/1))"
      ),
      map(of_kind(:int, depth, context), &"Enum.map(1..3, fn q -> q + #{&1} end)"),
      map(
        of_kind(:list, depth, context),
        &"Map.keys(Enum.group_by(#{&1}, fn q -> rem(q, 3) end))"
      ),
      map(of_kind(:list, depth, context), &"Enum.sort(Map.values(Enum.frequencies(#{&1})))"),
      map(of_kind(:list, depth, context), &"Enum.map(#{&1}, fn q -> fetch(q) end)")
    ])
  end

  defp shape(:lib_sorted, _kind, depth, context) do
    one_of([
      map(of_kind(:list, depth, context), &"Enum.sort(#{&1}, fn a, b -> a >= b end)"),
      map(of_kind(:list, depth, context), &"Enum.sort(#{&1}, &(&1 <= &2))"),
      map(of_kind(:list, depth, context), &"Enum.sort_by(#{&1}, fn q -> -q end)"),
      map(of_kind(:list, depth, context), &"Enum.sort_by(#{&1}, &abs/1, :desc)"),
      map(of_kind(:list, depth, context), &"[Enum.min_by([0 | #{&1}], &abs/1)]"),
      map(of_kind(:list, depth, context), &"[Enum.max_by([0 | #{&1}], fn q -> -q end)]")
    ])
  end

  defp shape(:lib_pair, _kind, depth, context) do
    one_of([
      two(:int, :text, depth, context, &"List.to_tuple([#{&1}, #{&2}])"),
      two(:int, :text, depth, context, &"hd(Enum.zip([#{&1}], [#{&2}]))"),
      two(:pair, :int, depth, context, &"put_elem(#{&1}, 0, #{&2})"),
      two(:int, :text, depth, context, &"{String.length(#{&2}), Integer.to_string(#{&1})}"),
      map(of_kind(:pair, depth, context), &"Enum.at([#{&1}], 0)"),
      map(of_kind(:pair, depth, context), &"List.first([#{&1}])"),
      map(of_kind(:pair, depth, context), &"Enum.min_by([#{&1}, #{&1}], fn {q, _} -> q end)"),
      two(
        :list,
        :pair,
        depth,
        context,
        &"Enum.reduce(#{&1}, #{&2}, fn q, {n, t} -> {n + q, t} end)"
      )
    ])
  end

  defp shape(:lib_map, _kind, depth, context) do
    one_of([
      two(:map, :int, depth, context, &"Map.put(#{&1}, :count, #{&2})"),
      two(:map, :int, depth, context, &"Map.put_new(#{&1}, :count, #{&2})"),
      two(:map, :map, depth, context, &"Map.merge(#{&1}, #{&2})"),
      two(
        :map,
        :map,
        depth,
        context,
        &"Map.merge(#{&1}, #{&2}, fn _key, one, _other -> one end)"
      ),
      two(:int, :text, depth, context, &"Map.new([count: #{&1}, name: #{&2}])"),
      map(of_kind(:map, depth, context), &"Map.update!(#{&1}, :count, fn q -> q + 1 end)"),
      map(of_kind(:map, depth, context), &"Map.update(#{&1}, :count, 0, &(&1 * 2))"),
      map(of_kind(:map, depth, context), &"Map.take(#{&1}, [:count, :name, :other])"),
      map(of_kind(:map, depth, context), &"Map.delete(Map.put(#{&1}, :other, 1), :other)"),
      map(of_kind(:map, depth, context), &"Map.drop(#{&1}, [:other])"),
      map(of_kind(:map, depth, context), &"Map.new(Map.to_list(#{&1}))"),
      map(of_kind(:map, depth, context), &"Map.new(#{&1}, fn {key, value} -> {key, value} end)")
    ])
  end

  defp shape(:lib_fun, _kind, _depth, _context) do
    member_of([
      "(&round/1)",
      "(&max(&1, 0))",
      "(&Enum.sum([&1, 1]))",
      "(&String.length(Integer.to_string(&1)))"
    ])
  end

  # Calls into the library that fail for some values or for all: with something
  # of the wrong kind, with more than a call can make, or in the function that
  # they are given. They are for script/0 alone.

  # More than one call of the library works on, whatever the limits of the run
  # are: a function that is written in Elixir cannot pause in the middle.
  defp shape(:lib_too_much, _kind, _depth, _context),
    do: constant("String.reverse(String.duplicate(\"ab\", 100000))")

  defp shape(:lib_failing_int, _kind, depth, context) do
    one_of([
      constant("Enum.count(Enum.to_list(1..100000))"),
      constant("String.length(String.duplicate(\"ab\", 600000))"),
      constant("Enum.max([])"),
      map(any_kind(depth, context), &"Enum.sum(#{&1})"),
      map(any_kind(depth, context), &"Enum.count(#{&1})"),
      map(of_kind(:text, depth, context), &"String.to_integer(#{&1})"),
      map(of_kind(:int, depth, context), &"Enum.reduce(1..#{&1}, 0, fn q, sum -> sum + q end)"),
      map(of_kind(:int, depth, context), &"Enum.count(Enum.to_list(1..#{&1}))"),
      map(of_kind(:list, depth, context), &"Enum.reduce(#{&1}, fn q, sum -> sum + q end)"),
      map(any_kind(depth, context), &"Enum.reduce([1, 2], 0, #{&1})"),
      map(
        of_kind(:list, depth, context),
        &"Enum.reduce(#{&1}, 0, fn q, sum -> sum + q.count end)"
      )
    ])
  end

  defp shape(:lib_failing_text, _kind, depth, context) do
    one_of([
      map(any_kind(depth, context), &"String.upcase(#{&1})"),
      map(any_kind(depth, context), &"Enum.join(#{&1})"),
      map(any_kind(depth, context), &"to_string(#{&1})"),
      map(any_kind(depth, context), &"inspect(#{&1})"),
      map(of_kind(:text, depth, context), &"String.duplicate(#{&1}, 2000000)"),
      two(:text, :int, depth, context, &"String.duplicate(#{&1}, #{&2})"),
      two(:text, :int, depth, context, &"String.pad_leading(#{&1}, #{&2})"),
      two(
        :text,
        :text,
        depth,
        context,
        &"String.replace(#{&1}, \"\", String.duplicate(#{&2}, 5000))"
      ),
      map(of_kind(:pair, depth, context), &"Enum.join([#{&1}])"),
      map(
        of_kind(:text, depth, context),
        &"Enum.map_join(String.split(#{&1}, \"\"), fn q -> q <> 1 end)"
      )
    ])
  end

  defp shape(:lib_failing_list, _kind, depth, context) do
    one_of([
      constant("Enum.to_list(1..70000)"),
      constant("List.duplicate(0, 70000)"),
      constant("Enum.sort([1, \"a\"])"),
      map(any_kind(depth, context), &"Enum.map(#{&1}, fn q -> q end)"),
      map(any_kind(depth, context), &"Enum.reverse(#{&1})"),
      map(any_kind(depth, context), &"Enum.sort(#{&1})"),
      map(of_kind(:list, depth, context), &"Enum.map(#{&1}, fn q -> q.count end)"),
      map(of_kind(:list, depth, context), &"Enum.map(#{&1}, fn q -> raise(\"at \#{q}\") end)"),
      map(of_kind(:list, depth, context), &"Enum.sort(#{&1}, fn a, _b -> a end)"),
      map(of_kind(:list, depth, context), &"Enum.sort_by(#{&1}, fn q -> {q} end)"),
      two(:list, :int, depth, context, &"Enum.chunk_every(#{&1}, #{&2})"),
      two(:list, :int, depth, context, &"List.duplicate(#{&1}, #{&2})"),
      map(of_kind(:list, depth, context), &"Enum.flat_map(#{&1}, fn q -> q end)"),
      map(of_kind(:int, depth, context), &"Enum.map(1..#{&1}, fn q -> q end)")
    ])
  end

  defp shape(:lib_failing_map, _kind, depth, context) do
    one_of([
      constant("Map.new([1])"),
      map(of_kind(:map, depth, context), &"Map.put(#{&1}, [1], 1)"),
      map(of_kind(:map, depth, context), &"Map.update!(#{&1}, :missing, fn q -> q end)"),
      map(of_kind(:map, depth, context), &"%{count: 1, name: Map.fetch!(#{&1}, :missing)}"),
      map(any_kind(depth, context), &"Map.put(#{&1}, :count, 1)"),
      map(any_kind(depth, context), &"Map.merge(%{count: 1, name: \"a\"}, #{&1})"),
      map(of_kind(:list, depth, context), &"Enum.group_by(#{&1}, fn q -> [q] end)"),
      map(of_kind(:list, depth, context), &"Enum.frequencies([{1} | #{&1}])")
    ])
  end

  defp shape(:lib_failing_bool, _kind, depth, context) do
    one_of([
      map(any_kind(depth, context), &"Enum.member?(#{&1}, 1)"),
      map(any_kind(depth, context), &"String.contains?(\"abc\", #{&1})"),
      map(any_kind(depth, context), &"Enum.empty?(#{&1})"),
      map(any_kind(depth, context), &"Enum.all?([1, 2], #{&1})"),
      map(of_kind(:pair, depth, context), &"Enum.member?([nest(#{&1}, 30)], nest(#{&1}, 30))")
    ])
  end

  defp regex, do: member_of(@regexes)

  # A text and a pattern, put into a piece of script.
  defp searched(depth, context, format),
    do: map(fixed_list([regex(), of_kind(:text, depth, context)]), fn [r, t] -> format.(r, t) end)

  defp two(first, second, depth, context, format) do
    map(fixed_list([of_kind(first, depth, context), of_kind(second, depth, context)]), fn [a, b] ->
      format.(a, b)
    end)
  end

  # Two numbers of a generator, the lower one first.
  defp unless_text(true, condition, first, second),
    do: "(unless #{condition}, do: #{first}, else: #{second})"

  defp unless_text(false, condition, first, second),
    do: "(unless #{condition} do\n  #{first}\nelse\n  #{second}\nend)"

  defp ordered(generator) do
    map(fixed_list([generator, generator]), fn pair ->
      [low, high] = Enum.sort(pair)
      {low, high}
    end)
  end

  defp two_of(first, second, format) do
    map(fixed_list([first, second]), fn [a, b] -> format.(a, b) end)
  end

  defp three(first, second, third, depth, context, format) do
    map(
      fixed_list([
        of_kind(first, depth, context),
        of_kind(second, depth, context),
        of_kind(third, depth, context)
      ]),
      fn [a, b, c] -> format.(a, b, c) end
    )
  end

  # A value that "#{value}" has a text for. Elixir has none for a tuple or a map,
  # and takes a list for the numbers of characters.
  defp with_text(depth, %{sloppy: nil} = context),
    do: bind(member_of(@kinds_with_text), &exactly(&1, depth, context))

  defp with_text(depth, context), do: any_kind(depth, context)

  defp number_of(depth, context),
    do: bind(member_of([:int, :float]), &of_kind(&1, depth, context))

  defp numbers(depth, context, operator) do
    map(fixed_list([number_of(depth, context), number_of(depth, context)]), fn [a, b] ->
      "(#{a} #{operator} #{b})"
    end)
  end

  defp with_variable(context, kind, name),
    do: %{context | vars: Map.update(context.vars, kind, [name], &[name | &1])}

  # ------------------------------------------------------------ noise and damage

  defp pieces do
    ~w(def defp do end fn -> if else case cond with <- when = == === != !== < > <= >=
       + - * / <> ++ -- |> | || && ! and or not in \( \) [ ] { } %{ % << >> :: , . .. ...
       : ; & &1 ^ @ ~r/a/ ~s\(x\) ?a :ok :"quoted" "text" 'c' """ 1 1.5 0x1F 1_000
       1.0e10 x y f f\( x.y x.\( Foo Foo.bar nil true false _ __MODULE__ __ENV__ quote
       unquote try rescue catch after receive send spawn import require alias use
       defmodule defmacro raise throw exit apply for div rem) ++
      [
        "~w(a b)",
        "div(1, 0)",
        "loop(9, 9)",
        "@user",
        "@level",
        "@nothing",
        "@user = ",
        "now()",
        "keep(",
        "add(1, 2)",
        "gives(:pid)",
        "\"a\#{",
        "}\"",
        "\#{",
        "# comment",
        "\n",
        "\n\n",
        "\t",
        "\\",
        "\\\\",
        "\"\\x",
        "é",
        "→",
        "é = ",
        "import Foo",
        "import Alpha",
        "Alpha.loop(1, 2)",
        "&Foo.bar/1",
        "Beta.Gamma.",
        "defmodule Foo do",
        "99999999999999999999999999999999999999999999",
        "1.0e308 * 10",
        String.duplicate("(", 30),
        String.duplicate("x = ", 20),
        String.duplicate("a", 300)
      ]
  end

  defp damage([kind, at, length, piece], text) do
    size = byte_size(text)
    at = div(at * size, 1001)
    length = min(length, size - at)
    before = binary_part(text, 0, at)
    middle = binary_part(text, at, length)
    later = binary_part(text, at + length, size - at - length)

    case kind do
      :delete -> before <> later
      :insert -> before <> piece <> middle <> later
      :replace -> before <> piece <> later
      :repeat -> before <> middle <> middle <> later
      :cut -> before
    end
  end
end
