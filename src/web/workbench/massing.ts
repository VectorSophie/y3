import * as THREE from "three";
import type { PlaneView, WorkbenchModel } from "./model";
import { breakLines } from "./pack";

// The program as built mass, on one lattice of cubes. Every cell is a cube at its own
// coordinates inside its structure — column x east, row y south, floor z up — so the
// shape of the code is the shape of the building. A blank cell keeps its place as a faint
// footprint; VOID, no cell, is nothing. Each callable is a structure of its own, placed
// on the same lattice next to the cell that first calls it: touching it if it can, low
// rather than high, resting on something rather than floating, and never on top of
// another structure's cells. Placement is computed from the program, never random.

export const GAP = 0.06;
export const ABYSS = { bg: 0x000c18, fg: 0x6688cc, dim: 0x384887, gold: 0xddbb88, time: 0xff5a3c };
// Faces in BoxGeometry order: east, west, top, bottom, south, north. Flat colour by
// orientation stands in for light, as in the drawings.
const FLOOR = [0x1b3156, 0x132643, 0x2b4874, 0x0a1426, 0x12213a, 0x152a4a];
const QUIET = [0x15284a, 0x0f1f39, 0x1f365b, 0x0a1426, 0x0e1b32, 0x10213c]; // never ran
const CALL = [0x252a5a, 0x1b1f48, 0x363d78, 0x0c0d24, 0x181c42, 0x1d2250];

export type Mass = {
  readonly plane: PlaneView;
  readonly origin: THREE.Vector3; // lattice position of cell (0,0) at floor 0
  readonly solid: THREE.Group; // cubes and roofs: hidden when sliced away
  readonly roofs: THREE.Mesh[];
  readonly edges: THREE.LineSegments;
  readonly pick: THREE.InstancedMesh;
  readonly cells: readonly { x: number; y: number }[]; // pick instance → cell
  box(x: number, y: number): THREE.Box3 | null;
};

let ctx: CanvasRenderingContext2D | null = null;
const pen = () => (ctx ??= document.createElement("canvas").getContext("2d") as CanvasRenderingContext2D);
const font = (px: number) => `500 ${px}px 'IBM Plex Sans KR', sans-serif`;

// Roofs, two ways: the sentences, for reading close up, and for the overview a few
// strokes as long as the sentence's lines, which keep its shape without its letters.
function roofs(plane: PlaneView, ran: Set<string>): { text: THREE.CanvasTexture; marks: THREE.CanvasTexture } {
  const px = Math.min(180, 8000 / plane.width, 8000 / plane.height);
  const make = () => {
    const c = document.createElement("canvas");
    c.width = Math.ceil(plane.width * px);
    c.height = Math.ceil(plane.height * px);
    return c;
  };
  const text = make(), marks = make();
  const t = text.getContext("2d") as CanvasRenderingContext2D, m = marks.getContext("2d") as CanvasRenderingContext2D;
  const g = pen();
  const size = 0.135;
  const measure = (s: string) => {
    g.font = font(size * px);
    return g.measureText(s).width / px;
  };
  const anchors = new Map(plane.anchors.map((a) => [`${a.x},${a.y}`, a.iterations]));
  plane.cells.forEach((row, y) =>
    row.forEach((cell, x) => {
      if (cell.text === null) return;
      const on = ran.has(`${x},${y}`);
      let lines = breakLines(cell.text, 0.8, measure);
      if (lines.length > 4) lines = [...lines.slice(0, 3), `${lines.slice(3).join(" ").slice(0, 4)}…`];
      const lh = 0.18, top = y + (1 - lines.length * lh) / 2;
      t.font = font(size * px);
      t.fillStyle = on ? "#c3d3f5" : "#6d82b8";
      lines.forEach((l, i) => t.fillText(l, (x + 0.1) * px, (top + (i + 0.78) * lh) * px));
      // Marks: at most three strokes, set diagonally across the roof like the drawings.
      m.strokeStyle = on ? "rgba(170,195,240,0.75)" : "rgba(120,145,200,0.4)";
      m.lineWidth = 0.035 * px;
      m.lineCap = "round";
      lines.slice(0, 3).forEach((l, i) => {
        const len = Math.min(0.62, 0.16 + measure(l) * 0.62);
        const y0 = y + 0.34 + i * 0.16;
        m.beginPath();
        m.moveTo((x + 0.18) * px, y0 * px);
        m.lineTo((x + 0.18 + len) * px, (y0 - len * 0.32) * px);
        m.stroke();
      });
      const loops = anchors.get(`${x},${y}`);
      if (loops) {
        for (const [c, s] of [[t, 0.11], [m, 0.16]] as const) {
          c.font = `600 ${s * px}px 'IBM Plex Mono', monospace`;
          c.fillStyle = "#ddbb88";
          c.textAlign = "right";
          c.fillText(`×${loops}`, (x + 0.92) * px, (y + 0.2) * px);
          c.textAlign = "left";
        }
      }
    }),
  );
  const tex = (c: HTMLCanvasElement) => {
    const tx = new THREE.CanvasTexture(c);
    tx.colorSpace = THREE.SRGBColorSpace;
    tx.anisotropy = 8;
    return tx;
  };
  return { text: tex(text), marks: tex(marks) };
}

