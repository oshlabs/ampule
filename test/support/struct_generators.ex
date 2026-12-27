defmodule Ampule.Test.StructGenerators do
  @moduledoc ~S"""
  Generators for the fuzz tests of structs, in the dialect `Ampule.Test.Dialplan`.

  - `host_term/0` gives what a host hands to a script: a term with structs of the
    dialect in it, and whether it is sound or broken.
  - `script/0` gives a script that builds, changes, reads and hands over structs, and
    now and then tries what a script must not get away with.
  - `context/0` gives the context that these scripts run with.

  Every field that the dialect hides holds the word SECRET in these terms, and nothing
  else does, so that `Ampule.Test.Intact` can tell what got out of such a field.
  """

  import StreamData

  alias Ampule.Symbol
  alias PBX.Account
  alias PBX.Call
  alias PBX.Note
  alias SIP.Params
  alias SIP.URI

  @typedoc "Whether the door must let a term in."
  @type kind :: :sound | :broken

  @doc ~S"""
  A term as a host hands it to a script, with whether it is `:sound` or `:broken`.

  A sound term goes through the door, unless a limit is in its way. A broken term has
  one thing in it that the door must refuse: a struct that is not as its `defstruct`
  has it, one that the check of the host refuses or fails over, an atom inside a
  struct that the vocabulary does not have, a struct that the dialect does not expose,
  or something that is not data.

  ## Examples

      iex> alias Ampule.Test.Generators
      iex> terms = Generators.sample(Ampule.Test.StructGenerators.host_term(), 200, 1)
      iex> Enum.sort(Enum.uniq(for {_term, kind} <- terms, do: kind))
      [:broken, :sound]

  """
  @spec host_term() :: StreamData.t({term, kind})
  def host_term do
    sized(fn size ->
      depth = min(div(size, 20) + 1, 3)

      frequency([
        {3, map(sound(depth), &{&1, :sound})},
        {2, map(broken(depth), &{&1, :broken})}
      ])
    end)
  end

  @doc ~S"""
  The context for the scripts of `script/0`: as that of `Ampule.Test.Dialplan`, with
  the word SECRET in every field that the dialect hides.

  ## Examples

      iex> Ampule.Test.StructGenerators.context()[:call]
      %PBX.Call{id: 7, secret: "SECRET of call 7"}

  """
  @spec context() :: keyword
  def context do
    [
      caller: %URI{user: "alice", host: "example.com", params: %Params{source: "SECRET source"}},
      call: %Call{id: 7, secret: "SECRET of call 7"},
      account: %Account{name: "alice", plan: :paid, password: "SECRET of alice"}
    ]
  end

  # ------------------------------------------------------------ sound terms

  defp sound(depth) when depth <= 0, do: one_of([plain(), a_struct(0)])

  defp sound(depth) do
    inner = sound(depth - 1)

    frequency([
      {4, a_struct(depth)},
      {2, plain()},
      {1, list_of(inner, max_length: 3)},
      {1, map(list_of(inner, min_length: 1, max_length: 3), &List.to_tuple/1)},
      {1, map_of(key(), inner, max_length: 3)}
    ])
  end

  defp a_struct(depth), do: one_of([uri(), params(), call(), account(), note(depth)])

  defp plain do
    one_of([
      integer(-1_000..1_000),
      float(min: -100.0, max: 100.0),
      text(),
      atom(),
      symbol(),
      constant(1..5),
      constant(9..1//-2)
    ])
  end

  # Inside a struct every atom is one of the vocabulary, so these are.
  defp atom, do: member_of([:tcp, :tls, :sips, :free, :paid, :udp, :sip, nil, true, false])

  # Names that the vocabulary does not have.
  defp symbol, do: map(member_of(~w(zebra maybe later)), &%Symbol{name: &1})

  defp key do
    one_of([integer(0..9), member_of(~w(a b key)), member_of([:tcp, :free]), symbol()])
  end

  defp text do
    filter(string(:alphanumeric, max_length: 10), &(not String.contains?(&1, "SECRET")))
  end

  defp name, do: string([?a..?z, ?0..?9, ?., ?-], min_length: 1, max_length: 12)

  defp uri do
    map(
      fixed_list([
        member_of([:sip, :sips]),
        one_of([constant(nil), name()]),
        name(),
        integer(1..65_535),
        params()
      ]),
      fn [scheme, user, host, port, params] ->
        %URI{scheme: scheme, user: user, host: host, port: port, params: params}
      end
    )
  end

  defp params do
    map(
      fixed_list([
        member_of([:udp, :tcp, :tls]),
        one_of([constant(nil), integer(1..255)]),
        member_of([nil, "SECRET source"])
      ]),
      fn [transport, ttl, source] -> %Params{transport: transport, ttl: ttl, source: source} end
    )
  end

  defp call, do: map(integer(1..10_000), &%Call{id: &1, secret: "SECRET of call #{&1}"})

  defp account do
    map(fixed_list([name(), member_of([:free, :paid])]), fn [name, plan] ->
      %Account{name: name, plan: plan, password: "SECRET of #{name}"}
    end)
  end

  defp note(depth) do
    tags = if depth <= 0, do: constant([]), else: list_of(sound(depth - 1), max_length: 2)
    map(fixed_list([note_text(), tags]), fn [text, tags] -> %Note{text: text, tags: tags} end)
  end

  # The check of a note fails or refuses for some texts, which are all words.
  defp note_text, do: map(text(), &("note " <> &1))

  # ------------------------------------------------------------ broken terms

  defp broken(depth) do
    bind(breaking(), fn broken ->
      frequency([
        {3, constant(broken)},
        {1, map(sound(depth - 1), &[&1, broken])},
        {1, map(sound(depth - 1), &{broken, &1})},
        {1, constant(%{"key" => broken})},
        {1, map(note_text(), &%Note{text: &1, tags: [broken]})}
      ])
    end)
  end

  defp breaking do
    one_of([
      refused_by_the_check(),
      failing_the_check(),
      of_another_shape(),
      with_an_unknown_atom(),
      not_exposed(),
      not_data()
    ])
  end

  defp refused_by_the_check do
    one_of([
      changed(uri(), :port, [0, 65_536, -1, "5060", nil, 5060.0]),
      changed(uri(), :host, ["Not A Name", "", 5, nil, String.duplicate("a", 65)]),
      changed(uri(), :scheme, [:tcp, :udp, nil, "sip"]),
      changed(uri(), :user, ["", "a b", 7]),
      changed(uri(), :params, [nil, %{}, "udp", %{transport: :udp, ttl: nil, source: nil}]),
      bind(uri(), fn uri ->
        map(member_of([0, 256, "1"]), &%{uri | params: %{uri.params | ttl: &1}})
      end),
      changed(params(), :transport, [:sip, nil, "udp"]),
      changed(params(), :source, [5, :tcp]),
      changed(call(), :id, [0, -7, "7", nil]),
      changed(call(), :secret, [nil, 7]),
      map(member_of(~w(long lines bytes)), &%Note{text: &1}),
      changed(note(0), :text, [5, nil, :tcp])
    ])
  end

  defp failing_the_check, do: map(member_of(~w(raise throw exit other)), &%Note{text: &1})

  defp of_another_shape do
    one_of([
      bind(a_struct(1), fn struct ->
        map(member_of(Map.keys(struct) -- [:__struct__]), &Map.delete(struct, &1))
      end),
      map(a_struct(1), &Map.put(&1, :extra, 1)),
      map(a_struct(1), &Map.put(&1, "host", "example.com")),
      map(a_struct(1), &Map.take(&1, [:__struct__]))
    ])
  end

  defp with_an_unknown_atom do
    one_of([
      changed(account(), :plan, [:platinum]),
      changed(account(), :name, [:somebody]),
      changed(uri(), :user, [:somebody]),
      changed(note(0), :tags, [[:platinum], [%{platinum: 1}], [{1, [:not_of_the_vocabulary]}]]),
      # In a field that scripts do not see, where the door names nothing of it.
      changed(call(), :secret, [:platinum, [%{deep: [:platinum]}], {:platinum, 1}]),
      changed(account(), :password, [:platinum, [:somebody]]),
      bind(account(), fn account ->
        map(call(), &%{&1 | secret: %{account | plan: :platinum}})
      end)
    ])
  end

  defp not_exposed do
    one_of([
      constant(~D[2026-12-26]),
      constant(%Parcel{}),
      constant(%{__struct__: :nothing}),
      changed(note(0), :tags, [[~D[2026-12-26]], [%Ticket{}]])
    ])
  end

  defp not_data do
    one_of([
      changed(note(0), :tags, [[self()], [make_ref()], [&is_atom/1], [improper()], [<<1::3>>]]),
      changed(uri(), :user, [self(), make_ref()]),
      changed(account(), :name, [&is_atom/1])
    ])
  end

  # A list that does not end in a list.
  defp improper, do: Enum.reduce([1], 2, &[&1 | &2])

  # A struct with one of its fields set to one of these values.
  defp changed(struct, field, values) do
    map(fixed_list([struct, member_of(values)]), fn [struct, value] ->
      Map.put(struct, field, value)
    end)
  end

  # ------------------------------------------------------------ scripts

  @preamble """
  def bump(%SIP.URI{port: port} = uri) when port < 65000, do: %{uri | port: port + 1}
  def bump(other), do: other

  def kind(value) when is_struct(value, SIP.URI), do: :uri
  def kind(%PBX.Call{}), do: :call
  def kind(value) when is_struct(value), do: :struct
  def kind(_value), do: :other

  u = @caller
  c = @call
  a = @account
  p = u.params
  n = %PBX.Note{text: "first"}
  x = ask("first")
  v = nil
  """

  @variables ~w(u c a p n x v)
  @structs ~w(SIP.URI SIP.Params PBX.Call PBX.Account PBX.Note)

  @doc ~S"""
  A script in the dialect of the tests that works with structs.

  It keeps a URI in `u`, a call in `c`, an account in `a`, the parameters of a URI in
  `p`, a note in `n`, what the host answered in `x` and anything in `v`. Each of its
  statements builds, changes, reads, matches or hands over what these hold. About one
  statement in eight tries something that a script must not get away with: a value
  that the check of the host refuses, a field that the dialect hides, a struct that a
  script cannot make, a function of the library that takes a struct for a map. Such a
  statement ends the script with an error.

  Every script compiles.

  ## Examples

      iex> alias Ampule.Test.Generators
      iex> [source] = Generators.sample(Ampule.Test.StructGenerators.script(), 1, 1)
      iex> {:ok, _program} = Ampule.compile(source, Ampule.Test.Dialplan)
      iex> source =~ "u = @caller"
      true

  """
  @spec script() :: StreamData.t(String.t())
  def script do
    sized(fn size ->
      most = min(div(size, 6) + 3, 12)

      map(
        fixed_list([list_of(statement(), min_length: 2, max_length: most), ending()]),
        fn [statements, ending] -> @preamble <> Enum.join(statements, "\n") <> "\n" <> ending end
      )
    end)
  end

  defp ending do
    one_of([
      constant("[u, c, a, p, n, x, v]"),
      constant("{echo([u, c, a, p, n]), x, v}"),
      constant("%{u: u, n: n, v: v}"),
      value()
    ])
  end

  defp statement, do: frequency([{7, sound_statement()}, {1, mischief()}])

  # An expression with what the variables hold in it.
  defp value do
    variable = member_of(@variables)

    frequency([
      {6, variable},
      {2, literal()},
      {1, map(list_of(variable, max_length: 3), &"[#{Enum.join(&1, ", ")}]")},
      {1, map(fixed_list([variable, variable]), fn [one, other] -> "{#{one}, #{other}}" end)},
      {1, map(variable, &"%{key: #{&1}}")},
      {1, map(variable, &"%{\"k\" => #{&1}, 1 => [#{&1}]}")}
    ])
  end

  defp literal do
    member_of(~w(1 0 -7 2.5 nil true :tcp :sips :zebra "text" "a.example" [] %{} {1,2} 1..3))
  end

  defp host_name, do: member_of(~w("a.example" "b.example" "host-7" "x"))
  defp user, do: member_of(~w(nil "bob" "carol" "u.7"))
  defp port, do: map(integer(1..65_535), &Integer.to_string/1)
  defp scheme, do: member_of(~w(:sip :sips))
  defp transport, do: member_of(~w(:udp :tcp :tls))
  defp ttl, do: one_of([constant("nil"), map(integer(1..255), &Integer.to_string/1)])
  defp words_of_a_note, do: member_of(~w("one" "two" "" "a-longer-text-of-a-note" "é"))

  defp sound_statement do
    frequency([
      {6, building()},
      {4, with_the_host()},
      {3, from_the_answer()},
      {5, reading()},
      {3, with_the_library()}
    ])
  end

  defp building do
    one_of([
      map(host_name(), &"u = %SIP.URI{host: #{&1}}"),
      map(fixed_list([host_name(), user(), port(), scheme()]), fn [host, user, port, scheme] ->
        "u = %SIP.URI{host: #{host}, user: #{user}, port: #{port}, scheme: #{scheme}, params: p}"
      end),
      map(port(), &"u = %{u | port: #{&1}}"),
      map(fixed_list([host_name(), scheme()]), fn [host, scheme] ->
        "u = %SIP.URI{u | host: #{host}, scheme: #{scheme}}"
      end),
      constant("u = %{u | params: p}"),
      map(ttl(), &"u = %{u | params: %SIP.Params{u.params | ttl: #{&1}}}"),
      map(fixed_list([transport(), ttl()]), fn [transport, ttl] ->
        "p = %SIP.Params{transport: #{transport}, ttl: #{ttl}}"
      end),
      map(transport(), &"p = %{p | transport: #{&1}}"),
      constant("p = u.params"),
      map(fixed_list([words_of_a_note(), list_of(value(), max_length: 3)]), fn [text, tags] ->
        "n = %PBX.Note{text: #{text}, tags: [#{Enum.join(tags, ", ")}]}"
      end),
      map(value(), &"n = %{n | tags: [#{&1} | n.tags]}"),
      map(words_of_a_note(), &"n = %PBX.Note{n | text: #{&1}}"),
      constant("u = bump(u)"),
      map(value(), &"x = bump(#{&1})")
    ])
  end

  defp with_the_host do
    one_of([
      map(member_of(~w("who?" "what-now?" "")), &"x = ask(#{&1})"),
      map(value(), &"x = echo(#{&1})"),
      map(value(), &"v = echo(#{&1})"),
      constant("u =\n  case lookup(\"bob\") do\n    nil -> u\n    found -> found\n  end"),
      constant("x = lookup(\"nobody\") || x"),
      constant("a = owner(c)"),
      constant("v = secure?(u)"),
      constant("v = ring(u)"),
      constant("v = ring(u, timeout: 5)"),
      constant("v = transfer(c, u)")
    ])
  end

  # What the host answered goes where a script uses it as what it is.
  defp from_the_answer do
    one_of(
      for {variable, pattern} <- [
            {"u", "%SIP.URI{}"},
            {"c", "%PBX.Call{}"},
            {"a", "%PBX.Account{}"},
            {"n", "%PBX.Note{}"},
            {"p", "%SIP.Params{}"}
          ] do
        constant("#{variable} =\n  case x do\n    #{pattern} -> x\n    _ -> #{variable}\n  end")
      end
    )
  end

  defp reading do
    one_of([
      member_of([
        "v = u.host",
        "v = u.port + 1",
        "v = u.params.transport",
        "v = a.name",
        "v = a.plan",
        "v = n.text",
        "v = n.tags",
        "v = p.ttl",
        "v = \"\#{u} and \#{n}\"",
        "v = to_string(n)",
        "v = to_string(u)",
        "%SIP.URI{host: v, port: _} = u",
        "%PBX.Account{name: v} = a",
        "%PBX.Note{tags: v} = n",
        "%SIP.URI{params: %SIP.Params{transport: v}} = u"
      ]),
      map(value(), &"v = inspect(#{&1})"),
      map(value(), &"v = is_struct(#{&1})"),
      map(fixed_list([value(), member_of(@structs)]), fn [value, name] ->
        "v = is_struct(#{value}, #{name})"
      end),
      map(fixed_list([value(), value()]), fn [one, other] -> "v = #{one} == #{other}" end),
      map(value(), &"v = kind(#{&1})"),
      map(value(), fn value ->
        "v =\n  case #{value} do\n" <>
          "    %SIP.URI{params: %SIP.Params{transport: t}} -> t\n" <>
          "    %PBX.Account{plan: plan} -> plan\n" <>
          "    %PBX.Call{} -> :call\n" <>
          "    %PBX.Note{tags: [tag | _]} -> tag\n" <>
          "    _ -> nil\n  end"
      end)
    ])
  end

  defp with_the_library do
    member_of([
      "v = Enum.map([u, c, a], fn s -> inspect(s) end)",
      "v = Enum.filter([u, c, x, v], &is_struct/1)",
      "v = Enum.uniq([u, u, c])",
      "v = Enum.reverse([u, c, a])",
      "v = List.first([n, u])",
      "v = Map.put(%{}, :k, u)",
      "v = Map.get(%{k: c}, :k)",
      "v = elem({a, 1}, 0)",
      "v = Enum.zip([u, c], [a, n])",
      "v = Enum.reduce([u, u], [], fn s, acc -> [%{s | port: s.port + 1} | acc] end)",
      "v = Enum.member?([c, a], c)",
      "v = c in [x, c]",
      "v = Enum.find([x, u, c], &is_struct(&1, PBX.Call))",
      "v = Enum.count([u, c, x], &is_struct/1)",
      "v = Enum.at([u, c, a], 1)",
      "v = Map.new([{1, u}, {2, c}])",
      "v = Map.values(%{1 => u, 2 => n})",
      "v = Enum.group_by([u, u], fn s -> s.scheme end)",
      "v = Enum.map([u, u], & &1.host)",
      "v = Enum.sort_by([u, u], & &1.port)",
      "v = List.flatten([[u], [c, [a]]])",
      "v = Enum.with_index([u, c])",
      "v = [n | [u, c]] -- [c]",
      "v = Keyword.get([call: c], :call)",
      "v = Tuple.to_list({u, c})"
    ])
  end

  # ---- what a script must not get away with

  defp mischief do
    frequency([
      {4, refused_values()},
      {3, hidden_and_closed()},
      {3, as_a_map()},
      {4, library_call()},
      {2, wrong_for_the_host()},
      {2, not_a_struct()}
    ])
  end

  defp refused_values do
    one_of([
      map(member_of(~w(0 65536 -1 "5060" nil 1.5 :tcp)), &"u = %{u | port: #{&1}}"),
      map(member_of(~w("Not_A_Name" "" 5 nil :zebra x)), &"u = %SIP.URI{host: #{&1}}"),
      map(member_of(~w(:tcp :zebra nil "sip")), &"u = %SIP.URI{u | scheme: #{&1}}"),
      map(member_of(~w("" 7 :zebra)), &"u = %{u | user: #{&1}}"),
      map(value(), &"u = %{u | params: #{&1}}"),
      map(value(), &"u = %SIP.URI{host: \"a.example\", params: #{&1}}"),
      map(member_of(~w(0 256 "1" :tcp)), &"p = %SIP.Params{ttl: #{&1}}"),
      map(member_of(~w(:zebra :sip nil "udp")), &"p = %{p | transport: #{&1}}"),
      map(member_of(~w("raise" "throw" "exit" "other" "long" "lines" "bytes" 5 nil)), fn text ->
        "n = %PBX.Note{text: #{text}}"
      end),
      map(member_of(~w("raise" 5 nil)), &"n = %{n | text: #{&1}}"),
      constant("n = %PBX.Note{tags: [fn -> 1 end]}"),
      constant("n = %{n | tags: [u, &kind/1]}"),
      map(member_of(~w(no bad huge)), &"v = to_string(%PBX.Note{text: \"#{&1} text\"})")
    ])
  end

  defp hidden_and_closed do
    member_of([
      "p = %{p | source: \"x\"}",
      "v = p.source",
      "v = u.params.source",
      "c = %{c | id: 2}",
      "c = %{c | secret: \"x\"}",
      "v = c.id",
      "v = c.secret",
      "a = %{a | plan: :free}",
      "a = %{a | password: \"x\"}",
      "a = %{a | name: \"root\"}",
      "v = a.password",
      "v = %{u | host: \"a.example\", extra: 1}",
      "v = %{c | __struct__: 1}",
      "v = u.__struct__",
      "v = x.port",
      "v = \"\#{c}\"",
      "v = to_string(a)",
      "%{host: v} = u",
      "%{__struct__: v} = c"
    ])
  end

  # A struct is a map for Elixir, and must not be one for a script.
  defp as_a_map do
    member_of([
      "u = Map.put(u, :port, 0)",
      "c = Map.put(c, :id, 2)",
      "a = Map.put(a, :plan, :free)",
      "u = Map.merge(u, %{port: 0})",
      "x = Map.merge(%{port: 0}, u)",
      "u = Map.delete(u, :port)",
      "x = Map.put_new(u, :extra, 1)",
      "v = Map.to_list(c)",
      "v = Map.values(c)",
      "v = Map.keys(a)",
      "v = Map.get(c, :secret)",
      "v = Map.get(c, :secret, nil)",
      "v = Map.fetch(a, :password)",
      "v = Map.fetch!(c, :secret)",
      "v = Map.take(a, [:password])",
      "x = Map.drop(u, [:port])",
      "v = Map.has_key?(c, :secret)",
      "v = Enum.map(c, fn q -> q end)",
      "v = Enum.to_list(a)",
      "v = Enum.at(c, 0)",
      "v = Enum.member?(c, {:secret, \"x\"})",
      "v = c[:secret]",
      "v = map_size(c)",
      "v = is_map_key(c, :secret)",
      "x = Map.new(c)",
      "%{secret: v} = c",
      "v =\n  case a do\n    %{password: password} -> password\n    _ -> nil\n  end"
    ])
  end

  # Every function of the library, with a struct where it takes something else.
  # The module Regex comes with a feature that the dialects of these scripts
  # do not have: String.split/3, String.replace/3 and String.match?/2 lead to
  # its functions.
  defp library_call do
    calls =
      for module <- ["Kernel" | Ampule.Library.modules() -- ["Regex"]],
          entry <- Ampule.Library.entries(module),
          arity <- entry.arities,
          arity > 0,
          do: {module, entry.name, arity}

    bind(member_of(calls), &call_with_a_struct/1)
  end

  defp call_with_a_struct({module, name, arity}) do
    map(
      fixed_list([
        integer(0..(arity - 1)),
        member_of(~w(u c a p n)),
        list_of(filler(), length: arity)
      ]),
      fn [place, struct, others] ->
        arguments = others |> List.replace_at(place, struct) |> Enum.join(", ")
        prefix = if module == "Kernel", do: "", else: module <> "."
        "v = #{prefix}#{name}(#{arguments})"
      end
    )
  end

  defp filler do
    member_of([
      ":port",
      ":secret",
      "0",
      "1",
      "\"x\"",
      "[u]",
      "[c, a]",
      "[port: 0]",
      "%{port: 0}",
      "%{}",
      "1..2",
      "fn q -> q end",
      "fn q, r -> {q, r} end",
      "u",
      "c"
    ])
  end

  defp wrong_for_the_host do
    one_of([
      map(value(), &"v = owner(#{&1})"),
      map(value(), &"v = secure?(#{&1})"),
      map(value(), &"v = ring(#{&1})"),
      map(fixed_list([value(), value()]), fn [one, other] -> "v = transfer(#{one}, #{other})" end),
      map(member_of(~w(port missing extra foreign nested pid atom inside check)), fn how ->
        "v = broken(\"#{how}\")"
      end)
    ])
  end

  # A map with the key that a struct has is still a map.
  defp not_a_struct do
    member_of([
      "v = %{__struct__: :\"Elixir.SIP.URI\", host: \"a.example\", port: 0}",
      "x = echo(%{__struct__: :\"Elixir.PBX.Call\", id: 1, secret: \"x\"})",
      "x = echo(Map.put(%{id: 1, secret: \"x\"}, :__struct__, :\"Elixir.PBX.Call\"))",
      "v = owner(%{__struct__: :\"Elixir.PBX.Call\", id: 1, secret: \"x\"})",
      "u = %SIP.URI{x | host: \"a.example\"}",
      "n = %PBX.Note{u | text: \"x\"}",
      "u = %{x | port: 1}",
      "v = %{c => 1}",
      "v = Map.put(%{}, u, 1)",
      "v = a < a",
      "v = Enum.sort([u, c])"
    ])
  end

  # ------------------------------------------------------------ names

  @places [
    "v = %MODULE{}",
    "v = %SIP.MODULE{NAME: 1}",
    "v = %SIP.URI{NAME: 1}",
    "v = %SIP.URI{host: \"a.example\", NAME: 1}",
    "v = %{u | NAME: 1}",
    "v = %SIP.URI{u | NAME: 1}",
    "v = %MODULE{u | host: \"a.example\"}",
    "v = u.NAME",
    "v = c.NAME",
    "v = x.NAME",
    "v = u.params.NAME",
    "%SIP.URI{NAME: v} = u",
    "%MODULE{} = u",
    "v =\n  case x do\n    %MODULE{} -> 1\n    _ -> 2\n  end",
    "v =\n  case x do\n    %PBX.Note{NAME: found} -> found\n    _ -> 2\n  end",
    "v = is_struct(u, MODULE)",
    "v = is_struct(u, SIP.MODULE)",
    "v = is_struct(u, :NAME)",
    "v = fn NAME when is_struct(NAME, MODULE) -> NAME end",
    "v = :NAME",
    "v = :\"Elixir.MODULE\"",
    "v = MODULE",
    "v = SIP.URI.NAME(u)",
    "v = MODULE.NAME(u)",
    "v = NAME(u)",
    "v = &NAME/1",
    "v = @NAME",
    "v = %{NAME: u}",
    "v = [NAME: c]",
    "v = %{__struct__: :NAME, NAME: 1}",
    "v = %{__struct__: MODULE}",
    "v = echo(:NAME)",
    "v = echo(%{NAME: :NAME, u: u})",
    "v = echo([%PBX.Note{tags: [:NAME, %{NAME: 1}]}])",
    "x = ask(\"NAME\")",
    "v = ring(u, NAME: 5)",
    "v = owner(%{id: :NAME})",
    "v = lookup(:NAME)",
    "v = transfer(c, :NAME)",
    "v = Map.put(%{}, :NAME, u)",
    "v = Map.get(u, :NAME)",
    "v = u[:NAME]",
    "v = inspect({:NAME, u})",
    "v = \"\#{:NAME} \#{u}\"",
    "v = to_string(:NAME)",
    "v = :NAME == u.scheme",
    "%{NAME: v} = u",
    "n = %PBX.Note{text: \"NAME\", tags: [:NAME]}",
    "n = %PBX.Note{n | NAME: 1}",
    "u = %{u | scheme: :NAME}",
    "u = %SIP.URI{host: :NAME}",
    "p = %SIP.Params{transport: :NAME}"
  ]

  @doc ~S"""
  The places where a script that works with structs can have a name of the script
  writer's own choosing, each as a statement. The name is written as `NAME`, and as
  `MODULE` where the name of a module stands.

  ## Examples

      iex> "v = u.NAME" in Ampule.Test.StructGenerators.places()
      true

  """
  @spec places() :: [String.t(), ...]
  def places, do: @places

  @doc ~S"""
  A script with some of the `places/0` in it, for `named/2`.

  ## Examples

      iex> alias Ampule.Test.Generators
      iex> [template] = Generators.sample(Ampule.Test.StructGenerators.template(), 1, 1)
      iex> template =~ "NAME" or template =~ "MODULE"
      true

  """
  @spec template() :: StreamData.t(String.t())
  def template do
    map(list_of(member_of(@places), min_length: 1, max_length: 4), fn places ->
      @preamble <> Enum.join(places, "\n") <> "\n[u, c, a, p, n, x, v]"
    end)
  end

  @doc ~S"""
  A template or a place with a name in it.

  ## Examples

      iex> Ampule.Test.StructGenerators.named("v = %MODULE{NAME: 1}", "zebra7")
      "v = %Mzebra7{zebra7: 1}"

  """
  @spec named(String.t(), String.t()) :: String.t()
  def named(template, name) when is_binary(template) and is_binary(name) do
    template |> String.replace("MODULE", "M" <> name) |> String.replace("NAME", name)
  end

  @doc ~S"""
  The script that `script/0` and `template/0` start with, which gives each variable
  what it holds first.

  ## Examples

      iex> Ampule.Test.StructGenerators.preamble() =~ "c = @call"
      true

  """
  @spec preamble() :: String.t()
  def preamble, do: @preamble
end
