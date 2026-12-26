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
  #     {:build, node, rest, values}      the parts of a tuple, a list or a map
  #     {:field, node}                    the map of map.name is being worked on
  #     {:args, node, rest, values}       the arguments of a call
  #     {:cargs, node, rest, values}      the arguments of a call of a command
  #     {:eargs, node, rest, values}      the arguments of a call of an effect
  #     {:applyf, node}                   the function of f.(x) is being worked on
  #     {:applya, node, function, rest, values}
  #     {:ret, variables, call}           a call returns to its caller
  #
  # A frame names its node and reads the rest from the program, which keeps a
  # stored state small.
  #
  # ## Effects
  #
  # A call of an effect ends the call of the machine. Its arguments are worked
  # on like those of any call, and then the machine hands back where it stands
  # with those values. What happens next is not its business: the run checks the
  # arguments, counts the quota and makes the request. The run goes on when the
  # machine is given the answer, as the value of the call.
  #
  # ## Errors
  #
  # Every operation checks what it is given and returns an error value. Nothing
  # in here raises on purpose, and a rescue around the whole turns anything that
  # raises all the same into an error of fixed size, because an exception that
  # leaves this module would carry values of the script with it.

  import Bitwise, only: [bsl: 2, bsr: 2]
  import Ampule.Walk, only: [is_key: 1, is_plain_map: 1]

  alias Ampule.Command
  alias Ampule.Function
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Walk

  # What stays the same for the whole of a call is in one tuple, "m": the nodes,
  # the functions, the first whole number that is too large, the limits on the
  # depth of calls, the size of a value and the parts of a comparison, what a
  # call of a command needs (the vocabulary by name and all the limits), and the
  # values of the context.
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
  defmacrop door(m), do: quote(do: :erlang.element(7, unquote(m)))
  defmacrop context(m), do: quote(do: :erlang.element(8, unquote(m)))

  @typedoc ~S"""
  Where a run stands between two steps.

  - `:eval`: this node is worked on next.
  - `:effect`: the arguments of the call of an effect at this node are there, and the
    request has not been made.
  - `:wait`: the request has been made, and the answer of the host is awaited.
  - `:cont`: the answer is there, as the value of the call at this node.
  """
  @type state ::
          {:eval, node :: non_neg_integer, env :: map, continuation :: list,
           depth :: non_neg_integer}
          | {:effect, node :: non_neg_integer, values :: [term], env :: map, continuation :: list,
             depth :: non_neg_integer}
          | {:wait, node :: non_neg_integer, env :: map, continuation :: list,
             depth :: non_neg_integer}
          | {:cont, node :: non_neg_integer, value :: term, env :: map, continuation :: list,
             depth :: non_neg_integer}

  @typedoc "Where an error happened: the node, the variables and the continuation."
  @type place :: {non_neg_integer, map, list} | nil

  @type result ::
          {:done, value :: term, steps_left :: integer}
          | {:paused, state, steps_left :: integer}
          | {:effect, node :: non_neg_integer, values :: [term], env :: map, continuation :: list,
             depth :: non_neg_integer, steps_left :: integer}
          | {:error, reason :: atom, values :: [term], place, steps_left :: integer}

  @doc "The state of a run that has not done anything yet."
  @spec start(tuple) ::
          {:eval, node :: non_neg_integer, env :: map, continuation :: list,
           depth :: non_neg_integer}
  def start({_nodes, functions, main, _names}) do
    {0, [{[], nil, body}]} = elem(functions, main)
    {:eval, body, %{}, [], 0}
  end

  @doc ~S"""
  Runs for at most the given number of steps.

  The count that comes back is what is left of them. It is below zero when the
  last operation cost more than was left.
  """
  @spec run(tuple, Limits.t(), map, state, integer) :: result
  def run({nodes, functions, _main, names}, %Limits{} = limits, context, state, steps)
      when is_integer(steps) and is_map(context) do
    m =
      {nodes, functions, bsl(1, limits.integer_bits), limits.call_depth, limits.value_bytes,
       limits.compare_parts, {names, limits}, context}

    case state do
      {:eval, id, env, k, depth} -> eval(id, env, k, steps, depth, m)
      {:cont, _id, value, env, k, depth} -> cont(value, env, k, steps, depth, m)
      {:effect, id, values, env, k, depth} -> {:effect, id, values, env, k, depth, steps}
    end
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
    function = %Function{index: index, arity: arity, env: :maps.with(kept, env)}
    cont(function, env, k, gas - length(kept), depth, m)
  end

  defp node(_id, env, k, gas, depth, m, {:tuple, []}), do: cont({}, env, k, gas, depth, m)
  defp node(_id, env, k, gas, depth, m, {:list, []}), do: cont([], env, k, gas, depth, m)
  defp node(_id, env, k, gas, depth, m, {:map, []}), do: cont(%{}, env, k, gas, depth, m)

  # A tuple, a list or a map: its parts are worked on from left to right, and it
  # is made when the last one is there.
  defp node(id, env, k, gas, depth, m, {kind, [first | rest]})
       when kind in [:tuple, :list, :cons, :map, :update],
       do: eval(first, env, [{:build, id, rest, []} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:field, map, _key}),
    do: eval(map, env, [{:field, id} | k], gas, depth, m)

  defp node(_id, env, k, gas, depth, m, {:interp, []}), do: cont("", env, k, gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:interp, [first | rest]}),
    do: eval(first, env, [{:interp, id, rest, [], 0} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:command, spec, []}),
    do: command(spec, [], env, k, gas, depth, m, id)

  defp node(id, env, k, gas, depth, m, {:command, _spec, [first | rest]}),
    do: eval(first, env, [{:cargs, id, rest, []} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, _m, {:effect, _spec, []}),
    do: {:effect, id, [], env, k, depth, gas}

  defp node(id, env, k, gas, depth, m, {:effect, _spec, [first | rest]}),
    do: eval(first, env, [{:eargs, id, rest, []} | k], gas, depth, m)

  # @name
  defp node(id, env, k, gas, depth, m, {:context, name}) do
    case context(m) do
      %{^name => value} -> cont(value, env, k, gas, depth, m)
      _missing -> {:error, :internal, [], {id, env, k}, gas}
    end
  end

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
      # Work that was done before it turned out that it cannot be finished.
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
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

  defp cont(value, env, [{:cargs, id, [], values} | k], gas, depth, m) do
    {:command, spec, _args} = node_at(m, id)
    command(spec, :lists.reverse(values, [value]), env, k, gas, depth, m, id)
  end

  defp cont(value, env, [{:cargs, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:cargs, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, env, [{:eargs, id, [], values} | k], gas, depth, _m),
    do: {:effect, id, :lists.reverse(values, [value]), env, k, depth, gas}

  defp cont(value, env, [{:eargs, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:eargs, id, rest, [value | values]} | k], gas, depth, m)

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

    case match(pattern, value, env, gas, m) do
      {:ok, env, gas} -> cont(value, env, k, gas, depth, m)
      {:nomatch, gas} -> {:error, :no_match, [value], {id, env, k}, gas}
      {:error, reason, values, gas} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:case, id} | k], gas, depth, m) do
    {:case, _subject, clauses} = node_at(m, id)

    case select(clauses, value, env, gas, m) do
      {:ok, body, env, gas} -> eval(body, env, k, gas, depth, m)
      {:nomatch, gas} -> {:error, :no_clause, [value], {id, env, k}, gas}
      {:error, reason, values, gas} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:build, id, [], values} | k], gas, depth, m) do
    case build(node_at(m, id), [value | values]) do
      {:ok, result} -> cont(result, env, k, gas, depth, m)
      {:ok, result, cost} -> cont(result, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp cont(value, env, [{:build, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:build, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, env, [{:field, id} | k], gas, depth, m) do
    {:field, _map, key} = node_at(m, id)

    case value do
      %{^key => found} when is_plain_map(value) ->
        cont(found, env, k, gas - Walk.key_cost(key), depth, m)

      _other when is_plain_map(value) ->
        {:error, :no_key, [key, value], {id, env, k}, gas}

      _other ->
        {:error, :no_field, [value, key], {id, env, k}, gas}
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
    case select_clause(function_at(m, index), args, %{}, gas, m) do
      {:ok, body, callee_env, gas} -> enter(body, env, k, gas, depth, m, id, callee_env)
      {:nomatch, gas} -> {:error, :no_function_clause, [], {id, env, k}, gas}
      {:error, reason, values, gas} -> {:error, reason, values, {id, env, k}, gas}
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
    case select_clause(function_at(m, index), args, kept, gas, m) do
      {:ok, body, callee_env, gas} -> enter(body, env, k, gas, depth, m, id, callee_env)
      {:nomatch, gas} -> {:error, :no_function_clause, [], {id, env, k}, gas}
      {:error, reason, values, gas} -> {:error, reason, values, {id, env, k}, gas}
    end
  end

  defp apply_value(%Function{} = function, env, k, gas, _depth, _m, id, args),
    do: {:error, :wrong_arity, [function, length(args)], {id, env, k}, gas}

  defp apply_value(other, env, k, gas, _depth, _m, id, _args),
    do: {:error, :not_a_function, [other], {id, env, k}, gas}

  # A call of a command of the dialect: the code of the host runs, between two
  # steps of the script.
  defp command(spec, args, env, k, gas, depth, m, id) do
    {names, limits} = door(m)

    case Command.call(spec, args, names, limits) do
      {:ok, value, cost} -> cont(value, env, k, gas - cost, depth, m)
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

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

  defp select_clause({_arity, clauses}, args, env, gas, m),
    do: select_clause(clauses, args, env, gas, m)

  defp select_clause([], _args, _env, gas, _m), do: {:nomatch, gas}

  defp select_clause([{patterns, _guard, body} | rest], args, env, gas, m) do
    case match_all(patterns, args, env, gas, m) do
      {:ok, env, gas} -> {:ok, body, env, gas}
      {:nomatch, gas} -> select_clause(rest, args, env, gas - 1, m)
      error -> error
    end
  end

  # ------------------------------------------------------------ patterns
  #
  # A pattern is matched against a value, and binds its variables as it goes.
  # Gives {:ok, variables, steps left}, {:nomatch, steps left}, or an error.
  #
  # A variable, _ and a value that is written out cost nothing beyond the step
  # of the node they belong to. A pattern with parts costs a step for each part
  # that is looked at, and what compares a text or a whole value costs by size.

  defp select([], _value, _env, gas, _m), do: {:nomatch, gas}

  defp select([{pattern, _guard, body} | rest], value, env, gas, m) do
    case match(pattern, value, env, gas, m) do
      {:ok, env, gas} -> {:ok, body, env, gas}
      {:nomatch, gas} -> select(rest, value, env, gas - 1, m)
      error -> error
    end
  end

  defp match({:pvar, slot}, value, env, gas, _m), do: {:ok, :maps.put(slot, value, env), gas}
  defp match(:pany, _value, env, gas, _m), do: {:ok, env, gas}

  defp match({:plit, literal}, value, env, gas, _m) when is_binary(literal) do
    gas = gas - bsr(byte_size(literal), 6)
    if literal === value, do: {:ok, env, gas}, else: {:nomatch, gas}
  end

  defp match({:plit, literal}, value, env, gas, _m) when literal === value, do: {:ok, env, gas}
  defp match({:plit, _literal}, _value, _env, gas, _m), do: {:nomatch, gas}

  defp match({:psym, name}, %Symbol{name: other}, env, gas, _m) when name == other,
    do: {:ok, env, gas}

  defp match({:psym, _name}, _value, _env, gas, _m), do: {:nomatch, gas}

  defp match({:ptuple, size, patterns}, value, env, gas, m)
       when is_tuple(value) and tuple_size(value) == size,
       do: match_elements(patterns, value, 1, env, gas, m)

  defp match({:ptuple, _size, _patterns}, _value, _env, gas, _m), do: {:nomatch, gas}

  defp match({:plist, patterns, tail}, value, env, gas, m),
    do: match_list(patterns, tail, value, env, gas, m)

  defp match({:pmap, pairs}, value, env, gas, m) when is_plain_map(value),
    do: match_pairs(pairs, value, env, gas, m)

  defp match({:pmap, _pairs}, _value, _env, gas, _m), do: {:nomatch, gas}

  # "text" <> rest. The rest is a part of the text that is matched, and is not
  # copied.
  defp match({:pprefix, prefix, rest}, value, env, gas, m) when is_binary(value) do
    size = byte_size(prefix)
    gas = gas - bsr(size, 6)

    if byte_size(value) >= size and binary_part(value, 0, size) == prefix,
      do: match(rest, binary_part(value, size, byte_size(value) - size), env, gas, m),
      else: {:nomatch, gas}
  end

  defp match({:pprefix, _prefix, _rest}, _value, _env, gas, _m), do: {:nomatch, gas}

  # ^name, and a name that stands in the pattern for the second time: the value
  # must be the one the variable has. 1 and 1.0 are not the same here, as in
  # Elixir.
  defp match({kind, slot}, value, env, gas, m) when kind in [:ppin, :psame] do
    case env do
      %{^slot => bound} ->
        case Walk.equal(bound, value, compare_parts(m), :strict) do
          {true, left} -> {:ok, env, gas - (compare_parts(m) - left)}
          {false, left} -> {:nomatch, gas - (compare_parts(m) - left)}
          :over -> {:error, :comparison_too_large, [compare_parts(m)], gas - compare_parts(m)}
        end

      _unbound ->
        {:error, :internal, [], gas}
    end
  end

  # pattern = pattern. Each = costs a step, since any number of them can stand
  # in a row.
  defp match({:pboth, one, other}, value, env, gas, m) do
    case match(one, value, env, gas - 1, m) do
      {:ok, env, gas} -> match(other, value, env, gas, m)
      stop -> stop
    end
  end

  # The parameters of a function against its arguments.
  defp match_all([], [], env, gas, _m), do: {:ok, env, gas}

  defp match_all([pattern | patterns], [value | values], env, gas, m) do
    case match(pattern, value, env, gas, m) do
      {:ok, env, gas} -> match_all(patterns, values, env, gas, m)
      stop -> stop
    end
  end

  defp match_elements([], _tuple, _index, env, gas, _m), do: {:ok, env, gas}

  defp match_elements([pattern | patterns], tuple, index, env, gas, m) do
    case match(pattern, :erlang.element(index, tuple), env, gas - 1, m) do
      {:ok, env, gas} -> match_elements(patterns, tuple, index + 1, env, gas, m)
      stop -> stop
    end
  end

  defp match_list([], nil, [], env, gas, _m), do: {:ok, env, gas}
  defp match_list([], nil, _value, _env, gas, _m), do: {:nomatch, gas}
  defp match_list([], tail, value, env, gas, m), do: match(tail, value, env, gas, m)

  defp match_list([pattern | patterns], tail, [head | rest], env, gas, m) do
    case match(pattern, head, env, gas - 1, m) do
      {:ok, env, gas} -> match_list(patterns, tail, rest, env, gas, m)
      stop -> stop
    end
  end

  defp match_list(_patterns, _tail, _value, _env, gas, _m), do: {:nomatch, gas}

  defp match_pairs([], _map, env, gas, _m), do: {:ok, env, gas}

  defp match_pairs([{key, pattern} | pairs], map, env, gas, m) do
    case pattern_key(key, env) do
      {:ok, key} -> match_pair(key, pattern, pairs, map, env, gas - 1 - Walk.key_cost(key), m)
      :nomatch -> {:nomatch, gas - 1}
    end
  end

  defp match_pair(key, pattern, pairs, map, env, gas, m) do
    case map do
      %{^key => value} ->
        case match(pattern, value, env, gas, m) do
          {:ok, env, gas} -> match_pairs(pairs, map, env, gas, m)
          stop -> stop
        end

      _missing ->
        {:nomatch, gas}
    end
  end

  # A key that is pinned can hold any value. One that cannot be a key is in no
  # map, and is not looked up: the map would walk through all of it.
  defp pattern_key({:pin, slot}, env) do
    case env do
      %{^slot => key} when is_key(key) -> {:ok, key}
      _other -> :nomatch
    end
  end

  defp pattern_key(key, _env), do: {:ok, key}

  # ------------------------------------------------------------ values with parts
  #
  # The values of the parts come in the order they were worked on, last first.

  defp build({:tuple, _nodes}, values), do: {:ok, :erlang.list_to_tuple(:lists.reverse(values))}
  defp build({:list, _nodes}, values), do: {:ok, :lists.reverse(values)}

  # [a, b | tail]. A script has no lists that end in something else than a list.
  defp build({:cons, _nodes}, [tail | values]) when is_list(tail),
    do: {:ok, :lists.reverse(values, tail)}

  defp build({:cons, _nodes}, [tail | _values]), do: {:error, :improper_list, [tail]}

  # Of two entries with the same key, the one that is written later counts. The
  # pairs come last first, so a key that is there already is left alone.
  defp build({:map, _nodes}, values), do: entries(values, %{}, 0)

  defp build({:update, _nodes}, values) do
    case :lists.reverse(values) do
      [map | pairs] when is_plain_map(map) -> update(pairs, map, 0)
      [other | _pairs] -> {:error, :not_a_map, [other]}
    end
  end

  defp entries([], map, cost), do: {:ok, map, cost}

  defp entries([value, key | rest], map, cost) when is_key(key) do
    cost = cost + Walk.key_cost(key)

    if is_map_key(map, key),
      do: entries(rest, map, cost),
      else: entries(rest, :maps.put(key, value, map), cost)
  end

  defp entries([_value, key | _rest], _map, _cost), do: {:error, :not_a_key, [key]}

  # %{map | key => value} changes keys that the map has.
  defp update([], map, cost), do: {:ok, map, cost}

  defp update([key, value | rest], map, cost) when is_key(key) do
    if is_map_key(map, key),
      do: update(rest, :maps.put(key, value, map), cost + Walk.key_cost(key)),
      else: {:error, :no_key, [key, map]}
  end

  defp update([key, _value | _rest], _map, _cost), do: {:error, :not_a_key, [key]}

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

  defp op2(:==, a, b, _m) when is_number(a) and is_number(b), do: {:ok, a == b, 1}
  defp op2(:!=, a, b, _m) when is_number(a) and is_number(b), do: {:ok, a != b, 1}

  defp op2(operator, a, b, m) when operator in [:==, :!=] do
    case Walk.equal(a, b, compare_parts(m), :loose) do
      {same?, left} -> {:ok, same? == (operator == :==), compare_parts(m) - left}
      :over -> {:error, :comparison_too_large, [compare_parts(m)], compare_parts(m)}
    end
  end

  # The list on the left is copied in front of the one on the right, so it is
  # counted first, and no further than the size that one value can have.
  defp op2(:++, a, b, m) when is_list(a) and is_list(b) do
    most = bsr(value_bytes(m), 4)

    case Walk.count(a, most) do
      {:ok, count} -> {:ok, a ++ b, bsr(count, 2)}
      :over -> {:error, :list_too_large, [most], bsr(most, 2)}
    end
  end

  defp op2(:++, a, b, _m), do: {:error, :not_lists, [a, b]}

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
  defp as_text(nil), do: {:ok, ""}
  defp as_text(value) when is_atom(value), do: {:ok, Atom.to_string(value)}
  defp as_text(%Symbol{name: name}) when is_binary(name), do: {:ok, name}
  defp as_text(_value), do: :error
end
