# Y3 IDE — selected technical references

Companion to `ide-design.md`. Study relevant implementations rather than installing everything. Check licenses and inspect actual results.

| Reference | What to investigate |
| --- | --- |
| [Code Park](https://arxiv.org/abs/1708.02174) | Navigable source surfaces; the research prototype did not provide a complete editor/debugger. |
| [Code Bubbles](https://cs.brown.edu/people/spr/codebubbles/) | Editable fragments, working sets and minimal-displacement layout. |
| [Debugger Canvas](https://www.microsoft.com/en-us/research/project/debugger-canvas/) | Call-frame inspection tied to source. |
| [KLayout 2.5D](https://klayout.de/doc/about/25d_view.html) | Layer separation, isolation and compact cross-sections. |
| [KiCad](https://www.kicad.org/) | Angular routing, visible trace widths, layer emphasis and crossing management. |
| [ELK](https://eclipse.dev/elk/) | Orthogonal graph routing and hierarchical layout; evaluate independently of authored coordinates. |
| [Blockbench](https://www.blockbench.net/) | Direct volumetric editing and orthogonal views. |
| [Houdini panes](https://www.sidefx.com/docs/houdini/ref/panes/index.html) | Linked geometry and data inspection. |
| [ParaView](https://www.paraview.org/) | Slicing, clipping and selective visibility. |
| [IanniX](https://www.iannix.org/) | Spatial trajectories, temporal relationships and cursors. |
| [three-edge-projection](https://github.com/gkjohnson/three-edge-projection) | Accurate technical contours and hidden-line removal. |
| [Rhino display modes](https://www.rhino3d.com/features/display/display-modes/) | Distinct technical, ghosted and X-ray views. |
| [troika-three-text](https://protectwise.github.io/troika/troika-three-text/) | Crisp Unicode labels; actual editor handles IME. |
| [three-mesh-bvh](https://github.com/gkjohnson/three-mesh-bvh) | Spatial picking if profiling warrants it. |
| [Three.js Line2](https://threejs.org/docs/pages/Line2.html) | Consistent screen-space line thickness for current web prototype. |
| [flat-to-3d](https://github.com/Sam1983Aing/flat-to-3d) | Transitions between drawings and volumes. |

Habitat 67 is the main massing reference; see `ide-design.md` for archive and photo sources. Yi Sang, Proun, Ibry/Marey and the original architectural image remain complementary references.

## Evaluate the result

Use real Y3 programs with irregular multi-plane geometry, modules, repeated calls and interacting temporal dependencies. Inspect assembled and focused views, actual direction arrows, arrow widths and readability, crossing/occlusion, Korean text, blank versus VOID, picking, direct edits, undo and synchronized source/trace/timetable. Compare small and large programs and multiple zoom levels. Show screenshots or working demonstrations and record limitations; do not confuse functionality with visual quality.

No new milestones or required dependencies. Keep experiments reversible.
