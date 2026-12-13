import * as THREE from "three";
import type { PlaneView, StepView, WorkbenchModel } from "./model";

// The program as a stack of tiles. Each sentence is a tile, packed tight; a blank is a
// missing tile. A long plane wraps into columns so it stays a compact block. Every plane
// is a layer of one stack, close above the last. Display only: program coordinates
// (x, y) are unchanged and map to tiles through `at`.

export const CELL_W = 1.7; // one tile, x
export const CELL_D = 0.62; // one tile, z
const GUTTER = 0.05; // between tiles
const COLUMN = 0.22; // between wrapped columns
const TILE = 0.07; // tile thickness
export const INK = 0xf2f0ea;

export type Placed = {
  readonly plane: PlaneView;
  readonly origin: THREE.Vector3; // the block's corner, top of its tiles
  readonly size: THREE.Vector2; // the block's width (x) and depth (z)
  readonly pick: THREE.Mesh;
  readonly sheet: THREE.Group; // the sentences again, drawn over everything when the plane is entered
  readonly group: THREE.Group;
  at(x: number, y: number): THREE.Vector3; // a cell's corner, local to the block
  cell(local: THREE.Vector3): { x: number; y: number } | null; // the inverse
};

// How a plane wraps: rows per column, chosen so the block is roughly square.
function wrap(plane: PlaneView) {
  const W = Math.max(1, plane.width), H = Math.max(1, plane.height);
  const columns = Math.max(1, Math.round(Math.sqrt((H * CELL_D) / (W * CELL_W))));
  const rows = Math.ceil(H / columns);
  const step = W * CELL_W + COLUMN;
  return {
    rows,
    width: Math.ceil(H / rows) * step - COLUMN,
    depth: Math.min(H, rows) * CELL_D,
    at: (x: number, y: number) => new THREE.Vector3(Math.floor(y / rows) * step + x * CELL_W, 0, (y % rows) * CELL_D),
    cell: (local: THREE.Vector3) => {
      const c = Math.floor(local.x / step), x = Math.floor((local.x - c * step) / CELL_W), r = Math.floor(local.z / CELL_D);
      const y = c * rows + r;
      return x >= 0 && x < W && r >= 0 && r < rows && y < H ? { x, y } : null;
    },
  };
}

function lettering(plane: PlaneView, w: ReturnType<typeof wrap>): THREE.Mesh {
  const PX = 180 / CELL_W; // pixels per world unit
  const canvas = document.createElement("canvas");
  canvas.width = Math.ceil(w.width * PX);
  canvas.height = Math.ceil(w.depth * PX);
  const g = canvas.getContext("2d") as CanvasRenderingContext2D;
  const anchors = new Map(plane.anchors.map((a) => [`${a.x},${a.y}`, a.iterations]));
  plane.cells.forEach((row, y) =>
    row.forEach((cell, x) => {
      if (cell.text === null) return;
      const p = w.at(x, y);
      const cx = p.x * PX + 8, cy = p.z * PX;
      const loops = anchors.get(`${x},${y}`);
      if (loops) {
        g.fillStyle = "rgba(255,75,43,0.9)";
        g.font = "500 11px 'IBM Plex Mono', monospace";
        g.fillText(`↺${loops}`, cx + CELL_W * PX - 40, cy + 14);
      }
      g.fillStyle = "rgba(246,244,238,0.92)";
      g.font = "500 15px 'IBM Plex Sans KR', sans-serif";
      let text = "";
      let ly = cy + 22;
      for (const word of cell.text.split(" ")) {
        const next = text ? `${text} ${word}` : word;
        if (g.measureText(next).width > CELL_W * PX - 18 && text) {
          g.fillText(text, cx, ly);
          text = word;
          ly += 17;
        } else text = next;
      }
      g.fillText(text, cx, ly);
    }),
  );
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w.width, w.depth), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false, toneMapped: false }));
  mesh.rotation.x = -Math.PI / 2;
  mesh.position.set(w.width / 2, 0.004, w.depth / 2);
  return mesh;
}

function title(text: string): THREE.Mesh {
  const canvas = document.createElement("canvas");
  canvas.width = 512;
  canvas.height = 48;
  const g = canvas.getContext("2d") as CanvasRenderingContext2D;
  g.fillStyle = "rgba(246,244,238,0.55)";
  g.font = "500 28px 'IBM Plex Sans KR', sans-serif";
  g.fillText(text, 2, 34);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(3.2, 0.3), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false, toneMapped: false }));
  mesh.geometry.translate(1.6, 0, 0);
  mesh.rotation.x = -Math.PI / 2;
  return mesh;
}

