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
import type { StepView } from "../../src/web/workbench/model";
import { compose } from "../../src/web/workbench/massing";
import { routes } from "../../src/web/workbench/routes";
import type { Notation } from "../../src/web/workbench/notation";
import { view } from "./view";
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

type Source = { source: string; path?: string };

async function scene({ source, path }: Source) {
  const v = view(source, path), model = v.model;
  const at = compose(model);
  const lattice = new Map<string, THREE.Vector3>();
  const filled = new Set<string>();
  const ys = new Set<number>();
  const cubes = [], blanks = [], floors = [];
  for (const p of v.planes) {
    const o = at.get(p.key)!;
    for (const [y, row] of p.cells.entries())
      for (const [x, c] of row.entries()) {
        const k = `${p.key}:${x},${y}`, place = new THREE.Vector3(o.x + x, o.y + p.z, o.z + y);
        lattice.set(k, place);
        ys.add(place.y);
        // A blank (·) is still a cell; VOID is not drawn at all and is not listed.
        if (c.text === null) { if (c.range) blanks.push({ plane: p.key, x, y, at: place.toArray(), range: c.range }); continue; }
        filled.add(`${place.x},${place.y},${place.z}`);
        const { math, visits, temporal, range } = c as { math: Notation | null; visits: number[]; temporal: boolean; range: number[] | null };
        cubes.push({
          id: k, plane: p.key, x, y, at: place.toArray(), kind: p.kind, text: c.text, editable: range !== null, range, visits, temporal,
          roof: math ? { glyph: await set(math.glyph), compact: await set(math.compact), expanded: await set(math.expanded) } : null, space: await lines(c.space ?? []), time: await lines(c.time ?? []),
        });
      }
    floors.push({ plane: p.key, kind: p.kind, title: p.title, z: p.z, y: o.y + p.z, rect: [o.x, o.z, o.x + p.width, o.z + p.height], label: await set(p.label) });
  }
  const steps = [];
  for (const e of v.executions) {
    const s = model.steps[e.step - 1]!;
    steps.push({ step: e.step, cell: `${s.plane}:${s.x},${s.y}`, instance: await lines(e.instance), context: await lines(e.context), heading: await set(e.heading) });
  }

  const lat = (s: StepView) => lattice.get(`${s.plane}:${s.x},${s.y}`)!;
  const rs = routes({ model, step: model.steps.length, lattice: lat, filled, live: () => true }).map((r) => ({
    style: r.style, points: r.points.map((p) => p.toArray()), head: r.head, ghost: r.ghost, face: r.face?.toArray() ?? null,
    from: r.from, to: r.to, part: r.part ?? null,
    thread: r.thread ? { kind: r.thread.kind, settled: r.thread.settled, n: r.thread.n } : null,
  }));

  const systems = [];
  for (const { steps, tex } of v.systems) systems.push({ steps, tex: await set(tex) });

  return {
    cubes, blanks, floors, steps, routes: rs, systems, levels: [...ys].sort((a, b) => a - b),
    output: v.output, status: v.status, diagnostics: v.diagnostics, outcome: await set(v.outcome),
  };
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
