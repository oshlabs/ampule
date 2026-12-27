# The language

This page is for the author of a script. It shows what a script can say in the base language of
Ampule. The application that runs your scripts adds its own words to it, its commands, its
effects and its values, and has a reference of its own for those.

If you know Elixir, you know most of this page: the language is a part of Elixir, with the same
meaning. The last section lists where a script differs.

Each example is a whole script, and the block under it shows its result.

## A script

A script is a list of statements. They run from the first to the last, and the value of the last
one is the result of the script.

<!-- script -->
```elixir
price = 1250
quantity = 3
price * quantity
```

<!-- result -->
```text
3750
```

A `#` starts a comment, which runs to the end of its line.

## Values

<!-- script -->
```elixir
whole = 1_000_000
float = 2.5
text = "a text"
atom = :waiting
list = [1, 2, 3]
tuple = {:ok, "done"}
map = %{name: "ada", tries: 0}
range = 1..10

{whole, float, text, atom, list, tuple, map, range}
```

<!-- result -->
```text
{1000000, 2.5, "a text", :waiting, [1, 2, 3], {:ok, "done"}, %{name: "ada", tries: 0}, 1..10}
```

- **Numbers** are whole numbers and floats. `/` always gives a float, and `div` and `rem` divide
  whole numbers.
- **Text** stands in double quotes. `"#{...}"` puts a value into a text, and `<>` joins two texts.
- **Atoms** are names that stand for themselves, such as `:busy`. `true`, `false` and `nil` are
  atoms as well. Only `false` and `nil` count as false.
- **Lists** hold any number of values, and `[first | rest]` takes one apart.
- **Tuples** hold a fixed number of values, such as a result with its kind: `{:error, "busy"}`.
- **Maps** hold values under keys. `map.name` reads a key that is an atom, and `map["key"]` any
  key, with `nil` for a key that is not there.
- **Ranges** are whole numbers from a first to a last.

A value never changes. What looks like a change makes a new value:

<!-- script -->
```elixir
call = %{name: "ada", tries: 0}
again = %{call | tries: call.tries + 1}
{call.tries, again.tries}
```

<!-- result -->
```text
{0, 1}
```

## Patterns

`=` is more than giving a name to a value. Its left side is a pattern, and the value on the right
is taken apart by it:

<!-- script -->
```elixir
{:ok, %{name: name, tags: [first | _others]}} = {:ok, %{name: "ada", tags: ["new", "vip"]}}
"#{name} is #{first}"
```

<!-- result -->
```text
"ada is new"
```

A pattern that does not fit ends the script, with an error that shows the value:

<!-- script: error: true -->
```elixir
result = {:error, "busy"}
{:ok, value} = result
value
```

<!-- output -->
```text
** (script error) the pattern on the left does not match {:error, "busy"}
    script:2:14: in the main flow
    variables there: result = {:error, "busy"}
```

In a pattern, `_` stands for anything, a text can have a fixed start, as in `"+31" <> rest`, and
`^name` stands for the value that the name already has.

## Deciding

<!-- script -->
```elixir
total = 120

shipping = if total > 100, do: 0, else: 5

label =
  cond do
    total >= 1000 -> "large"
    total >= 100 -> "medium"
    true -> "small"
  end

{shipping, label}
```

<!-- result -->
```text
{0, "medium"}
```

`case` compares a value with patterns, from the first to the last, and takes the first that fits.
A clause can ask for more with `when`:

<!-- script -->
```elixir
answer = {:rejected, "too dark", 2}

case answer do
  {:approved, by} -> "approved by #{by}"
  {:rejected, _reason, tries} when tries >= 3 -> "given up"
  {:rejected, reason, _tries} -> "to be fixed: #{reason}"
end
```

<!-- result -->
```text
"to be fixed: too dark"
```

`with` goes on as long as each step gives what its pattern asks for, and gives the first value
that does not:

<!-- script -->
```elixir
order = %{customer: "ada", lines: []}

with %{customer: customer} <- order,
     %{lines: [first | _rest]} <- order do
  "#{customer} ordered #{first}"
else
  %{lines: []} -> "an order without lines"
  _other -> "no order"
end
```

<!-- result -->
```text
"an order without lines"
```

## Functions

`def` defines a function, anywhere at the top of a script. A function can have several clauses,
each with patterns for its arguments, and the first clause that fits is the one that runs.

<!-- script -->
```elixir
def greeting(%{name: name, vip: true}), do: "Welcome back, #{name}!"
def greeting(%{name: name}), do: "Hello #{name}"
def greeting(_anyone), do: "Hello"

[greeting(%{name: "ada", vip: true}), greeting(%{name: "bob"}), greeting(nil)]
```

