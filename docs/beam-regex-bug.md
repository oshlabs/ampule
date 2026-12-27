# A wrong "no match" in the regular expression engine of the BEAM

Found by Ampule's fuzz tests in milestone 14, looked into on 27 December 2026. Not reported to
anybody yet: the last section says where it belongs.

## In short

```erlang
1> re:run("ak", "(?:a|^a){0}k").
nomatch
```

The answer should be `{match,[{1,1}]}`: the group has the count 0, so it matches nothing, and
what is left of the pattern is `k`, which stands at offset 1.

The mistake is in PCRE2, the library that Erlang/OTP uses for `re` since OTP 28, and so in
Elixir's `Regex`. A group with the count 0 is kept in the compiled pattern behind a mark that
says "skip this". One function that reads the compiled pattern steps over such a group by its
first alternative only. When the group has two alternatives or more, that function goes on
reading in the middle of the group, at the start of its second alternative, and takes what it
finds there for the start of the pattern. A `^` there makes the whole pattern count as anchored
at the start of the text.

| | |
|---|---|
| Wrong since | PCRE2 10.30, of August 2017. Both were built and tried: 10.23 is right, 10.30 is wrong |
| Still wrong in | PCRE2 10.50, of December 2026, the newest release |
| Erlang/OTP | 28.0 and later, which have PCRE2. OTP 27 and earlier have PCRE 8.44, which does not have the line: 8.45 was tried and is right |
| Seen here on | Erlang/OTP 29.2 (erts 17.1.3, PCRE2 10.48), Elixir 1.20.5, and `pcre2test` 10.50 |
| Kind | a wrong result. No crash, and no memory that is read or written out of bounds was seen |
| Mended by | seven lines, tried on 10.50 (below) |

## How to see it

Erlang:

```erlang
1> re:version().
<<"10.48 2026-08-31">>
2> re:run("ak", "(?:a|^a){0}k").
nomatch
3> re:run("ak", "(?:)(?:a|^a){0}k").      % the same pattern behind an empty group
{match,[{1,1}]}
```

Elixir:

```elixir
iex> Regex.run(~r/(?:a|^a){0}k/, "ak")
nil
iex> Regex.run(~r/(?:)(?:a|^a){0}k/, "ak")
["k"]
iex> String.split("1ak2", ~r/(?:a|^a){0}k/)
["1ak2"]
```

PCRE2's own test program, version 10.50, shows the cause in one line, `Overall options: anchored`:

```text
$ pcre2test
PCRE2 version 10.50 2026-12-14
  re> /(?:a|^a){0}k/BI
------------------------------------------------------------------
        Bra
        Skip zero
        Bra
        a
        Alt
        ^
        a
        Ket
        k
        Ket
        End
------------------------------------------------------------------
Capture group count = 0
Compile options: <none>
Overall options: anchored
First code unit = 'k'
Subject length lower bound = 1
data> ak
No match
data> k
 0: k
```

Perl 5.44, Python 3.14 and PCRE 8.45 all find `k` at offset 1 in `ak`.

## What is wrong, and what is not

Each line was run with `re:run/2` on Erlang/OTP 29.2. "Right" is what Perl gives.

