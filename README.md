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
  <img src="https://img.shields.io/badge/status-experimental-orange" alt="status: experimental">
  <img src="https://img.shields.io/badge/platforms-OCaml%205.4%20%C2%B7%20IDE%3A%20Windows-informational" alt="platforms: the language with OCaml 5.4, the IDE on Windows">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="license: MIT"></a>
</p>

<p align="center">
  <a href="docs/getting-started.md">Getting started</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="docs/spec/space-and-time.md">The language</a> ·
  <a href="docs/ide.md">The IDE</a> ·
  <a href="docs/architecture.md">Architecture</a> ·
  <a href="docs/design.md">Design</a>
</p>

<p align="center">
  <img src="docs/images/lighthouse.png" width="760" alt="The lighthouse program as the IDE draws it: three floors of cubes with their operations typeset on them, the stair in blue and the promise of the first sentence in vermilion">
</p>

Every sentence is a cell, every plane of cells a floor. A pointer walks through the floors
and runs the sentences it reaches in the **present tense**. Sentences in the **past or
future tense** do not run: they are equations over values that may not be known yet, and
the run is solved as a whole, so a later sentence can decide what an earlier one printed.

## Try it

Two statements, neither enough alone (`examples/verse/simultaneous.y3`):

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

The output of `y3 trace examples/verse/simultaneous.y3`, one line per
step with its position, heading and sentence:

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

`미정이다` makes a value unknown, and the past tense `였다` states what it was. The two
statements are solved together: α₁ = α₂ + 1 and α₂ = 2α₁ − 4 leave exactly one answer.
No sentence runs backwards; the constraints fix values the run already carried as symbols.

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

Two more floors hold the stair. It prints `30` before the first lap and `30` again when
the lamp is lit: 1² + 2² + 3² + 4². In the IDE the vermilion ribbon is that promise,
running from the moment it comes true back to the sentence that relied on it.

A contradiction is reported, not guessed around (`examples/verse/paradox.y3`):

```console
$ y3 run examples/verse/paradox.y3
?
진단: 역설 (PARADOX) · 4보 · (0,3,0): [수를 전으로 보낸다.] cannot hold: β1 = β1 + 1 has no solution
```

## What it does

| | |
|---|---|
| **Space** | `⟦ … ⟧` is a plane: each line a row, each sentence a cell, `·` an empty cell. Planes stack into floors, so a program has coordinates (x, y, z). The pointer turns (`동쪽을 본다`), climbs (`위층으로 간다`) and loops through named points (`여기가 처음이다`, `끝은 처음이다`). |
| **Time** | `미정이다` (unknown), `였다` (was), `일 것이다` (will be), `다음 X 때의` (its value at the next moment X), channels that send a value to an earlier step, and fixed points across iterations. Exact solutions over integers and text: linear equalities, no search. |
| **Outcomes** | A run ends in `HALT`, or says why it could not: `PARADOX` (the constraints contradict), `AMBIGUOUS` (they leave the output open), `UNRESOLVED` (a branch needed an unknown), `VOID` (it stepped where there is no cell), `STEP_LIMIT` or `FAULT`. |
| **An ordinary core** | Static types inferred without annotations (`i64` by default, checked arithmetic), records and sums with exhaustive matches, callable planes, modules, and a standard library called with a colon: `크기는 수학 절댓값: 값`. Weird control flow, boring values. |
| **Engines** | A reference interpreter, a bytecode VM and a WebAssembly backend, kept equal by differential tests. Foreign code through the wasm32 C ABI, capabilities, and deterministic replay of recorded runs. |
| **Notation** | The building is a projection of the program, never a second source. Roofs carry the operation as typeset mathematics; sides carry the values at the playhead, coordinates, moments and the constraints a cell took part in. Blue ribbons are execution, vermilion ribbons are time. |
| **The IDE** | The source beside a depth-tested 3D viewport. Floors can be exploded, isolated or sectioned without changing a coordinate. Drag a cube and its sentence moves in the source; type in the source and the building follows; undo restores both. An inspector shows what a cell did and the equations it took part in; a timeline plays the run. Porcelain (light) and Abyss (dark). |

Current: everything above. The language and its command are built and tested with OCaml 5.4;
the IDE runs on Windows. Experimental: verse notation, spoken arithmetic (`더하기`, `곱하기`)
and the routing of ribbons. See [Limits](#limits).

## How it works

```mermaid
flowchart LR
  doc[".y3 document"] --> parse["parse<br/>planes · sentences"]
  parse --> hir["typed IR<br/>types · tense · names"]
  hir --> engines["interpreter · VM · WebAssembly"]
  engines --> core["runtime core<br/>spatial machine · temporal solver · effects"]
  core --> run["outcome and trace"]
  hir --> view["view<br/>mathematics · executions · relations"]
  run --> view
  view --> scene["scene<br/>massing · routes · typesetting"]
  scene --> ide["IDE<br/>GPUI · wgpu"]
  editor["editor model<br/>identities · edits · undo"] --> doc
  ide --> editor
```

The language is one OCaml implementation (`engine/`). Its three engines share one runtime
core, so space, time and effects mean the same on each. The IDE is Rust (`desktop/`) and
loads the engine as a library: the engine says what each cell is and did, the scene library
turns that into a building, and an edit made in the building goes back as a command the
engine checks. Nothing outside the engine knows the language. Details:
[architecture](docs/architecture.md).

## Install and run

With [opam](https://opam.ocaml.org) and OCaml 5.4:

```sh
opam install .                             # the y3 command, into the current switch
y3 run examples/space/lighthouse.y3        # 30, 30
y3 trace examples/space/tower.y3           # every step and its effects
y3 check examples/space/lighthouse.y3      # structure, sentences, types
```

The `y3` command also formats, builds bytecode or WebAssembly, runs the tests written in
a program's manifest, records and replays runs, and prints the typed IR, CFG and MIR
([toolchain](docs/toolchain.md)).

**The IDE** (Windows 10 and 11). `desktop/package.ps1` builds it, with the command, into a
folder that runs on its own ([development](docs/development.md)):

```sh
y3-ide examples/space/lighthouse.y3
```

`Space` plays the run · `e` explode · `i` isolate a floor · `s` section · `t` theme · drag a
cube to move its sentence · `Ctrl+S` save · `F1` about. The guide is [docs/ide.md](docs/ide.md).

**VS Code (experimental):** `desktop/vscode`, the language without the building, from the same command.

More programs in `examples/`: `space/` (tower, twin towers, helix, hailstone, balance),
`time/` (settlements and a market solved across a run, the thirteen children), `verse/`
(paradox, ouroboros, 오감도) and `ffi/`.

## Limits

- The IDE is Windows only: its viewport is a DirectComposition visual. The engine library and
  the renderer are portable; another platform needs its own surface.
- Typing Korean through an input method is not yet tested systematically in the IDE.
- Repeated relations through time are drawn as one ribbon, without their count.
- Time is linear: a product of two unknowns stays `UNRESOLVED`, and an ambiguous system
  is reported, never chosen. Future-dependent branching is not built.
- The language is before 1.0: the notation and the standard library may still change.

## Documentation

[Getting started](docs/getting-started.md) · [The language](docs/README.md#the-language) ·
[The toolchain](docs/toolchain.md) · [The IDE](docs/ide.md) ·
[Architecture](docs/architecture.md) · [Internals](docs/README.md#internals) ·
[Design](docs/design.md) · [Development](docs/development.md) · [History](docs/README.md#history)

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
