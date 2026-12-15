# Y3 Dimensional Revision — Design

## Identity

Y3 stops being framed as "minimal Turing-tarpit" or "teaching tool" and becomes:
a memelang that takes "3D programming language" literally, then asks what a 4th
axis (and a pluggable axis system in general) would mean for a program.
Strict/deterministic parsing stays — that's the "haha but actually rigorous"
half of the joke. The differentiator is depth along the dimensional axis, not
raw feature count.

Hook: *directions aren't metaphors — they're the literal axes your code moves
through, and we keep adding more of them.*

## Core architecture: pluggable axes

Replace the hardcoded `Vec3`/`{x,y,z}` fields in `src/core/types.ts` with a
fixed-length `number[]` (length = axis count) plus a small `axisName → index`
lookup table. Direction tokens become `{axis, sign}` pairs resolved through
that table instead of literal `dx/dy/dz`.

This is the foundation everything below depends on — it turns "add a w axis"
or "reassign what an axis means" into a table edit instead of a runtime
rewrite. Precedent: Funge-98 keeps its vector-taking instructions generic
over "current dimensionality" rather than special-casing 2D/3D — Y3 should do
the same instead of building a full language-workbench-style meta-engine
(that's the wrong order of magnitude for this project).

## Revised x/y/z semantics

- **Z** (위로/아래로) = scope/layer — unchanged
- **Y** (앞으로/뒤로) = sequence — unchanged
- **X** (오른쪽으로/왼쪽으로) = choice — newly meaningful. Today `x` is
  hardcoded to `0` at parse time (`src/core/parser.ts`), so these two
  direction tokens currently lead nowhere. Branch paths should spatially
  diverge right/left instead of jumping to an arbitrary z-layer.

## w-axis (time)

Extend the direction vocabulary rather than inventing a new sentence shape:

```
과거로 → toward-past   (w -1)
미래로 → toward-future (w +1)
```

`VALID_DIRECTIONS` grows from 6 to 8. Every instruction already generic over
"a direction" (`COND`, `ELSE`, `MEMORY_COND_ZERO`, the rotate family) inherits
w-axis support for free.

Portal extends to an optional 4-tuple, `w` defaulting to the pointer's current
`w` so existing programs still parse unchanged:

```
^이동은\s+\((-?\d+),(-?\d+),(-?\d+)(?:,(-?\d+))?\)로$
```

Rewind mechanism: record/replay state log (snapshot or diff per tick),
`-w`/`+w` walks the pointer through that log. Not true reversible-computing
semantics (that would require redesigning every instruction to be invertible,
Janus-style) — record/replay gets the "walk back through history" effect at a
fraction of the cost.

## Language completeness

New arithmetic, reusing the existing `값을 X한다` shape:

```
^값을\s+곱한다$              → multiply
^값을\s+나눈다$              → divide
^값의\s+나머지를\s+구한다$   → modulo
```

New comparison conditionals — new heads in the existing `X이면 <방향>` /
`아니다 <방향>` family. The parser's ELSE-pairing check (`previous.type` must
be a conditional type) just needs these two added to its valid-predecessor
set; no new grammar shape.

```
^값이\s+크면\s+(방향)$    → COND_GT
^값이\s+같으면\s+(방향)$  → COND_EQ
```

Numbered-repetition macro, reusing the existing `@macro NAME=<instruction>`
shape (single-instruction constraint retained, just repeated with a counter):

```
@repeat <N>=<instruction with {i}>
```

e.g. `@repeat 13={i}이다` expands to 13 sequential cells with `{i}`
substituted `1..N`.

Program-level topology directive (not per-instruction syntax — a one-line
header flag):

```
@topology wrap
```

vs. the implicit default `@topology halt` (current bounded-halt behavior).
Crossing a bound re-enters the opposite side instead of halting.

## Possibility lanes

```
^가능성을\s+만든다$     → forks the lane along x (both +x and -x simultaneously)
^가능성을\s+측정한다$   → collapses to one lane at this point, prunes the rest
```

One clean fork/measure pair — no forced/lossy variant (deliberately
nondeterministic corruption would conflict with Y3's determinism guarantee).

Engineering model:

- **Independent IPs per lane** (Funge-98-style — each lane runs genuinely
  different instructions; GPU-warp-style predication doesn't fit here since
  that only pays off when lanes share one instruction stream)
- **Copy-on-write** state instead of Funge-98's naive full-copy-per-split
- **Lockstep tick** — every live lane advances one step per global tick,
  reusing the existing `stepCount`/`maxSteps` machinery
- **Shared step budget across all lanes** (BEAM-scheduler-style fairness, not
  per-lane), plus a hard lane-count cap as the outer safety net
- **Petri-net-style enabledness** for `측정` — it only fires once the
  required lanes have actually arrived, not on ad hoc timing
- **Deterministic lane ordering** — fixed (e.g. by creation order), unlike
  Funge-98's implementation-defined IP order

## Explicitly cut

Considered and rejected, recorded so they aren't re-litigated:

- **Mirror lane + shoot-the-mirror + causal-isolation invariant** — real
  mechanic, but its justification chain grew longer than its payoff, and
  it's mostly redundant with the w-axis for anything actually useful.
- **Silent no-op-by-design instruction** (parses correctly, permanently does
  nothing) — undermines the one guarantee Y3 makes: strict grammar implies
  strict, deterministic behavior.
- **Axis-boundary "flood" state** (scope/x separation breaking down under a
  failure condition) — no clean implementation, contradicts the axis-table
  architecture it would have to live inside.
- **Embedded raw/unparsed foreign-text block** — a whole new parsing mode for
  a decorative reason.
- **Forced/lossy `측정` variant** — deliberately nondeterministic corruption,
  conflicts with the determinism guarantee.
- **Inverted-value output easter egg** — pure decoration; trivial to add
  later if wanted, not worth spec space now.

## Web IDE

Structural: adopt esolang-park's core/provider split (generic
step-execution shell + a pluggable `Renderer` component) instead of
continuing to hand-roll `src/web/App.tsx` monolithically. (License needs
checking before literally forking the repo; the shape is free to adopt
regardless.)

Priority additions:

- Shareable permalinks (URL-encoded source) — highest-leverage
  shareability feature, currently entirely missing
- In-browser step/breakpoint controls (currently only exist via CLI `trace`)
- Per-lane colored trails once possibility lanes exist

## Sequencing

1. **v1.5** — shareability + in-browser step controls (no language changes,
   ships independently)
2. **v2** — axis-table refactor (foundation) + x=choice reassignment +
   arithmetic/comparison completeness + `@repeat` + `@topology wrap`
3. **v3** — possibility lanes (fork/measure) with the scheduling model above
   + per-lane 3D visualization
4. **stretch** — w-axis + timeline scrubber UI
