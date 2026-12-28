defmodule Ampule.Program do
  @moduledoc ~S"""
  A compiled script.

  `Ampule.compile/3` makes one. A program is immutable data, and any number of runs
  can use the same program at the same time.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{}, file: "sum.amp")
      iex> program.file
      "sum.amp"
      iex> byte_size(program.hash)
      32

  The hash says what a program does. It does not change when a script is laid out
  differently or gets a comment, and it does change with the meaning of the script:

      iex> {:ok, one} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {:ok, same} = Ampule.compile("1    +    2  # three", %Ampule.Dialect{})
      iex> {:ok, other} = Ampule.compile("1 + 3", %Ampule.Dialect{})
      iex> {one.hash == same.hash, one.hash == other.hash}
      {true, false}

  Two programs with one hash do the same, and they can still differ: in their dialect,
  in the name of their file, and in the places in the text that their reports show.
  The `:id` of a program covers all of it. `Ampule.Runner` keeps one copy of a
  program for all the runs of it, and knows the program by its `:id`:

      iex> {:ok, one} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {:ok, same} = Ampule.compile("1    +    2  # three", %Ampule.Dialect{})
      iex> {:ok, again} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> {one.hash == same.hash, one.id == same.id, one.id == again.id}
      {true, false, true}

  ## Storing a program

  A run can wait for weeks, and it finishes on the program it started with. A stored
  run names that program by its hash, so the host keeps the programs of its runs:
  `dump/1` turns one into a binary, and `load/3` turns the binary back.

  ## Blocks

  In a dialect with entries a script is made of blocks, and a run starts at one of
  them. `entries/1` lists the blocks of a program, as `Ampule.run/2` takes them:

      iex> dialect = %Ampule.Dialect{entries: [%{name: :route, key: {:name, {:text, 64}}, doc: nil}]}
      iex> source = ~S\"""
      ...> route "internal" do
      ...>   "ring the desk"
      ...> end
      ...>
      ...> route "support" do
      ...>   "wait in the queue"
      ...> end
      ...> \"""
      iex> {:ok, program} = Ampule.compile(source, dialect)
      iex> Ampule.Program.entries(program)
      [route: "internal", route: "support"]
      iex> {:done, "wait in the queue", _run} = Ampule.run(program, entry: {:route, "support"})

  A stored program does not depend on the text of its script being compiled again,
  which a later version of Ampule or of Elixir may do differently. It does not hold
  the dialect either. It keeps the names of what it uses, and `load/3` puts them
  together with the dialect as it is on that day. So a dialect can gain commands
  and effects while runs wait. A dialect that has lost something a program uses
  is told so when the program is loaded, with the list of what is missing.

      iex> dialect = %Ampule.Dialect{context: [price: :integer]}
      iex> {:ok, program} = Ampule.compile("@price * 2", dialect, file: "double.amp")
      iex> stored = Ampule.Program.dump(program)
      iex> {:ok, loaded} = Ampule.Program.load(stored, dialect)
      iex> {loaded.hash == program.hash, loaded.file}
      {true, "double.amp"}
      iex> {:done, 84, _run} = Ampule.run(loaded, context: %{price: 42})
      iex> Ampule.Program.load(stored, %Ampule.Dialect{})
      {:error, {:missing, [context: "price"]}}

  """

  alias Ampule.Compiler
  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Library
  alias Ampule.Limits
  alias Ampule.Modules
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Type
  alias Ampule.Verifier

  # The version of the form of the code, which is part of what the hash covers,
  # and of the form of a stored program.
  @format 1

  @magic "AMPP"

  @enforce_keys [:hash, :id, :dialect, :code, :debug, :needs]
  defstruct [
    :hash,
    :id,
    :dialect,
    :file,
    :code,
    :debug,
    :needs,
    modules: [],
    warnings: [],
    format: @format
  ]

  @typedoc "The code of a program. A host must not rely on what is inside."
  @opaque code ::
            {nodes :: tuple, functions :: tuple, library :: tuple, names :: map,
             tables :: {patterns :: tuple, commands :: tuple, effects :: tuple}}

  @typedoc "What error reports need: places in the text and names. A host must not rely on what is inside."
  @opaque debug :: map

  @typedoc ~S"""
  What a program uses of its dialect: the features of the language whose constructs
  are in it, the modules of the library that it calls, the commands and the effects
  that it calls, each with the number of arguments of a call, the names of the
  context that it reads, the structs that it names, each with the fields that
  it names of it and whether it builds or changes one, the events that it has a
  handler for, and the entries that it has a block of, each with whether those
  blocks have a key.

  A program runs in any dialect that has all of these.
  """
  @type needs :: %{
          features: [Dialect.feature()],
          library: [String.t()],
          commands: [{String.t(), non_neg_integer}],
          effects: [{String.t(), non_neg_integer}],
          context: [String.t()],
          structs: [{String.t(), [String.t()], boolean}],
          events: [String.t()],
          entries: [{String.t(), boolean}]
        }

  @typedoc ~S"""
  Something that a stored program uses and the dialect does not have: a feature of
  the language, a module of the library, a command or an effect with the number of
  arguments of a call, a name of the context, a struct, a field of a struct that a
  script can read, the leave to build a struct, an event, an entry whose blocks
  are written without a key or with keys of its type as the program has them, or,
  in a dialect whose scripts cannot make up atoms, an atom.
  """
  @type missing ::
          {:feature, Dialect.feature()}
          | {:library, String.t()}
          | {:command, String.t(), non_neg_integer}
          | {:effect, String.t(), non_neg_integer}
          | {:context, String.t()}
          | {:struct, String.t()}
          | {:field, String.t(), String.t()}
          | {:build, String.t()}
          | {:event, String.t()}
          | {:entry, String.t()}
          | {:atom, String.t()}

  @typedoc ~S"""
  Why `load/3` refuses a binary.

  - `:not_a_program`: it is not what `dump/1` makes.
  - `{:format, version}`: it was written in a version of the form that this version of
    Ampule does not read.
  - `{:damaged, why}`: what is inside is not a program. The text says what is wrong,
    for the host developer.
  - `:library`: the functions of the library that the program brings along are not
    the ones that this version of Ampule compiles. Another version of Ampule wrote
    the binary, or somebody changed it. The script has to be compiled again.
  - `{:missing, list}`: the program uses things that the dialect does not have.
  """
  @type load_error ::
          :not_a_program
          | {:format, non_neg_integer}
          | {:damaged, String.t()}
          | :library
          | {:missing, [missing, ...]}

  @typedoc ~S"""
  A script module as a program was built from it: its name, the name that the loader
  gave for its file, or `nil`, and the SHA-256 digest of its text.

  A program holds the code of its modules, and a run of it never asks for a module
  again. The digest is there for the host: a module whose text has another digest
  today has been edited since, and the scripts that were built from it can be
  compiled again.
  """
  @type module_version :: %{name: String.t(), file: String.t() | nil, digest: <<_::256>>}

  @typedoc ~S"""
  A compiled script.

  - `:hash`: the identity of the program, 32 bytes. It covers what the program does,
    and neither the places in the text nor the names of variables and functions.
  - `:id`: 32 bytes that cover all of the program: what it does, its dialect, and the
    names and the places in the text that its reports show. Two programs with one
    `:id` are the same in everything.
  - `:dialect`: the dialect the script was compiled for. Its limits are the limits of
    the runs of this program, unless a run is given others.
  - `:file`: the name that diagnostics and reports show for the script.
  - `:code` and `:debug`: the compiled script and what error reports need.
  - `:modules`: the script modules that the program was built from, in the order in
    which they were fetched, see `t:module_version/0`.
  - `:needs`: what the program uses of its dialect, see `t:needs/0`.
  - `:warnings`: findings that did not stop the compilation. Always empty for now.
  - `:format`: the version of the form of this struct.
  """
  @type t :: %__MODULE__{
          hash: <<_::256>>,
          id: <<_::256>>,
          dialect: Dialect.t(),
          file: String.t() | nil,
          code: code,
          debug: debug,
          modules: [module_version],
          needs: needs,
          warnings: [Diagnostic.t()],
          format: pos_integer
        }

  # The code and the debug information are opaque, so only this module makes a
  # program and takes one apart. The rest of the library goes through the three
  # functions below.

  @doc false
  @spec new(Dialect.t(), String.t() | nil, tuple, map, [module_version]) :: t
  def new(%Dialect{} = dialect, file, code, debug, modules \\ [])
      when is_tuple(code) and is_map(debug) and is_list(modules) do
    # The compiler gives the code with every atom of the script as its name, and
    # every command as its name. That is what the hash covers, so a program is the
    # same program in every dialect that has what it uses. What runs has each
    # name in its form for this dialect.
    linked =
      Compiler.link(code, Dialect.shared(dialect), Dialect.calls(dialect), Dialect.asks(dialect))

    hash = hash(code)

    %__MODULE__{
      hash: hash,
      id: id(hash, dialect, file, debug, modules),
      dialect: dialect,
      file: file,
      code: linked,
      debug: debug,
      modules: modules,
      needs: needs(code)
    }
  end

  # The name that the code has for the function behind the operator =~.
  @matches "Regex.matches/2"

  # What the code uses of a dialect, read off the code as the compiler gives it.
  #
  # The features and the modules of the library are those that the code of the
  # script uses. The functions of the library that a program brings along are
  # code of Ampule's own: they are written with every feature, whatever the
  # dialect has. A script module is made of functions, so its functions are no
  # use of def: what a program with modules needs is import.
  #
  # A name that the code has many times is listed once. The doubles are taken
  # out by sorting, here and in what follows, and not with a map: whoever wrote
  # a stored program chose its names, and names can be made that a map cannot
  # tell apart by their hash, so that it compares each of them with all others.
  defp needs({nodes, functions, layout}) do
    {script_nodes, script_functions, names, blocks, handlers, modules} = layout
    all = Tuple.to_list(nodes)
    nodes = Enum.take(all, script_nodes)
    functions = functions |> Tuple.to_list() |> Enum.take(script_functions)
    made = :lists.usort(for {:fn, index, _arity, _kept} <- nodes, do: index)
    clauses = clauses(nodes, functions)

    patterns =
      for({:match, pattern, _value} <- nodes, do: pattern) ++
        for {patterns, _guard, _body} <- clauses, pattern <- List.wrap(patterns), do: pattern

    in_guards =
      Enum.reduce(clauses, [], fn {_patterns, guard, _body}, found -> read_by(guard, found) end)

    called = library_calls(nodes, script_functions, List.to_tuple(names))

    %{
      features:
        features(nodes, patterns, %{
          fn: made != [],
          def: defined?(nodes, made, layout),
          import: modules != [],
          regex: regex?(nodes, called)
        }),
      library: modules(called),
      commands: called(all, :command),
      effects: called(all, :effect),
      context: :lists.usort(for({:context, name} <- all, do: name) ++ in_guards),
      structs: structs(nodes, patterns, for({_patterns, guard, _body} <- clauses, do: guard)),
      events: Enum.sort(for {event, _index} <- handlers, do: event),
      entries: :lists.usort(for {name, key, _index} <- blocks, do: {name, key != nil})
    }
  end

  # Whether the script has a function of def. Function 0 is the main flow. The
  # others are those of def and of fn, the blocks, the handlers and the
  # functions of the modules. They are told apart by their numbers. A function
  # of fn is one that a function value names and no call does: a script calls
  # it through the value. Counting the functions and taking the others off is
  # not enough for a stored program, where a function value can name a
  # function of def, or a function of a module, which was then taken off twice.
  defp defined?(nodes, made, {_nodes, script_functions, _names, blocks, handlers, modules}) do
    starts =
      [0] ++
        for({_name, _key, index} <- blocks, do: index) ++
        for({_event, index} <- handlers, do: index)

    in_modules = for {first, size} <- modules, index <- first..(first + size - 1)//1, do: index

    named =
      for {:call, index, _arguments, _tail?} <- nodes, index < script_functions, do: index

    of_fn = :ordsets.subtract(made, :lists.usort(named))

    defined =
      :ordsets.subtract(
        :lists.seq(0, script_functions - 1),
        :lists.usort(starts ++ in_modules ++ of_fn)
      )

    defined != []
  end

  # The module Regex and the operator =~, which is a function of that module,
  # work on what ~r writes, so they are a use of the same feature.
  defp regex?(nodes, called) do
    Enum.any?(nodes, &match?({:regex, _source, _modifiers}, &1)) or
      Enum.any?(called, &String.starts_with?(&1, "Regex."))
  end

  # The features that the code of the script uses, in the order of the list of
  # all of them. A cond is made of ifs, and of the node that ends the run when
  # none of its conditions is true, which nothing else makes.
  defp features(nodes, patterns, functions) do
    for {feature, true} <- [
          if:
            Enum.any?(nodes, fn node ->
              match?({:if, _condition, _then, _otherwise}, node) or
                node == {:fail, :no_cond_clause}
            end),
          case: Enum.any?(nodes, &match?({:case, _subject, _clauses}, &1)),
          with: Enum.any?(nodes, &match?({:with, _steps, _body, _clauses}, &1)),
          fn: functions.fn,
          def: functions.def,
          import: functions.import,
          raise: Enum.any?(nodes, &match?({:op1, :raise, _text}, &1)),
          regex: functions.regex,
          bits:
            Enum.any?(nodes, &match?({:bits, _nodes, _segments}, &1)) or
              Enum.any?(patterns, &bits?/1)
        ],
        do: feature
  end

  # The structs that the code names, each with the fields that it names of it
  # and whether it builds or changes one. A field that is read with value.name
  # is not among them: what the value is shows only when the script runs.
  defp structs(nodes, patterns, guards) do
    built =
      for {kind, _ids, {name, fields}} <- nodes,
          kind in [:struct, :restruct],
          do: {name, fields, true}

    tested = for {:op1, {:is_struct, name}, _operand} <- nodes, do: {name, [], false}

    in_patterns = Enum.reduce(patterns, [], &matched/2)
    in_guards = Enum.reduce(guards, [], &guarded/2)

    # The uses of one struct stand next to each other once they are sorted.
    (built ++ tested ++ in_patterns ++ in_guards)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map(fn [{name, _fields, _builds?} | _more] = uses ->
      fields = uses |> Enum.flat_map(&elem(&1, 1)) |> :lists.usort()
      {name, fields, Enum.any?(uses, &elem(&1, 2))}
    end)
  end

  # The structs that a pattern names, before those that were found. What is
  # found is put in front of one list, here and in what follows: a script can
  # write a pattern or a guard of very many parts, and joining lists on the way
  # back would copy them once for every part.
  defp matched({:pstruct, name, pairs}, found) do
    found = [{name, Enum.map(pairs, &elem(&1, 0)), false} | found]
    Enum.reduce(pairs, found, fn {_field, pattern}, found -> matched(pattern, found) end)
  end

  defp matched({:ptuple, _size, patterns}, found), do: Enum.reduce(patterns, found, &matched/2)
  defp matched({:plist, patterns, nil}, found), do: Enum.reduce(patterns, found, &matched/2)

  defp matched({:plist, patterns, tail}, found),
    do: Enum.reduce([tail | patterns], found, &matched/2)

  defp matched({:pmap, pairs}, found),
    do: Enum.reduce(pairs, found, fn {_key, pattern}, found -> matched(pattern, found) end)

  defp matched({:pprefix, _text, rest}, found), do: matched(rest, found)
  defp matched({:pboth, one, other}, found), do: matched(other, matched(one, found))
  defp matched(_other, found), do: found

  # The structs that a guard names, before those that were found.
  defp guarded({:op1, {:is_struct, name}, operand}, found),
    do: guarded(operand, [{name, [], false} | found])

  defp guarded({:op1, _operator, operand}, found), do: guarded(operand, found)
  defp guarded({:field, operand, _name}, found), do: guarded(operand, found)

  defp guarded({kind, parts}, found) when kind in [:tuple, :list, :range] and is_list(parts),
    do: Enum.reduce(parts, found, &guarded/2)

  defp guarded({:op2, _operator, left, right}, found), do: guarded(right, guarded(left, found))

  defp guarded({kind, left, right}, found) when kind in [:and, :or, :when],
    do: guarded(right, guarded(left, found))

  defp guarded(_other, found), do: found

  # The functions of the library that the code of the script calls, by the
  # names that the code has for them.
  defp library_calls(nodes, script_functions, names) do
    Enum.flat_map(nodes, fn
      {:lib, name, _arguments} ->
        [name]

      {:call, function, _arguments, _tail?} when function >= script_functions ->
        [elem(names, function - script_functions)]

      _other ->
        []
    end)
  end

  # The modules of those functions. The functions without a module are not in
  # a module that a dialect could leave out, and neither is the function behind
  # the operator =~, which a script cannot name.
  defp modules(called) do
    modules =
      for name <- called,
          name != @matches,
          [module, _function] <- [String.split(name, ".", parts: 2)],
          module != "Kernel",
          uniq: true,
          do: module

    Enum.sort(modules)
  end

  # The clauses of a program: those of case, the steps and the else of with, and
  # the clauses of its functions. Each is {pattern or patterns, guard, body}.
  defp clauses(nodes, functions) do
    in_nodes =
      Enum.flat_map(nodes, fn
        {:case, _subject, clauses} -> clauses
        {:with, steps, _body, clauses} -> Tuple.to_list(steps) ++ (clauses || [])
        _other -> []
      end)

    in_nodes ++ for {_arity, clauses} <- functions, clause <- clauses, do: clause
  end

  # Whether a pattern has <<...>> in it.
  defp bits?({:pbits, _segments}), do: true
  defp bits?({:ptuple, _size, patterns}), do: Enum.any?(patterns, &bits?/1)
  defp bits?({:plist, patterns, tail}), do: Enum.any?(patterns, &bits?/1) or bits?(tail)
  defp bits?({:pmap, pairs}), do: Enum.any?(pairs, fn {_key, pattern} -> bits?(pattern) end)
  defp bits?({:pstruct, _name, pairs}), do: bits?({:pmap, pairs})
  defp bits?({:pprefix, _text, rest}), do: bits?(rest)
  defp bits?({:pboth, one, other}), do: bits?(one) or bits?(other)
  defp bits?(_other), do: false

  # The names of the context that a guard reads, before those that were found.
  defp read_by({:context, name}, found), do: [name | found]

  defp read_by({kind, parts}, found) when kind in [:tuple, :list, :range] and is_list(parts),
    do: Enum.reduce(parts, found, &read_by/2)

  defp read_by({:op1, _operator, operand}, found), do: read_by(operand, found)
  defp read_by({:field, operand, _name}, found), do: read_by(operand, found)
  defp read_by({:op2, _operator, left, right}, found), do: read_by(right, read_by(left, found))

  defp read_by({kind, left, right}, found) when kind in [:and, :or, :when],
    do: read_by(right, read_by(left, found))

  defp read_by(_other, found), do: found

  defp called(nodes, kind),
    do: :lists.usort(for {^kind, name, arguments} <- nodes, do: {name, length(arguments)})

  # Before it is linked, the code holds tuples, lists, numbers, text and a fixed
  # set of atoms, and no maps, so its external form is the same wherever it is made.
  defp hash(code),
    do: :crypto.hash(:sha256, :erlang.term_to_binary({@format, code}, minor_version: 2))

  # The code as it runs follows from the hash and the dialect, so these parts are
  # all of a program. The debug information is most of what is read here: this
  # took 1.7 µs for a script of 13 lines and 0.6 ms for one of 3,000 functions, 1.5%
  # of what compiling them took, and 12 µs more for a dialect of 30 declarations.
  defp id(hash, dialect, file, debug, modules) do
    parts = {@format, hash, dialect, file, debug, modules}
    :crypto.hash(:sha256, :erlang.term_to_binary(parts, [:deterministic, minor_version: 2]))
  end

  @doc ~S"""
  Turns a program into a binary, which `load/3` turns back into the program.

  The binary holds the compiled script and what error reports need, with the code of
  the script modules that the script was built from, and it starts with the hash of
  the program. It does not hold the dialect or the limits.

  ## Examples

      iex> {:ok, program} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> stored = Ampule.Program.dump(program)
      iex> binary_part(stored, 5, 32) == program.hash
      true

  """
  @spec dump(t) :: binary
  def dump(%__MODULE__{hash: hash} = program) do
    code = Compiler.unlink(program.code)
    # The names are put back exactly, so this is the code that the hash was made of.
    ^hash = hash(code)
    modules = for module <- program.modules, do: {module.name, module.file, module.digest}

    body =
      :erlang.term_to_binary({program.file, code, program.debug, modules}, minor_version: 2)

    <<@magic, @format, hash::binary, body::binary>>
  end

  @doc ~S"""
  Turns a binary that `dump/1` made back into a program, for a dialect.

  The program has the same hash as the one that was stored, so the stored runs of that
  one go on with it. Its limits are those of the dialect, or those given here, as
  for `Ampule.compile/3`.

  **Loading is a border,** as it is for a stored run. Whatever the binary holds,
  `load/3` does not raise and makes no atom, and a refusal does not tell which atoms
  the VM has: the name of an atom that no stored program holds is refused with the
  same words whether the VM knows it or not. The code is checked in full before it is
  used: it is code that the compiler could have made, with no function and no
  expression larger than a script within the limit `:source_bytes` can write it, and
  it is the code that its hash was made of. Then what it uses is looked up in the
  dialect: the features of the language, the commands and the effects, the names of
  the context, the structs with their fields, and its atoms in a dialect whose scripts
  cannot make up atoms.

  ## Options

  - `:limits`: limits that differ from those of the dialect, as for `Ampule.Limits.new/1`.

  ## Examples

      iex> {:ok, program} = Ampule.compile("if true, do: :yes", %Ampule.Dialect{})
      iex> stored = Ampule.Program.dump(program)
      iex> {:ok, loaded} = Ampule.Program.load(stored, %Ampule.Dialect{})
      iex> loaded.hash == program.hash
      true
      iex> Ampule.Program.load(stored, %Ampule.Dialect{features: []})
      {:error, {:missing, [feature: :if]}}
      iex> Ampule.Program.load("something else", %Ampule.Dialect{})
      {:error, :not_a_program}

  """
  @spec load(binary, module | Dialect.t(), keyword) :: {:ok, t} | {:error, load_error}
  def load(binary, dialect, opts \\ []) when is_binary(binary) and is_list(opts) do
    opts = Keyword.validate!(opts, limits: [])
    dialect = Dialect.fetch!(dialect)
    dialect = %{dialect | limits: Limits.merge(dialect.limits, opts[:limits])}

    case binary do
      <<@magic, @format, hash::binary-size(32), body::binary>> -> read(body, hash, dialect)
      <<@magic, format, _rest::binary>> when format != @format -> {:error, {:format, format}}
      _other -> {:error, :not_a_program}
    end
  end

  # A stored program never makes load/3 raise: whatever fails in here in a way
  # that nobody thought of is a refusal as well.
  defp read(body, hash, dialect) do
    with {:ok, {file, code, debug, modules}} <- decode(body),
         :ok <- verified(code, debug, hash, dialect.limits),
         {:ok, modules} <- versions(modules, code),
         :ok <- own(code, debug),
         :ok <- complete(code, dialect) do
      {:ok, new(dialect, file, code, debug, modules)}
    end
  rescue
    _exception -> {:error, {:damaged, "it is not a program that Ampule wrote"}}
  catch
    _kind, _reason -> {:error, {:damaged, "it is not a program that Ampule wrote"}}
  end

  # The verifier reads the binary: see Ampule.Verifier.decode/1 for why.
  defp decode(body) do
    case Verifier.decode(body) do
      {:ok, {file, code, debug, modules}} ->
        if file?(file),
          do: {:ok, {file, code, debug, modules}},
          else: {:error, {:damaged, "the name of its file is not text"}}

      {:ok, _other} ->
        {:error, {:damaged, "it is not a program"}}

      {:error, why} ->
        {:error, {:damaged, why}}
    end
  end

  # The name of the file stands in every report, so it is text without a
  # character that does something to a terminal or to a log.
  # Ampule.Report.control?/1 says which characters those are.
  defp file?(nil), do: true
  defp file?(file) when is_binary(file) and byte_size(file) <= 4096, do: Report.plain?(file)

  defp file?(_other), do: false

  # The modules that the program was built from, one for every module that its
  # code has functions of. The code has passed the verifier.
  defp versions(modules, {_nodes, _functions, layout}) when is_list(modules) do
    versions =
      for {name, file, <<_::256>> = digest} <- modules,
          Modules.name?(name) and file?(file),
          do: %{name: name, file: file, digest: digest}

    names = Enum.map(versions, & &1.name)

    if length(versions) == length(modules) and length(modules) == length(elem(layout, 5)) and
         names == Enum.uniq(names),
       do: {:ok, versions},
       else: {:error, {:damaged, "its script modules are not those of its code"}}
  end

  defp versions(_other, _code),
    do: {:error, {:damaged, "its script modules are not those of its code"}}

  defp verified(code, debug, hash, limits) do
    case Verifier.check(code, debug, limits) do
      :ok ->
        if hash(code) == hash,
          do: :ok,
          else: {:error, {:damaged, "its code is not the code that its hash was made of"}}

      {:error, why} ->
        {:error, {:damaged, why}}
    end
  end

  # The function behind the operator =~, which a script calls without naming it.
  @matching {"Regex", "matches", 2}

  # What stands behind the code of the script is the code that this version of
  # Ampule compiles for the functions of the library that the script calls.
  #
  # That code is written with every feature of the language, reads nothing of a
  # dialect and calls functions that count on what it hands them, so nothing of
  # it is looked up in the dialect. Whoever wrote the binary chose where the
  # code of the script ends, and with it what is not looked up. So the rest has
  # to be the code of Ampule, and the compiler is asked for it: the functions
  # that the script calls come first, in the order of their numbers, and
  # behind them those that they call. The code has passed the verifier, so the
  # code of the script names nothing else of what stands behind it.
  #
  # The two are compared with ===. For == the whole number 0 and the float 0.0
  # are the same, so a stored program could bring the code of the library with
  # a float where Ampule has a whole number: 34 of the 1,245 whole numbers
  # behind a script of 30 calls could be changed in that way.
  defp own({nodes, functions, layout}, debug) do
    {script_nodes, script_functions, names, _blocks, _handlers, _modules} = layout
    {script, behind} = nodes |> Tuple.to_list() |> Enum.split(script_nodes)

    called =
      for {:call, function, _arguments, _tail?} <- script,
          function >= script_functions,
          uniq: true,
          do: function

    count = length(called)
    keys = names |> Enum.take(count) |> Enum.map(&Library.written/1)

    with true <-
           Enum.sort(called) === Enum.to_list(script_functions..(script_functions + count - 1)//1),
         true <- Enum.all?(keys, &called?/1),
         brought = Compiler.brought(keys, script_nodes, script_functions),
         true <- brought.nodes === behind,
         true <- brought.functions === functions |> Tuple.to_list() |> Enum.drop(script_functions),
         true <- brought.labels === names,
         true <- reported?(brought, debug, script_nodes, script_functions) do
      :ok
    else
      false -> {:error, :library}
    end
  end

  # A function of the library that the code of a script can call.
  defp called?({module, name, arity} = key),
    do: key == @matching or Library.lookup(module, name, arity) == :script

  defp called?(nil), do: false

  # What error reports need of the code behind the script is what the compiler
  # gives for it as well.
  defp reported?(brought, debug, script_nodes, script_functions) do
    behind = fn name, from -> debug |> Map.fetch!(name) |> Tuple.to_list() |> Enum.drop(from) end

    brought.places === behind.(:places, script_nodes) and
      brought.owners === behind.(:owners, script_nodes) and
      brought.labels === behind.(:labels, script_functions) and
      brought.spaces === behind.(:spaces, script_functions) and
      brought.units === behind.(:units, script_functions) and
      brought.slots ===
        Map.filter(debug.slots, fn {space, _names} -> space >= script_functions end)
  end

  # What the code uses must be in the dialect as it is now.
  defp complete(code, dialect) do
    needs = needs(code)
    commands = Dialect.calls(dialect)
    effects = Dialect.asks(dialect)
    context = Map.new(dialect.context, fn {name, _type} -> {Atom.to_string(name), true} end)

    missing =
      for(feature <- needs.features, feature not in dialect.features, do: {:feature, feature}) ++
        for(
          module <- needs.library,
          dialect.library != :all and module not in dialect.library,
          do: {:library, module}
        ) ++
        for(
          {name, arity} <- needs.commands,
          not is_map_key(commands, {name, arity}),
          do: {:command, name, arity}
        ) ++
        for(
          {name, arity} <- needs.effects,
          not is_map_key(effects, {name, arity}),
          do: {:effect, name, arity}
        ) ++
        for(name <- needs.context, not is_map_key(context, name), do: {:context, name}) ++
        without(needs.structs, dialect) ++
        starts(needs, elem(elem(code, 2), 3), dialect) ++
        undeclared(code, dialect)

    if missing == [], do: :ok, else: {:error, {:missing, missing}}
  end

  # What the code names of structs that the dialect does not have: a struct, a
  # field that a script can read, or the leave to build one.
  defp without(structs, dialect) do
    exposed = Map.new(dialect.structs, &{&1.name, &1})

    Enum.flat_map(structs, fn {name, fields, builds?} ->
      case exposed do
        %{^name => entry} -> lacking(entry, name, fields, builds?)
        _none -> [{:struct, name}]
      end
    end)
  end

  defp lacking(%{readable: readable, build: build}, name, fields, builds?) do
    readable = Enum.map(readable, &Atom.to_string/1)

    for(field <- fields, field not in readable, do: {:field, name, field}) ++
      if(builds? and not build, do: [{:build, name}], else: [])
  end

  # The events that the code has a handler for and the entries that it has a
  # block of, which the dialect does not have. An entry is the same entry when
  # its blocks have no key in both, or a key of the type that the dialect
  # declares for it.
  defp starts(needs, blocks, dialect) do
    events = Dialect.events(dialect)
    entries = Dialect.entries(dialect)
    names = Dialect.names(dialect)

    strangers =
      for {name, key, _index} <- blocks,
          not block?(Map.fetch(entries, name), key, names),
          do: {:entry, name}

    for(event <- needs.events, not is_map_key(events, event), do: {:event, event}) ++
      :lists.usort(strangers)
  end

  defp block?({:ok, nil}, key, _names), do: key == nil
  defp block?({:ok, _type}, nil, _names), do: false
  defp block?({:ok, type}, {:atom, name}, names), do: Type.check(type, atom(name, names))
  defp block?({:ok, type}, key, _names), do: Type.check(type, key)
  defp block?(:error, _key, _names), do: false

  # An atom of the code as a value: an atom of the vocabulary, or a script atom.
  defp atom(name, names) do
    case names do
      %{^name => known} -> known
      _script_atom -> %Symbol{name: name}
    end
  end

  # The atoms of the code that a dialect with declared atoms does not have.
  defp undeclared(code, %{atoms: :declared} = dialect) do
    names = Dialect.names(dialect)
    for name <- Verifier.atoms(code), not is_map_key(names, name), do: {:atom, name}
  end

  defp undeclared(_code, _dialect), do: []

  @doc ~S"""
  The blocks of a program, in the order in which the script has them, as the option
  `:entry` of `Ampule.run/2` takes them: `{name, key}` for a block with a key, and the
  name alone for a block without one.

  A key that is an atom is an atom of the vocabulary of the dialect, or an
  `Ampule.Symbol` for a name that the vocabulary does not have. A program of a dialect
  without entries has no blocks.

  ## Examples

      iex> dialect = %Ampule.Dialect{
      ...>   entries: [
      ...>     %{name: :main, key: nil, doc: nil},
      ...>     %{name: :step, key: {:number, {:integer, 1, 9}}, doc: nil}
      ...>   ]
      ...> }
      iex> source = "step 1 do\n  :one\nend\n\nmain do\n  :start\nend"
      iex> {:ok, program} = Ampule.compile(source, dialect)
      iex> Ampule.Program.entries(program)
      [{:step, 1}, :main]
      iex> {:ok, plain} = Ampule.compile("1 + 2", %Ampule.Dialect{})
      iex> Ampule.Program.entries(plain)
      []

  """
  @spec entries(t) :: [atom | {atom, String.t() | integer | atom | Ampule.Symbol.t()}]
  def entries(%__MODULE__{code: {_nodes, _functions, layout, shared, _tables}, dialect: dialect}) do
    blocks = elem(layout, 3)
    known = Map.new(dialect.entries, &{Atom.to_string(&1.name), &1.name})

    for {name, key, _index} <- blocks do
      case key do
        nil ->
          Map.fetch!(known, name)

        {:atom, atom} ->
          {Map.fetch!(known, name), Map.get(shared, atom, %Ampule.Symbol{name: atom})}

        key ->
          {Map.fetch!(known, name), key}
      end
    end
  end

  @doc false
  # The function that a run starts at: the main flow for nil, or the block that
  # the host names as entries/1 lists it. Gives :error for a block that the
  # program does not have.
  @spec start(t, term) :: {:ok, non_neg_integer} | :error
  def start(%__MODULE__{code: {_nodes, _functions, layout, _shared, _tables}}, entry) do
    blocks = elem(layout, 3)

    wanted =
      case entry do
        {name, key} when is_atom(name) -> {Atom.to_string(name), stored_key(key)}
        name when is_atom(name) and not is_nil(name) -> {Atom.to_string(name), nil}
        _other -> nil
      end

    case Enum.find(blocks, fn {name, key, _index} -> {name, key} == wanted end) do
      {_name, _key, index} when wanted != nil -> {:ok, index}
      _none -> :error
    end
  end

  # A key as the code holds it.
  defp stored_key(%Ampule.Symbol{name: name}), do: {:atom, name}
  defp stored_key(key) when is_atom(key) and not is_nil(key), do: {:atom, Atom.to_string(key)}
  defp stored_key(key), do: key

  @doc false
  # The function that handles an event, by the name of the event, or nil.
  @spec handler(t, String.t()) :: non_neg_integer | nil
  def handler(%__MODULE__{code: {_nodes, _functions, layout, _shared, _tables}}, event)
      when is_binary(event) do
    case layout |> elem(4) |> List.keyfind(event, 0) do
      {_event, index} -> index
      nil -> nil
    end
  end

  @doc false
  @spec code(t) ::
          {nodes :: tuple, functions :: tuple, library :: tuple, names :: map, tables :: tuple}
  def code(%__MODULE__{code: code}), do: code

  @doc false
  # What a run needs to make the request of the effect that is called at a
  # node: the node has the number of the effect in the effects of the program.
  @spec effect(t, non_neg_integer) :: tuple
  def effect(%__MODULE__{code: {nodes, _functions, _library, _shared, tables}}, id) do
    {:effect, number, _arguments} = elem(nodes, id)
    tables |> elem(2) |> elem(number)
  end

  @doc false
  # The program without its code: what it is known by, its dialect and what the
  # dialect shares. A runner holds this for a run that cannot start because its
  # program is too large to hand over, and nothing runs it.
  @spec without_code(t) :: t
  def without_code(%__MODULE__{code: {_nodes, _functions, _layout, shared, _tables}} = program),
    do: %{program | code: {{}, {}, {0, 0, [], [], [], []}, shared, {{}, {}, {}}}, debug: %{}}

  @doc false
  @spec debug(t) :: map
  def debug(%__MODULE__{debug: debug}), do: debug

  @doc false
  # The texts that the program was built from, in the order of their numbers:
  # the script, and then its modules. Each is the name of its file and the name
  # of its module, which is nil for the script.
  @spec texts(t) :: tuple
  def texts(%__MODULE__{file: file, modules: modules}),
    do: List.to_tuple([{file, nil} | for(module <- modules, do: {module.file, module.name})])
end
