// The Y3 runtime as a local process for native hosts: one JSON request per line on stdin,
// one JSON answer per line on stdout. The language core, the runtime, the notation, the
// routes and the structural edits are the TypeScript ones, unchanged; a host only
// projects, paints and picks.
//
//   { "op": "scene", "source": "...", "path": "x.y3" }   → the scene (below)
//   { "op": "edit", "source": "...", "action": {...} }   → { source, summary } or { refused }
//
// Build: `npm run desktop:bridge` (in the y3 root) writes bridge.mjs beside this file.
import { createInterface } from "node:readline";
import * as THREE from "three";
import { buildModel, type StepView, type WorkbenchModel } from "../../src/web/workbench/model";
import { compose } from "../../src/web/workbench/massing";
import { routes } from "../../src/web/workbench/routes";
import { name, symbols, system } from "../../src/web/workbench/notation";
import { typeset, type Typeset } from "../../src/web/workbench/typeset";
import { edit, type EditRequest } from "./edit";
import advances from "./pretendard-ascii.json";
import { mathjax } from "@mathjax/src/js/mathjax.js";

// Font ranges by package path in Node (the web build loads them through Vite's glob).
mathjax.asyncLoad = (name: string) => import(name.endsWith(".js") ? name : `${name}.js`);

// Korean runs inside formulas are drawn by the host in Pretendard Medium, so they are
// measured with its advances: every Hangul syllable is 1770/2048 em.
const ascii = advances as Record<string, number>;
const korean = (s: string) => [...s].reduce((w, c) => w + (/[\uac00-\ud7a3]/u.test(c) ? 1770 / 2048 : ascii[c] ?? 0.6), 0);
const typeCache = new Map<string, Promise<Typeset | null>>();
const set = (tex: string | undefined | null): Promise<Typeset | null> => {
  if (!tex) return Promise.resolve(null);
  if (!typeCache.has(tex)) typeCache.set(tex, typeset(tex, korean).catch(() => null));
  return typeCache.get(tex)!;
};
const lines = async (texs: (string | null | undefined)[]) => (await Promise.all(texs.map(set))).filter((t): t is Typeset => t !== null);
const txt = (s: string) => `\\text{${s.replace(/[{}\\]/gu, "")}}`;
// {3, 9, 15} or {3, 9, …, 45}: the moments, abbreviated past five.
const moments = (ts: number[]) => (ts.length <= 5 ? ts.join(", ") : `${ts.slice(0, 2).join(", ")}, \\dots, ${ts[ts.length - 1]}`);
const TEMPORAL = /[αβεπ]|\\alpha|\\beta|overset\{!\}/u;

type Source = { source: string; path?: string };