<!-- result -->
```text
["Welcome back, ada!", "Hello bob", "Hello"]
```

`fn` makes a function that is a value. It is called with a dot, and `&` is a short way to write
one:

<!-- script -->
```elixir
double = fn n -> n * 2 end
add_tax = &(&1 * 1.21)

{double.(21), add_tax.(100), Enum.map([1, 2, 3], double)}
```

<!-- result -->
```text
{42, 121.0, [2, 4, 6]}
```

`|>` hands the value on its left to the function on its right, as its first argument. A chain of
steps then reads from top to bottom:

<!-- script -->
```elixir
"  Ada Lovelace, Charles Babbage ,ada lovelace "
|> String.split(",")
|> Enum.map(&String.trim/1)
|> Enum.map(&String.downcase/1)
|> Enum.uniq()
|> Enum.sort()
```

<!-- result -->
```text
["ada lovelace", "charles babbage"]
```

## Repeating

The language has no loop. A script repeats something by calling a function of the library that
goes through a list, or by a function that calls itself.

<!-- script -->
```elixir
def countdown(0, said), do: Enum.reverse(["liftoff" | said])
def countdown(n, said), do: countdown(n - 1, ["#{n}" | said])

lines = [%{price: 250, quantity: 2}, %{price: 990, quantity: 1}]
total = Enum.reduce(lines, 0, fn line, sum -> sum + line.price * line.quantity end)

{total, countdown(3, [])}
```

<!-- result -->
```text
{1490, ["3", "2", "1", "liftoff"]}
```

Every step of a script is counted, and a run has a number of steps that it can take. A script
that goes round without end is stopped when they are used up:

<!-- script: error: true -->
```elixir
def wait_for_it(n), do: wait_for_it(n + 1)

wait_for_it(0)
```

<!-- output -->
```text
** (script error) the script used up the 1000000 steps of its run
    script:1:37: in wait_for_it/1
    called from the main flow, script:3
    variables there: n = 249999
```

## The library

A script calls the functions of the library by the names that they have in Elixir:
`String.upcase/1`, `Enum.map/2`, `Map.get/3`. The modules are `String`, `Integer`, `Float`, `List`,
`Tuple`, `Map`, `Keyword` and `Enum`, and with regular expressions `Regex`. `Ampule.Library`
lists every function with what it takes and gives.

<!-- script -->
```elixir
calls = [
  %{to: "sales", seconds: 120},
  %{to: "support", seconds: 45},
  %{to: "sales", seconds: 300}
]

calls
|> Enum.group_by(& &1.to)
|> Map.new(fn {to, calls} -> {to, Enum.sum(Enum.map(calls, & &1.seconds))} end)
```

<!-- result -->
```text
%{"sales" => 420, "support" => 45}
```

A function that is given something it cannot work on ends the script, and says what it needs:

<!-- script: error: true -->
```elixir
String.to_integer("4 apples")
```

<!-- output -->
```text
** (script error) String.to_integer needs a whole number in digits, but this is "4 apples"
    script:1:8: in the main flow
```

What the library does not have is what a script has no business with: files, the clock, the
network, random numbers, processes. An application that wants its scripts to know the time gives
them a command for it.

## The words of an application

What a script can do beyond computing comes from the application: values that it reads with
`@name`, commands that it calls like a function and that answer at once, and effects, which it
calls in the same way and which the application carries out while the script waits. The script
does not notice the wait. An effect can take a millisecond or a week, and the script goes on with
the answer as if no time had passed.

This is a dialect of a phone system, as its application defines it:

```elixir
defmodule MyPBX.Routes do
  use Ampule.Dialect

  context caller: text(max: 32)

  entry route(name :: text)

  @doc "The caller hung up."
  defevent hangup(cause :: :caller_left | :network)

  @doc "Rings a phone, and says how that ended."
  defeffect ring(phone :: text(max: 32), opts :: [timeout: 1..120] \\ []) ::
              :answered | :busy | :no_answer

  @doc "Takes a message for somebody."
  defeffect voicemail(box :: text(max: 32)) :: :ok

  @doc "Writes a line to the log of the call."
  defeffect log(line :: text(max: 200)) :: :ok
end
```

And this is a script in it:

<!-- script: dialect: MyPBX.Routes, compile: true -->
```elixir
route "sales" do
  log "a call for sales from #{@caller}"

  case ring "desk", timeout: 20 do
    :answered -> "answered"
    _ -> take_message("sales")
  end
end

route "support" do
  take_message("support")
end

def take_message(box) do
  voicemail box
  "message taken"
end

on :hangup, cause do
  log "the caller is gone: #{cause}"
  "gone"
end
```

