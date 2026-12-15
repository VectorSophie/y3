// The TypeScript engine behind the engine protocol (engine/lib/api): the same requests
// by name, answered in the same JSON. The OCaml engine is checked against these answers.
import type { DocumentAst } from "../../src/language/ast";
import { parseDocument, normalizeCellText } from "../../src/language/document-parser";
import { parseSentence } from "../../src/language/sentence-parser";
import { DeclarationError, parseForeignDeclaration, parseSignature, parseType, parseTypeDeclaration } from "../../src/language/declarations";

import { loadDocument } from "../../src/container/document";
import { packDocument, unpackDocument } from "../../src/container/pack";
import { canonicalCell, canonicalDeclaration, canonicalSignature, renameTypeIn } from "../../src/format/canonical";
import { formatDocument, type FormatOptions } from "../../src/format/formatter";
import { extractPlane, inlinePlane } from "../../src/format/refactor";
import { displayWidth } from "../../src/format/width";
import { formatFloat } from "../../src/semantics/values";
import { EditError, ModelError, ProgramModel, type Command } from "../../src/editor/model";
import { EditorServices, RenameError } from "../../src/editor/services";
import { StructureError } from "../../src/editor/structure";
import { modelViolations } from "../../src/editor/invariants";
import { documentModule, formatDoc } from "../../src/tools/doc";
import type { DocumentId } from "../../src/ir/identity";
import type { Projection } from "../../src/format/projection";
import { edit } from "../../desktop/bridge/edit";
import { view } from "../../desktop/bridge/view";
import * as Legacy from "../../src/v1/core";
import { compileSource } from "../../src/semantics/program";
import { ReplayDivergence, runProgram, type ProgramResult, type RunOptions } from "../../src/runtime/interpreter";
import { runExecutable, VmError } from "../../src/runtime/vm";
import { runWasm } from "../../src/runtime/wasm-host";
import { compileToMir } from "../../src/compiler/compile";
import { CfgError, formatCfg } from "../../src/compiler/cfg";
import { formatMir } from "../../src/compiler/mir";
import { optimizeMir } from "../../src/compiler/optimize";
import { BytecodeError, encodeBytecode, moduleOf, writeArtifact } from "../../src/compiler/bytecode";
import { compileWasm, loadWasmArtifact, WasmArtifactError } from "../../src/compiler/wasm";
import { formatCompiledIr } from "../../src/ir/print";
import type { CompiledProgram } from "../../src/ir/program";
import { PROGRAM_EXIT_CODES } from "../../src/runtime/program-outcome";
import { formatProgramTrace } from "../../src/runtime/program-trace";
import { interpretManifest, type Manifest } from "../../src/space/manifest";
import { memoryHost, type Capability } from "../../src/stdlib/host";
import { posix } from "node:path";
import { ALL_ORIENTATIONS, COMPASS, RELATIVES, TURNS, face, orientationLabel, rightOf, turn, worldDirection } from "../../src/space/orientation";

type Request = { op: string } & Record<string, unknown>;

// compileSource: modules from the request's `modules` (path → source), libraries from its
// `libraries` (path → hex bytes), keyed by paths relative to the repository.
const beside = (from: string | undefined, path: string) => posix.normalize(posix.join(posix.dirname(from ?? "."), path));
function compileOptions(r: Request) {
  const path = r.path as string | undefined;
  const modules = (r.modules ?? {}) as Record<string, string>;
  const libraries = (r.libraries ?? {}) as Record<string, string>;
  const library = (lib: string) => {
    const hex = libraries[beside(path, lib)];
    return hex === undefined ? null : new Uint8Array(Buffer.from(hex, "hex"));
  };
  return {
    ...(path !== undefined ? { path } : {}),
    resolve: (p: string, from: string | null) => {
      const key = beside(from ?? undefined, p);
      return key in modules ? { path: key, source: modules[key] as string } : null;
    },
    libraries: library,
  };
}
const compile = (r: Request) => compileSource(r.source as string, compileOptions(r));

const manifestOf = (source: string): Manifest => {
  const parsed = parseDocument(source);
  const front = parsed.ok ? parsed.ast.frontMatter : null;
  return (interpretManifest(front?.text ?? null, front?.span).manifest ?? interpretManifest(null).manifest) as Manifest;
};

