# The toolchain

Everything is one command, `y3`.

| Command | Does |
|---|---|
| `y3 run <file> [--engine vm\|hir\|wasm] [--record r.y3r \| --replay r.y3r [--force]]` | run a program (or a built `.y3b` / `.wasm`); record its effects, or replay a recording ([replay](spec/replay.md)) |
| `y3 trace <file> [--engine vm\|hir\|wasm]` | run it, printing every step |
| `y3 check <file>` | check the layout, sentences, names and types without running anything |
| `y3 fmt <file> [-w] [--check] [-p flat\|perspective\|strong]` | format it the standard way |
| `y3 test [paths…] [--engine vm\|hir]` | run every program that has a `[test]` table and check its output |
| `y3 build <file> [-o out] [--target y3bc\|wasm]` | compile to bytecode ([format](internals/bytecode.md)) or WebAssembly ([backend](internals/wasm.md)) |
| `y3 doc [<file>] [--json] [--std]` | show a module's documentation, or the standard library's |
| `y3 lock <file>` | pin git imports in `y3.lock` |
| `y3 serve` | answer engine requests from an editor, one JSON line each |
| `y3 ir`, `y3 cfg`, `y3 mir [--optimized]`, `y3 bytecode` | show each compiler stage |

The inspection commands are for debugging; nothing requires them.

## Engines

`y3 run` compiles source down to bytecode and runs it on the VM, so it runs exactly
what `y3 build` would write. `--engine hir` runs the HIR interpreter, the reference
implementation. `--engine wasm` compiles that bytecode to WebAssembly and runs it
through the same runtime core; a `.wasm` artifact always runs on it.

Programs that declare foreign libraries (`[foreign]`, `docs/spec/ffi.md`) read them, from
inside the program's directory only, when they are checked, built and run. `y3 test`
runs each test with its own directory as the library root. All three engines give the same
results; the test suite holds them to that on every example and on thousands of generated
programs.

## Editors

Editors don't parse the command's output. They keep the engine open, as a library
([native interface](internals/native-interface.md)) or as a process (`y3 serve`, one JSON
request and answer per line), and ask it for diagnostics, edits, undo, builds, runs, go to
definition, rename and the rest ([editor model](internals/editor-model.md)).

## Tests

A test is an ordinary program whose manifest says what it should do:

```toml
[test]
output = ["42"]        # the expected stdout lines (optional)
status = "HALT"        # the expected outcome (default HALT)
stdin = "21\n"         # standard input (optional)
```

`y3 test` finds every `.y3` file under the given paths (default `.`), skipping dot
directories and `node_modules`. It runs each one that has a `[test]` table, prints
`ok` or `FAIL` per file, and exits with 1 if any failed.

## fmt

`fmt` is canonical and idempotent (`fmt(fmt(x)) = fmt(x)`, a property test). It never
changes meaning:

- **Layout:** whitespace, ※-section order, and depth indentation by projection. The
  projection is presentation only: every projection parses back to the same document.
- **Declarations:** `자료 점 = { 가로: i64, 세로: i64 }`, `자료 모양<T> = 원(T) | 빈것`.
- **Signatures:** `(수: i64, 밑: i64) → i64`, `→ (i64, i64)`, no arrow for Unit.
- **Cells:**
  - one space after each comma in a call;
  - named arguments as `가로=3`;
  - match arms as `패턴 → 값`;
  - numeric literals without leading zeros, and floats as the shortest text that reads
    back at their width (`1.50f32` → `1.5f32`).

  Text and rune literals are never touched. A rewritten cell is kept only if it parses
  to exactly the same sentence; otherwise the cell is written as it was.
- **Declarations and signatures that do not parse** are kept as written, so that
  `check` can report them.

Orthography (particle allomorphs) is still linted, not rewritten.

## Modules and packages

```toml
[imports]
"기하" = "lib/geometry.y3"                                          # local, relative to this file
"원격" = { git = "https://example.org/lib.git", ref = "main", path = "lib.y3" }
```

- **Locked.** A git import resolves only through `y3.lock`, which pins each
  `(git url, ref)` to a 40-hex commit. A build with an unlocked git import fails with
  "run 'y3 lock' to pin it". A build never follows a moving branch.
- **`y3 lock`** fetches, resolves refs to commits and writes the lock. The lock is
  written deterministically: sorted, one entry per line.
- **Cache.** Repositories are cloned bare into `.y3/cache/` and reused. A relative
  import inside a git module stays in that repository at that commit.
- **Canonical names.** A git module is named `git+<url>@<rev>#<path>`.
- **No registry.** Package resolution lives in `toolchain/packages.ml`, behind the
  resolver the language is given. The language never sees a URL.
