defmodule Ampule.Demo.DialplanTest do
  # The notebook demo/dialplan.livemd, as a reader goes through it: its cells are
  # evaluated, its form is filled in and its buttons are clicked.
  use ExUnit.Case, async: true

  import Ampule.Test.Notebook, only: [click: 1, submit: 2, change: 2, shown: 1, shows!: 2]

  alias Ampule.Test.Notebook

  @names [:script, :form, :buttons, :diagnostics, :phone, :view, :log, :functions, :values] ++
           [:reference, :request, :stored, :where, :refused, :stuck, :too_large, :over_quota]

  setup_all do
    # Only what the tests look at is handed to them, and none of the runs.
    binding = "demo/dialplan.livemd" |> Notebook.open() |> Keyword.take(@names)
    nb = Map.new(binding)
    :ok = Notebook.listened!([nb.form | Keyword.values(nb.buttons)])
    %{nb: nb}
  end

  # What the form holds, with the changes of a test.
  defp fields(nb, changes) do
    Map.merge(
      %{script: nb.script, route: "internal", destination: "+31201234567", stepwise: false},
      changes
    )
  end

  # The notebook handles what its reader does in one process, one event after the
  # other. So when it shows what the compiler says about a text that was sent last,
  # everything before that is drawn.
  defp settled(nb) do
    mark = "settled_#{System.unique_integer([:positive])}"
    change(nb.form, fields(nb, %{script: "route \"internal\" do\n  #{mark}()\nend\n"}))
    shows!(nb.diagnostics, mark)
    nb
  end

  defp start(nb, changes \\ %{}) do
    submit(nb.form, fields(nb, changes))
    settled(nb)
  end

  defp press(nb, button) do
    click(nb.buttons[button])
    settled(nb)
  end

  describe "the cells" do
    test "show the reference of the dialect, a request, and a stored run", %{nb: nb} do
      assert nb.reference =~ "### `ring(uri :: Demo.URI.t(), opts :: [timeout: 1..120] \\\\ [])"
      assert nb.reference =~ "Rings an address, and says how that ended."
      assert nb.reference =~ "One run of a script can ask for it 100 times."

      assert %Ampule.Request{effect: :ring, args: [%{user: "alice"}, [timeout: 20]]} = nb.request
      assert nb.stored < 1_000

      assert nb.where =~ "waiting for the host to answer ring/2"
      assert nb.where =~ "   case ring(uri, timeout: 20) do"
      assert nb.where =~ "try = 1"
    end

    test "show what a script cannot do", %{nb: nb} do
      assert nb.refused =~ "module File is not available"
      assert nb.stuck =~ "paused: the steps of this run are used up"
      assert nb.stuck =~ "in wait/1"
      assert nb.too_large =~ "this text would have 1000000000 bytes"
      assert nb.over_quota == {:quota, :log}
    end
  end

  describe "the script field" do
    test "shows what the compiler says while the reader types", %{nb: nb} do
      change(nb.form, fields(nb, %{}))

      assert shows!(nb.diagnostics, "compiles") ==
               ~s|**The script compiles.** A call can start at the route "internal".|

      wrong = String.replace(nb.script, "ring(uri", "rign(uri")
      change(nb.form, fields(nb, %{script: wrong}))

      text = shows!(nb.diagnostics, "rign")
      assert text =~ "**The script does not compile.**"
      assert text =~ "undefined function rign/2, did you mean ring/2?"
      assert text =~ "dialplan.amp:16:8"

      hostile = String.replace(nb.script, "national(@destination)", ~s|File.read!("/etc/passwd")|)
      change(nb.form, fields(nb, %{script: hostile}))
      assert shows!(nb.diagnostics, "File") =~ "module File is not available"

      more = nb.script <> "\nroute \"sales\" do\n  \"nobody is there\"\nend\n"
      change(nb.form, fields(nb, %{script: more}))
      assert shows!(nb.diagnostics, "sales") =~ ~s|at the route "internal" or "sales".|
    end
  end

  describe "a call" do
    test "rings alice, and is answered", %{nb: nb} do
      start(nb)

      assert shown(nb.phone) =~ "**The phone of alice@example.com rings,** for 20 seconds"
      assert shown(nb.log) =~ ~s|1. lookup("0201234567") gave %Demo.URI{user: "alice"|
      assert shown(nb.view) =~ "=> 16 |   case ring(uri, timeout: 20) do"
      assert shown(nb.view) =~ "try = 1"

      press(nb, :answered)

      assert shown(nb.phone) == ~s|**The call is over.** The script gave "connected to alice".|
      log = shown(nb.log)
      assert log =~ "2. ring(%Demo.URI{"
      assert log =~ "gave :answered"
      assert log =~ "3. bridge(%Demo.URI{"
    end

    test "tries a busy phone three times, and then takes a message", %{nb: nb} do
      start(nb, %{destination: "+31301234567"})
      assert shown(nb.phone) =~ "The phone of bob@example.com rings"

      press(nb, :busy)
      assert shown(nb.view) =~ "try = 2"
      assert shown(nb.view) =~ "=> 16 |"
      press(nb, :busy)
      assert shown(nb.view) =~ "try = 3"
      press(nb, :busy)

      assert shown(nb.phone) =~ ~s|The script gave "a message for bob".|
      assert shown(nb.log) =~ ~s|5. voicemail("bob") gave :ok|
    end

    test "ends in the handler when the caller hangs up", %{nb: nb} do
      start(nb)
      assert shown(nb.phone) =~ "rings"

      press(nb, :hangup)

      assert shown(nb.phone) =~ ~s|The script gave "hung up".|
      log = shown(nb.log)
      assert log =~ "2. ring(%Demo.URI{"
      assert log =~ "was given up, because the caller hung up"
      assert log =~ ~s|3. log("the call from +31611111111 ended: caller_left") gave :ok|
      refute log =~ "bridge"
    end

    test "is refused for a number that nobody has", %{nb: nb} do
      start(nb, %{destination: "+31999"})

      assert shown(nb.phone) =~ ~s|The script gave "refused".|
      log = shown(nb.log)
      assert log =~ ~s|1. lookup("0999") gave nil|
      assert log =~ ~s|2. log("nobody has the number 0999") gave :ok|
      assert log =~ "3. reject(:unallocated_number) gave :ok"
    end

    test "does not start at a route that the script does not have", %{nb: nb} do
      start(nb, %{route: "sales"})

      assert shown(nb.phone) == ~s|The script has no route "sales", so there is no call.|
      assert shown(nb.view) =~ "The place of a call shows here."
      assert shown(nb.log) =~ "Nothing was asked for yet."
    end

    test "does not start with a script that does not compile", %{nb: nb} do
      start(nb, %{script: "route \"internal\" do\n  rign(1)\nend\n"})
      assert shown(nb.phone) == "The script does not compile, so there is no call."
    end

    test "shows the author what went wrong in a script that fails", %{nb: nb} do
      start(nb, %{script: "route \"internal\" do\n  @caller + 1\nend\n"})

      text = shown(nb.phone)
      assert text =~ "**The script failed.**"
      assert text =~ "arithmetic needs numbers"
      assert text =~ "2 |   @caller + 1"
    end

    test "says so when a script uses up what it was given", %{nb: nb} do
      script = "route \"internal\" do\n  go(0)\nend\n\ndef go(n), do: go(n + 1)\n"
      start(nb, %{script: script})

      assert shown(nb.phone) ==
               "The script is paused, because it used up what it was given: :budget."

      assert shown(nb.view) =~ "=>  5 | def go(n), do: go(n + 1)"
    end

    test "ignores a button that has nothing to do", %{nb: nb} do
      start(nb, %{destination: "+31999"})
      over = shown(nb.phone)

      for button <- [:answered, :hangup, :next], do: press(nb, button)

      assert shown(nb.phone) == over
      assert over =~ "is over"
    end
  end

  describe "the look inside" do
    test "shows the functions of a script that waits, and the values of the chosen one",
         %{nb: nb} do
      start(nb, %{destination: "+31301234567"})
      press(nb, :busy)

      assert shown(nb.functions) == """
             **The functions that have not returned**

             ~~~text
             => attempt/2, line 16
                route "internal", line 11
             ~~~\
             """

      values = shown(nb.values)
      assert values =~ "<strong>The variables of attempt/2</strong>"
      assert values =~ "<div>try = 2</div>"
      assert values =~ "<details><summary>uri = %Demo.URI{}</summary>"
      assert values =~ ~s(<div>:user =&gt; "bob"</div>)
      refute values =~ "failed on"

      press(nb, :outer)
      assert shown(nb.functions) =~ ~s(   attempt/2, line 16\n=> route "internal", line 11)
      assert shown(nb.values) =~ ~s(<strong>The variables of route "internal"</strong>)
      assert shown(nb.values) =~ ~s(<div>number = "0301234567"</div>)
      refute shown(nb.values) =~ "try = "

      # There is no function beyond the last one, on both sides.
      press(nb, :outer)
      assert shown(nb.functions) =~ "=> route"
      press(nb, :inner)
      press(nb, :inner)
      assert shown(nb.functions) =~ "=> attempt/2"

      # A script that goes on is looked at where it stands then.
      press(nb, :outer)
      press(nb, :busy)
      assert shown(nb.functions) =~ "=> attempt/2, line 16"
      assert shown(nb.values) =~ "<div>try = 3</div>"
    end

    test "shows a script that failed, with what it failed on", %{nb: nb} do
      script =
        String.replace(nb.script, ~S("connected to #{uri.user}"), ~S("connected to " <> uri))

      assert script != nb.script
      start(nb, %{script: script})
      press(nb, :outer)
      press(nb, :answered)

      assert shown(nb.phone) =~ "**The script failed.**"
      assert shown(nb.functions) =~ "=> attempt/2, line 19"
      values = shown(nb.values)
      assert values =~ "<div>try = 1</div>"
      assert [_variables, failed_on] = String.split(values, "What the script failed on")
      assert failed_on =~ ~s(<div>"connected to "</div><details><summary>%Demo.URI{}</summary>)
      assert failed_on =~ ~s(<div>:user =&gt; "alice"</div>)
    end

    test "shows a script that is paused, in the middle of a line and at its budget", %{nb: nb} do
      start(nb, %{stepwise: true})
      assert shown(nb.functions) =~ ~s(=> route "internal", line 2)

      script = """
      route "internal" do
        twice = fn n -> n * 2 end
        go(0, twice)
      end

      def go(n, by), do: go(n + 1, by)
      """

      start(nb, %{script: script})
      assert shown(nb.phone) =~ "used up what it was given"

      assert shown(nb.values) =~
               ~r{<div>n = \d+</div><div>by = #Function&lt;fn/1 at dialplan.amp:2:}
    end

    test "opens every kind of value, and gives the browser no tag of a script", %{nb: nb} do
      script = """
      route "internal" do
        bad = "<script>alert('&')</script>"
        rate = 21
        tax = fn n -> n * rate end
        all = %{1 => :done, "<b>" => {bad, []}, busy: nil, other: %{}}
        many = Enum.to_list(1..250)
        all + 1
      end
      """

      start(nb, %{script: script})
      assert shown(nb.phone) =~ "**The script failed.**"
      values = shown(nb.values)

      assert values =~ ~s(<div>bad = "&lt;script&gt;alert\('&amp;'\)&lt;/script&gt;"</div>)
      assert values =~ "tax = #Function&lt;fn/1 at dialplan.amp:4:"
      assert values =~ "<summary>all = %{} (4)</summary>"
      assert values =~ "<div>1 =&gt; :done</div>"
      assert values =~ ~s(<summary>"&lt;b&gt;" =&gt; {} \(2\)</summary>)
      assert values =~ "<div>:busy =&gt; nil</div>"
      assert values =~ "<div>:other =&gt; %{} (0)</div>"
      assert values =~ "<summary>many = [] (250)</summary>"
      assert values =~ "<div>100</div><div>and 150 more</div>"

      # Nothing but the tags of the view itself.
      tags = ~r{<[^>]*>} |> Regex.scan(values) |> List.flatten() |> Enum.uniq()

      allowed =
        ~w(<p> </p> <strong> </strong> <div> </div> <details> </details> <summary> </summary>)

      assert [~s(<div style=") <> _, ~s(<div style=") <> _] = tags -- allowed
    end

    test "opens a value that is nested without end as far as somebody would read", %{nb: nb} do
      script = """
      route "internal" do
        nested = Enum.reduce(1..40_000, [], fn _i, inside -> [inside] end)
        nil + 1
      end
      """

      start(nb, %{script: script})
      values = shown(nb.values)
      assert values =~ "<summary>nested = [] (1)</summary>"
      assert values =~ "<div>[] (1) ...</div>"
      assert values |> String.split("<details>") |> length() == 11
      assert byte_size(values) < 2_000

      # The notebook is there for the next call.
      start(nb)
      assert shown(nb.functions) =~ "=> attempt/2"
    end

    test "is empty for a script that has ended, and when there is no call", %{nb: nb} do
      start(nb, %{destination: "+31999"})
      assert shown(nb.functions) =~ "Nothing is left to look into."
      assert shown(nb.values) == ""
      press(nb, :outer)
      assert shown(nb.functions) =~ "Nothing is left to look into."

      start(nb, %{route: "sales"})
      assert shown(nb.functions) =~ "There are none yet."
      assert shown(nb.values) == ""
    end

    test "says nothing of a script that held too much", %{nb: nb} do
      script = """
      route "internal" do
        list = Enum.to_list(1..45_000)
        more = Enum.map(list, fn n -> {n, n} end)
        list + 1
      end
      """

      start(nb, %{script: script})
      assert shown(nb.phone) =~ "**The script failed.**"
      assert shown(nb.functions) =~ "Nothing is left to look into."
      assert shown(nb.values) == ""
    end
  end

  describe "a call line by line" do
    test "stands at each line that the script comes to, with the variables there", %{nb: nb} do
      start(nb, %{stepwise: true})
      assert shown(nb.phone) =~ "The script stands before the line that is marked."
      assert shown(nb.view) =~ "=>  2 |   number = national(@destination)"

      press(nb, :next)
      assert shown(nb.view) =~ "=>  4 |   case lookup(number) do"
      assert shown(nb.view) =~ ~s|number = "0201234567"|

      # The phone system answers the lookup, and the script goes into attempt/2.
      assert walk(nb, 12) == [11, 16, 16]
      assert shown(nb.phone) =~ "The phone of alice@example.com rings"
      assert shown(nb.view) =~ "try = 1"
      assert shown(nb.log) =~ "1. lookup("

      press(nb, :no_answer)
      assert shown(nb.phone) =~ "The script stands before"

      assert walk(nb, 12) == [24, 25, 26, nil]
      assert shown(nb.phone) =~ ~s|The script gave "a message for alice".|
      assert shown(nb.log) =~ ~s|3. voicemail("alice") gave :ok|
    end

    test "goes on in the handler when the caller hangs up", %{nb: nb} do
      start(nb, %{stepwise: true})
      assert walk(nb, 12) == [4, 11, 16, 16]

      press(nb, :hangup)
      assert shown(nb.view) =~ "=> 30 | on :hangup, cause do"
      assert shown(nb.view) =~ "cause = :caller_left"

      assert walk(nb, 12) == [31, nil]
      assert shown(nb.phone) =~ ~s|The script gave "hung up".|
    end

    test "does not go round a line without end", %{nb: nb} do
      script = "route \"internal\" do\n  go(0)\nend\n\ndef go(n), do: go(n + 1)\n"
      start(nb, %{script: script, stepwise: true})

      assert walk(nb, 3) == [5, 5, 5]
      assert shown(nb.phone) =~ "The script stands before"
    end
  end

  # Clicks "Next line" until the call waits for the reader or is over, that many times
  # at the most, and gives the lines at which the mark stood.
  defp walk(_nb, 0), do: []

  defp walk(nb, clicks) do
    press(nb, :next)

    line =
      case Regex.run(~r/=> +(\d+) \|/, shown(nb.view)) do
        [_mark, line] -> String.to_integer(line)
        nil -> nil
      end

    if shown(nb.phone) =~ "stands before", do: [line | walk(nb, clicks - 1)], else: [line]
  end
end

defmodule Ampule.Demo.DocumentProcessTest do
  # The notebook demo/document_process.livemd, as a reader goes through it. The flow
  # of the notebook is owned by a runner, so what a click leads to shows a moment
  # later, and the tests wait for it.
  use ExUnit.Case, async: true

  import Ampule.Test.Notebook, only: [click: 1, shown: 1, shows!: 2]

  alias Ampule.Test.Notebook

  @inbox "Request 3: a review by prepress waits for an answer."
  @asked "Request 3, a review by prepress, is in the inbox."

  setup_all do
    names = [:buttons, :status, :log]
    binding = "demo/document_process.livemd" |> Notebook.open() |> Keyword.take(names)
    nb = Map.new(binding)
    :ok = Notebook.listened!(Keyword.values(nb.buttons))
    %{nb: nb}
  end

  # A test can leave its flow waiting for a review. The runner of that flow is
  # linked to nothing, as the runner of an application is, and would be there
  # for as long as the tests run. The button for an accident ends it.
  setup %{nb: nb} do
    on_exit(fn ->
      click(nb.buttons[:kill])
      shows!(nb.status, "No process owns the flow.")
    end)
  end

  # Starts a flow, and waits until its review is in the inbox. The number of the flow
  # tells what is drawn for this flow from what was drawn for the one before.
  defp start(nb) do
    [_all, flow] = Regex.run(~r/\*\*Flow (\d+)\*\*/, shown(nb.status))
    click(nb.buttons[:start])
    shows!(nb.status, "**Flow #{String.to_integer(flow) + 1}**")
    shows!(nb.status, @inbox)
    shows!(nb.log, @asked)
    nb
  end

  defp press(nb, button) do
    click(nb.buttons[button])
    nb
  end

  defp owner(nb) do
    [_all, pid] = Regex.run(~r/The process `(#PID<[0-9.]+>)` owns the flow/, shown(nb.status))
    pid
  end

  defp times(text, part), do: length(String.split(text, part)) - 1

  describe "a flow" do
    test "runs up to the review, and is stored before it", %{nb: nb} do
      start(nb)

      status = shown(nb.status)
      assert status =~ ~r/The process `#PID<[0-9.]+>` owns the flow\./
      assert [_all, bytes] = Regex.run(~r/A snapshot of (\d+) bytes\./, status)
      assert String.to_integer(bytes) in 200..2_000
      assert status =~ "| The result | None yet. |"

      # Where the run stands is told from the snapshot alone.
      assert status =~ "waiting for the host to answer review/2"
      assert status =~ ~s|10 \| case review(doc, "prepress") do|

      assert status =~ ~s|report = %Demo.Report{errors: 2, fixups: ["embed the fonts", |
      assert status =~ "doc = %Demo.Document{}"

      log = shown(nb.log)
      assert log =~ ~r/1\. The process `#PID<[0-9.]+>` takes a new flow\./
      assert log =~ "Preflight against PDF/X-4 found two problems."
      assert log =~ "The document was fixed: embed the fonts, convert to CMYK."
      assert log =~ "The run was stored: #{bytes} bytes."

      # The run is stored before the review is asked for.
      [before, _after] = String.split(log, "The run was stored: #{bytes} bytes.")
      refute before =~ @asked
    end

    test "goes on to the press when the review is approved", %{nb: nb} do
      nb |> start() |> press(:approve)

      status = shows!(nb.status, ~s|"approved by the reader"|)
      assert status =~ "| The runner | No process owns the flow. |"
      assert status =~ "| In the store | Nothing. |"
      assert status =~ "| In the inbox | Nothing. |"

      log = shows!(nb.log, "The flow has ended")

      assert [_before, after_answer] =
               String.split(log, ~s|Request 3 is answered with `{:approved, "the reader"}`.|)

      assert after_answer =~ "The document is in the queue press-queue."
      assert after_answer =~ "The flow has ended, and its snapshot was taken out of the store."
    end

    test "tells the customer when the review is rejected", %{nb: nb} do
      nb |> start() |> press(:reject)

      assert shows!(nb.status, ~s|"rejected"|) =~ "No process owns the flow."
      assert shown(nb.log) =~ "A message to ada@example.com: Rejected: the images are too dark."
    end

    test "ends in the handler of the script when the deadline passes", %{nb: nb} do
      nb |> start() |> press(:deadline)

      assert shows!(nb.status, ~s|"expired"|) =~ "| In the inbox | Nothing. |"

      log = shown(nb.log)
      assert log =~ "The deadline has passed, and the script is told."

      assert log =~
               "A message to prepress: Nobody reviewed the document of ada@example.com in time."

      refute log =~ "press-queue"
    end
  end

  describe "a flow whose runner is killed" do
    test "is taken up from the store by a new runner, which asks for the review again",
         %{nb: nb} do
      start(nb)
      first = owner(nb)
      stored = Regex.run(~r/A snapshot of \d+ bytes\./, shown(nb.status))

      press(nb, :kill)
      status = shows!(nb.status, "No process owns the flow.")
      assert status =~ @inbox
      assert Regex.run(~r/A snapshot of \d+ bytes\./, status) == stored
      assert status =~ "waiting for the host to answer review/2"
      assert shown(nb.log) =~ "The process `#{first}` was killed."

      # An answer has nobody to go to.
      press(nb, :approve)
      shows!(nb.log, "Nobody owns the flow, so nobody can take the answer to request 3.")
      assert shown(nb.status) =~ "| The result | None yet. |"

      press(nb, :restart)
      log = shows!(nb.log, &(times(&1, @asked) == 2))
      assert log =~ "takes the flow from the store."
      assert times(log, "Preflight against") == 1
      assert owner(nb) != first

      press(nb, :approve)
      assert shows!(nb.status, ~s|"approved by the reader"|) =~ "| In the store | Nothing. |"
      assert times(shown(nb.log), "The document is in the queue press-queue.") == 1
    end
  end

  describe "a flow that is parked" do
    test "has no process, and goes on from the store when it is started again", %{nb: nb} do
      nb |> start() |> press(:park)

      status = shows!(nb.status, "No process owns the flow.")
      assert status =~ @inbox
      assert status =~ ~r/A snapshot of \d+ bytes\./

      log = shows!(nb.log, "The flow was parked: its runner stored the run, and ended.")
      assert length(String.split(log, "The run was stored:")) == 3

      press(nb, :restart)
      shows!(nb.log, &(times(&1, @asked) == 2))

      press(nb, :reject)
      shows!(nb.status, ~s|"rejected"|)
    end
  end

  describe "a button" do
    test "says so when it has nothing to do", %{nb: nb} do
      nb |> start() |> press(:restart)
      shows!(nb.log, "The flow has an owner already.")

      press(nb, :approve)
      shows!(nb.status, ~s|"approved by the reader"|)

      for {button, says} <- [
            kill: "There is no runner to kill.",
            park: "There is no runner that could park the flow.",
            deadline: "Nobody owns the flow, so nobody can be told of the deadline.",
            reject: "There is no review in the inbox.",
            restart: "The store is empty, so there is nothing to start from."
          ] do
        press(nb, button)
        shows!(nb.log, says)
      end
    end

    test "that starts a flow gives up the flow before it", %{nb: nb} do
      start(nb)
      first = owner(nb)
      start(nb)

      assert owner(nb) != first
      assert times(shown(nb.log), @asked) == 1
    end
  end
end