// Runs on an in-memory host: stdin, files (path → text), now (milliseconds), deny
// (capabilities), maxSteps. With `replay`, runs again from the recorded events on a host
// with nothing in it: "same", or with the nth event dropped ("drop:n") or its result
// forged ("forge:n").
function execute(r: Request, diagnostics: unknown[], engine: (options: RunOptions) => ProgramResult) {
  const steps = r.maxSteps !== undefined ? { maxSteps: r.maxSteps as number } : {};
  const attempt = (memory: ReturnType<typeof memoryHost>, options: RunOptions) => {
    const result = engine({ ...options, ...steps });
    return { diagnostics, result, stdout: memory.stdout.join(""), trace: formatProgramTrace(result), exitCode: PROGRAM_EXIT_CODES[result.outcome.status] };
  };
  const memory = memoryHost({
    ...(r.stdin !== undefined ? { stdin: r.stdin as string } : {}),
    files: (r.files ?? {}) as Record<string, string>,
    now: BigInt((r.now as string | undefined) ?? "0"),
    deny: (r.deny ?? []) as Capability[],
  });
  const recorded = attempt(memory, { host: { ...memory, loadLibrary: compileOptions(r).libraries } });
  if (r.replay === undefined) return recorded;
  const [how, n] = (r.replay as string).split(":");
  const events = recorded.result.events.flatMap((e, i) => (i !== Number(n) ? [e] : how === "drop" ? [] : how === "forge" ? [{ ...e, payload: { text: "forged" } }] : [e]));
  const empty = memoryHost();
  try {
    return attempt(empty, { host: empty, replay: events });
  } catch (e) {
    if (e instanceof ReplayDivergence) return { diverged: e.message };
    throw e;
  }
}

// A program too large for the compiler is a resource limit, not an error in the program.
function withinLimits<T>(f: () => T) {
  try {
    return f();
  } catch (e) {
    if (e instanceof CfgError) return { limit: e.message };
    throw e;
  }
}

const artifactOf = (program: CompiledProgram, manifest: Manifest) => {
  const { mir, nodes } = compileToMir(program, manifest.start);
  return writeArtifact(encodeBytecode(optimizeMir(mir).mir, nodes, program, { module: manifest.name ?? "main", maxSteps: manifest.maxSteps, start: manifest.start }));
};

// runSource: compiles, then runs with `engine`: "hir" (the reference interpreter), "vm" or "wasm".
function run(r: Request) {
  const { program, diagnostics } = compileSource(r.source as string, compileOptions(r));
  if (!program) return { diagnostics, result: null, stdout: "" };
  const manifest = manifestOf(r.source as string);
  return withinLimits(() => {
    if ((r.engine ?? "hir") === "hir") return execute(r, diagnostics, (options) => runProgram(program, manifest, options));
    const artifact = artifactOf(program, manifest);
    const loaded = moduleOf(artifact);
    if (r.engine === "vm") return execute(r, diagnostics, (options) => runExecutable(loaded.executable, loaded.program, manifest, options));
    const { module } = loadWasmArtifact(compileWasm(loaded, artifact));
    return execute(r, diagnostics, (options) => runWasm(module, loaded, manifest, options));
  });
}

// compileArtifact: every stage of a build, as text, and the artifacts' exact bytes.
function compileArtifact(r: Request) {
  const { program, diagnostics } = compileSource(r.source as string, compileOptions(r));
  if (!program) return { diagnostics };
  const manifest = manifestOf(r.source as string);
  return withinLimits(() => {
    const { cfg, mir, nodes } = compileToMir(program, manifest.start);
    const describe = (n: { id: number }) => (nodes[n.id]?.sentence ? `[${nodes[n.id]?.sentence}]` : "[ ]");
    const { mir: optimized, stats } = optimizeMir(mir);
    const artifact = artifactOf(program, manifest);
    return {
      diagnostics, ir: formatCompiledIr(program), cfg: formatCfg(cfg), mir: formatMir(mir, describe), optimized: formatMir(optimized, describe),
      stats: [stats.folded, stats.neutral, stats.copies, stats.dead], artifact, wasm: Buffer.from(compileWasm(moduleOf(artifact), artifact)).toString("hex"),
    };
  });
}