- **A call can be written without brackets,** as `ring "desk", timeout: 20` is.
- **Blocks.** This application has its scripts made of blocks, `route "sales" do ... end`, and
  starts a run at one of them. In an application without blocks, a script is one flow from its
  first line to its last, as the examples above are.
- **Handlers.** `on :hangup, cause do ... end` says what the script does when the application
  tells it of an event while it waits. The handler takes over: what the script was doing is
  given up, and the value of the handler is the result of the script. A handler does not see
  the variables of the block that it replaces.

## Script modules

Functions that many scripts use can live in a module, which the application keeps under its
name:

<!-- not run -->
```elixir
defmodule Routing do
  def target("020" <> _rest), do: "amsterdam"
  def target(_number), do: "elsewhere"
end
```

A script brings the functions of a module in with `import Routing` and calls `target(number)`, or
calls `Routing.target(number)` without the import. A module holds functions and nothing else, and
a function that it defines with `defp` is for the module alone.

## When something goes wrong

A script cannot catch an error. There are three ways in which a failure shows:

- **A failure that a script is to deal with is a value.** A command or an effect gives
  `{:error, reason}`, or an atom such as `:no_answer`, and the script looks at it with `case`.
- **A script gives up with `raise`.** The run ends with the text that it is given.
- **Anything else ends the run:** a pattern that does not fit, arithmetic with a text, a limit
  that is reached. The error says what happened, where, and what the variables were.

<!-- script: error: true -->
```elixir
def check(%{pages: pages}) when pages > 500, do: raise "a document of #{pages} pages is too long"
def check(document), do: document

check(%{title: "The plan", pages: 512})
```

<!-- output -->
```text
** (script error) a document of 512 pages is too long
    script:1:50: in check/1
    called from the main flow, script:4
    variables there: pages = 512
```

## Regular expressions

In an application that has switched them on, a script writes a pattern for text with `~r`, asks
whether a text fits with `=~`, and takes a text apart with the module `Regex`:

<!-- script: enable: [:regex] -->
```elixir
number = "+31 20 123 45 67"
digits = String.replace(number, ~r/[^\d+]/, "")

case Regex.named_captures(~r/^\+(?<country>31|32)(?<rest>\d+)$/, digits) do
  %{"country" => "31", "rest" => rest} -> "nl 0#{rest}"
  %{"country" => "32", "rest" => rest} -> "be 0#{rest}"
  nil -> "unknown"
end
```

<!-- result -->
```text
"nl 0201234567"
```

A pattern of a script is run by a matcher that never goes back in the text, so no pattern can
keep it busy for long. The price is that a pattern cannot ask for the same text again, as `\1`
does, and cannot look ahead or behind. `Ampule.Library.Regex` says what a pattern can have.

## What is not in the language

Each of these is refused when the script is compiled, with a sentence of its own:

| Written in a script | The compiler says |
|---|---|
| `spawn(fn -> ... end)` | spawn is not part of the language: a script has one flow and no processes |
| `try do ... end` | try is not part of the language: a script cannot catch an error |
| `File.read!("/etc/passwd")` | module File is not available |
| `:erlang.halt()` | :erlang.halt would be a call into a module of the host system, and a script can only call what its dialect offers |
| `:"call_#{n}"` | an atom cannot be made from text in a script |
| `for x <- list, do: x * 2` | for is not part of the language: a script repeats itself by calling a function |
| `'text'` | single quotes make a list of character numbers in Elixir, which a script does not have: a text is written in double quotes |

Also not there: `receive` and `send`, macros, `use` and `require`, protocols, and structs that a
script defines.

## Where a script differs from Elixir

- **Order is for numbers and for text.** `<` and `>` compare a number with a number or a text with
  a text. Anything else is an error, where Elixir puts any two values in order. The same holds
  for `Enum.sort/1`, `min` and `max`.
- **The keys of a map** are numbers, atoms or text, and a text that is a key has 1,024 bytes at
  the most.
- **A struct is not a map.** A script reads the fields that its application shows it, and the
  functions for maps do not take a struct.
- **A list always ends in a list.** `[1 | 2]` is an error.
- **`"#{...}"` takes numbers, atoms and text,** and no lists, tuples or maps. `inspect/1` writes any
  value as a text.
- **Whole numbers have a size,** 1024 bits unless the application sets another.
- **`10..1` is an error.** A range that counts down says so: `10..1//-1`.
- **`raise` takes a text and nothing else.**
- **A map hands out its entries in the order of its keys.**
- **A regular expression cannot go back in the text,** and is always written out: there is no
  `Regex.compile/2`.
