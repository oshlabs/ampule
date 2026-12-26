defmodule Ampule.Test.Generators do
  @moduledoc ~S"""
  Generators of scripts for property tests and fuzz tests.

  - `expression/0` gives a script without mistakes, in the part of the language that
    means the same in Elixir. A test can ask Elixir what such a script should give.
  - `script/0` gives a script as a careless or hostile author might write it: with
    functions that call themselves, with values that grow, and now and then with a
    value of the wrong kind.
  - `noise/0` gives text made of pieces of Elixir in no order.
  - `damaged/0` gives a script of `script/0` with changes at a few random places.
  - `limits/0` and `slices/0` give limits for a run and the steps of its calls.
  - `sample/3` gives the same values of a generator every time it is asked.

  Every operation of the language is in `expression/0` and in `script/0`. An operation
  that is added to the language is added here.

  ## Kinds

  An expression is made for a kind of value: a whole number, a float, a text, true or
  false, nil, or a function of one whole number. That is what lets the generated
  scripts get somewhere: a script of random pieces fails at its first operation.
  `script/0` takes a value of another kind now and then, so that mistakes are found in
  the middle of a run and not only at its start.
  """

  import StreamData

  defstruct vars: %{}, calls: [], call_weight: 0, sloppy: nil

  @typep kind :: :int | :float | :text | :bool | :null | :fun
  @typep context :: %__MODULE__{
           vars: %{optional(kind) => [String.t()]},
           calls: [{String.t(), [kind], kind}],
           call_weight: non_neg_integer,
           sloppy: pos_integer | nil
         }

  @kinds [:int, :float, :text, :bool, :null, :fun]

  # The functions that every script of script/0 defines.
  @calls [
    {"loop", [:int, :int], :int},
    {"deep", [:int], :int},
    {"grow", [:text, :int], :text},
    {"tower", [:fun, :int], :fun},
    {"ping", [:int], :int},
    {"pong", [:int], :int},
    {"mix", [:int, :int], :int}
  ]

  # ------------------------------------------------------------ scripts

  @doc """
  A script that is one expression after a few variables, without mistakes of kind.

  It can still divide by zero.
  """
  @spec expression() :: StreamData.t(String.t())
  def expression do
    context = %__MODULE__{
      vars: %{int: ["i", "j"], float: ["x"], text: ["s", "t"], bool: ["p"]}
    }

    sized(fn size ->
      map(fixed_list([preamble(), any_kind(depth(size), context)]), fn [preamble, expression] ->
        preamble <> expression <> "\n"
      end)
    end)
  end

  @doc """
  A script with functions, loops, values that grow, and sometimes a mistake.
  """
  @spec script() :: StreamData.t(String.t())
  def script do
    bind(member_of([nil, 40, 12]), fn sloppy ->
      context = %__MODULE__{calls: @calls, sloppy: sloppy}
      sized(&script(depth(&1), context))
    end)
  end

  defp script(depth, context) do
    map(fixed_list([definitions(depth, context), main(depth, context)]), fn [defs, main] ->
      defs <> main
    end)
  end

  @doc """
  Text made of pieces of Elixir, with a few bytes that are no text at all.
  """
  @spec noise() :: StreamData.t(binary)
  def noise do
    piece = frequency([{150, member_of(pieces())}, {1, binary(max_length: 6)}])
    between = member_of(["", " ", " ", "\n"])

    map(list_of(fixed_list([piece, between]), max_length: 40), &IO.iodata_to_binary/1)
  end

  @doc """
  A script of `script/0` after one to three changes: bytes taken out, put in, replaced
  or repeated at random places, or the end cut off.
  """
  @spec damaged() :: StreamData.t(binary)
  def damaged do
    change =
      fixed_list([
        member_of([:delete, :insert, :replace, :repeat, :cut]),
        integer(0..1000),
        integer(1..12),
        one_of([member_of(pieces()), binary(max_length: 4)])
      ])

    map(fixed_list([script(), list_of(change, min_length: 1, max_length: 3)]), fn [text, changes] ->
      Enum.reduce(changes, text, &damage/2)
    end)
  end

  @doc """
  Limits for a run, small enough that a script reaches them soon.
  """
  @spec limits() :: StreamData.t(keyword)
  def limits do
    member_of([
      [run_steps: 20_000],
      [run_steps: 5_000, call_depth: 50],
      [run_steps: 30_000, call_depth: 300, value_bytes: 4_096, integer_bits: 128],
      [run_steps: 20_000, value_bytes: 2_000, compare_parts: 30],
      [run_steps: 500, call_depth: 10, value_bytes: 64, integer_bits: 16, compare_parts: 5]
    ])
  end

  @doc """
  The steps of the calls of a run, to be used one after the other and again from the
  first.
  """
  @spec slices() :: StreamData.t([pos_integer, ...])
  def slices do
    list_of(frequency([{3, integer(1..50)}, {2, integer(50..2_000)}]),
      min_length: 1,
      max_length: 4
    )
  end

  @doc """
  The values that a generator gives for a seed: the same ones every time.

  A test that counts what the generators reach uses it, so that it finds the same
  on every run.

      iex> sample = Ampule.Test.Generators.sample(Ampule.Test.Generators.script(), 3, 1)
      iex> sample == Ampule.Test.Generators.sample(Ampule.Test.Generators.script(), 3, 1)
      true
      iex> Enum.all?(sample, &is_binary/1)
      true
  """
  @spec sample(StreamData.t(value), pos_integer, integer) :: [value] when value: term
  def sample(generator, count, seed) when is_integer(count) and count > 0 and is_integer(seed) do
    generator
    |> list_of(length: count)
    |> resize(60)
    |> seeded(seed)
    |> Enum.at(0)
  end

  # ------------------------------------------------------------ the parts of a script

  defp depth(size), do: min(div(size, 15) + 1, 4)

  defp preamble do
    map(
      fixed_list([
        literal(:int),
        literal(:int),
        literal(:float),
        literal(:text),
        literal(:text),
        literal(:bool)
      ]),
      fn [i, j, x, s, t, p] -> "i = #{i}\nj = #{j}\nx = #{x}\ns = #{s}\nt = #{t}\np = #{p}\n" end
    )
  end

  defp definitions(depth, context) do
    in_function = %{context | call_weight: 1}
    with_vars = fn vars -> %{in_function | vars: Map.new(vars)} end

    [
      # a loop of calls in tail position
      map(of_kind(:int, depth, with_vars.(int: ["n", "acc"])), fn step ->
        "def loop(n, acc) do\n  if n <= 0 do\n    acc\n  else\n    loop(n - 1, #{step})\n  end\nend\n\n"
      end),
      # calls that do not return until the last one has
      map(
        fixed_list([
          of_kind(:int, depth, with_vars.(int: ["n"])),
          of_kind(:int, depth, with_vars.(int: ["n"]))
        ]),
        fn [last, each] ->
          "def deep(n) do\n  if n <= 0 do\n    #{last}\n  else\n    #{each} + deep(n - 1)\n  end\nend\n\n"
        end
      ),
      # a text that grows
      map(of_kind(:text, depth, with_vars.(text: ["t"], int: ["n"])), fn next ->
        "def grow(t, n) do\n  if n <= 0, do: t, else: grow(#{next}, n - 1)\nend\n\n"
      end),
      # function values that keep function values: each keeps the one before it
      # twice, so a tower of n has 2 to the power of n parts and is small in memory
      map(of_kind(:int, depth, with_vars.(int: ["q"], fun: ["f", "g"])), fn body ->
        "def tower(f, n) do\n  if n <= 0 do\n    f\n  else\n    g = f\n" <>
          "    tower(fn q -> if q > #{body}, do: f.(q - 1), else: g.(q + 1) end, n - 1)\n" <>
          "  end\nend\n\n"
      end),
      # two functions that call each other
      map(of_kind(:int, depth, with_vars.(int: ["n"])), fn body ->
        "def ping(n) do\n  case n do\n    0 -> 0\n    _ -> pong(n - 1) + #{body}\n  end\nend\n\n"
      end),
      map(of_kind(:int, depth, with_vars.(int: ["n"])), fn body ->
        "defp pong(n), do: (n < 1 && #{body}) || ping(n - 1)\n\n"
      end),
      # a function for some arguments only
      map(of_kind(:int, depth, with_vars.(int: ["b"])), fn body ->
        "def only(true, b), do: #{body}\n\n"
      end),
      # anything at all
      map(any_kind(depth, with_vars.(int: ["a", "b"])), fn body ->
        "def mix(a, b) do\n  #{body}\nend\n\n"
      end)
    ]
    |> fixed_list()
    |> map(&Enum.join/1)
  end

  defp main(depth, context) do
    context = %{
      context
      | call_weight: 6,
        vars: %{int: ["i", "j"], float: ["x"], text: ["s", "t"], bool: ["p"], fun: ["f"]}
    }

    statement =
      one_of([
        map(of_kind(:int, depth, context), &"i = #{&1}\n"),
        map(of_kind(:text, depth, context), &"s = #{&1}\n"),
        map(of_kind(:fun, depth, context), &"f = #{&1}\n"),
        map(of_kind(:bool, depth, context), &"p = #{&1}\n"),
        map(any_kind(depth, context), &"#{&1}\n")
      ])

    map(
      fixed_list([
        preamble(),
        literal(:fun),
        list_of(statement, max_length: 3),
        any_kind(depth, context)
      ]),
      fn [preamble, function, statements, last] ->
        preamble <> "f = #{function}\n" <> Enum.join(statements) <> last <> "\n"
      end
    )
  end

  # ------------------------------------------------------------ expressions

  defp any_kind(depth, %{sloppy: nil} = context),
    do: bind(member_of(@kinds -- [:fun]), &exactly(&1, depth, context))

  defp any_kind(depth, context), do: bind(member_of(@kinds), &exactly(&1, depth, context))

  # An expression of the kind, or with a mistake in it: of any kind.
  @spec of_kind(kind, non_neg_integer, context) :: StreamData.t(String.t())
  defp of_kind(kind, depth, %{sloppy: nil} = context), do: exactly(kind, depth, context)

  defp of_kind(kind, depth, %{sloppy: sloppy} = context) do
    bind(
      frequency([{sloppy, constant(kind)}, {1, member_of(@kinds)}]),
      &exactly(&1, depth, context)
    )
  end

  defp exactly(kind, depth, context) when depth <= 0, do: leaf(kind, context)

  defp exactly(kind, depth, context) do
    calls = for {name, arguments, ^kind} <- context.calls, do: {:call, name, arguments}
    failing = shapes_that_can_fail(kind, context)

    # A shape that can fail is rare: a script has many expressions, and it gets
    # nowhere when one in ten of them ends it.
    shape =
      frequency(
        [{300, member_of(shapes(kind, context))}] ++
          if(calls == [] or context.call_weight == 0,
            do: [],
            else: [{40 * context.call_weight, member_of(calls)}]
          ) ++
          if(failing == [], do: [], else: [{8, member_of(failing)}])
      )

    frequency([{1, leaf(kind, context)}, {5, bind(shape, &shape(&1, kind, depth - 1, context))}])
  end

  defp leaf(kind, context) do
    case Map.get(context.vars, kind, []) do
      [] -> literal(kind)
      names -> one_of([literal(kind), member_of(names)])
    end
  end

  defp literal(:int) do
    one_of([
      integer(-20..20),
      integer(-1_000..1_000),
      member_of([0, 1, 2, 255, 65_536, 1_000_000])
    ])
    |> map(&number/1)
  end

  defp literal(:float),
    do: map(member_of([0.0, 0.5, 1.5, 2.0, -3.25, 100.0, 0.1, 1.0e10, -0.75, 1.0e308]), &number/1)

  defp literal(:text) do
    [?a..?z, ?A..?Z, ?0..?9, ?\s, ?_, ?é, ?→]
    |> string(max_length: 10)
    |> map(&("\"" <> &1 <> "\""))
  end

  defp literal(:bool), do: member_of(["true", "false"])
  defp literal(:null), do: constant("nil")
  defp literal(:fun), do: member_of(["(fn q0 -> q0 end)", "(fn q0 -> q0 + 1 end)"])

  defp number(number) when number < 0, do: "(#{number})"
  defp number(number), do: "#{number}"

  # The shapes an expression of a kind can have. Those of every kind first.
  defp shapes(kind, context) do
    [:if, :if_on_one_line, :block, :or_else, :and_also] ++
      case kind do
        :int ->
          [:add, :subtract, :multiply, :div, :rem, :minus, :plus, :case, :apply, :pipe, :pipe_div] ++
            call_value(context)

        :float ->
          [:divide, :float_add, :float_multiply, :minus]

        :text ->
          [:join, :twice, :interpolate, :case_of_text]

        :bool ->
          [
            :less,
            :less_or_equal,
            :greater,
            :greater_or_equal,
            :equal,
            :not_equal,
            :same_text,
            :text_before,
            :same_bool,
            :and,
            :or,
            :not,
            :bang
          ]

        :null ->
          [:if_without_else]

        :fun ->
          [:fn]
      end
  end

  # Shapes that are right in their kinds and still fail for some values: a pattern
  # that does not match, a function called with an argument too many, a comparison
  # of two large values. They are for script/0 alone, because expression/0 gives
  # scripts that Elixir can run as well.
  defp shapes_that_can_fail(_kind, %{calls: []}), do: []

  defp shapes_that_can_fail(:int, _context),
    do: [:case_without_rest, :match_literal, :one_too_many, :only_for_true]

  defp shapes_that_can_fail(:bool, _context), do: [:case_without_rest, :same_function]
  defp shapes_that_can_fail(_kind, _context), do: [:case_without_rest]

  # f.(x) needs a function value, which expression/0 has none of.
  defp call_value(%{sloppy: nil, vars: vars}) when not is_map_key(vars, :fun), do: []
  defp call_value(_context), do: [:call_value]

  defp shape(:if, kind, depth, context) do
    three(:bool, kind, kind, depth, context, fn condition, first, second ->
      "(if #{condition} do\n  #{first}\nelse\n  #{second}\nend)"
    end)
  end

  defp shape(:if_on_one_line, kind, depth, context) do
    three(:bool, kind, kind, depth, context, fn condition, first, second ->
      "(if #{condition}, do: #{first}, else: #{second})"
    end)
  end

  defp shape(:if_without_else, _kind, depth, context) do
    two(:bool, :null, depth, context, fn condition, first ->
      "(if #{condition} do\n  #{first}\nend)"
    end)
  end

  defp shape(:block, kind, depth, context) do
    bind(member_of([:int, :float, :text, :bool]), fn kind_of_variable ->
      name = "v#{depth}"
      inner = with_variable(context, kind_of_variable, name)

      map(
        fixed_list([of_kind(kind_of_variable, depth, context), of_kind(kind, depth, inner)]),
        fn [value, body] -> "(#{name} = #{value}\n#{body})" end
      )
    end)
  end

  defp shape(:or_else, kind, depth, context) do
    map(fixed_list([member_of(["nil", "false"]), of_kind(kind, depth, context)]), fn [left, right] ->
      "(#{left} || #{right})"
    end)
  end

  defp shape(:and_also, kind, depth, context) do
    bind(member_of([:int, :float, :text]), fn kind_that_counts_as_true ->
      two(kind_that_counts_as_true, kind, depth, context, &"(#{&1} && #{&2})")
    end)
  end

  defp shape(:add, _kind, depth, context), do: two(:int, :int, depth, context, &"(#{&1} + #{&2})")

  defp shape(:subtract, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} - #{&2})")

  defp shape(:multiply, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} * #{&2})")

  defp shape(:div, _kind, depth, context),
    do: two(:int, :int, depth, context, &"div(#{&1}, #{&2})")

  defp shape(:rem, _kind, depth, context),
    do: two(:int, :int, depth, context, &"rem(#{&1}, #{&2})")

  defp shape(:minus, kind, depth, context), do: map(of_kind(kind, depth, context), &"(-#{&1})")
  defp shape(:plus, kind, depth, context), do: map(of_kind(kind, depth, context), &"(+#{&1})")

  defp shape(:divide, _kind, depth, context),
    do:
      map(fixed_list([number_of(depth, context), number_of(depth, context)]), fn [a, b] ->
        "(#{a} / #{b})"
      end)

  defp shape(:float_add, _kind, depth, context),
    do:
      map(fixed_list([of_kind(:float, depth, context), number_of(depth, context)]), fn [a, b] ->
        "(#{a} + #{b})"
      end)

  defp shape(:float_multiply, _kind, depth, context),
    do:
      map(fixed_list([number_of(depth, context), of_kind(:float, depth, context)]), fn [a, b] ->
        "(#{a} * #{b})"
      end)

  defp shape(:case, kind, depth, context) do
    name = "v#{depth}"

    bind(boolean(), fn named? ->
      # The last clause takes any value, with a name for it or without.
      {pattern, inner} =
        if named?, do: {name, with_variable(context, :int, name)}, else: {"_", context}

      map(
        fixed_list([
          of_kind(:int, depth, context),
          literal(:int),
          of_kind(kind, depth, context),
          of_kind(kind, depth, inner)
        ]),
        fn [subject, literal, first, second] ->
          "(case #{subject} do\n  #{literal} -> #{first}\n  #{pattern} -> #{second}\nend)"
        end
      )
    end)
  end

  defp shape(:case_without_rest, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:int, depth, context),
        integer(-2..2),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, literal, first, second] ->
        "(case #{subject} do\n  #{literal} -> #{first}\n  #{literal + 1} -> #{second}\nend)"
      end
    )
  end

  defp shape(:match_literal, _kind, depth, context) do
    map(fixed_list([integer(-2..2), of_kind(:int, depth, context)]), fn [literal, value] ->
      "(#{literal} = #{value})"
    end)
  end

  defp shape(:only_for_true, _kind, depth, context),
    do: two(:bool, :int, depth, context, &"only(#{&1}, #{&2})")

  defp shape(:one_too_many, _kind, depth, context),
    do: two(:fun, :int, depth, context, &"#{&1}.(#{&2}, 1)")

  # The same expression twice gives two values that are equal part for part, which
  # is the comparison that costs the most.
  defp shape(:same_function, _kind, depth, context) do
    one_of([
      map(of_kind(:fun, depth, context), &"(#{&1} == #{&1})"),
      map(fixed_list([of_kind(:fun, depth, context), integer(1..12)]), fn [function, rounds] ->
        "(tower(#{function}, #{rounds}) == tower(#{function}, #{rounds}))"
      end),
      map(fixed_list([of_kind(:text, depth, context), integer(1..12)]), fn [text, rounds] ->
        "(grow(#{text}, #{rounds}) == grow(#{text}, #{rounds}))"
      end)
    ])
  end

  defp shape(:case_of_text, kind, depth, context) do
    map(
      fixed_list([
        of_kind(:text, depth, context),
        literal(:text),
        of_kind(kind, depth, context),
        of_kind(kind, depth, context)
      ]),
      fn [subject, literal, first, second] ->
        "(case #{subject} do\n  #{literal} -> #{first}\n  _ -> #{second}\nend)"
      end
    )
  end

  defp shape(:apply, _kind, depth, context) do
    name = "q#{depth}"
    inner = with_variable(context, :int, name)

    map(fixed_list([of_kind(:int, depth, inner), of_kind(:int, depth, context)]), fn [
                                                                                       body,
                                                                                       argument
                                                                                     ] ->
      "(fn #{name} -> #{body} end).(#{argument})"
    end)
  end

  defp shape(:pipe, _kind, depth, context) do
    name = "q#{depth}"
    inner = with_variable(context, :int, name)

    map(fixed_list([of_kind(:int, depth, inner), of_kind(:int, depth, context)]), fn [
                                                                                       body,
                                                                                       argument
                                                                                     ] ->
      "(#{argument} |> (fn #{name} -> #{body} end).())"
    end)
  end

  defp shape(:pipe_div, _kind, depth, context),
    do: two(:int, :int, depth, context, &"(#{&1} |> div(#{&2}))")

  defp shape(:call_value, _kind, depth, context),
    do: two(:fun, :int, depth, context, &"#{&1}.(#{&2})")

  defp shape(:fn, _kind, depth, context) do
    name = "q#{depth}"
    map(of_kind(:int, depth, with_variable(context, :int, name)), &"(fn #{name} -> #{&1} end)")
  end

  defp shape({:call, name, kinds}, _kind, depth, context) do
    kinds
    |> Enum.map(&of_kind(&1, depth, context))
    |> fixed_list()
    |> map(&"#{name}(#{Enum.join(&1, ", ")})")
  end

  defp shape(:join, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} <> #{&2})")

  # In a loop this is a text that doubles with every round.
  defp shape(:twice, _kind, depth, context),
    do: map(of_kind(:text, depth, context), &"(#{&1} <> #{&1})")

  defp shape(:interpolate, _kind, depth, context) do
    plain = string([?a..?z, ?\s, ?é], max_length: 6)

    map(fixed_list([plain, any_kind(depth, context), plain]), fn [before, value, later] ->
      "\"" <> before <> "\#{" <> value <> "}" <> later <> "\""
    end)
  end

  defp shape(:less, _kind, depth, context), do: numbers(depth, context, "<")
  defp shape(:less_or_equal, _kind, depth, context), do: numbers(depth, context, "<=")
  defp shape(:greater, _kind, depth, context), do: numbers(depth, context, ">")
  defp shape(:greater_or_equal, _kind, depth, context), do: numbers(depth, context, ">=")
  defp shape(:equal, _kind, depth, context), do: numbers(depth, context, "==")
  defp shape(:not_equal, _kind, depth, context), do: numbers(depth, context, "!=")

  defp shape(:same_text, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} == #{&2})")

  defp shape(:text_before, _kind, depth, context),
    do: two(:text, :text, depth, context, &"(#{&1} < #{&2})")

  defp shape(:same_bool, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} != #{&2})")

  defp shape(:and, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} and #{&2})")

  defp shape(:or, _kind, depth, context),
    do: two(:bool, :bool, depth, context, &"(#{&1} or #{&2})")

  defp shape(:not, _kind, depth, context), do: map(of_kind(:bool, depth, context), &"(not #{&1})")
  defp shape(:bang, _kind, depth, context), do: map(any_kind(depth, context), &"(!#{&1})")

  defp two(first, second, depth, context, format) do
    map(fixed_list([of_kind(first, depth, context), of_kind(second, depth, context)]), fn [a, b] ->
      format.(a, b)
    end)
  end

  defp three(first, second, third, depth, context, format) do
    map(
      fixed_list([
        of_kind(first, depth, context),
        of_kind(second, depth, context),
        of_kind(third, depth, context)
      ]),
      fn [a, b, c] -> format.(a, b, c) end
    )
  end

  defp number_of(depth, context),
    do: bind(member_of([:int, :float]), &of_kind(&1, depth, context))

  defp numbers(depth, context, operator) do
    map(fixed_list([number_of(depth, context), number_of(depth, context)]), fn [a, b] ->
      "(#{a} #{operator} #{b})"
    end)
  end

  defp with_variable(context, kind, name),
    do: %{context | vars: Map.update(context.vars, kind, [name], &[name | &1])}

  # ------------------------------------------------------------ noise and damage

  defp pieces do
    ~w(def defp do end fn -> if else case cond with <- when = == === != !== < > <= >=
       + - * / <> ++ -- |> | || && ! and or not in \( \) [ ] { } %{ % << >> :: , . .. ...
       : ; & &1 ^ @ ~r/a/ ~s\(x\) ?a :ok :"quoted" "text" 'c' """ 1 1.5 0x1F 1_000
       1.0e10 x y f f\( x.y x.\( Foo Foo.bar nil true false _ __MODULE__ __ENV__ quote
       unquote try rescue catch after receive send spawn import require alias use
       defmodule defmacro raise throw exit apply for div rem) ++
      [
        "~w(a b)",
        "div(1, 0)",
        "loop(9, 9)",
        "\"a\#{",
        "}\"",
        "\#{",
        "# comment",
        "\n",
        "\n\n",
        "\t",
        "\\",
        "\\\\",
        "\"\\x",
        "é",
        "→",
        "é = ",
        "99999999999999999999999999999999999999999999",
        "1.0e308 * 10",
        String.duplicate("(", 30),
        String.duplicate("x = ", 20),
        String.duplicate("a", 300)
      ]
  end

  defp damage([kind, at, length, piece], text) do
    size = byte_size(text)
    at = div(at * size, 1001)
    length = min(length, size - at)
    before = binary_part(text, 0, at)
    middle = binary_part(text, at, length)
    later = binary_part(text, at + length, size - at - length)

    case kind do
      :delete -> before <> later
      :insert -> before <> piece <> middle <> later
      :replace -> before <> piece <> later
      :repeat -> before <> middle <> middle <> later
      :cut -> before
    end
  end
end
