defmodule Ampule.RegexTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias Ampule.Test.Script

  doctest Ampule.Regex

  # Texts that make the engine of the BEAM try for long with these patterns.
  # They are written here, and the engine is asked with the guard around it.
  @slow ~r/(a?){10}a{10}b/
  @deep ~r/^((a|b)(a|b))*c/

  describe "what is found" do
    test "is what the functions of Regex find" do
      for {regex, text} <- [
            {~r/^\+31(\d{2})(\d+)$/, "+31201234567"},
            {~r/(a)|(b)/, "b"},
            {~r/(a)?(b)?/, "b"},
            {~r/x/, "abc"},
            {~r/é+/u, "caféé"},
            {~r/(?<first>\w)(?<rest>\w*)/, "word up"},
            {~r//, "ab"},
            {~r/\d*/, "a1b22"},
            {~r/^$/m, "a\n\nb"},
            {~r/(?<a>a)|(?<b>b)/, "b"}
          ] do
        # The tests run side by side, so a search gets more time than it has
        # by default.
        long = [timeout: 10_000]
        assert Ampule.Regex.run(regex, text, long) == {:ok, Regex.run(regex, text)}
        assert Ampule.Regex.scan(regex, text, long) == {:ok, Regex.scan(regex, text)}
        assert Ampule.Regex.match(regex, text, long) == {:ok, Regex.match?(regex, text)}

        assert Ampule.Regex.named_captures(regex, text, long) ==
                 {:ok, Regex.named_captures(regex, text)}
      end
    end

    test "is made of pieces of the text, and not of copies" do
      text = String.duplicate("a", 50_000)
      assert {:ok, [whole]} = Ampule.Regex.run(~r/a+/, text, timeout: 10_000)
      assert :binary.referenced_byte_size(whole) == :binary.referenced_byte_size(text)
    end
  end

  describe "the guard" do
    test "refuses a text that is too long before it is looked at" do
      text = String.duplicate("a", 65_537)
      assert Ampule.Regex.run(~r/a/, text) == {:error, :text_too_long}
      assert Ampule.Regex.match(~r/a/, text) == {:error, :text_too_long}
      assert Ampule.Regex.scan(~r/b/, text) == {:error, :text_too_long}
      assert Ampule.Regex.named_captures(~r/(?<a>a)/, text) == {:error, :text_too_long}
      long = [timeout: 10_000]
      assert Ampule.Regex.run(~r/a/, binary_part(text, 0, 65_536), long) == {:ok, ["a"]}
      assert Ampule.Regex.run(~r/a/, text, [max_bytes: 100_000] ++ long) == {:ok, ["a"]}
      assert Ampule.Regex.run(~r/a/, "aaa", max_bytes: 2) == {:error, :text_too_long}
    end

    test "says that the engine gave up, and never that there is no match" do
      assert Ampule.Regex.match(~r/^(a+)+$/, String.duplicate("a", 30) <> "b") ==
               {:error, :match_limit}

      assert Ampule.Regex.run(~r/^(a+)+$/, String.duplicate("a", 30) <> "b", match_limit: 100) ==
               {:error, :match_limit}

      assert Ampule.Regex.run(@deep, String.duplicate("ab", 30_000) <> "c") ==
               {:error, :depth_limit}

      # The engine gives up at the second match of a search for all of them.
      assert Ampule.Regex.scan(~r/(?:(?:(?:a*|^|){2}){1,3}){2}/, "0", timeout: 10_000) ==
               {:error, :match_limit}

      limits = [depth_limit: 1_000_000, match_limit: 10_000_000, timeout: 10_000]

      assert {:ok, [_whole, "ab", "a", "b"]} =
               Ampule.Regex.run(@deep, String.duplicate("ab", 30_000) <> "c", limits)
    end

    test "stops a search when its time is up" do
      text = String.duplicate("a", 60_000) <> "b"
      {micros, result} = :timer.tc(fn -> Ampule.Regex.run(@slow, text, timeout: 30) end)
      assert result == {:error, :timeout}
      assert micros in 30_000..1_000_000

      {micros, result} = :timer.tc(fn -> Ampule.Regex.scan(@slow, text) end)
      assert result == {:error, :timeout}
      assert micros in 100_000..1_500_000
    end

    # The processes that were started while a function ran, by the caller and
    # by those that it started, and the ones of them that have ended since.
    defp started_and_ended(fun, wait) do
      test = self()

      # A process cannot watch itself, so another one makes the calls.
      caller =
        spawn(fn ->
          receive do
            :go -> send(test, {:result, fun.()})
          end
        end)

      :erlang.trace(caller, true, [:procs, :set_on_spawn])
      send(caller, :go)
      assert_receive {:result, result}, 5_000
      Process.sleep(wait)
      {started, ended} = traced([], [])
      {result, Enum.sort(started), Enum.sort(ended -- [caller])}
    end

    defp traced(started, ended) do
      receive do
        {:trace, _pid, :spawn, child, _mfa} -> traced([child | started], ended)
        {:trace, pid, :exit, _reason} -> traced(started, [pid | ended])
        message when elem(message, 0) == :trace -> traced(started, ended)
      after
        0 -> {started, ended}
      end
    end

    test "leaves no process and no message behind" do
      text = String.duplicate("a", 60_000) <> "b"

      {results, started, ended} =
        started_and_ended(
          fn ->
            results = [
              Ampule.Regex.run(@slow, text, timeout: 10),
              Ampule.Regex.run(~r/a/, "a"),
              Ampule.Regex.scan(~r/a*?/, String.duplicate("a", 60_000), memory: 100_000)
            ]

            Process.sleep(30)
            results ++ [Process.info(self(), :message_queue_len), Process.info(self(), :monitors)]
          end,
          50
        )

      assert results == [
               {:error, :timeout},
               {:ok, ["a"]},
               {:error, :too_large},
               {:message_queue_len, 0},
               {:monitors, []}
             ]

      # A search and the process that watches its time, for each call.
      assert length(started) == 6
      assert ended == started
    end

    test "stops a search whose caller is gone" do
      text = String.duplicate("a", 60_000) <> "b"

      {caller, started, ended} =
        started_and_ended(
          fn ->
            caller = spawn(fn -> Ampule.Regex.run(@slow, text, timeout: 150) end)
            Process.sleep(30)
            Process.exit(caller, :kill)
            caller
          end,
          400
        )

      # The caller, its search, and the process that watches the time.
      assert length(started) == 3
      assert caller in started
      assert ended == started
    end

    test "says that the matches are more than the search has memory for" do
      text = String.duplicate("a", 60_000)
      assert Ampule.Regex.scan(~r/a*?/, text, timeout: 10_000) == {:error, :too_large}

      assert {:ok, matches} =
               Ampule.Regex.scan(~r/a*?/, text, memory: 64_000_000, timeout: 10_000)

      assert length(matches) == 120_001
    end

    test "says that a text is not one that the pattern can work on" do
      assert Ampule.Regex.run(~r/é/u, <<255, 254>>) == {:error, :invalid_text}
      assert Ampule.Regex.scan(~r/./u, <<?a, 255>>) == {:error, :invalid_text}
      assert Ampule.Regex.run(~r/./, <<255>>, timeout: 10_000) == {:ok, [<<255>>]}
    end
  end

  describe "what the functions are given" do
    test "a pattern with \\C in it is refused" do
      assert_raise ArgumentError, ~r/half of a character/, fn ->
        Ampule.Regex.run(~r/a\C/, "ab")
      end

      assert_raise ArgumentError, ~r/\\C/, fn -> Ampule.Regex.scan(~r/\C+/u, "é") end
      # Two backslashes and a C are a backslash and a C.
      assert Ampule.Regex.run(~r/a\\C/, "a\\C", timeout: 10_000) == {:ok, ["a\\C"]}
    end

    test "the options are whole numbers over 0, and only these five" do
      assert_raise ArgumentError, ~r/:timeout is a whole number over 0, got: 0/, fn ->
        Ampule.Regex.run(~r/a/, "a", timeout: 0)
      end

      assert_raise ArgumentError, ~r/:max_bytes/, fn ->
        Ampule.Regex.run(~r/a/, "a", max_bytes: :all)
      end

      assert_raise ArgumentError, ~r/unknown keys \[:tmeout\]/, fn ->
        Ampule.Regex.run(~r/a/, "a", tmeout: 5)
      end
    end

    test "something else than a regular expression of Elixir and a text is not taken" do
      # Not written out here, so that the compiler does not see what is wrong.
      [text, atom] = Enum.map(["a", :a], &Function.identity/1)
      assert_raise FunctionClauseError, fn -> Ampule.Regex.run(text, "a") end
      assert_raise FunctionClauseError, fn -> Ampule.Regex.run(~r/a/, atom) end
      {:ok, pattern} = Ampule.Pattern.compile("a", "")

      assert_raise FunctionClauseError, fn ->
        Ampule.Regex.match(Function.identity(pattern), "a")
      end
    end
  end

  describe "in a command" do
    defmodule Numbers do
      use Ampule.Dialect

      defcommand area(number :: text) :: text | nil do
        case Ampule.Regex.run(~r/^\+31(\d{2})/, number, timeout: 10_000) do
          {:ok, [_whole, area]} -> area
          _no_match_or_refused -> nil
        end
      end
    end

    test "a text from a script cannot hold the host up" do
      assert Script.value!(~S'area("+31201234567")', dialect: Numbers) == "20"
      assert Script.value!(~S'area("0201234567")', dialect: Numbers) == nil

      long = ~S'area(String.duplicate("+31", 100_000))'
      assert Script.value!(long, dialect: Numbers) == nil
    end
  end
end
