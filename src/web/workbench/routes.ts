import * as THREE from "three";
import { chamfer, clean, dashes } from "./bands";
import { GAP } from "./massing";
import type { StepView, ThreadView, WorkbenchModel } from "./model";

// Where the bands go, as data: polylines on the lattice, shared by the web scene and the
// desktop bridge, so both draw the same routes. Execution: a chevron on the roofs for a
// plain step, a stair on a free wall between floors, a run along the roof gutters for a
// jump on one level, otherwise an over-route just clear of the roofs it crosses. Time:
// from the face of the cell that stated a relation to the cell it settled, through the
// free space beside the structure where it can, over the local roofs where it cannot,
// never over the whole building by default.

export type RouteStyle = "step" | "move" | "time";
export type Route = {
  readonly style: RouteStyle;
  readonly points: THREE.Vector3[];
  readonly head: boolean;
  readonly ghost: boolean; // drawn faintly through what hides it
  readonly face?: THREE.Vector3; // the wall a vertical run lies on
  readonly from: number; // the steps it joins (1-based), for picking and inspection
  readonly to: number;
  readonly thread?: ThreadView & { readonly n: number };
  readonly part?: "near" | "far" | "dash" | "ring";
};

// Band thicknesses, so routes sit on the faces rather than in them.
export const THICK: Record<RouteStyle, number> = { step: 0.015, move: 0.03, time: 0.085 };
export const SIDES = [new THREE.Vector3(-1, 0, 0), new THREE.Vector3(0, 0, 1), new THREE.Vector3(1, 0, 0), new THREE.Vector3(0, 0, -1)];

type Port = { p: THREE.Vector3; out: THREE.Vector3 };

export type RouteInput = {
  readonly model: WorkbenchModel;
  readonly step: number; // routes up to this step
  readonly lattice: (s: StepView) => THREE.Vector3; // a step's cell, lower corner
  readonly filled: ReadonlySet<string>; // "x,y,z" of the cells drawn
  readonly live: (plane: string) => boolean;
};

