import * as THREE from "three";
import type { PlaneView, StepView, WorkbenchModel } from "./model";
import { cellOf, pack, type Packing, type Rect } from "./pack";

// The program as a compact layered object. A sentence is a tile, as tall as its wrapped
// text; a stanza a block of tiles; a plane a thin layer, its footprint packed from its
// stanzas (pack.ts); planes and callables stack into a module; modules into the whole.
// A blank cell is a hollow tile (it exists, holds no sentence); VOID, no cell, is nothing.
// Positions are computed, never stored: `arrange` places every layer for a spread
// (compact 0 … exploded 1) and an exposed plane, so the scene can move between them.

export type Composition = "stanza" | "articulated" | "section";
export const COMPOSITIONS: readonly Composition[] = ["stanza", "articulated", "section"];
export const INK = 0xf2f0ea;
const TILE = 0.05; // tile thickness
const PX = 150; // texture pixels per world unit
const FONT = 21; // sentence size, px
const LINE = 0.19; // line height, world

let measurer: CanvasRenderingContext2D | null = null;
const measure = (text: string) => {
  measurer ??= document.createElement("canvas").getContext("2d") as CanvasRenderingContext2D;
  measurer.font = `500 ${FONT}px 'IBM Plex Sans KR', sans-serif`;
  return measurer.measureText(text).width / PX;
};
const METRICS = { measure, line: LINE, pad: 0.13, gap: 0.035, stanzaGap: 0.2, columnGap: 0.16, minW: 1.15, maxW: 2.3, aspect: 1.5 };

export type Placed = {
  readonly plane: PlaneView;
  readonly packing: Packing;
  readonly origin: THREE.Vector3; // the layer's corner, top of its tiles; moved by `arrange`
  readonly size: THREE.Vector2; // footprint: width (x), depth (z)
  readonly pick: THREE.Mesh;
  readonly sheet: THREE.Group; // the sentences again, drawn over everything when the plane is entered
  readonly group: THREE.Group;
  readonly faces: THREE.MeshBasicMaterial;
  readonly name: THREE.Mesh; // its caption
  readonly stack: string; // which stack it belongs to
  readonly level: number; // its place in that stack, from the bottom
  rect(x: number, y: number): Rect | null;
  cell(local: THREE.Vector3): { x: number; y: number } | null;
};

function lettering(plane: PlaneView, p: Packing, ran: Set<string>): THREE.Mesh {
  const canvas = document.createElement("canvas");
  canvas.width = Math.ceil(p.width * PX);
  canvas.height = Math.ceil(p.depth * PX);
  const g = canvas.getContext("2d") as CanvasRenderingContext2D;
  const anchors = new Map(plane.anchors.map((a) => [`${a.x},${a.y}`, a.iterations]));
  p.rects.forEach((row, y) =>
    row.forEach((r, x) => {
      const lines = p.lines[y]?.[x] ?? [];
      if (lines.length === 0) return;
      const cx = r.x * PX + 0.08 * PX, cy = r.z * PX + (METRICS.pad / 2) * PX;
      // A sentence that never ran is set fainter.
      g.fillStyle = ran.has(`${x},${y}`) ? "rgba(244,242,236,0.95)" : "rgba(244,242,236,0.45)";
      g.font = `500 ${FONT}px 'IBM Plex Sans KR', sans-serif`;
      lines.forEach((l, i) => g.fillText(l, cx, cy + (i + 0.78) * LINE * PX));
      const loops = anchors.get(`${x},${y}`);
      if (loops) {
        g.fillStyle = "rgba(255,75,43,0.95)";
        g.font = `500 ${FONT - 6}px 'IBM Plex Mono', monospace`;
        g.textAlign = "right";
        g.fillText(`×${loops}`, (r.x + r.w) * PX - 8, cy + 0.78 * LINE * PX);
        g.textAlign = "left";
      }
    }),
  );
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(p.width, p.depth), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false, toneMapped: false }));
  mesh.rotation.x = -Math.PI / 2;
  mesh.position.set(p.width / 2, 0.003, p.depth / 2);
  return mesh;
}

export function caption(text: string, size: number, opacity: number, rgb = "244,242,236"): THREE.Mesh {
  const canvas = document.createElement("canvas");
  const g = canvas.getContext("2d") as CanvasRenderingContext2D;
  const font = `500 40px 'IBM Plex Sans KR', sans-serif`;
  g.font = font;
  canvas.width = Math.ceil(g.measureText(text).width) + 8;
  canvas.height = 52;
  g.font = font;
  g.fillStyle = `rgba(${rgb},${opacity})`;
  g.fillText(text, 2, 40);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  const w = (canvas.width / canvas.height) * size;
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w, size), new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthWrite: false, toneMapped: false }));
  mesh.geometry.translate(w / 2, -size / 2, 0);
  mesh.rotation.x = -Math.PI / 2;
  return mesh;
}

