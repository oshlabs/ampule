defmodule Ampule.ReadTest do
  @moduledoc false
  # A text is parsed in a process of its own: Ampule.Syntax.read/4.
  use ExUnit.Case, async: true

  alias Ampule.Limits
  alias Ampule.Syntax

  @limits %Limits{}

  # What a function gives when it runs in a process that may have this much
  # memory, or :killed.
  defp within(megabytes, fun) do
    {pid, monitor} =
      :erlang.spawn_opt(fn -> exit({:gave, fun.()}) end, [
        :monitor,
        max_heap_size: %{
          size: div(megabytes * 1024 * 1024, :erlang.system_info(:wordsize)),
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        }
      ])

    receive do
      {:DOWN, ^monitor, :process, ^pid, {:gave, result}} -> result
      {:DOWN, ^monitor, :process, ^pid, reason} -> reason
    after
      60_000 -> flunk("nothing in a minute")
    end
  end

  test "gives what parsing gives" do
    texts = [
      "",
      "x = 1\nx + 2",
      "def double(n), do: n * 2\ndouble(21)",
      ~S|"a text with #{1 + 2} in it"|,
      "1 +",
      "foo(",
      "x = )",
      <<"x = ", 255, 254>>,
      String.duplicate("a", @limits.source_bytes + 1)
    ]

    for text <- texts, what <- ["script", "module"] do
      assert Syntax.read(text, @limits, what) == Syntax.parse(text, @limits, what)
    end
  end

  test "takes the memory of parsing out of the process that compiles" do
    # A sum of 32,768 numbers. Its forms take 4 MB, and parsing it takes more
    # than 32 MB.
    source = Enum.join(List.duplicate("1", 32_768), "+")

    assert within(16, fn -> elem(Syntax.parse(source, @limits), 0) end) == :killed
    assert within(16, fn -> elem(Syntax.read(source, @limits), 0) end) == :ok
  end

  test "refuses a text that needs more memory than it may have" do
    source = String.duplicate("x = 1\n", 10_000)

    assert Syntax.read(source, @limits, "script", bytes: 1_000_000) ==
             {:error, {nil, "the script needs more memory to be read than its size allows", nil}}

    assert Syntax.read(source, @limits, "module", bytes: 1_000_000) ==
             {:error, {nil, "the module needs more memory to be read than its size allows", nil}}

    assert {:ok, forms} = Syntax.read(source, @limits, "script", bytes: 64 * 1024 * 1024)
    assert length(forms) == 10_000
  end

  test "refuses a text that takes longer than it may" do
    source = String.duplicate("x = 1\n", 40_000)

    assert Syntax.read(source, @limits, "script", ms: 1) ==
             {:error, {nil, "the script takes too long to read", nil}}

    # The process that parsed is gone, and nothing of it comes later.
    Process.sleep(200)
    assert Process.info(self(), :message_queue_len) == {:message_queue_len, 0}
  end

  # What a function gives as soon as it gives something that is neither nil
  # nor false, within two seconds.
  defp eventually(fun, tries \\ 400) do
    case fun.() do
      nothing when nothing in [nil, false] and tries > 0 ->
        Process.sleep(5)
        eventually(fun, tries - 1)

      nothing when nothing in [nil, false] ->
        flunk("nothing in two seconds")

      something ->
        something
    end
  end

  test "ends the reading when the process that asked is gone" do
    # Names with dots between them: the parser of Elixir takes seconds for
    # this text, and tens of megabytes.
    source = String.duplicate("A.", 100_000) <> "A"
    before = Process.list()
    asking = spawn(fn -> Syntax.read(source, @limits) end)

    # The watcher is the process that monitors the one that asked, and the
    # reader is the process that the watcher is linked to.
    {watcher, reader} =
      eventually(fn ->
        Enum.find_value(Process.list() -- before, fn pid ->
          with {:monitors, monitors} <- Process.info(pid, :monitors),
               true <- {:process, asking} in monitors,
               {:links, [reader]} <- Process.info(pid, :links),
               do: {pid, reader}
        end)
      end)

    assert Process.alive?(reader)
    Process.exit(asking, :kill)

    assert eventually(fn -> not Process.alive?(reader) and not Process.alive?(watcher) end)
  end

  test "leaves nothing behind in the process that asks" do
    {:links, links} = Process.info(self(), :links)
    {:monitors, monitors} = Process.info(self(), :monitors)

    for text <- ["1 + 2", "1 +", String.duplicate("x = 1\n", 5_000)] do
      Syntax.read(text, @limits)
      Syntax.read(text, @limits, "script", bytes: 100_000)
    end

    assert Process.info(self(), :links) == {:links, links}
    assert Process.info(self(), :monitors) == {:monitors, monitors}
    assert Process.info(self(), :message_queue_len) == {:message_queue_len, 0}
  end

  test "is how Ampule.compile/3 reads a script and its modules" do
    # A process that could not parse this text can compile a script that is as
    # long, when what is in it is small: here, comments.
    comments = String.duplicate("# a line of words that says nothing at all\n", 2_500)
    source = comments <> "Prices.double(21)"
    module = comments <> "defmodule Prices do\n  def double(n), do: n * 2\nend"
    loader = fn "Prices" -> {:ok, module} end

    compile = fn ->
      {:ok, program} = Ampule.compile(source, %Ampule.Dialect{}, loader: loader)
      {:done, value, _run} = Ampule.run(program)
      value
    end

    assert within(2, compile) == 42
    assert within(2, fn -> elem(Syntax.parse(source, @limits), 0) end) == :killed
  end
end
