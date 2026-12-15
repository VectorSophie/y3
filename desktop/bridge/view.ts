// What a program looks like, as facts and formulas, with no geometry and nothing typeset:
// its planes and cells, each cell's mathematics, what each execution did, the relations
// through time and the systems the solver kept. The OCaml engine answers the same (its
// `view` request); the bridge arranges and typesets it.
import { buildModel, type StepView, type WorkbenchModel } from "../../src/web/workbench/model";
import { name, symbols, system, words } from "../../src/web/workbench/notation";

// {3, 9, 15} or {3, 9, …, 45}: the moments, abbreviated past five.
const moments = (ts: number[]) => (ts.length <= 5 ? ts.join(", ") : `${ts.slice(0, 2).join(", ")}, \\dots, ${ts[ts.length - 1]}`);
const TEMPORAL = /[αβεπ]|\\alpha|\\beta|overset\{!\}/u;
const ARRIVAL = { call: "\\hookrightarrow", return: "\\hookleftarrow", back: "\\circlearrowleft", floor: "\\updownarrow" } as const;

export function view(source: string, path = "main.y3", maxSteps = 6000) {
  const model = buildModel(source, maxSteps, {}, path);
  const visits = new Map<string, number[]>();
  model.steps.forEach((s, i) => {
    const k = `${s.plane}:${s.x},${s.y}`;
    visits.set(k, [...(visits.get(k) ?? []), i + 1]);
  });
  const planes = model.planes.map((p) => ({
    key: p.key, kind: p.kind, module: p.module, title: p.title, signature: p.signature, z: p.kind === "floor" ? p.z : 0, width: p.width, height: p.height, verse: p.verse, stanzas: p.stanzas, anchors: p.anchors,
    label: p.kind === "floor" ? `\\pi_{${p.z}}` : words(p.title),
    cells: p.cells.map((row, y) => row.map((c, x) => {
      const z = p.kind === "floor" ? p.z : 0, k = `${p.key}:${x},${y}`;
      const range = c.at ? lineCol(source, c.at.from, c.at.to) : null;
      if (c.text === null) return { text: null, range };
      const anchor = p.anchors.find((a) => a.x === x && a.y === y);
      return {
        text: c.text, range, visits: visits.get(k) ?? [], math: c.math, temporal: !!c.math && TEMPORAL.test(c.math.expanded),
        // Where it stands, in which frame of space, and how often a loop it starts ran.
        space: [`p = (${x}, ${y}, ${z})`, p.kind === "floor" ? `\\in \\pi_{${z}}` : `\\in ${words(p.title)}`, ...(anchor ? [`i_{\\max} = ${anchor.iterations}`] : [])],
        // When it ran, and what time did through it.
        time: timeFace(model, k),
      };
    })),
  }));
  // What each execution did, in which context it ran and how it arrived, and where the
  // pointer went next. Long runs keep each cell's last execution only.
  const shown = model.steps.length > 3000 ? new Set([...visits.values()].map((v) => v[v.length - 1]!)) : null;
  const executions = model.steps.flatMap((s, i) => {
    if (shown && !shown.has(i + 1)) return [];
    const all = visits.get(`${s.plane}:${s.x},${s.y}`) ?? [], next = model.steps[i + 1];
    return [{
      step: s.step, sentence: s.sentence, effects: s.effects, openUntil: s.openUntil, instance: s.math.slice(0, 4),
      context: [
        `t = t_{${s.step}}`,
        s.frame ? `${words(s.frame.replace(/#\d+$/u, ""))}_{${s.frame.match(/#(\d+)$/u)?.[1] ?? ""}},\\ d = ${s.depth}` : "d = 0",
        `k = ${all.indexOf(s.step) + 1} / ${all.length}`,
        ...(s.jump ? [`${ARRIVAL[s.jump]}\\ ${s.jump === "back" ? "i" : ""}`] : []),
      ],
      heading: next ? heading(s, next) : "\\blacksquare",
    }];
  });
  // The solver's systems, one for each group of constraints sharing symbols, with the steps
  // that stated them.
  const systems = new Map<string, number[]>();
  const graph = model.result?.temporal;
  if (graph) {
    const resolved = new Map((model.result?.symbols ?? []).filter((s) => s.state === "resolved").map((s) => [s.label, String(s.value)]));
    for (const c of graph.constraints) {
      const tex = system(graph, c.id, resolved);
      if (tex) systems.set(tex, [...(systems.get(tex) ?? []), c.step]);
    }
  }
  const status = model.result?.outcome.status ?? null;
  return {
    modules: model.modules, planes, executions, path: model.steps.map((s) => ({ step: s.step, plane: s.plane, x: s.x, y: s.y, frame: s.frame, depth: s.depth, jump: s.jump })),
    threads: model.threads, held: [...model.held], systems: [...systems].map(([tex, steps]) => ({ steps, tex })), output: model.result?.output ?? [], status,
    outcome: status === "HALT" ? "\\blacksquare" : status === "PARADOX" ? "S = \\varnothing" : status === "AMBIGUOUS" ? "|S| > 1" : status === "UNRESOLVED" ? "\\alpha \\;?" : null,
    diagnostics: model.diagnostics, model,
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
    const line = `${tex}${t.settled ? "" : "\\ ?"}`;
    if (!out.includes(line)) out.push(line); // one equation settles several symbols
  }
  return out;
}


// [line, column, endLine, endColumn], 0-based, UTF-16 columns (as editors count).
function lineCol(source: string, from: number, to: number) {
  const at = (o: number) => [source.slice(0, o).split("\n").length - 1, o - (source.lastIndexOf("\n", o - 1) + 1)];
  return [...at(from), ...at(to)];
}
