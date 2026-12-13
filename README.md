# YI3ANG (Y3) v1

Y3 is a strict 3D spatial execution language. Source is authored as **one non-empty line = one cell**. Execution is a pointer moving in 3D `(x,y,z)` with direction `(dx,dy,dz)`.

## v2 (in progress)

v2 is being built milestone by milestone from `docs/v2-space-and-time.md`. **M0** (the
document model) is done: a `.y3` file is one plain-text space made of Y2 planes.

```
⟦
    값은 3이다.
    값이 2이면 위층으로 간다.
    끝이다.
⟧

    ⟦ detour ⟧

※

detour
⟦
    ·
    "둘"을 말한다.
⟧
```

- `⟦ … ⟧` is a plane; plane order is `z`, rows are `y`, cells are `x`.
- Each line is a row and each sentence a cell: a sentence's own full stop ends the cell,
  so a row of several cells reads as several sentences. `·` is a blank cell. Planes
  must be rectangular.
- `⟦ 이름 ⟧` places a named plane from the `※` section; it means exactly the same as
  writing the plane inline.
- Indentation and gaps are projection only; the parser never reads them.
- The earlier cell notation (`[값은 3이다.]`, `[ ]`, `:이름:`) is still read, and may be
  mixed plane by plane. `y3 fmt` keeps each plane's notation; `y3 fmt -n verse` or
  `-n cells` converts one way or the other without changing a cell.

```bash
y3 check program.y3                      # structure, manifest, and sentences
y3 fmt program.y3 [--projection flat|perspective|strong] [--write | --check]
y3 unpack program.y3                     # → program/{META-INF,space,planes}
y3 pack program/                         # → program.y3
```

**M1** added the spatial machine (`src/runtime/`): 24 cube orientations, turns, relative
steps, floor transitions, and the start pose and step limit from the manifest.

**M2** makes present tense execute. v2 programs run, with `bigint` values held in
named nouns, arithmetic, output, movement, conditionals and anchor-based loops
(`docs/v2-present-tense.md` lists the exact sentence set):

```
⟦
    값은 3이다.
    여기가 처음이다.
    값을 말한다.
    값에서 1을 뺀다.
    값이 0이 아니면 끝은 처음이다.
    끝이다.
⟧
```

```bash
y3 run countdown.y3      # 3, 2, 1
y3 trace countdown.y3    # every executed cell and its effects
```

**M3** adds the temporal core: past and future tense constrain instead of executing
(`docs/v2-temporal-core.md`). A later statement can determine an earlier unknown:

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

This prints `3`: α + 1 = 4 at step 5 determines the α printed at step 4. When the
constraints have no solution the run ends in `PARADOX`; when they leave the output open,
`AMBIGUOUS`; and a condition that needs an open value is `UNRESOLVED`.

**M4** lets time loop (`docs/v2-temporal-cycles.md`): channels carry a value from later
to earlier, `처음은 끝이었다` makes an iteration a fixed point, and `처음의`/`끝의` read a
name at the start or end of an iteration. A value can cause itself:

```
⟦
    수가 다음에서 온다.
    수에 수를 더한다.
    수를 말한다.
    수를 전으로 보낸다.
    끝이다.
⟧
```

This prints `0`: the only number that survives being doubled on its way back to its own
past (β = 2β). With nothing to pin it the same loop is `AMBIGUOUS` (β = β), and with
`+ 1` on the way it is a `PARADOX` (β = β + 1).

**M5** adds a typed semantic core (`docs/v2-typed-core.md`). Sentences become a typed,
language-neutral IR before anything runs, and the runtime executes only that IR. Types
are `Int`, `Text`, `Bool` (`참`, `거짓`) and `Unit`, plus `Option`/`Result` at the IR
level, and are inferred locally with no annotations and no implicit conversions. Explicit
calls use a colon:

```
⟦
    값은 -7이다.
    크기는 수학 절댓값: 값
    표준 줄출력: 크기
    끝이다.
⟧
```

`y3 check` refuses a mistyped program before it runs. `y3 ir` prints the typed IR, with
the cell each statement came from.

**M6** adds the ordinary language around the spatial and temporal core
(`docs/v2-language-core.md`):
- callable planes, each call running in a frame that restores the caller's pose;
- several return values;
- records, sums and exhaustive matches;
- `Option`/`Result` for ordinary errors;
- arrays and slices;
- modules imported by alias.

```
⟦
    합은 누적: 3
    합을 말한다.
    끝이다.
⟧

※

누적 (수: i64) → i64
⟦
    수가 0이면 0을 돌려준다.
    작은것은 수이다.
    작은것에서 1을 뺀다.
    나머지는 누적: 작은것
    나머지에 수를 더한다.
    나머지를 돌려준다.
⟧
```

This prints `6`. A symbol can pass through a call still unknown and be determined after
the call returns: temporal identity is not tied to a frame.

**M7** makes values conventional and explicit (`docs/v2-runtime-model.md`,
`docs/v2-standard-library.md`):
- `i8`…`i128`, `u8`…`u128`, `bigint`, `f32`, `f64`, with `i64` as the default
  integer type;
- checked arithmetic: overflow is a `FAULT`, never a wrap;
- no implicit conversions;
- ordering comparisons on the spatial branch (`[i가 5보다 작으면 끝은 처음이다.]`);
- Unicode `Text` and `Rune`;
- records built by field name;
- value-semantics collections (`List`, `Map`, `Set`);
- a standard library for io, text, math, files and clocks, with ordinary errors as
  `Result` values.

Temporal values are `bigint` or `Text`, the integers the solver actually reasons about.

