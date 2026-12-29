defmodule Mix.Tasks.Ampule.Details do
  @shortdoc "Shows what a stored run of a script holds"

  @moduledoc ~S"""
  Shows what a stored run holds: where it stands or failed, and every call that had not
  returned, with the values of its variables.

      $ mix ampule.details run.snapshot --dialect MyApp.Rules --source rules.amp

  The snapshot is a file with what `Ampule.dump/2` gave, or what a runner handed to
  `c:Ampule.Runner.handle_failed/2`, `c:Ampule.Runner.handle_paused/2` or
  `c:Ampule.Runner.handle_savepoint/2`. The task is run in the project of the application that
  has the dialect. It compiles the project and does not start it.

  A run is looked into with the program that it is a run of. That is the file of
  `--program`, or the script of `--source`, which is compiled then. A run of another program,
  also of another version of the script, is refused.

  > #### The output has the values of the script {: .warning}
  >
  > They are printed as they are, with whatever personal data is in them. Mind where the
  > output goes, and where the files with the snapshots are kept.

  ## Options

  - `--dialect`: the module of the dialect. Without it, the program is one of the bare
    language, as `Ampule.eval/2` runs it.
  - `--program`: a file with the program, as `Ampule.Program.dump/1` gave it. A script that uses
    script modules needs this one: the task has no loader for them.
  - `--source`: the file of the script. With it the output shows the line where the run
    stands.
  - `--limit`: a limit that the run was given and that is above the one of the dialect, as in
    `--limit value_parts=500000`. It can be given more than once. See `Ampule.Limits`.
  - `--calls`: the most calls to show, 50 when it is not given.
  - `--width`: the most characters of one value, 1,000 when it is not given.
  - `--hidden`: shows the fields of structs that scripts cannot read.
  - `--host`: shows what the code of the application raised, for a run that failed by it.

  Loading a run asks the application about the structs in it, where the dialect names a
  `check:`. A check that needs the application to run fails here, and the task says so.
  Then start the application first, with `mix do app.start + ampule.details` and the same
  arguments.

  The signature of a snapshot is not looked at. An application that takes snapshots from
  where others can write checks them with `Ampule.load/3`.

  ## In a release

  A release has no Mix. There the same is a few lines in a remote console:

      {:ok, run} = Ampule.load(File.read!("run.snapshot"), program)
      {:ok, details} = Ampule.details(run)
      details |> Ampule.Run.Details.format(source: source) |> IO.puts()

  """

  use Mix.Task

  alias Ampule.Diagnostic
  alias Ampule.Dialect
  alias Ampule.Limits
  alias Ampule.Program
  alias Ampule.Run.Details

  @switches [
    dialect: :string,
    program: :string,
    source: :string,
    limit: :keep,
    calls: :integer,
    width: :integer,
    hidden: :boolean,
    host: :boolean
  ]

  @usage "mix ampule.details SNAPSHOT --dialect MODULE (--program FILE | --source SCRIPT)"

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run(args) do
    {opts, files} = OptionParser.parse!(args, strict: @switches)
    path = path!(files)
    snapshot = read!(path)
    source = if opts[:source], do: text!(opts[:source])
    limits = opts |> Keyword.get_values(:limit) |> Enum.map(&limit!/1)

    # The code of the project is there after this, and nothing of it is started.
    Mix.Task.run("app.config")

    dialect = dialect!(opts[:dialect])
    program = program!(opts, source, dialect, limits)

    snapshot
    |> load!(path, program)
    |> details!(Keyword.take(opts, [:calls, :hidden]))
    |> formatted!([source: source] ++ Keyword.take(opts, [:host, :width]))
    |> Mix.shell().info()

    :ok
  end

  defp path!([path]), do: path
  defp path!(_none_or_more), do: Mix.raise("The task takes one snapshot. Usage: #{@usage}")

  defp read!(path) do
    case File.read(path) do
      {:ok, binary} -> binary
      {:error, why} -> Mix.raise("Cannot read #{path}: #{:file.format_error(why)}")
    end
  end

  defp text!(path) do
    text = read!(path)
    if String.valid?(text), do: text, else: Mix.raise("#{path} is not a text")
  end

  defp limit!(given) do
    with [name, number] <- String.split(given, "=", parts: 2),
         {number, ""} <- number |> String.replace("_", "") |> Integer.parse(),
         {name, _default} <- Enum.find(limits(), fn {key, _} -> Atom.to_string(key) == name end) do
      {name, number}
    else
      _other ->
        names = Enum.map_join(limits(), ", ", &elem(&1, 0))
        Mix.raise("--limit takes NAME=NUMBER, got: #{given}. The limits are #{names}")
    end
  end

  defp limits, do: %Limits{} |> Map.from_struct() |> Enum.sort()

  defp dialect!(nil), do: %Dialect{}

  # The module may not be loaded yet, and then its name is no atom yet. The name is typed
  # by a developer, once for each run of the task.
  defp dialect!(name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    checked(fn -> Dialect.fetch!(Module.concat([name])) end)
  end

  # A mistake in an option is told in the words of the library, without a stack
  # trace of this task.
  defp checked(work) do
    work.()
  rescue
    error in ArgumentError -> Mix.raise(error.message)
  end

  defp program!(opts, source, dialect, limits) do
    cond do
      path = opts[:program] -> stored!(path, dialect, limits)
      source -> compiled!(source, opts, dialect, limits)
      true -> Mix.raise("The program of the run is needed, or its script. Usage: #{@usage}")
    end
  end

  defp stored!(path, dialect, limits) do
    stored = read!(path)

    case checked(fn -> Program.load(stored, dialect, limits: limits) end) do
      {:ok, program} -> program
      {:error, why} -> Mix.raise("#{path} #{unusable(why)}")
    end
  end

  defp compiled!(source, opts, dialect, limits) do
    options = [file: Path.basename(opts[:source]), limits: limits]

    case checked(fn -> Ampule.compile(source, dialect, options) end) do
      {:ok, program} ->
        program

      {:error, diagnostics} ->
        bare = bare(opts[:dialect])
        Mix.raise("The script does not compile.#{bare}\n\n" <> formatted(diagnostics))
    end
  end

  # No dialect was named, which is a common mistake for a script that has one.
  defp bare(nil), do: " No --dialect was given, so it was read as one of the bare language."
  defp bare(_name), do: ""

  defp formatted(diagnostics), do: Enum.map_join(diagnostics, "\n", &Diagnostic.format/1)

  defp unusable(:not_a_program), do: "is no program that Ampule.Program.dump/1 gave"

  defp unusable({:format, format}),
    do: "has the form #{format} of a stored program, which this version of Ampule does not read"

  defp unusable({:damaged, why}), do: "is damaged: #{why}"

  defp unusable(:library),
    do: "was compiled with another version of Ampule, whose library differs from this one"

  defp unusable({:missing, missing}) do
    "uses what the dialect does not have: #{Enum.map_join(missing, ", ", &lacks/1)}. " <>
      "The option --dialect names the module of the dialect"
  end

  defp lacks({kind, name, arity}) when is_integer(arity), do: "the #{kind} #{name}/#{arity}"
  defp lacks({:field, struct, field}), do: "the field #{field} of #{struct}"
  defp lacks({:context, name}), do: "@#{name} of the context"
  defp lacks({:library, name}), do: "#{name} of the library"
  defp lacks({:build, struct}), do: "the leave to build #{struct}"
  defp lacks({kind, name}), do: "the #{kind} #{name}"

  # The limits of the program are those of the options, and its run can have as much.
  defp load!(snapshot, path, program) do
    case Ampule.load(snapshot, program) do
      {:ok, run} -> run
      {:error, why} -> Mix.raise("#{path} #{refused(why, program)}")
    end
  end

  defp refused(:not_a_snapshot, _program), do: "is no snapshot that Ampule.dump/2 gave"

  defp refused({:format, format}, _program),
    do: "has the form #{format} of a snapshot, which this version of Ampule does not read"

  defp refused({:unknown_program, hash}, program) do
    "is a run of the program #{short(hash)}, and this is the program #{short(program.hash)}. " <>
      "A script that was changed since is another program"
  end

  defp refused({:damaged, why}, _program) do
    "cannot be read: #{why}. A run that was given a limit above the one of its dialect " <>
      "needs the same with --limit"
  end

  defp refused({:invalid_struct, why}, _program),
    do: "holds a struct that the application does not take: #{why}"

  defp short(hash), do: hash |> binary_part(0, 4) |> Base.encode16(case: :lower)

  defp details!(run, opts) do
    {:ok, details} = checked(fn -> Ampule.details(run, opts) end)
    details
  end

  defp formatted!(details, opts), do: checked(fn -> Details.format(details, opts) end)
end
