import * as THREE from "three";
import { mergeGeometries } from "three/examples/jsm/utils/BufferGeometryUtils.js";

// The Leviathan's bones, sculpted as signed distance fields and meshed with surface
// nets, so parts blend like bone rather than meet like primitives. Proportions follow a
// viper: a short braincase, huge orbits, a quadrate hanging behind the skull, a lower
// jaw that is a separate bone hinged on it, recurved teeth and fangs; trunk vertebrae
// with a tall neural spine and long ribs that sweep back and stay open at the belly.
//
// Axes: +X forward (toward the head), +Y dorsal, Z lateral. One unit is about the
// width of the ribcage's half span.

type V3 = readonly [number, number, number];
type Sdf = (x: number, y: number, z: number) => number;

// Merges parts that differ in index and attributes: positions and normals only.
const merge = (parts: THREE.BufferGeometry[]): THREE.BufferGeometry => {
  const clean = parts.map((g) => {
    const flat = g.index ? g.toNonIndexed() : g;
    for (const name of Object.keys(flat.attributes)) if (name !== "position" && name !== "normal") flat.deleteAttribute(name);
    return flat;
  });
  const merged = mergeGeometries(clean);
  if (!merged) throw new Error("bone parts do not merge");
  return merged;
};

// ---- distance primitives

const len = (x: number, y: number, z: number) => Math.sqrt(x * x + y * y + z * z);
const sphere = (c: V3, r: number): Sdf => (x, y, z) => len(x - c[0], y - c[1], z - c[2]) - r;
const ellipsoid = (c: V3, r: V3): Sdf => (x, y, z) => {
  const px = (x - c[0]) / r[0], py = (y - c[1]) / r[1], pz = (z - c[2]) / r[2];
  const k0 = len(px, py, pz);
  const k1 = len(px / r[0], py / r[1], pz / r[2]);
  return k1 === 0 ? -Math.min(...r) : (k0 * (k0 - 1)) / k1;
};
// A capsule whose radius runs from ra to rb (close enough to exact for thin bones).
const bone = (a: V3, b: V3, ra: number, rb: number): Sdf => {
  const bx = b[0] - a[0], by = b[1] - a[1], bz = b[2] - a[2];
  const bb = bx * bx + by * by + bz * bz;
  return (x, y, z) => {
    const px = x - a[0], py = y - a[1], pz = z - a[2];
    const t = Math.max(0, Math.min(1, (px * bx + py * by + pz * bz) / bb));
    return len(px - bx * t, py - by * t, pz - bz * t) - (ra + (rb - ra) * t);
  };
};
// A thin blade: a rounded box, rotated about Z by `tilt`.
const blade = (c: V3, half: V3, tilt: number, round: number): Sdf => {
  const cs = Math.cos(-tilt), sn = Math.sin(-tilt);
  return (x, y, z) => {
    const dx = x - c[0], dy = y - c[1];
    const px = dx * cs - dy * sn, py = dx * sn + dy * cs, pz = z - c[2];
    const qx = Math.abs(px) - half[0], qy = Math.abs(py) - half[1], qz = Math.abs(pz) - half[2];
    return len(Math.max(qx, 0), Math.max(qy, 0), Math.max(qz, 0)) + Math.min(Math.max(qx, qy, qz), 0) - round;
  };
};
const smin = (a: number, b: number, k: number) => {
  const h = Math.max(k - Math.abs(a - b), 0) / k;
  return Math.min(a, b) - (h * h * k) / 4;
};
const union = (k: number, ...parts: Sdf[]): Sdf => (x, y, z) => parts.reduce((d, f) => smin(d, f(x, y, z), k), Infinity);
const carve = (k: number, body: Sdf, ...holes: Sdf[]): Sdf => (x, y, z) => holes.reduce((d, f) => -smin(-d, f(x, y, z), k), body(x, y, z));
const mirrored = (f: (s: 1 | -1) => Sdf): Sdf[] => [f(1), f(-1)];

// ---- surface nets: one vertex per cell the surface crosses, one quad per crossing edge

