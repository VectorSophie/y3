import * as THREE from "three";
import type { PlaneView, WorkbenchModel } from "./model";
import { breakLines } from "./pack";

// The program as built mass. Every cell is a module at its own coordinates — column x
// east, row y south, floor z up — in Habitat 67's proportions, so the shape of the code
// is the shape of the building: a one-column verse is a bar, a wide floor a slab, an
// upper floor narrower or wider than the one below steps back or cantilevers. A blank
// cell is an open frame (it exists and holds nothing); VOID, no cell, is nothing at all.
// Callables are structures of their own, standing west of the row that first calls them.

export const W = 2, D = 1, H = 0.8, GAP = 0.07;
export const ABYSS = {
  bg: 0x000c18,
  fg: 0x6688cc,
  dim: 0x384887,
  edge: 0x2b4a80,
  hollow: 0x2b3c5d,
  gold: 0xddbb88,
  time: 0xff4b2b,
};
// Faces in BoxGeometry order: east, west, top, bottom, south, north. Flat colour by
// orientation stands in for light.
const FLOOR_FACES = [0x0b2048, 0x081a3a, 0x12305e, 0x040c1c, 0x0d2550, 0x071530];
const CALL_FACES = [0x1b1844, 0x151238, 0x262256, 0x08061a, 0x1e1a4a, 0x110f2e];
const FONT = 0.19; // world units
const LINE = 0.24;

export type Mass = {
  readonly plane: PlaneView;
  readonly origin: THREE.Vector3; // north-west corner of cell (0,0), at its floor
  readonly solid: THREE.Group; // faces and letters: hidden when sliced away
  readonly edges: THREE.LineSegments;
  readonly pick: THREE.InstancedMesh;
  readonly cells: readonly { x: number; y: number }[]; // pick instance → cell
  readonly min: number; // west and east edges, world x
  readonly max: number;
  box(x: number, y: number): THREE.Box3 | null;
};

let ctx: CanvasRenderingContext2D | null = null;
const pen = () => (ctx ??= document.createElement("canvas").getContext("2d") as CanvasRenderingContext2D);
const font = (px: number) => `500 ${px}px 'IBM Plex Sans KR', sans-serif`;

export function caption(text: string, size: number, color: string): THREE.Mesh {
  const canvas = document.createElement("canvas");
  const g = canvas.getContext("2d") as CanvasRenderingContext2D;
  g.font = font(40);
  canvas.width = Math.ceil(g.measureText(text).width) + 8;
  canvas.height = 52;
  g.font = font(40);
  g.fillStyle = color;
  g.fillText(text, 2, 40);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  const w = (canvas.width / canvas.height) * size;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w, size), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false }));
  mesh.geometry.translate(w / 2, -size / 2, 0);
  mesh.rotation.x = -Math.PI / 2;
  return mesh;
}

// The sentences, set on the modules' roofs: one texture per plane.
function lettering(plane: PlaneView, ran: Set<string>): THREE.Mesh {
  const px = Math.min(110, 8000 / (plane.width * W), 8000 / (plane.height * D));
  const canvas = document.createElement("canvas");
  canvas.width = Math.ceil(plane.width * W * px);
  canvas.height = Math.ceil(plane.height * D * px);
  const g = pen();
  const measure = (t: string) => {
    g.font = font(FONT * px);
    return g.measureText(t).width / px;
  };
  const out = canvas.getContext("2d") as CanvasRenderingContext2D;
  const anchors = new Map(plane.anchors.map((a) => [`${a.x},${a.y}`, a.iterations]));
  plane.cells.forEach((row, y) =>
    row.forEach((cell, x) => {
      if (cell.text === null) return;
      let lines = breakLines(cell.text, W - 0.36, measure);
      if (lines.length > 3) lines = [...lines.slice(0, 2), `${lines.slice(2).join(" ").slice(0, 8)}…`];
      const top = y * D + (D - lines.length * LINE) / 2;
      out.font = font(FONT * px);
      out.fillStyle = ran.has(`${x},${y}`) ? "#a9bfee" : "#4a5c94";
      lines.forEach((l, i) => out.fillText(l, (x * W + 0.18) * px, (top + (i + 0.76) * LINE) * px));
      const loops = anchors.get(`${x},${y}`);
      if (loops) {
        out.font = `500 ${0.14 * px}px 'IBM Plex Mono', monospace`;
        out.fillStyle = "#ddbb88";
        out.textAlign = "right";
        out.fillText(`×${loops}`, ((x + 1) * W - 0.12) * px, (y * D + 0.24) * px);
        out.textAlign = "left";
      }
    }),
  );
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(plane.width * W, plane.height * D), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false }));
  mesh.rotation.x = -Math.PI / 2;
  mesh.position.set((plane.width * W) / 2, H - GAP + 0.004, (plane.height * D) / 2);
  mesh.renderOrder = 1;
  return mesh;
}

function boxEdges(b: THREE.Box3, out: number[]) {
  const [x0, y0, z0, x1, y1, z1] = [b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z];
  const c = [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1], [x0, y1, z0], [x1, y1, z0], [x1, y1, z1], [x0, y1, z1]] as const;
  for (const [a, b2] of [[0, 1], [1, 2], [2, 3], [3, 0], [4, 5], [5, 6], [6, 7], [7, 4], [0, 4], [1, 5], [2, 6], [3, 7]] as const) out.push(...c[a], ...c[b2]);
}

