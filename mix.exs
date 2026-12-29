defmodule Ampule.MixProject do
  use Mix.Project

  @version "0.3.0"
  @source_url "https://github.com/oshlabs/ampule"

  @spec project() :: keyword
  def project do
    [
      app: :ampule,
      version: @version,
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      dialyzer: dialyzer(),
      name: "Ampule",
      description: description(),
      package: package(),
      source_url: @source_url,
      docs: &docs/0
    ]
  end

  @spec application() :: keyword
  def application do
    [
      extra_applications: [:logger, :crypto],
      mod: {Ampule.Application, []}
    ]
  end

  @spec cli() :: keyword
  def cli do
    [
      preferred_envs: [ci: :test, fuzz: :test]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:benchee, "~> 1.5", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      # The notebooks in demo/ use Kino, and a test runs their code.
      {:kino, "~> 0.19", only: :test, runtime: false},
      {:stream_data, "~> 1.4", only: [:dev, :test]},
      {:telemetry, "~> 1.0"}
    ]
  end

  defp aliases do
    [
      ci: [
        "format --check-formatted",
        "deps.unlock --check-unused",
        "compile --warnings-as-errors",
        "credo --strict",
        "test --warnings-as-errors --raise",
        "dialyzer",
        &docs_in_dev/1
      ],
      fuzz: &fuzz/1,
      bench: &bench/1
    ]
  end

  # ExDoc documents what is compiled. In the test environment that includes the
  # modules in test/support, so the documentation is built in the dev environment.
  defp docs_in_dev(_args) do
    case Mix.shell().cmd("mix docs --warnings-as-errors", env: [{"MIX_ENV", "dev"}]) do
      0 -> :ok
      status -> Mix.raise("mix docs failed with status #{status}")
    end
  end

  # The fuzz tests also run with "mix test", at a size that takes seconds. This
  # task runs only them, a hundred times as long unless AMPULE_FUZZ_SCALE says
  # otherwise.
  defp fuzz(args) do
    System.put_env("AMPULE_FUZZ_SCALE", System.get_env("AMPULE_FUZZ_SCALE", "100"))
    Mix.Task.run("test", ["--only", "fuzz" | args])
  end

  # Runs the given benchmark files, or every file in bench/ that ends in _bench.exs.
  defp bench([]), do: bench(Path.wildcard("bench/*_bench.exs"))
  defp bench(files), do: Enum.each(files, &Mix.Task.rerun("run", [&1]))

  defp dialyzer do
    [
      plt_local_path: "_build/plts",
      plt_core_path: "_build/plts",
      plt_add_apps: plt_apps(Mix.env()),
      flags: [:error_handling, :extra_return, :missing_return, :unmatched_returns, :unknown],
      ignore_warnings: ".dialyzer_ignore.exs",
      list_unused_filters: true
    ]
  end

  # There is a task for Mix. The code that tests share is checked as well, and it uses
  # Kino for the notebooks.
  defp plt_apps(:test), do: [:ex_unit, :kino, :mix]
  defp plt_apps(_env), do: [:ex_unit, :mix]

  defp description do
    "A sandboxed scripting language for Elixir applications. An application defines " <>
      "a dialect for its own domain; scripts get exact limits on processor time and " <>
      "memory, and a run can be stored and continued later."
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib .formatter.exs mix.exs README.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      logo: "assets/logo.svg",
      source_ref: source_ref(),
      formatters: ["html"],
      extras: [
        readme(),
        "guides/getting-started.md",
        "guides/writing-a-dialect.md",
        "guides/the-language.md",
        "guides/language-summary.cheatmd",
        "guides/hosting-runs.md",
        "guides/limits-and-safety.md",
        "guides/debugging-scripts.md",
        "demo/dialplan.livemd",
        "demo/document_process.livemd",
        "docs/design.md": [title: "Design"],
        "docs/threat-model.md": [title: "Threat model"],
        "docs/plan.md": [title: "Plan"],
        "docs/performance.md": [title: "Performance"],
        "docs/beam-regex-bug.md": [title: "A mistake in the BEAM's regex engine"],
        "CONTRIBUTING.md": [title: "Contributing"],
        LICENSE: [title: "Licence"]
      ],
      groups_for_extras: [
        Guides: ~r{^guides/},
        Demo: ~r{^demo/},
        Project: ~r{^(docs/|CONTRIBUTING|LICENSE)}
      ],
      groups_for_modules: [
        "The library of scripts": [Ampule.Library, ~r/^Ampule\.Library\./]
      ],
      # The design describes modules and functions before they exist.
      skip_undefined_reference_warnings_on: [
        "docs/design.md",
        "docs/plan.md",
        "docs/threat-model.md"
      ]
    ]
  end

  # The title of the README has the logo in it, as a tag of HTML, which ExDoc shows as
  # text. So the documentation is made of a copy that has the title alone.
  defp readme do
    copy = Path.join(Mix.Project.build_path(), "docs/README.md")
    text = String.replace(File.read!("README.md"), ~r/\A# <img [^>]*> /, "# ")
    File.mkdir_p!(Path.dirname(copy))
    File.write!(copy, text)
    {copy, [source: "README.md"]}
  end

  defp source_ref do
    if String.ends_with?(@version, "-dev"), do: "main", else: "v#{@version}"
  end
end
