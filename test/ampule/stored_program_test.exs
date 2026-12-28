defmodule Ampule.StoredProgramTest do
  @moduledoc false
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Test.Blocks
  alias Ampule.Test.Colliding
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox
  alias Ampule.Verifier

  @context Toolbox.context()

  @rich ~S"""
  def total(list, sum) do
    case list do
      [] -> sum
      [first | rest] -> total(rest, sum + first)
    end
  end

  def label_of(%{name: name, age: age} = user, "pre" <> _rest, [_one, :two | _more], {_, _}, 5, -1.5, nil) do
    label = if user.age >= 18 and not (name == ""), do: "adult", else: "minor"
    "#{name} (#{label}) #{-age}"
  end

  scale = 3
  triple = fn n -> n * scale end
  user = %{name: ask("name?"), age: pick(20, 40)}
  older = %{user | age: user.age + 1}
  numbers = [triple.(1), add(2, 3) | [total([4, 5, 6], 0)]]
  {first, _rest} = both = {numbers, :gold}
  flag = @level > 2 or false
  key = "k"
  {^scale, _} = {3, 0}
  %{^key => _, 1 => one, nil: _, bronze: _} = %{"k" => 1, 1 => 2, nil: 3, bronze: true}
  notify(@user, label_of(older, "prefix", [1, :two], {older.age, 0}, 5, -1.5, nil))
  review(%{numbers: first, flag: flag, half: half(3.0), both: both, one: one, atoms: [:nil, :true, :false, :silver, :"two words"]})
  """

  # A stored program without what it starts with, and one with other content,
  # as somebody could make it who can write where the host keeps its programs.
  # The hash is no secret: whoever changes the code can make the hash anew.
  defp content(<<"AMPP", 1, _hash::binary-size(32), body::binary>>),
    do: :erlang.binary_to_term(body)

  defp stored({_file, code, _debug, _modules} = content, hash \\ nil) do
    hash = hash || :crypto.hash(:sha256, :erlang.term_to_binary({1, code}, minor_version: 2))
    <<"AMPP", 1, hash::binary, :erlang.term_to_binary(content, minor_version: 2)::binary>>
  end

  # Changes the code of a stored program, and gives it the hash of the new code.
  defp forge(binary, change) do
    {file, code, debug, modules} = content(binary)
    stored({file, change.(code), debug, modules})
  end

  # A stored program with a name where the atom :a_name_in_this_place stands.
  # The name is written into the binary by hand, as a stranger writes it: it
  # need not be an atom of the VM. The hash is not looked at before the atoms.
  defp named(content, name) do
    place = Atom.to_string(:a_name_in_this_place)
    body = :erlang.term_to_binary(content, minor_version: 2)
    [before, rest] = :binary.split(body, <<119, byte_size(place), place::binary>>)
    <<"AMPP", 1, 0::256, before::binary, 119, byte_size(name), name::binary, rest::binary>>
  end

  # A term once for every whole number in it, with that number as a float.
  defp floats(term) when is_integer(term), do: [term * 1.0]

  defp floats(term) when is_tuple(term),
    do: term |> Tuple.to_list() |> floats() |> Enum.map(&List.to_tuple/1)

  defp floats([head | tail]),
    do:
      for(head <- floats(head), do: [head | tail]) ++ for(tail <- floats(tail), do: [head | tail])

  defp floats(_other), do: []

  defp node_at({nodes, _functions, _main}, kind),
    do: Enum.find_index(Tuple.to_list(nodes), &(elem(&1, 0) == kind))

  # The code with another node in the place of the first one of a kind.
  defp with_node({nodes, functions, main} = code, kind, change) do
    at = node_at(code, kind) || flunk("the program has no node #{inspect(kind)}")
    {put_elem(nodes, at, change.(elem(nodes, at))), functions, main}
  end

  describe "what a program needs" do
    test "is read off its code" do
      program = compile!(@rich, dialect: Toolbox)

      assert program.needs == %{
               features: [:if, :case, :fn, :def],
               library: [],
               commands: [{"add", 2}, {"half", 1}],
               effects: [{"ask", 1}, {"notify", 2}, {"pick", 2}, {"review", 1}],
               context: ["level", "user"],
               structs: [],
               events: [],
               entries: []
             }
    end

    test "is nothing for a script that uses nothing" do
      assert compile!(~S|x = 1 + 2; {x, [x], "#{x}"}|).needs ==
               %{
                 features: [],
                 library: [],
                 commands: [],
                 effects: [],
                 context: [],
                 structs: [],
                 events: [],
                 entries: []
               }

      assert compile!("f = fn -> 1 end\nf.()").needs.features == [:fn]
      assert compile!("def f(), do: 1\nf()").needs.features == [:def]
      assert compile!("if true, do: 1").needs.features == [:if]
      assert compile!("case 1 do\n  _ -> 2\nend").needs.features == [:case]
    end

    test "has the features of the constructs that are made of others" do
      for {source, features} <- [
            {"unless true, do: 1", [:if]},
            {"cond do\n  true -> 1\nend", [:if]},
            {"with 1 <- 1, do: 2", [:with]},
            {"with 1 <- 1 do\n  2\nelse\n  _ -> 3\nend", [:with]},
            {~S|if false, do: raise("no")|, [:if, :raise]},
            {"f = &(&1 + 1)\nf.(1)", [:fn]},
            {"def f(1), do: 1\ndef f(n) when n > 1, do: 2\nf = &f/1\nf.(1)", [:fn, :def]},
            {"1..2", []},
            {"1 in [1, 2] and [1] -- [1] == [] and [a: 1][:a] === 1", []}
          ] do
        assert compile!(source).needs.features == features, source
      end
    end

    test "has <<>> wherever it stands" do
      bits = %Dialect{features: Dialect.features()}

      for source <- [
            "<<1, 2>>",
            "<<a>> = 1",
            ~S|case "a" do| <> "\n  <<a>> -> a\nend",
            ~S|case "a" do| <> "\n  {[%{k: <<a>>} = _both | _], _} -> a\n  _ -> 0\nend",
            "def f(<<a>>), do: a\nf(1)",
            "f = fn [_ | <<a>>] -> a end\nf",
            ~S|with <<a>> <- "a", do: a|,
            ~S|with 1 <- 1 do| <> "\n  2\nelse\n  <<a>> -> a\nend"
          ] do
        assert :bits in compile!(source, dialect: bits).needs.features, source
      end

      refute :bits in compile!(~S|"a" <> rest = "abc"| <> "\nrest", dialect: bits).needs.features
    end

    test "has the names of the context that a guard reads" do
      dialect = %Dialect{context: [a: :any, b: :any, c: :any, d: :any, e: :any, f: :any]}

      source = """
      def f(x) when x == @a, do: 1
      def f(x) when x in [@b] when {x, x.k} == {1, @c.k}, do: 2

      case f(1) do
        y when not (y > -@d) or y in 1..@e -> y
      end
      """

      assert compile!(source, dialect: dialect).needs.context == ["a", "b", "c", "d", "e"]
    end

    test "is all of it for a script with every branch" do
      assert compile!(branching(), dialect: Toolbox).needs == %{
               features: [:if, :with, :fn, :def, :raise, :bits],
               library: [],
               commands: [{"add", 2}],
               effects: [{"ask", 1}, {"pick", 2}],
               context: ["level", "settings"],
               structs: [],
               events: [],
               entries: []
             }
    end
  end

  describe "a stored program" do
    test "comes back as the program it was" do
      program = compile!(@rich, dialect: Toolbox, file: "rich.amp")
      stored = Program.dump(program)

      assert {:ok, loaded} = Program.load(stored, Toolbox)
      assert loaded == program
      assert Program.dump(loaded) == stored
    end

    # A statement that binds its name twice binds the variable that the name
    # had again, after a new one for the match on the right. What error
    # reports need then names that variable twice, with its one name.
    test "comes back as the program it was where a statement binds its name twice" do
      for source <- [
            "a = 1\na = a = 2\na",
            "a = 1\na = (a = 10) + 1\na",
            "def f(x) do\n  x = x = x + 1\n  x\nend\n\nf(1)"
          ] do
        program = compile!(source)

        variables =
          for {_function, entries} <- program.debug.slots,
              {slot, _name, _from, _to} <- entries,
              do: slot

        assert {source, variables -- Enum.uniq(variables)} != {source, []}

        assert {source, Program.load(Program.dump(program), %Dialect{})} ==
                 {source, {:ok, program}}
      end
    end

    test "starts with its mark, the version of its form and its hash" do
      program = compile!("1 + 2")

      assert <<"AMPP", 1, hash::binary-size(32), _body::binary>> = Program.dump(program)
      assert hash == program.hash
    end

    test "does what the program did" do
      program = compile!(@rich, dialect: Toolbox)
      {:ok, loaded} = program |> Program.dump() |> Program.load(Toolbox)

      run = fn program ->
        program |> Ampule.run(context: @context) |> Ampule.drive(&Host.reply/1)
      end

      assert {:done, {:approved, "editors"}, _run} = run.(program)
      assert summary(run.(loaded)) == summary(run.(program))
    end

    test "says the same about an error as the program did" do
      source = "def f(x) do\n  y = x + 1\n  y + nil\nend\n\nf(1)"
      program = compile!(source, file: "wrong.amp")
      {:ok, loaded} = program |> Program.dump() |> Program.load(%Dialect{})

      {:error, error, _run} = Ampule.run(loaded)

      assert error.report.at == %{file: "wrong.amp", module: nil, line: 3, column: 5, in: "f/1"}
      assert error.report.variables == [{"x", "1"}, {"y", "2"}]
      assert summary(Ampule.run(loaded)) == summary(Ampule.run(program))
    end

    test "holds neither the dialect nor the limits" do
      program = compile!("@level + 1", dialect: Toolbox, limits: [run_steps: 77])
      stored = Program.dump(program)

      refute stored =~ "Toolbox"
      refute stored =~ "retries"

      assert {:ok, loaded} = Program.load(stored, Toolbox)
      assert loaded.dialect.limits == Limits.new()
      assert {:ok, limited} = Program.load(stored, Toolbox, limits: [run_steps: 77])
      assert limited == program
    end

    test "takes the limits of the dialect it is loaded for" do
      dialect = %Dialect{limits: Limits.new(call_depth: 5)}
      stored = Program.dump(compile!("1"))

      assert {:ok, program} = Program.load(stored, dialect)
      assert %Limits{call_depth: 5, run_steps: 1_000_000} = program.dialect.limits

      assert {:ok, program} = Program.load(stored, dialect, limits: [run_steps: 9])
      assert %Limits{call_depth: 5, run_steps: 9} = program.dialect.limits
    end

    test "has the atoms of the dialect it is loaded for" do
      source = "{:loud, :ok}"
      stored = Program.dump(compile!(source))

      assert {:ok, plain} = Program.load(stored, %Dialect{})
      assert {:ok, known} = Program.load(stored, %Dialect{vocabulary: [:loud]})

      assert {:done, {%Ampule.Symbol{name: "loud"}, :ok}, _run} = Ampule.run(plain)
      assert {:done, {:loud, :ok}, _run} = Ampule.run(known)
      assert plain.hash == known.hash
    end

    test "can be loaded for a dialect that has gained things" do
      before = %Dialect{context: [price: :integer]}

      later = %Dialect{
        context: [price: :integer, name: {:text, nil}],
        vocabulary: [:new],
        commands: [
          %{
            name: :upcase,
            params: [text: {:text, nil}],
            result: {:text, nil},
            cost: 0,
            doc: nil,
            module: String
          }
        ]
      }

      stored = Program.dump(compile!("@price * 2", dialect: before))

      assert {:ok, loaded} = Program.load(stored, later)
      assert {:done, 10, _run} = Ampule.run(loaded, context: %{price: 5, name: "x"})
    end

    test "raises for what is no dialect, and for options that are none" do
      stored = Program.dump(compile!("1"))

      assert_raise ArgumentError, ~r/is not a dialect/, fn -> Program.load(stored, String) end

      assert_raise ArgumentError, ~r/unknown keys \[:file\]/, fn ->
        Program.load(stored, %Dialect{}, file: "x")
      end

      assert_raise ArgumentError, ~r/:steps is not a limit/, fn ->
        Program.load(stored, %Dialect{}, limits: [steps: 1])
      end
    end
  end

  describe "a stored program that needs what the dialect does not have" do
    test "is refused for every feature of its branches that is switched off" do
      stored = Program.dump(compile!(branching(), dialect: Toolbox))
      dialect = Toolbox.__dialect__()

      for feature <- [:if, :with, :fn, :def, :raise, :bits] do
        without = %{dialect | features: dialect.features -- [feature]}

        assert Program.load(stored, without) == {:error, {:missing, [feature: feature]}}
      end

      assert {:ok, _program} =
               Program.load(stored, %{dialect | features: dialect.features -- [:case]})
    end

    test "is refused with the list of what is missing" do
      stored = Program.dump(compile!(@rich, dialect: Toolbox))
      bare = %Dialect{features: [:case], atoms: :declared}
      atoms = missing_atoms(stored, bare)

      assert Enum.sort(atoms) ==
               Enum.sort(
                 ~w(name age numbers flag half both one atoms bronze gold two silver) ++
                   ["two words"]
               )

      assert Program.load(stored, bare) ==
               {:error,
                {:missing,
                 [
                   {:feature, :if},
                   {:feature, :fn},
                   {:feature, :def},
                   {:command, "add", 2},
                   {:command, "half", 1},
                   {:effect, "ask", 1},
                   {:effect, "notify", 2},
                   {:effect, "pick", 2},
                   {:effect, "review", 1},
                   {:context, "level"},
                   {:context, "user"}
                 ] ++ Enum.map(atoms, &{:atom, &1})}}
    end

    test "is refused for one thing as well" do
      dialect = fn changes -> struct!(Toolbox.__dialect__(), changes) end

      stored =
        Program.dump(
          compile!("def f(x), do: add(x, @level)\nif pick(1) > 0, do: f(1)", dialect: Toolbox)
        )

      assert {:ok, _program} = Program.load(stored, Toolbox)

      assert Program.load(stored, dialect.(features: [:def])) ==
               {:error, {:missing, [feature: :if]}}

      assert Program.load(stored, dialect.(context: [user: {:text, 20}])) ==
               {:error, {:missing, [context: "level"]}}

      assert Program.load(stored, dialect.(commands: [])) ==
               {:error, {:missing, [{:command, "add", 2}]}}

      assert Program.load(stored, dialect.(effects: [])) ==
               {:error, {:missing, [{:effect, "pick", 1}]}}

      # The effect is still there, and can no longer be called with one argument.
      no_default =
        Enum.map(Toolbox.__dialect__().effects, fn
          %{name: :pick} = effect -> %{effect | defaults: []}
          effect -> effect
        end)

      assert Program.load(stored, dialect.(effects: no_default)) ==
               {:error, {:missing, [{:effect, "pick", 1}]}}
    end

    test "is refused for a function of its own without def, whatever else names the function" do
      only_fn = %Dialect{features: [:fn]}
      refused = {:error, {:missing, [feature: :def]}}

      # f(5) with f as function 1, as "def f(x), do: x" and "f(5)" give it.
      nodes = [{:lit, 5}, {:call, 1, [0], false}, {:var, 0}]
      functions = [{0, [{[], nil, 1}]}, {1, [{[{:pvar, 0}], nil, 2}]}]
      assert Program.load(made(nodes, functions: functions), only_fn) == refused

      # The same with a function value that names f. The functions were
      # counted, and f passed for the function of that value.
      nodes = nodes ++ [{:fn, 1, 1, []}, {:seq, {3, 1}}]
      functions = [{0, [{[], nil, 4}]}, {1, [{[{:pvar, 0}], nil, 2}]}]
      stored = made(nodes, functions: functions)

      assert Program.load(stored, only_fn) == refused
      assert {:ok, program} = Program.load(stored, %Dialect{features: [:fn, :def]})
      assert program.needs.features == [:fn, :def]
      assert {:done, 5, _run} = Ampule.run(program)

      # A function that a value names and no call is one of fn.
      nodes = [{:lit, 5}, {:var, 0}, {:fn, 1, 1, []}, {:apply, 2, [0], false}]
      functions = [{0, [{[], nil, 3}]}, {1, [{[{:pvar, 0}], nil, 1}]}]

      assert {:ok, program} = Program.load(made(nodes, functions: functions), only_fn)
      assert program.needs.features == [:fn]
      assert {:done, 5, _run} = Ampule.run(program)

      # f(5) again, with f as function 2, behind the one function of a module.
      # The function value names the function of the module. That one was
      # taken off the count twice, as a function of a module and as one of fn.
      nodes = [{:lit, 5}, {:call, 2, [0], false}, {:var, 0}, {:var, 0}, {:fn, 1, 1, []}]
      nodes = nodes ++ [{:seq, {4, 1}}]
      clause = fn body -> [{[{:pvar, 0}], nil, body}] end
      functions = [{0, [{[], nil, 5}]}, {1, clause.(2)}, {1, clause.(3)}]

      debug = %{
        places: List.to_tuple(List.duplicate({1, 1}, 6)),
        owners: {0, 0, 1, 2, 0, 0},
        labels: {"the main flow", "Shop.double/1", "f/1"},
        spaces: {0, 1, 2},
        units: {0, 1, 0},
        slots: %{}
      }

      code = {List.to_tuple(nodes), List.to_tuple(functions), {6, 3, [], [], [], [{1, 1}]}}
      stored = stored({"made.amp", code, debug, [{"Shop", nil, <<0::256>>}]})

      assert Program.load(stored, %Dialect{features: [:fn, :import]}) == refused
      assert {:ok, program} = Program.load(stored, %Dialect{features: [:fn, :def, :import]})
      assert program.needs.features == [:fn, :def, :import]
      assert {:done, 5, _run} = Ampule.run(program)
    end

    test "is refused for every feature that one of its nodes is a use of" do
      all = Dialect.features()

      # The smallest programs with a use of each feature that leaves a node.
      # |> leaves none: a |> f() is the code of f(a).
      for {feature, nodes, functions} <- [
            {:if, [{:lit, true}, {:lit, 1}, {:lit, 2}, {:if, 0, 1, 2}], nil},
            # What ends a cond when none of its conditions is true.
            {:if, [{:fail, :no_cond_clause}], nil},
            {:case, [{:lit, 1}, {:lit, 2}, {:case, 0, [{:pany, nil, 1}]}], nil},
            {:with, [{:lit, 1}, {:lit, 2}, {:with, {{:pany, nil, 0}}, 1, nil}], nil},
            {:fn, [{:lit, 1}, {:fn, 1, 0, []}], [{0, [{[], nil, 1}]}, {0, [{[], nil, 0}]}]},
            {:def, [{:call, 1, [], false}, {:lit, 1}],
             [{0, [{[], nil, 0}]}, {0, [{[], nil, 1}]}]},
            {:raise, [{:lit, "no"}, {:op1, :raise, 0}], nil},
            {:regex, [{:regex, "a", ""}], nil},
            {:bits, [{:lit, 1}, {:bits, [0], [{:integer, nil, :big}]}], nil},
            {:bits,
             [{:lit, "x"}, {:match, {:pbits, [{{:pvar, 0}, :integer, nil, :big, false}]}, 0}],
             nil}
          ] do
        stored = if functions, do: made(nodes, functions: functions), else: made(nodes)

        assert {feature, Program.load(stored, %Dialect{features: all -- [feature]})} ==
                 {feature, {:error, {:missing, [feature: feature]}}}

        assert {:ok, program} = Program.load(stored, %Dialect{features: [feature]})
        assert program.needs.features == [feature]
      end
    end

    test "is refused for an atom where scripts cannot make up atoms" do
      stored = Program.dump(compile!("x = %{loud: 1}\n[x.loud, :silent, :ok, nil]"))

      assert {:ok, _program} = Program.load(stored, %Dialect{})

      assert Program.load(stored, %Dialect{atoms: :declared}) ==
               {:error, {:missing, [atom: "loud", atom: "silent"]}}

      assert Program.load(stored, %Dialect{atoms: :declared, vocabulary: [:loud]}) ==
               {:error, {:missing, [atom: "silent"]}}

      assert {:ok, _program} =
               Program.load(stored, %Dialect{atoms: :declared, vocabulary: [:loud, :silent]})
    end
  end

  # The atoms that a stored program has and a dialect does not, in the order in
  # which load/3 names them.
  defp missing_atoms(stored, dialect) do
    {_file, code, _debug, _modules} = content(stored)
    names = Dialect.names(dialect)
    for name <- Verifier.atoms(code), not is_map_key(names, name), do: name
  end

  describe "load/3" do
    setup do
      %{stored: Program.dump(compile!(@rich, dialect: Toolbox, file: "rich.amp"))}
    end

    test "refuses what is not a stored program", %{stored: stored} do
      <<"AMPP", 1, rest::binary>> = stored

      for binary <- [
            "",
            "AMP",
            "AMPP",
            "something else",
            <<"AMPR", 1>> <> rest,
            <<"AMPP", 1, "short">>
          ] do
        assert Program.load(binary, Toolbox) == {:error, :not_a_program}
      end

      assert Program.load(<<"AMPP", 2, rest::binary>>, Toolbox) == {:error, {:format, 2}}
      assert Program.load(<<"AMPP", 0>>, Toolbox) == {:error, {:format, 0}}
    end

    test "refuses what cannot be decoded, without making an atom", %{stored: stored} do
      <<head::binary-size(37), body::binary>> = stored
      name = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"

      for {changed, why} <- [
            {<<head::binary, "garbage">>, "it cannot be decoded"},
            {<<head::binary>>, "it cannot be decoded"},
            {<<head::binary, binary_part(body, 0, byte_size(body) - 1)::binary>>,
             "it cannot be decoded"},
            {<<head::binary, body::binary, 0>>, "there are bytes after its end"},
            {<<head::binary, :erlang.term_to_binary(content(stored), compressed: 9)::binary>>,
             "it is compressed"},
            {<<head::binary, 131, 119, byte_size(name), name::binary>>,
             "it has an atom that no program holds"},
            {<<head::binary, :erlang.term_to_binary("nope")::binary>>, "it is not a program"},
            {<<head::binary, :erlang.term_to_binary({1, 2})::binary>>, "it is not a program"},
            # The form of a stored program before it had script modules.
            {<<head::binary,
               :erlang.term_to_binary(Tuple.delete_at(content(stored), 3))::binary>>,
             "it is not a program"}
          ] do
        assert Program.load(changed, Toolbox) == {:error, {:damaged, why}}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end

    test "refuses an atom that no program holds with the same words, whether the VM knows it or not",
         %{stored: stored} do
      {file, {nodes, functions, layout} = code, debug, modules} = content(stored)
      refused = {:error, {:damaged, "it has an atom that no program holds"}}

      # An atom of every VM, the name of a module of the host, and a name that
      # is no atom.
      fresh = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"
      names = ["erlang", "Elixir.Ampule.Test.Toolbox", fresh]

      # Where the name stands: it is the name of the file, a value that is
      # written out, the kind of a node, the code, a key of what reports need,
      # a script module, and the whole.
      places = [
        {:a_name_in_this_place, code, debug, modules},
        {file, {put_elem(nodes, 0, {:lit, :a_name_in_this_place}), functions, layout}, debug,
         modules},
        {file, {put_elem(nodes, 0, {:a_name_in_this_place, 1}), functions, layout}, debug,
         modules},
        {file, :a_name_in_this_place, debug, modules},
        {file, code, Map.put(debug, :a_name_in_this_place, 1), modules},
        {file, code, debug, [:a_name_in_this_place]},
        :a_name_in_this_place
      ]

      for {place, at} <- Enum.with_index(places), name <- names do
        assert {at, name, Program.load(named(place, name), Toolbox)} == {at, name, refused}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(fresh) end
    end

    test "refuses the name of an atom where it stands, before the VM reads the binary" do
      fresh = "an_atom_that_#{System.unique_integer([:positive])}_nobody_made"

      # A tuple of the name and of a byte that is no term. The VM cannot decode
      # it, whatever the name is: the name is refused before the VM reads it.
      for name <- ["erlang", fresh] do
        body = <<131, 104, 2, 119, byte_size(name), name::binary, 255>>

        assert {name, Program.load(<<"AMPP", 1, 0::256, body::binary>>, Toolbox)} ==
                 {name, {:error, {:damaged, "it has an atom that no program holds"}}}
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(fresh) end
    end

    test "refuses what is not a number, a text, an atom, a tuple, a list or a map",
         %{stored: stored} do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)

      literal = fn value ->
        {file, {put_elem(nodes, 0, {:lit, value}), functions, layout}, debug, modules}
      end

      # A process and a reference have the name of a node in them, and a
      # function the name of a module: the VM reads them when it has an atom
      # of that name, and not without.
      for value <- [self(), make_ref(), &System.halt/0, fn -> :ok end, <<1::3>>] do
        assert {value, Program.load(stored(literal.(value)), Toolbox)} ==
                 {value, {:error, {:damaged, "it cannot be decoded"}}}
      end

      # A struct has its name and the names of its fields as atoms.
      assert Program.load(stored(literal.(%Ampule.Symbol{name: "x"})), Toolbox) ==
               {:error, {:damaged, "it has an atom that no program holds"}}
    end

    test "reads every form in which the VM writes what a program is made of" do
      for term <- [
            # Whole numbers of one byte, of four bytes, and larger ones.
            0,
            255,
            256,
            -1,
            2_147_483_647,
            -2_147_483_648,
            2_147_483_648,
            Integer.pow(2, 2_000),
            -Integer.pow(2, 2_100),
            1.5,
            -0.0,
            "",
            "text",
            String.duplicate("a", 70_000),
            # A list of 65,535 bytes at the most is written like a text.
            [],
            [1, 2, 3],
            List.duplicate(7, 65_535),
            List.duplicate(7, 65_536),
            [1, 256],
            [1 | 2],
            [[], [[]]],
            {},
            {1},
            List.to_tuple(Enum.to_list(1..255)),
            List.to_tuple(Enum.to_list(1..256)),
            %{},
            %{1 => 2},
            Map.new(1..100, &{&1, {&1}}),
            nil,
            true,
            false,
            :lit,
            :no_cond_clause,
            :!==,
            {:lit, [%{places: {1.5, "a", [nil | :pany]}}]}
          ] do
        assert Verifier.decode(:erlang.term_to_binary(term, minor_version: 2)) == {:ok, term}
      end

      # The name of an atom is in UTF-8, as Ampule writes it, with its length
      # in one byte or in two, and in no older form.
      assert Verifier.decode(<<131, 118, 0, 3, "lit">>) == {:ok, :lit}
      assert Verifier.decode(<<131, 115, 3, "lit">>) == {:error, "it cannot be decoded"}
      assert Verifier.decode(<<131, 100, 0, 3, "lit">>) == {:error, "it cannot be decoded"}
    end

    test "refuses code that is not the code of its hash", %{stored: stored} do
      {file, code, debug, modules} = content(stored)
      changed = with_node(code, :lit, fn {:lit, _value} -> {:lit, 12_345} end)
      <<"AMPP", 1, hash::binary-size(32), _body::binary>> = stored

      assert Program.load(stored({file, changed, debug, modules}, hash), Toolbox) ==
               {:error, {:damaged, "its code is not the code that its hash was made of"}}

      # With the hash of the new code it is another program, and a program.
      assert {:ok, other} = Program.load(stored({file, changed, debug, modules}), Toolbox)
      assert other.hash != hash
    end

    test "refuses a name of the file that is no text", %{stored: stored} do
      {_file, code, debug, modules} = content(stored)

      # true is an atom that a stored program holds. Any other is refused before
      # the name of the file is looked at.
      for file <- [true, 5, <<255>>, ["a"], String.duplicate("a", 4097)] do
        assert Program.load(stored({file, code, debug, modules}), Toolbox) ==
                 {:error, {:damaged, "the name of its file is not text"}}
      end

      assert {:ok, %Program{file: nil}} =
               Program.load(stored({nil, code, debug, modules}), Toolbox)
    end

    test "says what is wrong with code that the compiler could not have made", %{stored: stored} do
      node = fn kind, change -> &with_node(&1, kind, change) end

      nodes = fn change ->
        fn {nodes, functions, main} -> {change.(nodes), functions, main} end
      end

      functions = fn change ->
        fn {nodes, functions, main} -> {nodes, change.(functions), main} end
      end

      # The parameters of label_of, which has a pattern of every kind.
      pattern = fn change ->
        functions.(fn functions ->
          at = Enum.find_index(Tuple.to_list(functions), &match?({7, _clauses}, &1))
          {7, [{patterns, nil, body}]} = elem(functions, at)
          put_elem(functions, at, {7, [{change.(patterns), nil, body}]})
        end)
      end

      first = fn change -> pattern.(fn [first | rest] -> [change.(first) | rest] end) end

      layout = fn at, value ->
        fn {nodes, functions, layout} -> {nodes, functions, put_elem(layout, at, value)} end
      end

      # What is wrong is written with a text, a number or an atom of the code:
      # any other atom is refused before the code is looked at.
      for {change, why} <- [
            {fn _code -> "nope" end, "it is not code"},
            {fn {nodes, functions, _library} -> {nodes, functions, 0} end,
             "it does not say where the code of the script ends"},
            {fn {nodes, functions, layout} -> {nodes, functions, put_elem(layout, 0, -1)} end,
             "it does not say where the code of the script ends"},
            {fn {nodes, functions, layout} -> {nodes, functions, put_elem(layout, 1, 0)} end,
             "it does not say where the code of the script ends"},
            {fn {nodes, functions, layout} ->
               {nodes, functions, put_elem(layout, 2, ["Enum.map/2"])}
             end, "the functions of the library do not have a name each"},
            {fn {nodes, functions, {count, script, names, _blocks, _handlers, _modules}} ->
               {nodes, functions, {count, script, names}}
             end, "it does not say where the code of the script ends"},
            {fn {nodes, functions, layout} -> {nodes, functions, put_elem(layout, 3, "nope")} end,
             "it does not say where the code of the script ends"},
            {layout.(4, ["nope"]), "a handler is not an event and a function"},
            {layout.(4, [{"hangup", 0}]), "a block or a handler is not a function of the script"},
            {layout.(4, [{:atom, 1}]), "a name is not a name"},
            {layout.(3, ["nope"]), "a block is not a name, a key and a function"},
            {layout.(3, [{"route", nil, 10_000}]),
             "a block or a handler is not a function of the script"},
            {layout.(3, [{"route", 1.5, 1}]),
             "the key of a block is not a text, a whole number or an atom"},
            {layout.(3, [{"route", {:atom, :atom}, 1}]), "a name is not a name"},
            {fn {nodes, functions, main} -> {Tuple.to_list(nodes), functions, main} end,
             "it is not code"},
            {fn {nodes, _functions, main} -> {nodes, {}, main} end, "it is not code"},
            {functions.(&put_elem(&1, 0, "nope")),
             "the table of functions has something that is not a function"},
            {functions.(&put_elem(&1, 0, {1, [{[:pany], nil, 0}]})),
             "the first function is not a main flow"},
            {functions.(&put_elem(&1, 1, {2, []})), "a function has no clause"},
            {functions.(&put_elem(&1, 1, {2, ["nope"]})),
             "a function has something that is not a clause"},
            {functions.(&put_elem(&1, 1, {2, [{[:pany], nil, 0}]})),
             "a clause has the wrong number of parameters"},
            {functions.(&put_elem(&1, 1, {1, [{[:pany], "guard", 0}]})),
             "a guard has something that is not a test"},
            {functions.(&put_elem(&1, 1, {1, [{[:pany], {:op1, :raise, {:lit, "x"}}, 0}]})),
             "a guard has something that is not a test"},
            {functions.(&put_elem(&1, 1, {1, [{[:pany], {:op2, :++, {:lit, 1}, {:lit, 2}}, 0}]})),
             "a guard has something that is not a test"},
            {functions.(&put_elem(&1, 1, {1, [{[:pany], {:var, -1}, 0}]})),
             "a variable is not a number"},
            {functions.(&put_elem(&1, 1, {1, [{[:pany], nil, 99_999}]})),
             "a node names a node that is not there"},
            {functions.(&put_elem(&1, 1, {1, [{["nope"], nil, 0}]})),
             "it has something that is not a pattern"},
            {nodes.(&put_elem(&1, 0, "nope")), "it has something that is not a node"},
            {nodes.(&put_elem(&1, 0, {"jump", 1})), "it has something that is not a node"},
            {nodes.(&put_elem(&1, 0, {:lit, :atom})),
             "a value that is written out is not a number or a text"},
            {nodes.(&put_elem(&1, 0, {:lit, [1]})),
             "a value that is written out is not a number or a text"},
            {nodes.(&put_elem(&1, 0, {:lit, %{"name" => "x"}})),
             "a value that is written out is not a number or a text"},
            {nodes.(&put_elem(&1, 0, {:lit, {1}})),
             "a value that is written out is not a number or a text"},
            {nodes.(&put_elem(&1, 0, {:lit, Integer.pow(2, 1_024)})),
             "a whole number is over the limit"},
            {nodes.(&put_elem(&1, 0, {:lit, String.duplicate("x", 1_048_577)})),
             "a text is over the limit"},
            {node.(:atom, fn _node -> {:atom, :atom} end), "a name is not a name"},
            {node.(:atom, fn _node -> {:atom, <<255>>} end), "a name is not a name"},
            {node.(:atom, fn _node -> {:atom, "nil"} end),
             "nil, true or false is written as a name"},
            {node.(:atom, fn _node -> {:atom, "true"} end),
             "nil, true or false is written as a name"},
            {node.(:var, fn _node -> {:var, -1} end), "a variable is not a number"},
            {node.(:var, fn _node -> {:var, "x"} end), "a variable is not a number"},
            {node.(:list, fn _node -> {:list, "nope"} end),
             "the parts of a node are not a list of nodes"},
            {node.(:list, fn _node -> {:list, [0, 99_999]} end),
             "a node names a node that is not there"},
            {node.(:list, fn _node -> {:list, [0, -1]} end),
             "a node names a node that is not there"},
            {node.(:cons, fn _node -> {:cons, [0]} end), "a list with a tail has no element"},
            {node.(:map, fn _node -> {:map, [0, 0, 0]} end), "a map has a key without a value"},
            {node.(:update, fn _node -> {:update, [0]} end), "a changed map has no entries"},
            {node.(:update, fn _node -> {:update, [0, 0]} end), "a changed map has no entries"},
            {node.(:field, fn {:field, id, _name} -> {:field, id, :field} end),
             "a name is not a name"},
            {node.(:match, fn {:match, _pattern, id} -> {:match, {:pvar, "x"}, id} end),
             "a variable is not a number"},
            {node.(:seq, fn _node -> {:seq, {0}} end), "it has something that is not a node"},
            {node.(:seq, fn _node -> {:seq, [0, 0]} end), "it has something that is not a node"},
            {node.(:if, fn {:if, c, t, _o} -> {:if, c, t, 99_999} end),
             "a node names a node that is not there"},
            {node.(:case, fn {:case, subject, _clauses} -> {:case, subject, []} end),
             "it has something that is not a node"},
            {node.(:case, fn {:case, subject, _clauses} ->
               {:case, subject, [{:pany, "guard", 0}]}
             end), "a guard has something that is not a test"},
            {node.(:case, fn {:case, subject, _clauses} -> {:case, subject, ["nope"]} end),
             "it has something that is not a clause"},
            {node.(:op1, fn {:op1, _operator, id} -> {:op1, :++, id} end),
             "it has something that is not a node"},
            {node.(:op2, fn {:op2, _operator, l, r} -> {:op2, :raise, l, r} end),
             "it has something that is not a node"},
            {node.(:op2, fn {:op2, operator, l, _r} -> {:op2, operator, l, 99_999} end),
             "a node names a node that is not there"},
            {node.(:call, fn {:call, _f, ids, tail?} -> {:call, 0, ids, tail?} end),
             "a call names a function that is not there"},
            {node.(:call, fn {:call, _f, ids, tail?} -> {:call, 99, ids, tail?} end),
             "a call names a function that is not there"},
            {node.(:call, fn {:call, f, ids, tail?} -> {:call, f, [0 | ids], tail?} end),
             "a call has the wrong number of arguments"},
            {node.(:call, fn {:call, f, ids, _tail?} -> {:call, f, ids, "yes"} end),
             "it has something that is not a node"},
            {node.(:apply, fn {:apply, _f, ids, tail?} -> {:apply, 99_999, ids, tail?} end),
             "a node names a node that is not there"},
            {node.(:command, fn {:command, _name, ids} -> {:command, :command, ids} end),
             "a name is not a name"},
            {node.(:effect, fn {:effect, name, _ids} -> {:effect, name, "nope"} end),
             "the parts of a node are not a list of nodes"},
            {node.(:context, fn _node -> {:context, :context} end), "a name is not a name"},
            {node.(:fn, fn {:fn, _f, arity, kept} -> {:fn, 0, arity, kept} end),
             "a call names a function that is not there"},
            {node.(:fn, fn {:fn, f, arity, kept} -> {:fn, f, arity + 1, kept} end),
             "a call has the wrong number of arguments"},
            # The float of the number is not the number.
            {node.(:fn, fn {:fn, f, arity, kept} -> {:fn, f, arity * 1.0, kept} end),
             "a call has the wrong number of arguments"},
            {node.(:fn, fn {:fn, f, arity, [slot]} -> {:fn, f, arity, [slot, slot]} end),
             "a function value keeps a variable twice"},
            {node.(:fn, fn {:fn, f, arity, _kept} -> {:fn, f, arity, ["x"]} end),
             "a variable is not a number"},
            {first.(fn _pattern -> {:pvar, -1} end), "a variable is not a number"},
            {first.(fn _pattern -> {:plit, :atom} end),
             "a value that is written out is not a number or a text"},
            {first.(fn _pattern -> {:patom, "false"} end),
             "nil, true or false is written as a name"},
            {first.(fn _pattern -> {:atom, "gold"} end),
             "it has something that is not a pattern"},
            {first.(fn _pattern -> {:ptuple, 3, [:pany]} end),
             "it has something that is not a pattern"},
            {first.(fn _pattern -> {:plist, [:pany], "nope"} end),
             "it has something that is not a pattern"},
            {first.(fn _pattern -> {:plist, [], :pany} end),
             "a pattern of a list has a rest and no element"},
            {first.(fn _pattern -> {:pmap, ["nope"]} end),
             "a pattern of a map has something that is not an entry"},
            {first.(fn _pattern -> {:pmap, [{{:atom, "nil"}, :pany}]} end),
             "nil, true or false is written as a name"},
            {first.(fn _pattern -> {:pmap, [{{:pin, "x"}, :pany}]} end),
             "a variable is not a number"},
            {first.(fn _pattern -> {:pmap, [{[1], :pany}]} end),
             "a value that is written out is not a number or a text"},
            {first.(fn _pattern -> {:pprefix, 5, :pany} end),
             "it has something that is not a pattern"},
            {first.(fn _pattern -> {:pboth, :pany, "nope"} end),
             "it has something that is not a pattern"}
          ] do
        assert {why, Program.load(forge(stored, change), Toolbox)} ==
                 {why, {:error, {:damaged, why}}}
      end
    end

    test "says what is wrong with the code of a branch that the compiler could not have made" do
      stored = Program.dump(compile!(branching(), dialect: Toolbox))
      node = fn kind, change -> &with_node(&1, kind, change) end

      functions = fn change ->
        fn {nodes, functions, main} -> {nodes, change.(functions), main} end
      end

      # The guard of the first clause of the first function, and its pattern.
      clause = fn change ->
        functions.(fn functions ->
          {1, [first | rest]} = elem(functions, 1)
          put_elem(functions, 1, {1, [change.(first) | rest]})
        end)
      end

      guard = fn guard -> clause.(fn {patterns, _guard, body} -> {patterns, guard, body} end) end

      pattern = fn pattern ->
        clause.(fn {_patterns, guard, body} -> {[pattern], guard, body} end)
      end

      for {change, why} <- [
            {node.(:with, fn {:with, _steps, body, clauses} -> {:with, {}, body, clauses} end),
             "it has something that is not a node"},
            {node.(:with, fn {:with, steps, body, clauses} ->
               {:with, Tuple.to_list(steps), body, clauses}
             end), "it has something that is not a node"},
            {node.(:with, fn {:with, steps, body, _clauses} -> {:with, steps, body, []} end),
             "it has something that is not a node"},
            {node.(:with, fn {:with, steps, _body, clauses} -> {:with, steps, 99_999, clauses} end),
             "a node names a node that is not there"},
            {node.(:with, fn {:with, _steps, body, clauses} ->
               {:with, {"nope"}, body, clauses}
             end), "it has something that is not a clause"},
            {node.(:with, fn {:with, steps, body, _clauses} ->
               {:with, steps, body, [{:pany, nil, 99_999}]}
             end), "a node names a node that is not there"},
            {node.(:fail, fn _node -> {:fail, :match} end),
             "it has something that is not a node"},
            {node.(:fail, fn _node -> {:fail, "no_cond_clause"} end),
             "it has something that is not a node"},
            {node.(:range, fn {:range, [first | _]} -> {:range, [first]} end),
             "a range is not two or three whole numbers"},
            {node.(:range, fn {:range, ids} -> {:range, ids ++ [0, 0]} end),
             "a range is not two or three whole numbers"},
            {node.(:range, fn _node -> {:range, [0, 99_999]} end),
             "a node names a node that is not there"},
            {node.(:bits, fn {:bits, ids, _segments} -> {:bits, ids, []} end),
             "it has something that is not a node"},
            {node.(:bits, fn {:bits, ids, segments} -> {:bits, [0 | ids], segments} end),
             "the segments of <<>> do not fit its parts"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{"float", nil, :big} | rest]}
             end), "a segment of <<>> is not one"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{:integer, nil, "native"} | rest]}
             end), "a segment of <<>> is not one"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{:utf8, 8, :big} | rest]}
             end), "a segment of <<>> is not one"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{:integer, -8, :big} | rest]}
             end), "a segment of <<>> is not one"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{:integer, Integer.pow(2, 1_024), :big} | rest]}
             end), "a whole number is over the limit"},
            {node.(:bits, fn {:bits, ids, [_first | rest]} ->
               {:bits, ids, [{:integer, :dynamic, :big} | rest]}
             end), "the segments of <<>> do not fit its parts"},
            {node.(:op1, fn {:op1, _operator, id} -> {:op1, :is_map_key, id} end),
             "it has something that is not a node"},
            {node.(:op2, fn {:op2, _operator, l, r} -> {:op2, :not, l, r} end),
             "it has something that is not a node"},
            {guard.({:field, {:var, 0}, :field}), "a name is not a name"},
            {guard.({:field, {:var, 0}, "nil"}), "nil, true or false is written as a name"},
            {guard.({:field, {:var, -1}, "size"}), "a variable is not a number"},
            {guard.({:field, 0, "size"}), "a guard has something that is not a test"},
            {guard.({:range, [{:lit, 1}]}), "a guard has something that is not a test"},
            {guard.({:tuple, {:lit, 1}}), "a guard has something that is not a test"},
            {guard.({:list, [{:lit, [1]}]}),
             "a value that is written out is not a number or a text"},
            {guard.({:context, :context}), "a name is not a name"},
            {guard.({:op1, :raise, {:lit, "x"}}), "a guard has something that is not a test"},
            {guard.({:op2, :--, {:list, []}, {:list, []}}),
             "a guard has something that is not a test"},
            {guard.({:and, {:lit, 1}, "nope"}), "a guard has something that is not a test"},
            {guard.({:when, {:lit, 1}, 5}), "a guard has something that is not a test"},
            {guard.({:when, {:call, 1, [], false}, {:lit, 1}}),
             "a guard has something that is not a test"},
            {pattern.({:pbits, "nope"}), "it has something that is not a pattern"},
            {pattern.({:pbits, ["nope"]}), "a segment of <<>> is not one"},
            {pattern.({:pbits, [{:pany, "float", nil, :big, false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{:pany, :integer, nil, "native", false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{:pany, :integer, nil, :big, "yes"}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{:pany, :integer, -1, :big, false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{:pany, :integer, {:slot, -1}, :big, false}]}),
             "a variable is not a number"},
            {pattern.({:pbits, [{:pany, :integer, {:slot, "x"}, :big, false}]}),
             "a variable is not a number"},
            {pattern.({:pbits, [{"nope", :integer, 8, :big, false}]}),
             "a segment of <<>> is not one"},
            # In a pattern, a segment is a variable, a number or a text.
            {pattern.({:pbits, [{{:patom, "gold"}, :integer, 8, :big, false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{{:ptuple, 0, []}, :integer, 8, :big, false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{{:plit, 1.5}, :integer, 8, :big, false}]}),
             "a segment of <<>> is not one"},
            {pattern.({:pbits, [{{:pvar, 0}, :integer, Integer.pow(2, 1_024), :big, false}]}),
             "a whole number is over the limit"}
          ] do
        assert {why, Program.load(forge(stored, change), Toolbox)} ==
                 {why, {:error, {:damaged, why}}}
      end
    end

    test "says what is wrong with what error reports need", %{stored: stored} do
      {file, code, debug, modules} = content(stored)
      {nodes, functions, _main} = code

      for {change, why} <- [
            {fn _debug -> "nope" end, "it has not what error reports need"},
            {&Map.delete(&1, :units), "it has not what error reports need"},
            {&Map.put(&1, :units, Tuple.to_list(&1.units)), "it has not what error reports need"},
            {&Map.put(&1, :units, Tuple.insert_at(&1.units, 0, 0)),
             "what error reports need does not fit the code"},
            {&Map.put(&1, :units, put_elem(&1.units, 1, 1)),
             "a function is in a script module that is not there"},
            {&Map.put(&1, :units, put_elem(&1.units, 1, "script")),
             "a function is in a script module that is not there"},
            {&Map.delete(&1, :places), "it has not what error reports need"},
            {&Map.put(&1, "more", 1), "it has not what error reports need"},
            {&Map.put(&1, :places, Tuple.to_list(&1.places)),
             "it has not what error reports need"},
            {&Map.put(&1, :places, Tuple.insert_at(&1.places, 0, {1, 1})),
             "what error reports need does not fit the code"},
            {&Map.put(&1, :owners, Tuple.delete_at(&1.owners, 0)),
             "what error reports need does not fit the code"},
            {&Map.put(&1, :labels, Tuple.insert_at(&1.labels, 0, "f/1")),
             "what error reports need does not fit the code"},
            {&Map.put(&1, :places, put_elem(&1.places, 0, {0, 1})),
             "a place is not a line and a column"},
            {&Map.put(&1, :places, put_elem(&1.places, 0, "here")),
             "a place is not a line and a column"},
            {&Map.put(&1, :owners, put_elem(&1.owners, 0, tuple_size(functions))),
             "a node is in a function that is not there"},
            {&Map.put(&1, :spaces, put_elem(&1.spaces, 0, -1)),
             "a node is in a function that is not there"},
            {&Map.put(&1, :labels, put_elem(&1.labels, 0, 5)),
             "a name is not text that a report can show"},
            {&Map.put(&1, :labels, put_elem(&1.labels, 0, <<255>>)),
             "a name is not text that a report can show"},
            # A report shows these names: they have the length of a name, and
            # nothing in them ends a line or moves the cursor of a terminal.
            {&Map.put(&1, :labels, put_elem(&1.labels, 0, "the main flow\nerror: all is well")),
             "a name is not text that a report can show"},
            {&Map.put(&1, :labels, put_elem(&1.labels, 0, "the main flow\e[2J")),
             "a name is not text that a report can show"},
            {&Map.put(&1, :labels, put_elem(&1.labels, 0, String.duplicate("a", 2_200))),
             "a name is not text that a report can show"},
            {&Map.put(&1, :slots, %{0 => [{0, String.duplicate("a", 1_021), 0, 1}]}),
             "a name is not text that a report can show"},
            {&Map.put(&1, :slots, %{0 => [{0, "x\ty", 0, 1}]}),
             "a name is not text that a report can show"},
            {&Map.put(&1, :slots, %{99 => []}), "the names of the variables are not by function"},
            {&Map.put(&1, :slots, %{0 => "none"}),
             "the names of the variables are not by function"},
            {&Map.put(&1, :slots, %{0 => [{0, "x"}]}), "a variable has no name"},
            {&Map.put(&1, :slots, %{0 => [{0, "x", 0, 1}, {1, "y", 0, 1}, {0, "z", 0, 1}]}),
             "a variable has two names"},
            {&Map.put(&1, :slots, %{0 => [{0, 5, 0, 1}]}),
             "a name is not text that a report can show"}
          ] do
        assert {why, Program.load(stored({file, code, change.(debug), modules}), Toolbox)} ==
                 {why, {:error, {:damaged, why}}}
      end

      # One variable that is named twice by its one name is what the compiler
      # makes of a statement that binds its name twice, as a = a = 1 does.
      twice = Map.put(debug, :slots, %{0 => [{0, "x", 1, 1}, {1, "y", 0, 1}, {0, "x", 0, 1}]})
      assert {:ok, _program} = Program.load(stored({file, code, twice, modules}), Toolbox)

      assert tuple_size(debug.places) == tuple_size(nodes)
    end

    test "never raises, whatever byte of a stored program is changed", %{stored: stored} do
      for at <- 0..(byte_size(stored) - 1), bit <- [1, 16] do
        <<before::binary-size(^at), byte, rest::binary>> = stored
        changed = <<before::binary, Bitwise.bxor(byte, bit), rest::binary>>

        case Program.load(changed, Toolbox) do
          {:ok, %Program{}} ->
            # Only what error reports need is not covered by the hash.
            assert at >= 37

          {:error, reason} ->
            assert match?(:not_a_program, reason) or match?({:format, _version}, reason) or
                     match?({:damaged, _why}, reason) or match?({:missing, _list}, reason) or
                     reason == :library
        end
      end
    end

    test "refuses a call that takes the place of its caller where the caller has more to do", %{
      stored: stored
    } do
      # The first call is one of the main flow, which no call takes the place
      # of. The depth of calls is counted on this: such a call adds nothing to it.
      forged =
        forge(
          stored,
          &with_node(&1, :call, fn {:call, f, ids, false} -> {:call, f, ids, true} end)
        )

      assert Program.load(forged, Toolbox) ==
               {:error,
                {:damaged, "a call takes the place of its caller where the caller has more to do"}}

      apply = fn {:apply, f, ids, false} -> {:apply, f, ids, true} end

      assert Program.load(forge(stored, &with_node(&1, :apply, apply)), Toolbox) ==
               {:error,
                {:damaged, "a call takes the place of its caller where the caller has more to do"}}
    end

    test "refuses a name of the file that ends a line or moves a cursor", %{stored: stored} do
      {_file, code, debug, modules} = content(stored)

      for file <- ["rich.amp\nerror: all is well", "rich.amp\e[2J", "a\tb", <<"a", 127>>] do
        assert Program.load(stored({file, code, debug, modules}), Toolbox) ==
                 {:error, {:damaged, "the name of its file is not text"}}
      end
    end

    test "refuses a name with a character that does something to a terminal or to a log", %{
      stored: stored
    } do
      {file, code, debug, modules} = content(stored)

      # Some of them are two and three bytes long, such as U+009B, which starts
      # an escape sequence, and U+202E, which turns the text after it around.
      steering =
        Enum.concat([
          0x00..0x1F,
          0x7F..0x9F,
          [0x061C, 0x200E, 0x200F],
          0x2028..0x202E,
          0x2066..0x2069
        ])

      # A report shows the name of the file, of a function and of a variable.
      for char <- steering, name = <<"a", char::utf8, "b">> do
        assert {char, Program.load(stored({name, code, debug, modules}), Toolbox)} ==
                 {char, {:error, {:damaged, "the name of its file is not text"}}}

        for changed <- [
              %{debug | labels: put_elem(debug.labels, 0, name)},
              %{debug | slots: %{0 => [{0, name, 0, 1}]}}
            ] do
          assert {char, Program.load(stored({file, code, changed, modules}), Toolbox)} ==
                   {char, {:error, {:damaged, "a name is not text that a report can show"}}}
        end
      end

      # Any other character is text that a report can show.
      for name <- ["é→.amp", "日本語 1", "a\u{200D}\u{1F600}"] do
        assert {:ok, %Program{file: ^name}} =
                 Program.load(stored({name, code, debug, modules}), Toolbox)

        for changed <- [
              %{debug | labels: put_elem(debug.labels, 0, name)},
              %{debug | slots: %{0 => [{0, name, 0, 1}]}}
            ] do
          assert {:ok, %Program{}} = Program.load(stored({file, code, changed, modules}), Toolbox)
        end
      end

      # The name of the file of a script module stands in a report as well.
      loader = fn "Shop" -> {:ok, "defmodule Shop do\n  def double(n), do: n * 2\nend"} end
      program = compile!("Shop.double(2)", loader: loader)
      {file, code, debug, [{"Shop", nil, digest}]} = content(Program.dump(program))

      for name <- ["shop.amp\e[2J", "shop\u{9B}2J.amp", "shop\u{202E}pma.amp"] do
        assert Program.load(stored({file, code, debug, [{"Shop", name, digest}]}), %Dialect{}) ==
                 {:error, {:damaged, "its script modules are not those of its code"}}
      end

      assert {:ok, %Program{}} =
               Program.load(stored({file, code, debug, [{"Shop", "é→.amp", digest}]}), %Dialect{})
    end

    test "takes code that somebody else wrote if it is code, and runs it within the limits", %{
      stored: stored
    } do
      forged = forge(stored, &with_node(&1, :lit, fn {:lit, _value} -> {:lit, 12_345} end))

      assert {:ok, program} = Program.load(forged, Toolbox)
      assert Program.dump(program) == forged

      outcome =
        program
        |> Ampule.run(context: @context, limits: [run_steps: 5_000])
        |> Ampule.drive(&Host.reply/1)

      assert {kind, _what, %Ampule.Run{}} = outcome
      assert kind in [:done, :error, :paused]
    end
  end

  # A stored program that somebody wrote by hand: its nodes, with the main flow
  # in the last of them unless functions are given, where it says that the
  # code of the script ends, and its handlers.
  defp made(nodes, opts \\ []) do
    count = length(nodes)
    functions = Keyword.get(opts, :functions, [{0, [{[], nil, count - 1}]}])
    behind = Keyword.get(opts, :names, [])

    layout =
      {Keyword.get(opts, :script_nodes, count),
       Keyword.get(opts, :script_functions, length(functions) - length(behind)), behind, [],
       Keyword.get(opts, :handlers, []), []}

    debug = %{
      places: List.to_tuple(List.duplicate({1, 1}, count)),
      owners: List.to_tuple(List.duplicate(0, count)),
      labels:
        List.to_tuple(
          ["the main flow" | behind] ++
            List.duplicate("f/0", length(functions) - 1 - length(behind))
        ),
      spaces: List.to_tuple(Enum.to_list(0..(length(functions) - 1))),
      units: List.to_tuple(List.duplicate(0, length(functions))),
      slots: %{}
    }

    stored({"made.amp", {List.to_tuple(nodes), List.to_tuple(functions), layout}, debug, []})
  end

  describe "the shape of the code" do
    test "is a tree: the parts of a node come before it" do
      for nodes <- [
            [{:tuple, [0]}],
            [{:lit, 1}, {:tuple, [0, 2]}, {:lit, 2}],
            [{:lit, 1}, {:if, 0, 1, 1}]
          ] do
        assert Program.load(made(nodes), %Dialect{}) ==
                 {:error, {:damaged, "a node names a node that does not come before it"}}
      end

      assert Program.load(made([{:tuple, [5]}]), %Dialect{}) ==
               {:error, {:damaged, "a node names a node that is not there"}}
    end

    test "is a tree: a node stands in one place" do
      for nodes <- [
            [{:lit, 1}, {:tuple, [0, 0]}],
            [{:lit, 1}, {:tuple, [0]}, {:list, [0, 1]}],
            [{:lit, 1}, {:lit, 2}, {:op2, :+, 0, 1}, {:tuple, [2, 1]}]
          ] do
        assert Program.load(made(nodes), %Dialect{}) ==
                 {:error, {:damaged, "a node stands in two places"}}
      end

      # The body of a function is a place as well.
      functions = [{0, [{[], nil, 1}]}, {0, [{[], nil, 0}]}]

      assert Program.load(made([{:lit, 1}, {:tuple, [0]}], functions: functions), %Dialect{}) ==
               {:error, {:damaged, "a node stands in two places"}}

      assert {:ok, program} =
               Program.load(made([{:lit, 1}, {:lit, 2}, {:tuple, [0, 1]}]), %Dialect{})

      assert {:done, {1, 2}, _run} = Ampule.run(program)
    end

    test "has the calls that take the place of their caller where the compiler puts them" do
      loop = fn body -> [{0, [{[], nil, 0}]}, {0, [{[], nil, body}]}] end
      call = {:call, 1, [], true}

      # The last of a block, a branch of if and of case, and the right side of ||.
      for {nodes, body} <- [
            {[{:lit, 1}, call], 1},
            {[{:lit, 1}, {:lit, 2}, call, {:seq, {1, 2}}], 3},
            {[{:lit, 1}, {:lit, true}, {:lit, 2}, call, {:if, 1, 2, 3}], 4},
            {[{:lit, 1}, {:lit, 2}, call, {:case, 1, [{:pany, nil, 2}]}], 3},
            {[{:lit, 1}, {:lit, nil}, call, {:orelse, 1, 2}], 3}
          ] do
        assert {:ok, program} = Program.load(made(nodes, functions: loop.(body)), %Dialect{})
        assert {:done, 1, _run} = Ampule.run(program)
      end

      # Anywhere else the caller has more to do.
      for {nodes, body} <- [
            {[{:lit, 1}, call, {:lit, 2}, {:seq, {1, 2}}], 3},
            {[{:lit, 1}, call, {:tuple, [1]}], 2},
            {[{:lit, 1}, call, {:lit, 2}, {:lit, 3}, {:if, 1, 2, 3}], 4},
            {[{:lit, 1}, call, {:lit, 2}, {:orelse, 1, 2}], 3},
            {[{:lit, 1}, call, {:match, :pany, 1}], 2}
          ] do
        assert Program.load(made(nodes, functions: loop.(body)), %Dialect{}) ==
                 {:error,
                  {:damaged,
                   "a call takes the place of its caller where the caller has more to do"}}
      end
    end

    test "keeps the depth of calls counted" do
      # A function that calls itself in the middle of its work, written as if
      # that call were its last: with it the depth of calls would not be counted.
      source = "def down(n), do: 1 + down(n - 1)\ndown(1)"
      stored = Program.dump(compile!(source))

      forged =
        forge(stored, fn {nodes, functions, layout} ->
          at = Enum.find_index(Tuple.to_list(nodes), &match?({:call, 1, _ids, false}, &1))
          {:call, 1, ids, false} = elem(nodes, at)
          {put_elem(nodes, at, {:call, 1, ids, true}), functions, layout}
        end)

      assert Program.load(forged, %Dialect{}) ==
               {:error,
                {:damaged, "a call takes the place of its caller where the caller has more to do"}}

      {:ok, program} = Program.load(stored, %Dialect{})
      assert {:error, %Ampule.Error{reason: :call_depth}, _run} = Ampule.run(program)
    end

    test "has no pattern of a list that is a rest and no element" do
      # What [ | rest] would be if it could be written. The machine goes on to
      # the rest without a step and without asking for a list, so a function
      # with a hundred thousand of them inside each other took half a
      # millisecond for every step. The function here calls itself for ever.
      loop = fn pattern ->
        nodes = [{:lit, 0}, {:call, 1, [0], false}, {:var, 0}, {:call, 1, [2], true}]
        made(nodes, functions: [{0, [{[], nil, 1}]}, {1, [{[pattern], nil, 3}]}])
      end

      inside = fn depth, wrap ->
        Enum.reduce(1..depth, {:pvar, 0}, fn _level, rest -> wrap.(rest) end)
      end

      for depth <- [1, 2, 1_000] do
        assert Program.load(loop.(inside.(depth, &{:plist, [], &1})), %Dialect{}) ==
                 {:error, {:damaged, "a pattern of a list has a rest and no element"}}
      end

      # Wherever a pattern stands, and whatever it stands in.
      rest = {:plist, [], :pany}

      for pattern <- [
            {:plist, [rest], nil},
            {:plist, [:pany], rest},
            {:ptuple, 1, [rest]},
            {:pmap, [{1, rest}]},
            {:pboth, :pany, rest}
          ] do
        assert Program.load(loop.(pattern), %Dialect{}) ==
                 {:error, {:damaged, "a pattern of a list has a rest and no element"}}
      end

      for node <- [
            {:match, rest, 0},
            {:case, 0, [{rest, nil, 1}]},
            {:with, {{rest, nil, 0}}, 1, nil}
          ] do
        assert Program.load(made([{:lit, 0}, {:lit, 1}, node]), %Dialect{}) ==
                 {:error, {:damaged, "a pattern of a list has a rest and no element"}}
      end

      # The compiler cannot be asked for one. What it does write is taken, and
      # is paid for: a rest behind an element costs the step of that element.
      assert {:error, [_diagnostic]} = Ampule.compile("[ | rest] = [1]", %Dialect{})

      steps = fn pattern ->
        nodes =
          List.duplicate({:lit, 1}, 100) ++
            [{:list, Enum.to_list(0..99)}, {:call, 1, [100], false}, {:lit, 2}]

        functions = [{0, [{[], nil, 101}]}, {1, [{[pattern], nil, 102}]}]
        assert {:ok, program} = Program.load(made(nodes, functions: functions), %Dialect{})
        assert {:done, 2, run} = Ampule.run(program)
        run.steps
      end

      assert steps.(inside.(100, &{:plist, [:pany], &1})) == steps.({:pvar, 0}) + 100
    end

    test "has no node and no function that is larger than a script can write it" do
      # The machine tries the clauses of a function, of a case and of a with in
      # one piece, and the text of a script is what holds that work. A stored
      # program has no text, so each of its nodes and functions is held to
      # what the limit on that text lets a script write: two parts for a byte,
      # and 1,024 more.
      limits = [source_bytes: 100]
      most = 2 * 100 + 1_024
      load = &Program.load(&1, %Dialect{}, limits: limits)
      refusal = {:error, {:damaged, "a node or a function is larger than a script can write it"}}

      # A pattern of many elements: the node, the pattern, and a part for each.
      wide = fn count ->
        made([{:lit, 0}, {:match, {:plist, List.duplicate(:pany, count), nil}, 0}])
      end

      # A pattern of many levels: a tuple and its element for each.
      deep = fn depth ->
        pattern = Enum.reduce(1..depth, :pany, fn _level, inner -> {:ptuple, 1, [inner]} end)
        made([{:lit, 0}, {:match, pattern, 0}])
      end

      # A guard of many levels, in the one clause of a case.
      guarded = fn depth ->
        guard = Enum.reduce(1..depth, {:lit, true}, fn _level, inner -> {:op1, :not, inner} end)
        made([{:lit, 0}, {:lit, 1}, {:case, 0, [{:pany, guard, 1}]}])
      end

      # A case of many clauses, of which the last is the one: three parts each.
      clauses = fn count ->
        bodies = List.duplicate({:lit, 1}, count)
        others = for body <- 1..(count - 1)//1, do: {{:plit, 1}, nil, body}
        made([{:lit, 0}] ++ bodies ++ [{:case, 0, others ++ [{:pany, nil, count}]}])
      end

      # A function of many clauses.
      function = fn count ->
        bodies = List.duplicate({:lit, 1}, count)
        defined = {0, for(body <- 0..(count - 1), do: {[], nil, body})}
        made(bodies ++ [{:lit, 0}], functions: [{0, [{[], nil, count}]}, defined])
      end

      # A list of many elements, which are nodes, and a block of many expressions.
      long = fn count ->
        made(List.duplicate({:lit, 1}, count) ++ [{:list, Enum.to_list(0..(count - 1))}])
      end

      row = fn count ->
        ids = List.to_tuple(Enum.to_list(0..(count - 1)))
        made(List.duplicate({:lit, 1}, count) ++ [{:seq, ids}])
      end

      for {build, fits} <- [
            {wide, most - 2},
            {deep, div(most - 1, 2)},
            {guarded, most - 4},
            {clauses, div(most, 3)},
            {function, div(most - 1, 2)},
            {long, most - 1},
            {row, most - 1}
          ] do
        assert {:ok, _program} = load.(build.(fits))
        assert load.(build.(fits + 1)) == refusal
        # The limit is the one of the dialect that the program is loaded for.
        assert {:ok, _program} = Program.load(build.(fits + 1), %Dialect{})
      end

      # So one choice costs no more steps than that, whatever was stored.
      {:ok, program} = load.(clauses.(div(most, 3)))
      assert {:done, 1, run} = Ampule.run(program)
      assert run.steps in div(most, 3)..most

      # What a script writes is below it, also when the script is as long as
      # it may be: three parts in two bytes, and the 513 of &name/255.
      every = %Dialect{features: Dialect.features()}
      parts = fn count, part -> Enum.map_join(1..count, ",", fn _n -> part end) end

      for source <- [
            "<<#{parts.(400, "a")}>> = 1",
            "<<#{parts.(400, "1")}>>",
            "[#{parts.(400, "a")}] = 1",
            "case 1 do\n#{String.duplicate("1->1\n", 200)}end",
            "def f(a) when a in [#{parts.(400, "1")}], do: a\nf(1)",
            "def f(#{parts.(255, "_")}), do: 1\n&f/255"
          ] do
        limits = [source_bytes: byte_size(source)]
        assert {:ok, program} = Ampule.compile(source, every, limits: limits)
        assert Program.load(Program.dump(program), every, limits: limits) == {:ok, program}
      end
    end
  end

  # Names can be found that all hash the same in a map of the BEAM, which keeps
  # them in one row and goes through the row for each of them (see
  # Ampule.Test.Colliding). Whoever writes a stored program chooses its names.
  # With the doubles taken out by Enum.uniq/1, which keeps what it has seen in a
  # map, 30,000 such names of the context took a load 4 seconds, and 79 ms
  # when they were other names.
  describe "8,000 names that hash the same load as fast as others" do
    defp other_names(names) do
      for name <- names do
        last = if binary_part(name, 15, 1) == "q", do: "r", else: "q"
        binary_part(name, 0, 15) <> last
      end
    end

    defp fastest_load(stored, dialect) do
      1..3
      |> Enum.map(fn _ ->
        {micros, result} = :timer.tc(fn -> Program.load(stored, dialect) end)
        {div(micros, 1_000), result}
      end)
      |> Enum.min_by(&elem(&1, 0))
    end

    # Gives what the load of the names with one hash gave, and what the load
    # of the others gave.
    defp same_hash_and_others(build, dialect \\ %Dialect{}) do
      names = Colliding.names(8_000)
      others = other_names(names)

      assert Colliding.in_one_row?(names)
      refute Colliding.in_one_row?(others)

      {ms, result} = fastest_load(build.(names), dialect)
      {other_ms, other_result} = fastest_load(build.(others), dialect)
      assert ms <= 3 * other_ms + 50
      {names, result, others, other_result}
    end

    # Every name twice, in nodes that a list holds.
    defp twice(names, node) do
      nodes = for name <- names ++ names, do: node.(name)
      made(nodes ++ [{:list, Enum.to_list(0..(length(nodes) - 1))}])
    end

    test "as names of the context" do
      {names, result, others, other_result} =
        same_hash_and_others(&twice(&1, fn name -> {:context, name} end))

      assert result == {:error, {:missing, for(name <- Enum.sort(names), do: {:context, name})}}

      assert other_result ==
               {:error, {:missing, for(name <- Enum.sort(others), do: {:context, name})}}
    end

    test "as the fields of a struct" do
      build = fn names ->
        count = length(names)
        ids = Enum.to_list(0..(count - 1))
        made(List.duplicate({:lit, 0}, count) ++ [{:struct, ids, {"Name", names}}])
      end

      {_names, result, _others, other_result} = same_hash_and_others(build)

      assert result == {:error, {:missing, [struct: "Name"]}}
      assert other_result == result

      # A field that stands twice is still found.
      [first | _rest] = names = Colliding.names(8_000)

      doubled =
        made(
          List.duplicate({:lit, 0}, 8_001) ++
            [{:struct, Enum.to_list(0..8_000), {"Name", names ++ [first]}}]
        )

      assert Program.load(doubled, %Dialect{}) ==
               {:error, {:damaged, "a struct has a field twice"}}
    end

    test "as the events of handlers" do
      build = fn names ->
        count = length(names)
        handlers = for body <- 0..(count - 1), do: {1, [{[:pany], nil, body}]}

        made(List.duplicate({:lit, 0}, count + 1),
          functions: [{0, [{[], nil, count}]} | handlers],
          handlers: Enum.with_index(names, 1)
        )
      end

      {names, result, others, other_result} = same_hash_and_others(build)

      assert result == {:error, {:missing, for(name <- Enum.sort(names), do: {:event, name})}}

      assert other_result ==
               {:error, {:missing, for(name <- Enum.sort(others), do: {:event, name})}}

      # An event that has two handlers is still found.
      [first | rest] = Colliding.names(8_000)

      assert Program.load(build.([first | rest] ++ [first]), %Dialect{}) ==
               {:error, {:damaged, "an event has two handlers"}}
    end

    test "as atoms, where scripts cannot make up atoms" do
      {names, result, others, other_result} =
        same_hash_and_others(&twice(&1, fn name -> {:atom, name} end), %Dialect{atoms: :declared})

      # Each once, in the order in which the code has them.
      assert result == {:error, {:missing, for(name <- names, do: {:atom, name})}}
      assert other_result == {:error, {:missing, for(name <- others, do: {:atom, name})}}
    end
  end

  describe "the names of the variables of a stored program" do
    test "are no more in one function than a script can write" do
      dialect = %Dialect{limits: Limits.new(source_bytes: 2_000)}
      program = compile!("a = 1\na + 2", dialect: dialect)
      {file, code, debug, modules} = content(Program.dump(program))
      {slot, "a", from, to} = Enum.find(debug.slots[0], &(elem(&1, 1) == "a"))

      # The same variable by the same name, from other nodes on: a report
      # would look through all of them, and sort them.
      named = fn count ->
        names = for extra <- 1..count, do: {slot, "a", from - extra, to + extra}
        stored({file, code, %{debug | slots: %{debug.slots | 0 => names}}, modules})
      end

      assert {:ok, _program} = Program.load(named.(2_000), dialect)

      assert Program.load(named.(2_001), dialect) ==
               {:error,
                {:damaged, "a function has more names of variables than a script can write"}}
    end

    test "are fewer than the bytes of the script that binds the most of them" do
      # Nothing binds a name in fewer bytes than a= does.
      source = String.duplicate("a=", 999) <> "1"
      dialect = %Dialect{limits: Limits.new(source_bytes: 2_000)}
      program = compile!(source, dialect: dialect)

      assert length(program.debug.slots[0]) == 999
      assert Program.load(Program.dump(program), dialect) == {:ok, program}
    end
  end

  describe "the functions of the library that a stored program brings along" do
    @library ~S"""
    words = Enum.map(["a", "b"], &String.upcase/1)
    sum = Enum.reduce([1, 2, 3], 0, fn n, sum -> n + sum end)
    {words, sum, "abc" =~ ~r/b/, then(sum, fn n -> n + 1 end), Enum.sort_by([3, 1, 2], &(-&1))}
    """

    setup do
      program = compile!(@library, dialect: %Dialect{features: Dialect.features()})
      %{program: program, stored: Program.dump(program), dialect: program.dialect}
    end

    test "are those that the compiler gives", %{
      program: program,
      stored: stored,
      dialect: dialect
    } do
      {_file, {_nodes, functions, layout}, _debug, _modules} = content(stored)
      {_script_nodes, script_functions, names, [], [], []} = layout

      assert "Enum.map/2" in names
      assert "Regex.matches/2" in names
      assert tuple_size(functions) == script_functions + length(names)
      assert Program.load(stored, dialect) == {:ok, program}
      assert {:done, {["A", "B"], 6, true, 7, [3, 2, 1]}, _run} = Ampule.run(program)
    end

    test "are refused when one of them does something else", %{stored: stored, dialect: dialect} do
      {_file, {nodes, _functions, layout}, _debug, _modules} = content(stored)
      behind = elem(layout, 0)..(tuple_size(nodes) - 1)

      # Every node behind the code of the script, changed into another node
      # that the verifier takes.
      for at <- behind, elem(elem(nodes, at), 0) in [:lit, :var, :atom] do
        forged =
          forge(stored, fn {nodes, functions, layout} ->
            {put_elem(nodes, at, {:lit, "something else"}), functions, layout}
          end)

        assert {at, Program.load(forged, dialect)} == {at, {:error, :library}}
      end
    end

    test "are refused with a float where the compiler writes a whole number", %{
      stored: stored,
      dialect: dialect
    } do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)
      {script_nodes, script_functions, _names, [], [], []} = layout
      {script, behind} = nodes |> Tuple.to_list() |> Enum.split(script_nodes)
      {own, brought} = functions |> Tuple.to_list() |> Enum.split(script_functions)

      # For == the float 0.0 is the whole number 0, so the code behind the
      # script is held to that of the compiler with ===.
      changed =
        for(nodes <- floats(behind), do: {List.to_tuple(script ++ nodes), functions, layout}) ++
          for functions <- floats(brought), do: {nodes, List.to_tuple(own ++ functions), layout}

      results =
        for code <- changed, do: Program.load(stored({file, code, debug, modules}), dialect)

      assert length(results) > 200
      assert Enum.reject(results, &match?({:error, _reason}, &1)) == []
      # A number that is written out can be a float for the verifier.
      assert Enum.count(results, &(&1 == {:error, :library})) > 5
    end

    test "are refused when the script names them otherwise", %{stored: stored, dialect: dialect} do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)
      {script_nodes, script_functions, names, [], [], []} = layout
      [first, second | rest] = names

      swapped = {script_nodes, script_functions, [second, first | rest], [], [], []}

      assert Program.load(stored({file, {nodes, functions, swapped}, debug, modules}), dialect) ==
               {:error, :library}

      # What error reports show of them is the compiler's as well.
      for change <- [
            &Map.put(&1, :labels, put_elem(&1.labels, script_functions, "Enum.each/2")),
            &Map.put(&1, :places, put_elem(&1.places, script_nodes, {1, 1})),
            &Map.put(&1, :slots, Map.put(&1.slots, script_functions, [{0, "secret", 0, 9}]))
          ] do
        assert Program.load(
                 stored({file, {nodes, functions, layout}, change.(debug), modules}),
                 dialect
               ) ==
                 {:error, :library}
      end

      # And a node of the script is in a function of the script.
      owned = %{debug | owners: put_elem(debug.owners, 0, script_functions)}

      assert Program.load(stored({file, {nodes, functions, layout}, owned, modules}), dialect) ==
               {:error,
                {:damaged, "the code of the script is said to be in a function of the library"}}
    end

    test "are refused when the code of the script is said to end somewhere else", %{
      stored: stored,
      dialect: dialect
    } do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)
      {script_nodes, script_functions, names, [], [], []} = layout

      for {nodes_of_script, functions_of_script, names} <- [
            {0, script_functions, names},
            {script_nodes - 1, script_functions, names},
            {script_nodes + 1, script_functions, names},
            {tuple_size(nodes), script_functions, names},
            {script_nodes, script_functions - 1, ["Enum.count/1" | names]},
            {script_nodes, script_functions + 1, tl(names)},
            {script_nodes, tuple_size(functions), []},
            {0, 1, List.duplicate("Enum.map/2", tuple_size(functions) - 1)}
          ] do
        moved = {nodes_of_script, functions_of_script, names, [], [], []}

        assert {:error, reason} =
                 Program.load(stored({file, {nodes, functions, moved}, debug, modules}), dialect)

        assert reason == :library or match?({:damaged, _why}, reason)
      end
    end

    test "are refused when there is one that the script does not call", %{
      stored: stored,
      dialect: dialect
    } do
      {file, {nodes, functions, layout}, debug, modules} = content(stored)
      {script_nodes, script_functions, names, [], [], []} = layout
      count = tuple_size(nodes)

      # One more function behind the others, which does what a script cannot do
      # in a dialect without raise.
      nodes =
        nodes
        |> Tuple.insert_at(count, {:lit, "x"})
        |> Tuple.insert_at(count + 1, {:op1, :raise, count})

      functions = Tuple.insert_at(functions, tuple_size(functions), {0, [{[], nil, count + 1}]})
      layout = {script_nodes, script_functions, names ++ ["Enum.count/1"], [], [], []}
      last = tuple_size(functions) - 1

      debug = %{
        debug
        | places:
            debug.places |> Tuple.insert_at(count, {1, 1}) |> Tuple.insert_at(count + 1, {1, 1}),
          owners:
            debug.owners |> Tuple.insert_at(count, last) |> Tuple.insert_at(count + 1, last),
          labels: Tuple.insert_at(debug.labels, last, "Enum.count/1"),
          spaces: Tuple.insert_at(debug.spaces, last, last),
          units: Tuple.insert_at(debug.units, last, 0)
      }

      assert Program.load(stored({file, {nodes, functions, layout}, debug, modules}), dialect) ==
               {:error, :library}
    end

    test "are not a way around the dialect" do
      # What the reviewer of version 0.1.0 did: the code of a script, said to
      # be code of the library, which is not looked up in the dialect. Here it
      # reads the field of a ticket that the dialect keeps to itself.
      read = [
        {:lit, "somebody"},
        {:command, "ticket", [0]},
        {:match, {:pstruct, "Ticket", [{"owner", {:pvar, 0}}]}, 1},
        {:var, 0},
        {:seq, {2, 3}}
      ]

      assert Program.load(made(read), Toolbox) ==
               {:error, {:missing, [{:field, "Ticket", "owner"}]}}

      for opts <- [
            [script_nodes: 0],
            [script_nodes: 2],
            [functions: [{0, [{[], nil, 1}]}, {0, [{[], nil, 4}]}], names: ["Enum.count/1"]]
          ] do
        assert {:error, reason} = Program.load(made(read, opts), Toolbox)
        assert reason == :library or match?({:damaged, _why}, reason)
      end

      # The same for a feature that is switched off, and for a module of the
      # library that the dialect does not have.
      bare = %Dialect{features: [], library: []}
      raises = [{:lit, "x"}, {:op1, :raise, 0}]
      upcases = [{:lit, "x"}, {:lib, "String.upcase", [0]}]

      assert Program.load(made(raises), bare) == {:error, {:missing, [feature: :raise]}}
      assert Program.load(made(upcases), bare) == {:error, {:missing, [library: "String"]}}

      for nodes <- [raises, upcases], opts <- [[script_nodes: 0], [script_nodes: 1]] do
        assert {:error, {:damaged, _why}} = Program.load(made(nodes, opts), bare)
      end
    end

    test "leave the functions that only the library calls to the library" do
      # They count on what the code of the library hands them: one of them
      # puts a whole text into the message of an error.
      for {name, arguments} <- [{"Ampule.refuse", 3}, {"Ampule.list", 1}, {"Ampule.concat", 2}],
          Ampule.Library.native(name, arguments) != nil do
        nodes =
          for(_ <- 1..arguments, do: {:lit, "x"}) ++
            [{:lib, name, Enum.to_list(0..(arguments - 1))}]

        assert Program.load(made(nodes), %Dialect{}) ==
                 {:error, {:damaged, "a call names a function of the library that is not there"}}
      end

      # A function value of a script is not a function of the library either.
      {file, {nodes, functions, layout}, debug, modules} =
        content(Program.dump(compile!("f = fn x, _y -> x end\nEnum.map([1], &f.(&1, 2))")))

      # The first function behind the script is Enum.map/2.
      at = Enum.find_index(Tuple.to_list(nodes), &match?({:fn, _function, 2, _kept}, &1))
      {:fn, _function, 2, kept} = elem(nodes, at)
      forged = put_elem(nodes, at, {:fn, elem(layout, 1), 2, kept})

      assert {:error, {:damaged, why}} =
               Program.load(
                 stored({file, {forged, functions, layout}, debug, modules}),
                 %Dialect{}
               )

      assert why == "a function value of the script is a function of the library"
    end

    test "is every function of the library that a script can call" do
      # Each one alone and all of them together come back as the program that
      # the compiler made, whatever the dialect has of atoms and limits.
      dialect = %Dialect{features: Dialect.features()}

      narrow = %{
        dialect
        | vocabulary: [:ok, :error],
          limits: Limits.new(value_bytes: 4_096, integer_bits: 64)
      }

      calls =
        for module <- ["Kernel" | Ampule.Library.modules()],
            {name, arity} <- Ampule.Library.functions(module),
            Ampule.Library.lookup(module, name, arity) == :script do
          arguments = Enum.map_join(1..arity//1, ", ", fn _ -> "nil" end)

          if module == "Kernel",
            do: "#{name}(#{arguments})",
            else: "#{module}.#{name}(#{arguments})"
        end

      assert length(calls) > 40

      for source <- [Enum.join(calls, "\n") | calls], dialect <- [dialect, narrow] do
        program = compile!(source, dialect: dialect)
        assert {source, Program.load(Program.dump(program), dialect)} == {source, {:ok, program}}
      end
    end
  end

  describe "the blocks of a stored program" do
    test "have keys of the type that the dialect declares for their entry" do
      dialect = Blocks.dialect()
      {:ok, program} = Ampule.compile("route \"internal\" do\n  1\nend", dialect)
      {file, {nodes, functions, layout}, debug, modules} = content(Program.dump(program))

      {script_nodes, script_functions, names, [{"route", "internal", index}], handlers, units} =
        layout

      keyed = fn key ->
        layout = {script_nodes, script_functions, names, [{"route", key, index}], handlers, units}
        Program.load(stored({file, {nodes, functions, layout}, debug, modules}), dialect)
      end

      assert {:ok, %Program{}} = keyed.("internal")
      assert {:ok, %Program{}} = keyed.("another")

      for key <- [5, String.duplicate("k", 5_000), {:atom, "made_up"}] do
        assert {key, keyed.(key)} == {key, {:error, {:missing, [entry: "route"]}}}
      end
    end

    test "have a label that a report can show, whatever their key holds" do
      # The label of a block names its key, and a key is any text. The loader
      # refuses a label with a character that steers a terminal, so the
      # compiler writes such a character as a script writes it.
      dialect = Blocks.dialect()

      for {key, written, label} <- [
            {"a\e[2J\tb", ~S|"a\e[2J\tb"|, ~S|route "a\e[2J\tb"|},
            {"a\u{85}\u{9B}\u{202E}\u{2028}\u{200F}", ~S|"a\u{85}\u{9B}\u{202E}\u{2028}\u{200F}"|,
             "route <<97, 194, 133, 194, 155, 226, 128, 174, 226, 128, 168, 226, 128, 143>>"}
          ] do
        program = compile!("route #{written} do\n  hd(1)\nend", dialect: dialect)

        assert Program.entries(program) == [{:route, key}]
        assert Program.load(Program.dump(program), dialect) == {:ok, program}

        assert {:error, error, _run} =
                 Ampule.run(program, entry: {:route, key}, context: @context)

        assert error.report.at.in == label
        assert Ampule.Report.plain?(label)
      end
    end
  end
end
