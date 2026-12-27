defmodule Ampule.ReportFuzzTest do
  @moduledoc false
  # Reports of random scripts that fail, pause or wait, under small limits so
  # that they do so in many places. A report describes a run to a person, and must
  # be safe to make, keep and print whatever the script holds:
  #
  #   - it has a place, and the place is in the script;
  #   - it is small as data and as text, and the text is valid;
  #   - it shows at most 25 calls and 20 variables, and every variable it shows
  #     has a name that stands in the script;
  #   - the part for the host developer, when a command failed, is a line and
  #     at most eight more;
  #   - making it changes nothing about the run.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Report
  alias Ampule.Test.Fuzz
  alias Ampule.Test.Generators
  alias Ampule.Test.Host
  alias Ampule.Test.Script
  alias Ampule.Test.Toolbox

  # The scripts are in the dialect of the tests, and read its context.
  @context Toolbox.context()

  @moduletag :fuzz
  @moduletag timeout: :infinity

  for seed <- Fuzz.seeds() do
    property "a report keeps its rules (seed #{seed})" do
      check all source <- Generators.script(),
                limits <- Generators.limits(),
                steps <- integer(1..3_000),
                initial_seed: unquote(seed),
                max_runs: Fuzz.runs(60) do
        outcome =
          Fuzz.guarded(fn -> rules(source, limits, steps) end,
            max_heap_bytes: 64 * 1024 * 1024,
            timeout: 20_000
          )

        assert match?({:ok, :kept, _micros}, outcome),
               "#{Fuzz.broken(outcome)} with limits #{inspect(limits)} and a first call of " <>
                 "#{steps} steps, this script:\n\n#{source}"
      end
    end
  end

  # Runs in the guarded process, and gives :kept or which rule was broken.
  defp rules(source, limits, steps) do
    case Ampule.compile(source, Toolbox, file: "fuzz.amp") do
      {:error, [_diagnostic]} ->
        :kept

      {:ok, program} ->
        first = Ampule.run(program, steps: steps, limits: limits, context: @context)

        with :kept <- reports_of(first, source, 4),
             :kept <- unchanged_by_reports(first, program, limits),
             {:paused, :slice, run} <- first do
          reports_of(Ampule.continue(run), source, 4)
        else
          broken when is_binary(broken) -> broken
          _ended -> :kept
        end
    end
  end

  # The report of an outcome, and of those that follow when the host answers a
  # run that waits.
  defp reports_of({:waiting, request, run} = outcome, source, answers) when answers > 0 do
    with :kept <- report_of(outcome, source),
         do: reports_of(Ampule.resume(run, Host.answer(request)), source, answers - 1)
  end

  defp reports_of(outcome, source, _answers), do: report_of(outcome, source)

  defp report_of({:done, _value, run}, _source) do
    if Ampule.where(run) == %Report{kind: :done, message: "the run has ended"},
      do: :kept,
      else: "a run that has ended has another report"
  end

  defp report_of({:paused, _why, run}, source), do: report(Ampule.where(run), :paused, source)

  defp report_of({:waiting, _request, run}, source),
    do: report(Ampule.where(run), :waiting, source)

  defp report_of({:error, error, run}, source) do
    cond do
      Ampule.where(run) != error.report -> "where/1 gives another report than the error"
      error.message != error.report.message -> "the error and its report have two messages"
      true -> report(error.report, :error, source)
    end
  end

  defp report(%Report{} = report, kind, source) do
    lines = String.split(source, "\n")
    plain = Report.format(report)
    with_line = Report.format(report, source: source)
    for_host = Report.format(report, host: true)

    Fuzz.first_broken([
      {"the report is of kind #{inspect(report.kind)}", fn -> report.kind != kind end},
      {"the message is not one line of at most 400 bytes", fn -> not line?(report.message) end},
      {"the report has no place", fn -> report.at == nil end},
      {"the place has the wrong file or function", fn -> not labelled?(report.at) end},
      {fn -> "the place #{report.at.line}:#{report.at.column} is not in the script" end,
       fn -> not in_script?(report.at, lines) end},
      {"the calls are too many or are not calls", fn -> not stack?(report, lines) end},
      {"more than 25 calls are shown", fn -> not folded?(report) end},
      {"the variables are too many, too long or not of the script",
       fn -> not variables?(report.variables, source) end},
      {fn -> "the report takes #{:erts_debug.flat_size(report)} words" end,
       fn -> :erts_debug.flat_size(report) > 3_000 end},
      {fn -> "the text is not valid or has #{byte_size(plain)} bytes" end,
       fn -> not text?(plain, 6_000) end},
      {"the text with the line of the script is not valid or too long",
       fn -> not text?(with_line, byte_size(plain) + 1_000) end},
      {"the text does not show the line of the script",
       fn -> not String.contains?(with_line, "\n    #{report.at.line} | ") end},
      {"the part for the host developer is not a line and at most eight more",
       fn -> not host?(report.host) end},
      {"the text for the host developer is not valid or too long",
       fn -> not text?(for_host, byte_size(plain) + 3_500) end},
      {"the text for the script author shows the part for the host developer",
       fn -> report.host != nil and String.contains?(plain, "in the host application") end}
    ])
  end

  defp line?(text) do
    is_binary(text) and String.valid?(text) and text != "" and byte_size(text) <= 400 and
      not String.contains?(text, "\n")
  end

  defp labelled?(at), do: at.file == "fuzz.amp" and is_binary(at.in) and byte_size(at.in) <= 120

  defp in_script?(at, lines) do
    at.line in 1..length(lines) and
      at.column in 1..(String.length(Enum.at(lines, at.line - 1)) + 1)
  end

  defp stack?(report, lines),
    do: length(report.stack) <= 25 and Enum.all?(report.stack, &call?(&1, lines))

  defp call?(%{in: function, file: "fuzz.amp", line: line, times: times, through: through}, lines) do
    is_binary(function) and line in 1..length(lines) and times >= 1 and
      (through == nil or through =~ ~r/^[A-Z][a-z]+\.[a-z_?!]+$/)
  end

  defp call?(_other, _lines), do: false

  defp folded?(report),
    do: Enum.sum(Enum.map(report.stack, & &1.times)) <= 25 and report.more_calls >= 0

  defp variables?(variables, source),
    do: length(variables) <= 20 and Enum.all?(variables, &variable?(&1, source))

  # A value is shown in at most 70 characters, each of at most 5 bytes, and a
  # text that was cut is followed by its size.
  defp variable?({name, value}, source) do
    name?(name, source) and is_binary(value) and String.valid?(value) and value != "" and
      byte_size(value) <= 70 * 5 + 40 and not String.contains?(value, "\n")
  end

  defp variable?(_other, _source), do: false

  defp name?(name, source) do
    is_binary(name) and String.valid?(name) and String.length(name) <= 40 and
      String.contains?(source, name)
  end

  defp text?(text, most), do: String.valid?(text) and byte_size(text) <= most

  # A message of at most 300 characters and three dots, and at most 8 frames of
  # at most 200 characters.
  defp host?(nil), do: true

  defp host?(%{message: message, stack: stack}) do
    host_line?(message, 303) and is_list(stack) and length(stack) <= 8 and
      Enum.all?(stack, &host_line?(&1, 200))
  end

  defp host?(_other), do: false

  defp host_line?(text, most) do
    is_binary(text) and String.valid?(text) and text != "" and String.length(text) <= most and
      not String.contains?(text, "\n")
  end

  # A run does the same whether somebody looks at it on the way or not.
  defp unchanged_by_reports({:paused, :slice, run}, program, limits) do
    _report = Ampule.where(run)
    looked_at = Script.summary(Host.drive(Ampule.continue(run)))

    undisturbed =
      Script.summary(Host.drive(Ampule.run(program, limits: limits, context: @context)))

    if looked_at == undisturbed, do: :kept, else: "a run that was looked at ended elsewhere"
  end

  defp unchanged_by_reports(_ended, _program, _limits), do: :kept

  test "the rules notice a report that breaks them" do
    source = "x = 1\nx + nil"
    {:ok, program} = Ampule.compile(source, Toolbox, file: "fuzz.amp")
    {:error, error, _run} = Ampule.run(program, context: @context)
    good = error.report

    assert report(good, :error, source) == :kept
    assert report(good, :paused, source) =~ "of kind"
    assert report(%{good | at: nil}, :error, source) =~ "no place"
    assert report(%{good | at: %{good.at | line: 3}}, :error, source) =~ "not in the script"
    assert report(%{good | at: %{good.at | column: 9}}, :error, source) =~ "not in the script"
    assert report(%{good | variables: [{"y", "1"}]}, :error, source) =~ "not of the script"

    assert report(%{good | variables: [{"x", String.duplicate("1", 500)}]}, :error, source) =~
             "too long"

    assert report(%{good | message: String.duplicate("m", 500)}, :error, source) =~ "one line"

    host = %{message: "** (RuntimeError) no", stack: ["lib/host.ex:1: Host.run/1"]}
    assert report(%{good | host: host}, :error, source) == :kept
    assert report(%{good | host: %{host | message: "two\nlines"}}, :error, source) =~ "host"

    assert report(%{good | host: %{host | stack: List.duplicate("a frame", 9)}}, :error, source) =~
             "host"

    assert report(%{good | host: %{host | stack: [String.duplicate("f", 201)]}}, :error, source) =~
             "host"

    assert rules(source, [run_steps: 1_000], 2) == :kept
    assert rules("x = ask(\"a\")\ny = ask(x)\ny <> 1", [run_steps: 1_000], 500) == :kept

    {:ok, waits} = Ampule.compile("x = 1\nask(\"a\")", Toolbox, file: "fuzz.amp")
    {:waiting, _request, run} = Ampule.run(waits, context: @context)
    assert report(Ampule.where(run), :waiting, "x = 1\nask(\"a\")") == :kept
    assert report(Ampule.where(run), :paused, "x = 1\nask(\"a\")") =~ "of kind"
  end
end