export function routes({ model, step, lattice, filled, live }: RouteInput): Route[] {
  const out: Route[] = [];
  const free = (v: THREE.Vector3) => !filled.has(`${v.x},${v.y},${v.z}`);
  let top = 0;
  for (const k of filled) top = Math.max(top, Number(k.split(",")[1]) + 1);
  const openAbove = (c: THREE.Vector3) => {
    for (let y = c.y + 1; y <= top; y++) if (!free(new THREE.Vector3(c.x, y, c.z))) return false;
    return true;
  };
  // Where a band meets a cell: on its roof if nothing stands over it, else on a free side.
  const port = (c: THREE.Vector3, toward: THREE.Vector3, thick: number): Port => {
    if (openAbove(c)) return { p: new THREE.Vector3(c.x + 0.5, c.y + 1 - GAP / 2 + thick + 0.01, c.z + 0.5), out: new THREE.Vector3(0, 1, 0) };
    const sides = [...SIDES].sort((a, b) => b.dot(toward) - a.dot(toward));
    const side = sides.find((d) => free(c.clone().add(d))) ?? sides[0]!;
    return { p: new THREE.Vector3(c.x + 0.5 + side.x * 0.47, c.y + 0.5, c.z + 0.5 + side.z * 0.47), out: side.clone() };
  };
  // The highest roof under a route's way from one column to another.
  const ceiling = (a: THREE.Vector3, b: THREE.Vector3) => {
    let h = 0;
    for (const k of filled) {
      const [x, y, z] = k.split(",").map(Number) as [number, number, number];
      const onA = Math.abs(z + 0.5 - a.z) < 0.6 && x + 0.5 >= Math.min(a.x, b.x) - 0.6 && x + 0.5 <= Math.max(a.x, b.x) + 0.6;
      const onB = Math.abs(x + 0.5 - b.x) < 0.6 && z + 0.5 >= Math.min(a.z, b.z) - 0.6 && z + 0.5 <= Math.max(a.z, b.z) + 0.6;
      if (onA || onB) h = Math.max(h, y + 1);
    }
    return h;
  };
  const over = (a: Port, b: Port, height: (h: number) => number, off: number): THREE.Vector3[] => {
    const a1 = a.p.clone().addScaledVector(a.out, off), b1 = b.p.clone().addScaledVector(b.out, off);
    const cruise = Math.max(height(ceiling(a1, b1)), a1.y, b1.y);
    return [a.p, a1, new THREE.Vector3(a1.x, cruise, a1.z), new THREE.Vector3(b1.x, cruise, a1.z), new THREE.Vector3(b1.x, cruise, b1.z), b1, b.p];
  };
  // Every lattice cell a polyline passes through is empty.
  const clear = (pts: readonly THREE.Vector3[]) => {
    for (let i = 1; i < pts.length; i++) {
      const a = pts[i - 1]!, b = pts[i]!, n = Math.ceil(a.distanceTo(b) / 0.2);
      for (let k = 0; k <= n; k++) {
        const p = a.clone().lerp(b, k / n);
        if (!free(new THREE.Vector3(Math.floor(p.x), Math.floor(p.y), Math.floor(p.z)))) return false;
      }
    }
    return true;
  };

  // A jump within one level, laid flat along the gutters between the roofs (where the
  // roofs' margins meet); null where something stands on the way.
  const gutter = (A: THREE.Vector3, B: THREE.Vector3): THREE.Vector3[] | null => {
    if (A.y !== B.y) return null;
    const y = A.y + 1 - GAP / 2 + THICK.move + 0.004;
    const sx = Math.sign(B.x - A.x), sz = Math.sign(B.z - A.z);
    const gx = sx === 0 ? A.x + 1 : A.x + (sx > 0 ? 1 : 0);
    const gz = sz === 0 ? A.z + 1 : B.z + (sz > 0 ? 0 : 1);
    const pts = sx === 0
      ? [new THREE.Vector3(gx, y, A.z + 0.5), new THREE.Vector3(gx, y, B.z + 0.5)]
      : sz === 0
        ? [new THREE.Vector3(A.x + 0.5, y, gz), new THREE.Vector3(B.x + 0.5, y, gz)]
        : [new THREE.Vector3(gx, y, A.z + 0.5), new THREE.Vector3(gx, y, gz), new THREE.Vector3(B.x + 0.5, y, gz)];
    for (let i = 1; i < pts.length; i++) {
      const a = pts[i - 1]!, b = pts[i]!;
      for (let t = 0; t <= 1.0001; t += 0.25) {
        const p = a.clone().lerp(b, t);
        for (const [dx, dz] of [[-0.5, -0.5], [0.5, -0.5], [-0.5, 0.5], [0.5, 0.5]] as const)
          if (filled.has(`${Math.floor(p.x + dx * 0.98)},${A.y + 1},${Math.floor(p.z + dz * 0.98)}`)) return null;
      }
    }
    return pts;
  };

  // Execution: each transition the run has made so far, once.
  const seen = new Set<string>();
  let lane = 0;
  for (let i = 1; i < Math.min(step, model.steps.length); i++) {
    const a = model.steps[i - 1]!, b = model.steps[i]!;
    const k = `${a.plane}:${a.x},${a.y}>${b.plane}:${b.x},${b.y}`;
    if (seen.has(k) || !live(a.plane) || !live(b.plane) || b.jump === "return") continue;
    seen.add(k);
    const A = lattice(a), B = lattice(b);
    const d = B.clone().sub(A);
    const base = { from: i, to: i + 1 };
    if (b.jump === null && Math.abs(d.x) + Math.abs(d.z) === 1 && d.y === 0) {
      if (!openAbove(A) || !openAbove(B)) continue;
      const mid = A.clone().add(B).multiplyScalar(0.5).add(new THREE.Vector3(0.5, 1 - GAP / 2 + THICK.step + 0.012, 0.5));
      out.push({ ...base, style: "step", points: [mid.clone().addScaledVector(d, -0.1), mid.clone().addScaledVector(d, 0.1)], head: true, ghost: false });
      continue;
    }
    if (b.jump === "floor" && d.x === 0 && d.z === 0) {
      // A stair, on a free wall of both cells, in the wall's right margin.
      const side = SIDES.find((s) => free(A.clone().add(s)) && free(B.clone().add(s))) ?? SIDES[0]!;
      const along = new THREE.Vector3(-side.z, 0, side.x);
      const at = (c: THREE.Vector3, y: number) => new THREE.Vector3(c.x + 0.5, y, c.z + 0.5).addScaledVector(side, 0.5 - GAP / 2 + THICK.move + 0.004).addScaledVector(along, 0.5 - GAP / 2 - 0.07);
      const up = B.y > A.y ? 1 : -1;
      out.push({ ...base, style: "move", points: [at(A, A.y + 0.5 - up * 0.3), at(B, B.y + 0.5 + up * 0.2)], head: true, ghost: true, face: side });
      continue;
    }
    const g = gutter(A, B);
    if (g) {
      out.push({ ...base, style: "move", points: g, head: true, ghost: false });
      continue;
    }
    const toward = d.clone().setY(0).normalize();
    const path = over(port(A, toward, THICK.move), port(B, toward.clone().negate(), THICK.move), (h) => h + 0.22 + (lane++ % 4) * 0.16, 0.32);
    out.push({ ...base, style: "move", points: chamfer(folds(path, 0.25), 0.25), head: true, ghost: true });
  }

  // Time: each relation once its later step has happened; relations joining the same two
  // cells the same way are one band, with their count.
  const grouped = new Map<string, { t: ThreadView; n: number }>();
  for (const t of model.threads) {
    const from = model.steps[t.from - 1], to = model.steps[t.to - 1];
    if (!from || !to || step < t.from) continue;
    const k = `${from.plane}:${from.x},${from.y}>${to.plane}:${to.x},${to.y}:${t.kind}:${t.settled}`;
    const r = grouped.get(k);
    if (r) r.n += 1;
    else grouped.set(k, { t, n: 1 });
  }
  const lanes = new Map<string, number>();
  for (const { t, n } of grouped.values()) {
    const from = model.steps[t.from - 1]!, to = model.steps[t.to - 1]!;
    if (!live(from.plane) || !live(to.plane)) continue;
    const A = lattice(from), B = lattice(to);
    const id = t.kind === "mutual" ? `g${t.group}` : `${A.toArray()}>${B.toArray()}`;
    if (!lanes.has(id)) lanes.set(id, lanes.size);
    const L = lanes.get(id)!;
    const toward = B.clone().sub(A).setY(0);
    if (toward.lengthSq() > 0) toward.normalize();
    // Time meets a cell on a back face (north, else west, east, south): the faces the
    // view does not read. Each lane meets it a little higher.
    const back = (c: THREE.Vector3): Port => {
      const side = [SIDES[3]!, SIDES[0]!, SIDES[2]!, SIDES[1]!].find((d) => free(c.clone().add(d)));
      return side
        ? { p: new THREE.Vector3(c.x + 0.5 + side.x * (0.5 - GAP / 2), c.y + 0.3 + (L % 3) * 0.2, c.z + 0.5 + side.z * (0.5 - GAP / 2)), out: side.clone() }
        : port(c, toward, THICK.time);
    };
    const pa = back(A), pb = back(B);
    // Through the free space beside the structure, at the stating cell's height, when the
    // way is clear; otherwise over the roofs it crosses, not over the whole building.
    const off = 0.45 + (L % 3) * 0.12;
    const a1 = pa.p.clone().addScaledVector(pa.out, off), b1 = pb.p.clone().addScaledVector(pb.out, off);
    const level = new THREE.Vector3(b1.x, a1.y, b1.z);
    const beside = [pa.p, a1, new THREE.Vector3(b1.x, a1.y, a1.z), level, b1, pb.p];
    const inside = pa.out.y === 0 && pb.out.y === 0 && clear([a1, ...beside.slice(2, 5)]);
    const path = chamfer(folds(inside ? beside : over(pa, pb, (h) => h + 0.55 + L * 0.38, off), 0.35), 0.4);
    const base = { from: t.from, to: t.to, thread: { ...t, n }, ghost: true, style: "time" as const };
    if (t.kind === "paradox") {
      const [near, far] = fracture(path);
      out.push({ ...base, points: near, head: false, part: "near" }, { ...base, points: far, head: true, part: "far" });
    } else if (!t.settled) {
      const pieces = dashes(path, 0.55, 0.3);
      pieces.forEach((piece, i) => out.push({ ...base, points: piece, head: i === pieces.length - 1, part: "dash" }));
    } else out.push({ ...base, points: path, head: true });
    if (t.kind === "self") {
      // A cycle that caused itself: a ring of band around its cell, above it.
      const c = new THREE.Vector3(A.x + 0.5, Math.max(...path.map((p) => p.y)) + 0.45, A.z + 0.5), r = 0.75;
      const ring = [0, 1, 2, 3, 4, 5].map((k) => new THREE.Vector3(c.x + Math.cos((k / 6) * Math.PI * 2) * r, c.y, c.z + Math.sin((k / 6) * Math.PI * 2) * r));
      out.push({ ...base, points: [...ring, ring[0]!.clone().lerp(ring[1]!, 0.55)], head: true, part: "ring" });
    }
  }
  return out;
}

