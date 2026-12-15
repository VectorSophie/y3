# Architecture

```mermaid
flowchart TB
  subgraph engine["engine/ (OCaml): the language"]
    doc[".y3 document"] --> parse["syntax · container<br/>documents and sentences"]
    parse --> space["space<br/>planes, volume, orientation"]
    parse --> sem["semantics<br/>elaboration, inference, typed HIR"]
    sem --> interp["runtime/interpreter<br/>the reference engine"]
    sem --> comp["compiler<br/>CFG → MIR → Y3BC"]
    comp --> vm["VM"]
    comp --> wasm["WebAssembly backend"]
    interp --> core["runtime/core<br/>spatial machine · effects · output barrier"]
    vm --> core
    wasm --> core
    core <--> temporal["temporal<br/>symbols, constraints, solver, graph"]
    editor["editor<br/>stable ids, commands, undo, services"] --> sem
    view["view<br/>cells as mathematics, executions, threads"] --> core
    api["api<br/>requests and answers as JSON"] --> editor
    api --> view
  end
  cli["engine/bin<br/>the y3 command"] --> sem
  cli -->|"y3 serve"| api
  subgraph desk["desktop/ (Rust): the IDE"]
    client["engine (y3-engine)<br/>the library, on a thread of its own"]
    scene["scene (y3-scene)<br/>massing, routes, typesetting, camera, wgpu"]
    ide["ide (y3-ide)<br/>GPUI window, editor, inspector, timeline"]
  end
  native["engine/native<br/>the engine as a C library"] --> api
  client --> native
  ide --> client
  ide --> scene
  vscode["desktop/vscode"] --> cli
```

## Pieces

| Path | What |
|---|---|
| `engine/lib/text`, `syntax` | Korean and Unicode text; the document parser (planes, cells, verse notation, the `※` section) and the sentence grammar |
| `engine/lib/space` | planes, the volume, the 24 orientations, the manifest |
| `engine/lib/semantics` | sentences into typed HIR, type inference and checking, the standard library, the host a program runs against |
| `engine/lib/temporal` | symbols, linear terms, the integer solver, the temporal graph |
| `engine/lib/runtime` | the spatial machine, the runtime core, the interpreter, foreign code, traces |
| `engine/lib/compiler` | CFG, MIR and its optimisations, Y3BC bytecode with its loader and verifier, the VM, the WebAssembly backend |
| `engine/lib/format`, `container` | the canonical formatter, projections; pack and unpack |
| `engine/lib/editor` | the model an editor works on: identities, structural commands, undo, source maps, services |
| `engine/lib/view` | what a program looks like, as facts and TeX, with no geometry |
| `engine/lib/api`, `json` | the engine protocol: one JSON request, one answer |
| `engine/lib/toolchain` | files, packages and `y3.lock`, replay logs |
| `engine/lib/legacy` | the first language, for `examples/legacy/` |
| `engine/bin` | the `y3` command |
| `engine/native` | the engine as a C library ([interface](internals/native-interface.md)) |
| `desktop/engine` | `y3-engine`: that library from Rust |
| `desktop/scene` | `y3-scene`: where cubes stand and routes run, mathematics typeset, camera, picking and a wgpu renderer; no UI toolkit, no language |
| `desktop/ide` | `y3-ide`: the GPUI application, the viewport as a DirectComposition visual |
| `desktop/vscode` | the VS Code extension, on `y3 serve` |
| `tests` | the frozen corpus, conformance fixtures with their outcomes and traces, the command line |

The specifications behind each layer are indexed in [the documentation](README.md).

## Principles

- **One semantics.** One parser and one semantic model, in OCaml. The three engines share
  the runtime core and must agree on every program in the corpus. Everything else asks:
  the IDE and the editor extension contain no Y3 parser, checker or interpreter.
- **Weird control flow, boring values.** Space and time are where Y3 is unusual. Values
  are conventional: value semantics, checked arithmetic, no null.
- **Time solves straight lines.** Every temporal sentence becomes a linear equation over
  integers or text, solved exactly with no search. A contradiction is `PARADOX`; an open
  answer is `AMBIGUOUS` and is never chosen.
- **The building is a projection.** Exploding, isolating and sectioning floors move and
  fade what is drawn, never an executable coordinate. Spatial edits are editor-model
  commands that change the source, so the text stays the only program.
- **Facts, then geometry, then paint.** The engine says what a cell is and did; the scene
  library decides where it stands and how its notation is set; the window only hosts it.
- **Effects pass one gate.** Every external effect goes through one function in the
  runtime core, which enforces capabilities and the output barrier and records or replays
  the run.
