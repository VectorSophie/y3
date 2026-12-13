// A Y3 run as a scene description for Blender: the planes where the workbench places
// them (cells, blanks, anchors), and the Leviathan's path through them in trace order.
//   npx tsx art/blender/export-scene.ts examples/v2/time/settlement.y3 art/scenes/settlement.json
// Three.js is Y-up, Blender Z-up: (x, y, z) → (x, -z, y).
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, relative } from "node:path";
import * as THREE from "three";
import { CELL_D, CELL_W, layout } from "../../src/web/workbench/architecture";
import { Creature } from "../../src/web/workbench/creature";
import { buildModel, type StepView } from "../../src/web/workbench/model";

const [input, output] = process.argv.slice(2) as [string, string];
const files: Record<string, string> = {};
const read = (p: string) => readFileSync(p, "utf8");
const root = dirname(input);
for (const m of read(input).matchAll(/"([^"]+\.y3)"/gu)) files[relative(".", `${root}/${m[1]}`).replace(/\\/gu, "/")] = read(`${root}/${m[1]}`);
const path = relative(".", input).replace(/\\/gu, "/");
const model = buildModel(read(input), 4000, Object.fromEntries(Object.entries(files).map(([k, v]) => [relative(root, k).replace(/\\/gu, "/").replace(/^/u, `${dirname(path)}/`), v])), path);
const origins = layout(model, 1, process.argv[4] === "tower" ? "tower" : "site");
const cellAt = (s: StepView) => (origins.get(s.plane) ?? new THREE.Vector3()).clone().add(new THREE.Vector3((s.x + 0.5) * CELL_W, 0, (s.y + 0.5) * CELL_D));
const creature = new Creature(cellAt);
creature.setModel(model);
const curve = (creature as unknown as { curve: THREE.CatmullRomCurve3 | null }).curve;
const z = (v: THREE.Vector3) => [+v.x.toFixed(3), +(-v.z).toFixed(3), +v.y.toFixed(3)];

const scene = {
  program: model.result?.outcome.status,
  cell: [CELL_W, CELL_D],
  modules: model.modules,
  planes: model.planes.map((p) => ({
    key: p.key,
    module: p.module,
    kind: p.kind,
    title: p.title,
    origin: z(origins.get(p.key) ?? new THREE.Vector3()),
    filled: p.cells.map((row) => row.map((c) => c.text !== null)),
    anchors: p.anchors,
    visits: p.cells.map((row, y) => row.map((_, x) => model.steps.filter((s) => s.plane === p.key && s.x === x && s.y === y).length)),
  })),
  threads: model.threads,
  steps: model.steps.map((s) => ({ at: z(creature.pointAtStep(s.step)), plane: s.plane, openUntil: s.openUntil ?? null })),
  path: curve ? curve.getSpacedPoints(Math.max(200, model.steps.length * 14)).map(z) : [],
};
mkdirSync(dirname(output), { recursive: true });
writeFileSync(output, JSON.stringify(scene));
console.log(output, scene.planes.length, "planes", scene.path.length, "path points", scene.program);
