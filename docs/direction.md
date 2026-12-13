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
| Workbench: the program as a compact layered object; stanza-aware packing; traces through ports; a timetable of the run; plane entry and in-place editing | `web/workbench/` | `tests/v2/workbench-model.test.ts`, `tests/v2/workbench-pack.test.ts`; screenshots, and enter/edit driven through DOM events |

**How the workbench maps the program to form** (branch `workbench-composition`).
- *Sentence → tile*, as tall as its wrapped text; a sentence that never ran is set
  fainter. A blank cell (`·`) is a hollow tile; VOID, no cell, is nothing.
- *Stanza → block.* Stanza breaks come from the parser (`InlinePlaneAst.breaks`, now
  exposed as `PlaneView.stanzas`, imported modules included). A linear verse plane's
  stanzas are set whole, in reading order, in balanced columns: the ordered linear
  partition (`pack.ts`), choosing the column count whose footprint is nearest 3:2. A plane
  without breaks stays one column; a spatial plane keeps its authored grid.
- *Plane → layer; module → stack.* The appendix (※) is the substrate and floors stand on
  it in their own order, so the top of the stack is the program's own volume; imports lie
  deepest. Display coordinates are a mapping (`rects[y][x]`, `cellOf`) used by picking,
  the cursor, the cell editor and the traces alike.
- *Three compositions*, behind `?lab=1`: **A** one tight stack, centred; **B** articulated:
  floors hold one corner, callables the other, each layer stepping a little further out
  so its edge shows (after SANAA's New Museum); **C** section: one stack per module and
  kind, shelved in order into a compact block. A spacing slider moves continuously from
  compact to exploded (KLayout's separate z scale). Entering a plane lifts the layers above
  it and dims the rest (KiCad's high-contrast mode); `[` `]` move between planes.
- *Time.* Each relation is a trace from its cell to a port on the stack's front face, up
  or down a riser, and into the other cell (a via, after TSV cross-sections), so no layer
  hides it. Identical routes merge with a count (thirteen: ×13). Solid when settled,
  dashed when left open, cut across the riser for a paradox, ringed when self-caused.
- *Timetable* (`시간표`, after Ibry's and Marey's train charts): time left to right,
  sentences as stations in reading order; each activation a train that waits level while
  its callee runs; calls as ties; relations in vermilion; held outputs as a wait.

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

- **Workbench.** In a tight stack, lower planes are reached by `[` `]`, the timetable or
  an exposed edge, not by clicking through the top layer. Stacks are shelved by a greedy
  order-preserving pass; ELK's `rectpacking` (order-preserving, aspect-targeted) is the
  candidate replacement, not yet installed. Distant-zoom bundling of different routes,
  per-sentence tile widths, and the choice between the three compositions are open.
- **No original RO or OCPRI material was found in the repository.** Identity work so far
  covers ancestry naming, frame ids and visit counts. The owner's material should inform
  the next step rather than invented definitions.
