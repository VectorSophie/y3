# Y3 among its reference models

Where Y3 sits relative to the languages and models it resembles. Written while reviving
the project in December 2026, after running the comparisons below against the
implementation; the decisions they led to are in [the design](../design.md).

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