**M8** adds a compiler boundary under the language (`docs/v2-compiler-pipeline.md`,
`docs/v2-bytecode.md`, `docs/v2-toolchain.md`). Typed HIR is compiled into a spatial
CFG over full 3D poses, then into MIR and versioned bytecode, which a VM runs on the same
runtime core as the reference interpreter:

```
y3 check · fmt · build · run [--engine vm|hir] · trace · test · doc · lock · ir · cfg · mir · bytecode
```

**M9** opens the systems boundary (`docs/v2-systems-boundary.md`): C ABI foreign
functions over sandboxed wasm32 libraries, declared with `외부` (`docs/v2-ffi.md`); a
WebAssembly backend that compiles bytecode and imports the runtime core
(`docs/v2-wasm.md`); host capabilities, structured effect events and deterministic replay
(`docs/v2-replay.md`). It made bytecode `Y3BC 2`.

```
y3 build program.y3 --target wasm · y3 run program.wasm · y3 run program.y3 --record run.y3r · --replay run.y3r
```

**M10** adds the editor model (`docs/v2-editor-model.md`): stable ids for documents,
modules, planes, cells and statements; structural edits as transactions; exact undo and
redo; raw-text reconciliation; links from source to cells, typed HIR, MIR and runtime
events (`docs/v2-source-mapping.md`); and semantic services: definition, references,
rename, hover, completion and semantic tokens (`docs/v2-lsp-services.md`). Bytecode is now
`Y3BC 3`.


```
⟦
    이름은 표준 줄읽기:
    글은 이름에 따라: Some(n) → n, None → "아무개"
    인사는 표준 형식: "안녕, {}!", 글
    인사를 말한다.
    끝이다.
⟧
```

**Experimental (the revival, December 2026)** — see `docs/direction.md` for the research
behind these and the decisions still open:

- **Verse notation** is now the default way programs are written (above). `⟦ 이름` labels
  a floor, and in `※` a head line `이름 (수: i64) → i64` precedes `⟦`. Blank lines are
  stanza breaks, kept by `fmt`.
- **Spoken arithmetic** in copula values: `알파는 베타 더하기 1이었다.`,
  `베타는 알파 곱하기 2 빼기 4였다.` (곱하기/나누기 before 더하기/빼기). A symbol times a
  known integer is now linear, as §5.2 of the design always said.
- **The workbench** (`npm run dev`): each module a building, each plane a slab, temporal
  relations as arcs between cells; double-click a plane to enter it and click a
  sentence to rewrite it where it stands. `?v1` opens the old IDE.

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

Neither statement determines its value alone; together they print `3` and `2`.
Examples are in `examples/v2/verse/`.

`run` and `trace` choose v1 or v2 from the file: v2 documents contain planes. The
sections below describe v1, whose examples are in `examples/v1/`; v2 examples are in
`examples/v2/`.

## Why this format (v1)

The visible cell delimiter was removed to keep a literary appearance, but parser determinism is preserved by these hard rules:

- one line = one cell
- no line splitting
- no inferred columns
- no indentation semantics
- no NLP/fuzzy grammar

This gives a readable source form while keeping machine behavior strict and deterministic.

## v1 additions (TC-focused + identity)

- Turing-completeness oriented memory model:
  - sparse unbounded memory pointer (`칸` instructions)
  - zero-conditional memory branch (`칸 값이 0이면 ...`)
  - input queue instruction (`입력은 값이다`)
- 3D identity features:
  - relative direction rotations (`방향을 ... 회전한다`)
  - absolute portal jumps (`이동은 (x,y,z)로`)
- semantic/source features:
  - semantic layer labels (`@layer 0 [control]`)
  - strict macro expansion (`@macro NAME=...`, `@use NAME`)

## Quick start

```bash
npm install
npm test
```

Run CLI examples:

```bash
npm run validate -- examples/v1/minimal.y3
npm run run -- examples/v1/minimal.y3
npm run trace -- examples/v1/minimal.y3
```

Or link as a command:

```bash
npm link
y3 run examples/v1/branch-true.y3
```

Publish-ready packaging check:

```bash
npm run build:package
npm pack --dry-run
```

After publishing, global usage is:

```bash
npm install -g y3
y3 validate ./program.y3
```

## Commands

- `y3 validate file.y3`
- `y3 run file.y3 [--input "1 2 3"] [--max-steps 50000]`
- `y3 trace file.y3 [--input "1,2,3"] [--max-steps 50000]`

Trace entries include:

```text
step=3
pos=(0,2,0)
dir=(0,1,0)
cell="값을 더한다"
stack=[8]
mem=(0:0)
output=""
```

## Web IDE

Start development server:

```bash
npm run dev
```

The IDE includes:

- Monaco editor
- 3D grid rendering by layer (Z-separated)
- pointer highlight and movement trail
- animated stepping
- runtime state panel (position, direction, stack, output, step)

## Documentation

- `docs/architecture.md`
- `docs/language-spec-v0.md`
- `docs/language-spec-v1.md`
- `docs/language-spec-v2.md`
- `docs/turing-completeness.md`
- `docs/visualization.md`
- `docs/roadmap.md`
- `docs/design-review-v2.md` (review of v1 + first v2 proposal)
- `docs/v2-samchagak.md` (삼차각설계도: Yi Sang–based v2 concept)
- `docs/v2-space-and-time.md` (accepted v2 design: container, planes, orientation, tense-as-constraint)
- `docs/v2-present-tense.md` (the M2 sentence set)
- `docs/v2-temporal-core.md` (M3: 미정, 였다, 일 것이다; the solver model)
- `docs/v2-temporal-cycles.md` (M4: channels, fixed points, time anchors, self-caused values)
- `docs/v2-typed-core.md` (M5: types, the typed IR, semantic versions, ADTs, colon calls)
