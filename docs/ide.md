# The IDE

Y3 draws a program as the building it describes: each cell a cube at its own
coordinates, each plane a floor, the run as ribbons through them. There are three ways
to see it, all on the same TypeScript runtime: the native IDE (the main one), the web
workbench, and a VS Code view.

## The native IDE

Windows 10/11. Build it from the repository root with Node and Rust (the Rust toolchain
is pinned in `desktop/rust-toolchain.toml`, and rustup fetches it on first build):

```sh
npm ci
npm run desktop                  # the bridge, then cargo build --release
desktop/target/release/y3-ide examples/v2/space/lighthouse.y3
```

The window holds the source on the left and the building on the right. The bridge, a
Node process the IDE starts itself, runs the program and returns the scene.

### Reading the building

- **Cubes.** One per cell, at its column (east), row (south) and floor (up). A blank cell
  (`·`) is a dot on its floor; VOID, where there is no cell, is absent. Cells the run
  never reached are drawn quieter, and callable planes in their own colour.
- **Faces.** The roof is the cell's operation, typeset. The sides show the instance at
  the playhead: its values, its coordinates and heading, its moments in time and the
  constraints it took part in. Zooming changes how much is written; orbiting shows the
  other faces.
- **Ribbons.** Blue is execution, between cells and floors. Vermilion is time: it runs
  from the moment a value is settled back to the sentence that relied on it.
- **The HUD** gives the output, the outcome, the playhead (t = step / steps),
  the current view and theme, and the mesh and draw times.

### Controls

| | |
|---|---|
| drag empty space · right drag · wheel | orbit · pan · zoom |
| `t` | Porcelain (light, the default) or Abyss (dark) |
| `e` | explode the floors apart, in two steps, and back |
| `i` | isolate one floor (the rest turns to glass), then the next, then the whole |
| `s` | section: the floors above a level turn to glass, one level at a time |
| `[` `]` | move the playhead a step back or forward |
| `f` | fit the building to the view |
| click a cube | select it; the source cursor goes to its sentence |
| drag a cube | move its sentence to another cell |
| `Delete` · `Shift+Delete` | blank the selected cell · make it VOID |
| `F1` · `Esc` | about Y3 · close it |

Exploding, isolating and sectioning are display transformations: they never change a
coordinate the program runs on. Edits in the viewport go through the editor model's
commands and come back as one change to the source, so the editor's undo takes each back
whole. Typing in the source rebuilds the building.

## The web workbench

`npm run dev` serves it (Vite). The same language, notation and building, drawn with
three.js, with a timetable of the run and an inspector that shows the solver's actual
system for the selected cell.

| | |
|---|---|
| `Ctrl+P` | files and commands |
| `Ctrl+1` `Ctrl+2` `Ctrl+3` | text, composition or space |
| `F5` or `Ctrl+Enter` | run |
| `←` `→` · `Space` | step · play |
| `1` `2` `3` | axonometric, plan or section view |
| `t` | timetable |
| `Ctrl+S` · `Ctrl+O` | save · open a local file |

## VS Code

`desktop/vscode` is a custom editor, "Y3 Space", for `.y3` files: the building beside the
text, from the same bridge. Build the bridge (`npm run desktop:bridge`), start VS Code
with `code --extensionDevelopmentPath=desktop/vscode`, and open a `.y3` file with
*Open With… → Y3 Space*. It draws cubes and floors but no ribbons.

## Known limitations

- The native IDE runs on Windows only: its viewport is a DirectComposition visual under
  the GPUI window. The bridge and the renderer (`desktop/scene`) are portable.
- Korean IME, high-DPI scaling and frame times have not yet been measured.
- Time ribbons route over the building in arches; repeated visits (×n) are not drawn.
- The first key pressed after the window opens can be lost while it takes focus.
- In the workbench, vertical vermilion runs twist where they attach to a west face, and
  four or more threads crowd above a small building.