// runArtifact: loads bytecode (`artifact`, text) or WebAssembly (`wasm`, hex) and runs it,
// or says why it is refused. An executable that breaks the VM's own invariants is `broken`.
function runArtifact(r: Request) {
  const manifest = interpretManifest(null).manifest as Manifest;
  try {
    if (r.wasm !== undefined) {
      const { module, loaded } = loadWasmArtifact(new Uint8Array(Buffer.from(r.wasm as string, "hex")));
      return execute(r, [], (options) => runWasm(module, loaded, { ...manifest, maxSteps: loaded.maxSteps }, options));
    }
    const loaded = moduleOf(r.artifact as string);
    return execute(r, [], (options) => runExecutable(loaded.executable, loaded.program, { ...manifest, maxSteps: loaded.maxSteps }, options));
  } catch (e) {
    if (e instanceof BytecodeError || e instanceof WasmArtifactError) return { refused: e.message };
    if (e instanceof VmError) return { broken: e.message };
    throw e;
  }
}

// An editing session as data: steps applied to one editor model, each answered with what it
// returned and, after it, everything the model says.
type Step = { do: string; document?: DocumentId; text?: string; line?: number; column?: number; to?: string; path?: string; sidecar?: string; commands?: Command[]; projection?: Projection };
export function sessionStep(m: ProgramModel, s: Step): unknown {
  const services = new EditorServices(m);
  const d = s.document as DocumentId;
  const projection = s.projection ? { projection: s.projection } : {};
  switch (s.do) {
    case "open": return m.open({ text: s.text as string, ...(s.path ? { path: s.path } : {}), ...(s.sidecar ? { sidecar: s.sidecar } : {}), ...projection });
    case "close": m.close(d); return null;
    case "reopen": { const sidecar = m.sidecar(d); m.close(d); return m.open({ text: s.text as string, sidecar }); }
    case "apply": return m.apply(s.commands as Command[]).created;
    case "setText": m.setText(d, s.text as string); return null;
    case "format": m.format(d, s.projection); return null;
    case "undo": return m.undo();
    case "redo": return m.redo();
    case "query": {
      const [line, column] = [s.line as number, s.column as number];
      const symbol = services.symbolAt(d, line, column);
      return {
        element: m.elementAt(d, line, column), symbol, definition: symbol && services.definition(symbol), references: symbol && services.references(symbol),
        hover: services.hover(d, line, column), completion: services.completion(d, line, column),
      };
    }
    case "nodes": return [...m.statements(d).keys()].flatMap((cell) => m.hirNodesForCell(cell).map((n) => ({ id: n.id, symbol: services.symbolOfNode(n.id) })));
    case "rename": { const symbol = services.symbolAt(d, s.line as number, s.column as number); return symbol && services.rename(symbol, s.to as string); }
    case "run": { const run = m.run(d, { maxSteps: 300 }); return { result: run.result, events: m.traceEvents(run).events }; }
    default: throw new Error(`unknown step ${s.do}`);
  }
}
const modelState = (m: ProgramModel) => ({
  revision: m.revision, canUndo: m.canUndo, canRedo: m.canRedo, violations: modelViolations(m),
  documents: m.documents().map((id) => ({
    id, text: m.getDocument(id).text, broken: m.getDocument(id).broken, sidecar: m.sidecar(id), diagnostics: m.diagnostics(id), artifact: m.build(id).artifact, instructions: m.instructions(id),
    nodes: [...m.statements(id).keys()].map((cell) => m.hirNodesForCell(cell)), tokens: new EditorServices(m).semanticTokens(id),
  })),
});
function session(r: Request) {
  const m = new ProgramModel({ nonce: r.nonce as string });
  return (r.steps as Step[]).map((s) => {
    let outcome: object;
    try {
      outcome = { value: sessionStep(m, s) ?? null };
    } catch (e) {
      const name = e instanceof EditError ? "EditError" : e instanceof ModelError ? "ModelError" : e instanceof RenameError ? "RenameError" : e instanceof StructureError ? "StructureError" : null;
      if (!name) throw e;
      outcome = { refused: { name, message: (e as Error).message } };
    }
    return { ...outcome, state: modelState(m) };
  });
}

// runLegacy: a program of the first language, with its trace.
function runLegacy(r: Request) {
  let program: Legacy.Program;
  try {
    program = Legacy.parseProgram(r.source as string);
  } catch (e) {
    if (e instanceof Legacy.Y3ParseError) return { parseError: { line: e.line, text: e.text, reason: e.explanation } };
    throw e;
  }
  try {
    const { finalState, trace } = Legacy.runProgramWithTrace(program, Legacy.createInitialState({ input: r.input as number[] }), { maxSteps: r.maxSteps as number });
    return { cells: program.cells.size, output: finalState.output, steps: finalState.stepCount, trace: trace.map(Legacy.formatTraceEntry) };
  } catch (e) {
    if (e instanceof Legacy.Y3RuntimeError) return { runtimeError: e.message };
    throw e;
  }
}

