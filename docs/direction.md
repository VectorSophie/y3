# Y3 — direction after the revival (December 2026)

Working notes, not a milestone plan. They record what the implementation actually does
(checked by running it), what was tried in this pass, what the reference models teach,
and the decisions that belong to the project owner. Experimental work is marked as such;
nothing here overrides `v2-space-and-time.md` unless it says so.

## 1. Where the implementation stands

- **The core is sound.** Interpreter, bytecode VM and WASM backend agree on 1,700+ tests,
  including temporal causality.
- **The solver is already whole-system.** α = β + 1 and β = 2α − 4 were solvable before
  this pass; what blocked them was syntax. Relations took a single atom, so the system took
  seven sentences of three-address code.
- **Built but unused.** The temporal graph (`temporal/graph.ts`) recorded every symbol,
  constraint, retroactive fill and closed cycle, but nothing displayed it. The editor model's
  stable identities and source maps are not wired into any UI. The selective fixed point
  `처음의 수는 끝의 수였다` worked even though the docs called it "planned".
- **Real limits found by probing:**
  - Channels are keyed by noun name, so a derived value cannot be sent back without
    reassigning the original noun.
  - A callee cannot close its caller's channel.
  - A symbol times a known integer was UNRESOLVED in the runtime, contradicting §5.2 and
    §6.3. Fixed in this pass.
  - Literals default to `i64` while temporal values are `bigint`. Inference usually
    bridges this, but not through array literals.

## 2. Done in this pass (experimental)

| Change | Where | Check |
|---|---|---|
| Verse notation: sentences per line, `·` blank, `⟦ 이름` labels, `※` head lines, stanza breaks, `fmt -n verse\|cells` | `language/document-parser.ts`, `format/formatter.ts` | `tests/v2/verse.test.ts`: 300 random programs round-trip with identical cells and runs |
| Call cells canonically drop their optional full stop | `format/canonical.ts` | needed for the round trip |
| Spoken arithmetic in copula values (더하기 빼기 곱하기 나누기, now reserved words) | `language/sentence-parser.ts`, `semantics/elaborate.ts` | `tests/v2/spoken-arithmetic.test.ts`, all three engines |
| Symbol × known integer is linear | `temporal/terms.ts`, `runtime/core.ts` | the M7 test now pins the real boundary: × symbol and ÷ stay UNRESOLVED |
| Workbench: cells as cubes at their coordinates; band arrows; floor slicing; a timetable; in-place editing on one canvas | `web/workbench/` | `tests/v2/workbench-model.test.ts`, `tests/v2/workbench-pack.test.ts`; screenshots, and enter/edit driven through DOM events |

**How the workbench maps the program to form** (branch `workbench-composition`; the
stanza-tile stack is in `aa83dfe`, the 2:1 carriage massing and editor shell in `a203e49`;
the target images are `reference/*.png`).
- *Cell → cube*, at its own column (east), row (south) and floor (up) (`massing.ts`): the
  code's shape is the building's. Lit tops, dark sides, light edges; at a distance the
  roofs carry stroke marks, close up the sentence. A blank cell (`·`) is a dot on its
  floor; VOID, no cell, is absent. Execution coordinates are never moved.
- *Callables* are set into the composition, not lined up: each is placed, deterministically,
  in the free position nearest its first caller that does not float or cover a lit roof.
- *Arrows are bands* (`bands.ts`): extruded strips with a top, dark side faces, sharp
  folds and a prism head, built as one BufferGeometry. Time is a wide vermilion band that
  rises above the building from the stating cell to the settled one (dashed when open,
  fractured for a paradox, ringed when self-caused); execution is a narrower subdued
  blue band (chevrons on roofs, stair folds between floors, over-routes for jumps).
- *One canvas* (`canvas-workspace.png`): the structure fills the window; the source is a
  card on the left, the same document as text; the run is a tick rule along the foot with
  the vermilion playhead and the threads. Files and commands are in a palette (Ctrl+P);
  the timetable and symbols are cards (T, palette). Floors can be sliced from the right.
- *Programs written for space*: `examples/v2/space/` (twin towers with a bridge, Collatz
  with its odd branch upstairs, a helix of squares).
- Checked with real input (DevTools Protocol): orbit, zoom, pan, click-select (text
  follows), double-click edit and rerun, undo, slice, palette.