async function scene({ source, path }: Source) {
  const model = buildModel(source, 6000, {}, path ?? "main.y3");
  const at = compose(model);
  const lattice = new Map<string, THREE.Vector3>();
  const filled = new Set<string>();
  const ys = new Set<number>();
  for (const p of model.planes) {
    const o = at.get(p.key)!;
    const floor = p.kind === "floor" ? p.z : 0;
    for (const [y, row] of p.cells.entries())
      for (const [x, c] of row.entries()) {
        const v = new THREE.Vector3(o.x + x, o.y + floor, o.z + y);
        lattice.set(`${p.key}:${x},${y}`, v);
        if (c.text !== null) filled.add(`${v.x},${v.y},${v.z}`);
        ys.add(v.y);
      }
  }
  const where = (plane: string, x: number, y: number) => lattice.get(`${plane}:${x},${y}`)!;
  const visits = new Map<string, number[]>();
  model.steps.forEach((s, i) => {
    const k = `${s.plane}:${s.x},${s.y}`;
    visits.set(k, [...(visits.get(k) ?? []), i + 1]);
  });

  const cubes = [], blanks = [], floors = [];
  for (const p of model.planes) {
    const o = at.get(p.key)!;
    const z = p.kind === "floor" ? p.z : 0;
    for (const [y, row] of p.cells.entries())
      for (const [x, c] of row.entries()) {
        const v = where(p.key, x, y);
        if (c.text === null) {
          // A blank (·) is still a cell; VOID is not drawn at all and is not listed.
          if (c.at) blanks.push({ plane: p.key, x, y, at: v.toArray(), range: lineCol(source, c.at.from, c.at.to) });
          continue;
        }
        const k = `${p.key}:${x},${y}`;
        const anchor = p.anchors.find((a) => a.x === x && a.y === y);
        cubes.push({
          id: k, plane: p.key, x, y, at: v.toArray(), kind: p.kind, text: c.text, editable: c.at !== null,
          range: c.at ? lineCol(source, c.at.from, c.at.to) : null,
          visits: visits.get(k) ?? [],
          roof: c.math ? { glyph: await set(c.math.glyph), compact: await set(c.math.compact), expanded: await set(c.math.expanded) } : null,
          temporal: !!c.math && TEMPORAL.test(c.math.expanded),
          // East: where it stands, in which frame of space, and how often a loop it starts ran.
          space: await lines([`p = (${x}, ${y}, ${z})`, p.kind === "floor" ? `\\in \\pi_{${z}}` : `\\in ${txt(p.title)}`, anchor ? `i_{\\max} = ${anchor.iterations}` : null]),
          // North: when it ran, and what time did through it.
          time: await lines(timeFace(model, k)),
        });
      }
    floors.push({
      plane: p.key, kind: p.kind, title: p.title, z, y: o.y + z,
      rect: [o.x, o.z, o.x + p.width, o.z + p.height],
      label: await set(p.kind === "floor" ? `\\pi_{${z}}` : `\\text{${p.title.replace(/[{}\\]/gu, "")}}`),
    });
  }

  // Each execution, for the faces that show one instance: a host shows, on every cube, the
  // latest execution at or before its playhead. South: what it did. West: in which
  // context it ran and how it arrived. Heading (east, under the coordinates): where the
  // pointer went next.
  const steps = [];
  const shown = model.steps.length > 3000 ? new Set([...visits.values()].map((v) => v[v.length - 1]!)) : null; // ponytail: long runs keep each cell's last instance only
  for (const [i, s] of model.steps.entries()) {
    const cell = `${s.plane}:${s.x},${s.y}`;
    if (shown && !shown.has(i + 1)) continue;
    const all = visits.get(cell) ?? [];
    const next = model.steps[i + 1];
    const arrive = s.jump ? ({ call: "\\hookrightarrow", return: "\\hookleftarrow", back: "\\circlearrowleft", floor: "\\updownarrow" } as Record<string, string>)[s.jump] ?? null : null;
    steps.push({
      step: s.step, cell,
      instance: await lines(s.math.slice(0, 4)),
      context: await lines([
        `t = t_{${s.step}}`,
        s.frame ? `${txt(s.frame.replace(/#\d+$/u, ""))}_{${s.frame.match(/#(\d+)$/u)?.[1] ?? ""}},\\ d = ${s.depth}` : `d = 0`,
        `k = ${all.indexOf(s.step) + 1} / ${all.length}`,
        arrive ? `${arrive}\\ ${s.jump === "back" ? "i" : ""}` : null,
      ]),
      heading: await set(next ? heading(s, next) : "\\blacksquare"),
    });
  }

  const lat = (s: StepView) => where(s.plane, s.x, s.y);
  const rs = routes({ model, step: model.steps.length, lattice: lat, filled, live: () => true }).map((r) => ({
    style: r.style, points: r.points.map((p) => p.toArray()), head: r.head, ghost: r.ghost, face: r.face?.toArray() ?? null,
    from: r.from, to: r.to, part: r.part ?? null,
    thread: r.thread ? { kind: r.thread.kind, settled: r.thread.settled, n: r.thread.n } : null,
  }));

  // The solver's systems, one per group of constraints sharing symbols, typeset; with the
  // steps that stated them, so a host can show the system of what is selected.
  const systems: { steps: number[]; tex: Typeset | null }[] = [];
  const graph = model.result?.temporal;
  if (graph) {
    const resolved = new Map((model.result?.symbols ?? []).filter((s) => s.state === "resolved").map((s) => [s.label, String(s.value)]));
    const byTex = new Map<string, number[]>();
    for (const c of graph.constraints) {
      const tex = system(graph, c.id, resolved);
      if (tex) byTex.set(tex, [...(byTex.get(tex) ?? []), c.step]);
    }
    for (const [tex, steps] of byTex) systems.push({ steps, tex: await set(tex) });
  }

  return {
    cubes, blanks, floors, steps, routes: rs, systems, levels: [...ys].sort((a, b) => a - b),
    output: model.result?.output ?? [], status: model.result?.outcome.status ?? null, diagnostics: model.diagnostics,
    outcome: await outcome(model),
  };
}

