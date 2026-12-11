# Y3 IDE revival — 오감도

Exploratory design notes, 2026-12-09. Not a new language milestone or an implementation commitment.

## Starting point

Y3 v2 already has spatial execution, temporal constraints, typed compilation, runtime traces and stable editor identities. The old web IDE still targets v1. Build on the existing v2 model rather than redesigning the language.

## RO and OCPRI

- **RO (dimension reduced):** the complete three-dimensional Leviathan embodies a run through the program. Individual 2D planes show partial intersections of its body, which may look separate or appear at different execution times; the zoomed-out view reveals their continuity. No Y4 or fourth spatial axis. Spatial position and execution time remain distinct in the runtime.
- **OCPRI:** explore identification of functions, processes and entities across dimensional contexts. Distinguish a definition, its local manifestations, runtime instances and their containing structure. For example, two placements of one named plane can share a definition while their coordinates and execution instances differ. Start by visualizing existing identities; formal naming rules and any new syntax are deferred.
- The structural view is a representation of actual program data, not an invented decorative geometry. Local appearance need not exhaust the identity of the whole.

## Visual direction

Use the project owner's architectural reference image (intended path: `reference/ide-architecture.png`; verify it exists). Black/white technical drawings, thin linework, translucent sheets, dotted axes, precise Korean typography, ghosted geometry and a restrained active-state accent. Detailed procedural geometry where it conveys structure; no neon city, arbitrary towers, or generic dashboard. Keep editor text readable.

## Architecture and the Leviathan

The architecture is the program; the Leviathan is the visible continuity of an execution through it.

- Organize the scene by source file/module, not a single global stack. Within each group, the main Y3 volume and its Y2 floors are separate from callable plane definitions. Named-plane placements retain their actual local coordinates; functions appear as distinct architectural chambers or floating sheets. Arrange imported modules as additional groups. Global scene placement is visualization only.
- A serpent-like, somewhat monstrous Leviathan winds through the groups in recorded execution order. Its head marks the current instruction; its body records the traversed route, including calls, returns, floor changes and loops. Think pale skeletal/segmented body, dark negative space, wire contours and translucent intersections, rather than a literal cube or a cartoon mascot.
- Local plane mode shows the intersection of the creature with that plane: apparently disconnected segments can belong to one continuous run. Zoom out to reveal the whole creature and the relationships between chambers. A completed run can be inspected as a whole; during playback distinguish actual history from any preview of recorded later events.
- Use trace step and frame identity to distinguish repeated visits, recursive calls and return paths. Multiple visits to the same cell must not be collapsed into one event. Inter-group curves are display routes for calls/returns, not new spatial instructions; preserve true pose and ordering in the inspector.
- OCPRI-inspired identity lens: selecting a function definition reveals its instances across the creature's body; selecting a particular segment reveals its call frame, source cell and execution step. Keep causal constraint threads visually distinct from the serpent's chronological route.

Three.js prototype: trace-driven piecewise curves, swept/tapered tube or segmented instanced geometry, restrained anatomical detail, clipping or geometric intersection in plane mode. Preserve exact cell anchors even if decorative bends are smoothed. Use a bounded visible trail or level of detail for very long runs. No new runtime semantics are necessary.

## Features worth stealing

| Feature | Y3 adaptation |
| --- | --- |
| Semantic zoom | Sentence → 2D plane → 3D Leviathan; animate the transition |
| Explode / collapse | Separate module groups, callable chambers and individual floors without changing program coordinates |
| Orthographic and orbit views | Top, front, side, axonometric; preserve selection |
| Section / isolation | Clip or isolate selected planes, fade other layers |
| Linked selection | Select source, cell, function, trace event or identity and reveal its counterparts |
| Spatial navigation | Pick cells, focus, pan, orbit, zoom; edit via existing model transactions |
| Identity lens | Highlight shared definitions, distinct placements and call instances; OCPRI exploration |
| Ghost execution | Leviathan head and body follow trace order; show facing, prior visits and optionally later recorded steps |
| Timeline | Scrub recorded execution, inspect variable versions and effects; no real reversal of external effects |
| Causal threads | Dashed curves for real constraint edges/channels, separate from spatial motion |
| Diagnosis | Trace paradoxes/ambiguities to their source cells and equations |
| Blueprint mode | Hide editing chrome; export a legible still or vector drawing later |

## Architectural / procedural Three.js references