| Pattern | Text | Erlang/OTP 29.2 | Right |
|---|---|---|---|
| `(?:a\|^a){0}k` | `ak` | `nomatch` | match at 1 |
| `(?:a\|^a){0}k` | `xk` | `nomatch` | match at 1 |
| `(?:a\|^a){0}k` | `k` | match at 0 | match at 0 |
| `(a\|^a){0}k`, `(?>a\|^a){0}k`, `(?<n>a\|^a){0}k` | `ak` | `nomatch` | match at 1 |
| `(?:a\|\Aa){0}k`, `(?:a\|\Ga){0}k` | `ak` | `nomatch` | match at 1 |
| `(?:b\|^a){0}k`, `(?:a\|^){0}k`, `(?:\|^a){0}k` | `ak` | `nomatch` | match at 1 |
| `(?:a\|^a){0,0}k` | `ak` | `nomatch` | match at 1 |
| `(?:a\|^a){0}k` with `multiline` | `ak` | `nomatch` | match at 1 |
| `(?:a\|^a){0}k\|^x` | `ak` | `nomatch` | match at 1 |
| `(?<n>a\|^a){0}(?&n)k` | `xak` | `nomatch` | match at 1 |
| `(?:a\|(?=b)c){0}k` | `k` | `nomatch` | match at 0 |
| `(?:a\|(?=b)c){0}k` | `bk` | `nomatch` | match at 1 |
| `(?:^a\|a){0}k` | `ak` | match at 1 | match at 1 |
| `(?:^a){0}k` | `ak` | match at 1 | match at 1 |
| `(?:x\|y\|^a){0}k` | `ak` | match at 1 | match at 1 |
| `(?:(?:a\|^a)){0}k` | `ak` | match at 1 | match at 1 |
| `x?(?:a\|^a){0}k` | `ak` | match at 1 | match at 1 |
| `(?:a\|^a){0}k\|x` | `ak` | match at 1 | match at 1 |
| `(?:a\|$a){0}k`, `(?:a\|\ba){0}k` | `ak` | match at 1 | match at 1 |

So the wrong answer needs three things together:

1. a group with the count `{0}` or `{0,0}` at the very start of the pattern. Any kind of
   group: plain, capturing, named, atomic. Where the pattern is a choice itself, as in
   `(?:a|^a){0}k|^x`, the group stands at the start of one alternative, and the others have to
   be anchored for the whole to count as anchored;
2. two alternatives or more in that group;
3. a **second** alternative that begins with `^`, `\A`, `\G` or a lookahead. The first
   alternative and the third do not matter.

With `^`, `\A` or `\G` there, the pattern is taken to be anchored and is tried at the start of
the text only, or at the start of every line with `multiline`. With a lookahead there, the
character that the lookahead asks for is taken to be the first character of every match:
`pcre2test` says `First code unit = 'b'` for `(?:a|(?=b)c){0}k`, and `k` is no longer found
in `k`.

The options `no_start_optimize`, `unicode`, `caseless`, `dotall`, `extended`, `ungreedy` and
`firstline` change nothing for the first pattern, and neither does `(*NO_START_OPT)` in front
of it: being anchored is a property of the compiled pattern and not an optimization that can
be switched off. The other matcher of PCRE2 (`pcre2_dfa_match`) and its JIT give the same wrong
answer in `pcre2test` 10.50, because they read the same property.

**Who writes such a pattern.** A group with `{0}` is the old way to define a named part that
is used later with `(?&name)`, where newer patterns write `(?(DEFINE)...)`. The line with
`(?<n>a|^a){0}(?&n)k` in the table is that use. Otherwise it is rare, which is why it stood
for nine years. Ampule's fuzz test writes patterns at random and found it after 94,369 pairs
of pattern and text on which the engine and Ampule's matcher had agreed.

## The cause

In `src/pcre2_compile.c` of PCRE2, the function `first_significant_code()` gives the first
operation of a piece of compiled pattern that says something about how a match starts, and
steps over what does not. Since version 10.30 it steps over a group with the count 0:

```c
    case OP_SKIPZERO:
      code += 2 + GET(code, 2) + LINK_SIZE;
      break;
```

`code` stands at `OP_SKIPZERO`, and the group begins at `code + 1`. The number that
`GET(code, 2)` reads is the link of that group: the distance from its first operation to the
end of its **first alternative**, which is an `OP_ALT` when there are more alternatives and
the closing `OP_KET` when there is one. So the line lands behind the whole group only when
the group has one alternative. With two or more it lands inside the group, at the first
operation of the second alternative.

For `(?:a|^a){0}k` the compiled pattern is, as `pcre2test` prints it:

```text
Bra            the whole pattern
Skip zero      <- code
Bra            the group, with a link to Alt
a
Alt            <- code + 1 + GET(code, 2)
^              <- where the line lands
a
Ket
k              <- where it should land
Ket
End
```

Three functions of the same file call it, and nothing else does. Each takes what it is handed
for the start of the pattern:

