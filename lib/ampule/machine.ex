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
  # text that is joined or compared, a clause that is tried, arithmetic on a
  # whole number of more than 1,024 bits. Such an operation can take the count
  # below zero. The run then stops before the next node, and what it owes is
  # paid by the next call.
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
  #     {:largs, node, rest, values}      the arguments of a call into the library
  #     {:applyf, node}                   the function of f.(x) is being worked on
  #     {:applya, node, function, rest, values}
  #     {:with, node, step}               the value of a step of with is being worked on
  #     {:ret, variables, call}           a call returns to its caller
  #     {:block, function}                the run started at a block, which is
  #                                       this function. It is the last frame, and
  #                                       does nothing: it says where the run ends.
  #     {:took, function, wait, calls, more}
  #                                       a handler for an event is what the run
  #                                       does, and it is this function. The rest
  #                                       says where the run waited when the event
  #                                       came: the node of the wait and of the
  #                                       nearest calls that led there, and how
  #                                       many calls more. It is the last frame,
  #                                       and does nothing.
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
  # ## Guards
  #
  # The guard of a clause is not made of nodes. It is a tree inside the clause,
  # and it is worked out in one go while the clause is looked for: it has no
  # calls and nothing that repeats, so it ends by itself, and its work is
  # charged like the same work anywhere else.
  #
  # ## Errors
  #
  # Every operation checks what it is given and returns an error value. Nothing
  # in here raises on purpose, and a rescue around the whole turns anything that
  # raises all the same into an error of fixed size, because an exception that
  # leaves this module would carry values of the script with it.

  import Bitwise, only: [bsl: 2, bsr: 2]

  import Ampule.Walk,
    only: [is_entry_key: 1, is_exposed: 1, is_key: 1, is_plain_map: 1, is_small: 1]

  alias Ampule.Command
  alias Ampule.Exposed
  alias Ampule.Function
  alias Ampule.Library.Integer, as: Digits
  alias Ampule.Library.Kernel, as: Shown
  alias Ampule.Library.Regex, as: Patterns
  alias Ampule.Limits
  alias Ampule.Symbol
  alias Ampule.Walk

  # What stays the same for the whole of a call is in one tuple, "m": the nodes,
  # the functions, the first whole number that is too large, the limits on the
  # depth of calls, the size of a value and the parts of a comparison, what a
  # call of a command needs (what the dialect shares, which is its vocabulary by
  # name and its structs by module, and all the limits), the values of the
  # context, and two tables of the program: its patterns as the matcher walks
  # them, and what each of its commands is called by. The last part says
  # whether a whole number can have more than 1,024 bits: only then does work
  # on a number cost by its size.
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
  defmacrop choice(m), do: quote(do: :erlang.element(9, unquote(m)))
  defmacrop library_from(m), do: quote(do: :erlang.element(10, unquote(m)))
  defmacrop patterns(m), do: quote(do: :erlang.element(11, unquote(m)))

  defmacrop command_at(m, number) do
    quote do: :erlang.element(unquote(number) + 1, :erlang.element(12, unquote(m)))
  end

  defmacrop wide(m), do: quote(do: :erlang.element(13, unquote(m)))

  @typedoc ~S"""
  Where a run stands between two steps.

  - `:eval`: this node is worked on next.
  - `:effect`: the arguments of the call of an effect at this node are there, and the
    request has not been made.
  - `:wait`: the request has been made, and the answer of the host is awaited.
  - `:cont`: the answer is there, as the value of the call at this node.
  - `:back`: a value of the script is there for this node, which has work to do with
    it, and the run had used more than its steps before that work began.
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
          | {:back, node :: non_neg_integer, value :: term, env :: map, continuation :: list,
             depth :: non_neg_integer}

  @typedoc "Where an error happened: the node, the variables and the continuation."
  @type place :: {non_neg_integer, map, list} | nil

  @type result ::
          {:done, value :: term, steps_left :: integer}
          | {:paused, state, steps_left :: integer}
          | {:effect, node :: non_neg_integer, values :: [term], env :: map, continuation :: list,
             depth :: non_neg_integer, steps_left :: integer}
          | {:error, reason :: atom, values :: [term], place, steps_left :: integer}

  @doc ~S"""
  The state of a run that has not done anything yet. It starts at a function
  that takes nothing: the main flow, which is the first function, or a block.
  """
  @spec start(tuple, non_neg_integer) ::
          {:eval, node :: non_neg_integer, env :: map, continuation :: list,
           depth :: non_neg_integer}
  def start({_nodes, functions, _library, _names, _tables}, index \\ 0) do
    {0, [{[], nil, body}]} = elem(functions, index)
    {:eval, body, %{}, if(index == 0, do: [], else: [{:block, index}]), 0}
  end

  @doc ~S"""
  The state of a run that an event has reached. The handler is all that the run
  does from here on: a function of one clause that takes the value of the
  event in a variable, or nothing. `took` is the frame that says where the run
  waited.
  """
  @spec handle(tuple, term, tuple) ::
          {:eval, node :: non_neg_integer, env :: map, continuation :: list,
           depth :: non_neg_integer}
  def handle(
        {_nodes, functions, _library, _names, _tables},
        value,
        {:took, index, _, _, _} = took
      ) do
    case elem(functions, index) do
      {0, [{[], nil, body}]} -> {:eval, body, %{}, [took], 0}
      {1, [{[:pany], nil, body}]} -> {:eval, body, %{}, [took], 0}
      {1, [{[{:pvar, slot}], nil, body}]} -> {:eval, body, %{slot => value}, [took], 0}
    end
  end

  @doc ~S"""
  Runs for at most the given number of steps.

  The count that comes back is what is left of them. It is below zero when the
  last operation cost more than was left.

  The limits that the program was compiled with are given when the run has
  limits of its own. A whole number that is written in the script is within
  those, and can be larger than the run makes one.
  """
  @spec run(tuple, Limits.t(), map, state, integer, Limits.t() | nil) :: result
  def run(code, limits, context, state, steps, written \\ nil)

  def run(
        {nodes, functions, library, names, {patterns, commands, _effects}},
        %Limits{} = limits,
        context,
        state,
        steps,
        written
      )
      when is_integer(steps) and is_map(context) do
    # The bits of the largest whole number that this run can hold.
    bits = max(limits.integer_bits, if(written, do: written.integer_bits, else: 0))

    m =
      {nodes, functions, bsl(1, limits.integer_bits), limits.call_depth, limits.value_bytes,
       limits.compare_parts, {names, limits}, context, limits.compare_parts + limits.source_bytes,
       elem(library, 0), patterns, commands, bits > 1_024}

    case state do
      {:eval, id, env, k, depth} -> eval(id, env, k, steps, depth, m)
      {:cont, _id, value, env, k, depth} -> cont(value, env, k, steps, depth, m)
      {:back, _id, value, env, k, depth} -> cont(value, env, k, steps, depth, m)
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
       when kind in [:tuple, :list, :cons, :map, :update, :range],
       do: eval(first, env, [{:build, id, rest, []} | k], gas, depth, m)

  # <<...>> and a struct: the parts are worked on like those above.
  defp node(id, env, k, gas, depth, m, {kind, [first | rest], _how})
       when kind in [:bits, :struct, :restruct],
       do: eval(first, env, [{:build, id, rest, []} | k], gas, depth, m)

  # %Name{}: a struct with its defaults and nothing else.
  defp node(id, env, k, gas, depth, m, {:struct, [], _how} = node),
    do: built(build(node, [], m), id, env, k, gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:with, steps, _body, _clauses}) do
    {_pattern, _guard, value} = :erlang.element(1, steps)
    eval(value, env, [{:with, id, 1} | k], gas, depth, m)
  end

  # Where a cond ends up when none of its conditions holds.
  defp node(id, env, k, gas, _depth, _m, {:fail, reason}),
    do: {:error, reason, [], {id, env, k}, gas}

  defp node(id, env, k, gas, depth, m, {:field, map, _key}),
    do: eval(map, env, [{:field, id} | k], gas, depth, m)

  defp node(_id, env, k, gas, depth, m, {:interp, []}), do: cont("", env, k, gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:interp, [first | rest]}),
    do: eval(first, env, [{:interp, id, rest, [], 0} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:command, number, []}),
    do: command(number, [], env, k, gas, depth, m, id)

  defp node(id, env, k, gas, depth, m, {:command, _number, [first | rest]}),
    do: eval(first, env, [{:cargs, id, rest, []} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, m, {:lib, called, []}),
    do: library(called, [], env, k, gas, depth, m, id)

  defp node(id, env, k, gas, depth, m, {:lib, _called, [first | rest]}),
    do: eval(first, env, [{:largs, id, rest, []} | k], gas, depth, m)

  defp node(id, env, k, gas, depth, _m, {:effect, _number, []}),
    do: {:effect, id, [], env, k, depth, gas}

  defp node(id, env, k, gas, depth, m, {:effect, _number, [first | rest]}),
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
  #
  # Some frames do no work with the value: the run is over, a call returns, or
  # the next part of a node is started on, and that is where the steps are
  # looked at. The others work with the value, and what they do is charged.
  # Those have "when gas >= 0": no such work is started by a run that has used
  # more than its steps. It pauses with the value in its hand, {:back, ...},
  # which is the last clause. A run that has used exactly its steps goes on,
  # since handing a value on costs nothing: the work is either free, as 1 + 2
  # is, or it is the one operation that takes the run past its steps, as any
  # operation can.
  #
  # Once, only a node looked at the steps. Frames that work with a value and
  # follow each other have no node between them, and took a run as far past its
  # steps as they went. In
  #
  #     def f(n, a), do: (if n == 0, do: a, else: echo(f(n - 1, a)))
  #
  # the calls of the command come back one after the other. With a list of
  # 49,000 elements, 5,000 calls deep, a script of 95 bytes came back from
  # Ampule.run/2 after 24 seconds and 980,077,265 steps, with 1,000,000 as its
  # limit. With ++ in the place of the command, the list that it made was as
  # long as the steps that nobody counted.

  defp cont(value, _env, [], gas, _depth, _m), do: {:done, value, gas}

  defp cont(value, _env, [{:block, _function}], gas, _depth, _m), do: {:done, value, gas}

  defp cont(value, _env, [{:took, _function, _wait, _calls, _more}], gas, _depth, _m),
    do: {:done, value, gas}

  defp cont(value, env, [{:op2l, id} | k], gas, depth, m) do
    {:op2, _operator, _left, right} = node_at(m, id)
    eval(right, env, [{:op2r, id, value} | k], gas, depth, m)
  end

  defp cont(value, env, [{:op2r, id, left} | k], gas, depth, m) when gas >= 0 do
    {:op2, operator, _left, _right} = node_at(m, id)

    case op2(operator, left, value, m) do
      {:ok, result} -> cont(result, env, k, gas, depth, m)
      {:ok, result, cost} -> cont(result, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
      # Work that was done before it turned out that it cannot be finished.
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  defp cont(value, env, [{:args, id, [], values} | k], gas, depth, m) when gas >= 0 do
    {:call, function, _args, _tail?} = node_at(m, id)
    call(function, env, k, gas, depth, m, id, :lists.reverse(values, [value]))
  end

  defp cont(value, env, [{:args, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:args, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, _env, [{:ret, caller_env, _call} | k], gas, depth, m),
    do: cont(value, caller_env, k, gas, depth - 1, m)

  defp cont(value, env, [{:cargs, id, [], values} | k], gas, depth, m) when gas >= 0 do
    {:command, number, _args} = node_at(m, id)
    command(number, :lists.reverse(values, [value]), env, k, gas, depth, m, id)
  end

  defp cont(value, env, [{:cargs, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:cargs, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, env, [{:largs, id, [], values} | k], gas, depth, m) when gas >= 0 do
    {:lib, called, _args} = node_at(m, id)
    library(called, :lists.reverse(values, [value]), env, k, gas, depth, m, id)
  end

  defp cont(value, env, [{:largs, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:largs, id, rest, [value | values]} | k], gas, depth, m)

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

  defp cont(value, env, [{:match, id} | k], gas, depth, m) when gas >= 0 do
    {:match, pattern, _value} = node_at(m, id)

    most = choice(m)

    case match(pattern, value, env, most, m) do
      {:ok, env, left} ->
        cont(value, env, k, gas - most + left, depth, m)

      {:nomatch, left} ->
        {:error, :no_match, [value], {id, env, k}, gas - most + left}

      {:error, reason, values, left} ->
        {:error, reason, values, {id, env, k}, gas - most + left}
    end
  end

  defp cont(value, env, [{:case, id} | k], gas, depth, m) when gas >= 0 do
    {:case, _subject, clauses} = node_at(m, id)

    most = choice(m)

    case select(clauses, value, env, most, m) do
      {:ok, body, env, left} ->
        eval(body, env, k, gas - most + left, depth, m)

      {:nomatch, left} ->
        {:error, :no_clause, [value], {id, env, k}, gas - most + left}

      {:error, reason, values, left} ->
        {:error, reason, values, {id, env, k}, gas - most + left}
    end
  end

  defp cont(value, env, [{:build, id, [], values} | k], gas, depth, m) when gas >= 0,
    do: built(build(node_at(m, id), [value | values], m), id, env, k, gas, depth, m)

  defp cont(value, env, [{:build, id, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:build, id, rest, [value | values]} | k], gas, depth, m)

  defp cont(value, env, [{:field, id} | k], gas, depth, m) when gas >= 0 do
    {:field, _map, key} = node_at(m, id)

    case field(value, key, m) do
      {:ok, found, cost} -> cont(found, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  defp cont(value, env, [{:op1, id} | k], gas, depth, m) when gas >= 0 do
    {:op1, operator, _operand} = node_at(m, id)

    case unary(operator, value, m) do
      {:ok, result} -> cont(result, env, k, gas, depth, m)
      {:ok, result, cost} -> cont(result, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  # The value of a step of with is there. One that matches goes on to the next
  # step, and after the last one to the body. One that does not match goes to
  # the clauses of else, or is the value of the whole with.
  defp cont(value, env, [{:with, id, index} | k], gas, depth, m) when gas >= 0 do
    {:with, steps, body, clauses} = node_at(m, id)
    {pattern, guard, _value} = :erlang.element(index, steps)

    most = choice(m)

    case match_guarded(pattern, guard, value, env, most, m) do
      {:ok, env, left} when index == tuple_size(steps) ->
        eval(body, env, k, gas - most + left, depth, m)

      {:ok, env, left} ->
        {_pattern, _guard, next} = :erlang.element(index + 1, steps)
        eval(next, env, [{:with, id, index + 1} | k], gas - most + left, depth, m)

      {:nomatch, left} when clauses == nil ->
        cont(value, env, k, gas - most + left, depth, m)

      # The clauses of else are chosen with what the step has left.
      {:nomatch, left} ->
        case select(clauses, value, env, left, m) do
          {:ok, body, env, left} ->
            eval(body, env, k, gas - most + left, depth, m)

          {:nomatch, left} ->
            {:error, :no_with_clause, [value], {id, env, k}, gas - most + left}

          {:error, reason, values, left} ->
            {:error, reason, values, {id, env, k}, gas - most + left}
        end

      {:error, reason, values, left} ->
        {:error, reason, values, {id, env, k}, gas - most + left}
    end
  end

  defp cont(value, env, [{:logic, id} | k], gas, depth, m),
    do: logic(value, env, k, gas, depth, m, id, node_at(m, id))

  defp cont(value, env, [{:applyf, id} | k], gas, depth, m) when gas >= 0 do
    case node_at(m, id) do
      {:apply, _function, [], _tail?} ->
        apply_value(value, env, k, gas, depth, m, id, [])

      {:apply, _function, [first | rest], _tail?} ->
        eval(first, env, [{:applya, id, value, rest, []} | k], gas, depth, m)
    end
  end

  defp cont(value, env, [{:applya, id, function, [], values} | k], gas, depth, m) when gas >= 0,
    do: apply_value(function, env, k, gas, depth, m, id, :lists.reverse(values, [value]))

  defp cont(value, env, [{:applya, id, function, [next | rest], values} | k], gas, depth, m),
    do: eval(next, env, [{:applya, id, function, rest, [value | values]} | k], gas, depth, m)

  # The pieces of a text with values in it are joined when the last one is
  # there. Their size is checked before that, piece by piece.
  defp cont(value, env, [{:interp, id, rest, parts, size} | k], gas, depth, m) when gas >= 0 do
    case as_text(value, m) do
      {:ok, text, cost} when size + byte_size(text) > value_bytes(m) ->
        {:error, :value_too_large, [size + byte_size(text), value_bytes(m)], {id, env, k},
         gas - cost}

      {:ok, text, cost} when rest == [] ->
        size = size + byte_size(text)
        joined = :erlang.iolist_to_binary(:lists.reverse(parts, [text]))
        cont(joined, env, k, gas - cost - bsr(size, 4), depth, m)

      {:ok, text, cost} ->
        frame = {:interp, id, tl(rest), [text | parts], size + byte_size(text)}
        eval(hd(rest), env, [frame | k], gas - cost, depth, m)

      :none ->
        {:error, :not_for_text, [value], {id, env, k}, gas}

      {:error, reason, values, cost} ->
        {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  # A frame that works with the value, in a run that has used more than its
  # steps. The frame has its node as its second part.
  defp cont(value, env, [frame | _rest] = k, gas, depth, _m) when gas < 0,
    do: {:paused, {:back, :erlang.element(2, frame), value, env, k, depth}, gas}

  # What making a value of parts gave.
  defp built(result, id, env, k, gas, depth, m) do
    case result do
      {:ok, value} -> cont(value, env, k, gas, depth, m)
      {:ok, value, cost} -> cont(value, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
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
    most = choice(m)

    case select_clause(function_at(m, index), args, %{}, most, m) do
      {:ok, body, callee_env, left} ->
        enter(body, env, k, gas - most + left, depth, m, id, callee_env)

      {:nomatch, left} ->
        {:error, :no_function_clause, args, {id, env, k}, gas - most + left}

      {:error, reason, values, left} ->
        {:error, reason, values, {id, env, k}, gas - most + left}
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
    most = choice(m)

    case select_clause(function_at(m, index), args, kept, most, m) do
      {:ok, body, callee_env, left} ->
        enter(body, env, k, gas - most + left, depth, m, id, callee_env)

      {:nomatch, left} ->
        {:error, :no_function_clause, args, {id, env, k}, gas - most + left}

      {:error, reason, values, left} ->
        {:error, reason, values, {id, env, k}, gas - most + left}
    end
  end

  defp apply_value(%Function{} = function, env, k, gas, _depth, _m, id, args),
    do: {:error, :wrong_arity, [function, length(args)], {id, env, k}, gas}

  defp apply_value(other, env, k, gas, _depth, _m, id, _args),
    do: {:error, :not_a_function, [other], {id, env, k}, gas}

  # A call of a command of the dialect: the code of the host runs, between two
  # steps of the script. The node has the number of the command in the commands
  # of the program.
  defp command(number, args, env, k, gas, depth, m, id) do
    {names, limits} = door(m)

    case Command.call(command_at(m, number), args, names, limits) do
      {:ok, value, cost} -> cont(value, env, k, gas - cost, depth, m)
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  # A call of a function of the library that is written in Elixir. It is one
  # step of the run: it says what it cost, and it refuses work that is more
  # than one step may be before it starts on it.
  #
  # The whole numbers of more than 1,024 bits that it is given, by themselves
  # or in a range, are paid for here: a function adds to such a number or
  # divides by it, and none of them counts that.
  defp library({module, function}, args, env, k, gas, depth, m, id) do
    gas = if wide(m), do: gas - given(args, 0), else: gas

    case native(module, function, args, m) do
      {:ok, value} -> cont(value, env, k, gas, depth, m)
      {:ok, value, cost} -> cont(value, env, k, gas - cost, depth, m)
      {:error, reason, values} -> {:error, reason, values, {id, env, k}, gas}
      {:error, reason, values, cost} -> {:error, reason, values, {id, env, k}, gas - cost}
    end
  end

  # Calls the function. The two functions that show a value show a struct of
  # the host as its dialect says, so they are given what the dialect shares.
  # And a function that works with a regular expression is given the patterns
  # of the program: a run holds how a pattern is written, and the program has
  # what the matcher walks.
  defp native(module, function, args, m) do
    {shared, limits} = door(m)

    cond do
      module == Patterns ->
        Patterns.call(function, args, limits, patterns(m))

      module == Shown and function in [:to_string, :inspect] ->
        Shown.show(function, args, shared, limits)

      true ->
        module.call(function, args, limits)
    end
  end

  # What the whole numbers among the arguments of a call cost by their sizes.
  # A number costs by its length, and a range what counting it costs, twice:
  # a function counts its numbers and finds one of them by its place.
  defp given([], cost), do: cost

  defp given([number | rest], cost) when is_integer(number) and not is_small(number),
    do: given(rest, cost + Walk.length_cost(number))

  defp given([%Range{first: first, last: last, step: step} | rest], cost)
       when is_integer(first) and is_integer(last) and is_integer(step),
       do: given(rest, cost + 2 * Walk.range_cost(first, last, step))

  defp given([_other | rest], cost), do: given(rest, cost)

  # Goes into the body of a function, with the variables that its parameters
  # bound.
  #
  # A call in tail position takes the place of its caller: no frame, and no
  # deeper. Any other call leaves a frame that brings the variables of the
  # caller back, and counts towards the depth.
  #
  # A call in tail position that goes from the script into the library leaves a
  # frame all the same, since a report about what happens inside the library
  # shows the place where the script went into it. It takes the place of a frame
  # of its own kind when that is the one on top, so a loop that goes through the
  # library does not get deeper either. A frame that names a call in tail
  # position is such a frame: no other call in tail position leaves one.
  defp enter(body, env, k, gas, depth, m, id, callee_env) do
    cond do
      not tail?(node_at(m, id)) -> deeper(body, env, k, gas, depth, m, id, callee_env)
      id >= library_from(m) or body < library_from(m) -> eval(body, callee_env, k, gas, depth, m)
      true -> into_library(body, env, k, gas, depth, m, id, callee_env)
    end
  end

  defp deeper(_body, env, k, gas, depth, m, id, _callee_env) when depth >= call_depth(m),
    do: {:error, :call_depth, [call_depth(m)], {id, env, k}, gas}

  defp deeper(body, env, k, gas, depth, m, id, callee_env),
    do: eval(body, callee_env, [{:ret, env, id} | k], gas, depth + 1, m)

  defp into_library(body, env, [{:ret, _env, call} | rest] = k, gas, depth, m, id, callee_env) do
    if tail?(node_at(m, call)),
      do: eval(body, callee_env, [{:ret, env, id} | rest], gas, depth, m),
      else: deeper(body, env, k, gas, depth, m, id, callee_env)
  end

  defp into_library(body, env, k, gas, depth, m, id, callee_env),
    do: deeper(body, env, k, gas, depth, m, id, callee_env)

  defp tail?({:call, _function, _args, tail?}), do: tail?
  defp tail?({:apply, _function, _args, tail?}), do: tail?

  # A clause that is not the one costs a step, and one more for every four
  # parameters: it may have bound all of them before it failed, and a function
  # can have 255 parameters and thousands of clauses. With one step for a
  # clause of 256 variables, a call of a function of 250 such clauses took
  # 6,300 ns for each of its steps. Binding one of 256 variables takes 70 ns.
  defp select_clause({arity, clauses}, args, env, gas, m),
    do: select_clause(clauses, args, env, gas, m, 1 + bsr(arity, 2))

  defp select_clause([], _args, _env, gas, _m, _failed), do: {:nomatch, gas}

  defp select_clause([{patterns, nil, body} | rest], args, env, gas, m, failed) do
    case match_all(patterns, args, env, gas, m) do
      {:ok, env, gas} -> {:ok, body, env, gas}
      {:nomatch, gas} -> select_clause(rest, args, env, gas - failed, m, failed)
      error -> error
    end
  end

  defp select_clause([{patterns, guard, body} | rest], args, env, gas, m, failed) do
    with {:ok, bound, gas} <- match_all(patterns, args, env, gas, m),
         {:ok, bound, gas} <- guarded(guard, bound, gas, m) do
      {:ok, body, bound, gas}
    else
      {:nomatch, gas} -> select_clause(rest, args, env, gas - failed, m, failed)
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
  #
  # Choosing a clause is one piece of work: all the patterns and guards that are
  # tried, between two steps at which a run can pause. A script decides how many
  # they are and how large the values are that each of them walks, so what they
  # cost together has a limit. The count of steps that is handed through them
  # is what is left of that limit, choice(m), and whoever starts the work takes
  # what was used from the steps of the run. Where the cost grows with a value,
  # the work stops when nothing is left: over().
  #
  # The limit is the parts of one comparison and the bytes of a script. What
  # does not grow with a value costs at most a step for every two bytes of the
  # script, so it never reaches the limit by itself.

  defp over(left, m), do: {:error, :comparison_too_large, [compare_parts(m), :choice], left}

  defp select([], _value, _env, gas, _m), do: {:nomatch, gas}

  defp select([{pattern, nil, body} | rest], value, env, gas, m) do
    case match(pattern, value, env, gas, m) do
      {:ok, env, gas} -> {:ok, body, env, gas}
      {:nomatch, gas} -> select(rest, value, env, gas - 1, m)
      error -> error
    end
  end

  defp select([{pattern, guard, body} | rest], value, env, gas, m) do
    case match_guarded(pattern, guard, value, env, gas, m) do
      {:ok, env, gas} -> {:ok, body, env, gas}
      {:nomatch, gas} -> select(rest, value, env, gas - 1, m)
      error -> error
    end
  end

  # A pattern with the guard that stands after it.
  defp match_guarded(pattern, nil, value, env, gas, m), do: match(pattern, value, env, gas, m)

  defp match_guarded(pattern, guard, value, env, gas, m) do
    case match(pattern, value, env, gas, m) do
      {:ok, bound, gas} -> guarded(guard, bound, gas, m)
      stop -> stop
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

  # %Name{field: pattern}. The fields are those that the dialect lets a script
  # read, as the compiler has seen to.
  defp match({:pstruct, module, pairs}, value, env, gas, m)
       when is_exposed(value) and :erlang.map_get(:__struct__, value) == module,
       do: match_pairs(pairs, value, env, gas, m)

  defp match({:pstruct, _module, _pairs}, _value, _env, gas, _m), do: {:nomatch, gas}

  # "text" <> rest. The rest is a part of the text that is matched, and is not
  # copied.
  #
  # The compiler makes one text of texts that follow each other, so a pattern
  # has one of these in a row. Code that somebody else wrote can have many, and
  # each one after the first costs a step.
  defp match({:pprefix, prefix, rest}, value, env, gas, m) when is_binary(value) do
    size = byte_size(prefix)
    gas = gas - bsr(size, 6) - if(match?({:pprefix, _text, _rest}, rest), do: 1, else: 0)

    if byte_size(value) >= size and binary_part(value, 0, size) == prefix,
      do: match(rest, binary_part(value, size, byte_size(value) - size), env, gas, m),
      else: {:nomatch, gas}
  end

  defp match({:pprefix, _prefix, _rest}, _value, _env, gas, _m), do: {:nomatch, gas}

  # <<...>>. What a segment takes out of the text is a part of it, and is not
  # copied.
  defp match({:pbits, segments}, value, env, gas, m) when is_binary(value),
    do: match_bits(segments, value, env, gas, m)

  defp match({:pbits, _segments}, _value, _env, gas, _m), do: {:nomatch, gas}

  # ^name, and a name that stands in the pattern for the second time: the value
  # must be the one the variable has. 1 and 1.0 are not the same here, as in
  # Elixir.
  defp match({kind, _slot}, _value, _env, gas, m) when kind in [:ppin, :psame] and gas <= 0,
    do: over(gas, m)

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

  defp match_bits([], <<>>, env, gas, _m), do: {:ok, env, gas}
  defp match_bits([], _rest, _env, gas, _m), do: {:nomatch, gas}

  defp match_bits(_segments, _bits, _env, gas, m) when gas <= 0, do: over(gas, m)

  defp match_bits([{pattern, type, size, endian, signed?} | segments], bits, env, gas, m) do
    with {:ok, size} <- size_of(size, env),
         {:ok, value, rest} <- take(type, size, endian, signed?, bits, m),
         {:ok, env, gas} <- match(pattern, value, env, gas - 1 - taken(type, size), m) do
      match_bits(segments, rest, env, gas, m)
    else
      :nomatch -> {:nomatch, gas - 1}
      {:error, reason, values} -> {:error, reason, values, gas - 1}
      stop -> stop
    end
  end

  # A whole number is made from the bits it is read from, which costs a step
  # for every 64 bytes of them. A text that is taken out is a part of the text
  # that is matched, whatever its size.
  defp taken(:integer, size) when is_integer(size), do: bsr(size, 9)
  defp taken(_type, _size), do: 0

  # The size of a segment, which can be the value of a variable.
  defp size_of({:slot, slot}, env) do
    case env do
      %{^slot => size} when is_integer(size) and size >= 0 -> {:ok, size}
      _other -> :nomatch
    end
  end

  defp size_of(size, _env), do: {:ok, size}

  # Takes one segment from the front of the bits. A whole number that is taken
  # out is held to the limit for whole numbers like any other.
  defp take(:integer, nil, endian, signed?, bits, m),
    do: take(:integer, 8, endian, signed?, bits, m)

  # A segment of 4,194,304 bits or more is refused without being read. A number
  # that fills it is over every limit that a host can set.
  defp take(:integer, size, _endian, _signed?, bits, _m)
       when size >= 4_194_304 and size <= bit_size(bits),
       do: {:error, :number_too_large, []}

  # A number that the VM does not read is over the limit as well.
  defp take(:integer, size, endian, signed?, bits, m) when size <= bit_size(bits) do
    limit = integer_limit(m)

    case whole_number(size, endian, signed?, bits) do
      {value, rest} when value < limit and value > -limit -> {:ok, value, rest}
      _over -> {:error, :number_too_large, []}
    end
  end

  defp take(:binary, nil, _endian, _signed?, bits, _m) when is_binary(bits), do: {:ok, bits, <<>>}

  defp take(:binary, size, _endian, _signed?, bits, _m)
       when is_integer(size) and 8 * size <= bit_size(bits) do
    <<part::binary-size(^size), rest::bitstring>> = bits
    {:ok, part, rest}
  end

  defp take(:utf8, nil, _endian, _signed?, <<point::utf8, rest::bitstring>>, _m),
    do: {:ok, point, rest}

  defp take(_type, _size, _endian, _signed?, _bits, _m), do: :nomatch

  # The whole number at the front of the bits, and what comes after it. The VM
  # has no whole number of more than 65,535 words of 64 bits, which is
  # 4,194,240 bits. It reads every segment up to that size. Of a larger one it
  # reads a number that fits, and for any other its match fails: that is :over.
  defp whole_number(size, :big, false, bits) do
    case bits do
      <<value::integer-size(^size)-big-unsigned, rest::bitstring>> -> {value, rest}
      _unread -> :over
    end
  end

  defp whole_number(size, :big, true, bits) do
    case bits do
      <<value::integer-size(^size)-big-signed, rest::bitstring>> -> {value, rest}
      _unread -> :over
    end
  end

  defp whole_number(size, :little, false, bits) do
    case bits do
      <<value::integer-size(^size)-little-unsigned, rest::bitstring>> -> {value, rest}
      _unread -> :over
    end
  end

  defp whole_number(size, :little, true, bits) do
    case bits do
      <<value::integer-size(^size)-little-signed, rest::bitstring>> -> {value, rest}
      _unread -> :over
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

  defp match_pairs(_pairs, _map, _env, gas, m) when gas <= 0, do: over(gas, m)

  defp match_pairs([{key, pattern} | pairs], map, env, gas, m) do
    case pattern_key(key, env) do
      {:ok, key} -> match_pair(key, pattern, pairs, map, env, gas - 1 - key_cost(key, map), m)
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

  # ------------------------------------------------------------ guards
  #
  # A guard holds when it is worked out to true. One that cannot be worked
  # out, such as the length of a number, does not hold, as in Elixir. One that
  # goes over a limit ends the run, like the same work anywhere else.
  #
  # test gives {:ok, value, steps left}, {:fail, steps left} for a guard that
  # cannot be worked out, or an error. Each part with work in it costs a step.

  @limits [
    :comparison_too_large,
    :number_too_large,
    :list_too_large,
    :value_too_large,
    :too_much_work
  ]

  defp guarded(guard, env, gas, m) do
    case test(guard, env, gas, m) do
      {:ok, true, gas} -> {:ok, env, gas}
      {:ok, _other, gas} -> {:nomatch, gas}
      {:fail, gas} -> {:nomatch, gas}
      error -> error
    end
  end

  defp test({:lit, value}, _env, gas, _m), do: {:ok, value, gas}

  defp test({:var, slot}, env, gas, _m) do
    case env do
      %{^slot => value} -> {:ok, value, gas}
      _unbound -> {:error, :internal, [], gas}
    end
  end

  defp test({:context, name}, _env, gas, m) do
    case context(m) do
      %{^name => value} -> {:ok, value, gas}
      _missing -> {:error, :internal, [], gas}
    end
  end

  defp test({:op1, operator, operand}, env, gas, m) do
    case test(operand, env, gas - 1, m) do
      {:ok, value, gas} when gas > 0 -> tested(unary(operator, value, m), gas)
      {:ok, _value, gas} -> over(gas, m)
      stop -> stop
    end
  end

  defp test({:op2, operator, left, right}, env, gas, m) do
    with {:ok, left, gas} <- test(left, env, gas - 1, m),
         {:ok, right, gas} when gas > 0 <- test(right, env, gas, m) do
      tested(op2(operator, left, right, m), gas)
    else
      {:ok, _value, gas} -> over(gas, m)
      stop -> stop
    end
  end

  # A look into a map costs by the map when its key is a long one, so the
  # looks of many guards are held to what one choice may cost.
  defp test({:field, operand, key}, env, gas, m) do
    case test(operand, env, gas - 1, m) do
      {:ok, value, gas} when gas > 0 -> tested(field(value, key, m), gas)
      {:ok, _value, gas} -> over(gas, m)
      stop -> stop
    end
  end

  # and and or need true or false on their left, and look at their right side
  # only when the left one does not decide.
  defp test({:and, left, right}, env, gas, m) do
    case test(left, env, gas - 1, m) do
      {:ok, true, gas} -> test(right, env, gas, m)
      {:ok, false, gas} -> {:ok, false, gas}
      {:ok, _other, gas} -> {:fail, gas}
      stop -> stop
    end
  end

  defp test({:or, left, right}, env, gas, m) do
    case test(left, env, gas - 1, m) do
      {:ok, true, gas} -> {:ok, true, gas}
      {:ok, false, gas} -> test(right, env, gas, m)
      {:ok, _other, gas} -> {:fail, gas}
      stop -> stop
    end
  end

  # when a when b: the second guard is looked at when the first does not hold.
  defp test({:when, one, other}, env, gas, m) do
    case test(one, env, gas - 1, m) do
      {:ok, true, gas} -> {:ok, true, gas}
      {:ok, _other, gas} -> test(other, env, gas, m)
      {:fail, gas} -> test(other, env, gas, m)
      error -> error
    end
  end

  # A tuple, a list or a range that is written out in the guard. It costs a
  # step, and one more for every four of its parts: a variable and a value
  # that is written out cost nothing by themselves, and a script can write a
  # hundred thousand of them into one guard.
  defp test({kind, parts}, env, gas, m) when kind in [:tuple, :list, :range] do
    case tests(parts, env, gas - 1 - bsr(length(parts), 2), m, []) do
      {:ok, values, gas} -> tested(build({kind, parts}, values, m), gas)
      stop -> stop
    end
  end

  defp test(_other, _env, gas, _m), do: {:error, :internal, [], gas}

  defp tests([], _env, gas, _m, values), do: {:ok, values, gas}

  defp tests([part | parts], env, gas, m, values) do
    case test(part, env, gas, m) do
      {:ok, value, gas} -> tests(parts, env, gas, m, [value | values])
      stop -> stop
    end
  end

  defp tested({:ok, value}, gas), do: {:ok, value, gas}
  defp tested({:ok, value, cost}, gas), do: {:ok, value, gas - cost}

  defp tested({:error, reason, values}, gas) when reason in @limits,
    do: {:error, reason, values, gas}

  defp tested({:error, _reason, _values}, gas), do: {:fail, gas}

  defp tested({:error, reason, values, cost}, gas) when reason in @limits,
    do: {:error, reason, values, gas - cost}

  defp tested({:error, _reason, _values, cost}, gas), do: {:fail, gas - cost}

  # ------------------------------------------------------------ values with parts
  #
  # The values of the parts come in the order they were worked on, last first.

  defp build({:tuple, _nodes}, values, _m),
    do: {:ok, :erlang.list_to_tuple(:lists.reverse(values))}

  defp build({:list, _nodes}, values, _m), do: {:ok, :lists.reverse(values)}

  # [a, b | tail]. A script has no lists that end in something else than a list.
  defp build({:cons, _nodes}, [tail | values], _m) when is_list(tail),
    do: {:ok, :lists.reverse(values, tail)}

  defp build({:cons, _nodes}, [tail | _values], _m), do: {:error, :improper_list, [tail]}

  # first..last counts up. A range that counts down says so with its step: what
  # 3..1 means is changing in Elixir, so a script has to write it out.
  defp build({:range, _nodes}, [last, first], _m) when is_integer(first) and is_integer(last) do
    if first <= last,
      do: {:ok, %Range{first: first, last: last, step: 1}},
      else: {:error, :range_without_step, [first, last]}
  end

  defp build({:range, _nodes}, [step, last, first], _m)
       when is_integer(first) and is_integer(last) and is_integer(step) do
    if step == 0,
      do: {:error, :bad_argument, [:.., "a step that is not 0", step]},
      else: {:ok, %Range{first: first, last: last, step: step}}
  end

  defp build({:range, _nodes}, values, _m) do
    other = :lists.reverse(values) |> Enum.find(&(not is_integer(&1)))
    {:error, :bad_argument, [:.., "whole numbers", other]}
  end

  # Of two entries with the same key, the one that is written later counts. The
  # pairs come last first.
  defp build({:map, _nodes}, values, m), do: entries(values, [], 0, m)

  # <<...>>. The segments are checked and their sizes added up first, as plain
  # numbers. Nothing is put together before it is known that the whole is made
  # of whole bytes and is within the limit for one value.
  defp build({:bits, _nodes, specs}, values, m) do
    case segments(specs, :lists.reverse(values), 0, []) do
      {:ok, bits, _segments} when rem(bits, 8) != 0 ->
        {:error, :not_whole_bytes, [bits]}

      {:ok, bits, _segments} when bits > 8 * value_bytes(m) ->
        {:error, :value_too_large, [bsr(bits, 3), value_bytes(m)]}

      {:ok, bits, segments} ->
        {:ok, join(:lists.reverse(segments), <<>>), length(specs) + bsr(bits, 7)}

      error ->
        error
    end
  end

  defp build({:update, _nodes}, values, m) do
    case :lists.reverse(values) do
      [map | pairs] when is_plain_map(map) ->
        update(pairs, map, 0, m)

      # A struct of the host is changed through what its dialect says about it.
      [struct | pairs] when is_exposed(struct) ->
        {shared, limits} = door(m)
        Exposed.change(shared, struct, pairs, limits)

      [other | _pairs] ->
        {:error, :not_a_map, [other]}
    end
  end

  # %Name{field: value}
  defp build({:struct, _nodes, {module, keys}}, values, m) do
    {shared, limits} = door(m)

    case Exposed.find(shared, module) do
      nil -> {:error, :internal, []}
      entry -> Exposed.build(entry, keys, :lists.reverse(values), limits)
    end
  end

  # %Name{struct | field: value}
  defp build({:restruct, _nodes, {module, keys}}, values, m) do
    {shared, limits} = door(m)

    case :lists.reverse(values) do
      [struct | values]
      when is_exposed(struct) and :erlang.map_get(:__struct__, struct) == module ->
        Exposed.change(shared, struct, pairs(keys, values), limits)

      [other | _values] ->
        {:error, :not_a_struct, [module, other]}
    end
  end

  defp pairs([], []), do: []
  defp pairs([key | keys], [value | values]), do: [key, value | pairs(keys, values)]

  # A size that is not written out comes as a value, after the value of its
  # segment.
  defp segments([], [], bits, done), do: {:ok, bits, done}

  defp segments([{type, :dynamic, endian} | specs], [value, size | values], bits, done),
    do: segment(type, value, size, endian, specs, values, bits, done)

  defp segments([{type, size, endian} | specs], [value | values], bits, done),
    do: segment(type, value, size, endian, specs, values, bits, done)

  defp segments(_specs, _values, _bits, _done), do: {:error, :internal, []}

  defp segment(:integer, value, nil, endian, specs, values, bits, done),
    do: segment(:integer, value, 8, endian, specs, values, bits, done)

  defp segment(:integer, value, size, endian, specs, values, bits, done)
       when is_integer(value) and is_integer(size) and size >= 0,
       do: segments(specs, values, bits + size, [{:integer, value, size, endian} | done])

  defp segment(:integer, value, _size, _endian, _specs, _values, _bits, _done)
       when not is_integer(value) do
    {:error, :bad_argument, [:<<>>, "a whole number, or a text that is marked as binary", value]}
  end

  defp segment(:binary, value, nil, _endian, specs, values, bits, done) when is_binary(value),
    do: segments(specs, values, bits + 8 * byte_size(value), [{:binary, value} | done])

  defp segment(:binary, value, size, _endian, specs, values, bits, done)
       when is_binary(value) and is_integer(size) and size >= 0 and size <= byte_size(value),
       do:
         segments(specs, values, bits + 8 * size, [{:binary, binary_part(value, 0, size)} | done])

  defp segment(:binary, value, _size, _endian, _specs, _values, _bits, _done)
       when not is_binary(value),
       do:
         {:error, :bad_argument, [:<<>>, "a text for a segment that is marked as binary", value]}

  defp segment(:utf8, value, nil, _endian, specs, values, bits, done)
       when is_integer(value) and
              ((value >= 0 and value < 0xD800) or (value > 0xDFFF and value <= 0x10FFFF)) do
    bytes = byte_size(<<value::utf8>>)
    segments(specs, values, bits + 8 * bytes, [{:utf8, value} | done])
  end

  defp segment(:utf8, value, nil, _endian, _specs, _values, _bits, _done),
    do:
      {:error, :bad_argument, [:<<>>, "a code point for a segment that is marked as utf8", value]}

  defp segment(type, _value, size, _endian, _specs, _values, _bits, _done) do
    needs =
      if type == :binary,
        do: "a size in bytes that the text has",
        else: "a size that is a whole number and not negative"

    {:error, :bad_argument, [:<<>>, needs, size]}
  end

  defp join([], bits), do: bits

  defp join([{:integer, value, size, :big} | rest], bits),
    do: join(rest, <<bits::bitstring, value::integer-size(size)-big>>)

  defp join([{:integer, value, size, :little} | rest], bits),
    do: join(rest, <<bits::bitstring, value::integer-size(size)-little>>)

  defp join([{:binary, value} | rest], bits), do: join(rest, <<bits::bitstring, value::binary>>)
  defp join([{:utf8, value} | rest], bits), do: join(rest, <<bits::bitstring, value::utf8>>)

  # The entries of a map that is written out are put together in one go, and a
  # key that is a long text costs by its size each time it is written. So what
  # the keys cost together has the limit that choosing a clause has.
  #
  # The map is made of all its entries at once. Made entry by entry, the BEAM
  # would look through the keys that are there for each one that comes, which
  # takes long when they hash the same (see Walk.is_long_key/1). Of two entries
  # with one key, the BEAM keeps the later one of the list.
  defp entries([], pairs, cost, _m), do: {:ok, :maps.from_list(pairs), cost}
  defp entries(_values, _pairs, cost, m) when cost > choice(m), do: long_keys(m)

  defp entries([value, key | rest], pairs, cost, m) when is_entry_key(key),
    do: entries(rest, [{key, value} | pairs], cost + Walk.key_cost(key), m)

  defp entries([_value, key | _rest], _pairs, _cost, _m), do: {:error, :not_a_key, [key]}

  # %{map | key => value} changes keys that the map has.
  defp update([], map, cost, _m), do: {:ok, map, cost}
  defp update(_pairs, _map, cost, m) when cost > choice(m), do: long_keys(m)

  defp update([key, value | rest], map, cost, m) when is_key(key) do
    if is_map_key(map, key),
      do: update(rest, :maps.put(key, value, map), cost + Walk.put_cost(key, map), m),
      else: {:error, :no_key, [key, map]}
  end

  defp update([key, _value | _rest], _map, _cost, _m), do: {:error, :not_a_key, [key]}

  defp long_keys(m), do: {:error, :comparison_too_large, [compare_parts(m), :keys]}

  # What a look into a map costs beyond its step: by the bytes of the key, and
  # for a long key by the entries of the map as well (see Walk.is_long_key/1).
  defp key_cost(key, map), do: Walk.key_cost(key, map_size(map))

  # ------------------------------------------------------------ operators

  # The list is walked to its end, so its length is charged: a step for every
  # eight elements. A run can make a list of any length as long as it has the
  # steps and the memory, and this walk is one piece of work, so it ends where
  # one step may walk no further, as the walks of the library do.
  defp unary(:length, value, m) when is_list(value) do
    step = choice(m)

    case Walk.count(value, 8 * step) do
      {:ok, count} -> {:ok, count, bsr(count, 3)}
      :over -> {:error, :too_much_work, ["length", step + 1, step], step}
    end
  end

  # The other sign and abs make a whole number anew. One of more than 1,024
  # bits costs by its length: see Walk.length_cost/1. Asking for the size of a
  # number takes 10 ns, so only a run that can hold such a number asks, and
  # not about a number that fits in a word.
  defp unary(:-, value, m) when wide(m) and is_integer(value) and not is_small(value),
    do: {:ok, -value, Walk.length_cost(value)}

  defp unary(:abs, value, m) when wide(m) and is_integer(value) and not is_small(value),
    do: {:ok, abs(value), Walk.length_cost(value)}

  defp unary(operator, value, _m), do: op1(operator, value)

  defp op1(:-, value) when is_number(value), do: {:ok, -value}
  defp op1(:+, value) when is_number(value), do: {:ok, value}

  defp op1(operator, value) when operator in [:-, :+],
    do: {:error, :not_a_number, [operator, value]}

  defp op1(:not, value) when is_boolean(value), do: {:ok, not value}
  defp op1(:not, value), do: {:error, :not_boolean, [:not, value]}
  defp op1(:!, value), do: {:ok, value === nil or value === false}

  # The functions of the language with one argument. An atom of a script is an
  # atom whichever form it has, and the maps of a script are the plain ones.
  defp op1(:is_integer, value), do: {:ok, is_integer(value)}
  defp op1(:is_float, value), do: {:ok, is_float(value)}
  defp op1(:is_number, value), do: {:ok, is_number(value)}
  defp op1(:is_binary, value), do: {:ok, is_binary(value)}
  defp op1(:is_atom, value), do: {:ok, is_atom(value) or is_struct(value, Symbol)}
  defp op1(:is_boolean, value), do: {:ok, is_boolean(value)}
  defp op1(:is_nil, value), do: {:ok, value === nil}
  defp op1(:is_list, value), do: {:ok, is_list(value)}
  defp op1(:is_tuple, value), do: {:ok, is_tuple(value)}
  defp op1(:is_map, value), do: {:ok, is_plain_map(value)}
  defp op1(:is_struct, value), do: {:ok, is_exposed(value)}

  defp op1({:is_struct, module}, value),
    do: {:ok, is_exposed(value) and :erlang.map_get(:__struct__, value) == module}

  defp op1(:is_function, value), do: {:ok, is_struct(value, Function)}

  defp op1(:abs, value) when is_number(value), do: {:ok, abs(value)}
  defp op1(:abs, value), do: {:error, :bad_argument, [:abs, "a number", value]}

  defp op1(:length, value), do: {:error, :bad_argument, [:length, "a list", value]}
  defp op1(:hd, [head | _tail]), do: {:ok, head}
  defp op1(:tl, [_head | tail]), do: {:ok, tail}

  defp op1(operator, value) when operator in [:hd, :tl],
    do: {:error, :bad_argument, [operator, "a list that is not empty", value]}

  defp op1(:tuple_size, value) when is_tuple(value), do: {:ok, tuple_size(value)}
  defp op1(:tuple_size, value), do: {:error, :bad_argument, [:tuple_size, "a tuple", value]}
  defp op1(:map_size, value) when is_plain_map(value), do: {:ok, map_size(value)}
  defp op1(:map_size, value), do: {:error, :bad_argument, [:map_size, "a map", value]}
  defp op1(:byte_size, value) when is_binary(value), do: {:ok, byte_size(value)}
  defp op1(:byte_size, value), do: {:error, :bad_argument, [:byte_size, "a text", value]}

  # raise "text" ends the run with that text.
  defp op1(:raise, value) when is_binary(value), do: {:error, :raised, [value]}
  defp op1(:raise, value), do: {:error, :bad_argument, [:raise, "a text", value]}

  # Work on whole numbers of more than 1,024 bits costs by their sizes: by
  # the longer one for + and -, and by the product of the two for *, div and
  # rem. Walk has the costs, and what was measured. Only a run that can hold
  # such numbers asks for the sizes, and not for two numbers that fit in a word.
  defp op2(:+, a, b, m)
       when wide(m) and is_integer(a) and is_integer(b) and not (is_small(a) and is_small(b)),
       do: whole(a + b, Walk.sum_cost(a, b), m)

  defp op2(:-, a, b, m)
       when wide(m) and is_integer(a) and is_integer(b) and not (is_small(a) and is_small(b)),
       do: whole(a - b, Walk.sum_cost(a, b), m)

  defp op2(:*, a, b, m)
       when wide(m) and is_integer(a) and is_integer(b) and not (is_small(a) and is_small(b)),
       do: whole(a * b, Walk.product_cost(a, b), m)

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

  defp op2(operator, a, b, m) when operator in [:div, :rem] do
    cond do
      not (is_integer(a) and is_integer(b)) -> {:error, :not_whole_numbers, [a, b]}
      b == 0 -> {:error, :division_by_zero, [a]}
      operator == :div -> {:ok, div(a, b), quotient_cost(a, b, m)}
      true -> {:ok, rem(a, b), quotient_cost(a, b, m)}
    end
  end

  defp op2(:<>, a, b, m) do
    if is_binary(a) and is_binary(b) do
      size = byte_size(a) + byte_size(b)

      # The two are copied into a text of their size. Joined as <<a::binary,
      # b::binary>>, the BEAM makes a text that can grow, of 256 bytes at the
      # least and outside of the heap, and goes through every one of those at
      # each garbage collection: a run that held 80,000 short keys made that
      # way took 196 ns for a step of an empty loop, and 25 ns without them.
      if size > value_bytes(m),
        do: {:error, :value_too_large, [size, value_bytes(m)]},
        else: {:ok, :erlang.iolist_to_binary([a, b]), bsr(size, 4)}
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

  # === and !==, for which 1 and 1.0 are not the same.
  defp op2(operator, a, b, m) when operator in [:===, :!==] do
    case Walk.equal(a, b, compare_parts(m), :strict) do
      {same?, left} -> {:ok, same? == (operator == :===), compare_parts(m) - left}
      :over -> {:error, :comparison_too_large, [compare_parts(m)], compare_parts(m)}
    end
  end

  # value in list looks at the elements one by one, with ===. All of that is
  # one comparison, with the limit of one.
  defp op2(:in, value, list, m) when is_list(list), do: member(list, value, compare_parts(m), m)

  # Whether a number is one of a range is asked with a division by its step.
  defp op2(:in, value, %Range{first: first, last: last, step: step}, m)
       when wide(m) and is_integer(first) and is_integer(last) and is_integer(step) and
              not (is_small(first) and is_small(last)),
       do: {:ok, in_range?(value, first, last, step), Walk.range_cost(first, last, step)}

  defp op2(:in, value, %Range{first: first, last: last, step: step}, _m),
    do: {:ok, in_range?(value, first, last, step)}

  defp op2(:in, _value, other, _m),
    do: {:error, :bad_argument, [:in, "a list or a range on its right", other]}

  # list -- other takes the elements of the other list out of the first, each
  # one once, from the front. It compares with ===, and is one comparison too.
  defp op2(:--, a, b, m) when is_list(a) and is_list(b), do: without(a, b, compare_parts(m), m)
  defp op2(:--, a, b, _m), do: {:error, :not_lists, [a, b]}

  # value[key]. A key that no map can have is not looked up.
  defp op2(:access, map, key, _m) when is_plain_map(map) and is_key(key) do
    case map do
      %{^key => value} -> {:ok, value, key_cost(key, map)}
      _missing -> {:ok, nil, key_cost(key, map)}
    end
  end

  defp op2(:access, map, _key, _m) when is_plain_map(map), do: {:ok, nil}
  defp op2(:access, nil, _key, _m), do: {:ok, nil}

  defp op2(:access, list, key, m) when is_list(list) do
    if is_atom(key) or is_struct(key, Symbol),
      do: option(list, key, 0, choice(m)),
      else: {:error, :bad_argument, [:"[]", "an atom as the key into a list", key]}
  end

  defp op2(:access, other, _key, _m),
    do: {:error, :bad_argument, [:"[]", "a map or a list of options before it", other]}

  defp op2(:elem, tuple, index, _m)
       when is_tuple(tuple) and is_integer(index) and index >= 0 and index < tuple_size(tuple),
       do: {:ok, :erlang.element(index + 1, tuple)}

  defp op2(:elem, tuple, index, _m) when is_tuple(tuple),
    do: {:error, :bad_argument, [:elem, "a place that the tuple has, counted from 0", index]}

  defp op2(:elem, other, _index, _m), do: {:error, :bad_argument, [:elem, "a tuple", other]}

  defp op2(:is_map_key, map, key, _m) when is_plain_map(map) and is_key(key),
    do: {:ok, is_map_key(map, key), key_cost(key, map)}

  defp op2(:is_map_key, map, _key, _m) when is_plain_map(map), do: {:ok, false}

  defp op2(:is_map_key, other, _key, _m),
    do: {:error, :bad_argument, [:is_map_key, "a map", other]}

  defp op2(:is_function, value, arity, _m),
    do: {:ok, match?(%Function{arity: ^arity}, value)}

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

  defp member([], _value, left, m), do: {:ok, false, compare_parts(m) - left}

  defp member([element | rest], value, left, m) do
    case Walk.equal(element, value, left, :strict) do
      {true, left} -> {:ok, true, compare_parts(m) - left}
      {false, left} -> member(rest, value, left, m)
      :over -> {:error, :comparison_too_large, [compare_parts(m)], compare_parts(m)}
    end
  end

  defp in_range?(value, first, last, step) when is_integer(value) and step > 0,
    do: value >= first and value <= last and rem(value - first, step) == 0

  defp in_range?(value, first, last, step) when is_integer(value) and step < 0,
    do: value <= first and value >= last and rem(first - value, -step) == 0

  defp in_range?(_value, _first, _last, _step), do: false

  # With nothing left to take away from, the rest of the other list is not gone
  # through: nothing would be compared there, so nothing would be paid for it,
  # and the work would be as long as that list.
  defp without([], _other, left, m), do: {:ok, [], compare_parts(m) - left}
  defp without(list, [], left, m), do: {:ok, list, compare_parts(m) - left}

  defp without(list, [element | rest], left, m) do
    case take_out(list, element, left, []) do
      {:ok, list, left} -> without(list, rest, left, m)
      :over -> {:error, :comparison_too_large, [compare_parts(m)], compare_parts(m)}
    end
  end

  # The list without the first element that is the same as the given one. The
  # list itself when it has none.
  defp take_out([], _element, left, before), do: {:ok, :lists.reverse(before), left}

  defp take_out([first | rest], element, left, before) do
    case Walk.equal(first, element, left, :strict) do
      {true, left} -> {:ok, :lists.reverse(before, rest), left}
      {false, left} -> take_out(rest, element, left, [first | before])
      :over -> :over
    end
  end

  # The value of the first entry with that name in a list of options. The walk
  # costs a step for every four entries, and ends where one step may walk no
  # further.
  defp option([], _key, count, _step), do: {:ok, nil, bsr(count, 2)}

  defp option([{name, value} | _rest], key, count, _step) when name === key,
    do: {:ok, value, bsr(count, 2)}

  defp option([_other | rest], key, count, step) when count < 4 * step,
    do: option(rest, key, count + 1, step)

  defp option(_list, _key, _count, step),
    do: {:error, :too_much_work, ["[]", step + 1, step], step}

  # map.name, the parts of a range, and the fields of a struct that its dialect
  # lets a script read.
  # A key that is not there costs the look as well: the map went through as
  # much to find that out, and a guard that fails for it goes on to the next.
  defp field(map, key, _m) when is_plain_map(map) do
    case map do
      %{^key => found} -> {:ok, found, key_cost(key, map)}
      _missing -> {:error, :no_key, [key, map], key_cost(key, map)}
    end
  end

  defp field(%Range{} = range, key, _m) do
    case range_part(range, key) do
      {:ok, found} -> {:ok, found, 0}
      :error -> {:error, :no_field, [range, key]}
    end
  end

  defp field(struct, key, m) when is_exposed(struct) do
    case Exposed.read(:erlang.element(1, door(m)), struct, key) do
      {:ok, found} -> {:ok, found, 0}
      error -> error
    end
  end

  defp field(other, key, _m), do: {:error, :no_field, [other, key]}

  # range.first, range.last and range.step
  defp range_part(%Range{first: first, last: last, step: step}, key) do
    case key do
      %Symbol{name: name} -> range_part(name, first, last, step)
      atom when is_atom(atom) -> range_part(Atom.to_string(atom), first, last, step)
      _other -> :error
    end
  end

  defp range_part("first", first, _last, _step), do: {:ok, first}
  defp range_part("last", _first, last, _step), do: {:ok, last}
  defp range_part("step", _first, _last, step), do: {:ok, step}
  defp range_part(_name, _first, _last, _step), do: :error

  # What a division costs beyond its step, in a run that can hold whole
  # numbers of more than 1,024 bits.
  defp quotient_cost(a, b, m) when wide(m) and not is_small(a), do: Walk.quotient_cost(a, b)
  defp quotient_cost(_a, _b, _m), do: 0

  defp order(:<, a, b), do: a < b
  defp order(:<=, a, b), do: a <= b
  defp order(:>, a, b), do: a > b
  defp order(:>=, a, b), do: a >= b

  # The limit is not turned around for this: it can have 8 KB, and making
  # it anew for every sum took 0.8 µs.
  defp whole(result, m) do
    if abs(result) < integer_limit(m),
      do: {:ok, result},
      else: {:error, :number_too_large, []}
  end

  # The same for work that cost more than its step.
  defp whole(result, cost, m) do
    if abs(result) < integer_limit(m),
      do: {:ok, result, cost},
      else: {:error, :number_too_large, [], cost}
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

  # A value inside "...": the text and what making it cost.
  defp as_text(value, _m) when is_binary(value), do: {:ok, value, 0}

  # The digits of a whole number of more than 1,024 bits cost what
  # Integer.to_string/1 costs: writing them is work for the square of their
  # number, 1.6 ms for a number of 65,536 bits.
  defp as_text(value, m) when wide(m) and is_integer(value) and not is_small(value) do
    {_shared, limits} = door(m)

    case Walk.length_cost(value) do
      0 -> {:ok, Integer.to_string(value), 0}
      _long -> digits(Digits.text(value, "\#{}", limits))
    end
  end

  defp as_text(value, _m) when is_integer(value), do: {:ok, Integer.to_string(value), 0}
  defp as_text(value, _m) when is_float(value), do: {:ok, Float.to_string(value), 0}
  defp as_text(nil, _m), do: {:ok, "", 0}
  defp as_text(value, _m) when is_atom(value), do: {:ok, Atom.to_string(value), 0}
  defp as_text(%Symbol{name: name}, _m) when is_binary(name), do: {:ok, name, 0}

  # A struct of the host has the text form that its dialect names a function for.
  defp as_text(value, m) when is_exposed(value) do
    {shared, limits} = door(m)
    Exposed.text(shared, value, limits)
  end

  defp as_text(_value, _m), do: :none

  # What Integer.to_string/1 gave, as a text with values in it takes it: a
  # call that is refused has cost nothing.
  defp digits({:ok, text, cost}), do: {:ok, text, cost}
  defp digits({:error, reason, values}), do: {:error, reason, values, 0}
end
