# Moving the language engine to OCaml

Y3's language engine is moving from TypeScript (`src/`) to OCaml (`engine/`), chosen from
the comparative prototypes in `y3-lab` (OCaml, Haskell; Zig from source). The TypeScript
engine stays the reference oracle until every component below has parity; then the OCaml
engine becomes authoritative and the TypeScript one is archived. The GPUI IDE and the wgpu
renderer stay in Rust.

## How parity is checked

Both engines answer the same **engine protocol**: JSON requests by name (`parseDocument`,
`parseSentence`, …), answered in the shapes of the TypeScript API. `tests/parity/oracle.ts`
answers with the TypeScript engine, `y3-engine serve` with the OCaml one, and
`tests/parity/run.ts` compares every answer as a JSON value. Numbers JSON cannot carry are
tagged the same way on both sides (`{"$bigint": "…"}`, `{"$number": "NaN"}`).

The cases come from what the repository already has: every `.y3` file, every string
literal in the test suite (as a document where it has planes, as a sentence regardless),
seeded generated programs (`tests/program-generator.ts`) and seeded mutations of all of
them, which make the malformed inputs. For compilation, well-formed programs also get
literals swapped for ones of other types and ranges, which reach the type checker's error
paths; a program's modules and foreign libraries are the files beside it. Later stages add bytecode and wasm
bytes, editor operations and the recorded engine calls of the whole vitest suite.

    npx tsx tests/parity/run.ts            # every case; exit 1 on any difference

The same protocol is the engine's interface everywhere: the C library the native IDE
loads, the browser build and the CLI all speak it, so every front end sees one semantics.

## Layout

```
engine/
  lib/text      y3.text: Unicode classes as ECMAScript reads them, UTF-16 positions, Korean
  lib/syntax    y3.syntax: document and sentence grammars, declarations, diagnostics
  lib/space     y3.space: orientations, planes and the volume, the manifest (TOML 1.0)
  lib/format    y3.format: display width, projections, canonical text, the formatter, refactors
  lib/container y3.container: loading documents, pack and unpack
  lib/binary    y3.binary: SHA-256, the WebAssembly binary format
  lib/semantics y3.semantics: values, numeric types, types and checking, HIR, the
                standard library, elaboration, foreign declarations, compiled programs
  lib/temporal  y3.temporal: symbolic terms, the exact linear solver, the store, the graph
  lib/runtime   y3.runtime: the spatial machine, the runtime core, the HIR interpreter,
                replay payloads, foreign libraries (opam `wasm`)
  lib/api       y3.api: the engine protocol
  bin           y3-engine (serve)
```

Further libraries follow the dependency order of `src/` (computed from its imports; its two
cycles, `stdlib` with `ir/callables` and `bytecode` with `verify-types`, become one library
each).

## Components

Status: **done** (differential parity), **partial**, **todo**. Nothing is dropped
silently: a component that will not move says why.

