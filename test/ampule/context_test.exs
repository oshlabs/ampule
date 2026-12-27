defmodule Ampule.ContextTest do
  @moduledoc false
  # The context: the values that the host gives a run when it starts, and that
  # a script reads with @name.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Report
  alias Ampule.Symbol
  alias Ampule.Test.Toolbox

  @context Toolbox.context()

  defp value(source, context \\ @context),
    do: value!(source, dialect: Toolbox, context: context)

  defp start(context, opts \\ []) do
    "@level" |> compile!(dialect: Toolbox) |> Ampule.run([context: context] ++ opts)
  end

  describe "a script" do
    test "reads the values of the context" do
      assert value("@user") == "ada"
      assert value("@level + 1") == 4
      assert value("@settings.retries") == 2
      assert value(~S|"#{@user} has level #{@level}"|) == "ada has level 3"
      assert value("[first | _rest] = @tags\nfirst") == :gold
      assert value("{@user, @level}") == {"ada", 3}
      assert value("repeat(@user, @level)") == "adaadaada"
      assert value("if @level > 2, do: :high, else: :low") == %Symbol{name: "high"}
    end

    test "reads them inside its functions" do
      source = ~S'''
      def title(prefix) do
        prefix <> @user
      end

      add_level = fn n -> n + @level end

      {title("ms "), add_level.(10)}
      '''

      assert value(source) == {"ms ada", 13}
    end

    test "has an atom of the host as the host has it when it is in the vocabulary" do
      assert value("@tags") == [:gold, %Symbol{name: "new"}]
      assert value("@tags == [:gold, :new]") == true
      assert value("@settings") == %{retries: 2}
    end

    test "cannot read a name that the dialect does not declare" do
      diagnostic = diagnostic!("x = 1\nx + @levle", dialect: Toolbox)

      assert diagnostic.message == "the context of this dialect has no @levle"
      assert diagnostic.hint == "did you mean @level?"
      assert {diagnostic.line, diagnostic.column} == {2, 5}

      assert diagnostic!("@nothing_like_it", dialect: Toolbox).hint == nil

      assert diagnostic!("@user").message ==
               "this dialect has no context, so there is nothing to read with @user"
    end

    test "is told when it uses a name of the context as a variable" do
      diagnostic = diagnostic!("level + 1", dialect: Toolbox)

      assert diagnostic.message == "undefined variable level"
      assert diagnostic.hint == "the context has @level"
    end

    test "cannot change a value of the context" do
      for source <- [
            "@level = 5",
            "{@level, x} = {1, 2}",
            "case 1 do\n  @level -> 1\nend",
            "fn @level -> 1 end"
          ] do
        assert diagnostic!(source, dialect: Toolbox).message ==
                 "@level is a value of the context, which a script cannot change, " <>
                   "so it cannot stand in a pattern"
      end
    end

    for {source, message} <- [
          {"@user(1)", "@ reads a value of the context, as in @name"},
          {"@User", "@ reads a value of the context, as in @name"},
          {"@1", "@ reads a value of the context, as in @name"},
          {~S|@"user"|, "@ reads a value of the context, as in @name"},
          {"@moduledoc false", "@ reads a value of the context, as in @name"},
          {"@[1]", "@ reads a value of the context, as in @name"}
        ] do
      test "cannot write #{source}" do
        assert diagnostic!(unquote(source), dialect: Toolbox).message == unquote(message)
      end
    end
  end

  describe "the context of a run" do
    test "is given as a map or as a keyword list" do
      assert {:done, 3, _run} = start(@context)
      assert {:done, 3, _run} = start(Map.to_list(@context))
    end

    test "costs a step for every part of its values" do
      dialect = Toolbox.__dialect__()

      parts =
        for {name, _type} <- dialect.context, reduce: 0 do
          parts ->
            {:ok, _value, more} = Door.admit(@context[name], Dialect.names(dialect), Limits.new())
            parts + more
        end

      assert parts > 8

      # Two more steps: one for reading @level, and one for the result on its
      # way out.
      assert {:done, 3, run} = start(@context)
      assert run.steps == parts + 2

      # Two more atoms in a list are four more parts: each has a link to it.
      assert {:done, 3, run} = start(%{@context | tags: [:gold, :silver, :new, :old]})
      assert run.steps == parts + 4 + 2
    end

    test "stays with the run when it pauses" do
      program = compile!("x = 1\ny = 2\nz = 3\n{@user, @level + x + y + z}", dialect: Toolbox)

      assert {:paused, :slice, run} = Ampule.run(program, context: @context, steps: 2)
      assert {:paused, :slice, run} = Ampule.continue(run, steps: 2)
      assert {:done, {"ada", 9}, _run} = Ampule.continue(run)

      assert {:done, {"ada", 9}, _run} = in_slices(program, [1], context: @context)
    end

    test "is the same for two runs of one program, each with its own values" do
      program = compile!("@level * 2", dialect: Toolbox)

      assert {:done, 6, _run} = Ampule.run(program, context: @context)
      assert {:done, 20, _run} = Ampule.run(program, context: %{@context | level: 10})
    end

    for {change, message} <- [
          {[level: 11], "@level must be a whole number from 0 to 10, and the host gave 11"},
          {[level: "3"], ~S|@level must be a whole number from 0 to 10, and the host gave "3"|},
          {[user: :ada], "@user must be a text of at most 20 bytes, and the host gave :ada"},
          {[user: "a name of more than 20 bytes"],
           ~S|@user must be a text of at most 20 bytes, and the host gave "a name of more than 20 bytes"|},
          {[tags: :gold], "@tags must be of the form [atom], and the host gave :gold"},
          {[settings: %{}],
           "@settings must be of the form %{retries: 0..5}, and the host gave %{}"},
          {[settings: %{"retries" => 1}],
           ~S|@settings must be of the form %{retries: 0..5}, and the host gave %{"retries" => 1}|}
        ] do
      test "is refused with #{inspect(change)}, and the run does not start" do
        context = Map.merge(@context, Map.new(unquote(Macro.escape(change))))

        assert {:error, error, run} = start(context)

        assert error.reason == :bad_context
        assert error.message == "the run cannot start: " <> unquote(message)
        assert run.status == :failed
        assert run.steps == 0

        assert error.report.at == nil
        assert Report.format(error.report) == "** (script error) " <> error.message
        assert_raise ArgumentError, fn -> Ampule.continue(run) end
      end
    end

    test "is refused when a value cannot be handed to a script" do
      for {value, words} <- [
            {[self()], "it holds a process identifier"},
            {[make_ref()], "it holds a reference"},
            {[&is_atom/1], "it holds a function"},
            {[1 | 2], "it holds a list that does not end in a list"},
            {[Date.new!(2026, 12, 26)],
             "it holds a struct Date, which the dialect does not expose"},
            {Enum.map(1..60_000, fn _ -> :gold end), "it is larger than the limits allow"}
          ] do
        assert {:error, error, _run} = start(%{@context | tags: value})
        assert error.reason == :bad_context

        assert error.message ==
                 "the run cannot start: @tags cannot be handed to a script: " <> words
      end
    end

    test "is held to the limits of the run" do
      assert {:done, 3, _run} = start(@context, limits: [value_parts: 20])

      assert {:error, error, _run} =
               start(%{@context | tags: [:a, :b, :c]}, limits: [value_parts: 6])

      assert error.message ==
               "the run cannot start: @tags cannot be handed to a script: " <>
                 "it is larger than the limits allow"

      assert {:error, error, _run} = start(@context, limits: [value_bytes: 2])
      assert error.message =~ "@user cannot be handed to a script"
    end

    for {context, message} <- [
          {quote(do: Map.delete(@context, :level)),
           "the context needs a value for :level. The dialect declares :user, :level, :tags, :settings"},
          {quote(do: Map.put(@context, :extra, 1)),
           "the context of this dialect has no :extra. It has :user, :level, :tags, :settings"},
          {quote(do: %{"level" => 3}),
           ~S|the context of this dialect has no "level". It has :user, :level, :tags, :settings|},
          {quote(do: %{}),
           "the context needs a value for :user. The dialect declares :user, :level, :tags, :settings"},
          {:nope, "the option :context takes a map or a keyword list"},
          {[1, 2], "the option :context takes a map or a keyword list"},
          {quote(do: %Ampule.Symbol{name: "user"}),
           "the option :context takes a map or a keyword list"},
          {quote(do: 1..2), "the option :context takes a map or a keyword list"},
          {nil, "the option :context takes a map or a keyword list"}
        ] do
      test "must have the names of the dialect, and no others: #{Macro.to_string(context)}" do
        assert_raise ArgumentError, unquote(message), fn -> start(unquote(context)) end
      end
    end

    test "must be given when the dialect declares one" do
      program = compile!("1", dialect: Toolbox)

      assert_raise ArgumentError, ~r/^the context needs a value for :user/, fn ->
        Ampule.run(program)
      end
    end

    test "can be left out, or empty, when the dialect declares none" do
      program = compile!("1 + 1")

      assert {:done, 2, _run} = Ampule.run(program)
      assert {:done, 2, _run} = Ampule.run(program, context: %{})
      assert {:done, 2, _run} = Ampule.run(program, context: [])

      assert_raise ArgumentError,
                   "this dialect has no context, and the option :context has :price",
                   fn -> Ampule.run(program, context: %{price: 1}) end
    end
  end

  describe "the context of a dialect written by hand" do
    test "is declared as names with their types" do
      dialect = %Dialect{context: [price: {:integer, 0, 1_000}, name: :any]}

      assert value!("{@price * 2, @name}", dialect: dialect, context: %{price: 21, name: [:x]}) ==
               {42, [%Symbol{name: "x"}]}

      assert error!("@price", dialect: dialect, context: %{price: -1, name: nil}).message ==
               "the run cannot start: @price must be a whole number from 0 to 1000, " <>
                 "and the host gave -1"
    end
  end
end
