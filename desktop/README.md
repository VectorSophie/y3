# Y3 desktop

The IDE, in Rust, on the OCaml engine. Using it: [docs/ide.md](../docs/ide.md). Building and
testing it: [docs/development.md](../docs/development.md).

| Path | What it is |
|---|---|
| `engine/` | `y3-engine`: the engine library (`../engine/native`) on a thread of its own |
| `scene/` | `y3-scene`: massing, routes, typeset faces, camera, picking and a wgpu renderer. No UI toolkit, no language |
| `ide/` | `y3-ide`: gpui-kit's editor beside the scene, composited by DirectComposition |
| `vscode/` | the VS Code extension, on `y3 serve` |
| `fonts/` | STIX Two Math, Pretendard and Sarasa Mono K (OFL), compiled into the IDE |
| `licences/` | what the package says about GMP |
| `package.ps1` | the IDE, the `y3` command and the engine as one folder and a zip |

## Licences

Y3 is MIT. gpui-kit and gpui-fast are Apache-2.0; the rest of the Rust tree is MIT,
Apache-2.0 or similarly permissive, with one MPL-2.0 crate used unmodified. The engine links
OCaml libraries under MIT, BSD, ISC, Apache-2.0 and the LGPL with OCaml's linking exception.
GMP (LGPL) is a separate, replaceable file. The fonts are under the SIL Open Font License
(`fonts/OFL-*.txt`). The package carries the text of each (`licences/third-party.txt`).

## History

The Node bridge the IDE used before is on the branch `archive/typescript`. The Floem host,
the earlier GPUI viewer, the interop probe and the framework comparison are on
`archive/desktop-experiments`. Why GPUI: [design](../docs/design.md#the-ide-gpui).
