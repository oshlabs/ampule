defmodule Mix.Tasks.Ampule.DetailsTest.Order do
  @moduledoc false
  defstruct amount: 0, card: nil

  @type t :: %__MODULE__{amount: integer, card: String.t() | nil}
end

defmodule Mix.Tasks.Ampule.DetailsTest.Rules do
  @moduledoc false
  use Ampule.Dialect

  alias Mix.Tasks.Ampule.DetailsTest.Order

  context rate: 0..100

  @doc "An order. Scripts cannot read its card."
  expose Order, fields: [:amount]

  @doc "Fetches an order."
  defeffect fetch(id :: 0..10_000) :: Order.t()

  @doc "Raises in the host."
  defcommand broken() :: :ok do
    raise "the database is gone"
  end
end

defmodule Mix.Tasks.Ampule.DetailsTest do
  # The shell of Mix is one for the VM, and the tests read what the task tells it.
  use ExUnit.Case, async: false

  alias Ampule.Program
  alias Ampule.Run.Details
  alias Mix.Tasks.Ampule.Details, as: Task
  alias Mix.Tasks.Ampule.DetailsTest.Order
  alias Mix.Tasks.Ampule.DetailsTest.Rules

  @rules "Mix.Tasks.Ampule.DetailsTest.Rules"

  @source """
  def total(order), do: order.amount * (100 + @rate)

  order = fetch(7)
  total(order) <> "!"
  """

  setup %{tmp_dir: dir} do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)

    {:ok, program} = Ampule.compile(@source, Rules, file: "rules.amp")
    script = stored(dir, "rules.amp", @source)
    compiled = stored(dir, "rules.program", Program.dump(program))
    {:ok, dir: dir, program: program, script: script, compiled: compiled}
  end

  @moduletag :tmp_dir

  defp stored(dir, name, content) do
    path = Path.join(dir, name)
    File.write!(path, content)
    path
  end

  defp snapshot(dir, run) do
    {:ok, snapshot} = Ampule.dump(run)
    stored(dir, "run.snapshot", snapshot)
  end

  defp waiting(program) do
    {:waiting, _request, run} = Ampule.run(program, context: %{rate: 21}, keep_failed: true)
    run
  end

  defp failed(program) do
    order = %Order{amount: 50, card: "4111 1111"}
    {:error, _error, run} = program |> waiting() |> Ampule.resume(order)
    run
  end

  # What the task prints.
  defp shown(args) do
    assert Task.run(args) == :ok
    assert_received {:mix_shell, :info, [text]}
    refute_received {:mix_shell, _kind, _more}
    text
  end

  defp refused(args), do: assert_raise(Mix.Error, fn -> Task.run(args) end).message

  describe "a stored run" do
    test "that failed is shown with the values that it held", context do
      %{dir: dir, program: program} = context
      path = snapshot(dir, failed(program))

      text =
        shown(
          [path, "--dialect", @rules, "--program", context.compiled] ++
            ["--source", context.script]
        )

      assert text == """
             ** (script error) <> joins two pieces of text, but this is 6050 and "!"
                 rules.amp:4:14: in the main flow
                   |
                 4 | total(order) <> "!"
                   |              ^
                     order = %#{inspect(Order)}{amount: 50, card: #Hidden}
                 failed on:
                     6050
                     "!"
                 context: rate = 21\
             """

      {:ok, details} = Ampule.details(failed(program))
      assert text == Details.format(details, source: @source)
    end

    test "that waits or is paused is shown in the same way", context do
      %{dir: dir, program: program, script: script} = context
      args = ["--dialect", @rules, "--source", script]

      text = shown([snapshot(dir, waiting(program)) | args])
      assert text =~ "waiting for the host to answer fetch/1\n    rules.amp:3:9: in the main flow"
      assert text =~ "3 | order = fetch(7)"

      {:paused, :slice, run} = Ampule.run(program, context: %{rate: 21}, steps: 1)
      assert shown([snapshot(dir, run) | args]) =~ "paused: the steps of this call are used up"
    end

    test "is shown with the program alone, without the lines of the script", context do
      path = snapshot(context.dir, waiting(context.program))
      text = shown([path, "--dialect", @rules, "--program", context.compiled])
      assert text =~ "rules.amp:3:9: in the main flow"
      refute text =~ "fetch(7)"
    end

    test "of the bare language needs no dialect", %{dir: dir} do
      source = "count = 2\ncount + nil\n"
      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      {:error, _error, run} = Ampule.run(program, keep_failed: true)
      script = stored(dir, "count.amp", source)

      text = shown([snapshot(dir, run), "--source", script])
      assert text =~ "count.amp:2:7: in the main flow"
      assert text =~ "count = 2"
    end

    test "is shown without a character that steers the terminal", %{dir: dir} do
      source = ~S(raise "gone\e[2J")
      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      {:error, _error, run} = Ampule.run(program, keep_failed: true)
      text = shown([snapshot(dir, run), "--source", stored(dir, "steer.amp", source)])
      assert text =~ "gone"
      refute text =~ "\e"
    end
  end

  describe "the options" do
    test "show hidden fields, and what the host raised", context do
      %{dir: dir, program: program, script: script} = context
      args = [snapshot(dir, failed(program)), "--dialect", @rules, "--source", script]
      refute shown(args) =~ "4111"
      assert shown(args ++ ["--hidden"]) =~ ~s(card: "4111 1111")

      source = "broken()"
      {:ok, program} = Ampule.compile(source, Rules, file: "broken.amp")
      {:error, _error, run} = Ampule.run(program, context: %{rate: 1}, keep_failed: true)
      script = stored(dir, "broken.amp", source)
      args = [snapshot(dir, run), "--dialect", @rules, "--source", script]
      refute shown(args) =~ "the database is gone"
      assert shown(args ++ ["--host"]) =~ "the database is gone"
    end

    test "bound the calls and the values", %{dir: dir} do
      source = """
      def down(0, text), do: text + 1
      def down(n, text), do: 1 + down(n - 1, text)
      down(9, String.duplicate("a", 500))
      """

      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      {:error, _error, run} = Ampule.run(program, keep_failed: true)
      args = [snapshot(dir, run), "--source", stored(dir, "down.amp", source)]

      assert args |> shown() |> String.split("called from") |> length() == 11
      short = shown(args ++ ["--calls", "2", "--width", "20"])
      assert short |> String.split("called from") |> length() == 2
      assert short =~ "9 more calls"
      assert short =~ ~s(        text = "aaaaaaaaaaaaaaaaaa"... \(500 bytes\))

      assert refused(args ++ ["--calls", "0"]) =~ ":calls"
      assert refused(args ++ ["--width", "0"]) =~ ":width"
    end

    test "give the run limits that the dialect does not have", %{dir: dir} do
      source = "list = Enum.to_list(1..40_000)\nother = Enum.to_list(1..40_000)\nnil + 1"
      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{})
      limits = [value_parts: 1_000_000]
      {:error, _error, run} = Ampule.run(program, limits: limits, keep_failed: true)
      args = [snapshot(dir, run), "--source", stored(dir, "lists.amp", source)]

      assert refused(args) =~ "needs the same with --limit"
      assert shown(args ++ ["--limit", "value_parts=1_000_000"]) =~ "other = [1, 2, 3"

      args = [hd(args), "--program", stored(dir, "lists.program", Program.dump(program))]
      assert refused(args) =~ "needs the same with --limit"
      assert shown(args ++ ["--limit", "value_parts=1000000"]) =~ "other = [1, 2, 3"

      for wrong <- ["value_parts", "value_parts=", "value_parts=many", "size=5", "=5"] do
        message = refused(args ++ ["--limit", wrong])
        assert message =~ "--limit takes NAME=NUMBER, got: #{wrong}. The limits are call_depth, "
      end

      assert refused(args ++ ["--limit", "value_parts=-1"]) =~ "value_parts"
    end
  end

  describe "the task says what is wrong with" do
    test "how it is called", context do
      path = snapshot(context.dir, waiting(context.program))
      assert refused([]) =~ "The task takes one snapshot. Usage: mix ampule.details SNAPSHOT"
      assert refused([path, path]) =~ "The task takes one snapshot"
      assert refused([path]) =~ "The program of the run is needed, or its script"
      assert_raise OptionParser.ParseError, fn -> Task.run([path, "--sauce", "a"]) end

      script = ["--source", context.script]

      assert refused([path, "--dialect", "No.Such.Module"] ++ script) =~
               "No.Such.Module is not a dialect"

      assert refused([path, "--dialect", "Enum"] ++ script) =~ "Enum is not a dialect"
    end

    test "a file that is not there, or is something else", context do
      %{dir: dir, program: program, script: script, compiled: compiled} = context
      path = snapshot(dir, waiting(program))
      gone = Path.join(dir, "gone")
      dialect = ["--dialect", @rules]
      noise = stored(dir, "noise", <<0, 255, 1, 2>>)

      assert refused([gone, "--source", script]) ==
               "Cannot read #{gone}: no such file or directory"

      assert refused([path, "--source", gone]) =~ "Cannot read #{gone}"
      assert refused([path, "--source", noise]) =~ "is not a text"
      assert refused([path, "--program", noise] ++ dialect) =~ "is no program that"
      assert refused([noise, "--program", compiled] ++ dialect) =~ "is no snapshot that"

      # The two files the other way around.
      assert refused([compiled, "--program", path] ++ dialect) =~ "is no program that"

      cut = stored(dir, "cut", path |> File.read!() |> binary_part(0, 100))
      assert refused([cut, "--program", compiled] ++ dialect) =~ "#{cut} cannot be read: "

      cut = stored(dir, "cut", compiled |> File.read!() |> binary_part(0, 100))
      assert refused([path, "--program", cut] ++ dialect) =~ "#{cut} is damaged: "
    end

    test "a program that is not the one of the run", context do
      %{dir: dir, program: program, compiled: compiled} = context
      path = snapshot(dir, waiting(program))
      edited = stored(dir, "edited.amp", String.replace(@source, "100", "200"))
      message = refused([path, "--dialect", @rules, "--source", edited])
      short = program.hash |> binary_part(0, 4) |> Base.encode16(case: :lower)
      assert message =~ "is a run of the program #{short}, and this is the program "
      assert inspect(program) =~ short

      # Without its dialect the program lacks what it uses.
      message = refused([path, "--program", compiled])
      assert message =~ "uses what the dialect does not have: "
      assert message =~ "the effect fetch/1"
      assert message =~ "@rate of the context"
      assert message =~ "The option --dialect names the module of the dialect"

      message = refused([path, "--source", context.script])
      assert message =~ "The script does not compile. No --dialect was given, so it was read as"

      wrong = stored(dir, "wrong.amp", "fetsch(7)")
      message = refused([path, "--dialect", @rules, "--source", wrong])
      assert message =~ "The script does not compile.\n\n"
      assert message =~ "undefined function fetsch/1, did you mean fetch/1?"
    end
  end
end