// Stacks, bottom to top. The appendix (※, the callables) is the substrate and the floors
// stand on it in their own order, ground floor first, so the top of a stack is the
// program's own volume; imported modules lie deepest. One stack of everything, or, for
// the section, one stack per module and kind.
function stacks(model: WorkbenchModel, composition: Composition): { name: string; planes: PlaneView[] }[] {
  const out: { name: string; planes: PlaneView[] }[] = [];
  for (const module of [...model.modules].reverse()) {
    const own = model.planes.filter((p) => p.module === module);
    const floors = own.filter((p) => p.kind === "floor"), callables = own.filter((p) => p.kind === "callable");
    if (composition === "section") {
      if (callables.length) out.push({ name: `${module}:callables`, planes: callables });
      if (floors.length) out.push({ name: `${module}:floors`, planes: floors });
    } else {
      if (!out[0]) out.push({ name: "all", planes: [] });
      out[0]!.planes.push(...callables, ...floors);
    }
  }
  return out;
}

export function buildArchitecture(model: WorkbenchModel, composition: Composition) {
  const root = new THREE.Group();
  const placed = new Map<string, Placed>();
  const unit = new THREE.BoxGeometry(1, TILE, 1).translate(0.5, -TILE / 2, 0.5);
  const ran = new Map<string, Set<string>>();
  for (const s of model.steps) {
    if (!ran.has(s.plane)) ran.set(s.plane, new Set());
    ran.get(s.plane)!.add(`${s.x},${s.y}`);
  }
  const order = stacks(model, composition);
  const total = model.planes.length;
  let index = 0;

  for (const stack of order)
    stack.planes.forEach((plane, level) => {
      const p = pack(plane, METRICS);
      const group = new THREE.Group();
      const callable = plane.kind === "callable";
      // Subtle layering: lower layers a shade lighter; callables a shade cooler.
      const depth = index / Math.max(1, total - 1);
      index += 1;
      const tone = 0.135 - 0.03 * depth;
      const faces = new THREE.MeshBasicMaterial({ color: new THREE.Color().setRGB(tone, tone * (callable ? 1.02 : 1), tone * (callable ? 1.08 : 1.01), THREE.SRGBColorSpace), toneMapped: false });
      const filled: Rect[] = [], hollow: Rect[] = [];
      p.rects.forEach((row, y) => row.forEach((r, x) => (plane.cells[y]?.[x]?.text == null ? hollow : filled).push(r)));
      const tiles = new THREE.InstancedMesh(unit, faces, Math.max(1, filled.length));
      const m = new THREE.Matrix4();
      filled.forEach((r, i) => tiles.setMatrixAt(i, m.makeScale(r.w, 1, r.d).setPosition(r.x, 0, r.z)));
      tiles.count = filled.length;
      group.add(tiles);
      // Hairline edges on every tile's top, blanks included.
      const edge: number[] = [];
      for (const r of [...filled, ...hollow]) {
        const [x0, x1, z0, z1] = [r.x, r.x + r.w, r.z, r.z + r.d];
        edge.push(x0, 0.001, z0, x1, 0.001, z0, x1, 0.001, z0, x1, 0.001, z1, x1, 0.001, z1, x0, 0.001, z1, x0, 0.001, z1, x0, 0.001, z0);
      }
      group.add(new THREE.LineSegments(new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(edge, 3)), new THREE.LineBasicMaterial({ color: INK, transparent: true, opacity: callable ? 0.22 : 0.3, toneMapped: false })));
      const letters = lettering(plane, p, ran.get(plane.key) ?? new Set());
      letters.renderOrder = 1; // after its tiles, also when the layer is dimmed and both are transparent
      group.add(letters);
      // The plane's name, small, behind its back edge; a callable's with its signature.
      const name = caption(callable ? `${plane.title} ${plane.signature ?? ""}` : plane.title, 0.15, 0.5);
      name.position.set(0, 0.002, -0.03);
      name.geometry.translate(0, 0.15, 0);
      group.add(name);

      const sheet = new THREE.Group();
      const paper = new THREE.Mesh(new THREE.PlaneGeometry(p.width + 0.2, p.depth + 0.2), new THREE.MeshBasicMaterial({ color: 0x070708, transparent: true, opacity: 0.72, depthTest: false, depthWrite: false }));
      paper.rotation.x = -Math.PI / 2;
      paper.position.set(p.width / 2, 0, p.depth / 2);
      const top = letters.clone();
      top.material = (letters.material as THREE.MeshBasicMaterial).clone();
      (top.material as THREE.MeshBasicMaterial).depthTest = false;
      paper.renderOrder = 1;
      top.renderOrder = 2;
      sheet.add(paper, top);

      const pick = new THREE.Mesh(new THREE.PlaneGeometry(p.width, p.depth), new THREE.MeshBasicMaterial({ visible: false }));
      pick.rotation.x = -Math.PI / 2;
      pick.position.set(p.width / 2, 0.01, p.depth / 2);
      pick.userData.plane = plane.key;
      group.add(pick);
      root.add(group);
      placed.set(plane.key, {
        plane, packing: p, origin: new THREE.Vector3(), size: new THREE.Vector2(p.width, p.depth), pick, sheet, group, faces, name, stack: stack.name, level,
        rect: (x, y) => p.rects[y]?.[x] ?? null,
        cell: (local) => cellOf(p, local.x, local.z),
      });
    });

  const captions = new THREE.Group(); // module names at the foot of the section's stacks
  root.add(captions);
  const grid = new THREE.GridHelper(80, 160, 0x141416, 0x141416);
  grid.position.y = -0.02;
  root.add(grid);

  // Every layer's corner for a spread and an exposed plane: the layers above the exposed
  // one lift away from it, so it can be read in place with the rest still around it.
  const arrange = (spread: number, exposed: string | null): Map<string, THREE.Vector3> => {
    const gap = 0.11 + 0.95 * spread;
    const out = new Map<string, THREE.Vector3>();
    const lifted = exposed ? placed.get(exposed) : undefined;
    const deepest = Math.max(...[...placed.values()].map((p) => p.size.y));
    // The section: stacks side by side in order, wrapping onto a second row when the
    // row grows much wider than the rows are deep, so the whole stays compact.
    const shelf = new Map<string, { x: number; z: number }>();
    {
      const sizes = order.map((st) => ({ name: st.name, w: Math.max(...st.planes.map((p) => placed.get(p.key)!.size.x)), d: Math.max(...st.planes.map((p) => placed.get(p.key)!.size.y)) }));
      const area = sizes.reduce((a, s) => a + (s.w + 0.3) * (s.d + 0.3), 0);
      const limit = Math.max(Math.max(...sizes.map((s) => s.w)), Math.sqrt(area * 1.6));
      let sx = 0, sz = 0, rowD = 0;
      for (const s of sizes) {
        if (sx > 0 && sx + s.w > limit) {
          sx = 0;
          sz += rowD + 0.3;
          rowD = 0;
        }
        shelf.set(s.name, { x: sx, z: sz });
        sx += s.w + 0.3;
        rowD = Math.max(rowD, s.d);
      }
    }
    const feet: { name: string; x: number; z: number }[] = [];
    for (const stack of order) {
      const own = stack.planes.map((p) => placed.get(p.key)!);
      const W = Math.max(...own.map((p) => p.size.x)), D = Math.max(...own.map((p) => p.size.y));
      let y = 0.06;
      own.forEach((p, level) => {
        const prev = own[level - 1];
        if (prev && prev.plane.module !== p.plane.module) y += gap * 0.9; // a module begins
        const lift = lifted && lifted.stack === p.stack && level > lifted.level ? 1.4 + 0.5 * lifted.size.y : 0;
        let ox: number, oz: number;
        if (composition === "stanza") {
          ox = -p.size.x / 2;
          oz = -p.size.y / 2;
        } else if (composition === "articulated") {
          // Differently sized layers, each shifted a little, mostly one way: floors hold
          // the back-left corner, callables the front-right, and each layer steps a
          // little further out, so every one shows an edge.
          const step = 0.16 * level;
          if (p.plane.kind === "floor") {
            ox = -W / 2 + step;
            oz = -D / 2;
          } else {
            ox = W / 2 - p.size.x + step;
            oz = D / 2 - p.size.y + step * 0.5;
          }
        } else {
          ox = shelf.get(stack.name)!.x;
          oz = shelf.get(stack.name)!.z;
        }
        out.set(p.plane.key, new THREE.Vector3(ox, y + lift, oz));
        // Captions would pile up in a tight stack: only the top of each stack, the exposed
        // plane and the one above it, or every plane once the stack is spread, is named.
        p.name.visible = spread > 0.3 || level === own.length - 1 || !!lifted && (p === lifted || (lifted.stack === p.stack && level === lifted.level + 1));
        y += gap;
      });
      if (composition === "section") feet.push({ name: stack.name, ...shelf.get(stack.name)!, z: shelf.get(stack.name)!.z + D });
    }
    captions.clear();
    if (composition === "section") {
      const box = new THREE.Box3();
      for (const [key, v] of out) box.expandByPoint(v).expandByPoint(v.clone().add(new THREE.Vector3(placed.get(key)!.size.x, 0, placed.get(key)!.size.y)));
      const shift = box.getCenter(new THREE.Vector3()).setY(0).negate();
      for (const v of out.values()) v.add(shift);
      for (const f of feet) {
        const [module, kind] = f.name.split(":");
        const c = caption(kind === "floors" ? (module as string) : `${module} ※`, 0.18, 0.55);
        c.position.set(f.x + shift.x, 0, f.z + shift.z + 0.06);
        c.geometry.translate(0, 0, 0);
        captions.add(c);
      }
    }
    return out;
  };

  const cellAt = (s: StepView) => {
    const p = placed.get(s.plane), r = p?.rect(s.x, s.y);
    return p && r ? p.origin.clone().add(new THREE.Vector3(r.x + r.w / 2, 0, r.z + r.d / 2)) : new THREE.Vector3();
  };
  return { root, placed, arrange, cellAt };
}
