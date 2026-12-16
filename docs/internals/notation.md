# From program to building

How a program becomes architecture and its run notation. The engine says what each cell is
and did, as facts and TeX (`engine/lib/view`); the scene library arranges, typesets and
draws it (`desktop/scene`). Execution coordinates are never moved.

## Massing

- **Cell → cube**, at its own column (east), row (south) and floor (up) (`massing.rs`):
  the code's shape is the building's. Lit tops, darker sides, light edges. A blank cell
  (`·`) is an outline on its floor; VOID, no cell, is absent.
- **Callables** are set into the composition, not lined up: each is placed,
  deterministically, in the free position nearest its first caller that neither floats
  nor covers a lit roof.
- **Arrows are bands** (`routes.rs`, `geometry.rs`, `mesh.rs`): extruded strips with a top,
  dark side faces, sharp folds and a prism head. Time is a wide vermilion band that rises
  above the building from the stating cell to the settled one: dashed while open, fractured
  for a paradox, ringed when self-caused. Execution is a narrower, subdued blue band:
  chevrons on roofs, stair folds between floors, routes over the building for jumps.

`desktop/scene/tests/scenes.json` holds where everything in the examples stands.

## Faces and notation

- **Representation and typesetting are separate.** `notation.ml` turns HIR statements,
  runtime effects and the solver's systems into TeX. `math.rs` sets it: math-core reads the
  TeX, formel lays it out from STIX Two Math's own MATH table, and the outlines are filled
  as triangles in em space, so an inscription is sharp at any zoom and hidden like the face
  it is on. The inspector paints the same outlines.
- **Type.** STIX Two Math for mathematics, Pretendard Medium for Korean inside it (a run is
  a box of its true advance in the layout, script-sized in scripts), Sarasa Mono K for
  source. Each has its OFL text in `desktop/fonts/`.
- **Faces.** The roof carries the operation; south, what the selected execution did; east,
  where (coordinates, heading); north, when (moments, temporal relations); west, the
  context it ran in. Each face is measured, centred with padding and scaled to fit, so
  nothing crosses its edge. Lines that would be too small to read are dropped from the
  end.
- **Semantic zoom.** The roof runs glyph → compact → expanded as the cube grows on screen,
  and a side carries none to four lines.
- **Set when shown.** A formula is set the first time a face shows it, once, and kept.

### Why these libraries

Judged on the 3,574 distinct formulas of the repository's programs, against MathJax 4,
which set them before:

| | Sets | Font | Notes |
|---|---|---|---|
| formel 0.5 with math-core 0.9 (MIT) | all | STIX Two Math | the same glyphs and metrics; better spacing beside Korean. 0.13 ms a formula, against 1.4 ms |
| latex-rust 3.0 (MIT or Apache-2.0) | 2,519 | STIX Two Math | refuses `\mathrel` and the boxes Korean needs |
| RaTeX | not tried | KaTeX's own | cannot keep STIX Two |
| Typst as a library | not tried | any | a whole document compiler for one line of mathematics |
