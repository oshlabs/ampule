defmodule Ampule.PagesTest do
  use ExUnit.Case, async: true

  alias Ampule.Test.Pages

  doctest Ampule.Test.Pages

  @pages Path.wildcard("guides/*.{md,cheatmd}") ++ ["README.md", "docs/performance.md"]

  describe "the examples of" do
    for page <- @pages do
      test page do
        assert {output, status} = checked(unquote(page))
        assert status == 0, output
      end
    end
  end

  # Each page is checked in a VM of its own, which is started for it: pages
  # define modules, and two of them can use one name.
  defp checked(page) do
    paths =
      Mix.Project.build_path()
      |> Path.join("lib/*/ebin")
      |> Path.wildcard()
      |> Enum.flat_map(&["-pa", &1])

    System.cmd(
      System.find_executable("elixir"),
      paths ++ ["test/support/check_page.exs", page],
      stderr_to_stdout: true
    )
  end

  describe "a page" do
    test "has its blocks told apart by their language and the mark before them" do
      page = """
      Some words.

      ```elixir
      a = 1
      ```

      <!-- script: context: %{n: 2}, enable: [:regex] -->

      ```elixir
      @n * 2
      ```

      <!-- result -->
      ```text
      4
      ```

      <!-- output -->
      ```text
      words
      ```

      <!-- result -->
      Words between a mark and a block take the mark away.

      ```text
      not looked at
      ```

      <!-- not run -->
      ```elixir
      MyApp.Repo.all(MyApp.Script)
      ```

      ```elixir
      Mix.install([{:ampule, "~> 0.1"}])
      ```

      ```sh
      mix test
      ```
      """

      assert [
               %{kind: :host, code: "a = 1", line: 4, lines: 1},
               %{kind: :script, code: "@n * 2", line: 10, options: options},
               %{kind: :result, code: "4", line: 15},
               %{kind: :output, code: "words", line: 20},
               %{kind: :skipped, code: "not looked at"},
               %{kind: :skipped, code: "MyApp.Repo.all(MyApp.Script)"},
               %{kind: :skipped},
               %{kind: :skipped, code: "mix test"}
             ] = Pages.blocks(page)

      assert options == [context: %{n: 2}, enable: [:regex]]
    end

    test "that is right has nothing wrong" do
      page = """
      ```elixir
      price = 100
      {:ok, total} = Ampule.eval("@price * 2", context: %{price: price})
      ```

      ```elixir
      {price, total}
      ```

      <!-- result -->
      ```text
      {100, 200}
      ```

      <!-- script: enable: [:regex], context: %{name: "ada"} -->
      ```elixir
      @name =~ ~r/^a/
      ```

      <!-- result -->
      ```text
      true
      ```

      <!-- script: error: true -->
      ```elixir
      1 + "a"
      ```

      <!-- output -->
      ```text
      ** (script error) arithmetic needs numbers, but this is 1 and "a"
          script:1:3: in the main flow
      ```

      <!-- script: compile: true, error: true -->
      ```elixir
      spawn(fn -> 1 end)
      ```

      ```elixir
      "a text\nof two lines"
      ```

      <!-- output -->
      ```text
      a text
      of two lines
      ```
      """

      assert {[], ^page} = Pages.check_text(page, "right.md")
    end

    test "is told what is wrong with it, with the line of each block" do
      page = """
      ```elixir
      {:ok, 4} = Ampule.eval("1 + 2")
      ```

      <!-- script -->
      ```elixir
      1 + "a"
      ```

      <!-- script: error: true -->
      ```elixir
      1 + 2
      ```

      <!-- result -->
      ```text
      3
      ```

      <!-- script -->
      ```elixir
      [1, 2] ++ [3]
      ```

      <!-- result -->
      ```text
      [1, 2]
      ```

      <!-- output -->
      ```text
      [1, 2, 3]
      ```
      """

      assert {[match, fails, works, nothing, other, no_text], filled} =
               Pages.check_text(page, "wrong.md")

      assert match =~ "wrong.md:2: this block fails:\n** (MatchError)"
      assert fails =~ "wrong.md:7: this script fails:\n** (script error) arithmetic needs numbers"
      assert works == "wrong.md:12: this script was to fail, and it works"
      assert nothing == "wrong.md:17: the block before this one gave nothing that it can show"
      assert other =~ "wrong.md:27: the page shows something else than was given"
      assert other =~ "[1, 2, 3]"
      assert no_text == "wrong.md:32: the block before this one gave nothing that it can show"

      # Only the block that showed another result is filled in.
      assert filled == String.replace(page, "```text\n[1, 2]\n```", "```text\n[1, 2, 3]\n```")
    end

    test "can have a script whose lines say what they give" do
      page = ~S"""
      <!-- script: lines: true, context: %{n: 3} -->
      ```elixir
      double = fn x -> x * 2 end
      double.(@n)  # => 6
      list =
        [1, 2]
        |> Enum.map(double)  # => [2, 4]
      "#{length(list)} of them"  # => "2 of them"
      :made_up  # => :made_up
      ```
      """

      assert {[], ^page} = Pages.check_text(page, "lines.md")

      wrong = String.replace(page, "# => 6", "# => 7")
      assert {[failure], ^page} = Pages.check_text(wrong, "lines.md")
      assert failure == "lines.md:4: the page shows something else than was given, which is:\n6"

      fails = String.replace(page, "double.(@n)", "double.(:a)")
      assert {[first | _more], _filled} = Pages.check_text(fails, "lines.md")
      assert first =~ "lines.md:4: the script fails at this line:\n** (script error)"
    end

    test "can have a script that the blocks of a host after it use" do
      page = ~S"""
      <!-- script: compile: true, as: :source -->
      ```elixir
      def double(n), do: n * 2

      double(21)
      ```

      ```elixir
      Ampule.eval(source)
      ```

      <!-- result -->
      ```text
      {:ok, 42}
      ```
      """

      assert {[], ^page} = Pages.check_text(page, "as.md")

      unnamed = String.replace(page, ", as: :source", "")
      assert {[first | _more], _filled} = Pages.check_text(unnamed, "as.md")
      assert first =~ "as.md:9: this block fails:"
    end

    test "is told what the compiler says about a block" do
      page = """
      ```elixir
      defmodule Ampule.PagesTest.Warned do
        def double(number, times), do: number * 2
      end
      ```
      """

      assert {[failure], ^page} = Pages.check_text(page, "warned.md")
      assert failure =~ "warned.md:2: the compiler says about this block: "
      assert failure =~ ~s|variable "times" is unused|
    end

    test "is told of a failure in few words, whatever failed" do
      page = "```elixir\nraise String.duplicate(\"long \", 10_000)\n```\n"
      assert {[failure], ^page} = Pages.check_text(page, "long.md")
      assert String.length(failure) == 1_500
    end
  end

  test "a page that is wrong fails the VM that checks it, with what is wrong" do
    path = Path.join(System.tmp_dir!(), "ampule_page_#{System.unique_integer([:positive])}.md")

    File.write!(
      path,
      "<!-- script -->\n```elixir\n1 + 2\n```\n<!-- result -->\n```text\n4\n```\n"
    )

    on_exit(fn -> File.rm(path) end)

    assert {output, 1} = checked(path)
    assert output =~ ":7: the page shows something else than was given"
  end
end