| Function | What it decides | What goes wrong |
|---|---|---|
| `is_anchored()` | whether every match starts at the start of the text | `^`, `\A` or `\G` in the second alternative sets it |
| `is_startline()` | the same for the start of a line, with `multiline` | `^` in the second alternative sets it |
| `find_firstassertedcu()` | a character that every match starts with | a lookahead in the second alternative gives its character |

The ChangeLog of PCRE2 has the change under version 10.30, item 21: "Extend auto-anchoring etc.
to ignore groups with a zero qualifier and single-branch conditions with a false condition
(e.g. DEFINE) at the start of a branch. For example, /(?(DEFINE)...)^A/ and /(...){0}^B/ are
now flagged as anchored." The case for conditions, a few lines below in the same function,
checks that the condition has one branch. The case for `OP_SKIPZERO` does not.

The other places of PCRE2 that step over such a group go through all its alternatives:
`find_minlength()` and `set_start_bits()` in `src/pcre2_study.c`, and the matcher itself in
`src/pcre2_match.c`:

```c
    case OP_SKIPZERO:
      {
        PCRE2_SPTR next_ecode = Fecode + 1;
        do
          next_ecode += GET(next_ecode, 1);
        while (*next_ecode == OP_ALT);
        Fecode = next_ecode + 1 + LINK_SIZE;
      }
```

## A mend

The same loop in `first_significant_code()`:

```diff
--- a/src/pcre2_compile.c
+++ b/src/pcre2_compile.c
@@ first_significant_code(PCRE2_SPTR code, BOOL skipassert)
     case OP_SKIPZERO:
-      code += 2 + GET(code, 2) + LINK_SIZE;
+      code++;
+      do
+        code += GET(code, 1);
+      while (*code == OP_ALT);
+      code += 1 + LINK_SIZE;
       break;
```

**Tried.** The sources of the release 10.50 were compiled twice, as they are and with this
change, for the 8-bit library without JIT.

- With the change, every line of the table above gives the right answer, and
  `(?:a|^a){0}k` has no `Overall options: anchored` any more.
- Patterns that are anchored behind such a group are seen as anchored again, and more of them
  than before: `(?:a|b|^c){0}^k` was not, because the old line landed on `b`.
- The 30 input files of PCRE2's own tests (`testdata/testinput*`) were run through both
  programs, each with the usual matcher and with `-dfa`: 60 runs and 150,868 lines of output,
  and not one line differs. So the tests of PCRE2 do not have this case, and the change
  disturbs nothing that they do have.

Not tried: the 16-bit and 32-bit libraries, the JIT, and PCRE2's test script `RunTest` with
its expected outputs. The change is in code that all of them share.

A test for PCRE2's `testdata/testinput2` could be:

```text
/(?:a|^a){0}k/I
    ak

/(?:a|(?=b)c){0}k/I
    k

/(?<n>a|^a){0}(?&n)k/I
    xak
```

## What it means for Ampule

Nothing for scripts. A pattern of a script never reaches this engine: Ampule has a matcher of
its own (design, section 9.5), and that matcher finds `k` in `ak`, which a test holds it to
(`test/ampule/pattern_test.exs`).

It was found because the fuzz test of regular expressions takes the engine of the BEAM as its
measure. Where the two differ, the test now asks the engine again with `(?:)` in front of the
pattern, which means the same and which the engine is right about, and passes only when
Ampule's matcher gives that second answer (design, choice 151).

`Ampule.Regex`, the guarded way for a command of the host to run a pattern of the host on a
text from a script, does call the engine, and so gives its answer. That matters only to a host
that writes a pattern of the kind above. A way around it in such a pattern is `(?:)` as the
first thing in it, or `(?(DEFINE)...)` in place of the group with `{0}`.

## Where to report it

- **PCRE2,** where the mistake is: <https://github.com/PCRE2Project/pcre2/issues>. This page
  from "In short" to "A mend" is written to be handed over as it is. A search of the web on
  27 December 2026 found no report of it.
- **Erlang/OTP,** which has a copy of PCRE2 in `erts/emulator/pcre` and takes a new one with a
  later release: <https://github.com/erlang/otp/issues>. The line is the same in OTP 28.0
  (PCRE2 10.45), 29.0 (10.47) and 29.2 (10.48). A report there can point to the one for PCRE2.
