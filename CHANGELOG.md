# Changelog

## Unreleased

The second language, written in Korean sentences and run in space and time.

- **Language.** Planes of sentence cells stacked into floors; present tense executes,
  past and future tense (`미정이다`, `였다`, `일 것이다`, `다음 X 때의`) constrain and are
  solved across the run; channels and fixed points; outcomes `HALT`, `PARADOX`,
  `AMBIGUOUS`, `UNRESOLVED`, `VOID`, `STEP_LIMIT`, `FAULT`.
- **Core.** Inferred static types, records, sums, arrays, callable planes, modules and a
  standard library; checked fixed-width arithmetic.
- **Engines.** The reference interpreter, a bytecode VM and a WebAssembly backend;
  foreign functions over the wasm32 C ABI; capabilities; recording and replay.
- **Toolchain.** `y3 check`, `fmt`, `build`, `test`, `doc`, `lock`, `ir`, `cfg`, `mir`,
  `bytecode`, `pack`, `unpack`, `serve`.
- **OCaml.** The language is one OCaml implementation, as a command, a library and a C
  library. It replaces the TypeScript one, which it was verified against
  (`docs/internals/engine-migration.md`), and the npm package.
- **Notation (experimental).** Verse notation and spoken arithmetic.
- **IDE.** A native IDE for Windows (GPUI and wgpu): the program as a building with typeset
  faces, execution and time ribbons, floors that explode, isolate and section, editing
  in both directions, an inspector and a timeline; Porcelain and Abyss. It needs nothing
  installed. An experimental VS Code extension for the language. The browser workbench is retired.

## 0.1.0 (2026-04-17)

The first language: one line per cell in a 3D grid, with a CLI to validate, run and
trace programs, packaged for npm. Its documents are in `docs/history/first-language/`.

## 0.0.0 (2026-04-17)

The first deterministic toolchain.
