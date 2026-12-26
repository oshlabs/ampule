defmodule Ampule.TypeTest do
  @moduledoc false
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Ampule.Symbol
  alias Ampule.Test.Generators
  alias Ampule.Test.Script
  alias Ampule.Test.Types
  alias Ampule.Type

  doctest Ampule.Test.Types

  # What a dialect author writes, and the type it stands for.
  @written [
    {"any", :any},
    {"any()", :any},
    {"integer", :integer},
    {"0..100", {:integer, 0, 100}},
    {"-5..5", {:integer, -5, 5}},
    {"-10..-1", {:integer, -10, -1}},
    {"7..7", {:integer, 7, 7}},
    {"0..1_000_000", {:integer, 0, 1_000_000}},
    {"float", :float},
    {"boolean", :boolean},
    {"atom", :atom},
    {"nil", {:literal, nil}},
    {"true", {:literal, true}},
    {":busy", {:literal, :busy}},
    {~S(:"two words"), {:literal, :"two words"}},
    {"text", {:text, nil}},
    {"text()", {:text, nil}},
    {"text(max: 64)", {:text, 64}},
    {"[text]", {:list, {:text, nil}}},
    {"[[0..9]]", {:list, {:list, {:integer, 0, 9}}}},
    {"[{text, 0..9}]", {:list, {:tuple, [{:text, nil}, {:integer, 0, 9}]}}},
    {"[retry: 0..5]", {:options, [retry: {:integer, 0, 5}]}},
    {"[{:retry, 0..5}]", {:options, [retry: {:integer, 0, 5}]}},
    {"[{:retry, 0..5}, {:mode, atom}]", {:options, [retry: {:integer, 0, 5}, mode: :atom]}},
    {"[{:retry, 0..5} | text]",
     {:list, {:union, [{:tuple, [{:literal, :retry}, {:integer, 0, 5}]}, {:text, nil}]}}},
    {"[{:retry, 0..5, any}]", {:list, {:tuple, [{:literal, :retry}, {:integer, 0, 5}, :any]}}},
    {"[timeout: 1..120, secure: boolean]",
     {:options, [timeout: {:integer, 1, 120}, secure: :boolean]}},
    {"{}", {:tuple, []}},
    {"{text}", {:tuple, [{:text, nil}]}},
    {"{text, atom}", {:tuple, [{:text, nil}, :atom]}},
    {"{text, atom, any}", {:tuple, [{:text, nil}, :atom, :any]}},
    {"{:ok, text}", {:tuple, [{:literal, :ok}, {:text, nil}]}},
    {"map", :map},
    {"%{}", :map},
    {"%{name: text, age: 0..150}", {:map, [name: {:text, nil}, age: {:integer, 0, 150}]}},
    {":busy | :free", {:union, [{:literal, :busy}, {:literal, :free}]}},
    {"text | nil", {:union, [{:text, nil}, {:literal, nil}]}},
    {":a | :b | :c", {:union, [{:literal, :a}, {:literal, :b}, {:literal, :c}]}},
    {"{:ok, text} | {:error, atom}",
     {:union, [{:tuple, [{:literal, :ok}, {:text, nil}]}, {:tuple, [{:literal, :error}, :atom]}]}},
    {"text | text", {:text, nil}},
    {"(:a | :b) | :a", {:union, [{:literal, :a}, {:literal, :b}]}}
  ]

  describe "parse/1" do
    for {written, type} <- @written do
      test "reads #{written}" do
        quoted = Code.string_to_quoted!(unquote(written))
        assert Type.parse(quoted) == {:ok, unquote(Macro.escape(type))}
        assert Type.valid?(unquote(Macro.escape(type)))
      end
    end

    # What is not a type, and the start of what is said about it.
    @refused [
      {"string", "string is not a type of a signature. Write text"},
      {"binary", "binary is not a type of a signature. Write text"},
      {"String.t()", "String.t() is written as text"},
      {"term", "term is not a type of a signature. Write any"},
      {"number", "number is not a type of a signature. Write float, or a range"},
      {"pos_integer", "pos_integer is not a type of a signature. Write a range such as 1..100"},
      {"keyword", "keyword is not a type of a signature. Write [name: type]"},
      {"foo", "foo is not a type of a signature. The types are any, integer"},
      {"foo(1)", "foo is not a type of a signature. The types are"},
      {"SIP.URI.t()",
       "SIP.URI.t() is the type of a struct, and stands in a signature of a dialect module"},
      {"5", "a whole number in a type is a range, as in 5..5"},
      {"5..1", "a range is two whole numbers, the lower one first"},
      {"1.0..2.0", "a range is two whole numbers, the lower one first"},
      {"a..b", "a range is two whole numbers, the lower one first"},
      {"1..10//2", "a range in a type has no step"},
      {"text(64)", "text takes one option"},
      {"text(max: 0)", "text takes one option"},
      {"text(min: 1)", "text takes one option"},
      {"[]", "[] is not a type. A list of anything is [any]"},
      {"[text, atom]", "a list type has one type inside"},
      {"[retry: 0..5, retry: 0..9]", "an option is named once, and :retry stands twice"},
      {~S(%{"name" => text}), "a map type names keys that are atoms"},
      {"%{name: text, name: atom}", "a key of a map is named once, and :name stands twice"},
      {":__struct__", "the atom :__struct__ cannot be in a signature"},
      {"%{__struct__: atom}", "the atom :__struct__ cannot be in a signature"},
      {"[__struct__: atom]", "the atom :__struct__ cannot be in a signature"},
      {~S("text"), "this is not a type of a signature"},
      {"1.5", "this is not a type of a signature"},
      {"[foo]", "foo is not a type of a signature"},
      {"{text, foo}", "foo is not a type of a signature"},
      {"text | foo", "foo is not a type of a signature"}
    ]

    for {written, message} <- @refused do
      test "refuses #{written}" do
        quoted = Code.string_to_quoted!(unquote(written))
        assert {:error, message} = Type.parse(quoted)
        assert String.starts_with?(message, unquote(message)), message
      end
    end
  end

  describe "valid?/1" do
    test "is false for what parse/1 never gives" do
      for term <- [
            :text,
            :string,
            nil,
            {:integer, 5, 1},
            {:integer, 1.0, 2},
            {:text, 0},
            {:text, "64"},
            {:literal, "busy"},
            {:literal, :__struct__},
            {:list, :nothing},
            {:tuple, :any},
            {:tuple, [:nothing]},
            {:union, []},
            {:union, [:nothing]},
            {:options, []},
            {:options, [{"retry", :any}]},
            {:options, [retry: :nothing]},
            {:map, [__struct__: :any]},
            {:map, [:name]},
            "text",
            %{}
          ] do
        refute Type.valid?(term), inspect(term)
      end
    end
  end

  describe "check/2" do
    @made_up %Symbol{name: "made_up"}

    # A type, values that are of it, and values that are not.
    @checks [
      {:any, [1, "a", nil, [1], %{}, {}, @made_up], []},
      {:integer, [0, -5, 1_000_000_000_000], [1.0, "1", nil, [1]]},
      {{:integer, 0, 100}, [0, 50, 100], [-1, 101, 50.0, "50", nil]},
      {{:integer, -5, -5}, [-5], [-4, -6, 5]},
      {:float, [1.0, -0.5], [1, "1.0", nil]},
      {:boolean, [true, false], [nil, 0, "true", %Symbol{name: "true"}]},
      {:atom, [:busy, nil, true, @made_up], ["busy", 1, [:busy], %{name: "busy"}]},
      {{:literal, :busy}, [:busy], [:free, "busy", %Symbol{name: "busy"}, nil]},
      {{:literal, nil}, [nil], [false, [], 0, %Symbol{name: "nil"}]},
      {{:text, nil}, ["", "abc", <<255>>], [:abc, 1, ["a"], nil]},
      {{:text, 3}, ["", "abc", "é"], ["abcd", "éé", :abc]},
      {{:list, {:integer, 0, 9}}, [[], [1], [1, 2, 3]], [[10], [1, "2"], 1, {1}, %{}, nil]},
      {{:list, :any}, [[], [1, "a", [nil]]], [{}, %{}, "list"]},
      {{:tuple, []}, [{}], [{1}, [], nil]},
      {{:tuple, [{:text, nil}, :atom]}, [{"a", :b}, {"", nil}],
       [{"a"}, {"a", :b, 1}, {:b, "a"}, ["a", :b]]},
      {:map, [%{}, %{1 => 2}, %{a: 1}], [[], {}, nil, @made_up, [a: 1]]},
      {{:map, [name: {:text, nil}, age: {:integer, 0, 150}]},
       [%{name: "ada", age: 36}, %{name: "ada", age: 36, more: [1]}],
       [
         %{name: "ada"},
         %{name: "ada", age: 200},
         %{"name" => "ada", "age" => 36},
         [name: "ada", age: 36],
         @made_up
       ]},
      {{:options, [timeout: {:integer, 1, 120}, secure: :boolean]},
       [[], [timeout: 5], [secure: true, timeout: 5]],
       [
         [timeout: 500],
         [retry: 1],
         [timeout: 5, timeout: 6],
         [{"timeout", 5}],
         [{@made_up, 5}],
         [:timeout],
         [{:timeout, 5, 6}],
         %{timeout: 5},
         :timeout
       ]},
      {{:union, [{:text, nil}, {:literal, nil}]}, ["a", nil], [1, :a, false]},
      {{:union, [{:tuple, [{:literal, :ok}, :any]}, {:literal, :error}]}, [{:ok, 1}, :error],
       [{:error, 1}, :ok, {:ok}]}
    ]

    for {{type, accepted, refused}, index} <- Enum.with_index(@checks) do
      test "#{index}: #{Type.format(type)}" do
        type = unquote(Macro.escape(type))

        for value <- unquote(Macro.escape(accepted)) do
          assert Type.check(type, value), "#{inspect(value)} should be #{Type.format(type)}"
          assert Types.fits?(type, value)
        end

        for value <- unquote(Macro.escape(refused)) do
          refute Type.check(type, value), "#{inspect(value)} should not be #{Type.format(type)}"
          refute Types.fits?(type, value)
        end
      end
    end

    test "is false for a type that is none, whatever the value" do
      refute Type.check(:nothing, 1)
      refute Type.check({:list, :nothing}, [1])
      assert Type.check({:list, :nothing}, [])
    end

    property "agrees with the second check, on values made for the type and on any others" do
      check all type <- Types.type(),
                value <- one_of([Types.fitting(type), Types.value()]),
                max_runs: 500 do
        assert Type.check(type, value) == Types.fits?(type, value),
               "#{inspect(value)} as #{Type.format(type)}"
      end
    end

    property "accepts a value that was made for the type" do
      check all type <- Types.type(), value <- Types.fitting(type), max_runs: 300 do
        assert Type.check(type, value), "#{inspect(value)} as #{Type.format(type)}"
      end
    end

    property "does not raise, whatever a host hands over" do
      check all type <- Types.type(), term <- Generators.host_term(), max_runs: 300 do
        assert is_boolean(Type.check(type, term))
      end
    end

    test "looks at no more of a value than the type names" do
      long = Enum.to_list(1..200_000)
      {work, true} = Script.work(fn -> Type.check(:any, long) end)
      assert work < 1_000
      {work, false} = Script.work(fn -> Type.check({:list, {:text, nil}}, long) end)
      assert work < 1_000
    end
  end

  describe "format/1" do
    for {written, type} <- [
          {"any", :any},
          {"0..100", {:integer, 0, 100}},
          {"-5..5", {:integer, -5, 5}},
          {"text(max: 64)", {:text, 64}},
          {"[timeout: 1..120, secure: boolean]",
           {:options, [timeout: {:integer, 1, 120}, secure: :boolean]}},
          {"{:ok, text} | :error | nil",
           {:union,
            [{:tuple, [{:literal, :ok}, {:text, nil}]}, {:literal, :error}, {:literal, nil}]}},
          {"%{name: text, tags: [atom]}", {:map, [name: {:text, nil}, tags: {:list, :atom}]}},
          {~S([:"two words"]), {:list, {:literal, :"two words"}}},
          {~S(["two words": float]), {:options, ["two words": :float]}}
        ] do
      test "writes #{written}" do
        assert Type.format(unquote(Macro.escape(type))) == unquote(written)
      end
    end

    property "writes a type so that parse/1 reads the same type" do
      check all type <- Types.type(), max_runs: 300 do
        written = Type.format(type)
        assert Type.parse(Code.string_to_quoted!(written)) == {:ok, type}, written
      end
    end
  end

  describe "words/1" do
    for {type, words} <- [
          {:any, "any value"},
          {:integer, "a whole number"},
          {{:integer, 0, 100}, "a whole number from 0 to 100"},
          {{:integer, 7, 7}, "the number 7"},
          {:float, "a float"},
          {:boolean, "true or false"},
          {:atom, "an atom"},
          {{:literal, :busy}, ":busy"},
          {{:literal, nil}, "nil"},
          {{:text, nil}, "a text"},
          {{:text, 64}, "a text of at most 64 bytes"},
          {:map, "a map"},
          {{:union, [{:literal, :busy}, {:literal, :free}]}, ":busy or :free"},
          {{:union, [{:literal, :a}, {:literal, :b}, {:literal, nil}]}, ":a, :b or nil"},
          {{:union, [{:text, nil}, {:literal, nil}]}, "a text or nil"},
          {{:list, {:integer, 0, 9}}, "of the form [0..9]"},
          {{:union, [{:list, :any}, {:literal, nil}]}, "of the form [any] | nil"},
          {{:tuple, [:any, :any]}, "of the form {any, any}"}
        ] do
      test "says #{words}" do
        assert Type.words(unquote(Macro.escape(type))) == unquote(words)
      end
    end
  end

  describe "atoms/1" do
    test "gives the atoms that are written in a type" do
      assert Type.atoms(:atom) == []
      assert Type.atoms({:text, 5}) == []
      assert Type.atoms({:literal, :busy}) == [:busy]

      type =
        {:union,
         [
           {:tuple, [{:literal, :ok}, {:list, {:literal, :item}}]},
           {:options, [timeout: {:integer, 1, 9}, mode: {:literal, :fast}]},
           {:map, [name: {:text, nil}, state: {:literal, :open}]}
         ]}

      assert Type.atoms(type) == [:ok, :item, :timeout, :mode, :fast, :name, :state, :open]
    end
  end

  describe "unranged?/1 and open?/1" do
    test "find a whole number without a range, wherever a type shows it" do
      for type <- [
            :integer,
            {:list, :integer},
            {:tuple, [{:text, nil}, :integer]},
            {:options, [retry: :integer]},
            {:map, [count: :integer]},
            {:union, [{:literal, nil}, :integer]},
            {:list, {:tuple, [{:union, [:integer, :float]}]}}
          ] do
        assert Type.unranged?(type), Type.format(type)
      end

      for type <- [:any, :map, {:integer, 0, 9}, :float, {:list, {:integer, 0, 9}}, {:text, nil}] do
        refute Type.unranged?(type), Type.format(type)
      end
    end

    test "find the parts of a type that can carry anything" do
      for type <- [
            :any,
            :map,
            {:map, [name: {:text, nil}]},
            {:list, :any},
            {:tuple, [:float, :map]}
          ] do
        assert Type.open?(type), Type.format(type)
      end

      for type <- [:integer, {:integer, 0, 9}, {:list, {:text, 5}}, {:options, [retry: :boolean]}] do
        refute Type.open?(type), Type.format(type)
      end
    end
  end

  describe "spec/2" do
    for {type, from_script, from_host} <- [
          {:any, "term()", "term()"},
          {:integer, "integer()", "integer()"},
          {{:integer, 0, 100}, "0..100", "0..100"},
          {{:integer, -5, 5}, "-5..5", "-5..5"},
          {{:integer, 7, 7}, "7", "7"},
          {{:integer, -7, -7}, "-7", "-7"},
          {:float, "float()", "float()"},
          {:boolean, "boolean()", "boolean()"},
          {:atom, "atom() | Ampule.Symbol.t()", "atom()"},
          {{:literal, :busy}, ":busy", ":busy"},
          {{:literal, nil}, "nil", "nil"},
          {{:text, 64}, "String.t()", "String.t()"},
          {{:list, :atom}, "[atom() | Ampule.Symbol.t()]", "[atom()]"},
          {{:tuple, [{:literal, :ok}, {:text, nil}]}, "{:ok, String.t()}", "{:ok, String.t()}"},
          {{:tuple, [:float, :float, :float]}, "{float(), float(), float()}",
           "{float(), float(), float()}"},
          {:map, "map()", "map()"},
          {{:map, [name: {:text, nil}]},
           "%{required(:name) => String.t(), optional(term()) => term()}",
           "%{required(:name) => String.t(), optional(term()) => term()}"},
          {{:options, [timeout: {:integer, 1, 120}, secure: :boolean]},
           "[{:timeout, 1..120} | {:secure, boolean()}]",
           "[{:timeout, 1..120} | {:secure, boolean()}]"},
          {{:union, [{:literal, :a}, {:literal, :b}, {:literal, nil}]}, ":a | :b | nil",
           ":a | :b | nil"}
        ] do
      test "gives #{from_script} for #{Type.format(type)}" do
        type = unquote(Macro.escape(type))
        assert Macro.to_string(Type.spec(type, :from_script)) == unquote(from_script)
        assert Macro.to_string(Type.spec(type, :from_host)) == unquote(from_host)
      end
    end

    property "gives a typespec that Elixir accepts" do
      check all type <- Types.type(), max_runs: 100 do
        spec = Type.spec(type, :from_script)

        {{:module, _name, _binary, _}, []} =
          Code.eval_quoted(
            quote do
              defmodule unquote(
                          Module.concat(__MODULE__, "Spec#{System.unique_integer([:positive])}")
                        ) do
                @moduledoc false
                @type t :: unquote(spec)
              end
            end
          )
      end
    end
  end
end
