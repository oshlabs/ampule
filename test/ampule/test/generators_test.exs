defmodule Ampule.Test.GeneratorsTest do
  @moduledoc false
  # The fuzz tests are as good as the scripts they are given. These tests hold
  # the generators to what the fuzz tests need from them: every operation of the
  # language, every way a run can end, and scripts that get somewhere.
  use ExUnit.Case, async: true

  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Symbol
  alias Ampule.Test.Blocks
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Toolbox

  doctest Ampule.Test.Generators

  # What the compiler can put into a program. An operation that is added to the
  # language is added to the generators and to this list.
  @operations [
    "!",
    "!=",
    "!==",
    "&&",
    "*",
    "+",
    "++",
    "-",
    "--",
    "/",
    "<",
    "<<>>",
    "<<>> with a size that is worked out",
    "<=",
    "<>",
    "==",
    "===",
    "=~",
    ">",
    ">=",
    "a binary segment",
    "a block of statements",
    "a call",
    "a call in tail position",
    "a call into the library",
    "a call of a command",
    "a call of an effect",
    "a call of a function value",
    "a call of a function value in tail position",
    "a float",
    "a function with several clauses",
    "a guard",
    "a guard with alternatives",
    "a handler",
    "a handler without the value of its event",
    "a list",
    "a list in a guard",
    "a list with a tail",
    "a map",
    "a map with changes",
    "a pattern for a list",
    "a pattern for a list with a tail",
    "a pattern for a map",
    "a pattern for a map with a pinned key",
    "a pattern for a struct",
    "a pattern for a text with a start",
    "a pattern for a tuple",
    "a pattern for bits",
    "a pattern for bits with a size from a variable",
    "a pattern that is _",
    "a pattern that is a literal",
    "a pattern that is a pinned variable",
    "a pattern that is a script atom",
    "a pattern that is a variable",
    "a pattern that is a variable again",
    "a pattern that is two patterns",
    "a range",
    "a range in a guard",
    "a range with a step",
    "a regular expression",
    "a script atom",
    "a struct",
    "a struct with changes",
    "a text",
    "a text with values in it",
    "a tuple",
    "a tuple in a guard",
    "a utf8 segment",
    "a value of the context",
    "a value of the context in a guard",
    "a variable",
    "a whole number",
    "abs",
    "access",
    "an atom of the vocabulary",
    "an integer segment",
    "an operation in a guard",
    "and",
    "and in a guard",
    "byte_size",
    "case",
    "cond",
    "div",
    "elem",
    "fn",
    "hd",
    "if",
    "in",
    "is_atom",
    "is_binary",
    "is_boolean",
    "is_float",
    "is_function",
    "is_integer",
    "is_list",
    "is_map",
    "is_map_key",
    "is_nil",
    "is_number",
    "is_struct",
    "is_struct with a name",
    "is_tuple",
    "length",
    "map_size",
    "nil",
    "not",
    "or",
    "or in a guard",
    "pattern = value",
    "raise",
    "rem",
    "the sign +",
    "the sign -",
    "the value of a key",
    "the value of a key in a guard",
    "tl",
    "true or false",
    "tuple_size",
    "with",
    "with and else",
    "||"
  ]

  # How a run can end with an error in this part of the language.
  @reasons [
    :argument_cannot_leave,
    :argument_too_large,
    :bad_argument,
    :bad_result,
    :call_depth,
    :cannot_build,
    :command_failed,
    :comparison_too_large,
    :division_by_zero,
    :float_overflow,
    :improper_list,
    :invalid_struct,
    :list_too_large,
    :no_clause,
    :no_cond_clause,
    :no_field,
    :no_function_clause,
    :no_key,
    :no_match,
    :no_with_clause,
    :not_a_function,
    :not_a_key,
    :not_a_map,
    :not_a_number,
    :not_a_struct,
    :not_boolean,
    :not_for_text,
    :not_lists,
    :not_numbers,
    :not_ordered,
    :not_text,
    :not_whole_bytes,
    :not_whole_numbers,
    :number_too_large,
    :raised,
    :range_without_step,
    :result_cannot_leave,
    :result_too_large,
    :state_too_large,
    :struct_cannot_hold,
    :struct_too_large,
    :too_much_work,
    :value_too_large,
    :wrong_arity
  ]

  @limits [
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
  ]

  describe "script/0" do
    test "gives scripts that compile, with every operation of the language" do
      scripts = Generators.sample(Generators.script(), 200, 1)

      used =
        for source <- scripts, operation <- operations(compile!(source)), uniq: true do
          operation
        end

      assert Enum.sort(used) == Enum.sort(@operations)
    end

    test "gives scripts that end in every way a run can end" do
      # Each script runs under one of the limits, in turn. The rarest ending is
      # then reached by a few scripts, and not by one script five times.
      ends =
        Generators.script()
        |> Generators.sample(2_000, 1)
        |> Enum.zip(Stream.cycle(@limits))
        |> Enum.map(fn {source, limits} ->
          outcome = Ampule.run(compile!(source), limits: limits, context: Toolbox.context())

          case Host.drive(outcome) do
            {:done, _value, _run} -> :done
            {:paused, :budget, _run} -> :paused
            {:paused, {:quota, :notify}, _run} -> :quota
            {:error, error, _run} -> error.reason
          end
        end)

      counts = Enum.frequencies(ends)

      assert Enum.sort(Map.keys(counts) -- [:done, :paused, :quota]) == @reasons
      assert counts.quota > 0

      # A generator whose scripts all fail at their first operation tests little.
      # About one in six of these runs ends well, and about one in six is still
      # running when its steps are used up.
      assert counts.done > length(ends) / 10
      assert counts.paused > length(ends) / 10
    end
  end

  describe "script/0 with event/0" do
    test "gives runs that an event reaches, and handlers that get somewhere" do
      scripts = Generators.sample(Generators.script(), 300, 7)
      events = Generators.sample(Generators.event(), 300, 7)

      ends =
        for {source, {event, value}} <- Enum.zip(scripts, events) do
          program = compile!(source)
          handled? = Atom.to_string(event) in program.needs.events

          case Ampule.run(program, limits: [run_steps: 20_000], context: Toolbox.context()) do
            {:waiting, _request, run} -> taken(Ampule.signal(run, event, value), handled?)
            _no_wait -> :no_wait
          end
        end

      counts = Enum.frequencies(ends)

      assert Enum.sort(Map.keys(counts)) == [
               :bad_event,
               :handler_done,
               :handler_failed,
               :handler_paused,
               :handler_waits,
               :no_handler,
               :no_wait
             ]

      # One run in three waits where the event reaches it, and half of those
      # have a handler for it that runs.
      assert counts.no_wait < 220
      assert counts.handler_waits > 15
      assert counts.no_handler > 15
      assert counts.bad_event > 5
    end

    test "gives every event, with values that it takes and values that it does not" do
      events = Generators.sample(Generators.event(), 300, 7)
      program = compile!(~S|ask("a")|)
      {:waiting, _request, run} = Ampule.run(program, context: Toolbox.context())

      taken =
        for {event, value} <- events, uniq: true do
          case Ampule.signal(run, event, value) do
            {:done, nil, _run} -> {event, :taken}
            {:error, %{reason: :bad_event}, _run} -> {event, :refused}
          end
        end

      assert Enum.sort(taken) ==
               [poke: :refused, poke: :taken, stop: :refused, stop: :taken] ++
                 [tick: :refused, tick: :taken]

      refused =
        Enum.count(events, fn {event, value} ->
          match?({:error, _error, _run}, Ampule.signal(run, event, value))
        end)

      assert refused in 30..100
    end
  end

  describe "blocks/0" do
    test "gives scripts that compile, with blocks of every kind and handlers" do
      programs =
        for source <- Generators.sample(Generators.blocks(), 100, 7) do
          compile!(source, Blocks.dialect())
        end

      kinds =
        for program <- programs, entry <- Program.entries(program), uniq: true do
          case entry do
            {name, %Symbol{}} -> {name, :script_atom}
            {name, key} when is_binary(key) -> {name, :text}
            {name, key} when is_integer(key) -> {name, :number}
            {name, key} when is_atom(key) -> {name, :atom}
            name -> name
          end
        end

      assert Enum.sort(kinds) ==
               [:main, {:mode, :atom}, {:mode, :script_atom}, {:route, :text}, {:step, :number}]

      assert programs |> Enum.map(&length(Program.entries(&1))) |> Enum.uniq() |> Enum.sort() ==
               [1, 2, 3, 4]

      used = for program <- programs, operation <- operations(program), uniq: true, do: operation

      assert ["a block", "a block without a key", "a handler"] -- used == []
      assert @operations -- used == []
    end

    test "gives blocks that end in many ways" do
      ends =
        for source <- Generators.sample(Generators.blocks(), 60, 7),
            program = compile!(source, Blocks.dialect()),
            entry <- Program.entries(program) do
          outcome =
            Ampule.run(program,
              entry: entry,
              limits: [run_steps: 20_000],
              context: Toolbox.context()
            )

          case Host.drive(outcome) do
            {:done, _value, _run} -> :done
            {:paused, _why, _run} -> :paused
            {:error, _error, _run} -> :error
          end
        end

      counts = Enum.frequencies(ends)

      assert counts.done > length(ends) / 10
      assert counts.paused > length(ends) / 10
      assert counts.error > length(ends) / 10
    end
  end

  describe "expression/0" do
    test "gives scripts without mistakes of kind" do
      scripts = Generators.sample(Generators.expression(), 300, 2)

      ends =
        for source <- scripts do
          case Host.finish(Ampule.run(compile!(source), context: Toolbox.context())) do
            {:done, _value, _run} -> :done
            {:error, error, _run} -> error.reason
          end
        end

      assert Enum.uniq(ends) -- [:done, :division_by_zero, :float_overflow] == []
      assert Enum.count(ends, &(&1 == :done)) > 200
    end

    test "uses every operation that needs no function of the script" do
      used =
        for source <- Generators.sample(Generators.expression(), 800, 2),
            operation <- operations(compile!(source)),
            uniq: true do
          operation
        end

      # A function value that calls a function value last, in an expression of
      # the main flow, makes a tail call there.
      assert @operations -- used == [
               "a call",
               "a call in tail position",
               "a handler",
               "a handler without the value of its event",
               "a value of the context",
               "a value of the context in a guard",
               "raise"
             ]
    end
  end

  describe "noise/0 and damaged/0" do
    test "give texts that are mostly refused, each for a reason" do
      for generator <- [Generators.noise(), Generators.damaged()] do
        texts = Generators.sample(generator, 300, 3)
        assert Enum.all?(texts, &is_binary/1)

        messages =
          for text <- texts, {:error, [diagnostic]} <- [Ampule.compile(text, Toolbox)] do
            diagnostic.message
          end

        assert length(messages) > 200
        assert length(Enum.uniq(messages)) > 25
        assert "the script is not valid UTF-8 text" in messages
      end
    end

    test "most damaged scripts do not compile" do
      damaged = Generators.sample(Generators.damaged(), 50, 4)
      assert Enum.count(damaged, &match?({:ok, _program}, Ampule.compile(&1, Toolbox))) < 25
    end
  end

  describe "modular/1 and built/1" do
    @names ["Alpha", "Beta.Gamma", "Tools_2"]

    test "give a script and the same script with its functions in three modules" do
      sizes =
        for kind <- [:script, :blocks],
            dialect = if(kind == :script, do: Toolbox, else: Blocks.dialect()),
            {script, split, modules} <- Generators.sample(Generators.modular(kind), 40, 5) do
          whole = compile!(script, dialect)
          built = compile!(split, dialect, modules)

          assert Enum.map(built.modules, & &1.name) == @names
          assert Program.entries(whole) == Program.entries(built)

          # The functions have left the script: what it needs now is import.
          assert :def in whole.needs.features and :import not in whole.needs.features
          assert :import in built.needs.features and :def not in built.needs.features
          assert whole.needs.features -- [:def] == built.needs.features -- [:import]
          assert Map.delete(whole.needs, :features) == Map.delete(built.needs, :features)

          # Every function of the script is in one of the modules, once.
          clauses = &length(Regex.scan(~r/^defp? /m, &1))
          functions = for name <- @names, do: clauses.(modules[name])
          assert Enum.sum(functions) == clauses.(script)
          functions
        end

      # The functions are spread over the modules, differently every time.
      assert length(Enum.uniq(sizes)) > 25
      assert Enum.all?(0..2, fn at -> Enum.count(sizes, &(Enum.at(&1, at) > 0)) > 70 end)
    end

    test "give scripts that do the same with their functions in modules" do
      for {script, split, modules} <- Generators.sample(Generators.modular(), 30, 9) do
        run = fn program ->
          program
          |> Ampule.run(limits: [run_steps: 5_000, call_depth: 100], context: Toolbox.context())
          |> Host.drive()
        end

        {kind, _what, one} = run.(compile!(script))
        {other_kind, _what, other} = run.(compile!(split, Toolbox, modules))
        assert {kind, one.steps} == {other_kind, other.steps}
      end
    end

    test "modular/1 writes a function with defp where only its own module names it" do
      scripts = Generators.sample(Generators.modular(), 200, 11)

      private =
        for {_script, _split, modules} <- scripts,
            {_name, text} <- modules,
            [_whole, name] <- Enum.uniq(Regex.scan(~r/^defp (\w+)\(/m, text)) do
          # Whether the module names its private function outside of the
          # function itself: only then can a run get to it.
          [_first | later] = String.split(text, ~r/(?<![\w.&])#{name}\(/)
          length(later) > length(Regex.scan(~r/^defp #{name}\(/m, text))
        end

      # Most scripts have such a function, and a good part of them are called.
      assert length(private) > 200
      assert Enum.count(private, & &1) > 40
    end

    test "hidden/1 gives scripts that call a private function of a module" do
      for kind <- [:script, :blocks],
          {split, modules, {module, name}} <- Generators.sample(Generators.hidden(kind), 40, 2) do
        dialect = if kind == :script, do: Toolbox, else: Blocks.dialect()
        assert modules[module] =~ ~r/^defp #{name}\(/m
        refute modules[module] =~ ~r/^def #{name}\(/m

        assert {:error, [diagnostic]} =
                 Ampule.compile(split, dialect, loader: &Map.fetch(modules, &1))

        assert diagnostic.message =~ name
      end
    end

    test "built/1 gives a script with its modules one time in two" do
      for kind <- [:script, :blocks] do
        dialect = if kind == :script, do: Toolbox, else: Blocks.dialect()
        scripts = Generators.sample(Generators.built(kind), 100, 3)

        with_modules =
          Enum.count(scripts, fn {source, modules} ->
            program = compile!(source, dialect, modules)
            assert length(program.modules) == map_size(modules)
            assert map_size(modules) in [0, 3]
            modules != %{}
          end)

        assert with_modules in 30..70
      end
    end
  end

  describe "damaged_modules/0" do
    test "gives scripts with a module that is mostly refused, in the module" do
      scripts = Generators.sample(Generators.damaged_modules(), 300, 3)

      ends =
        for {source, modules} <- scripts do
          assert Map.keys(modules) == @names

          case Ampule.compile(source, Toolbox, loader: &Map.fetch(modules, &1)) do
            {:ok, _program} -> :compiles
            {:error, [%{module: nil}]} -> :in_the_script
            {:error, [%{module: module} = diagnostic]} when module in @names -> diagnostic.message
          end
        end

      counts = Enum.frequencies(ends)

      # A module that has lost a function is a mistake of the script that calls it.
      assert counts.compiles in 1..40
      assert counts.in_the_script in 1..40
      assert length(Enum.uniq(ends)) > 40
      assert "the module is not valid UTF-8 text" in ends

      assert Enum.any?(ends, fn text ->
               is_binary(text) and text =~ "a script module is one defmodule"
             end)

      assert "a script module holds functions, and this is none" in ends
    end
  end

  describe "limits/0 and slices/0" do
    test "give limits that Ampule.Limits takes, and the ones these tests run with" do
      limits = Generators.sample(Generators.limits(), 100, 5)

      assert Enum.sort(Enum.uniq(limits)) == Enum.sort(@limits)
      assert Enum.all?(limits, &match?(%Limits{}, Limits.new(&1)))
    end

    test "give steps for one call or more" do
      for slices <- Generators.sample(Generators.slices(), 100, 6) do
        assert slices != []
        assert Enum.all?(slices, &(is_integer(&1) and &1 > 0))
      end
    end
  end

  describe "sample/3" do
    test "gives the same values for the same seed, and others for another" do
      assert Generators.sample(Generators.script(), 5, 7) ==
               Generators.sample(Generators.script(), 5, 7)

      assert Generators.sample(Generators.script(), 5, 7) !=
               Generators.sample(Generators.script(), 5, 8)

      assert length(Generators.sample(Generators.noise(), 12, 7)) == 12
    end
  end

  # What an event did to a run that waited.
  defp taken({:done, nil, _run}, false), do: :no_handler
  defp taken({:error, %{reason: :bad_event}, _run}, _handled?), do: :bad_event
  defp taken({:waiting, _request, _run}, true), do: :handler_waits
  defp taken({:done, _value, _run}, true), do: :handler_done
  defp taken({:paused, _why, _run}, true), do: :handler_paused
  defp taken({:error, _error, _run}, true), do: :handler_failed

  defp compile!(source, dialect \\ Toolbox, modules \\ %{}) do
    case Ampule.compile(source, dialect, loader: &Map.fetch(modules, &1)) do
      {:ok, program} -> program
      {:error, [diagnostic]} -> flunk(Ampule.Diagnostic.format(diagnostic) <> "\n\n" <> source)
    end
  end

  # The operations in the code of a program, in words.
  defp operations(program) do
    # The code of the library that a program calls comes after the code of its
    # script, and is not what the script wrote.
    {nodes, functions, layout, _names, _tables} = program.code
    {script_nodes, script_functions, library, blocks, handlers, _modules} = layout

    of_nodes =
      for node <- nodes |> Tuple.to_list() |> Enum.take(script_nodes),
          operation <- words(own(node, script_functions, library)) do
        operation
      end

    of_functions =
      for {_arity, clauses} <- functions |> Tuple.to_list() |> Enum.take(script_functions),
          operation <- function(clauses) do
        operation
      end

    Enum.uniq(of_nodes ++ of_functions ++ starts(blocks, handlers, functions))
  end

  # The blocks and the handlers of a script.
  defp starts(blocks, handlers, functions) do
    for({_name, key, _index} <- blocks) do
      if key == nil, do: "a block without a key", else: "a block"
    end ++
      for {_event, index} <- handlers do
        case elem(functions, index) do
          {0, _clauses} -> "a handler without the value of its event"
          {1, _clauses} -> "a handler"
        end
      end
  end

  # A function of the library that is written in the language of scripts is
  # called like a function of the script. For the script it is the library.
  # The operator =~ is a call of one of them.
  defp own({:call, function, arguments, _tail?}, script_functions, library)
       when function >= script_functions do
    case Enum.at(library, function - script_functions) do
      "Regex.matches/2" -> :matches
      _other -> {:lib, function, arguments}
    end
  end

  defp own(node, _script_functions, _library), do: node

  defp function(clauses) do
    several = if length(clauses) > 1, do: ["a function with several clauses"], else: []

    several ++
      for {patterns, guard, _body} <- clauses,
          words <- Enum.flat_map(patterns, &patterns/1) ++ guard(guard) do
        words
      end
  end

  # A guard in words.
  defp guard(nil), do: []
  defp guard(guard), do: ["a guard" | tests(guard)]

  defp tests({:when, one, other}), do: ["a guard with alternatives" | tests(one) ++ tests(other)]
  defp tests({:and, left, right}), do: ["and in a guard" | tests(left) ++ tests(right)]
  defp tests({:or, left, right}), do: ["or in a guard" | tests(left) ++ tests(right)]
  defp tests({:op1, _operator, operand}), do: ["an operation in a guard" | tests(operand)]
  defp tests({:field, operand, _key}), do: ["the value of a key in a guard" | tests(operand)]

  defp tests({:op2, _operator, left, right}),
    do: ["an operation in a guard" | tests(left) ++ tests(right)]

  defp tests({:tuple, parts}), do: ["a tuple in a guard" | Enum.flat_map(parts, &tests/1)]
  defp tests({:list, parts}), do: ["a list in a guard" | Enum.flat_map(parts, &tests/1)]
  defp tests({:range, parts}), do: ["a range in a guard" | Enum.flat_map(parts, &tests/1)]
  defp tests({:context, _name}), do: ["a value of the context in a guard"]
  defp tests({kind, _value}) when kind in [:lit, :atom, :var], do: []

  defp clauses(clauses) do
    for {pattern, guard, _body} <- clauses, words <- patterns(pattern) ++ guard(guard), do: words
  end

  defp words({:lit, value}) when is_integer(value), do: ["a whole number"]
  defp words({:lit, value}) when is_float(value), do: ["a float"]
  defp words({:lit, value}) when is_binary(value), do: ["a text"]
  defp words({:lit, value}) when is_boolean(value), do: ["true or false"]
  defp words({:lit, nil}), do: ["nil"]
  defp words({:lit, value}) when is_atom(value), do: ["an atom of the vocabulary"]
  defp words({:lit, %Ampule.Symbol{}}), do: ["a script atom"]
  defp words({:lit, %Ampule.Pattern{}}), do: ["a regular expression"]
  defp words(:matches), do: ["=~"]
  defp words({:tuple, _nodes}), do: ["a tuple"]
  defp words({:list, _nodes}), do: ["a list"]
  defp words({:cons, _nodes}), do: ["a list with a tail"]
  defp words({:map, _nodes}), do: ["a map"]
  defp words({:update, _nodes}), do: ["a map with changes"]
  defp words({:struct, _nodes, _fields}), do: ["a struct"]
  defp words({:restruct, _nodes, _fields}), do: ["a struct with changes"]
  defp words({:op1, {:is_struct, _module}, _operand}), do: ["is_struct with a name"]
  defp words({:field, _map, _key}), do: ["the value of a key"]
  defp words({:var, _slot}), do: ["a variable"]
  defp words({:match, pattern, _value}), do: ["pattern = value" | patterns(pattern)]
  defp words({:seq, _nodes}), do: ["a block of statements"]
  defp words({:if, _condition, _then, _otherwise}), do: ["if"]

  defp words({:case, _subject, clauses}), do: ["case" | clauses(clauses)]

  defp words({:with, steps, _body, clauses}) do
    ["with" | clauses(Tuple.to_list(steps))] ++
      if(clauses, do: ["with and else" | clauses(clauses)], else: [])
  end

  defp words({:fail, :no_cond_clause}), do: ["cond"]
  defp words({:range, [_first, _last]}), do: ["a range"]
  defp words({:range, [_first, _last, _step]}), do: ["a range with a step"]

  defp words({:bits, _nodes, segments}) do
    ["<<>>"] ++
      Enum.flat_map(segments, fn {type, size, _endian} ->
        worked_out = if size == :dynamic, do: ["<<>> with a size that is worked out"], else: []
        [segment(type) | worked_out]
      end)
  end

  defp words({:op1, :-, _operand}), do: ["the sign -"]
  defp words({:op1, :+, _operand}), do: ["the sign +"]
  defp words({:op1, operator, _operand}), do: [Atom.to_string(operator)]
  defp words({:op2, operator, _left, _right}), do: [Atom.to_string(operator)]
  defp words({:and, _left, _right}), do: ["and"]
  defp words({:or, _left, _right}), do: ["or"]
  defp words({:andalso, _left, _right}), do: ["&&"]
  defp words({:orelse, _left, _right}), do: ["||"]
  defp words({:interp, _parts}), do: ["a text with values in it"]
  defp words({:lib, _function, _arguments}), do: ["a call into the library"]
  defp words({:call, _function, _arguments, false}), do: ["a call"]
  defp words({:call, _function, _arguments, true}), do: ["a call in tail position"]
  defp words({:apply, _function, _arguments, false}), do: ["a call of a function value"]

  defp words({:apply, _function, _arguments, true}),
    do: ["a call of a function value in tail position"]

  defp words({:fn, _function, _arity, _kept}), do: ["fn"]
  defp words({:command, _command, _arguments}), do: ["a call of a command"]
  defp words({:effect, _effect, _arguments}), do: ["a call of an effect"]
  defp words({:context, _name}), do: ["a value of the context"]

  defp segment(:integer), do: "an integer segment"
  defp segment(:binary), do: "a binary segment"
  defp segment(:utf8), do: "a utf8 segment"

  # A pattern in words, and the patterns in it.
  defp patterns(:pany), do: ["a pattern that is _"]
  defp patterns({:pvar, _slot}), do: ["a pattern that is a variable"]
  defp patterns({:psame, _slot}), do: ["a pattern that is a variable again"]
  defp patterns({:ppin, _slot}), do: ["a pattern that is a pinned variable"]
  defp patterns({:plit, _value}), do: ["a pattern that is a literal"]
  defp patterns({:psym, _name}), do: ["a pattern that is a script atom"]

  defp patterns({:ptuple, _size, inner}),
    do: ["a pattern for a tuple" | Enum.flat_map(inner, &patterns/1)]

  defp patterns({:plist, inner, nil}),
    do: ["a pattern for a list" | Enum.flat_map(inner, &patterns/1)]

  defp patterns({:plist, inner, tail}),
    do: ["a pattern for a list with a tail" | Enum.flat_map([tail | inner], &patterns/1)]

  defp patterns({:pmap, pairs}) do
    pinned = for {{:pin, _slot}, _pattern} <- pairs, do: "a pattern for a map with a pinned key"

    ["a pattern for a map" | pinned] ++
      Enum.flat_map(pairs, fn {_key, pattern} -> patterns(pattern) end)
  end

  defp patterns({:pstruct, _module, pairs}) do
    [
      "a pattern for a struct"
      | Enum.flat_map(pairs, fn {_field, pattern} -> patterns(pattern) end)
    ]
  end

  defp patterns({:pbits, segments}) do
    ["a pattern for bits"] ++
      Enum.flat_map(segments, fn {pattern, type, size, _endian, _signed?} ->
        from_variable =
          if match?({:slot, _slot}, size),
            do: ["a pattern for bits with a size from a variable"],
            else: []

        [segment(type) | from_variable] ++ patterns(pattern)
      end)
  end

  defp patterns({:pprefix, _text, rest}),
    do: ["a pattern for a text with a start" | patterns(rest)]

  defp patterns({:pboth, one, other}),
    do: ["a pattern that is two patterns" | patterns(one) ++ patterns(other)]
end