| Area | TypeScript | OCaml | Status | Verified by |
|---|---|---|---|---|
| Korean morphology | `language/korean` | `text/korean` | done | particle lint in every sentence case |
| Diagnostics | `language/diagnostics` | `syntax/diagnostic` | done | every document case |
| Document AST and parser | `language/ast`, `document-parser` | `syntax/ast`, `document_parser` | done | 2,681 documents incl. mutations |
| Sentence AST and parser | `language/sentence-ast`, `sentence-parser` | `syntax/sentence_ast`, `sentence_parser` | done | 7,392 sentences incl. mutations |
| ※ declarations | `language/declarations` | `syntax/declarations` | done | 2,061 cases |
| Orientations | `space/orientation` | `space/orientation` | done | all 24, every turn and relative direction |
| Planes and volume | `space/plane`, `volume` | `space/volume` | done | `loadDocument`, 3,757 cases |
| Manifest | `space/manifest` (smol-toml) | `space/manifest`, `space/toml` (otoml grammar) | done | 110 manifest probes, front-matter mutations |
| Formatter, projections, width | `format/formatter`, `projection`, `width` | `format/*` | done | 5,480 formats in every projection and notation |
| Canonical cells, declarations, renames | `format/canonical` | `format/canonical` | done | 5,722 cases |
| Plane refactors | `format/refactor` | `format/refactor` | done | 4,616 extract and inline cases |
| Documents, pack and unpack | `container/*` | `container/*` | done | 4,242 cases |
| Float text | `semantics/values` `formatFloat` | `text/number_text` | done | 1,642 values, both widths |
| Values, numeric types, faults | `semantics/values`, `numeric`, `fault` | `semantics/value`, `numeric`, `fault` | done | every run; arithmetic and conversions at each type's boundaries |
| Elaboration, programs, modules | `semantics/elaborate`, `program` | `semantics/elaborate`, `program` | done | `compileSource`, 5,169 cases: every document, mutations, retyped literals, imports |
| HIR | `ir/hir`, `ir/program` | `semantics/hir`, `program` | done | the whole typed HIR is compared in every `compileSource` case |
| Callables, identities, printing | `ir/callables`, `identity`, `print` | `semantics/stdlib` | partial | resolution and signatures done; identities and printing with the editor |
| Types and checking | `types/*` | `semantics/types`, `check` | done | 160 mismatches, 61 ranges, kinds, temporal sorts, coverage in `compileSource` |
| Temporal terms, solver, store, graph | `temporal/*` | `temporal/*` (solver from y3-lab) | done | `runSource`: 81 paradoxes, 566 constraints, 430 resolutions |
| Spatial machine, effects, outcomes | `runtime/core`, `machine`, `movement`, `outcomes`, `program-outcome` | `runtime/machine`, `core` | done | `runSource`, 7,978 runs: every outcome and every effect kind, compared whole |
| Trace text, exit codes | `runtime/trace`, `program-trace`, `program-outcome` | `runtime/trace_text` | done | every run; the conformance golden files directly |
| Interpreter and evaluation | `runtime/interpreter`, `evaluate` | `runtime/interpreter`, `evaluate` | done | `runSource` |
| Replay | `runtime/core` (replay), `payload` | `runtime/core`, `payload` | done | each foreign and host-effect program replayed: same log, a dropped event, a forged result |
| CFG, MIR, optimisations, MIR type check | `compiler/cfg`, `mir`, `optimize`, `verify-types` | | todo | |
| Y3BC bytecode, assembly, VM | `compiler/bytecode`, `compile`, `runtime/vm`, `instructions`, `assembly` | | todo | |
| WebAssembly backend and host | `compiler/wasm`, `runtime/wasm-binary`, `wasm-host` | `binary/wasm_binary` (reading, encoding) | partial | library interfaces checked in `compileSource` (FFI example) |
| Foreign functions, sandbox | `runtime/ffi` | `semantics/ffi`, `runtime/ffi_runtime` (the WebAssembly reference interpreter) | done | every program of `tests/ffi.test.ts`, plus each kind of trap; bytecode tampering with the VM |
| Standard library, in-memory host | `stdlib/*` | `semantics/stdlib`, `host`, `callable` | done | 2,235 generated calls to every pure function; every effect, with each capability denied |
| Editor model, identities, commands, undo, events | `editor/model`, `commands`, `structure`, `events`, `invariants` | | todo | |
| Semantic services | `editor/services` | | todo | |
| Tools: doc, replay, sha256 | `tools/*` | `binary/sha256` | partial | library hashes in `compileSource` |
| CLI, packages, y3.lock | `cli.ts`, `cli/*` | | todo | |
| First-language interpreter | `v1/*` | | todo | |
| npm package API | `index.ts`, `v2.ts` | | todo | decided at the switch |
| Native IDE integration | `desktop/bridge` (Node) | C library | todo | |
| Web workbench | `web/*` | browser build | todo | |
| VS Code view | `desktop/vscode` (bridge) | | todo | |

The workbench's building model, massing, routes, face notation and typesetting
(`src/web/workbench`) are display layers, not language semantics, but the native IDE
reaches them through the Node bridge today. Removing the bridge needs a home for each:
see *Open decisions*.

## Compatibility notes

Deliberate differences, each with its reason:

- **Characters outside the Basic Multilingual Plane in error positions.** TypeScript
  indexes UTF-16 code units, so a parse error *at* an astral character (an emoji where a
  cell was expected) quotes half of a surrogate pair and points into the middle of it. The
  OCaml engine quotes the whole character and points at its end. Positions everywhere else
  are UTF-16 columns, as before.
- **TOML error messages.** The manifest's Y3M001 diagnostic quotes the TOML reader's own
  explanation, which differs between readers; which manifests are invalid does not.
- **Lowercasing plane names** (pack's check for names that collide on case-insensitive
  file systems) has no Final_Sigma rule, so a word-final Σ folds to σ rather than ς.
- **Array lengths in type expressions** beyond the native integer range (`[Int; 10^20]`)
  are refused where TypeScript kept an inexact float. No such length is meaningful.
- **Deep recursion inside a foreign library** faults at 1,000 nested calls, where V8
  allows about ten times that: the reference interpreter walks its whole stack on every
  step. It is also much slower than a JIT. Both matter only to libraries that do heavy
  work; an embedded JIT would lift them.

## Found while porting

Behaviour kept for parity, to be fixed after the switch as ordinary changes with tests:

- `inlinePlane` removes the ※ section when its last definition goes, dropping any 자료
  declarations in it.

- A foreign library with an export name that is not valid UTF-8 makes TypeScript throw a
  TypeError from its decoder; the OCaml engine reports it as a malformed library.

## Open decisions

- **The workbench display layers in the native IDE** (massing, routes, notation, and
  MathJax typesetting of the faces) without Node.
