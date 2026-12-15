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
import { compileSource } from "../../src/semantics/program";
import { ReplayDivergence, runProgram, type RunOptions } from "../../src/runtime/interpreter";
import { PROGRAM_EXIT_CODES } from "../../src/runtime/program-outcome";
import { formatProgramTrace } from "../../src/runtime/program-trace";
import { interpretManifest } from "../../src/space/manifest";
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

// runSource: compiles, then runs with the HIR interpreter on an in-memory host: stdin,
// files (path → text), now (milliseconds), deny (capabilities), maxSteps.
function run(r: Request) {
  const options = compileOptions(r);
  const { program, diagnostics } = compileSource(r.source as string, options);
  if (!program) return { diagnostics, result: null, stdout: "" };
  const parsed = parseDocument(r.source as string);
  const front = parsed.ok ? parsed.ast.frontMatter : null;
  const manifest = interpretManifest(front?.text ?? null, front?.span).manifest ?? interpretManifest(null).manifest;
  const steps = r.maxSteps !== undefined ? { maxSteps: r.maxSteps as number } : {};
  const attempt = (memory: ReturnType<typeof memoryHost>, options: RunOptions) => {
    const result = runProgram(program, manifest!, options);
    return { diagnostics, result, stdout: memory.stdout.join(""), trace: formatProgramTrace(result), exitCode: PROGRAM_EXIT_CODES[result.outcome.status] };
  };
  const memory = memoryHost({
    ...(r.stdin !== undefined ? { stdin: r.stdin as string } : {}),
    files: (r.files ?? {}) as Record<string, string>,
    now: BigInt((r.now as string | undefined) ?? "0"),
    deny: (r.deny ?? []) as Capability[],
  });
  const recorded = attempt(memory, { host: { ...memory, loadLibrary: options.libraries }, ...steps });
  if (r.replay === undefined) return recorded;
  // replay: run again from the recorded events, on a host with nothing in it: "same", or
  // with the nth event dropped ("drop:n") or its result forged ("forge:n").
  const [how, n] = (r.replay as string).split(":");
  const events = recorded.result.events.flatMap((e, i) => (i !== Number(n) ? [e] : how === "drop" ? [] : how === "forge" ? [{ ...e, payload: { text: "forged" } }] : [e]));
  const empty = memoryHost();
  try {
    return attempt(empty, { host: empty, replay: events, ...steps });
  } catch (e) {
    if (e instanceof ReplayDivergence) return { diverged: e.message };
    throw e;
  }
}

const handlers: Record<string, (r: Request) => unknown> = {
  compileSource: compile,
  runSource: run,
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
