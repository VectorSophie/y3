<p align="center">
  <img src="public/y3-icon.svg" width="88" alt="Y3">
</p>

<h1 align="center">Y3 · 이삼</h1>

<p align="center">A programming language written in Korean sentences and executed as a building.<br>
In space, Y3 moves. In time, Y3 states.</p>

<p align="center">
  <img src="reference/native-lighthouse-porcelain.png" width="720" alt="The lighthouse program in the native IDE: three floors, the stair in blue, and the promise of the first sentence in vermilion">
</p>

Every sentence is a cell, every plane of cells a floor. A pointer walks through the floors
and runs the sentences it reaches in the **present tense**. Sentences in the **past or
future tense** do not run: they are equations over values that may not be known yet, and
the run is solved as a whole, so a later sentence can decide what an earlier one printed.

## The language

```
⟦
    값은 미정이다.          value is undetermined
    원래는 값이다.          original is value
    값에 1을 더한다.        add 1 to value
    원래를 말한다.          say original
    값은 4였다.             value was 4
    끝이다.                 end
⟧
```

This prints `3`. `미정이다` makes a value unknown, the present tense carries it through
the program as a symbol, and the past tense `였다` states what it was at that point: α + 1 = 4.
No sentence runs backwards; the constraint fixes the value the earlier step already used.

- **Cells and floors.** `⟦ … ⟧` is a plane. Each line is a row; each sentence (ending in
  its own full stop) is a cell; `·` is an empty cell. Planes stack into floors, so a program
  has coordinates (x, y, z), and indentation is presentation only.
- **Movement.** The pointer has a heading: `동쪽을 본다` turns east, `위층으로 간다` climbs a
  floor, `아래를 본다` faces down through the floors. `여기가 처음이다` names a point and
  `끝은 처음이다` returns to it, conditionally with `…이면`.
- **Time.** `미정이다` (unknown), `였다` (was), `일 것이다` (will be), `다음 X 때의`
  (its value at the next moment X), channels that send a value to an earlier step, and
  fixed points across iterations. Solutions are exact, over integers and text.
- **Outcomes.** A run ends in `HALT`, or tells you why it could not: `PARADOX` (the
  constraints contradict), `AMBIGUOUS` (they leave the output open), `UNRESOLVED` (a
  branch needed an unknown), `STEP_LIMIT` or `FAULT`.
- **An ordinary core around it.** Static types inferred without annotations (`i64` by
  default, checked arithmetic), records and sums with exhaustive matches, callable planes
  in a `※` section, modules, and a standard library called with a colon:
  `크기는 수학 절댓값: 값`.

Two statements, neither enough alone (`examples/v2/verse/simultaneous.y3`):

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

prints `3` and `2`. The lighthouse in the picture (`examples/v2/space/lighthouse.y3`) says
how bright it will be before the stair is climbed:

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

with two more floors for the stair (see the file). It prints `30` before the first lap and
`30` again when the lamp is lit: 1² + 2² + 3² + 4². In the IDE the vermilion ribbon is that
promise, running from the moment it comes true back to the sentence that relied on it.

More in `examples/v2/`: `space/` (buildings: tower, helix, hailstone, balance), `time/`
(settlements and markets solved across a run), `verse/` (paradox, ouroboros).

## Seeing a program

The architecture is a projection of the program, never a second source:

- **Faces carry mathematics.** The roof of a cube is its operation; the sides show the
  instance at the playhead, its coordinates and heading, its moments in time and the
  constraints it took part in, and the context it ran in. Zoom changes how much is shown;
  orbiting shows different faces.
- **Ribbons.** Blue is execution between cells and floors; vermilion is time.
- **Floors** can be exploded, isolated or sectioned without changing a coordinate.
- **Editing both ways.** Drag a cube to move its sentence in the source; type in the
  source and the building follows. Undo restores both.
- **Two themes:** Porcelain (light, the default) and Abyss (dark).

## Running it

```bash
npm ci
npm test                                                  # the language test suite
npm run y3:dev -- run examples/v2/space/lighthouse.y3     # 30, 30
npm run y3:dev -- trace examples/v2/space/tower.y3        # every step and its effects
```

The `y3` command also checks, formats, builds bytecode or WebAssembly, and prints the
typed IR, CFG and MIR (`npm run y3:dev -- --help`; `docs/v2-toolchain.md`).

**Native IDE (Windows).** Needs Node and Rust; the toolchain is pinned.

```bash
npm run desktop
desktop/target/release/y3-ide examples/v2/space/lighthouse.y3
```

Keys in the viewport: `t` theme, `e` explode, `i` isolate a floor, `s` section,
`[` `]` playhead, `f` fit, `Delete` blank a cell, `F1` about. See `desktop/README.md`.

**Web workbench.** `npm run dev`, the same language and notation in the browser.
**VS Code.** `desktop/vscode` is a custom editor on the same runtime.

## Status

| Works now | Experimental or unfinished |
|---|---|
| The v2 language through milestone M10: space, time, types, modules, bytecode VM, WebAssembly, FFI, replay, editor model | Verse notation and spoken arithmetic (`더하기`, `곱하기`) are new defaults, still settling |
| `y3` CLI; web workbench | Native IDE is **Windows only** (its viewport uses DirectComposition) |
| Native IDE: editor, depth-tested viewport, face notation, floors, drag-to-edit, undo | Korean IME, high-DPI and frame times in the IDE are not yet measured |
| Abyss and Porcelain | Time ribbons route over buildings in arches; repeated visits (×n) are not drawn natively |
| | The VS Code view draws no ribbons and is not re-tested against the current bridge; future-dependent branching is not built |

Open questions and the reasoning behind the current design are in `docs/direction.md`.

## Repository

```
src/        the language: parser, typed IR, spatial runtime, temporal solver, compiler,
            VM and WebAssembly backends, editor model, CLI, web workbench (src/web)
desktop/    the native IDE: bridge (the TypeScript runtime over stdio), scene (wgpu
            renderer), ide (GPUI application), vscode (extension), fonts
examples/   v2 programs (v1 programs in examples/v1)
docs/       the language specification and design notes (docs/README.md)
reference/  the logo and the canonical images the IDE is measured against
tests/      the test suite
```

Y3 v1, the first language (one line per cell), still runs from the same CLI; its
documents are in `docs/v1/`.

## License

MIT. Fonts: Pretendard and Sarasa Mono K under the SIL Open Font License.
