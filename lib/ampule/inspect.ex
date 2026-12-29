# How the structs of Ampule look in IEx, in logs and in the messages of failed
# tests.
#
# For a run this is more than neatness. A run holds values of a script, and a
# script can build a value that takes little memory and is huge when somebody
# walks through all of it. Elixir shows only the start of a large value unless
# it is asked for everything with `limit: :infinity`. These implementations show
# no value of a script at all, whatever the options are.

defimpl Inspect, for: Ampule.Run do
  @spec inspect(Ampule.Run.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{status: status, steps: steps}, _opts)
      when status in [:waiting, :paused, :done, :failed] and is_integer(steps),
      do: "#Ampule.Run<#{status}, #{steps} steps>"

  def inspect(_run, _opts), do: "#Ampule.Run<>"
end

# The details of a run hold values of its script. They were counted, so they are
# not dangerous to walk through, but they do not belong in a log by accident.
defimpl Inspect, for: Ampule.Run.Details do
  @spec inspect(Ampule.Run.Details.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{report: %{kind: kind}, calls: calls, more_calls: more}, _opts)
      when kind in [:waiting, :paused, :error] and is_list(calls) and is_integer(more) do
    status = if kind == :error, do: "failed", else: kind

    case length(calls) + more do
      1 -> "#Ampule.Run.Details<#{status}, 1 call>"
      count -> "#Ampule.Run.Details<#{status}, #{count} calls>"
    end
  end

  def inspect(_details, _opts), do: "#Ampule.Run.Details<>"
end

defimpl Inspect, for: Ampule.Run.Details.Mark do
  @spec inspect(Ampule.Run.Details.Mark.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{kind: kind}, _opts) when kind in [:too_large, :hidden, :function, :regex],
    do: "#Ampule.Run.Details.Mark<#{kind}>"

  def inspect(_mark, _opts), do: "#Ampule.Run.Details.Mark<>"
end

defimpl Inspect, for: Ampule.Function do
  @spec inspect(Ampule.Function.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{arity: arity}, _opts) when is_integer(arity), do: "#Function<fn/#{arity}>"
  def inspect(_function, _opts), do: "#Function<>"
end

defimpl Inspect, for: Ampule.Pattern do
  @spec inspect(Ampule.Pattern.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{source: source, modifiers: modifiers} = pattern, _opts)
      when is_binary(source) and is_binary(modifiers),
      do: "#Ampule.Pattern<#{Ampule.Pattern.written(pattern)}>"

  def inspect(_pattern, _opts), do: "#Ampule.Pattern<>"
end

defimpl Inspect, for: Ampule.Pattern.Compiled do
  @spec inspect(Ampule.Pattern.Compiled.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{source: source, modifiers: modifiers} = pattern, _opts)
      when is_binary(source) and is_binary(modifiers),
      do: "#Ampule.Pattern.Compiled<#{Ampule.Pattern.written(pattern)}>"

  def inspect(_pattern, _opts), do: "#Ampule.Pattern.Compiled<>"
end

defimpl Inspect, for: Ampule.Program do
  @spec inspect(Ampule.Program.t(), Inspect.Opts.t()) :: String.t()
  def inspect(%{hash: <<start::binary-size(4), _rest::binary>>, file: file}, _opts) do
    name = if is_binary(file), do: String.slice(file, 0, 60) <> " ", else: ""
    "#Ampule.Program<#{name}#{Base.encode16(start, case: :lower)}>"
  end

  def inspect(_program, _opts), do: "#Ampule.Program<>"
end