**Faces and notation** (`ceefef1`, `82eb1ab`).
- *Type*: STIX Two Math through MathJax 4 (outlines, no math font file), Sarasa Mono K for
  source, Pretendard for UI and Korean inside formulas; all bundled with their OFL texts in
  `web/fonts/`.
- *Representation and rendering are separate*: `notation.ts` turns HIR statements, runtime
  effects and the temporal store into TeX; `typeset.ts` turns TeX into a display list of
  paths, rects and Korean runs in em units. The three.js faces, the inspector's SVG and the
  native viewer below all paint the same list.
- *Faces*: roof, side A (the run's values at the selected step) and side B (p, k). Each face
  is measured, centred with padding and clipped. When a form does not fit at the face's
  common size, the face falls back to a shorter form rather than shrinking. Semantic zoom
  runs glyph → compact → expanded → sentence.
- *Inspector*: shows the solver's actual system for the selected cell, for example
  `[[1,1],[3,−5]]·(α₁,α₂) = (16,0) ∴ (10,6), |S| = 1` in `space/balance.y3`.
  `S = ∅` and `|S| > 1` are kept distinct from UNRESOLVED and SELF_CAUSED.
- *Layout*: three arrangements (글 / 짜임 / 공간, Ctrl+1/2/3) share one canvas.

**Desktop host** (experiments in `C:\Workspace\y3-desktop`, its own git repo; nothing in
this repo depends on it). The TypeScript core stays as it is. `bridge/bridge.ts` serves it
as a stdio process: one JSON source in, one scene out (cubes, band triangles, typeset
display lists, line and column).

| Host | What ran | Editing (Korean IME, undo) | Whole process tree, balance.y3 | Notes |
|---|---|---|---|---|
| GPUI (gpui-kit 0.13, gpui 0.3) `y3-space` | gpui-kit code editor beside a viewport painted with GPUI paths: cubes, bands, STIX outlines, Pretendard runs; orbit, pan, zoom levels, picking moves the caret, edits rerun | yes (composition through the 2-beolsik IME; undo is one composition step at a time) | 214 MB (app 133 + bridge 71); 29.8 MB exe including fonts | needs Rust ≥ 1.100 (gpui-macros); painter-sorted polygons, no depth buffer; Apache-2.0 |
| RSCode 1.150 (VS Code on GPUI, extensions on Bun) | `y3-vscode` custom editor, unchanged | yes, the native editor | 780 MB, of which 393 MB is six WebView2 processes | webviews are WebView2, so the view itself gains nothing from the native shell; restores layouts aggressively; Apache-2.0 |
| VSCodium 1.143 | the same extension | yes | about 1.2–1.3 GB | reference behaviour; MIT |
| Floem (Lapce's toolkit), `syntax-editor` example | built and run, not ported | yes; undo removes the composed word in one step | 290 MB (debug) | MIT; renders with wgpu (vello/vger) on Windows, Linux and macOS, and exports its wgpu device publicly, so a 3-D pass sharing it is plausible (untested) |

- **Verdict.** RSCode's advantage is the shell's memory and start-up. A Y3 view inside it is
  still a browser.
- **The GPUI route** is the only one where the building is drawn natively. It already edits,
  picks and reruns on real runtime data.
- **What it lacks:**
  - depth-buffered 3-D (the polygons are sorted, not depth-tested);
  - texture-mapped faces (it paints only roof inscriptions);
  - the web workbench's routing.

  On a wgpu surface inside GPUI: gpui 0.3 composites external surfaces only on macOS
  (`CVPixelBuffer`). On Windows the options are:
  - render offscreen with wgpu and paint the result as a `RenderImage` each frame, which
    copies every frame through the CPU;
  - build on one of the `gpui-wgpu` forks, which replace GPUI's own renderer.
- **Floem** is the alternative to watch if GPUI's surface story stays macOS-only.
- **Qt** (LGPL-3 or commercial, C++, with Qt Quick 3D) was not tried. It would be the
  heaviest change of toolchain.

A skeletal-serpent rendering of the run was explored and shelved (December 2026); its code
is kept in `web/workbench/creature.ts` and `art/blender/` (the latter targets the old
slab layout).

## 3. What the reference models say about Y3

- **Esterel (Berry, constructive semantics).** A program is *logically correct* when
  exactly one coherent status exists. That is exactly Y3's HALT / PARADOX / AMBIGUOUS.
  Esterel then rejects logically correct programs that are not *constructive*, i.e.
  self-justifying (`present S then emit S`). Y3 takes the other branch: it accepts
  self-justification when the equations leave exactly one value (β = 2β), and labels it
  SELF_CAUSED. Y3's provenance marks (caused / 소급 / 자기원인) are a graded form of
  Esterel's constructive/logical distinction. That is the clearest statement of Y3's
  position.
- **Lustre / Lucid.**
  - `->` and `fby` correspond to `처음의`.
  - `pre` (the previous instant) has no Y3 counterpart yet. `이전의 N` would be the
    historical reference.
  - Lustre's causality analysis rejects instantaneous loops. Modelica solves the same
    algebraic loops by tearing. Y3 sits on Modelica's side, and its loops are deliberate.
- **Haskell's Tardis monad and circular programs.** `다음에서 온다` / `전으로 보낸다` are
  `getFuture` / `sendPast`. Laziness lets Haskell use a value before computing it, but a
  strict cycle (`x = 2 * x`) diverges. Y3 solves it instead. Tested: one pass printing each
  element's "sum of all others", with the total arriving from the future.
- **Oz.** `미정` is an unbound dataflow variable. In Oz a thread *suspends* on one. Y3 has a
  single pointer, so it stops UNRESOLVED. With several pointers (the 13인의아해 idea), an
  UNRESOLVED branch could become *wait* instead. That gives deterministic dataflow
  concurrency, with deadlock as 미결.
- **Constraint logic programming.** Y3 is CLP over linear integer equalities, with no
  search. CLP's delayed goals suggest the honest extension for nonlinear terms: keep α·β
  suspended until one factor is known. If it never becomes linear, report it unchecked;
  never guess.
- **Closed timelike curves.** Deutsch's model always has a fixed point but may need a
  mixture; Lloyd's post-selection gives paradoxes probability zero. Aaronson–Watrous show
  that general CTC fixed points have exactly the power of PSPACE. Y3 restricts time to
  affine maps, whose fixed points Hermite normal form finds in polynomial time. That is the
  computational content of "time solves straight lines". It is also why AMBIGUOUS must not
  choose: choosing is Deutsch's mixture, or Novikov selection.
- **아희 (Aheui).** Meaning comes from the script itself:
  - the initial consonant is the operation;
  - the vowel's stroke points the way the cursor moves;
  - the final consonant's stroke count is the number;
  - failure is spatial: an underflowing stack reverses the cursor.

  Y3 works at the sentence level and should take its meaning the same way, from grammar
  rather than translated keywords. Particles are roles, endings are kinds, and spoken
  arithmetic uses the words Korean already uses to read equations aloud. Aheui's
  "failure is direction" matches the 삼차각설계도 idea that a box returns by an exit face.

## 4. Decisions for the owner

Recommendations first; none of these is implemented beyond what §2 lists.

1. **Make verse the notation of examples and docs?** Recommended. Keep `[ ]` cells as an
   equal notation forever; `fmt` preserves each plane's notation.
2. **Spoken arithmetic in the present tense too** (`합은 가 더하기 나이다.`)? It is allowed
   now. Recommended: keep it. Values stay named, so the "no anonymous data" rule holds, and
   verbs stay for actions.
3. **Named temporal points.** `[여기를 갑이라 한다.]` with `갑의 N` reading N at that point,
   past or future. A channel becomes "read N at a later named point", which unifies
   channels, anchors and fixed points and gives cross-scope channels a name to travel by.
   This is the most consequential proposal.
4. **`이전의 N`.** The previous iteration's value (Lustre's `pre`).
5. **Temporal assertions with inequalities.** `[가는 0보다 컸다.]` is checked once its
   symbols are determined, and reported unverified otherwise. No search.
6. **Delayed nonlinear constraints**, as in CLP.
7. **Pointers as dataflow threads** (13인의아해). A radical step: it changes what UNRESOLVED
   means.
8. **Future-dependent branching** stays experimental. If built, keep both histories,
   continue only when exactly one is consistent, and otherwise end AMBIGUOUS or PARADOX.

## 5. Known gaps

- **Workbench.**
  - Vertical vermilion runs twist where they attach to a west face.
  - Four or more threads crowd above a small building.
  - Timetable and timeline labels are not typeset yet.
  - Stanza packing is not offered as a reading projection yet.
- **Desktop.** The host is open (Q3 unresolved). The GPUI viewer's bands are simple
  over-routes, not the web workbench's routed bands.
- **No original RO or OCPRI material was found in the repository.** Identity work so far
  covers ancestry naming, frame ids and visit counts. The owner's material should inform
  the next step rather than invented definitions.
