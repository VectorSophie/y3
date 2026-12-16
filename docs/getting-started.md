# Getting started

Y3 is one command, `y3`, and an IDE for Windows ([the IDE](ide.md)).

## Install

From a checkout, with [opam](https://opam.ocaml.org) and OCaml 5.4:

```sh
opam install .                 # the y3 command, into the current switch
y3 test examples
```

Or without installing it: `opam install . --deps-only`, `dune build`, and
`dune exec y3 -- <command>` in place of `y3 <command>` below. On Windows,
`desktop/package.ps1` makes a folder with the command and the IDE that needs nothing
installed ([development](development.md#releases)).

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

Read it top to bottom. `값은 미정이다` makes 값 an unknown, α. `원래는 값이다` copies it, so
원래 is α too. `값에 1을 더한다` makes 값 α + 1. `원래를 말한다` prints 원래, which is still
unknown, so the output is held. `값은 4였다` is in the past tense: it does not run, it
states that 값 was 4 at that point, so α + 1 = 4. The run is solved, α = 3, and the held
line prints `3`.

Each line of a plane is a row and each sentence a cell. With no direction given, the
pointer starts at the top left facing south (남), so this program runs down its one
column. `y3 trace first.y3` shows every step, its position and heading,
and when each symbol was resolved.

## Space

A sentence can turn the pointer (`동쪽을 본다`, east) or move it between floors
(`위층으로 간다`, upstairs). `여기가 처음이다` names a point and `끝은 처음이다` returns to
it, conditionally with `…이면`. Several planes in one document are floors stacked in z.
The tower climbs one floor per value (`examples/space/tower.y3`):

```console
$ y3 run examples/space/tower.y3
6
```

## Time

Besides `였다` (was), `일 것이다` states what a value will be, `다음 X 때의` reads its value
at the next moment named X, and `다음에서 온다` / `전으로 보낸다` carry a value from a later
step to an earlier one. All of them become linear equations, solved over the whole run.
When they cannot be solved the run says why instead of guessing:

| Outcome | Meaning |
|---|---|
| `HALT` | the run ended and every printed value is determined |
| `PARADOX` | the constraints contradict each other |
| `AMBIGUOUS` | they leave a printed value open |
| `UNRESOLVED` | a branch or an effect needed a value that was still unknown |
| `VOID` | the pointer stepped where there is no cell |
| `STEP_LIMIT` | the run exceeded `--max-steps` (10 000 by default) |
| `FAULT` | a runtime error, such as an overflow or an index out of range |

## Next

- The programs in `examples/`, each runnable as above.
- [The toolchain](toolchain.md): every `y3` command.
- [The language](spec/space-and-time.md): the design, then each layer in `spec/`.
- [The IDE](ide.md): see the program as a building and edit it there.