// A flat band folds cleanly between a level run and a vertical one only when the level
// runs at both ends of the vertical are parallel (the fold's crease is then across the
// band, as in the reference). Where they are not, a short stub continues the run before
// the rise (or anticipates the run after a drop), so the turn in plan happens on a level
// corner, which chamfer cuts flat.
export function folds(path: readonly THREE.Vector3[], stub: number): THREE.Vector3[] {
  const pts = clean([...path]);
  const level = (a: THREE.Vector3, b: THREE.Vector3) => Math.abs(a.y - b.y) < 1e-4;
  const dir = (a: THREE.Vector3, b: THREE.Vector3) => b.clone().sub(a).setY(0).normalize();
  for (let i = 1; i < pts.length - 2; i++) {
    const a = pts[i - 1]!, p = pts[i]!, q = pts[i + 1]!, b = pts[i + 2]!;
    if (!level(a, p) || !level(q, b) || level(p, q)) continue; // a vertical run between two level ones
    const d0 = dir(a, p), d1 = dir(q, b);
    if (Math.abs(d0.dot(d1)) > 0.999) continue;
    if (q.y > p.y) pts.splice(i + 2, 0, q.clone().addScaledVector(d0, stub)); // rising: carry on, then turn
    else pts.splice(i, 0, p.clone().addScaledVector(d1, -stub)); // dropping: turn first, then fall in line
    i++;
  }
  return pts;
}