function mesh(f: Sdf, min: V3, max: V3, h: number): THREE.BufferGeometry {
  const n = [0, 1, 2].map((a) => Math.ceil(((max[a] as number) - (min[a] as number)) / h) + 1) as [number, number, number];
  const [nx, ny, nz] = n;
  const field = new Float32Array(nx * ny * nz);
  const at = (i: number, j: number, k: number) => i + nx * (j + ny * k);
  for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) field[at(i, j, k)] = f(min[0] + i * h, min[1] + j * h, min[2] + k * h);
  const cell = new Int32Array((nx - 1) * (ny - 1) * (nz - 1)).fill(-1);
  const cat = (i: number, j: number, k: number) => i + (nx - 1) * (j + (ny - 1) * k);
  const pos: number[] = [];
  const corner = [[0, 0, 0], [1, 0, 0], [0, 1, 0], [1, 1, 0], [0, 0, 1], [1, 0, 1], [0, 1, 1], [1, 1, 1]] as const;
  const edges = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]] as const;
  const v = new Float32Array(8);
  for (let k = 0; k < nz - 1; k++)
    for (let j = 0; j < ny - 1; j++)
      for (let i = 0; i < nx - 1; i++) {
        let inside = 0;
        for (let c = 0; c < 8; c++) {
          const [a, b, d] = corner[c] as readonly [number, number, number];
          v[c] = field[at(i + a, j + b, k + d)] as number;
          if ((v[c] as number) < 0) inside++;
        }
        if (inside === 0 || inside === 8) continue;
        let sx = 0, sy = 0, sz = 0, m = 0;
        for (const [e0, e1] of edges) {
          const a = v[e0] as number, b = v[e1] as number;
          if (a < 0 === b < 0) continue;
          const t = a / (a - b);
          const p0 = corner[e0] as readonly number[], p1 = corner[e1] as readonly number[];
          sx += (p0[0] as number) + t * ((p1[0] as number) - (p0[0] as number));
          sy += (p0[1] as number) + t * ((p1[1] as number) - (p0[1] as number));
          sz += (p0[2] as number) + t * ((p1[2] as number) - (p0[2] as number));
          m++;
        }
        cell[cat(i, j, k)] = pos.length / 3;
        pos.push(min[0] + (i + sx / m) * h, min[1] + (j + sy / m) * h, min[2] + (k + sz / m) * h);
      }
  const index: number[] = [];
  const grad = (x: number, y: number, z: number): V3 => {
    const e = h * 0.5;
    return [f(x + e, y, z) - f(x - e, y, z), f(x, y + e, z) - f(x, y - e, z), f(x, y, z + e) - f(x, y, z - e)];
  };
  const quad = (a: number, b: number, c: number, d: number) => {
    if (a < 0 || b < 0 || c < 0 || d < 0) return;
    // Wind so the face looks down the field's gradient (outward).
    const P = (q: number) => [pos[q * 3] as number, pos[q * 3 + 1] as number, pos[q * 3 + 2] as number];
    const [pa, pb, pc] = [P(a), P(b), P(c)] as [number[], number[], number[]];
    const u = [pb[0]! - pa[0]!, pb[1]! - pa[1]!, pb[2]! - pa[2]!], w = [pc[0]! - pa[0]!, pc[1]! - pa[1]!, pc[2]! - pa[2]!];
    const nrm = [u[1]! * w[2]! - u[2]! * w[1]!, u[2]! * w[0]! - u[0]! * w[2]!, u[0]! * w[1]! - u[1]! * w[0]!];
    const g = grad((pa[0]! + pc[0]!) / 2, (pa[1]! + pc[1]!) / 2, (pa[2]! + pc[2]!) / 2);
    if (nrm[0]! * g[0] + nrm[1]! * g[1] + nrm[2]! * g[2] >= 0) index.push(a, b, c, a, c, d);
    else index.push(a, c, b, a, d, c);
  };
  for (let k = 1; k < nz - 1; k++)
    for (let j = 1; j < ny - 1; j++)
      for (let i = 1; i < nx - 1; i++) {
        const v0 = field[at(i, j, k)] as number;
        if (i < nx - 1 && v0 < 0 !== (field[at(i + 1, j, k)] as number) < 0) quad(cell[cat(i, j - 1, k - 1)]!, cell[cat(i, j, k - 1)]!, cell[cat(i, j, k)]!, cell[cat(i, j - 1, k)]!);
        if (j < ny - 1 && v0 < 0 !== (field[at(i, j + 1, k)] as number) < 0) quad(cell[cat(i - 1, j, k - 1)]!, cell[cat(i, j, k - 1)]!, cell[cat(i, j, k)]!, cell[cat(i - 1, j, k)]!);
        if (k < nz - 1 && v0 < 0 !== (field[at(i, j, k + 1)] as number) < 0) quad(cell[cat(i - 1, j - 1, k)]!, cell[cat(i, j - 1, k)]!, cell[cat(i, j, k)]!, cell[cat(i - 1, j, k)]!);
      }
  const normals = new Float32Array(pos.length);
  for (let q = 0; q < pos.length; q += 3) {
    const g = grad(pos[q]!, pos[q + 1]!, pos[q + 2]!);
    const l = len(...g) || 1;
    normals[q] = g[0] / l;
    normals[q + 1] = g[1] / l;
    normals[q + 2] = g[2] / l;
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.Float32BufferAttribute(pos, 3));
  geometry.setAttribute("normal", new THREE.BufferAttribute(normals, 3));
  geometry.setIndex(index);
  return geometry;
}