// Where each callable stands: west of everything placed before it, level with the row
// of its first caller. Never-called callables follow at the caller-less row 0.
function origins(model: WorkbenchModel): Map<string, THREE.Vector3> {
  const out = new Map<string, THREE.Vector3>();
  for (const p of model.planes) if (p.kind === "floor") out.set(p.key, new THREE.Vector3(0, p.z * H, 0));
  const caller = new Map<string, { plane: string; y: number }>();
  model.steps.forEach((s, i) => {
    const prev = model.steps[i - 1];
    if (s.jump === "call" && prev && !caller.has(s.plane) && prev.plane !== s.plane) caller.set(s.plane, { plane: prev.plane, y: prev.y });
  });
  const callables = model.planes.filter((p) => p.kind === "callable");
  callables.sort((a, b) => (caller.has(a.key) ? [...caller.keys()].indexOf(a.key) : 1e9) - (caller.has(b.key) ? [...caller.keys()].indexOf(b.key) : 1e9));
  let west = 0;
  let module = model.modules[0];
  for (const p of callables) {
    west -= p.module !== module ? 3.6 : 2.4; // a corridor between structures; wider between modules
    module = p.module;
    const c = caller.get(p.key);
    const z = c ? (out.get(c.plane)?.z ?? 0) + c.y * D : 0;
    out.set(p.key, new THREE.Vector3(west - p.width * W, 0, z));
    west -= p.width * W;
  }
  return out;
}

export function buildMassing(model: WorkbenchModel) {
  const root = new THREE.Group();
  const masses = new Map<string, Mass>();
  const ran = new Map<string, Set<string>>();
  for (const s of model.steps) {
    if (!ran.has(s.plane)) ran.set(s.plane, new Set());
    ran.get(s.plane)!.add(`${s.x},${s.y}`);
  }
  const unit = new THREE.BoxGeometry(1, 1, 1).translate(0.5, 0.5, 0.5);
  const at = origins(model);

  for (const plane of model.planes) {
    const origin = at.get(plane.key) ?? new THREE.Vector3();
    const callable = plane.kind === "callable";
    const local = (x: number, y: number) => new THREE.Box3(new THREE.Vector3(x * W + GAP / 2, 0, y * D + GAP / 2), new THREE.Vector3((x + 1) * W - GAP / 2, H - GAP, (y + 1) * D - GAP / 2));
    const filled: { x: number; y: number }[] = [], hollow: { x: number; y: number }[] = [];
    plane.cells.forEach((row, y) => row.forEach((c, x) => (c.text === null ? hollow : filled).push({ x, y })));
    const cells = [...filled, ...hollow];

    const group = new THREE.Group();
    group.position.copy(origin);
    const solid = new THREE.Group();
    const faces = (callable ? CALL_FACES : FLOOR_FACES).map((color) => new THREE.MeshBasicMaterial({ color }));
    const blocks = new THREE.InstancedMesh(unit, faces, Math.max(1, filled.length));
    const m = new THREE.Matrix4();
    const size = new THREE.Vector3();
    filled.forEach(({ x, y }, i) => {
      const b = local(x, y);
      blocks.setMatrixAt(i, m.makeScale(...b.getSize(size).toArray()).setPosition(b.min));
    });
    blocks.count = filled.length;
    solid.add(blocks, lettering(plane, ran.get(plane.key) ?? new Set()));
    const name = caption(callable ? `${plane.title} ${plane.signature ?? ""}` : plane.title, 0.2, "#4a5c94");
    name.position.set(0.04, callable ? 0.002 : H - GAP, -0.1);
    name.geometry.translate(0, 0.2, 0);
    solid.add(name);
    group.add(solid);

    const lines: number[] = [], open: number[] = [];
    for (const c of filled) boxEdges(local(c.x, c.y), lines);
    for (const c of hollow) boxEdges(local(c.x, c.y), open);
    const edges = new THREE.LineSegments(new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(lines, 3)), new THREE.LineBasicMaterial({ color: ABYSS.edge, transparent: true, opacity: 0.9 }));
    const frames = new THREE.LineSegments(new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(open, 3)), new THREE.LineDashedMaterial({ color: ABYSS.hollow, dashSize: 0.08, gapSize: 0.08, transparent: true, opacity: 0.55 }));
    frames.computeLineDistances();
    edges.add(frames);
    group.add(edges);

    const pick = new THREE.InstancedMesh(unit, new THREE.MeshBasicMaterial({ visible: false }), Math.max(1, cells.length));
    cells.forEach(({ x, y }, i) => {
      const b = local(x, y);
      pick.setMatrixAt(i, m.makeScale(...b.getSize(size).toArray()).setPosition(b.min));
    });
    pick.count = cells.length;
    pick.userData.plane = plane.key;
    group.add(pick);
    group.updateMatrixWorld(true);
    pick.computeBoundingSphere();
    root.add(group);

    masses.set(plane.key, {
      plane, origin, solid, edges, pick, cells,
      min: origin.x, max: origin.x + plane.width * W,
      box: (x, y) => (plane.cells[y]?.[x] === undefined ? null : local(x, y).translate(origin)),
    });
  }
  const grid = new THREE.GridHelper(200, 100, 0x05182e, 0x05182e);
  grid.position.y = -0.01;
  root.add(grid);
  return { root, masses };
}
export type Massing = ReturnType<typeof buildMassing>;
