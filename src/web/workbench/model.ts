import { compileProgram, describeEffect, loadDocument, runProgram, type ProgramResult } from "../../v2";
import type { CellAst, InlinePlaneAst } from "../../language/ast";
import type { Body } from "../../ir/program";
import { instance, notate, type Notation } from "./notation";

// What the workbench draws, computed from a real compile and run. Nothing here is
// invented for display: planes come from the documents, the path from the trace, and
// temporal threads from the effects and the temporal graph the runtime recorded.

export type CellView = {
  readonly text: string | null;
  // Where the cell is written in the main document, for editing it in place; null for a
  // cell of an imported module (read-only here).
  readonly at: { readonly from: number; readonly to: number } | null;
  // What the cell does, as mathematics, from its HIR; null when blank or not compiled.
  readonly math: Notation | null;
};

export type PlaneView = {
  readonly key: string; // "z0", "z1", or "f:누적" for a callable plane
  readonly kind: "floor" | "callable";
  readonly module: string; // the module that holds it: its building
  readonly title: string; // the label, the placed name, or "z층"
  readonly signature: string | null;
  readonly z: number; // floor index; 0 for a callable plane (its own space)
  readonly width: number;
  readonly height: number;
  readonly cells: readonly (readonly CellView[])[]; // [y][x]
  // As written: verse (one sentence a line) or bracketed cells, and the rows where a
  // stanza begins (after a blank line in the source; always 0). Presentation only, from
  // the parser: never inferred from counts.
  readonly verse: boolean;
  readonly stanzas: readonly number[];
  // Loop anchors (여기가 처음이다) that ran here, with how many iterations they began.
  readonly anchors: readonly { readonly x: number; readonly y: number; readonly iterations: number }[];
};

export type StepView = {
  readonly step: number; // 1-based, as in the trace
  readonly plane: string; // PlaneView key
  readonly x: number;
  readonly y: number;
  readonly frame: string | null; // activation: "누적#3", null for the main volume
  readonly depth: number; // call depth: 0 in the main volume
  readonly visit: number; // how many times this cell was executed before (any frame)
  readonly sentence: string | null;
  readonly effects: readonly string[];
  readonly jump: "call" | "return" | "back" | "floor" | null; // how the pointer arrived here, if not by a plain step
  // Set when this step made a value only a later step could determine: the step that
  // did, or null if none ever did. Until then its bone is unossified.
  readonly openUntil: number | null | undefined;
  // What this execution did, as mathematics, from its effects.
  readonly math: readonly string[];
};

// A temporal relation between two moments of the run.
//   self:    a cycle closed on its own symbols with no external cause (SELF_CAUSED), the
//            runtime's verdict; the only Ouroboros.
//   retro:   a later step determined an earlier value (a circular dependency through time).
//   mutual:  one constraint settled several earlier values at once (a system).
//   paradox: a constraint that could not hold.
export type ThreadView = {
  readonly kind: "self" | "retro" | "mutual" | "paradox";
  readonly from: number; // the later step, where the relation was stated or closed
  readonly to: number; // the earlier step it reaches back to
  readonly label: string;
  readonly settled: boolean; // false: left open (ambiguous), or broken (paradox)
  readonly group: number; // threads settled by one constraint share a group
};

export type WorkbenchModel = {
  readonly modules: readonly string[]; // the main module first
  readonly planes: readonly PlaneView[];
  readonly steps: readonly StepView[];
  readonly threads: readonly ThreadView[];
  readonly held: ReadonlyMap<number, number>; // step an output was spoken → step it became known
  readonly result: ProgramResult | null;
  readonly diagnostics: readonly string[];
};

export type SourceFiles = Readonly<Record<string, string>>; // path → text, for imports

const EMPTY: Omit<WorkbenchModel, "diagnostics"> = { modules: [], planes: [], steps: [], threads: [], held: new Map(), result: null };