const handlers: Record<string, (r: Request) => unknown> = {
  compileSource: compile,
  runSource: run,
  session,
  runLegacy,
  edit: (r) => edit(r as never),
  // The workbench's diagnostics were lines of text, errors only; the engine's have places.
  view: (r) => { const { model: _, ...v } = view(r.source as string, r.path as string | undefined); return v; },
  documentModule: (r) => withDocument(r, (ast) => formatDoc(documentModule(ast, "main"))),
  compileArtifact,
  runArtifact,
  parseDocument: (r) => parseDocument(r.source as string),
  parseSentence: (r) => parseSentence(r.text as string),
  normalizeCellText: (r) => normalizeCellText(r.raw as string),
  parseType: (r) => attempt(parseType, r.text),
  parseSignature: (r) => attempt(parseSignature, r.text),
  parseTypeDeclaration: (r) => attempt(parseTypeDeclaration, r.text),
  parseForeignDeclaration: (r) => attempt(parseForeignDeclaration, r.text),
  loadDocument: (r) => loadDocument(r.source as string),
  orientations: () => ({
    orientations: ALL_ORIENTATIONS.map((o) => ({
      orientation: o,
      label: orientationLabel(o),
      right: rightOf(o),
      turns: Object.fromEntries(TURNS.map((t) => [t, turn(o, t)])),
      world: Object.fromEntries(RELATIVES.map((rel) => [rel, worldDirection(o, rel)])),
    })),
    faces: Object.fromEntries(COMPASS.map((c) => [c, face(c)])),
  }),
  displayWidth: (r) => displayWidth(r.text as string),
  formatFloat: (r) => formatFloat(r.value as number, r.width as 32 | 64),
  canonicalCell: (r) => canonicalCell(r.text as string),
  canonicalDeclaration: (r) => canonicalDeclaration(r.text as string),
  canonicalSignature: (r) => canonicalSignature(r.text as string),
  renameTypeIn: (r) => renameTypeIn(r.text as string, r.kind as "declaration" | "signature", r.from as string, r.to as string),
  formatDocument: (r) => withDocument(r, (ast) => formatDocument(ast, { projection: r.projection, notation: r.notation } as FormatOptions)),
  extractPlane: (r) => withDocument(r, (ast) => thrown(() => extractPlane(ast, r.z as number, r.name as string))),
  inlinePlane: (r) => withDocument(r, (ast) => thrown(() => inlinePlane(ast, r.z as number))),
  unpackDocument: (r) => thrown(() => unpackDocument(r.source as string)),
  packDocument: (r) => thrown(() => packDocument(new Map(r.files as [string, string][]))),
};

const withDocument = (r: Request, f: (ast: DocumentAst) => unknown) => {
  const parsed = parseDocument(r.source as string);
  return parsed.ok ? f(parsed.ast) : null;
};

// Errors the API throws as part of its contract, as { thrown: { name, message } }.
function thrown(f: () => unknown) {
  try {
    return f();
  } catch (e) {
    if (e instanceof Error && (e.name === "Y3RefactorError" || e.name === "Y3DocumentError")) {
      const diagnostics = (e as { diagnostics?: unknown[] }).diagnostics;
      return { thrown: { name: e.name, message: e.message, ...(diagnostics ? { diagnostics } : {}) } };
    }
    throw e;
  }
}

// A parse that may refuse: { ok, value } or { ok: false, message }.
function attempt<T>(parse: (text: string) => T, text: unknown) {
  try {
    return { ok: true, value: parse(text as string) };
  } catch (e) {
    if (e instanceof DeclarationError) return { ok: false, message: e.message };
    throw e;
  }
}

export const ops = Object.keys(handlers);

export function handle(request: Request): { result: unknown } | { error: string } {
  const h = handlers[request.op];
  if (!h) return { error: `unknown op ${request.op}` };
  try {
    return { result: h(request) };
  } catch (e) {
    return { error: String(e) };
  }
}

// JSON as the protocol writes it: bigints and the floats JSON cannot carry are tagged.
export function encode(value: unknown): string {
  return JSON.stringify(value, (_key, v) => {
    if (typeof v === "bigint") return { $bigint: v.toString() };
    if (v instanceof Map) return { $map: [...v.entries()] };
    if (typeof v === "number" && (!Number.isFinite(v) || Object.is(v, -0))) return { $number: Object.is(v, -0) ? "-0" : String(v) };
    return v;
  });
}
