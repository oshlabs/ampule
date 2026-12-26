defmodule Ampule.Machine do
  @moduledoc false
  # The interpreter.
  #
  # A program is a table of numbered nodes. The state of a run says which node is
  # worked on next, holds the variables of the function that is active, and holds
  # the continuation: a list of frames that says what remains to be done with the
  # value that comes next. All of it is plain data. Nothing about the script is
  # kept on the stack of the BEAM, so the machine can stop between any two steps
  # and hand its state back.
  #
  # ## Steps
  #
  # Working on one node is one step. Work whose amount depends on the size of a
  # value, or on how much of the program is looked at, is charged more steps: a
  # text that is joined or compared, a clause that is tried. Such an operation
  # can take the count below zero. The run then stops before the next node, and
  # what it owes is paid by the next call.
  #
  # ## Frames
  #
  #     {:seq, node, next}                the statements of a block
  #     {:match, node}                    the right side of = is being worked on
  #     {:if, node}, {:case, node}
  #     {:op1, node}, {:op2l, node}, {:op2r, node, left}
  #     {:logic, node}                    the left side of and, or, && and ||
  #     {:interp, node, rest, parts, size}
  #     {:args, node, rest, values}       the arguments of a call
  #     {:applyf, node}                   the function of f.(x) is being worked on
  #     {:applya, node, function, rest, values}
  #     {:ret, variables, call}           a call returns to its caller
  #
  # A frame names its node and reads the rest from the program, which keeps a
  # stored state small.
  #
  # ## Errors
  #
  # Every operation checks what it is given and returns an error value. Nothing
  # in here raises on purpose, and a rescue around the whole turns anything that
  # raises all the same into an error of fixed size, because an exception that
  # leaves this module would carry values of the script with it.

  import Bitwise, only: [bsl: 2, bsr: 2]

  alias Ampule.Function
  alias Ampule.Limits

  # What stays the same for the whole of a call is in one tuple, "m": the nodes,
  # the functions, the first whole number that is too large, and the limits on
  # the depth of calls, the size of a value and the parts of a comparison.
  defmacrop node_at(m, id) do
    quote do: :erlang.element(unquote(id) + 1, :erlang.element(1, unquote(m)))
  end

  defmacrop function_at(m, index) do
    quote do: :erlang.element(unquote(index) + 1, :erlang.element(2, unquote(m)))
  end

  defmacrop integer_limit(m), do: quote(do: :erlang.element(3, unquote(m)))
  defmacrop call_depth(m), do: quote(do: :erlang.element(4, unquote(m)))
  defmacrop value_bytes(m), do: quote(do: :erlang.element(5, unquote(m)))
  defmacrop compare_parts(m), do: quote(do: :erlang.element(6, unquote(m)))

  @typedoc "Where a run stands between two steps."
  @type state ::
          {:eval, node :: non_neg_integer, env :: map, continuation :: list,
           depth :: non_neg_integer}

  @typedoc "Where an error happened: the node, the variables and the continuation."
  @type place :: {non_neg_integer, map, list} | nil

  @type result ::
          {:done, value :: term, steps_left :: integer}
          | {:paused, state, steps_left :: integer}
          | {:error, reason :: atom, values :: [term], place, steps_left :: integer}

  @doc "The state of a run that has not done anything yet."
  @spec start(tuple) :: state
  def start({_nodes, functions, main}) do
    {0, [{[], nil, body}]} = elem(functions, main)
    {:eval, body, %{}, [], 0}
  end

  @doc ~S"""
  Runs for at most the given number of steps.

  The count that comes back is what is left of them. It is below zero when the
  last operation cost more than was left.
  """
  @spec run(tuple, Limits.t(), state, integer) :: result
  def run({nodes, functions, _main}, %Limits{} = limits, {:eval, id, env, k, depth}, steps)
      when is_integer(steps) do
    m =
      {nodes, functions, bsl(1, limits.integer_bits), limits.call_depth, limits.value_bytes,
       limits.compare_parts}

    eval(id, env, k, steps, depth, m)
  rescue
    _exception -> {:error, :internal, [], nil, 0}
  catch
    _kind, _reason -> {:error, :internal, [], nil, 0}
  end

  # ------------------------------------------------------------ a node
  #
  # eval works on a node. It either has a value at once and hands it to cont, or
  # starts on a part of the node and leaves a frame that says how to go on.
  #
  # The functions of this loop call each other for every step, and what they
  # hand on is the same from one to the next: the variables, the continuation,
  # the steps that are left, the depth and "m". Those five stand at the same
  # places in the arguments of all of them, the second to the sixth, so that a
  # call moves one or two values and not all of them. Measured, with the node as
  # the first argument of node/7 and everything else moved by one place, a step
  # took 54 ns in place of 24 ns.

  defp eval(id, env, k, gas, depth, _m) when gas <= 0,
    do: {:paused, {:eval, id, env, k, depth}, gas}

  defp eval(id, env, k, gas, depth, m),
    do: node(id, env, k, gas - 1, depth, m, node_at(m, id))

  defp node(_id, env, k, gas, depth, m, {:lit, value}), do: cont(value, env, k, gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:var, slot}) do
    case env do
      %{^slot => value} -> cont(value, env, k, gas, depth, m)
      _unbound -> {:error, :internal, [], {id, env, k}, gas}
    end
  end

  defp node(id, env, k, gas, depth, m, {:op2, _operator, left, _right}),
    do: eval(left, env, [{:op2l, id} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:call, function, [], _tail?}),
    do: call(function, env, k, gas, depth, m, id, [])

  defp node(id, env, k, gas, depth, m, {:call, _function, [first | rest], _tail?}),
    do: eval(first, env, [{:args, id, rest, []} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:if, condition, _then, _otherwise}),
    do: eval(condition, env, [{:if, id} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:match, _pattern, value}),
    do: eval(value, env, [{:match, id} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:seq, ids}),
    do: eval(:erlang.element(1, ids), env, [{:seq, id, 2} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:case, subject, _clauses}),
    do: eval(subject, env, [{:case, id} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:op1, _operator, operand}),
    do: eval(operand, env, [{:op1, id} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:apply, function, _args, _tail?}),
    do: eval(function, env, [{:applyf, id} | k], gas, depth, m)

  defp node(_id, env, k, gas, depth, m, {:fn, index, arity, []}),
    do: cont(%Function{index: index, arity: arity, env: %{}}, env, k, gas, depth, m)

  # A function value keeps the variables that its body reads, and making it
  # costs a step for each of them.
  defp node(_id, env, k, gas, depth, m, {:fn, index, arity, kept}) do
    kept = :maps.with(kept, env)
    function = %Function{index: index, arity: arity, env: kept}
    cont(function, env, k, gas - map_size(kept), depth, m)
  end

  defp node(_id, env, k, gas, depth, m, {:interp, []}), do: cont("", env, k, gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:interp, [first | rest]}),
    do: eval(first, env, [{:interp, id, rest, [], 0} | k], gas, depth, m)

  # and, or, && and ||
  defp node(id, env, k, gas, depth, m, {_logic, left, _right}),
    do: eval(left, env, [{:logic, id} | k], gas, depth, m)

  # ------------------------------------------------------------ a value
  #
  # cont hands a value to the frame that waits for it.

  defp cont(value, _env, [], gas, _depth, _m), do: {:done, value, gas}

  defp cont(value, env, [{:op2l, id} | k], gas, depth, m) do
    {:op2, _operator, _left, right} = node_at(m, id)
    eval(right, env, [{:op2r, id, value} | k], gas, depth, m)
  end

  defp cont(value, env, [{:op2r, id, left} | k], gas, depth, m) do
    {:op2, operator, _left, _right} = node_at(m, id)

    case op2(operator, left, value, m) do
      {:ok, result} -> cont(result, env, k, gas, depth, m)
      {:ok, result, cost} -> cont(result, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:args, id, [], values} | k], gas, depth, m) do
    {:call, function, _args, _tail?} = node_at(m, id)
    call(function, env, k, gas, depth, m, id, :lists.reverse(values, [value]))
  end

  defp cont(value, env, [{:args, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:args, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, _env, [{:ret, caller_env, _call} | k], gas, depth, m),
    do: cont(value, caller_env, k, gas, depth - 1, m)

  # The last statement of a block leaves no frame, so that a call in it can be
  # a call in tail position.
  defp cont(_value, env, [{:seq, id, next} | k], gas, depth, m) do
    {:seq, ids} = node_at(m, id)
    statement = :erlang.element(next, ids)

    if next == tuple_size(ids),
      do: eval(statement, env, k, gas, depth, m),
      else: eval(statement, env, [{:seq, id, next + 1} | k], gas, depth, m)
  end

  defp cont(value, env, [{:if, id} | k], gas, depth, m) do
    {:if, _condition, then, otherwise} = node_at(m, id)

    if value === nil or value === false,
      do: eval(otherwise, env, k, gas, depth, m),
      else: eval(then, env, k, gas, depth, m)
  end

  defp cont(value, env, [{:match, id} | k], gas, depth, m) do
    {:match, pattern, _value} = node_at(m, id)

    case match(pattern, value, env) do
      {:ok, env} -> cont(value, env, k, gas, depth, m)
      :nomatch -> {:error, :no_match, [value], {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:case, id} | k], gas, depth, m) do
    {:case, _subject, clauses} = node_at(m, id)

    case select(clauses, value, env, gas) do
      {:ok, body, env, gas} -> eval(body, env, k, gas, depth, m)
      {:nomatch, gas} -> {:error, :no_clause, [value], {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:op1, id} | k], gas, depth, m) do
    {:op1, operator, _operand} = node_at(m, id)

    case op1(operator, value) do
      {:ok, result} -> cont(result, env, k, gas, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:logic, id} | k], gas, depth, m),
    do: logic(value, env, k, gas, depth, m, id, node_at(m, id))

  defp cont(value, env, [{:applyf, id} | k], gas, depth, m) do
    case node_at(m, id) do
      {:apply, _function, [], _tail?} ->
        apply_value(value, env, k, gas, depth, m, id, [])

      {:apply, _function, [first | rest], _tail?} ->
        eval(first, env, [{:applya, id, value, rest, []} | k], gas, depth, m)
    end
  end

  defp cont(value, env, [{:applya, id, function, [], values} | k], gas, depth, m),
    do: apply_value(function, env, k, gas, depth, m, id, :lists.reverse(values, [value]))

  defp cont(value, env, [{:applya, id, function, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:applya, id, function, rest, [value | values]} | k], gas, depth, m)

  # The pieces of a text with values in it are joined when the last one is
  # there. Their size is checked before that, piece by piece.
  defp cont(value, env, [{:interp, id, rest, parts, size} | k], gas, depth, m) do
    case as_text(value) do
      {:ok, text} when size + byte_size(text) > value_bytes(m) ->
        {:error, :value_too_large, [size + byte_size(text), value_bytes(m)], {id, env, k}, gas}

      {:ok, text} when rest == [] ->
        size = size + byte_size(text)
        joined = :erlang.iolist_to_binary(:lists.reverse(parts, [text]))
        cont(joined, env, k, gas - bsr(size, 4), depth, m)

      {:ok, text} ->
        frame = {:interp, id, tl(rest), [text | parts], size + byte_size(text)}
        eval(hd(rest), env, [frame | k], gas, depth, m)

      :error ->
        {:error, :not_for_text, [value], {id, env, k}, gas}
    end
  end

  # The left side of and, or, && and || is there. The right side is worked on
  # only when the left side does not decide, and its value is the result.
  defp logic(value, env, k, gas, depth, m, _id, {:andalso, _left, right}) do
    if value === nil or value === false,
      do: cont(value, env, k, gas, depth, m),
      else: eval(right, env, k, gas, depth, m)
  end

  defp logic(value, env, k, gas, depth, m, _id, {:orelse, _left, right}) do
    if value === nil or value === false,
      do: eval(right, env, k, gas, depth, m),
      else: cont(value, env, k, gas, depth, m)
  end

  defp logic(true, env, k, gas, depth, m, _id, {:and, _left, right}),
    do: eval(right, env, k, gas, depth, m)

  defp logic(false, env, k, gas, depth, m, _id, {:and, _left, _right}),
    do: cont(false, env, k, gas, depth, m)

  defp logic(true, env, k, gas, depth, m, _id, {:or, _left, _right}),
    do: cont(true, env, k, gas, depth, m)

  defp logic(false, env, k, gas, depth, m, _id, {:or, _left, right}),
    do: eval(right, env, k, gas, depth, m)

  defp logic(value, env, k, gas, _depth, _m, id, {operator, _left, _right}),
    do: {:error, :not_boolean, [operator, value], {id, env, k}, gas}

  # ------------------------------------------------------------ calls

  # A call of a function with a name.
  defp call(index, env, k, gas, depth, m, id, args) do
    case select_clause(function_at(m, index), args, %{}, gas) do
      {:ok, body, callee_env, gas} -> enter(body, env, k, gas, depth, m, id, callee_env)
      {:nomatch, gas} -> {:error, :no_function_clause, [], {id, env, k}, gas}
    end
  end

  # A call of a function value, which brings the variables it kept.
  defp apply_value(
         %Function{index: index, arity: arity, env: kept},
         env,
         k,
         gas,
         depth,
         m,
         id,
         args
       )
       when length(args) == arity do
    case select_clause(function_at(m, index), args, kept, gas) do
      {:ok, body, callee_env, gas} -> enter(body, env, k, gas, depth, m, id, callee_env)
      {:nomatch, gas} -> {:error, :no_function_clause, [], {id, env, k}, gas}
    end
  end

  defp apply_value(%Function{} = function, env, k, gas, _depth, _m, id, args),
    do: {:error, :wrong_arity, [function, length(args)], {id, env, k}, gas}

  defp apply_value(other, env, k, gas, _depth, _m, id, _args),
    do: {:error, :not_a_function, [other], {id, env, k}, gas}

  # Goes into the body of a function, with the variables that its parameters
  # bound.
  #
  # A call in tail position takes the place of its caller: no frame, and no
  # deeper. Any other call leaves a frame that brings the variables of the
  # caller back, and counts towards the depth.
  defp enter(body, env, k, gas, depth, m, id, callee_env) do
    cond do
      tail?(node_at(m, id)) -> eval(body, callee_env, k, gas, depth, m)
      depth >= call_depth(m) -> {:error, :call_depth, [call_depth(m)], {id, env, k}, gas}
      true -> eval(body, callee_env, [{:ret, env, id} | k], gas, depth + 1, m)
    end
  end

  defp tail?({:call, _function, _args, tail?}), do: tail?
  defp tail?({:apply, _function, _args, tail?}), do: tail?

  defp select_clause({_arity, clauses}, args, env, gas),
    do: select_clause(clauses, args, env, gas)

  defp select_clause([], _args, _env, gas), do: {:nomatch, gas}

  defp select_clause([{patterns, _guard, body} | rest], args, env, gas) do
    case match_all(patterns, args, env) do
      {:ok, env} -> {:ok, body, env, gas}
      :nomatch -> select_clause(rest, args, env, gas - 1)
    end
  end

  # ------------------------------------------------------------ patterns

  defp select([], _value, _env, gas), do: {:nomatch, gas}

  defp select([{pattern, _guard, body} | rest], value, env, gas) do
    case match(pattern, value, env) do
      {:ok, env} -> {:ok, body, env, gas}
      :nomatch -> select(rest, value, env, gas - weight(pattern))
    end
  end

  # What a clause that did not match costs: a step, and more for a text, which
  # is compared byte by byte.
  defp weight({:plit, text}) when is_binary(text), do: 1 + bsr(byte_size(text), 6)
  defp weight(_pattern), do: 1

  defp match({:pvar, slot}, value, env), do: {:ok, :maps.put(slot, value, env)}
  defp match(:pany, _value, env), do: {:ok, env}
  defp match({:plit, literal}, value, env) when literal === value, do: {:ok, env}
  defp match(_pattern, _value, _env), do: :nomatch

  defp match_all([], [], env), do: {:ok, env}

  defp match_all([pattern | patterns], [value | values], env) do
    case match(pattern, value, env) do
      {:ok, env} -> match_all(patterns, values, env)
      :nomatch -> :nomatch
    end
  end

  # ------------------------------------------------------------ operators

  defp op1(:-, value) when is_number(value), do: {:ok, -value}
  defp op1(:+, value) when is_number(value), do: {:ok, value}

  defp op1(operator, value) when operator in [:-, :+],
    do: {:error, :not_a_number, [operator, value]}

  defp op1(:not, value) when is_boolean(value), do: {:ok, not value}
  defp op1(:not, value), do: {:error, :not_boolean, [:not, value]}
  defp op1(:!, value), do: {:ok, value === nil or value === false}

  defp op2(:+, a, b, m) when is_integer(a) and is_integer(b), do: whole(a + b, m)
  defp op2(:-, a, b, m) when is_integer(a) and is_integer(b), do: whole(a - b, m)
  defp op2(:*, a, b, m) when is_integer(a) and is_integer(b), do: whole(a * b, m)

  defp op2(operator, a, b, _m) when operator in [:+, :-, :*, :/] do
    cond do
      not (is_number(a) and is_number(b)) -> {:error, :not_numbers, [a, b]}
      operator == :/ and b == 0 -> {:error, :division_by_zero, [a]}
      true -> float(operator, a, b)
    end
  end

  defp op2(operator, a, b, _m) when operator in [:div, :rem] do
    cond do
      not (is_integer(a) and is_integer(b)) -> {:error, :not_whole_numbers, [a, b]}
      b == 0 -> {:error, :division_by_zero, [a]}
      operator == :div -> {:ok, div(a, b)}
      true -> {:ok, rem(a, b)}
    end
  end

  defp op2(:<>, a, b, m) do
    if is_binary(a) and is_binary(b) do
      size = byte_size(a) + byte_size(b)

      if size > value_bytes(m),
        do: {:error, :value_too_large, [size, value_bytes(m)]},
        else: {:ok, a <> b, bsr(size, 4)}
    else
      {:error, :not_text, [a, b]}
    end
  end

  defp op2(operator, a, b, m) when operator in [:==, :!=] do
    case equal(a, b, compare_parts(m)) do
      {same?, left} -> {:ok, same? == (operator == :==), compare_parts(m) - left}
      :over -> {:error, :comparison_too_large, [compare_parts(m)]}
    end
  end

  defp op2(operator, a, b, _m) when is_number(a) and is_number(b),
    do: {:ok, order(operator, a, b)}

  defp op2(operator, a, b, _m) when is_binary(a) and is_binary(b),
    do: {:ok, order(operator, a, b), bsr(min(byte_size(a), byte_size(b)), 3)}

  defp op2(_operator, a, b, _m), do: {:error, :not_ordered, [a, b]}

  defp order(:<, a, b), do: a < b
  defp order(:<=, a, b), do: a <= b
  defp order(:>, a, b), do: a > b
  defp order(:>=, a, b), do: a >= b

  defp whole(result, m) do
    limit = integer_limit(m)

    if result < limit and result > -limit,
      do: {:ok, result},
      else: {:error, :number_too_large, []}
  end

  # Arithmetic with a float in it. The BEAM raises when the result does not fit
  # into a float, and when a whole number is too large to become one.
  defp float(operator, a, b) do
    {:ok,
     case operator do
       :+ -> a + b
       :- -> a - b
       :* -> a * b
       :/ -> a / b
     end}
  rescue
    ArithmeticError -> {:error, :float_overflow, []}
  end

  defp as_text(value) when is_binary(value), do: {:ok, value}
  defp as_text(value) when is_integer(value), do: {:ok, Integer.to_string(value)}
  defp as_text(value) when is_float(value), do: {:ok, Float.to_string(value)}
  defp as_text(true), do: {:ok, "true"}
  defp as_text(false), do: {:ok, "false"}
  defp as_text(nil), do: {:ok, ""}
  defp as_text(_value), do: :error

  # ------------------------------------------------------------ equality
  #
  # Two values are compared part by part, and every part is counted. The BEAM's
  # own == would walk through a value however large it is, and a function value
  # keeps variables that can keep function values in turn.
  #
  # Gives {same?, parts that are left}, or :over when the count is used up.

  defp equal(_a, _b, left) when left <= 0, do: :over
  defp equal(a, b, left) when is_number(a) and is_number(b), do: {a == b, left - 1}

  defp equal(a, b, left) when is_binary(a) and is_binary(b) do
    if byte_size(a) == byte_size(b),
      do: {a == b, left - 1 - bsr(byte_size(a), 3)},
      else: {false, left - 1}
  end

  defp equal(%Function{} = a, %Function{} = b, left) do
    if a.index == b.index and map_size(a.env) == map_size(b.env),
      do: equal_envs(:maps.next(:maps.iterator(a.env)), b.env, left - 1),
      else: {false, left - 1}
  end

  defp equal(a, b, left), do: {a === b and not is_map(a), left - 1}

  defp equal_envs(:none, _other, left), do: {true, left}

  defp equal_envs({slot, value, iterator}, other, left) do
    case other do
      %{^slot => other_value} ->
        case equal(value, other_value, left) do
          {true, left} -> equal_envs(:maps.next(iterator), other, left)
          result -> result
        end

      _missing ->
        {false, left}
    end
  end
end
