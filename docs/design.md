# Design

The decisions that shape Y3, each with what it rests on; the experimental additions not
yet settled; the proposals still open; and the limits found by probing the language.
The specifications are in [`spec/`](spec/); where Y3 sits among related languages is in
[research](research/reference-models.md).

## Decisions

| Decision | In short | Record |
|---|---|---|
| Present tense executes, past and future constrain | A pointer runs present-tense sentences; past and future tense are equations solved across the whole run. The rest of the language follows from this rule. | [space and time](spec/space-and-time.md) |
| A program is one text document with hard edges | `.y3` holds every plane; a blank cell exists, VOID does not; rows never wrap. | [space and time](spec/space-and-time.md), D1–D2 |
| One implementation, in TypeScript | One parser and one semantic model; integers are `bigint`; a small hand-written solver, no SMT. Frontends in other languages ask it, never re-implement it. | [space and time](spec/space-and-time.md), D6 |
| Time solves straight lines | Linear equalities over integers and text, solved exactly, no search. An open system is `AMBIGUOUS` and is never chosen; choosing would be a Novikov selection. | [temporal core](spec/temporal-core.md), [cycles](spec/temporal-cycles.md) |
| Weird control flow, boring values | Value semantics, checked fixed-width arithmetic (`i64` by default), no null. | [runtime model](spec/runtime-model.md) |
| Three engines, one core | The interpreter is the reference; the VM and WebAssembly backend must agree with it on every fixture and on generated programs. | [compiler pipeline](internals/compiler-pipeline.md) |
| A controlled way out | Foreign code is WebAssembly with no imports; every effect passes one gate with capabilities; runs can be recorded and replayed. | [systems boundary](spec/systems-boundary.md) |
| The building is a projection | Floors can be exploded, isolated or sectioned; nothing displayed changes an executable coordinate. Spatial edits are editor-model commands on the source. | [editor model](internals/editor-model.md), [notation](internals/notation.md) |
| GPUI for the native IDE | Measured against Floem, VSCodium and RSCode on the same bridge and renderer (below). | this page |

### The native IDE: GPUI

Decided 2026-12-15. `desktop/scene` (y3-scene) builds the meshes and draws them with
wgpu, MSAA and a depth buffer into whatever texture a host gives it. `desktop/ide`
(y3-ide) hosts it beside gpui-kit's editor through DirectComposition, with no per-frame
readback. The comparison that decided it (release builds, same bridge and scene,
process tree including the bridge):

| Host | Viewport | Memory | Notes |
|---|---|---|---|
| GPUI (gpui-kit, gpui-fast 0.1.22) | DComp visual under the window; HUD and input in GPUI's deferred layer above it | 320–390 MB | Apache-2.0. Text drawn onto the overlay's transparent pixels composites additively, so overlays need a plate. |
| Floem | pre-pass hook in vger's frame (a 28-line patch), window transparent | 440–490 MB | MIT. Needs the renderer patch to stay applied. |

RSCode and VSCodium (the extension in a webview) used 0.8–1.3 GB and were still a
browser view. The Floem host, the earlier GPUI viewer and the comparison tooling are on
the branch `archive/desktop-experiments`, with the Floem patch in
`patches/floem-vger-prepass.patch` and the steps to reproduce it in `y3-floem/README.md`.
The web workbench and the VS Code view remain secondary.

A skeletal-serpent rendering of the run was explored and shelved in December 2026; its
code and Blender scenes are on the branch `archive/serpent`.

## Experimental additions

Built and tested, not yet settled.

| Change | Where | Check |
|---|---|---|
| Verse notation: sentences per line, `·` blank, `⟦ 이름` labels, `※` head lines, stanza breaks, `fmt -n verse\|cells` | `language/document-parser.ts`, `format/formatter.ts` | `tests/v2/verse.test.ts`: 300 random programs round-trip with identical cells and runs |
| Call cells canonically drop their optional full stop | `format/canonical.ts` | needed for the round trip |
| Spoken arithmetic in copula values (더하기 빼기 곱하기 나누기, now reserved words) | `language/sentence-parser.ts`, `semantics/elaborate.ts` | `tests/v2/spoken-arithmetic.test.ts`, all three engines |
| A symbol times a known integer is linear | `temporal/terms.ts`, `runtime/core.ts` | the runtime-model test pins the boundary: × symbol and ÷ stay `UNRESOLVED` |
| The building in the workbench and the IDE: cubes, bands, floors, faces | `web/workbench/`, `desktop/` | `tests/v2/workbench-model.test.ts`, `tests/v2/workbench-pack.test.ts`; screenshots against `reference/` |

## Open proposals

Recommendations first; none of these is built beyond the table above.

1. **Verse as the notation of examples and docs.** Recommended. Keep `[ ]` cells as an
   equal notation; `fmt` preserves each plane's notation.
2. **Spoken arithmetic in the present tense too** (`합은 가 더하기 나이다.`). It is
   allowed now. Recommended: keep it. Values stay named, so the "no anonymous data" rule
   holds, and verbs stay for actions.
3. **Named temporal points.** `[여기를 갑이라 한다.]` with `갑의 N` reading N at that point,
   past or future. A channel becomes "read N at a later named point", which unifies
   channels, anchors and fixed points and gives cross-scope channels a name to travel by.
   The most consequential proposal.
4. **`이전의 N`.** The previous iteration's value (Lustre's `pre`).
5. **Temporal assertions with inequalities.** `[가는 0보다 컸다.]`, checked once its
   symbols are determined and reported unverified otherwise. No search.
6. **Delayed nonlinear constraints**, as in constraint logic programming: keep α·β
   suspended until one factor is known.
7. **Pointers as dataflow threads** (13인의아해). A radical step: it changes what
   `UNRESOLVED` means, from a stop to a wait.
8. **Future-dependent branching** stays experimental. If built, keep both histories,
   continue only when exactly one is consistent, and otherwise end `AMBIGUOUS` or
   `PARADOX`.
9. **Identity across calls and visits.** So far: ancestry naming, frame ids and visit
   counts. The RO and OCPRI references should inform the next step; no source material
   for them is in the repository yet.

## Limits found by probing

- Channels are keyed by noun name, so a derived value cannot be sent back without
  reassigning the original noun.
- A callee cannot close its caller's channel.
- Literals default to `i64` while temporal values are `bigint`. Inference usually bridges
  this, but not through array literals.
