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
  lib/json      y3.json: the engine's structures as JSON, and JSON text as ECMAScript writes it
  lib/compiler  y3.compiler: spatial CFG, MIR, optimiser, Y3BC, verifier, VM, wasm backend
  lib/editor    y3.editor: documents with identities, transactions, undo, language services
  lib/toolchain y3.toolchain: the real host, package resolution and the lock, replay logs
  lib/legacy    y3.legacy: the first language
  lib/api       y3.api: the engine protocol
  bin           y3 (the command line) and y3-engine (the protocol alone, for the tests)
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
| HIR and its listing | `ir/hir`, `ir/program`, `ir/print` | `semantics/hir`, `program`, `hir_text` | done | the whole typed HIR in every `compileSource` case; golden IR files |
| Callables, identities | `ir/callables`, `identity` | `semantics/standard_library`, `syntax/ids` | done | every call and every session |
| Types and checking | `types/*` | `semantics/types`, `check` | done | 160 mismatches, 61 ranges, kinds, temporal sorts, coverage in `compileSource` |
| Temporal terms, solver, store, graph | `temporal/*` | `temporal/*` (solver from y3-lab) | done | `runSource`: 81 paradoxes, 566 constraints, 430 resolutions |
| Spatial machine, effects, outcomes | `runtime/core`, `machine`, `movement`, `outcomes`, `program-outcome` | `runtime/machine`, `core` | done | `runSource`, 7,978 runs: every outcome and every effect kind, compared whole |
| Trace text, exit codes | `runtime/trace`, `program-trace`, `program-outcome` | `runtime/trace_text` | done | every run; the conformance golden files directly |
| Interpreter and evaluation | `runtime/interpreter`, `evaluate` | `runtime/interpreter`, `evaluate` | done | `runSource` |
| Replay | `runtime/core` (replay), `payload` | `runtime/core`, `payload` | done | each foreign and host-effect program replayed: same log, a dropped event, a forged result |
| CFG, MIR, optimisations, MIR type check | `compiler/cfg`, `mir`, `optimize`, `verify-types` | `compiler/cfg`, `mir`, `optimize`, `verify` | done | 2,871 builds: every listing compared as text |
| Y3BC bytecode, VM | `compiler/bytecode`, `compile`, `runtime/vm` | `compiler/bytecode`, `executable`, `vm` | done | byte-identical artifacts; 5,680 VM runs; 1,922 tampered artifacts |
| Machine assembly | `runtime/assembly`, `instructions` | none | not moved | a notation only `tests/machine.test.ts` used; the machine is checked by every run |
| WebAssembly backend and host | `compiler/wasm`, `runtime/wasm-binary`, `wasm-host` | `compiler/wasm_backend`, `binary/wasm_binary` | done | byte-identical modules; 1,268 runs |
| Foreign functions, sandbox | `runtime/ffi` | `semantics/ffi`, `runtime/ffi_runtime` (the WebAssembly reference interpreter) | done | every program of `tests/ffi.test.ts`, plus each kind of trap; bytecode tampering with the VM |
| Standard library, in-memory host | `stdlib/*` | `semantics/standard_library`, `host`, `callable` | done | 2,235 generated calls to every pure function; every effect, with each capability denied |
| Editor model, identities, commands, undo, events, sidecar | `editor/model`, `commands`, `structure`, `events`, `invariants` | `editor/*` | done | 822 editing sessions, the whole model compared after every step |
| Semantic services | `editor/services` | `editor/services` | done | symbols, definitions, references, hover, completion, tokens and renames in the sessions |
| Tools: doc, sha256 | `tools/doc`, `sha256` | `semantics/documentation`, `binary/sha256` | done | 822 modules; library hashes |
| Replay logs | `tools/replay` | `toolchain/replay` | done | recorded, replayed and refused through both command lines |
| CLI, packages, y3.lock | `cli.ts`, `cli/*` | `bin/y3`, `toolchain/*` | done | 362 commands through both (`tests/parity/cli.ts`); git packages by the engine's own tests |
| First-language interpreter | `v1/*` | `legacy/legacy` | done | 3,732 programs: examples, tests, random and mutated |
| npm package API | `index.ts`, `v2.ts` | | todo | decided at the switch |
| Native IDE integration | `desktop/bridge` (Node) | C library | todo | |
| Web workbench | `web/*` | none | retiring | archived once the native IDE has its own scene, notation and engine |
| VS Code view | `desktop/vscode` (bridge) | | todo | |

The browser workbench is no longer a product: the native IDE is the one Y3 application.
Its building model, massing, routes, face notation and typesetting
(`src/web/workbench`) still reach the native IDE through the Node bridge, so each moves to
the shared Rust scene library (typesetting to a native layout engine) before the workbench
and the bridge are archived. Program structure, meaning, traces and edits come from OCaml;
Rust only arranges and draws them.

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
- **The bytecode loader checks the shape of every field.** The TypeScript loader trusts it,
  so a malformed artifact could crash it, or run with nonsense in its debug map and trace
  (missing sentences, positions that are not numbers, an `anchorRead` at `now` that skips
  the temporal check). The OCaml loader refuses each with a reason. No artifact a compiler
  wrote is affected, and nothing TypeScript refuses is accepted.
- **File errors are worded by the host.** An `FsError` has the same kind; its text quotes the
  path the program gave, where Node quoted an absolute one on Windows, or none at all.
- **Command-line usage errors** (an unknown option, a missing file) are worded by each
  argument parser, with exit status 1 in both. `y3 serve` is new: the engine protocol.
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

## Foreign code: which WebAssembly runtime

The engine runs foreign libraries in the specification's reference interpreter (the `wasm`
opam package, OCaml). Measured against two others on one module:

| | 1,000,000-iteration loop | fib(22) | size | to build |
|---|---|---|---|---|
| reference interpreter | 3,600 ms | 1,560 ms | in the engine | opam |
| wasmi 2.0 | 5.9 ms | 1.3 ms | 2.1 MB | Rust, 17 crates |
| Wasmtime 51 | 1.6 ms | 0.2 ms | 11.1 MB | Rust, 101 crates |

It stays for now: a short call costs microseconds, its semantics are the specification's,
and the engine builds with opam alone. A program that computes heavily in foreign code is
the reason to change it, and wasmi the first to try: small, interpreted (so nothing writes
executable memory), under MIT or Apache-2.0.

## Where it stands (2026-12-15)

Done on `ocaml-engine`: the engine at parity (79,852 cases, 0 differ; 362 commands); the C
library (`engine/native`) and its Rust client (`desktop/engine`); the scene in Rust
(`desktop/scene`: massing and routes equal to the Node bridge's on 5,105 programs,
mathematics by formel with STIX Two); the IDE on both, with no Node; the VS Code extension
on `y3 serve`; `dune test` (frozen corpus, fixtures, command line, behaviour).

Left: the extension's test in the real editor (`desktop/vscode/test.js`); packaging, with licences, and
a run without toolchains; CI for OCaml and Rust; archiving the TypeScript engine, the
workbench and `desktop/bridge`; the README and the user documentation, which still describe
them.
