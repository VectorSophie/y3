# Y3 IDE — visual reference

Reference image: `ide-architecture.png` (original supplied by the project owner, 474 × 642 PNG; binary upload pending). Artist/source and reuse rights are not yet recorded. Treat as a design reference, not a shipped asset.

## Direction

An exploded axonometric architectural drawing: translucent white floors and structures against a near-black technical drawing, fine grid lines, ghosted geometry, and restrained monochrome contrast. Not a block-based game world or a generic neon developer dashboard.

- Represent actual Y3 planes as separated translucent sheets, with adjustable spacing and an orthographic view.
- Show cells and blank cells distinctly from VOID; prioritize legible Korean sentences when a plane or cell is selected.
- Use thin execution trails and distinct line styles for spatial transitions and temporal dependencies. Highlight the active cell without overwhelming the drawing.
- Keep raw `.y3` source and the spatial view synchronized through the existing v2 editor model. Provide a small execution timeline and diagnosis/constraint inspector.
- Use the existing language semantics and tooling first. No new language features are required for the IDE revival.