// One stack, in reading order: each module's floors, then its callables. Layers sit
// close; a new module leaves a little more room. Blocks are centred on one axis.
export function layout(model: WorkbenchModel, spread: number): Map<string, THREE.Vector3> {
  const gap = 0.24 + 0.36 * spread;
  const origins = new Map<string, THREE.Vector3>();
  let y = 0.4;
  let level = 0;
  for (const module of model.modules) {
    const own = model.planes.filter((p) => p.module === module);
    for (const p of [...own.filter((q) => q.kind === "floor"), ...own.filter((q) => q.kind === "callable")]) {
      const w = wrap(p);
      // Each layer a little behind the one below, so every edge shows: a stacked deck.
      origins.set(p.key, new THREE.Vector3(-w.width / 2 - level * 0.28, y, -w.depth / 2 - level * 0.28));
      y += gap;
      level += 1;
    }
    y += gap * 0.8;
  }
  return origins;
}

export function buildArchitecture(model: WorkbenchModel, spread: number): { root: THREE.Group; placed: Map<string, Placed>; cellAt: (step: StepView) => THREE.Vector3 } {
  const root = new THREE.Group();
  const placed = new Map<string, Placed>();
  const origins = layout(model, spread);
  const tile = new THREE.BoxGeometry(CELL_W - GUTTER, TILE, CELL_D - GUTTER);
  tile.translate(CELL_W / 2, -TILE / 2, CELL_D / 2);
  const edges = new THREE.EdgesGeometry(tile);
  const total = model.planes.length;

  model.planes.forEach((plane, index) => {
    const origin = origins.get(plane.key);
    if (!origin) return;
    const w = wrap(plane);
    const group = new THREE.Group();
    group.position.copy(origin);
    // Subtle layering: lower layers a shade denser, callables a shade fainter.
    const depth = 1 - index / Math.max(1, total);
    const shade = (plane.kind === "callable" ? 0.075 : 0.1) + 0.03 * (1 - depth);
    const face = new THREE.MeshBasicMaterial({ color: new THREE.Color(shade, shade, shade * 1.04), toneMapped: false });
    const edge = new THREE.LineBasicMaterial({ color: INK, transparent: true, opacity: plane.kind === "callable" ? 0.35 : 0.55, toneMapped: false });
    const cells = plane.cells.flatMap((row, y) => row.map((c, x) => ({ c, x, y }))).filter(({ c }) => c.text !== null);
    const faces = new THREE.InstancedMesh(tile, face, Math.max(1, cells.length));
    const m = new THREE.Matrix4();
    cells.forEach(({ x, y }, i) => {
      const p = w.at(x, y);
      faces.setMatrixAt(i, m.makeTranslation(p.x, 0, p.z));
      const e = new THREE.LineSegments(edges, edge);
      e.position.copy(p);
      group.add(e);
    });
    faces.count = cells.length;
    group.add(faces);
    const letters = lettering(plane, w);
    group.add(letters);
    const name = title(plane.kind === "callable" ? `${plane.title}  ${plane.signature ?? ""}` : `${plane.module} · ${plane.title}`);
    name.position.set(0, 0.002, -0.18);
    group.add(name);

    const sheet = new THREE.Group();
    const paper = new THREE.Mesh(new THREE.PlaneGeometry(w.width + 0.2, w.depth + 0.2), new THREE.MeshBasicMaterial({ color: 0x070708, transparent: true, opacity: 0.7, depthTest: false, depthWrite: false }));
    paper.rotation.x = -Math.PI / 2;
    paper.position.set(w.width / 2, 0, w.depth / 2);
    const top = letters.clone();
    top.material = (letters.material as THREE.MeshBasicMaterial).clone();
    (top.material as THREE.MeshBasicMaterial).depthTest = false;
    paper.renderOrder = 1;
    top.renderOrder = 2;
    sheet.add(paper, top);
    sheet.position.copy(origin);

    const pick = new THREE.Mesh(new THREE.PlaneGeometry(w.width, w.depth), new THREE.MeshBasicMaterial({ visible: false }));
    pick.rotation.x = -Math.PI / 2;
    pick.position.set(w.width / 2, 0.01, w.depth / 2);
    pick.userData.plane = plane.key;
    group.add(pick);
    root.add(group);
    placed.set(plane.key, { plane, origin, size: new THREE.Vector2(w.width, w.depth), pick, group, sheet, at: w.at, cell: w.cell });
  });

  const cellAt = (s: StepView) => {
    const p = placed.get(s.plane);
    return p ? p.origin.clone().add(p.at(s.x, s.y)).add(new THREE.Vector3(CELL_W / 2, 0, CELL_D / 2)) : new THREE.Vector3();
  };
  const grid = new THREE.GridHelper(60, 120, 0x161618, 0x161618);
  root.add(grid);
  return { root, placed, cellAt };
}
