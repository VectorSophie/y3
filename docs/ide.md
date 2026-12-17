# The IDE

Y3 draws a program as the building it describes: each cell a cube at its own
coordinates, each plane a floor, the run as ribbons through them. The IDE holds the source
and the building side by side, and either can be edited.

It runs on Windows 10 and 11, from one folder with nothing to install: download
`y3-<version>-windows-x64.zip` from the [releases](https://github.com/VectorSophie/y3/releases/latest),
unzip it, and open `y3-ide.exe` or pass it a file. To build it yourself:
[development](development.md).

```sh
y3-ide examples/space/lighthouse.y3
```

![The IDE on a lever whose two weights are settled after they are spoken: the source, the building, and the inspector with the system the solver kept](images/ide.png)

## Reading the building

- **Cubes.** One per cell, at its column (east), row (south) and floor (up). A blank cell
  (`·`) is an outline on its floor; VOID, where there is no cell, is absent. Cells the run
  never reached are drawn quieter, and callable planes in their own colour.
- **Faces.** The roof is the cell's operation, typeset. The sides show the instance at
  the playhead: its values, its coordinates and heading, its moments in time and the
  constraints it took part in. Zooming changes how much is written; orbiting shows the
  other faces.
- **Ribbons.** Blue is execution, between cells and floors. Vermilion is time: it runs
  from the moment a value is settled back to the sentence that relied on it. Dashed, the
  value is still open; cut and out of line, the run is a paradox; with a ring, a value
  caused itself.
- **The inspector** shows the selected cell: its sentence and statement, what it did at the
  playhead, every visit (click one to go to it), and the system the solver kept for it, for
  example `[[1,1],[3,−5]]·(α₁,α₂) = (16,0) ∴ (10,6), |S| = 1` in `space/balance.y3`.
- **The timeline** along the foot is the run: a tick for a step, longer where execution
  jumped, and a vermilion bracket where one moment settled another.

## Controls

| In the viewport | |
|---|---|
| drag empty space · right drag · wheel | orbit · pan · zoom |
| `1` `2` `3` | axonometric, plan, elevation |
| `e` | explode the floors apart, in two steps, and back |
| `i` | isolate one floor, then the next, then the whole |
| `s` | section: the floors above a level turn to glass, one level at a time |
| `f` · `t` | fit the building to the view · Porcelain (light) or Abyss (dark) |
| `Space` | play the run, or stop |
| `[` `]` or `←` `→` · `Home` `End` | move the playhead a step · to the start or the end |
| click a cube | select it; the source's cursor goes to its sentence |
| `Enter` | go on typing at the selected sentence |
| drag a cube | move its sentence to another cell, or swap the two |
| `Delete` · `Shift+Delete` | blank the selected cell · make it VOID |
| `Ctrl+Z` · `Ctrl+Y` | undo and redo edits of the program |
| `F1` · `F12` | about Y3 · drawing times |

| Anywhere | |
|---|---|
| `Ctrl+S` · `Ctrl+Shift+S` | save · save as |
| `Ctrl+O` · `Ctrl+N` | open · new; a file can also be dropped on the window |

Exploding, isolating and sectioning are display transformations: they never change a
coordinate the program runs on. An edit in the viewport is a command to the engine's
editor model, which either makes it whole or refuses it and says why, and comes back as
one change to the source. A cell keeps its identity through it, so the selection follows
a moved sentence. Typing in the source runs the program again after a short pause; while it
does not parse, the last building stays.

## VS Code

Experimental: it passes its test against the engine, but that test stands in for VS Code
itself, so it hasn't been tried in a real VS Code window yet.

`desktop/vscode` is an extension for `.y3` files: diagnostics, colours by meaning, hover,
definition, references, rename, completion and formatting. Everything comes from the `y3`
command (`y3 serve`), so `y3` has to be on `PATH`, or named in the setting `y3.path`. It
shows no building; *Y3: Open in the Y3 IDE* starts the IDE on the file (`y3.idePath`).

Install `y3-<version>.vsix` from a release with
`code --install-extension y3-<version>.vsix`, or try it from a checkout with
`code --extensionDevelopmentPath=desktop/vscode`.

## Known limitations

- Windows only. The engine and the renderer are portable; what ties it to Windows is how
  the 3D view is placed under the window (DirectComposition).
- Typing Korean through an input method has not been tested systematically.
- A run is shown up to 6,000 steps. Past 3,000, each cell shows its last execution only.
- Repeated relations (×n) are one ribbon, without their count.
- Vertical vermilion runs can twist where they meet a west face, and four or more relations
  crowd above a small building.