const offsets = (source: string) => {
  const starts = [0];
  for (let i = 0; i < source.length; i++) if (source[i] === "\n") starts.push(i + 1);
  return (p: { line: number; column: number }) => (starts[p.line - 1] ?? source.length) + p.column - 1;
};

const join = (from: string, path: string) => {
  const parts = [...from.split("/").slice(0, -1), ...path.split("/")];
  const out: string[] = [];
  for (const p of parts) if (p === "..") out.pop();
  else if (p !== "." && p !== "") out.push(p);
  return out.join("/");
};

export function buildModel(source: string, maxSteps = 4000, files: SourceFiles = {}, path = "main.y3"): WorkbenchModel {
  const loaded = loadDocument(source);
  const show = (d: { span: { start: { line: number; column: number } }; message: string; severity: string }) => `${d.span.start.line}:${d.span.start.column} ${d.message}`;
  if (!loaded.ast || !loaded.space || !loaded.manifest) return { ...EMPTY, diagnostics: loaded.diagnostics.map(show) };
  const ast = loaded.ast;
  const at = offsets(source);
  const cellsOf = (rows: InlinePlaneAst["rows"]): CellView[][] => rows.map((row) => row.cells.map((c: CellAst) => ({ text: c.text, at: { from: at(c.span.start), to: at(c.span.end) }, math: null })));
  const definitions = new Map((ast.appendix?.definitions ?? []).map((d) => [d.name, d]));
  const writing = (plane: InlinePlaneAst | undefined) => ({ verse: plane?.notation === "verse", stanzas: [0, ...(plane?.breaks ?? [])] });
  // Imported modules' own definitions, for how their planes were written.
  const imported = new Map<string, Map<string, InlinePlaneAst>>();
  for (const text of Object.values(files)) {
    const doc = loadDocument(text);
    const name = doc.manifest?.name;
    if (name && doc.ast) imported.set(name, new Map((doc.ast.appendix?.definitions ?? []).map((d) => [d.name, d.plane])));
  }
  const compiledMain = "main"; // the compiler's key for the program's own module (semantics/program.ts)
  const mainModule = loaded.manifest.name ?? (path.split("/").pop() ?? path).replace(/\.y3$/u, "");

  const planes: PlaneView[] = loaded.space.layers.map((layer) => {
    const slot = ast.volume[layer.z]?.plane;
    const title = slot?.kind === "ref" ? slot.name : slot?.label ?? `${layer.z}층`;
    const written = slot?.kind === "ref" ? definitions.get(slot.name)?.plane : slot;
    const rows = written?.rows;
    return {
      key: `z${layer.z}`,
      kind: "floor",
      module: mainModule,
      title,
      signature: null,
      z: layer.z,
      width: layer.plane.width,
      height: layer.plane.height,
      cells: rows ? cellsOf(rows) : layer.plane.rows.map((row) => row.map((c) => ({ text: c.sentence, at: null, math: null }))),
      ...writing(written),
      anchors: [],
    };
  });

  const resolve = (importPath: string, from: string | null) => {
    const full = join(from ?? path, importPath);
    return files[full] === undefined ? null : { path: full, source: files[full] as string };
  };
  const compiled = compileProgram(ast, loaded.space, { path, resolve });
  const errors = [...loaded.diagnostics, ...compiled.diagnostics].filter((d) => d.severity === "error");
  // Callable planes, the imported ones too, from the program itself.
  const byName = new Map<string, string>();
  const modules = [mainModule];
  for (const procedure of compiled.program?.procedures.values() ?? []) {
    // The compiler keys the program's own module "main"; the workbench names it after
    // its manifest. Both are the main module.
    const module = procedure.module === compiledMain ? mainModule : procedure.module;
    const own = module === mainModule;
    if (!modules.includes(module)) modules.push(module);
    const key = own ? `f:${procedure.name}` : `f:${module}.${procedure.name}`;
    if (!byName.has(procedure.name)) byName.set(procedure.name, key);
    const layer = procedure.space.layers[0];
    if (!layer) continue;
    const definition = own ? definitions.get(procedure.name) : undefined;
    const signature = `(${procedure.params.map((p) => p.name).join(", ")})`;
    planes.push({
      key,
      kind: "callable",
      module,
      title: procedure.name,
      signature: definition?.signature ? definition.signature.replace(/\s+/gu, " ") : signature,
      z: 0,
      width: layer.plane.width,
      height: layer.plane.height,
      cells: definition && definition.plane.kind === "inline" ? cellsOf(definition.plane.rows) : layer.plane.rows.map((row) => row.map((c) => ({ text: c.sentence, at: null, math: null }))),
      ...writing(definition?.plane ?? imported.get(procedure.module)?.get(procedure.name)),
      anchors: [],
    });
  }
  // Each cell's mathematics, from the HIR the compiler produced for it.
  const notateBody = (body: Body, key: (z: number) => string) => {
    const names = new Map(body.nouns.map((n) => [n.id, n.name]));
    for (const [at, stmt] of body.cells) {
      const [x, y, z] = at.split(",").map(Number) as [number, number, number];
      const cell = planes.find((p) => p.key === key(z))?.cells[y]?.[x];
      if (cell) (cell as { math: Notation | null }).math = notate(stmt, (id) => names.get(id) ?? "?");
    }
  };
  if (compiled.program) {
    notateBody(compiled.program, (z) => `z${z}`);
    for (const procedure of compiled.program.procedures.values()) {
      const module = procedure.module === compiledMain ? mainModule : procedure.module;
      const key = module === mainModule ? `f:${procedure.name}` : `f:${module}.${procedure.name}`;
      notateBody(procedure, () => key);
    }
  }
  if (!compiled.program || errors.length > 0) return { ...EMPTY, modules, planes, diagnostics: errors.map(show) };
  const result = runProgram(compiled.program, loaded.manifest, { maxSteps });

  const depthOf = new Map<string | null, number>([[null, 0]]);
  const visits = new Map<string, number>();
  const anchors = new Map<string, number>(); // "plane:x,y" → iterations begun
  const steps: (StepView & { openUntil: number | null | undefined })[] = [];
  let pendingJump: StepView["jump"] = null;
  const values = new Map<string | null, Map<string, string>>();
  const describeValue = (v: unknown): string => (typeof v === "object" && v !== null && "value" in v ? describeValue((v as { value: unknown }).value) : String(v));
  for (const entry of result.trace) {
    const frame = entry.frame;
    const plane = frame === null ? `z${entry.at.z}` : (byName.get(frame.replace(/#\d+$/u, "").split(".").pop() ?? "") ?? `f:${frame}`);
    const key = `${plane}:${entry.at.x},${entry.at.y}`;
    const visit = visits.get(key) ?? 0;
    visits.set(key, visit + 1);
    const previous = steps[steps.length - 1];
    let jump: StepView["jump"] = pendingJump;
    if (jump === null && previous && previous.plane === plane) {
      const d = Math.abs(previous.x - entry.at.x) + Math.abs(previous.y - entry.at.y);
      if (d > 1) jump = "back";
    } else if (jump === null && previous && previous.plane !== plane) jump = "floor";
    // Values by frame, for what each execution changed.
    const local = values.get(frame) ?? new Map<string, string>();
    values.set(frame, local);
    const math = instance(entry.effects, (n) => local.get(n));
    for (const f of entry.effects) {
      if (f.kind === "set") local.set(f.name, describeValue(f.value));
      if (f.kind === "declare" || f.kind === "open") local.set(f.name, f.symbol.replace(/([αβεπ])(\d+)/gu, "$1_{$2}"));
      if (f.kind === "call") values.set(f.frame, new Map(f.args.map((a) => a.split(" := ") as [string, string])));
    }
    steps.push({ step: entry.step, plane, x: entry.at.x, y: entry.at.y, frame, depth: depthOf.get(frame) ?? 0, visit, sentence: entry.cell, effects: entry.effects.map(describeEffect), jump, openUntil: undefined, math });
    pendingJump = null;
    for (const effect of entry.effects) {
      if (effect.kind === "call") {
        depthOf.set(effect.frame, (depthOf.get(frame) ?? 0) + 1);
        pendingJump = "call";
      }
      if (effect.kind === "return") pendingJump = "return";
      if (effect.kind === "anchor") anchors.set(key, Math.max(anchors.get(key) ?? 0, effect.iteration));
    }
  }
  for (const p of planes) {
    const own = [...anchors].filter(([k]) => k.startsWith(`${p.key}:`)).map(([k, iterations]) => {
      const [x, y] = k.slice(p.key.length + 1).split(",").map(Number) as [number, number];
      return { x, y, iterations };
    });
    (p as { anchors: PlaneView["anchors"] }).anchors = own;
  }
  // Bones: a step that made a value only the future could settle stays unossified until it is.
  for (const s of result.symbols) {
    const step = steps[s.born - 1];
    if (!step) continue;
    const until = s.resolvedAt !== null && s.resolvedAt > s.born ? s.resolvedAt : s.resolvedAt === null ? null : undefined;
    if (until !== undefined) step.openUntil = step.openUntil == null ? until : until === null ? null : Math.max(step.openUntil, until);
  }

  // Threads. A channel or moment that closes reaches back to the step that opened it;
  // whether it is an Ouroboros is the runtime's verdict (selfLoop), never ours.
  const threads: ThreadView[] = [];
  const held = new Map<number, number>();
  const symbols = new Map(result.symbols.map((s) => [s.label, s]));
  for (const entry of result.trace) {
    for (const effect of entry.effects) {
      if (effect.kind === "close") {
        const symbol = result.temporal.symbols.find((s) => s.born === effect.openedAt && s.origin === "다음");
        const summary = symbol ? symbols.get(symbol.label) : undefined;
        threads.push({ kind: effect.selfLoop ? "self" : "retro", from: entry.step, to: effect.openedAt, label: `${effect.slot} · ${effect.sent}`, settled: summary?.state === "resolved", group: -1 });
      }
      if (effect.kind === "flush") held.set(effect.heldSince, entry.step);
    }
  }
  const covered = new Set(threads.map((t) => `${t.from}:${t.to}`));
  const born = new Map(result.temporal.symbols.map((s) => [s.label, s.born]));
  for (const constraint of result.temporal.constraints) {
    const edges = result.temporal.edges.filter((e) => (e.kind === "mentions" || e.kind === "resolves") && e.constraint === constraint.id);
    const settledHere = new Set(edges.filter((e) => e.kind === "resolves").map((e) => (e as { symbol: string }).symbol));
    const earlier = [...settledHere].filter((s) => (born.get(s) ?? constraint.step) < constraint.step);
    const mutual = new Set(earlier.map((s) => born.get(s))).size >= 2;
    for (const symbol of new Set(edges.map((e) => (e as { symbol: string }).symbol))) {
      const to = born.get(symbol);
      if (to === undefined || to === constraint.step || covered.has(`${constraint.step}:${to}`)) continue;
      covered.add(`${constraint.step}:${to}`);
      const resolved = settledHere.has(symbol) || symbols.get(symbol)?.state === "resolved";
      if (!constraint.holds) threads.push({ kind: "paradox", from: constraint.step, to, label: constraint.equation, settled: false, group: constraint.id });
      else threads.push({ kind: mutual && settledHere.has(symbol) ? "mutual" : "retro", from: constraint.step, to, label: constraint.equation, settled: resolved, group: constraint.id });
    }
  }
  // A failed channel close is a paradox, though the runtime records the equation on the
  // constraint rather than on the close.
  for (const t of threads) if (t.kind !== "paradox" && result.outcome.status === "PARADOX" && t.from === result.trace[result.trace.length - 1]?.step) Object.assign(t, { kind: "paradox", settled: false });

  return { modules, planes, steps, threads, held, result, diagnostics: [] };
}
