# Y3 documentation

**The language (v2), as built.** `v2-space-and-time.md` is the accepted design; each
milestone document below specifies one layer of it and is kept current.

| Document | Covers |
|---|---|
| [v2-space-and-time](v2-space-and-time.md) | The design: documents and planes, the spatial machine, tense as constraint |
| [v2-present-tense](v2-present-tense.md) | M2: the sentences that execute |
| [v2-temporal-core](v2-temporal-core.md) | M3: 미정, 였다, 일 것이다, and the solver |
| [v2-temporal-cycles](v2-temporal-cycles.md) | M4: channels, fixed points, time anchors |
| [v2-typed-core](v2-typed-core.md) | M5: the typed IR and colon calls |
| [v2-language-core](v2-language-core.md) | M6: callable planes, records, sums, arrays, modules |
| [v2-runtime-model](v2-runtime-model.md), [v2-standard-library](v2-standard-library.md) | M7: values, numeric types, the standard library |
| [v2-compiler-pipeline](v2-compiler-pipeline.md), [v2-bytecode](v2-bytecode.md), [v2-toolchain](v2-toolchain.md) | M8: CFG, MIR, bytecode, the `y3` command |
| [v2-systems-boundary](v2-systems-boundary.md), [v2-ffi](v2-ffi.md), [v2-wasm](v2-wasm.md), [v2-replay](v2-replay.md) | M9: foreign code, WebAssembly, capabilities, replay |
| [v2-editor-model](v2-editor-model.md), [v2-source-mapping](v2-source-mapping.md), [v2-lsp-services](v2-lsp-services.md) | M10: stable ids, structural edits, source maps, semantic services |

**Direction.** [direction.md](direction.md) holds the December 2026 revival: what was
tried, the notation and IDE decisions, and the questions still open for the owner.
The native IDE is described in [`../desktop/README.md`](../desktop/README.md).

**History.** [`v1/`](v1/) is the first language (one line per cell, still run by
`y3 run` on v1 files); its `language-spec-v2.md` is a v1 revision, not Y3 v2.
[`history/`](history/) keeps the two proposals that led to v2: the design review and
삼차각설계도. Archived code is on the branches `archive/desktop-experiments` (Floem and
the earlier desktop viewers) and `archive/serpent`.
