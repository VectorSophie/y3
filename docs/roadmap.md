# Roadmap (Post-v1)

Delivered in v1:

1. Strict macro-like forms (`@macro`, `@use`)
2. Semantic layer labels (`@layer N [label]`)
3. Richer direction/composition rules (relative rotations + portal)
4. Turing-completeness oriented sparse memory model (`칸` instructions)

Delivered in v2:

1. Arithmetic completeness (`곱한다`/`나눈다`/`나머지를 구한다`)
2. Comparison conditionals (`값이 크면`/`값이 같으면`)
3. `@lane` - x becomes the authorable "choice" axis
4. `@repeat` - numbered-repetition macro
5. `@topology wrap` - toroidal bounds as an alternative to halt-at-bounds
   (bounding-box semantics only - see `docs/language-spec-v2.md` for the
   uneven-lane limitation)

The following remain roadmap hints (see
`docs/superpowers/specs/2026-08-14-y3-dimensional-revision-design.md` for the
fuller design):

1. Generic N-axis engine (deferred until a w-axis or further axis is
   actually implemented - v2 kept x/y/z concrete per YAGNI)
2. w-axis (time) - record/replay rewind
3. Possibility lanes (`가능성을 만든다`/`측정한다`) - fork/measure with
   copy-on-write, lockstep scheduling
4. Extended visualization grammar (semantic color channels)

## Non-goals retained

- no NLP parsing
- no flexible grammar/synonyms
- no horizontal inference without explicit syntax
- no indentation semantics
- no multi-stack machine
- no AI integration
- no optimizer passes