// A tube whose radius tapers from r0 to r1: ribs, teeth.
function taperedTube(curve: THREE.Curve<THREE.Vector3>, segments: number, r0: number, r1: number, radial: number): THREE.BufferGeometry {
  const g = new THREE.TubeGeometry(curve, segments, 1, radial, false);
  const p = g.attributes.position as THREE.BufferAttribute;
  const centre = new THREE.Vector3();
  const v = new THREE.Vector3();
  for (let i = 0; i <= segments; i++) {
    const t = i / segments;
    curve.getPointAt(t, centre);
    const r = r0 + (r1 - r0) * t ** 0.8;
    for (let j = 0; j <= radial; j++) {
      const k = i * (radial + 1) + j;
      v.fromBufferAttribute(p, k).sub(centre).multiplyScalar(r).add(centre);
      p.setXYZ(k, v.x, v.y, v.z);
    }
  }
  g.computeVertexNormals();
  return g;
}

// A recurved tooth from `root`, pointing along `dir`, curving back by `hook`.
function tooth(root: V3, dir: V3, length: number, radius: number, hook: number): THREE.BufferGeometry {
  const a = new THREE.Vector3(...root);
  const d = new THREE.Vector3(...dir).normalize();
  const back = new THREE.Vector3(-1, 0, 0);
  const mid = a.clone().addScaledVector(d, length * 0.55);
  const tip = a.clone().addScaledVector(d, length).addScaledVector(back, hook * length);
  return taperedTube(new THREE.QuadraticBezierCurve3(a, mid, tip), 6, radius, radius * 0.08, 5);
}

// ---- the skull, without its lower jaw. The quadrate's foot is the hinge (HINGE).

// (Both geometries are scaled by SKULL_SCALE after sculpting; HINGE is in the scaled frame.)
const H0: V3 = [-0.42, -0.4, 0]; // the hinge as sculpted
export const HINGE: V3 = [H0[0] * 0.84, H0[1] * 1.12, 0];

export function skullGeometry(): THREE.BufferGeometry {
  // An open frame of bars around a narrow braincase: the orbits, the temporal gap and
  // the space under the snout are holes because nothing fills them, as in a real skull.
  const frame = union(
    0.06,
    ellipsoid([0.42, 0.04, 0], [0.5, 0.25, 0.26]), // braincase
    bone([0.05, 0.22, 0], [0.75, 0.25, 0], 0.07, 0.05), // parietal ridge
    sphere([-0.06, -0.04, 0], 0.1), // occipital condyle
    bone([0.82, 0.17, 0], [1.38, 0.15, 0], 0.15, 0.12), // frontals, between the orbits
    bone([1.38, 0.15, 0], [2.12, 0.0, 0], 0.11, 0.055), // nasals
    sphere([2.18, -0.07, 0], 0.075), // premaxilla
    ...mirrored((s) => ellipsoid([1.45, 0.04, 0.2 * s], [0.1, 0.13, 0.08])), // prefrontal
    ...mirrored((s) => bone([0.84, 0.22, 0.2 * s], [1.08, -0.08, 0.42 * s], 0.045, 0.04)), // postorbital
    ...mirrored((s) => bone([1.08, -0.08, 0.42 * s], [1.45, -0.1, 0.3 * s], 0.04, 0.045)), // jugal: closes the orbit below
    ...mirrored((s) => bone([0.85, -0.17, 0.33 * s], [2.0, -0.13, 0.13 * s], 0.06, 0.04)), // maxilla
    ...mirrored((s) => bone([1.45, -0.1, 0.25 * s], [1.6, -0.15, 0.18 * s], 0.05, 0.05)), // maxilla to prefrontal
    ...mirrored((s) => bone([-0.35, -0.3, 0.34 * s], [1.25, -0.22, 0.17 * s], 0.045, 0.035)), // pterygoid and palatine
    ...mirrored((s) => bone([0.3, 0.18, 0.2 * s], [-0.25, 0.16, 0.38 * s], 0.055, 0.045)), // supratemporal
    ...mirrored((s) => bone([-0.25, 0.16, 0.38 * s], [H0[0], H0[1], 0.46 * s], 0.05, 0.065)), // quadrate
  );
  const head = mesh(frame, [-0.6, -0.55, -0.62], [2.35, 0.42, 0.62], 0.02);
  const teeth: THREE.BufferGeometry[] = [];
  for (const s of [1, -1]) {
    for (let i = 0; i < 6; i++) {
      const x = 0.95 + i * 0.17;
      teeth.push(tooth([x, -0.2, (0.32 - (x - 0.85) * 0.17) * s], [0.2, -1, 0], 0.17, 0.024, 0.4));
      teeth.push(tooth([0.15 + i * 0.17, -0.3, (0.3 - i * 0.022) * s], [0.15, -1, 0], 0.11, 0.017, 0.35)); // palatine row
    }
    teeth.push(tooth([1.85, -0.13, 0.15 * s], [0.3, -1, -0.05 * s], 0.5, 0.05, 0.5)); // fang
  }
  return merge([head, ...teeth]).scale(0.84, 1.12, 1.05);
}

