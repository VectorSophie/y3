<p align="center">
  <img src="docs/images/y3-icon.svg" width="96" alt="Y3">
</p>

<h1 align="center">Y3 · 이삼</h1>

<p align="center">
  A programming language written in Korean sentences and executed as a building.<br>
  In space, Y3 moves. In time, Y3 states.
</p>

<p align="center">
  <a href="https://github.com/VectorSophie/y3/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/VectorSophie/y3/ci.yml?branch=main&label=tests" alt="tests"></a>
  <a href="https://github.com/VectorSophie/y3/releases/latest"><img src="https://img.shields.io/github/v/release/VectorSophie/y3?label=release" alt="latest release"></a>
  <img src="https://img.shields.io/badge/platforms-Linux%20%C2%B7%20macOS%20%C2%B7%20Windows-informational" alt="platforms: Linux, macOS and Windows; the IDE on Windows">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="license: MIT"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="docs/getting-started.md">Getting started</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="docs/ide.md">The IDE</a> ·
  <a href="https://github.com/VectorSophie/y3/releases">Releases</a>
</p>

<p align="center">
  <img src="docs/images/lighthouse.png" width="760" alt="The lighthouse program as the IDE draws it: three floors of cubes with their operations typeset on them, the stair in blue and the promise of the first sentence in vermilion">
</p>

A Y3 program is laid out like a building. Every sentence is a cell, every grid of cells
a floor. A pointer walks through the floors and runs the sentences it reaches that are in
the **present tense**. Sentences in the **past or future tense** don't run. Instead they
say what a value *was* or *will be*, and Y3 solves the whole run at once, so a later
sentence can decide what an earlier one printed.

## Try it

Two unknowns and two statements about them, neither enough on its own
(`examples/verse/simultaneous.y3`):

```
⟦ 연립
    알파는 미정이다.
    베타는 미정이다.

    알파는 베타 더하기 1이었다.
    베타는 알파 곱하기 2 빼기 4였다.

    알파를 말한다.
    베타를 말한다.
    끝이다.
⟧
```

In English: *alpha is unknown; beta is unknown; alpha was beta plus 1; beta was alpha
times 2 minus 4; say alpha; say beta; the end.* `y3 trace` shows each step with where the
pointer stood, which way it faced, and what the sentence did:

```console
1 (0,0,0) 남/위 [알파는 미정이다.] → (0,1,0) 남/위
  알파 := α1  [미정]
2 (0,1,0) 남/위 [베타는 미정이다.] → (0,2,0) 남/위
  베타 := α2  [미정]
3 (0,2,0) 남/위 [알파는 베타 더하기 1이었다.] → (0,3,0) 남/위
  constraint α1 = α2 + 1  [past]
4 (0,3,0) 남/위 [베타는 알파 곱하기 2 빼기 4였다.] → (0,4,0) 남/위
  constraint α2 = 2·α1 - 4  [past]
  resolved α1 = 3
  resolved α2 = 2
5 (0,4,0) 남/위 [알파를 말한다.] → (0,5,0) 남/위
  out "3"
6 (0,5,0) 남/위 [베타를 말한다.] → (0,6,0) 남/위
  out "2"
7 (0,6,0) 남/위 [끝이다.] → (0,6,0) 남/위
  end
진단: 정지 (HALT) · 7보 · ended at (0,6,0)
symbols:
  α1 (알파, born t1) = 3 at t4
  α2 (베타, born t2) = 2 at t4
```

`미정이다` (*is unknown*) gives a name a value nobody knows yet, written α. The past tense
`였다` (*was*) doesn't run; it states a fact. The two facts are solved together:
α₁ = α₂ + 1 and α₂ = 2α₁ − 4 have exactly one answer, so the program prints `3` and `2`.
Nothing runs backwards. Printing an unknown just waits until it is known.

The lighthouse in the picture (`examples/space/lighthouse.y3`) promises how bright it
will be before the stair is climbed:

```
⟦ 일층
    빛은 다음 점등 때의 합이다.  끝이다.  ·  ·
    빛을 말한다.  합을 말한다.  ·  ·
    합은 0이다.  이때가 점등이다.  ·  ·
    수는 0이다.  북쪽을 본다.  ·  ·
    여기가 처음이다.  ·  ·  ·
    동쪽을 본다.  수에 1을 더한다.  제곱은 수 곱하기 수이다.  위층으로 간다.
⟧
```

Its first sentence says *the light is the sum at the next lighting*, so it can print the
total before the loop has computed it. Two more floors hold the stair. It prints `30`
(1² + 2² + 3² + 4²) before the first lap and `30` again when the lamp is lit. In the IDE
the vermilion ribbon is that promise, running from the moment it comes true back to the
sentence that relied on it.

When the facts contradict each other, Y3 says so instead of guessing
(`examples/verse/paradox.y3`):

```console
$ y3 run examples/verse/paradox.y3
?
진단: 역설 (PARADOX) · 4보 · (0,3,0): [수를 전으로 보낸다.] cannot hold: β1 = β1 + 1 has no solution
```

## What it does

