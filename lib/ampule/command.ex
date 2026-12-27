defmodule Ampule.Command do
  @moduledoc false
  # A call of a command: from a script into the code of the host, and back.
  #
  # The code of a command is written by the dialect author, who is trusted, and
  # it is handed values by a script author, who is not. So the call is made in
  # four steps, and each of them can end it:
  #
  #   1. Every argument is measured by the counted walk. An argument with more
  #      parts than a value may have when it leaves a script, or with a function
  #      in it, is refused. After this, the arguments are ordinary terms of a
  #      known size, and host code can do with them what it likes.
  #   2. Every argument is checked against the type of its parameter. The body of
  #      the command does not run for an argument that is not what it declares.
  #   3. The body runs. Whatever it raises, throws or exits with is caught here,
  #      and becomes a few lines of text for the host developer. Nothing of it
  #      is kept as a term: the reason and the stack trace of an exception hold
  #      whole argument lists.
  #   4. The result passes the door, as everything does that enters a script, and
  #      is checked against the type of the result.
  #
  # The call is charged a step for every part of the arguments and of the
  # result, and what the command says it costs.

  alias Ampule.Dialect
  alias Ampule.Door
  alias Ampule.Limits
  alias Ampule.Render
  alias Ampule.Report
  alias Ampule.Type
  alias Ampule.Walk

  @typedoc ~S"""
  What the machine needs to call a command: the module and the function, the
  parameters with their types, the type of the result, the steps a call costs,
  and the name for messages, as in "repeat/2".
  """
  @type spec ::
          {module, atom, [{atom, Type.t()}], Type.t(), non_neg_integer, label :: String.t()}

  @max_message 300
  @max_frames 8
  @max_frame 200

  @doc ~S"""
  What the machine needs to call a command of a dialect.
  """
  @spec spec(Dialect.command()) :: spec
  def spec(%{name: name, params: params, result: result, cost: cost, module: module}),
    do: {module, name, params, result, cost, "#{name}/#{length(params)}"}

  @doc ~S"""
  Calls a command with arguments of a script.

  Gives the result in the form a script holds it in, or the reason why there is
  none with the values that the message needs. Both come with the steps that the
  call costs.
  """
  @spec call(spec, [term], Ampule.Exposed.shared(), Limits.t()) ::
          {:ok, term, non_neg_integer} | {:error, atom, [term], non_neg_integer}
  def call({module, function, params, result, cost, label}, arguments, names, %Limits{} = limits) do
    cap = limits.value_parts

    case arguments(params, arguments, cap) do
      {:ok, left} ->
        spent = cap - left + cost

        case invoke(module, function, Door.leave(arguments)) do
          {:ok, term} -> result(term, result, label, names, limits, spent)
          {:failed, host} -> {:error, :command_failed, [label, host], spent}
        end

      {:error, reason, values, left} ->
        {:error, reason, [label | values], cap - left}
    end
  end

  @doc ~S"""
  Measures the arguments of a call and checks each against the type of its
  parameter. An effect is handed its arguments in the same way.

  The arguments share one count: together they have no more parts than one
  value may have. Gives what is left of the count, or the reason why an
  argument is refused with the values for the message.
  """
  @spec arguments([{atom, Type.t()}], [term], integer) ::
          {:ok, integer} | {:error, atom, [term], integer}
  def arguments([], [], left), do: {:ok, left}

  def arguments([{name, type} | params], [value | values], left) do
    case Walk.size(value, left) do
      {:ok, parts} ->
        if Type.check(type, value),
          do: arguments(params, values, left - parts),
          else: {:error, :bad_argument, [name, type, value], left - parts}

      :over ->
        {:error, :argument_too_large, [name], 0}

      :sealed ->
        {:error, :argument_cannot_leave, [name, value], left}
    end
  end

  defp invoke(module, function, arguments) do
    {:ok, apply(module, function, arguments)}
  catch
    kind, reason -> {:failed, host(kind, reason, __STACKTRACE__)}
  end

  defp result(term, type, label, names, limits, spent) do
    case Door.admit(term, names, limits) do
      {:ok, value, parts} ->
        if Type.check(type, value) do
          {:ok, value, spent + parts}
        else
          host = %{
            message:
              "#{label} is declared to give #{Type.format(type)}, and gave " <>
                Render.text(value, 100, names),
            stack: []
          }

          {:error, :bad_result, [label, :type, host], spent + parts}
        end

      {:error, refusal} ->
        host = Door.host(refusal, "#{label} gave a value that a script cannot hold")

        walked = if refusal == :too_large, do: limits.value_parts, else: 0
        {:error, :bad_result, [label, refusal, host], spent + walked}
    end
  end

  # ------------------------------------------------------------ for the host developer

  # What a command raised, as text of limited size: the kind and the message in
  # one line, and the frames of the host's code with the number of arguments in
  # place of the arguments.
  @doc ~S"""
  What code of the host raised, for the developer of the host.
  """
  @spec host(:error | :exit | :throw, term, Exception.stacktrace()) :: Report.host()
  def host(kind, reason, stack) do
    %{message: line(banner(kind, reason, stack)), stack: frames(stack)}
  rescue
    _exception ->
      %{message: "code of the host failed, and what it raised cannot be shown", stack: []}
  catch
    _kind, _reason ->
      %{message: "code of the host failed, and what it raised cannot be shown", stack: []}
  end

  defp banner(:error, reason, stack) do
    exception = Exception.normalize(:error, reason, stack)
    "** (#{inspect(exception.__struct__)}) " <> Exception.message(exception)
  end

  defp banner(kind, reason, _stack),
    do: "** (#{kind}) " <> inspect(reason, limit: 25, printable_limit: 200)

  # One line of at most 300 characters. The message of an exception can hold a
  # text of the script, so the line has a space for every character that does
  # something to a terminal or to a log.
  defp line(text) do
    start = binary_part(text, 0, min(byte_size(text), 4 * @max_message))
    start = if String.valid?(start), do: start, else: String.replace_invalid(start)
    words = start |> String.split() |> Enum.join(" ") |> Report.plain()

    if String.length(words) > @max_message or byte_size(text) > 4 * @max_message,
      do: String.slice(words, 0, @max_message) <> "...",
      else: words
  end

  # The frames from the body of the command up to the interpreter, which is no
  # part of the host's code.
  defp frames(stack) do
    stack
    |> Enum.take_while(&(not ours?(&1)))
    |> Enum.take(@max_frames)
    |> Enum.map(&frame/1)
  end

  defp ours?({module, _function, _arity, _location}),
    do: module in [__MODULE__, Ampule.Exposed, Ampule.Door, Ampule.Machine, Ampule]

  defp ours?(_other), do: false

  defp frame({module, function, arguments, location}) when is_list(arguments),
    do: frame({module, function, length(arguments), location})

  defp frame({function, arguments, location}) when is_list(arguments),
    do: frame({function, length(arguments), location})

  defp frame(entry),
    do: entry |> Exception.format_stacktrace_entry() |> String.slice(0, @max_frame)
end
