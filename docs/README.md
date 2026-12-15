# Y3 documentation

## Use it

- [Getting started](getting-started.md): install, a first program, space, time and outcomes.
- [The toolchain](toolchain.md): the `y3` command, packages, tests, bytecode, WebAssembly, replay.
- [The IDE](ide.md): reading the building, controls, the VS Code extension, limits.

## The language

[Space and time](spec/space-and-time.md) is the design; each document below specifies
one layer of it, as built.

| Document | Covers |
|---|---|
| [Space and time](spec/space-and-time.md) | documents and planes, the spatial machine, tense as constraint, outcomes |
| [The present tense](spec/present-tense.md) | the sentences that execute |
| [The temporal core](spec/temporal-core.md) | 미정, 였다, 일 것이다, and the solver |
| [Temporal cycles](spec/temporal-cycles.md) | channels, fixed points, time anchors |
| [The typed core](spec/typed-core.md) | the typed IR, inference, colon calls |
| [The language core](spec/language-core.md) | callable planes, records, sums, arrays, modules |
| [The runtime model](spec/runtime-model.md) | values, numeric types, effects and the output barrier |
| [The standard library](spec/standard-library.md) | every built-in namespace and call |
| [The systems boundary](spec/systems-boundary.md) | what holds on each side of foreign code, WebAssembly and the host |
| [Foreign functions](spec/ffi.md) | 외부 declarations and the wasm32 C ABI |
| [Effects and replay](spec/replay.md) | the effect gate, capabilities, recording and replaying runs |

## Understand it

- [Architecture](architecture.md): the pieces, how they connect, and the principles.
- [Design](design.md): the decisions and what each rests on, experimental additions,
  open proposals.

## Internals

| Document | Covers |
|---|---|
| [The compiler pipeline](internals/compiler-pipeline.md) | CFG, MIR, optimisations, the three engines |
| [Bytecode and the VM](internals/bytecode.md) | the Y3BC format, its verifier and versions |
| [The WebAssembly backend](internals/wasm.md) | compiling Y3BC to WebAssembly |
| [The editor model](internals/editor-model.md) | stable identities, structural edits, undo |
| [Source mapping](internals/source-mapping.md) | from a cell to HIR, MIR, bytecode and a run |
| [Semantic services](internals/lsp-services.md) | definition, references, rename, hover |
| [From program to building](internals/notation.md) | massing, bands, faces and typesetting |
| [The engine as a library](internals/native-interface.md) | the C interface, threads, cancelling, the requests |
| [The migration to OCaml](internals/engine-migration.md) | how the engine was verified against the one before it |

## Work on it

- [Development](development.md): building, testing, icons, releases.
- [Contributing](../CONTRIBUTING.md) · [Security](../SECURITY.md) · [Changelog](../CHANGELOG.md)

## Research

- [Reference models](research/reference-models.md): Esterel, Lustre, the Tardis monad,
  Oz, constraint logic programming, closed timelike curves, 아희.

## History

- [`history/first-language/`](history/first-language/): the first language, one line per cell. `y3 run` still
  runs its programs (`examples/legacy/`). Its `language-spec-v2.md` is a revision of that
  language, not today's.
- [The design review](history/design-review.md) and
  [삼차각설계도](history/samchagak.md): the two proposals that led to today's language.
- Archived code is on branches: `archive/typescript` (the engine before OCaml, and the
  browser workbench), `archive/desktop-experiments` (the Floem host and the earlier desktop
  viewers) and `archive/serpent` (a shelved rendering of the run).