// The lower jaw, in the skull's frame; it turns about HINGE (around Z).
export function jawGeometry(): THREE.BufferGeometry {
  const rami = union(
    0.06,
    ...mirrored((s) => bone([H0[0] - 0.08, H0[1] - 0.02, 0.47 * s], [0.6, -0.47, 0.38 * s], 0.065, 0.055)),
    ...mirrored((s) => bone([0.6, -0.47, 0.38 * s], [2.0, -0.3, 0.12 * s], 0.055, 0.03)),
    ...mirrored((s) => ellipsoid([0.45, -0.39, 0.39 * s], [0.13, 0.07, 0.04])), // coronoid
  );
  const jaw = mesh(rami, [-0.65, -0.62, -0.62], [2.15, -0.18, 0.62], 0.02);
  const teeth: THREE.BufferGeometry[] = [];
  for (const s of [1, -1]) {
    for (let i = 0; i < 8; i++) {
      const t = 0.25 + i * 0.09;
      const x = 0.6 + t * 1.4, z = (0.38 - (x - 0.6) * 0.19) * s;
      teeth.push(tooth([x, -0.42 + (x - 0.6) * 0.12, z], [0.15, 1, 0], 0.14, 0.022, 0.35));
    }
  }
  return merge([jaw, ...teeth]).scale(0.84, 1.12, 1.05);
}

// ---- one trunk vertebra with its ribs; `ribs` from 0 (tail) to 1 (mid-body)

export function vertebraGeometry(ribs = 1, detail = 0.03): THREE.BufferGeometry {
  const body = union(
    0.05,
    bone([-0.16, 0, 0], [0.14, 0, 0], 0.1, 0.115), // centrum
    sphere([-0.19, 0, 0], 0.08), // condyle
    ellipsoid([0, 0.17, 0], [0.16, 0.085, 0.2]), // neural arch
    blade([-0.07, 0.36, 0], [0.075, 0.12, 0.014], 0.55, 0.01), // neural spine, raked back
    ...mirrored((s) => ellipsoid([0.13, 0.19, 0.2 * s], [0.09, 0.035, 0.08])), // prezygapophyses
    ...mirrored((s) => ellipsoid([-0.13, 0.19, 0.2 * s], [0.08, 0.03, 0.07])), // postzygapophyses
    ...mirrored((s) => sphere([0.04, 0.02, 0.15 * s], 0.06)), // rib facet
    bone([0.02, -0.1, 0], [-0.1, -0.25, 0], 0.045, 0.018), // hypapophysis
  );
  const canal = bone([-0.3, 0.17, 0], [0.3, 0.17, 0], 0.055, 0.055);
  const parts: THREE.BufferGeometry[] = [mesh(carve(0.02, body, canal), [-0.36, -0.32, -0.34], [0.32, 0.58, 0.34], detail)];
  if (ribs > 0.05) {
    for (const s of [1, -1]) {
      const r = ribs;
      const rib = new THREE.CatmullRomCurve3(
        [
          new THREE.Vector3(0.04, 0.03, 0.18 * s),
          new THREE.Vector3(-0.01, 0.07, 0.5 * s),
          new THREE.Vector3(-0.1, -0.2 * r, (0.5 + 0.42 * r) * s),
          new THREE.Vector3(-0.19, -0.62 * r, (0.4 + 0.42 * r) * s),
          new THREE.Vector3(-0.24, -0.9 * r, (0.24 + 0.2 * r) * s),
        ],
        false,
        "centripetal",
      );
      parts.push(taperedTube(rib, 16, 0.052, 0.012, 7));
    }
  }
  return merge(parts);
}

// How full the ribcage is at u ∈ [0, 1] from head to tail: a short neck, a long trunk,
// no ribs in the tail; and how large the vertebra is.
export const ribsAt = (u: number) => (u < 0.06 ? 0.45 + u * 9 : u < 0.82 ? 1 - Math.max(0, u - 0.55) * 0.9 : 0);
export const sizeAt = (u: number) => (u < 0.04 ? 0.75 + u * 6 : 1 - Math.max(0, u - 0.6) * 1.9);