const key = (x: number, y: number, z: number) => `${x},${y},${z}`;

// Where every structure stands on the lattice.
function compose(model: WorkbenchModel): Map<string, THREE.Vector3> {
  const at = new Map<string, THREE.Vector3>();
  const taken = new Set<string>(); // lattice cells (x east, y up, z south)
  const main = new Set<string>(); // the main volume's cells, whose roofs must stay readable
  const occupy = (p: PlaneView, o: THREE.Vector3) => {
    const floor = p.kind === "floor" ? p.z : 0;
    p.cells.forEach((row, y) => row.forEach((_, x) => {
      taken.add(key(o.x + x, o.y + floor, o.z + y));
      if (p.kind === "floor") main.add(key(o.x + x, o.y + floor, o.z + y));
    }));
  };
  for (const p of model.planes) if (p.kind === "floor") {
    at.set(p.key, new THREE.Vector3(0, 0, 0));
    occupy(p, at.get(p.key)!);
  }
  // The cell that first calls each callable, in world lattice coordinates.
  const caller = new Map<string, THREE.Vector3>();
  model.steps.forEach((s, i) => {
    const prev = model.steps[i - 1];
    if (s.jump !== "call" || !prev || caller.has(s.plane) || prev.plane === s.plane) return;
    const o = at.get(prev.plane);
    const pv = model.planes.find((p) => p.key === prev.plane);
    if (o && pv) caller.set(s.plane, new THREE.Vector3(o.x + prev.x, o.y + (pv.kind === "floor" ? pv.z : 0), o.z + prev.y));
  });
  const callables = model.planes.filter((p) => p.kind === "callable");
  const order = (p: PlaneView) => (caller.has(p.key) ? [...caller.keys()].indexOf(p.key) : 1e6);
  callables.sort((a, b) => order(a) - order(b));
  const bounds = () => {
    const b = new THREE.Box3();
    for (const k of taken) b.expandByPoint(new THREE.Vector3(...(k.split(",").map(Number) as [number, number, number])));
    return b;
  };
  for (const p of callables) {
    const box = bounds();
    // Unplaced callers (never called): beside the whole, at its north-east ground corner.
    const a = caller.get(p.key) ?? (at.size ? new THREE.Vector3(box.max.x + 1, 0, box.min.z) : new THREE.Vector3());
    let best: { o: THREE.Vector3; score: number } | null = null;
    for (let oy = Math.max(0, a.y - 1); oy <= a.y + 1; oy++)
      for (let ox = a.x - p.width - 1; ox <= a.x + 2; ox++)
        for (let oz = a.z - p.height - 1; oz <= a.z + 2; oz++) {
          let clash = false, near = Infinity, floating = 0, covering = 0;
          for (let y = 0; y < p.height && !clash; y++)
            for (let x = 0; x < p.width; x++) {
              const c = [ox + x, oy, oz + y] as const;
              if (taken.has(key(...c))) {
                clash = true;
                break;
              }
              near = Math.min(near, Math.abs(c[0] - a.x) + Math.abs(c[1] - a.y) + Math.abs(c[2] - a.z));
              if (oy > 0 && !taken.has(key(c[0], oy - 1, c[2]))) floating += 1;
              if (main.has(key(c[0], oy - 1, c[2]))) covering += 1;
            }
          if (clash) continue;
          const grown = bounds().expandByPoint(new THREE.Vector3(ox, oy, oz)).expandByPoint(new THREE.Vector3(ox + p.width - 1, oy, oz + p.height - 1));
          const size = grown.getSize(new THREE.Vector3());
          const score = near * 3 + oy * 0.6 + (floating / (p.width * p.height)) * 2 + covering * 1.5 + (size.x + size.z) * 0.25;
          if (!best || score < best.score) best = { o: new THREE.Vector3(ox, oy, oz), score };
        }
    const o = best?.o ?? new THREE.Vector3(box.max.x + 2, 0, 0);
    at.set(p.key, o);
    occupy(p, o);
  }
  return at;
}

