# Y3 IDE — spatial composition

Current direction, 2026-12-13. The program itself is the architectural object.

## Form

**Habitat 67 (Moshe Safdie)** is the primary new massing reference. Regular modular volumes combine into irregular, stepped, interlocking arrangements with cavities, protrusions, exposed faces and meaningful connections. Avoid a uniform Rubik's cube, a stack of identical dominoes, a literal miniature city or decorative random offsets.

- Preserve authored X/Y/Z coordinates, adjacency, orientation, occupied cells, blank cells and VOID. A blank cell exists; VOID does not.
- Let the way a programmer writes and arranges source determine the visible morphology. Distinct programs and styles should produce distinct silhouettes. Do not force a bounding box to be filled.
- Keep the literary representation (verse, stanza grouping and source reading) distinct from actual spatial topology. Stanza-aware packing is useful in a reading projection, not a replacement for authored coordinates.
- Functions, placements and modules may be composed into compact interlocking groups, with clear boundaries. Display transforms must not alter execution geometry.
- Use the VS Code Abyss theme as the palette source (https://github.com/microsoft/vscode/blob/main/extensions/theme-abyss/themes/abyss-color-theme.json), with a reserved vermilion temporal accent. Use subtle depth, restrained edges and appropriate label density.

The earlier architectural image `ide-architecture.png` remains relevant for technical drawing and depth. RO and OCPRI remain conceptual references for continuity and contextual identity; distinguish authored definition, placement, frame, event and revision. No fourth spatial axis.

## Habitat 67 references

![Habitat 67, Montreal — Shawn M. Kent, CC BY-SA 4.0](https://upload.wikimedia.org/wikipedia/commons/thumb/c/cb/Habitat_67_Montreal%2C_QC.jpg/1280px-Habitat_67_Montreal%2C_QC.jpg)

Photo: Shawn M. Kent, [Habitat 67 Montreal, QC.jpg](https://commons.wikimedia.org/wiki/File:Habitat_67_Montreal,_QC.jpg), [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Linked preview, not a bundled asset.

- [McGill University, Moshe Safdie Archive: Habitat '67](https://cac.mcgill.ca/moshesafdie/fullrecord.php?ID=10816&d=1): study the original physical model, perspective section, axonometric drawings and precast component diagram (images 7–11). Archive images require explicit permission for reuse.
- [August R. Rulewich — Habitat 67 precedent study](https://www.arrulewich.com/projects/ad3-habitat-67/images.php): study the axonometric massing and modular clusters. View as reference; no redistribution rights established.
- [Architecture Classics: Habitat 67](https://www.archdaily.com/404803/ad-classics-habitat-67-moshe-safdie): built form, original design and spatial relationships.

Borrow modular composition, not windows, balconies or literal housing details.

## Directional paths

Replace thin sweeping curves with readable **angular arrows and routed bands**. Study PCB traces, technical flow diagrams and orthogonal graph routing. Prefer axis-aligned segments or deliberate 45-degree bends, clear arrowheads, and appreciable width in screen space. Ports should attach to real cell faces or exposed edges; route around obstructing geometry. Avoid decorative curvature, hairline paths and ambiguous crossings.

- Execution movement: subdued directional arrows that follow real spatial steps and facing; calls/returns may use display routes clearly distinct from movement.
- Temporal dependencies: vermilion directional paths with explicit source and target, separate from chronological execution. Arrow points toward the dependent value's earlier origin when illustrating retroactive resolution (label or inspect edge direction unambiguously). Do not assume all temporal edges have that orientation.
- Distinguish pending, settled, contradictory, and self-caused relations using line patterns, breaks or markers, not colour alone. Circular dependency and self-causation are distinct. No invented paths or outcomes.
- Use screen-space width, small corner bevels where useful, zoom-aware detail, selected-path emphasis, and bundling only where individual events remain inspectable. Resolve crossings with depth, bridges or spacing.
- Keep the timetable as a synchronized complementary view.

## IDE

Research actual desktop IDE foundations (VSCodium integration, Qt, GPUI and alternatives); no web app packaged in a shell as a substitute for a proper IDE. Keep the runtime and semantic model independent of frontend selection.

Preserve direct spatial editing, source editing with Korean IME, orthographic views, clipping/section and isolation, semantic zoom, linked selection, exact source mappings, trace inspection, undo/redo and project navigation. The normal workspace should be concise; examples, experiments and help need not occupy it permanently.

Inspect the actual rendered application and compare real programs, including genuinely spatial examples and cross-module temporal loops. Do not judge visual quality by builds or tests alone. Ask for missing access or inputs rather than silently abandoning a promising direction.
