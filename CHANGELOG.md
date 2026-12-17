# Changelog

## 1.0.0 (2026-12-17)

The first release of the second Y3: a language written in Korean sentences, laid out as
a building and run through space and time. It replaces the first language of 0.1, whose
programs still run.

- **The language.** Sentences are cells on floors, and a pointer walks through them.
  Present-tense sentences run. Past and future tense (`미정이다`, `였다`, `일 것이다`,
  `다음 X 때의`) state facts that are solved across the whole run, so a later sentence can
  decide what an earlier one printed. Values can be sent back to earlier steps, and loops
  can reach fixed points. A run ends in `HALT`, or says why it couldn't: `PARADOX`,
  `AMBIGUOUS`, `UNRESOLVED`, `VOID`, `STEP_LIMIT` or `FAULT`.
- **An ordinary core underneath.** Inferred static types, overflow-checked integers,
  records, tagged unions, arrays, functions (callable floors), modules and a standard
  library.
- **Three engines.** A reference interpreter, a bytecode VM (the default) and a
  WebAssembly backend, held to the same answers by the test suite. Calling C code compiled
  to WebAssembly, permissions for effects, and recording and replaying runs exactly.
- **The `y3` command.** `run`, `trace`, `check`, `fmt`, `test`, `build`, `doc`, `lock`,
  `serve`, `pack`, `unpack`, and views of each compiler stage.
- **The IDE, for Windows.** The program as a 3D building beside its source: the operation
  typeset on each cube's roof, the values at the playhead on its sides, blue ribbons for
  execution and vermilion ones for time. Floors can be pulled apart, isolated or cut
  through. Editing works both ways: drag a cube and the source changes, edit the source and
  the building follows. An inspector, a timeline, light and dark themes. Nothing to install.
- **VS Code (experimental).** Diagnostics, colours by meaning, hover, go to definition,
  references, rename, completion and formatting, from the `y3` command.
- **Packages.** Downloads for Windows, Linux and macOS, and `opam install y3`.
- **Experimental notation.** Verse notation (sentences written as lines of a poem) and
  spoken arithmetic (`더하기`, `곱하기`).
- The engine is now one OCaml implementation. It replaces the TypeScript one and its npm
  package, and was checked against it on every request in the test corpus.

## 0.1.0 (2026-04-17)

The first language: one line per cell in a 3D grid, with a CLI to validate, run and
trace programs, packaged for npm. Its documents are on the branch `archive/docs-history`.

## 0.0.0 (2026-04-17)

The first deterministic toolchain.
