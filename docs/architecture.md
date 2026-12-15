# Architecture

```mermaid
flowchart TB
  subgraph lang["the language: src/ (TypeScript)"]
    doc[".y3 document"] --> parse["language/<br/>document and sentence parsers"]
    parse --> space["space/<br/>planes, volume, orientation"]
    parse --> sem["semantics/ · types/ · ir/<br/>elaboration, inference, typed HIR"]
    sem --> interp["runtime/interpreter<br/>reference engine"]
    sem --> comp["compiler/<br/>CFG → MIR → Y3BC"]
    comp --> vm["runtime/vm"]
    comp --> wasm["compiler/wasm<br/>WebAssembly"]
    interp --> core["runtime/core<br/>spatial machine · effects · output barrier"]
    vm --> core
    wasm --> core
    core <--> temporal["temporal/<br/>symbols, constraints, solver, graph"]
    core <--> stdlib["stdlib/<br/>host and capabilities"]
    editor["editor/<br/>program model, stable ids, commands, services"] --> sem
  end
  subgraph desk["desktop/"]
    bridge["bridge/<br/>the runtime over stdio"]
    scene["scene/ (y3-scene)<br/>meshes, inscriptions, camera, picking, wgpu"]
    ide["ide/ (y3-ide)<br/>GPUI window, editor, DirectComposition"]
    vscode["vscode/<br/>custom editor"]
  end
  cli["cli/ · the y3 command"] --> sem
  web["web/workbench<br/>building model, massing, routes, notation, typesetting"] --> editor
  web --> core
  bridge --> web
  bridge --> editor
  ide --> bridge
  ide --> scene
  vscode --> bridge
```

## Pieces

| Path | What |
|---|---|
| `src/language` | the document parser (planes, cells, verse notation, the `※` section) and the sentence grammar |
| `src/space` | planes, the volume, the 24 orientations, the manifest |
| `src/semantics`, `src/types`, `src/ir` | elaboration of sentences into typed HIR, type inference and checking, stable identities |
| `src/temporal` | symbols, versions, linear terms, the solver (integer elimination with a Hermite form check), the temporal graph |
| `src/runtime` | the spatial machine, the reference interpreter, the VM, the WebAssembly host, effects and outcomes |
| `src/compiler` | CFG, MIR and its optimisations, Y3BC bytecode and its verifier, the WebAssembly backend |
| `src/stdlib` | the standard library and the host: stdout, stdin, files, clock, foreign libraries |
| `src/format`, `src/container` | the canonical formatter, projections, refactors; pack and unpack |
| `src/editor` | the program model an editor works on: identities, structural commands, undo, source maps, services |
| `src/cli`, `src/tools` | the `y3` command, packages and `y3.lock`, `y3 doc`, replay |
| `src/web` | the web workbench, and the notation the native IDE shares through the bridge: the building's model, massing, routes, face notation and typesetting |
| `src/v1` | the interpreter of the first language, for `examples/legacy/` |
| `desktop/bridge` | the TypeScript runtime as a process: one JSON request per line in, one reply out |
| `desktop/scene` | `y3-scene`: meshes, face inscriptions, routes, camera, picking and a wgpu renderer; no UI toolkit |
| `desktop/ide` | `y3-ide`: the GPUI application, gpui-kit's editor, the viewport as a DirectComposition visual |
| `desktop/vscode` | the VS Code extension, on the same bridge |
| `tests` | unit and differential tests, conformance fixtures with expected outcomes and traces |

The specifications behind each layer are indexed in [the documentation](README.md).

## Principles

- **One semantics, in TypeScript.** One parser and one semantic model. The engines share
  the runtime core, and differential tests keep the interpreter, VM and WebAssembly
  backend equal on every fixture and on generated programs. The desktop is written in
  Rust because its toolkit is, and never re-implements the language: it asks the bridge.
- **Weird control flow, boring values.** Space and time are where Y3 is unusual. Values
  are conventional: value semantics, checked arithmetic, no null.
- **Time solves straight lines.** Every temporal sentence becomes a linear equation over
  integers or text, solved exactly with no search. A contradiction is `PARADOX`; an open
  answer is `AMBIGUOUS` and is never chosen.
- **The building is a projection.** Exploding, isolating and sectioning floors move and
  fade what is drawn, never an executable coordinate. Spatial edits are editor-model
  commands that change the source, so the text stays the only program.
- **The renderer is independent of the window.** `y3-scene` draws into whatever texture a
  host provides; the GPUI host is one of them.
- **Effects pass one gate.** Every external effect goes through one function in the
  runtime core, which enforces capabilities and the output barrier and records or replays
  the run.
