defmodule Ampule.Test.Notebook do
  @moduledoc """
  Plays the reader of a Livebook notebook, for the tests of the demo.

  The cells of a notebook are evaluated in their order, each with what the cells before
  it bound, as Livebook does it. Kino works without Livebook as far as these tests need
  it: its inputs, buttons and frames are made, and nothing is drawn. A click and a
  change are sent to a control as Livebook sends them, and a frame is asked what it
  shows.

  The text of a notebook is a file of the repository. Nothing that the author of a
  script wrote is evaluated here.
  """

  alias Ampule.Test.Pages

  @doc """
  Evaluates the cells of the notebook at the path, in the process that calls, and
  gives what they bound. The cell that installs the dependencies is left out: the
  tests have them. Raises for a cell that the compiler warns about.
  """
  @spec open(Path.t()) :: keyword
  def open(path) do
    {:ok, _apps} = Application.ensure_all_started(:kino)

    path
    |> File.read!()
    |> Pages.blocks()
    |> Enum.filter(&(&1.kind == :host))
    |> Enum.reduce([], &cell(&1, &2, path))
  end

  # A cell that the compiler warns about would show that warning to its reader.
  defp cell(block, binding, path) do
    {{_value, binding}, diagnostics} =
      Code.with_diagnostics(fn ->
        Code.eval_string(block.code, binding, file: path, line: block.line)
      end)

    case diagnostics do
      [] ->
        binding

      [%{message: message, position: position} | _more] ->
        raise "#{path}:#{inspect(position)}: the compiler says about this cell: #{message}"
    end
  end

  @doc """
  Waits until somebody listens to each of these controls, for ten seconds at the most.

  A cell that listens with `Kino.listen/2` does so in a process that it starts, which
  says that it listens a moment after the cell is over. What is clicked before that
  reaches nobody. A reader is not that quick, and a test is.
  """
  @spec listened!([struct], non_neg_integer) :: :ok
  def listened!(controls, tries \\ 1_000) when is_list(controls) do
    topics = :sys.get_state(Kino.SubscriptionManager).topic_with_subscribers
    waiting = Enum.reject(controls, &match?([_ | _], topics[&1.ref]))

    cond do
      waiting == [] ->
        :ok

      tries == 0 ->
        raise "nobody listens to #{length(waiting)} of the controls of the notebook"

      true ->
        Process.sleep(10)
        listened!(controls, tries - 1)
    end
  end

  @doc "Clicks a button."
  @spec click(struct) :: :ok
  def click(button), do: event(button, %{type: :click})

  @doc "Submits a form with these values in its fields."
  @spec submit(struct, map) :: :ok
  def submit(form, data) when is_map(data), do: event(form, %{type: :submit, data: data})

  @doc "Changes a field of a form, which then holds these values."
  @spec change(struct, map) :: :ok
  def change(form, data) when is_map(data), do: event(form, %{type: :change, data: data})

  # An event reaches a control as a message to the process that hands the events of
  # Kino out, under the reference of the control.
  defp event(%{destination: destination, ref: ref}, event) do
    send(destination, {:event, ref, Map.put(event, :origin, "reader")})
    :ok
  end

  @doc "What a frame shows, as text."
  @spec shown(struct) :: String.t()
  def shown(frame), do: frame |> Kino.Frame.get_items() |> Enum.map_join("\n", &text/1)

  defp text(%{text: text}) when is_binary(text), do: text
  defp text(%Kino.JS{module: Kino.HTML, ref: ref}), do: html(ref)
  defp text(other), do: inspect(other, limit: 20)

  # HTML is drawn in the browser, and Kino keeps it until it is asked for it in the way in
  # which Livebook asks.
  defp html(ref) do
    send(Process.whereis(Kino.JS.DataStore), {:connect, self(), %{origin: "reader", ref: ref}})

    receive do
      {:connect_reply, html, %{ref: ^ref}} when is_binary(html) -> html
    after
      5_000 -> raise "Kino does not give the HTML of an output"
    end
  end

  @doc """
  Waits until a frame shows a text with this part in it, or a text that the function
  says yes to, and gives the text. What a click leads to is drawn by another process,
  so a test waits for it. Raises after ten seconds.
  """
  @spec shows!(struct, String.t() | (String.t() -> boolean), non_neg_integer) :: String.t()
  def shows!(frame, wanted, tries \\ 1_000)

  def shows!(frame, part, tries) when is_binary(part),
    do: awaited(frame, &String.contains?(&1, part), inspect(part), tries)

  def shows!(frame, fun, tries) when is_function(fun, 1),
    do: awaited(frame, fun, "what the test waits for", tries)

  defp awaited(frame, fun, wanted, tries) do
    text = shown(frame)

    cond do
      fun.(text) ->
        text

      tries == 0 ->
        raise ExUnit.AssertionError,
          message: "the frame never showed #{wanted}. It shows:\n" <> text

      true ->
        Process.sleep(10)
        awaited(frame, fun, wanted, tries - 1)
    end
  end
end
