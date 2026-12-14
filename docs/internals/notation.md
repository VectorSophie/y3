# From program to building

How the workbench and the native IDE turn a program into architecture and its run into
notation. The code is in `src/web/workbench/`; the native IDE reaches the same modules
through the bridge, so both draw the same building. Execution coordinates are never moved.

## Massing

- **Cell → cube**, at its own column (east), row (south) and floor (up) (`massing.ts`):
  the code's shape is the building's. Lit tops, darker sides, light edges; at a distance
  the roofs carry stroke marks, close up the sentence. A blank cell (`·`) is a dot on its
  floor; VOID, no cell, is absent.
- **Callables** are set into the composition, not lined up: each is placed,
  deterministically, in the free position nearest its first caller that neither floats
  nor covers a lit roof.
- **Arrows are bands** (`bands.ts`, `routes.ts`): extruded strips with a top, dark side
  faces, sharp folds and a prism head. Time is a wide vermilion band that rises above the
  building from the stating cell to the settled one: dashed while open, fractured for a
  paradox, ringed when self-caused. Execution is a narrower, subdued blue band: chevrons
  on roofs, stair folds between floors, routes over the building for jumps.

## Faces and notation

- **Type.** STIX Two Math through MathJax 4 (outlines, no math font file), Sarasa Mono K
  for source, Pretendard for the interface and for Korean inside formulas, each with its
  OFL text in `src/web/fonts/` (Pretendard from its package).
- **Representation and rendering are separate.** `notation.ts` turns HIR statements,
  runtime effects and the temporal store into TeX; `typeset.ts` turns TeX into a display
  list of paths, rectangles and Korean runs in em units. The three.js faces, the
  inspector's SVG and the native viewport all paint the same list.
- **Faces.** The roof carries the operation; side A the run's values at the selected
  step; side B (p, k). Each face is measured, centred with padding and
  clipped. When a form does not fit at the face's common size, the face falls back to a
  shorter form rather than shrinking. Semantic zoom runs glyph → compact → expanded →
  sentence.
- **Inspector.** Shows the solver's actual system for the selected cell, for example
  `[[1,1],[3,−5]]·(α₁,α₂) = (16,0) ∴ (10,6), |S| = 1` in `space/balance.y3`. `S = ∅` and
  `|S| > 1` are kept distinct from UNRESOLVED and SELF_CAUSED.

## The workbench layout

One canvas: the structure fills the window, the source is a card on the left (the same
document as text), and the run is a tick rule along the foot with the vermilion playhead
and the threads. Files and commands are in a palette; the timetable and symbols are
cards. Three arrangements, text, composition and space, share the canvas.

The target images are in `reference/`: `canvas-workspace.png` for the layout,
`habitat67-composition.png` and `volumetric-arrows.png` for massing and bands, and
`native-lighthouse-porcelain.png` for the native IDE.