function boxEdges(b: THREE.Box3, out: number[]) {
  const [x0, y0, z0, x1, y1, z1] = [b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z];
  const c = [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1], [x0, y1, z0], [x1, y1, z0], [x1, y1, z1], [x0, y1, z1]] as const;
  for (const [a, b2] of [[0, 1], [1, 2], [2, 3], [3, 0], [4, 5], [5, 6], [6, 7], [7, 4], [0, 4], [1, 5], [2, 6], [3, 7]] as const) out.push(...c[a], ...c[b2]);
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
  const at = compose(model);
  const occupied = new Set<string>(); // filled cubes, for routing

  for (const plane of model.planes) {
    const origin = at.get(plane.key) ?? new THREE.Vector3();
    const callable = plane.kind === "callable";
    const floor = callable ? 0 : plane.z;
    const local = (x: number, y: number) => new THREE.Box3(new THREE.Vector3(x + GAP / 2, floor + GAP / 2, y + GAP / 2), new THREE.Vector3(x + 1 - GAP / 2, floor + 1 - GAP / 2, y + 1 - GAP / 2));
    const filled: { x: number; y: number }[] = [], blank: { x: number; y: number }[] = [];
    plane.cells.forEach((row, y) => row.forEach((c, x) => (c.text === null ? blank : filled).push({ x, y })));
    const cells = [...filled, ...blank];
    const seen = ran.get(plane.key) ?? new Set();

    const group = new THREE.Group();
    group.position.copy(origin);
    const solid = new THREE.Group();
    const m = new THREE.Matrix4();
    const size = new THREE.Vector3();
    for (const [list, colors] of [[filled.filter((c) => callable || seen.has(`${c.x},${c.y}`)), callable ? CALL : FLOOR], [filled.filter((c) => !callable && !seen.has(`${c.x},${c.y}`)), QUIET]] as const) {
      if (!list.length) continue;
      const cubes = new THREE.InstancedMesh(unit, colors.map((color) => new THREE.MeshBasicMaterial({ color })), list.length);
      list.forEach(({ x, y }, i) => {
        const b = local(x, y);
        cubes.setMatrixAt(i, m.makeScale(...b.getSize(size).toArray()).setPosition(b.min));
      });
      solid.add(cubes);
    }
    for (const c of filled) occupied.add(key(origin.x + c.x, origin.y + floor, origin.z + c.y));

    const { text, marks } = roofs(plane, seen);
    const roof = new THREE.Mesh(new THREE.PlaneGeometry(plane.width, plane.height), new THREE.MeshBasicMaterial({ map: marks, transparent: true, depthWrite: false }));
    roof.rotation.x = -Math.PI / 2;
    roof.position.set(plane.width / 2, floor + 1 - GAP / 2 + 0.003, plane.height / 2);
    roof.renderOrder = 1;
    roof.userData = { text, marks };
    solid.add(roof);
    group.add(solid);

    const lines: number[] = [];
    for (const c of filled) boxEdges(local(c.x, c.y), lines);
    const edges = new THREE.LineSegments(new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(lines, 3)), new THREE.LineBasicMaterial({ color: 0x7b98cc, transparent: true, opacity: 0.55 }));
    // A blank cell: a dot on its floor, as the source writes it.
    const dots = blank.map((c) => local(c.x, c.y)).flatMap((b) => [(b.min.x + b.max.x) / 2, b.min.y + 0.01, (b.min.z + b.max.z) / 2]);
    const footprints = new THREE.Points(new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(dots, 3)), new THREE.PointsMaterial({ color: 0x3a5288, size: 3, sizeAttenuation: false }));
    edges.add(footprints);
    group.add(edges);

    const pick = new THREE.InstancedMesh(unit, new THREE.MeshBasicMaterial({ visible: false }), Math.max(1, cells.length));
    cells.forEach(({ x, y }, i) => {
      const b = local(x, y);
      // A blank cell is picked by a thin slab at its floor, so it never hides what is behind it.
      if (plane.cells[y]?.[x]?.text === null) b.max.y = b.min.y + 0.08;
      pick.setMatrixAt(i, m.makeScale(...b.getSize(size).toArray()).setPosition(b.min));
    });
    pick.userData.plane = plane.key;
    group.add(pick);
    group.updateMatrixWorld(true);
    pick.computeBoundingSphere();
    root.add(group);

    masses.set(plane.key, {
      plane, origin, solid, roofs: [roof], edges, pick, cells,
      box: (x, y) => (plane.cells[y]?.[x] === undefined ? null : local(x, y).translate(origin)),
    });
  }
  return { root, masses, occupied };
}
export type Massing = ReturnType<typeof buildMassing>;
