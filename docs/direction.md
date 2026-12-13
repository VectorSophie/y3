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
| Workbench: cells as modules at their coordinates; angular execution and temporal routes; floor slicing; a timetable; in-place editing in an editor shell | `web/workbench/` | `tests/v2/workbench-model.test.ts`, `tests/v2/workbench-pack.test.ts`; screenshots, and enter/edit driven through DOM events |

**How the workbench maps the program to form** (branch `workbench-composition`; the
stanza-tile stack and its three compositions are in commit `aa83dfe`).
- *Cell → module*, at its own column (east), row (south) and floor (up), in Habitat 67's
  proportions (`massing.ts`): the code's shape is the building's. A blank cell (`·`) is an
  open frame; VOID, no cell, is absent. Callables stand west of their first caller's row.
- *Movement* on the west side: walks along the roofs, jumps back on lanes, stairs between
  floors, calls and returns across corridors. *Time* on a vermilion bus on the east side,
  from the stating cell back to the settled one: solid when settled, dashed when open, cut
  for a paradox, ringed when self-caused. Lines keep their width on screen, turn at 90° and
  45°, end in an arrowhead; hidden parts show faintly through the mass.
- *Floors* can be sliced (the ones above become outlines). Click selects (the text follows
  both ways); double-click writes the sentence in place, as an ordinary undoable edit.
- *Timetable* (after Ibry and Marey) is a panel tab beside output and symbols.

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

- **Workbench.** Ports are on west/east faces even when a neighbour in the row blocks
  them (the route then passes through it, ghosted). Roof text is legible only zoomed in.
  Stanza packing is not offered as a reading projection yet. The desktop host is open.
- **No original RO or OCPRI material was found in the repository.** Identity work so far
  covers ancestry naming, frame ids and visit counts. The owner's material should inform
  the next step rather than invented definitions.
