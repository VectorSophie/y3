# Getting started

Y3 is one command, `y3`, plus an IDE for Windows that shows a program as a building
([the IDE](ide.md)).

## Install

Download the latest [release](https://github.com/VectorSophie/y3/releases/latest) for
your system (Windows, Linux or macOS), or install it with opam (OCaml 5.4):

```sh
opam install y3
```

From a checkout instead: `opam install . --deps-only`, `dune build`, and then
`dune exec y3 -- <command>` wherever this page says `y3 <command>`.

Check that it works:

```sh
y3 run examples/space/lighthouse.y3
```

It prints `30` twice.

## A first program

Save this as `first.y3`:

```
⟦
    값은 미정이다.
    원래는 값이다.
    값에 1을 더한다.
    원래를 말한다.
    값은 4였다.
    끝이다.
⟧
```

```console
$ y3 check first.y3
ok: 1 layer(s) [1×6]
$ y3 run first.y3
3
```

Read it top to bottom:

| Sentence | In English | What happens |
|---|---|---|
| `값은 미정이다.` | *value is unknown* | 값 becomes an unknown, written α |
| `원래는 값이다.` | *original is value* | 원래 is α too |
| `값에 1을 더한다.` | *add 1 to value* | 값 is now α + 1 |
| `원래를 말한다.` | *say original* | 원래 is still unknown, so the line waits |
| `값은 4였다.` | *value was 4* | past tense: it doesn't run, it states that α + 1 = 4 |
| `끝이다.` | *the end* | the run is solved: α = 3, and the waiting line prints `3` |

Each line inside `⟦ ⟧` is a row and each sentence a cell. The pointer starts at the top
left facing south (남), so this program runs down its one column. `y3 trace first.y3`
shows every step: where the pointer was, which way it faced, and when each unknown was
solved.

## The words you need

You don't need to read Korean to follow the examples. A sentence is a few nouns, each
marked by a particle that says its role, and a verb or "is" at the end. Word order is free:
`값에 1을 더한다` and `1을 값에 더한다` mean the same.

| Y3 | Means |
|---|---|
| `A는 B이다` | A is B (present: runs, sets A) |
| `A는 미정이다` | A is unknown (for now) |
| `A는 B였다` / `A는 B이었다` | A was B (past: a fact to solve) |
| `A는 B일 것이다` | A will be B (future: a fact to solve) |
| `A는 다음 X 때의 B이다` | A is what B will be the next time X happens |
| `A에 B를 더한다` | add B to A |
| `A를 말한다` | say (print) A |
| `동쪽을 본다` · `서쪽` `남쪽` `북쪽` | face east · west, south, north |
| `위층으로 간다` · `아래층으로` | go upstairs · downstairs |
| `여기가 처음이다` | here is the beginning (of a loop) |
| `끝은 처음이다` | the end is the beginning (loop back) |
| `A가 B이면 …` · `A가 B이 아니면 …` | if A is B, … · if A is not B, … (`수가 0이 아니면 끝은 처음이다`: loop until 수 is 0) |
| `A가 B보다 크면 …` · `작으면` | if A is greater than B, … · less than |
| `끝이다` | the end |
| `더하기` `빼기` `곱하기` `나누기` | plus, minus, times, divided by |
| `·` | an empty cell |

The particles `은/는` (topic), `이/가` (subject), `을/를` (object) and `으로/로` (towards)
come in two forms depending on the word before them. Either form is accepted, and
`y3 fmt` picks the right one.

## Space

A sentence can turn the pointer (`동쪽을 본다`, *face east*) or move it between floors
(`위층으로 간다`, *go upstairs*). Several `⟦ ⟧` blocks in one file are floors stacked on
top of each other. `여기가 처음이다` marks a point and `끝은 처음이다` goes back to it, so a
loop is a path through the building. The tower climbs one floor per value
(`examples/space/tower.y3`):

```console
$ y3 run examples/space/tower.y3
6
```

## Time

Past-tense (`였다`) and future-tense (`일 것이다`) sentences are facts, not instructions.
`다음 X 때의` reads a value at the next moment named X, and `다음에서 온다` /
`전으로 보낸다` carry a value from a later step back to an earlier one. All of these become
equations, which Y3 solves over the whole run. When they can't be solved, the run says
why instead of guessing:

| Ending | Meaning |
|---|---|
| `HALT` | the run finished and every printed value is known |
| `PARADOX` | the facts contradict each other |
| `AMBIGUOUS` | more than one answer fits a printed value |
| `UNRESOLVED` | a decision or an effect needed a value that was still unknown |
| `VOID` | the pointer stepped where there is no cell |
| `STEP_LIMIT` | the run took more than `--max-steps` steps (10,000 by default) |
| `FAULT` | a runtime error, such as an overflow or an index out of range |

## Next

- The programs in `examples/`, each runnable as above. `examples/time/settlement.y3` is a
  bonus and a tax that depend on each other, the kind of circular reference a spreadsheet
  has to iterate.
- [The toolchain](toolchain.md): every `y3` command, tests and packages.
- [The IDE](ide.md): see the program as a building and edit it there.
- [The language](README.md#the-language): the full reference.
