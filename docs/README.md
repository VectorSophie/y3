# Y3 documentation

## Start here

- [Getting started](getting-started.md): install, a first program, the Korean words you
  need, space, time and how a run can end.
- [The toolchain](toolchain.md): every `y3` command, tests, packages, bytecode,
  WebAssembly, recording and replaying runs.
- [The IDE](ide.md): reading the building, the controls, the VS Code extension.

## The language

The reference, one topic per page. [Space and time](spec/space-and-time.md) is the overview
the others fill in.

| Page | What it covers |
|---|---|
| [Space and time](spec/space-and-time.md) | the big picture: files and floors, how the pointer moves, tense, worked examples |
| [Sentences that run](spec/present-tense.md) | every present-tense sentence: assigning, adding, printing, turning, moving, loops, conditions |
| [Unknowns and the past and future](spec/temporal-core.md) | 미정, 였다, 일 것이다, and how they are solved |
| [Loops through time](spec/temporal-cycles.md) | sending values back in time, fixed points, named moments |
| [Types](spec/typed-core.md) | how types are inferred, and calling functions with a colon |
| [Functions, records and modules](spec/language-core.md) | callable floors, records, tagged unions, arrays, modules |
| [Values and effects](spec/runtime-model.md) | integer and float types, overflow, comparisons, when output happens |
| [The standard library](spec/standard-library.md) | every built-in call |
| [Calling C](spec/ffi.md) | `외부` declarations and C code compiled to WebAssembly |
| [Effects and replay](spec/replay.md) | permissions for effects, recording a run and replaying it |
| [Safety boundaries](spec/systems-boundary.md) | what is guaranteed around foreign code, WebAssembly and the host |

## Working on Y3

- [Architecture](architecture.md): the pieces and how they fit.
- [Design](design.md): the main decisions and why, experiments, open proposals.
- [Development](development.md): building, testing, releasing.
- [Contributing](../CONTRIBUTING.md) · [Security](../SECURITY.md) · [Changelog](../CHANGELOG.md)

How the engine works inside, for contributors:

| Page | What it covers |
|---|---|
| [The compiler pipeline](internals/compiler-pipeline.md) | from checked program to the three engines |
| [Bytecode and the VM](internals/bytecode.md) | the bytecode format and its checks |
| [The WebAssembly backend](internals/wasm.md) | compiling bytecode to WebAssembly |
| [The editor model](internals/editor-model.md) | how edits keep each cell's identity, and undo |
| [Source mapping](internals/source-mapping.md) | from a cell to the code it became and what it did |
| [Editor services](internals/lsp-services.md) | go to definition, references, rename, hover |
| [From program to building](internals/notation.md) | how the IDE lays out and typesets a program |
| [The engine as a library](internals/native-interface.md) | the C interface the IDE uses |
| [The move to OCaml](internals/engine-migration.md) | how the engine was checked against the TypeScript one before it |

Background: [related languages and ideas](research/reference-models.md) (Esterel, Lustre,
the Tardis monad, Oz, constraint logic programming, closed timelike curves, 아희).

Older material lives on branches. `archive/docs-history` has the first language (one
line per cell; `y3 run` still runs its programs in `examples/legacy/`) and the two
proposals that led to today's language. `archive/typescript`,
`archive/desktop-experiments` and `archive/serpent` hold retired code.