// A paradox: the route cut across the middle of its longest run, the far part shifted
// sideways, out of line with the near one.
function fracture(path: THREE.Vector3[]): [THREE.Vector3[], THREE.Vector3[]] {
  const pts = clean(path);
  let at = 0;
  for (let i = 1; i < pts.length - 1; i++) if (pts[i]!.distanceTo(pts[i + 1]!) > pts[at]!.distanceTo(pts[at + 1]!)) at = i;
  const a = pts[at]!, b = pts[at + 1]!, dir = b.clone().sub(a).normalize();
  const mid = a.clone().lerp(b, 0.5), half = Math.min(0.22, a.distanceTo(b) / 4);
  const shift = Math.abs(dir.y) > 0.9 ? new THREE.Vector3(0.18, 0, 0) : new THREE.Vector3(0, 0.22, 0);
  return [
    [...pts.slice(0, at + 1), mid.clone().addScaledVector(dir, -half)],
    [mid.clone().addScaledVector(dir, half).add(shift), ...pts.slice(at + 1).map((p, i, all) => (i < all.length - 1 ? p.clone().add(shift) : p))],
  ];
}

// The label point of a counted band: the middle of its middle run.
export function middle(points: readonly THREE.Vector3[]): THREE.Vector3 {
  const i = Math.max(0, Math.floor(points.length / 2) - 1);
  return points[i]!.clone().lerp(points[i + 1] ?? points[i]!, 0.5);
}
