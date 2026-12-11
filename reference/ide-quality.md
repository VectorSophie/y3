# Y3 IDE — visual quality references and acceptance criteria

Companion to `ide-design.md`. Research shortlist, 2026-12-11. These are visual and implementation references, not a mandate to install every library. Inspect actual demos/source, check licenses and pin compatible versions before reuse. Third-party art is a reference, not automatically a redistributable asset.

## Visual target

A real architectural programming workbench: Code Park-style inhabitable code, CAD-quality drafting, Yi Sang's spatial typography, and an anatomical Leviathan that follows real execution. The original `ide-architecture.png`, `skeletal-snake.jpg`, `wireframe-snake.png` and `serpente-anatomica.png` are the local reference set. Do not replace this direction with a low-poly city or generic node dashboard. Use detail to convey structure, not arbitrary decorative geometry.

## IDE and interaction references

| Reference | Specific feature to study |
| --- | --- |
| [Code Park](https://arxiv.org/abs/1708.02174) | Spatial source code and navigable architectural layout. The research prototype is not a complete editor/debugger; extend its interaction model rather than copy its limitations. |
| [Code Bubbles](https://cs.brown.edu/people/spr/codebubbles/) / [layout details](https://www.andrewbragdon.com/codebubbles_details.asp) | Independently editable fragments, spatial working sets, minimal-displacement collision avoidance. Separate function chambers without losing their file relationship. |
| [Debugger Canvas](https://www.microsoft.com/en-us/research/project/debugger-canvas/) | Reveal the relevant call chain as source fragments during debugging; select a frame and return to its code. |
| [Code Canvas](https://www.microsoft.com/en-us/research/publication/code-canvas/) | Spatial development environment; preserve orientation during semantic zoom. |
| [CodePod](https://codepod.io/) | Scoped, nested editable code on an infinite canvas. Use hierarchical containment rather than flattening the project. |
| [Houdini panes](https://www.sidefx.com/docs/houdini/ref/panes/index.html) / [geometry spreadsheet](https://www.sidefx.com/docs/houdini/ref/panes/geosheet.html) | Linked viewport, parameter and data inspection. A click on a Leviathan vertebra should reveal actual frame/step/value/source data. |

Earlier references in ide-design.md still apply. Keep conventional editing, search, keyboard navigation and accessible text alternatives; 3D navigation is not a tax on typing.

## Rendering and architectural references

| Reference | Specific feature to study |
| --- | --- |
| [Bricelab WebGPU atrium](https://webgpu.com/showcase/bricelab-webgpu-concrete-atrium/) | Blueprint-to-volume transition, deliberate lighting, fine structural detail and camera composition. Uses authored Blender assets as well as Three.js/TSL: it is a visual benchmark, not proof of code-only generation. |
| [blueprint-3d-sheet](https://github.com/lubocsu/blueprint-3d-sheet) | Claude Code plugin/CLI for orthographic engineering sheets, callouts, sectional cutaway, exploded assembly, dashed separation guides and animated motions. Study its explode checks as well as visuals. |
| [tekto](https://github.com/dbt-ethz/tekto) | Agent-oriented CAD experiments; hidden-line, ghost and section modes, linked drawings and 3D views derived from shared data. |
| [three-edge-projection](https://github.com/gkjohnson/three-edge-projection) / [technical drawing examples](https://discourse.threejs.org/t/three-edge-projection-generating-vector-drawings-from-models/92165) | Visible-edge projection and hidden-line removal for accurate orthographic vector drawings. Evaluate separately for live viewport and export; verify Three.js peer dependencies. |
| [Rhino display modes](https://www.rhino3d.com/features/display/display-modes/) | Technical vs ghosted vs X-ray: separate render modes with clear depth and line conventions. |
| [Blender Freestyle line sets](https://docs.blender.org/manual/en/3.0/render/freestyle/parameter_editor/line_set.html) | Distinguish contours, creases, material boundaries and hidden edges. Visual reference, not necessarily a browser dependency. |
| [linework](https://github.com/isaacrowntree/linework) | Annotated SVG technical drawings from geometry; investigate for blueprint export. |
| [flat-to-3d](https://github.com/Sam1983Aing/flat-to-3d) | Plan/section to volume transitions. |
| Do Ho Suh's fabric architecture | Translucent architectural layers, recognisable structures, ghosting without uniform alpha soup. |
| Huang Yong Ping's Ressort; Joshua Harker's Serpente Anatomica | Architectural serpent sculpture and intricate anatomical geometry. |

## Procedural geometry and text references

- [threejs-procedural-animals](https://github.com/majidmanzarpour/threejs-procedural-animals): SDF-generated animals with snake variants, rigging and debug views. Inspect for anatomy and segmentation, not autonomous movement (Y3 follows its actual trace).
- [procedural-3d-characters](https://github.com/giaBaoJS/procedural-3d-characters): code-generated detailed characters, rigging and motion. Useful example of constructing many meaningful subparts.
- [webgpu-mimic](https://github.com/Wastetoken/webgpu-mimic): procedural body geometry and discussion of tube self-intersections. Study curve deformation and joint handling.
- [walking-block](https://github.com/Leonxlnx/walking-block): code-generated large architectural creature; repeated architectural details and shader-based material treatment. Not a stylistic template for Y3.
- [threejs-scenes-skill](https://github.com/tuomashatakka/threejs-scenes-skill): Claude Code scene-building utilities, swept geometry, batching and procedural materials.
- [troika-three-text](https://protectwise.github.io/troika/troika-three-text/): antialiased SDF text and Unicode font fallback; evaluate Korean and math glyphs with a bundled permitted font. Use actual editor overlays for typing/IME rather than simulating a text editor with meshes.
- [three-mesh-bvh](https://github.com/gkjohnson/three-mesh-bvh): accelerated spatial picking if profiling demonstrates need.

## Proposed visual requirements

1. Architecture: one group per file/module, with the main volume and callable definitions visibly separate. Layer stacks have real cells, VOID boundaries, coordinate markings, thin construction lines, restrained surface fills and source-linked labels. Exploding a group changes display transforms only. Add dashed placement guides and controls for isolating a function/floor. Avoid arbitrary building geometry unrelated to the program.
2. Rendering: hierarchical line weights (silhouette > structural edges > cell grid > construction guides); depth-tested solid contours, intentionally dashed hidden edges, ghost mode, orthographic plan/section/axonometric views. No universal triangle wireframe. No generic neon gradients, excessively rounded cards, bloom-as-detail or unlabelled cubes.
3. Text: crisp Korean source at close zoom, meaningful structural labels at medium zoom, module silhouettes at overview. Avoid overcrowding using level-of-detail and label collision management. Source text editing must preserve IME, selection, clipboard, undo and keyboard navigation. Whitespace-based source syntax is a separate language-design experiment; do not silently change parsing.
4. Leviathan: recognisable skull/jaw, tapered spine, curved ribs, articulated vertebrae, smooth swept contours and coherent skeletal silhouette. Use trace anchors and stable frames along the curve (e.g. parallel transport), instance repeated bones, separate visual smoothing from exact semantic positions. No sphere-on-tube placeholder in the final presentation. Control-flow revisits are coils; temporal feedback may use Ouroboros closure/bite at actual relevant dependency endpoints. Show contradictions/ambiguities without falsely depicting a solved loop. Don't confuse causal edges with execution order. Long traces use bounded detail/aggregation, with exact steps still accessible.
5. RO/OCPRI: local Y2 intersections and assembled 3D continuity; identity lens distinguishes authored cell/plane, placement, runtime frame, execution step and revision. No new fourth dimension. Selection remains linked across source, architecture, trace and temporal graph.

## Visual acceptance gate (not a new milestone)

Before implementation: read the references, examine actual screenshots/demos, and produce a small design board that associates each reference with a concrete intended feature. Capture visual baselines before major polish.

Do not call the IDE finished just because it builds or passes unit tests. Use a real v2 sample with at least two modules, multiple planes, a callable function, repeated visits and a real temporal channel (separate examples are fine if composition needs them). No fake trace data in the acceptance screenshots.

Produce screenshots from the actual running application at desktop 1440x900 and a smaller viewport, showing:
- assembled project overview with visibly separate module groups;
- exploded multi-module view with function chambers and dashed guides;
- orthographic Y2 view with legible, editable Korean source and a clear selection;
- close-up of the Leviathan showing recognisable anatomy and exact instruction anchor;
- call/return and recursive visit inspection;
- temporal feedback, ambiguous/paradox outcomes and their source locations;
- a before/after edit proving model-driven geometry updates and synchronized selection.

Record a short interactive walkthrough of orbit, zoom, explode, section, edit, step and scrub. Test undo/redo, stale run handling, Korean IME, picking, label overlap, high-DPI and responsiveness; report frame-time and scene complexity on the tested hardware rather than claim universal FPS. Use browser screenshot review at each refinement pass. If browser/visual tooling is unavailable, report visual validation as blocked, not passed.

Compare outputs side by side with the local reference PNGs and appropriate external references. Judge architectural composition, line hierarchy, typography, anatomical silhouette, depth legibility and semantic fidelity. Ask for owner visual approval before marking art direction final. A successful prototype may be rough; a finished visual deliverable may not use that excuse.

Keep dependencies proportionate: React/Monaco/Three.js remain the base unless a concrete measured issue requires a change. No engine migration solely for visual effects. These are proposed acceptance criteria, not changes to Y3 language semantics.
