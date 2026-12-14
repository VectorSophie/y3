# Y3 documentation

**The language (v2), as built.** `spec/space-and-time.md` is the accepted design; each
milestone document below specifies one layer of it and is kept current.

| Document | Covers |
|---|---|
| [v2-space-and-time](spec/space-and-time.md) | The design: documents and planes, the spatial machine, tense as constraint |
| [v2-present-tense](spec/present-tense.md) | M2: the sentences that execute |
| [v2-temporal-core](spec/temporal-core.md) | M3: 미정, 였다, 일 것이다, and the solver |
| [v2-temporal-cycles](spec/temporal-cycles.md) | M4: channels, fixed points, time anchors |
| [v2-typed-core](spec/typed-core.md) | M5: the typed IR and colon calls |
| [v2-language-core](spec/language-core.md) | M6: callable planes, records, sums, arrays, modules |
| [v2-runtime-model](spec/runtime-model.md), [v2-standard-library](spec/standard-library.md) | M7: values, numeric types, the standard library |
| [v2-compiler-pipeline](internals/compiler-pipeline.md), [v2-bytecode](internals/bytecode.md), [v2-toolchain](toolchain.md) | M8: CFG, MIR, bytecode, the `y3` command |
| [v2-systems-boundary](spec/systems-boundary.md), [v2-ffi](spec/ffi.md), [v2-wasm](internals/wasm.md), [v2-replay](spec/replay.md) | M9: foreign code, WebAssembly, capabilities, replay |
| [v2-editor-model](internals/editor-model.md), [v2-source-mapping](internals/source-mapping.md), [v2-lsp-services](internals/lsp-services.md) | M10: stable ids, structural edits, source maps, semantic services |

**Direction.** [design.md](design.md) holds the December 2026 revival: what was
tried, the notation and IDE decisions, and the questions still open for the owner.
The native IDE is described in [`../desktop/README.md`](../desktop/README.md).

**History.** [`v1/`](v1/) is the first language (one line per cell, still run by
`y3 run` on v1 files); its `language-spec-v2.md` is a v1 revision, not Y3 v2.
[`history/`](history/) keeps the two proposals that led to v2: the design review and
삼차각설계도. Archived code is on the branches `archive/desktop-experiments` (Floem and
the earlier desktop viewers) and `archive/serpent`.
