# The move to OCaml

Y3's language was first written in TypeScript. In December 2026 it moved to OCaml
(`engine/`), chosen from working prototypes in OCaml and Haskell, for exact integers, exact
data types, native code and a C interface. The IDE and its renderer stayed in Rust. The
TypeScript engine, the browser workbench and the Node process the IDE used are on the
branch `archive/typescript`, with everything needed to run the comparison below again.

## How it was verified

The TypeScript engine was the oracle. Both answered one protocol, JSON requests by name,
and every answer was compared as a value. The cases came from what the repository had:
every `.y3` file, every string in the test suite (as a document where it has planes, as a
sentence regardless), generated programs, and seeded mutations of all of them. Compiling
added literals swapped for other types and ranges; bytecode and modules, damaged artifacts;
the editor, whole sessions with the model compared after each step.

| Stage | Cases |
|---|---|
| documents, sentences, declarations, types | 13,975 |
| spaces, formatting, pack and unpack, canonical text, floats | 27,287 |
| checking and compiling, with every listing and artifact byte for byte | 8,032 |
| runs on the three engines, with the whole trace | 14,917 |
| tampered and damaged artifacts | 2,672 |
| editor sessions, spatial edits, documentation, views | 9,237 |
| the first language | 3,732 |
| **all** | **79,852, 0 differ** |

Also 362 command lines (output, exit status, every file left behind), 47 conformance
fixtures against their golden files, and the building: cubes and routes equal to the old
ones on 5,105 programs. The TypeScript suite itself last ran at 1,740 of 1,742; the two
need a symbolic link and a file URL that Windows does not give it, and both behaviours are
tested in `tests/behaviour.ml`.

The requests, with a digest of each answer, are `tests/corpus.txt`. `dune test` holds the
engine to them ([development](../development.md#test)).

Afterwards, with every answer the same: the integer solver keeps its solutions instead of
rebuilding them (a chain of 200 unknowns in 17 ms, from 171), and a run no longer writes out
every version of every noun (5,000 products up to 100,000 bits in 83 ms, from 1,870).
122 digests were then frozen anew: the engine writes large and very small floats itself,
since the C library's `e+018` on Windows is `e+18` on Linux. The values are equal.

## Deliberate differences

Where the engine answers otherwise than the one before it, and why:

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
- **A foreign library with an export name that is not valid UTF-8** is a malformed library;
  it used to throw a TypeError from the decoder.
- **Bringing a named plane inline** keeps the 자료 declarations beside it. It used to drop
  them with the last definition.

Not carried over: a notation for assembling machine instructions by hand that one test used,
the npm package, and the browser workbench.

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
