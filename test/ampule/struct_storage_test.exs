defmodule Ampule.StructStorageTest do
  @moduledoc false
  # The structs of the host in what is stored: in the state of a run, and in a
  # program.
  use ExUnit.Case, async: true

  import Ampule.Test.Script

  alias Ampule.Program
  alias Ampule.Test.Dialplan
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  @context Dialplan.context()

  @source ~S"""
  uri = %SIP.URI{host: "example.com", user: "bob"}
  note = %PBX.Note{text: "hello", tags: [uri, @call]}
  answer = ring(uri, timeout: 30)
  {answer, uri, note, @account}
  """

  @bob %URI{user: "bob", host: "example.com"}

  @result {:answered, @bob, %Note{text: "hello", tags: [@bob, %Call{id: 7, secret: "s3cret"}]},
           %Account{name: "Alice", plan: :paid, password: "hunter2"}}

  defp program(source \\ @source), do: compile!(source, dialect: Dialplan, file: "plan.amp")

  # A run that waits for the answer to ring, with structs in its variables, and
  # its snapshot.
  defp waiting do
    program = program()
    {:waiting, _request, run} = Ampule.run(program, context: @context)
    {:ok, snapshot} = Ampule.dump(run)
    {program, run, snapshot}
  end

  # A snapshot in which every struct that a function takes is another, as
  # somebody could make it, or as an older version of the host wrote it. The
  # function is given the name of the struct and its fields by their names.
  defp rewritten(<<"AMPR", 1, 0, hash::binary-size(32), body::binary>>, change) do
    state = rewrite(:erlang.binary_to_term(body), change)
    <<"AMPR", 1, 0, hash::binary, :erlang.term_to_binary(state, minor_version: 2)::binary>>
  end

  defp rewrite({:s, name, fields}, change) do
    fields = Enum.map(fields, &rewrite(&1, change))

    stored =
      fields |> Enum.chunk_every(2) |> Enum.map(fn [field, value] -> {field, value} end)

    case change.(name, stored) do
      {name, stored} -> {:s, name, Enum.flat_map(stored, fn {field, value} -> [field, value] end)}
      other -> other
    end
  end

  defp rewrite(term, change) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&rewrite(&1, change)) |> List.to_tuple()

  defp rewrite([head | tail], change), do: [rewrite(head, change) | rewrite(tail, change)]
  defp rewrite(term, _change), do: term

  # Changes the stored URIs, loads the snapshot and lets the run go on.
  defp with_uri(change) do
    {program, _run, snapshot} = waiting()

    changed =
      rewritten(snapshot, fn
        "SIP.URI", fields -> change.(fields)
        name, fields -> {name, fields}
      end)

    with {:ok, run} <- Ampule.load(changed, program) do
      Ampule.resume(run, :answered)
    end
  end

  defp put(fields, field, value), do: List.keystore(fields, field, 0, {field, value})

  describe "the state of a run" do
    test "holds structs, and they come back as they were" do
      {program, run, snapshot} = waiting()

      assert {:ok, loaded} = Ampule.load(snapshot, program)
      assert loaded == run
      assert loaded.request.args == [@bob, [timeout: 30]]
      assert {:done, @result, _run} = Ampule.resume(loaded, :answered)
    end

    test "holds the fields of a struct by their names, and no name of a module of the host as an atom" do
      {_program, _run, <<"AMPR", 1, 0, _hash::binary-size(32), body::binary>>} = waiting()

      text = inspect(:erlang.binary_to_term(body), limit: :infinity)

      assert text =~ ~S|{:s, "SIP.URI", [|
      assert text =~ ~S|"host", "example.com"|
      assert text =~ ~S|{:s, "PBX.Call", [|
      refute text =~ "__struct__"
      refute text =~ "Elixir."
    end

    test "can be stored wherever a run stops, also while a struct is being built" do
      source = ~S"""
      def make(host), do: %SIP.URI{host: host, params: %SIP.Params{ttl: 1 + 2}, user: "a" <> "b"}
      note = %PBX.Note{text: "#{make("x.y")}", tags: [make("z"), %{make("q") | port: 9 * 9}]}
      {note, "#{note}"}
      """

      program = program(source)
      {:done, expected, whole} = Ampule.run(program, context: @context)

      go = fn go, outcome, stops ->
        case outcome do
          {:paused, :slice, run} ->
            {:ok, snapshot} = Ampule.dump(run)
            {:ok, loaded} = Ampule.load(snapshot, program)
            assert loaded == run
            go.(go, Ampule.continue(loaded, steps: 1), stops + 1)

          {:done, value, run} ->
            {value, run.steps, stops}
        end
      end

      {value, steps, stops} = go.(go, Ampule.run(program, context: @context, steps: 1), 0)

      assert value == expected
      assert steps == whole.steps
      assert stops > 20
    end

    test "is measured with its structs" do
      {:waiting, _request, small} =
        Ampule.run(program(~S|x = 1; ask("?"); x|), context: @context)

      {:waiting, _request, large} =
        Ampule.run(program(~S|x = %PBX.Note{tags: [1, 2, 3]}; ask("?"); x|), context: @context)

      {:ok, small} = Ampule.dump(small)
      {:ok, large} = Ampule.dump(large)

      assert byte_size(large) > byte_size(small)
    end
  end

  describe "a stored struct" do
    test "is checked by the host when it is loaded" do
      assert with_uri(&{"SIP.URI", put(&1, "port", 0)}) ==
               {:error, {:invalid_struct, "SIP.URI: port is from 1 to 65535"}}

      {program, _run, snapshot} = waiting()

      changed =
        rewritten(snapshot, fn
          "PBX.Call", fields -> {"PBX.Call", put(fields, "secret", 5)}
          "PBX.Note", fields -> {"PBX.Note", put(fields, "text", "raise")}
          name, fields -> {name, fields}
        end)

      assert Ampule.load(changed, program) ==
               {:error, {:invalid_struct, "PBX.Call: this is not a call of the host"}}

      changed =
        rewritten(snapshot, fn
          "PBX.Note", fields -> {"PBX.Note", put(fields, "text", "raise")}
          name, fields -> {name, fields}
        end)

      assert Ampule.load(changed, program) ==
               {:error,
                {:invalid_struct,
                 "PBX.Note: its check failed inside the host application: " <>
                   "** (ArgumentError) the check raised"}}
    end

    test "of an older shape is brought up to date by the host" do
      # An older URI had its transport where it has its parameters now.
      older = fn fields ->
        {"SIP.URI", fields |> List.keydelete("params", 0) |> put("transport", {:a, "tcp"})}
      end

      upgraded = %{@bob | params: %Params{transport: :tcp}}

      assert {:done, {:answered, ^upgraded, %Note{tags: [^upgraded, %Call{}]}, %Account{}}, _run} =
               with_uri(older)

      # And one that is older still had no port.
      assert {:done, @result, _run} = with_uri(&{"SIP.URI", List.keydelete(&1, "port", 0)})
    end

    test "of an older shape is refused when the host cannot bring it up to date" do
      without_port = &List.keydelete(&1, "port", 0)

      assert with_uri(&{"SIP.URI", &1 |> without_port.() |> put("host", "raises")}) ==
               {:error,
                {:invalid_struct,
                 "SIP.URI: its upgrade failed inside the host application: " <>
                   "** (ArgumentError) the upgrade raised"}}

      assert with_uri(&{"SIP.URI", &1 |> without_port.() |> put("host", "other")}) ==
               {:error,
                {:invalid_struct, "SIP.URI: its upgrade gave something that is not a SIP.URI"}}

      assert with_uri(&{"SIP.URI", &1 |> without_port.() |> put("host", "invalid")}) ==
               {:error,
                {:invalid_struct,
                 "SIP.URI: what its upgrade gave cannot be handed to a script: " <>
                   "it holds a SIP.URI that its check refuses: host is a name"}}
    end

    test "of another shape is refused when the dialect names no function for it" do
      {program, _run, snapshot} = waiting()

      load = fn change ->
        changed =
          rewritten(snapshot, fn
            "PBX.Note", fields -> {"PBX.Note", change.(fields)}
            name, fields -> {name, fields}
          end)

        Ampule.load(changed, program)
      end

      assert load.(&List.keydelete(&1, "tags", 0)) ==
               {:error, {:invalid_struct, "PBX.Note: missing :tags"}}

      assert load.(fn _fields -> [] end) ==
               {:error, {:invalid_struct, "PBX.Note: missing :text, :tags"}}

      assert load.(&put(&1, "port", 1)) ==
               {:error,
                {:invalid_struct,
                 "PBX.Note: it was stored with the field :port, which the struct does not have now"}}
    end

    test "with a field that nothing in the host knows is refused, and no atom is made" do
      field = "a_field_that_no_code_has_#{System.unique_integer([:positive])}"

      assert with_uri(&{"SIP.URI", put(&1, field, 1)}) ==
               {:error,
                {:invalid_struct,
                 "SIP.URI: it was stored with the field :#{field}, which the host does not know"}}

      assert_raise ArgumentError, fn -> String.to_existing_atom(field) end
    end

    test "of a struct that the dialect does not expose is refused" do
      assert with_uri(&{"SIP.URL", &1}) ==
               {:error, {:invalid_struct, "SIP.URL: the dialect does not expose this struct"}}
    end

    test "that is not what Ampule writes is refused as damaged" do
      for {change, why} <- [
            {&{"SIP.URI", &1 ++ [{"port", 1}]}, "a struct has a field twice"},
            {&{"SIP.URI", put(&1, "__struct__", 1)}, "a field of a struct has no name"},
            {&{"SIP.URI", put(&1, 5, 1)}, "a field of a struct has no name"},
            {&{"SIP.URI", put(&1, "user", {:f, 0, 0, []})}, "a struct holds a function value"},
            {&{"SIP.URI", put(&1, "user", [{:t, [{:f, 0, 0, []}]}])},
             "a struct holds a function value"},
            {&{5, &1}, "it holds something that a script cannot hold"},
            {&{String.duplicate("A", 300), &1}, "a struct has no name"},
            {fn fields -> {:s, "SIP.URI", [elem(hd(fields), 0)]} end,
             "a struct has a field without a value"},
            {fn _fields -> {:s, "SIP.URI", :fields} end,
             "it holds something that a script cannot hold"}
          ] do
        assert with_uri(change) == {:error, {:damaged, why}}
      end
    end

    test "counts against the limit of the state" do
      {program, _run, snapshot} = waiting()

      many = for n <- 1..150_000, do: n

      changed =
        rewritten(snapshot, fn
          "PBX.Note", fields -> {"PBX.Note", put(fields, "tags", many)}
          name, fields -> {name, fields}
        end)

      assert {:error, {:damaged, _why}} = Ampule.load(changed, program)
    end
  end

  describe "what a program needs" do
    test "names the structs that the script names, with their fields" do
      assert program().needs.structs == [
               {"PBX.Note", ["tags", "text"], true},
               {"SIP.URI", ["host", "user"], true}
             ]

      source = ~S"""
      def host(%SIP.URI{host: host, params: %SIP.Params{}}) when is_struct(host, PBX.Call), do: host
      def host(other) when is_struct(other, PBX.Account), do: other
      host(%SIP.URI{@caller | port: 1})
      """

      assert program(source).needs.structs == [
               {"PBX.Account", [], false},
               {"PBX.Call", [], false},
               {"SIP.Params", [], false},
               {"SIP.URI", ["host", "params", "port"], true}
             ]
    end

    test "names no struct for what a script does with the structs that it is handed" do
      assert program("uri = @caller\n{uri.host, %{uri | port: 1}, is_struct(uri)}").needs.structs ==
               []
    end
  end

  describe "a stored program" do
    setup do
      dialect = Dialplan.__dialect__()

      change = fn name, change ->
        structs = Enum.map(dialect.structs, &if(&1.name == name, do: change.(&1), else: &1))
        %{dialect | structs: structs}
      end

      %{stored: Program.dump(program()), dialect: dialect, change: change}
    end

    test "is loaded for a dialect that has its structs, and runs", %{stored: stored} do
      assert {:ok, loaded} = Program.load(stored, Dialplan)
      assert loaded == program()

      assert {:waiting, _request, run} = Ampule.run(loaded, context: @context)
      assert {:done, @result, _run} = Ampule.resume(run, :answered)
    end

    test "holds the names of structs and fields as text", %{stored: stored} do
      <<"AMPP", 1, _hash::binary-size(32), body::binary>> = stored
      text = inspect(:erlang.binary_to_term(body), limit: :infinity)

      assert text =~ ~S|{:struct, [|
      assert text =~ ~S|{"SIP.URI", ["host", "user"]}|
      refute text =~ "Elixir."
    end

    test "is refused for a dialect that does not expose a struct of it", context do
      without = %{
        context.dialect
        | structs: Enum.reject(context.dialect.structs, &(&1.name == "PBX.Note"))
      }

      assert Program.load(context.stored, without) == {:error, {:missing, [struct: "PBX.Note"]}}
    end

    test "is refused for a dialect in which a script cannot build a struct of it", context do
      read_only = context.change.("PBX.Note", &%{&1 | build: false})

      assert Program.load(context.stored, read_only) == {:error, {:missing, [build: "PBX.Note"]}}
    end

    test "is refused for a dialect that keeps a field of it to itself", context do
      hidden = context.change.("PBX.Note", &%{&1 | readable: [:text]})

      assert Program.load(context.stored, hidden) ==
               {:error, {:missing, [{:field, "PBX.Note", "tags"}]}}
    end

    test "says everything that is missing", context do
      bare = %{context.dialect | structs: [], context: [], commands: [], effects: []}

      assert {:error, {:missing, missing}} = Program.load(context.stored, bare)
      assert {:struct, "PBX.Note"} in missing
      assert {:struct, "SIP.URI"} in missing
      assert {:effect, "ring", 2} in missing
    end
  end
end