// How the pointer left: Δp on the lattice, or how it jumped.
function heading(s: StepView, n: StepView): string {
  if (n.jump === "call") return `\\hookrightarrow ${n.frame ? `\\text{${n.frame.replace(/#\d+$/u, "")}}` : ""}`;
  if (n.jump === "return") return "\\hookleftarrow";
  if (n.plane !== s.plane) return `\\Delta p \\to ${n.plane.startsWith("z") ? `\\pi_{${n.plane.slice(1)}}` : "f"}`;
  return `\\Delta p = (${n.x - s.x}, ${n.y - s.y})${n.jump === "back" ? "\\ \\circlearrowleft" : ""}`;
}

// The north face: the moments the cell ran, the values it left open and when they were
// settled, and the temporal relations through it. Each distinction as the runtime keeps it.
function timeFace(model: WorkbenchModel, cell: string): string[] {
  const here = model.steps.filter((s) => `${s.plane}:${s.x},${s.y}` === cell);
  if (!here.length) return ["t \\in \\varnothing"];
  const out = [`t \\in \\{${moments(here.map((s) => s.step))}\\}`];
  for (const s of here) {
    if (s.openUntil === undefined) continue;
    const sym = symbols(model.result?.symbols.find((x) => x.born === s.step)?.label ?? "α");
    out.push(s.openUntil === null ? `${sym}(t_{${s.step}})\\ ?` : `${sym}(t_{${s.step}}) \\leftarrow t_{${s.openUntil}}`);
    break; // ponytail: the first opening only; the face has room for little more
  }
  const steps = new Set(here.map((s) => s.step));
  for (const t of model.threads.filter((t) => steps.has(t.from) || steps.has(t.to)).slice(0, 2)) {
    const [slot, sent] = t.label.split(" · ");
    const tex = t.kind === "self" ? `${symbols(sent ?? "α")} = F(${symbols(sent ?? "α")})` : t.kind === "paradox" ? "S = \\varnothing" : sent !== undefined ? `${name(slot!)}(t_{${t.to}}) = ${symbols(sent)}` : symbols(t.label).replace(" = ", " \\mathrel{\\overset{!}{=}} ");
    out.push(`${tex}${t.settled ? "" : "\\ ?"}`);
  }
  return out;
}

// The run's outcome as notation, kept distinct as the runtime keeps it.
async function outcome(model: WorkbenchModel) {
  const s = model.result?.outcome.status;
  const tex = s === "HALT" ? "\\blacksquare" : s === "PARADOX" ? "S = \\varnothing" : s === "AMBIGUOUS" ? "|S| > 1" : s === "UNRESOLVED" ? "\\alpha \\;?" : null;
  return set(tex);
}

// [line, column, endLine, endColumn], 0-based, UTF-16 columns (as editors count).
function lineCol(source: string, from: number, to: number) {
  const at = (o: number) => [source.slice(0, o).split("\n").length - 1, o - (source.lastIndexOf("\n", o - 1) + 1)];
  return [...at(from), ...at(to)];
}

const input = createInterface({ input: process.stdin });
for await (const line of input) {
  let id: unknown = null;
  try {
    const req = JSON.parse(line) as { id?: unknown; op?: string } & Source & EditRequest;
    id = req.id ?? null;
    const body = req.op === "edit" ? edit(req) : await scene(req);
    process.stdout.write(`${JSON.stringify({ id, ...body })}\n`);
  } catch (e) {
    process.stdout.write(`${JSON.stringify({ id, error: String(e) })}\n`);
  }
}
