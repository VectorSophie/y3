# Y3 desktop

The native Y3 IDE. The language, runtime, notation, routes and edits stay in the
TypeScript core (`src/`); the desktop only projects, paints and picks. Using it:
[docs/ide.md](../docs/ide.md).

| Path      | What it is |
|-----------|------------|
| `bridge/` | The TypeScript runtime as a stdio process (one JSON request per line). Bundled to `bridge.mjs`. |
| `scene/`  | `y3-scene`: meshes, face inscriptions, camera, picking and a wgpu renderer. No UI toolkit. |
| `ide/`    | `y3-ide`: gpui-kit's editor beside the scene, composited by DirectComposition (Windows). |
| `vscode/` | The VS Code extension: the same bridge, drawn on a canvas. |
| `fonts/`  | Pretendard and Sarasa Mono K (OFL), compiled into the binaries. |

Windows only for now: the viewport is a DirectComposition visual under the GPUI window.
The bridge and `scene/` are portable; another platform needs its own surface path.

## Build

From the repository root, with Node and rustup (the toolchain is pinned in
`rust-toolchain.toml`):

    npm ci
    npm run desktop                 # bridge.mjs, then cargo build --release
    desktop/target/release/y3-ide examples/v2/space/lighthouse.y3

`cargo build --locked` reproduces the dependency set in `Cargo.lock`; gpui-kit is pinned
to a commit. Stills without a window: `cargo run --release -p y3-scene --example still`.
Icons: `cargo run --release -p y3-ide --example icons` ([development](../docs/development.md#icons-and-branding)).

## Licences

Y3 is MIT. gpui-kit and gpui-fast are Apache-2.0; the rest of the Rust tree is
MIT/Apache-2.0 or similar permissive terms (a few MPL-2.0 crates, used unmodified).
The fonts are under the SIL Open Font License (`fonts/OFL-*.txt`).

## History

The Floem host, the earlier GPUI viewer, the interop probe and the framework comparison
are on the branch `archive/desktop-experiments`, with the Floem renderer hook as
`patches/floem-vger-prepass.patch` and the steps to reproduce it in `y3-floem/README.md`.
Why GPUI: [design](../docs/design.md#the-native-ide-gpui).