| | |
|---|---|
| **Space** | `⟦ … ⟧` is a floor: each line a row, each sentence a cell, `·` an empty cell. Floors stack, so every sentence has coordinates (x, y, z). The pointer turns (`동쪽을 본다`, *face east*), climbs (`위층으로 간다`, *go upstairs*) and loops back to named points (`여기가 처음이다`, *here is the beginning*). |
| **Time** | Say what a value was (`였다`), will be (`일 것이다`), or will be the next time something happens (`다음 X 때의`); send a value back to an earlier step. Y3 solves these exactly: linear equations over integers and text, no guessing. |
| **Honest endings** | A run ends normally (`HALT`) or says why it couldn't: the facts contradict (`PARADOX`), they leave an answer open (`AMBIGUOUS`), a decision needed something still unknown (`UNRESOLVED`), the pointer walked off the building (`VOID`), it ran too long (`STEP_LIMIT`), or a runtime error (`FAULT`). |
| **A normal language underneath** | Types are inferred, so you never write them. Integer overflow is an error. Records, tagged unions, arrays, functions (callable floors), modules and a standard library: `크기는 수학 절댓값: 값` (*size is math.abs of value*). Unusual control flow, ordinary values. |
| **Fast and portable** | Programs run on a bytecode VM by default, or compile to WebAssembly. They can call C code compiled to WebAssembly, and a run can be recorded and replayed exactly. |
| **The IDE** | The source next to a 3D view of the building. The roof of each cube shows its operation as mathematics; the sides show its values as the run plays. Pull floors apart, look at one floor, or cut through. Drag a cube and its sentence moves in the source; edit the source and the building follows. Light and dark themes. |

## How it works

```mermaid
flowchart LR
  doc[".y3 file"] --> check["parse and check<br/>sentences · types · tense"]
  check --> run["run<br/>the pointer walks · time is solved"]
  run --> out["output and how it ended"]
  check --> ide["the IDE<br/>the building, in 3D"]
  run --> ide
  ide -->|"edits"| doc
```

The language is a single OCaml implementation (`engine/`) behind the `y3` command. The IDE
is Rust (`desktop/`) and loads that same engine as a library, so it never has its own idea
of what a program means. Details: [architecture](docs/architecture.md).

## Install

**Download** the latest [release](https://github.com/VectorSophie/y3/releases/latest):

| | |
|---|---|
| Windows 10 and 11 | `y3-<version>-windows-x64.zip`: the IDE and the `y3` command. Unzip and run; nothing to install. |
| Linux (x64) | `y3-<version>-linux-x64.tar.gz`: the `y3` command. Needs GMP (`libgmp10`), which nearly every distribution has. |
| macOS (Apple silicon) | `y3-<version>-macos-arm64.tar.gz`: the `y3` command. It isn't signed: run `xattr -d com.apple.quarantine y3 libgmp.10.dylib` once in the unzipped folder. |
| VS Code | `y3-<version>.vsix`: `code --install-extension y3-<version>.vsix` (needs the `y3` command). |

**With opam** (OCaml 5.4):

```sh
opam install y3
```

**From source:** `opam install . --deps-only`, then `dune build`; see
[development](docs/development.md).

Then:

```sh
y3 run examples/space/lighthouse.y3        # 30, 30
y3 trace examples/space/tower.y3           # every step and what it did
y3 check examples/space/lighthouse.y3      # check it without running it
y3-ide examples/space/lighthouse.y3        # Windows: open it as a building
```

The `y3` command also formats code, runs tests, compiles to bytecode or WebAssembly, and
records and replays runs ([toolchain](docs/toolchain.md)). In the IDE, `Space` plays the
run, `e` pulls the floors apart, `i` shows one floor, `s` cuts through, `t` switches theme,
and `F1` shows help ([the IDE](docs/ide.md)).

More programs in `examples/`: `space/` (a tower, twin towers, a helix, hailstone numbers, a
balance), `time/` (accounts and a market settled across a run, the thirteen children), `verse/`
(paradox, ouroboros, 오감도) and `ffi/` (calling C).

## Limits

- The IDE runs on Windows only. The `y3` command runs everywhere.
- Time is linear: Y3 can solve `a = 2·b + 1`, but two unknowns multiplied together stay
  `UNRESOLVED`, and when more than one answer fits, Y3 reports `AMBIGUOUS` rather than
  picking one. Branching on a value that is only known later isn't supported.
- Typing Korean through an input method hasn't been tested much in the IDE.

## Documentation

[Getting started](docs/getting-started.md) · [The language](docs/README.md#the-language) ·
[The toolchain](docs/toolchain.md) · [The IDE](docs/ide.md) ·
[Architecture](docs/architecture.md) · [Design](docs/design.md) ·
[Development](docs/development.md)

## Why 이상

Y3 is short for YI3ANG: 이상 (Yi Sang, 1910–1937), with a 3. He trained and worked as an
architect, then wrote poems that look like blueprints: digit grids, dotted diagrams,
mirrored text, unspaced lines. The 箱 of his pen name means *box*. Y3 takes him
literally: a program is a blueprint that runs. 「삼차각설계도」, his design for a
third-degree angle, imagined outrunning light to look back at the past; in Y3 the angle
beyond the three axes is time. The thirteen children of 「오감도」 run in
`examples/time/thirteen.y3`.

## License

MIT ([LICENSE](LICENSE)). The fonts in the IDE (STIX Two Math, Pretendard, Sarasa Mono K) are
under the SIL Open Font License, and the GMP library beside it under the LGPL. [Contributing](CONTRIBUTING.md) ·
[Security](SECURITY.md) · [Changelog](CHANGELOG.md)
