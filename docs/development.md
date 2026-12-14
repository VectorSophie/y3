# Development

## Layout

```
src/          the language, the y3 command and the web workbench (TypeScript)
desktop/      the native IDE: bridge/, scene/ (y3-scene), ide/ (y3-ide), vscode/, fonts/
examples/     programs: v2/ (space, time, verse, ffi) and v1/
tests/        unit, differential and generated tests; conformance/ fixtures
docs/         this documentation
reference/    the logo, the canonical images and the IDE design briefs
public/       static files for the web build (the favicon)
bin/          the published y3 entry point
```

## Build

| What | Command | Needs |
|---|---|---|
| the language, from source | `npm ci`, then `npm run y3:dev -- <command>` | Node 20+ |
| the npm package (`dist/`) | `npm run build:package` | |
| the web workbench | `npm run dev` (serve) · `npm run build` (to `web-dist/`) | |
| the bridge (`desktop/bridge/bridge.mjs`) | `npm run desktop:bridge` | |
| the native IDE | `npm run desktop` (the bridge, then `cargo build --release`) | Windows 10/11, rustup |

The Rust toolchain is pinned in `desktop/rust-toolchain.toml`; rustup installs it on the
first build. `cargo build --locked --release --manifest-path desktop/Cargo.toml`
reproduces the dependency set in `desktop/Cargo.lock`; gpui-kit is pinned to a commit.
`cargo run --release -p y3-scene --example still` (from `desktop/`) renders stills without
a window.

## Test

| What | Command |
|---|---|
| everything | `npm test` |
| one file or name | `npx vitest run tests/v2/temporal.test.ts` · `npx vitest run -t "PARADOX"` |
| types | `npm run typecheck` |
| the programs that declare tests in their manifest | `npm run y3:dev -- test examples/v2` |
| the Rust crates | `cargo test --manifest-path desktop/Cargo.toml` |

`tests/v2/differential.test.ts` and `tests/v2/generated.test.ts` run generated programs
through all three engines; `tests/conformance/` holds the programs of the design with
their expected outcomes and traces. On Windows two tests fail outside the language:
`ffi.test.ts` creates a symbolic link (it needs Developer Mode or an elevated shell), and
one `toolchain.test.ts` case builds a `file://` git URL from a Windows path, which the
import resolver does not accept yet. Both pass on Linux (CI).

Visual changes are checked in the running application, against the images in
`reference/`, not only by tests.

## CI

`.github/workflows/ci.yml` runs the tests, the type check and both builds on Ubuntu with
Node 20, on every push to `main` and on pull requests. The native IDE is built locally.

## Icons and branding

`reference/y3-logo.svg` is the logo: pale blue `#D4E1E8` and gold `#F3A805` on a
transparent background. Use it as it is; on light backgrounds put it on the Abyss tile,
`#000C18`. `cargo run --release -p y3-ide --example icons` (from `desktop/`) renders it
on that tile into `desktop/ide/assets/y3.ico` (16–256 px), `desktop/ide/assets/y3-128.png`
and `public/y3-icon.svg`. `desktop/ide/build.rs` embeds the icon and the version
information (`desktop/ide/y3-ide.rc`) in `y3-ide.exe`; GPUI uses the same icon for the
window and the taskbar.

## Releases

Versions follow `package.json`. A release is a tag `vX.Y.Z` with its entry in
[CHANGELOG.md](../CHANGELOG.md); `npm publish` runs the tests, the type check and the
package build first (`prepublishOnly`). The native IDE is not yet released as a binary.

## Conventions

- The language changes in `src/` only, with a test that fails without the change.
  The desktop and the workbench never re-implement it.
- Display transformations never change an executable coordinate.
- A specification in `docs/spec/` changes with the behaviour it describes.
- Keep file moves apart from behaviour changes, in small commits.
