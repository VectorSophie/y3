import * as THREE from "three";

// A route as a solid band: a flat strip of constant width swept along a polyline of
// straight runs, folded sharply at every corner, given a thickness, and ended with a
// wide triangular head. On level runs the strip lies flat; where the route climbs or
// drops it folds up about its width, like card. Faces are flat colours: the upper face
// and underside light, the edges dark, so the band reads as an object with depth.

export type BandStyle = {
  readonly width: number;
  readonly thick: number;
  readonly top: number; // colours
  readonly side: number;
  readonly head?: boolean;
  // The face a vertical run shows, outward (a band laid on a wall); otherwise it inherits
  // the width of the run before it.
  readonly face?: THREE.Vector3;
};

const UP = new THREE.Vector3(0, 1, 0);

export function band(path: THREE.Vector3[], s: BandStyle): THREE.BufferGeometry {
  const pts = clean(path);
  const pos: number[] = [], col: number[] = [];
  if (pts.length < 2) return new THREE.BufferGeometry();
  const top = new THREE.Color(s.top), side = new THREE.Color(s.side);
  const quad = (a: THREE.Vector3, b: THREE.Vector3, c: THREE.Vector3, d: THREE.Vector3, k: THREE.Color) => {
    for (const p of [a, b, c, a, c, d]) pos.push(p.x, p.y, p.z), col.push(k.r, k.g, k.b);
  };
  const tri = (a: THREE.Vector3, b: THREE.Vector3, c: THREE.Vector3, k: THREE.Color) => {
    for (const p of [a, b, c]) pos.push(p.x, p.y, p.z), col.push(k.r, k.g, k.b);
  };

  // The head takes the last stretch of the route.
  const headLen = s.head ? Math.min(s.width * 2.2, pts[pts.length - 1]!.distanceTo(pts[pts.length - 2]!) * 0.8) : 0;
  const end = pts[pts.length - 1]!.clone();
  const last = end.clone().sub(pts[pts.length - 2]!).normalize();
  if (s.head) pts[pts.length - 1] = end.clone().addScaledVector(last, -headLen);

  // Per run: direction, width axis (horizontal; inherited where the run is vertical) and
  // the face normal, kept turning the same way as the route folds.
  const dirs = pts.slice(1).map((p, i) => p.clone().sub(pts[i]!).normalize());
  const widths: THREE.Vector3[] = dirs.map((d) => (Math.hypot(d.x, d.z) > 1e-3 ? new THREE.Vector3(d.z, 0, -d.x).normalize() : new THREE.Vector3()));
  for (let i = 0; i < widths.length; i++) if (widths[i]!.lengthSq() === 0 && s.face) widths[i] = s.face.clone().cross(dirs[i]!).normalize();
  for (let i = 0; i < widths.length; i++) if (widths[i]!.lengthSq() === 0) widths[i] = (widths[i - 1]?.lengthSq() ? widths[i - 1]! : widths.find((w) => w.lengthSq() > 0) ?? new THREE.Vector3(1, 0, 0)).clone();
  // A card folds about its width: the width axis never reverses from one run to the next
  // (a reversal would pinch the band to nothing at the joint). Both broad faces take the
  // light colour, so it does not matter which one a fold turns upward.
  for (let i = 1; i < widths.length; i++) if (widths[i]!.dot(widths[i - 1]!) < 0) widths[i]!.negate();
  const normals = dirs.map((d, i) => d.clone().cross(widths[i]!).normalize());
  // Cross-sections at every joint, mitred where two runs meet.
  const frame = (i: number) => {
    const a = Math.max(0, i - 1), b = Math.min(dirs.length - 1, i);
    const w = widths[a]!.clone().add(widths[b]!).normalize();
    const n = normals[a]!.clone().add(normals[b]!).normalize();
    const miter = 1 / Math.max(0.35, w.dot(widths[b]!));
    return { w: w.multiplyScalar((s.width / 2) * miter), n: n.multiplyScalar(s.thick) };
  };
  const sections = pts.map((p, i) => {
    const { w, n } = frame(i);
    return { tl: p.clone().add(w), tr: p.clone().sub(w), bl: p.clone().add(w).sub(n), br: p.clone().sub(w).sub(n) };
  });
  for (let i = 0; i < sections.length - 1; i++) {
    const a = sections[i]!, b = sections[i + 1]!;
    quad(a.tl, a.tr, b.tr, b.tl, top);
    quad(a.br, a.bl, b.bl, b.br, top);
    quad(a.bl, a.tl, b.tl, b.bl, side);
    quad(a.tr, a.br, b.br, b.tr, side);
  }
  const first = sections[0]!;
  quad(first.tr, first.tl, first.bl, first.br, side);

  if (s.head) {
    const base = pts[pts.length - 1]!;
    const w = widths[widths.length - 1]!.clone().multiplyScalar(s.width * 1.25);
    const n = normals[normals.length - 1]!.clone().multiplyScalar(s.thick);
    const l = base.clone().add(w), r = base.clone().sub(w);
    const lb = l.clone().sub(n), rb = r.clone().sub(n), eb = end.clone().sub(n);
    tri(l, r, end, top);
    tri(rb, lb, eb, top);
    quad(l, lb, eb, end, side);
    quad(end, eb, rb, r, side);
    quad(r, rb, lb, l, side);
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute("position", new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute("color", new THREE.Float32BufferAttribute(col, 3));
  return g;
}

// Repeated points and points on a straight run removed.
export function clean(points: THREE.Vector3[]): THREE.Vector3[] {
  const out: THREE.Vector3[] = [];
  for (const p of points) if (!out.length || out[out.length - 1]!.distanceTo(p) > 1e-4) out.push(p.clone());
  for (let i = out.length - 2; i > 0; i--) {
    const a = out[i]!.clone().sub(out[i - 1]!).normalize(), b = out[i + 1]!.clone().sub(out[i]!).normalize();
    if (a.dot(b) > 0.9999) out.splice(i, 1);
  }
  return out;
}

// Level corners cut at 45°; folds up and down stay square.
export function chamfer(pts: THREE.Vector3[], c: number): THREE.Vector3[] {
  const p = clean(pts);
  if (p.length < 3) return p;
  const out = [p[0]!];
  for (let i = 1; i < p.length - 1; i++) {
    const a = p[i - 1]!, q = p[i]!, b = p[i + 1]!;
    const level = Math.abs(a.y - q.y) < 1e-4 && Math.abs(b.y - q.y) < 1e-4;
    const k = level ? Math.min(c, a.distanceTo(q) / 2, q.distanceTo(b) / 2) : 0;
    if (k === 0) out.push(q);
    else out.push(q.clone().addScaledVector(a.clone().sub(q).normalize(), k), q.clone().addScaledVector(b.clone().sub(q).normalize(), k));
  }
  out.push(p[p.length - 1]!);
  return out;
}

// Pieces of a route, for a band that is dashed (a relation left open).
export function dashes(pts: THREE.Vector3[], on: number, off: number): THREE.Vector3[][] {
  const out: THREE.Vector3[][] = [];
  let cur: THREE.Vector3[] = [pts[0]!.clone()], drawing = true, left = on;
  for (let i = 1; i < pts.length; i++) {
    let a = pts[i - 1]!.clone();
    const b = pts[i]!;
    while (a.distanceTo(b) > 1e-6) {
      const step = Math.min(left, a.distanceTo(b));
      const p = a.clone().addScaledVector(b.clone().sub(a).normalize(), step);
      if (drawing) cur.push(p);
      left -= step;
      a = p;
      if (left <= 1e-6) {
        if (drawing) out.push(cur);
        drawing = !drawing;
        left = drawing ? on : off;
        cur = [p.clone()];
      }
    }
  }
  if (drawing && cur.length > 1) out.push(cur);
  return out;
}
