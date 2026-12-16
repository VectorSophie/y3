# Development

## Layout

```
engine/       the language (OCaml): lib/, bin/ (the y3 command), native/ (the C library)
desktop/      the IDE (Rust): engine/, scene/, ide/; vscode/; fonts/, licences/
examples/     programs: space/, time/, verse/, ffi/; legacy/ for the first language
tests/        the engine's tests, with conformance/ fixtures
docs/         this documentation
```

## Build

| What | Command | Needs |
|---|---|---|
| the engine and the `y3` command | `opam install . --deps-only`, then `dune build` | OCaml 5.4, opam |
| run it from the checkout | `dune exec y3 -- run examples/space/lighthouse.y3` | |
| install it | `opam install .` | |
| the IDE | `dune build ./engine`, then `cargo run --release -p y3-ide -- <file>` in `desktop/` | Windows, rustup |
| the IDE as a folder and a zip | `desktop/package.ps1` | both of the above |

Use an opam switch outside the checkout, not one made with `opam switch create .`: the
`wasm` package runs a bare `dune build`, which from inside the checkout builds Y3 instead.

Run cargo from `desktop/`: `rust-toolchain.toml` pins the toolchain there, and rustup
installs it on the first build. A debug build finds the engine library in `_build/`; a
release build looks beside itself, or where `Y3_ENGINE` says. gpui-kit is pinned to a
commit. `cargo run -p y3-scene --example still` renders a program without a window.

## Test

| What | Command |
|---|---|
| the engine | `dune test` |
| with the whole corpus (under a minute) | `Y3_TEST=all dune test` |
| the Rust crates (build the engine first) | `cargo test`, in `desktop/` |
| the programs that declare tests in their manifest | `dune exec y3 -- test examples` |
| the VS Code extension, in VS Code | as `desktop/vscode/test.js` says |
| how long things take | `dune exec tests/bench.exe` |

`dune test` holds the engine to four things:

- `corpus.txt`: 74,283 requests over every stage (parsing, formatting, checking, compiling,
  the three engines, damaged artifacts, editor sessions, views, the first language) and a
  digest of each answer. They were frozen when two independent implementations agreed on all
  of them ([the migration](internals/engine-migration.md)).
- `conformance/`: the programs of the design with their outcomes, traces and IR.
- `cli.jsonl`: 362 commands, with what each wrote, returned and left behind.
- `behaviour.ml`: what happens between requests (open documents, cancellation, packages),
  and the integer solver against another method.

A change that is meant to change an answer changes `corpus.txt` with it: `Y3_BLESS=1`
writes it anew (the command is in `tests/dune`). Read the diff, and say in the commit what
changed and why. `desktop/scene/tests/scenes.json` is the same for where things stand in the
building.

Visual changes are checked in the running application, not only by tests.

## CI

`.github/workflows/ci.yml` builds the engine and runs its whole suite on Linux and Windows
(the command line's on Windows only, where it was frozen), and builds and tests the Rust
crates on Windows, on every push to `main` and on pull requests.

## Icons and branding

`desktop/ide/assets/y3-logo.svg` is the logo: pale blue `#D4E1E8` and gold `#F3A805` on a
transparent background. Use it as it is; on light backgrounds put it on the Abyss tile,
`#000C18`. `cargo run --release -p y3-ide --example icons` (from `desktop/`) renders it
on that tile into `desktop/ide/assets/y3.ico` (16–256 px) and `desktop/ide/assets/y3-128.png`,
and with no tile into `docs/images/y3-icon.svg`. `desktop/ide/build.rs` embeds the icon and the version
information (`desktop/ide/y3-ide.rc`) in `y3-ide.exe`.

## Releases

A release is a tag `vX.Y.Z` with its entry in [CHANGELOG.md](../CHANGELOG.md), and the zip
`desktop/package.ps1` makes: the IDE, the `y3` command, the engine library, the examples and
the licence of everything in it. It needs nothing installed. The C runtime is linked in;
GMP stays a file of its own, as its licence (LGPL) asks, so that it can be replaced.

## Conventions

- The language changes in `engine/` only, with a test that fails without the change. The
  desktop never re-implements it.
- Display transformations never change an executable coordinate.
- A specification in `docs/spec/` changes with the behaviour it describes.
- Keep file moves apart from behaviour changes, in small commits.