The following are references to inspect, not mandatory dependencies. Code and asset reuse requires checking each project's license.

| Project | What to study |
| --- | --- |
| [Sam1983Aing/flat-to-3d](https://github.com/Sam1983Aing/flat-to-3d) | Seven architectural drawing-to-3D transitions, starter prompts and code; especially open section and plan-to-volume. Strongest fit for RO. |
| [Casa Serra](https://github.com/Sam1983Aing/casa-serra) | Flat floorplan becoming an explorable house; camera choreography and progressive disclosure. |
| [MengTo/seijaku](https://github.com/MengTo/seijaku) | Procedural Kyoto architecture, layered materials, continuous camera transitions, exploded timber/paper assembly. Study the assembly rather than copying the visual theme. |
| [MengTo/towers](https://github.com/MengTo/towers) | Procedural towers that build upward through a moving section plane; temporal reveal, cutaway and detailed repeated geometry. |
| [lhlGitHub/threejs-architecture-effects](https://github.com/lhlGitHub/threejs-architecture-effects) | Claude-compatible skill for orbitable procedural construction and assembly animations. |
| [soheyltaheri/modern-house-3d](https://github.com/soheyltaheri/modern-house-3d) | Author-reported Claude-generated standalone architectural scene; useful as a generation feasibility example. |
| [MengTo/Skills — 3D](https://github.com/MengTo/Skills/tree/main/agent-skills/3d) | Agent-oriented Three.js recipes for procedural materials, inspection, camera movement and architectural scenes. |
| [threejs-scenes-skill](https://github.com/tuomashatakka/threejs-scenes-skill) | Claude Code scene-building skill for vanilla Three.js/WebGL2; inspect its runnable templates. |
| [Three.js demos: architecture](https://threejsdemos.com/demos/architecture) | Procedural cathedral, modern house and other large environments; study geometry batching and scene composition. |
| [code-atlas](https://github.com/mtecnic/code-atlas) | Code visualization with nested exploration, dependency views and history scrubber. Avoid arbitrary city metaphors; retain actual Y3 spatial structure. |

Other references: Yi Sang's architectural diagrams and typography; El Lissitzky's Proun; ParaView linked slices and volume views; Bret Victor's interactive debugging; Dynamicland/Realtalk's direct manipulation of spatial documents.

## Three.js implementation notes

Keep React, Monaco and Three.js already in the repo. Start with WebGL; no engine rewrite required.

- `OrthographicCamera` + orbit controls, shared selection across the 2D view and scene.
- `PlaneGeometry`, `EdgesGeometry`, `Line2` / `LineSegments2` for drafting surfaces, contours, readable paths; depth-aware visible/hidden line styles.
- Local clipping planes and stencil caps for section views (only where meaningful).
- `InstancedMesh` for repeated cells; batch grids/edges, reuse geometry and dispose replaced resources.
- DOM/SVG labels or a text atlas for crisp Korean text; avoid showing every label at every zoom. Test high-DPI and browser zoom.
- Animate display transforms only; never mutate actual cell coordinates during explode/collapse.
- Keep transparent layering deliberate (depth writes, render order, ghost layers); test overlapping sheets rather than relying on default alpha sorting.
- Worker-backed execution/compilation if profiling shows blocking; explicit cancellation and stale-result checks. Do not run unrestricted foreign code in the UI thread.
- Draw from v2 ProgramModel and structured trace events, with stable authored IDs, placement IDs/coordinates and run/frame context kept distinct.

Official references: [Three.js examples](https://threejs.org/examples/), [clipping stencil](https://threejs.org/examples/webgl_clipping_stencil.html), [EdgesGeometry](https://threejs.org/docs/pages/EdgesGeometry.html), [OrthographicCamera](https://threejs.org/docs/pages/OrthographicCamera.html), [InstancedMesh](https://threejs.org/docs/pages/InstancedMesh.html), [Line2](https://threejs.org/docs/pages/Line2.html).

## First deliverable

One polished working v2 IDE scene: edit and run a real multi-plane example with a callable plane, transition between local planes and separated architectural groups, and watch the Leviathan travel through calls and returns. Select identities and scrub actual execution. Include a temporal example with a real causal link. Prioritize screenshots and hands-on visual review at multiple zoom levels over expanding language scope. Additional features are optional until that works.

Research is a reference shortlist based on project descriptions/documentation; demos and licenses have not been independently tested.
