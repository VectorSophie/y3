import * as THREE from "three";
import { GLTFLoader } from "three/examples/jsm/loaders/GLTFLoader.js";
import { HINGE, jawGeometry, skullGeometry, vertebraGeometry } from "./anatomy";
import { INK } from "./architecture";
const CELL_W = 2.4; // the cell width of the slab layout this was drawn for (shelved)
import type { StepView, ThreadView, WorkbenchModel } from "./model";

// The Leviathan: a skeleton laid along the execution path, its head at the current step.
// Each temporal relation has its own anatomy, and only the runtime decides which applies:
//
//   iteration         the body coils: a cell run again lifts the body one turn higher
//   unknown value     the bone of the step that made it is unossified (drawn as wireframe)
//                     until the step that determines it; then it hardens, retroactively
//   circular dep.     a tendon from the later step back to the bone it determined
//   mutual system     the tendons of one constraint braid into a knot before they part
//   self-causation    an Ouroboros: a second skeleton, coiled in a ring above the place the
//                     value was first needed, swallowing its own tail when the cycle closes
//   ambiguity         two heads: the run ended without choosing
//   paradox           the body breaks at the contradiction; the tendon snaps
//   unresolved        a ghost of the way on, which the present could not take

export const VERMILION = 0xff4b2b;
const BODY = 0.5; // world units per anatomy unit
const SPACING = 0.2 * BODY; // between vertebrae
const LIFT0 = 0.5; // the body's height above a slab
const LIFT = 0.34; // one more turn of the coil per revisit
const HEAD = 1.7 * BODY;
const TRUNK = 11; // world units of ribbed body behind the head
const TAPER = 3;
const TAIL = 0.42; // the tail's vertebrae, relative to the trunk's // a snake's skull is about as long as ten of its vertebrae

type Frame = { p: THREE.Vector3; t: THREE.Vector3; up: THREE.Vector3; side: THREE.Vector3 };
type Head = { group: THREE.Group; hinge: THREE.Group; jaw: number };

const UP = new THREE.Vector3(0, 1, 0);
function frameAt(p: THREE.Vector3, tangent: THREE.Vector3, previous?: THREE.Vector3): Frame {
  const t = tangent.clone().normalize();
  let side = new THREE.Vector3().crossVectors(t, UP);
  if (side.lengthSq() < 1e-4) side = previous?.clone() ?? new THREE.Vector3(0, 0, 1);
  side.normalize();
  const up = new THREE.Vector3().crossVectors(side, t).normalize();
  return { p, t, up, side };
}

// Seeded jitter, so a broken body breaks the same way every time it is drawn.
const jitter = (i: number, k: number) => {
  const s = Math.sin(i * 12.9898 + k * 78.233) * 43758.5453;
  return (s - Math.floor(s)) * 2 - 1;
};

// Sculpting the skull takes over a second: do it once per page, not per scene.
let parts: { skull: THREE.BufferGeometry; jaw: THREE.BufferGeometry; classes: THREE.BufferGeometry[] } | null = null;
const anatomy = () => (parts ??= { skull: skullGeometry(), jaw: jawGeometry(), classes: [...[0, 0.55, 1].map((r) => vertebraGeometry(r, 0.04)), vertebraGeometry(0, 0.085)] });
// ponytail: one coarse LOD for the small rib-less tail, where most instances are; screen-space LOD if trunks get long

export class Creature {
  readonly root = new THREE.Group();
  private readonly bone = new THREE.MeshPhysicalMaterial({ color: 0xd8d0bf, roughness: 0.46, clearcoat: 0.32, clearcoatRoughness: 0.45 });
  private readonly ghost = new THREE.MeshBasicMaterial({ color: INK, wireframe: true, transparent: true, opacity: 0.2, depthWrite: false, toneMapped: false });
  private readonly classes = anatomy().classes;
  private readonly bones: THREE.InstancedMesh[];
  private readonly ghosts: THREE.InstancedMesh[];
  private skull = anatomy().skull;
  private jawGeo = anatomy().jaw;
  private hinge = new THREE.Vector3(...HINGE);
  private heads: Head[] = [];
  private readonly extras = new THREE.Group(); // tendons, collars, fractures: rebuilt per step
  private curve: THREE.CatmullRomCurve3 | null = null;
  private lengths: number[] = []; // arc length at each step's point
  private total = 0;
  private model: WorkbenchModel | null = null;
  private frames: Frame[] = [];
  jawTarget = 0.1;

  constructor(private cellAt: (s: StepView) => THREE.Vector3) {
    const capacity = 9000;
    this.bones = this.classes.map((g) => new THREE.InstancedMesh(g, this.bone, capacity));
    this.ghosts = this.classes.map((g) => new THREE.InstancedMesh(g, this.ghost, capacity));
    for (const m of [...this.bones, ...this.ghosts]) {
      m.count = 0;
      m.frustumCulled = false;
      this.root.add(m);
    }
    this.root.add(this.extras);
  }

  // Bones authored in Blender (art/blender/leviathan.py), when they are served: the ribbed
  // vertebrae and the head replace the procedural ones, fitted to the same frame (X along
  // the spine, Y dorsal) and size, so the semantics drawn with them do not change.
  async useAuthored(style: string, onReady: () => void) {
    const load = (url: string) => new GLTFLoader().loadAsync(url).then((g) => g.scene);
    const meshes = (o: THREE.Object3D) => {
      const out: THREE.Mesh[] = [];
      o.updateMatrixWorld(true);
      o.traverse((c) => (c as THREE.Mesh).isMesh && out.push(c as THREE.Mesh));
      return out;
    };
    const baked = (m: THREE.Mesh) => {
      const g = m.geometry.clone().applyMatrix4(m.matrixWorld);
      for (const k of Object.keys(g.attributes)) if (k !== "position" && k !== "normal") g.deleteAttribute(k);
      return g;
    };
    // Scale and move `g` so its box matches `like`'s along `axis`, centred on the others.
    const fit = (box: THREE.Box3, like: THREE.Box3, axis: "x" | "y") => {
      const k = (like.max[axis] - like.min[axis]) / (box.max[axis] - box.min[axis]);
      const m = new THREE.Matrix4().makeScale(k, k, k);
      const b = box.clone().applyMatrix4(m);
      const shift = like.getCenter(new THREE.Vector3()).sub(b.getCenter(new THREE.Vector3()));
      if (axis === "y") shift.y = like.max.y - b.max.y; // dorsal edges meet
      else shift.x = like.min.x - b.min.x; // napes meet
      return new THREE.Matrix4().makeTranslation(shift.x, shift.y, shift.z).multiply(m);
    };
    try {
      const [vertebra, head] = await Promise.all([load(`leviathan/${style}/vertebra-${style}.glb`), load(`leviathan/${style}/head.glb`)]);
      const vg = baked(meshes(vertebra)[0] as THREE.Mesh);
      vg.computeBoundingBox();
      const like = (this.classes[2] as THREE.BufferGeometry).boundingBox ?? (this.classes[2]!.computeBoundingBox(), this.classes[2]!.boundingBox!);
      vg.applyMatrix4(fit(vg.boundingBox!, like, "y"));
      for (const k of [1, 2]) (this.bones[k] as THREE.InstancedMesh).geometry = vg;
      for (const k of [1, 2]) (this.ghosts[k] as THREE.InstancedMesh).geometry = vg;
      const parts = meshes(head);
      const upper = parts.find((m) => m.name.startsWith("upper")) ?? parts[0]!;
      const jaw = parts.find((m) => m.name.startsWith("jaw")) ?? parts[1]!;
      const ug = baked(upper), jg = baked(jaw);
      const hinge = new THREE.Vector3().setFromMatrixPosition(jaw.matrixWorld);
      ug.computeBoundingBox();
      this.skull.computeBoundingBox();
      const t = fit(ug.boundingBox!, this.skull.boundingBox!, "x");
      ug.applyMatrix4(t);
      jg.applyMatrix4(t);
      this.skull = ug;
      this.jawGeo = jg;
      this.hinge = hinge.applyMatrix4(t);
      for (const h of this.heads) {
        if (!h) continue;
        (h.group.children[0] as THREE.Mesh).geometry = ug;
        const j = h.hinge.children[0] as THREE.Mesh;
        j.geometry = jg;
        h.hinge.position.copy(this.hinge);
        j.position.copy(this.hinge).negate();
      }
      onReady();
    } catch {
      // ponytail: no authored bones served, so the procedural ones stay
    }
  }

  setCellAt(cellAt: (s: StepView) => THREE.Vector3) {
    this.cellAt = cellAt;
  }

  // The path through the cells in trace order, shaped by how each step was reached.
  setModel(model: WorkbenchModel) {
    this.model = model;
    const pts: THREE.Vector3[] = [];
    const at: number[] = [];
    model.steps.forEach((s, i) => {
      const p = this.cellAt(s).add(new THREE.Vector3(0, LIFT0 + s.visit * LIFT, 0));
      const prev = model.steps[i - 1];
      const q = pts[pts.length - 1];
      if (prev && q) {
        const sameFrame = prev.plane === s.plane;
        if (s.jump === "back") {
          // A back-edge swings out beside the slab and returns to the anchor: one turn of the coil.
          pts.push(q.clone().add(new THREE.Vector3(CELL_W * 0.62, 0.18, 0.2)), p.clone().add(new THREE.Vector3(CELL_W * 0.62, -0.05, -0.2)));
        } else if ((s.jump === "call" || s.jump === "return") && sameFrame) {
          // Recursion: the body coils sideways into the next frame of the same plane.
          const sign = s.jump === "call" ? -1 : 1;
          pts.push(q.clone().add(new THREE.Vector3(-CELL_W * 0.55, 0.25, 0.35 * sign)), p.clone().add(new THREE.Vector3(-CELL_W * 0.55, 0.15, -0.35 * sign)));
        } else if (s.jump === "call" || s.jump === "return" || (!sameFrame && s.jump !== "floor")) {
          const mid = q.clone().lerp(p, 0.5);
          mid.y = Math.max(q.y, p.y) + 1.4 + q.distanceTo(p) * 0.06;
          pts.push(q.clone().lerp(mid, 0.5).setY(mid.y * 0.9 + q.y * 0.1), mid, p.clone().lerp(mid, 0.5).setY(mid.y * 0.9 + p.y * 0.1));
        } else if (s.jump === "floor") {
          pts.push(q.clone().add(new THREE.Vector3(0.7, 0.1, 0)), p.clone().add(new THREE.Vector3(0.7, 0.1, 0)));
        }
      }
      at.push(pts.length);
      pts.push(p);
    });
    if (pts.length < 2) {
      this.curve = null;
      return;
    }
    this.curve = new THREE.CatmullRomCurve3(pts, false, "centripetal", 0.5);
    const divisions = pts.length * 12;
    const L = this.curve.getLengths(divisions);
    this.total = L[L.length - 1] ?? 0;
    this.lengths = at.map((k) => L[Math.round((k / (pts.length - 1)) * divisions)] ?? 0);
  }

  // Arc length → frame on the path.
  private frame(d: number, previous?: THREE.Vector3): Frame {
    const curve = this.curve as THREE.CatmullRomCurve3;
    const u = Math.max(0, Math.min(1, d / this.total));
    return frameAt(curve.getPointAt(u), curve.getTangentAt(u), previous);
  }
  private stepAt(d: number): number {
    let lo = 0, hi = this.lengths.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if ((this.lengths[mid] as number) <= d + 1e-6) lo = mid;
      else hi = mid - 1;
    }
    return lo;
  }
  pointAtStep(step: number): THREE.Vector3 {
    return this.curve ? this.frame(this.lengths[step - 1] ?? 0).p : new THREE.Vector3();
  }
  get headPosition(): THREE.Vector3 {
    return this.heads[0]?.group.position.clone() ?? new THREE.Vector3();
  }

  private head(i: number, ghost: boolean): Head {
    let h = this.heads[i];
    if (!h) {
      const group = new THREE.Group();
      const hinge = new THREE.Group();
      const skull = new THREE.Mesh(this.skull, this.bone);
      const jaw = new THREE.Mesh(this.jawGeo, this.bone);
      hinge.position.copy(this.hinge);
      jaw.position.copy(this.hinge).negate();
      hinge.add(jaw);
      group.add(skull, hinge);
      group.scale.setScalar(HEAD);
      this.root.add(group);
      h = { group, hinge, jaw: 0.1 };
      this.heads[i] = h;
    }
    h.group.visible = true;
    for (const m of [h.group.children[0], h.hinge.children[0]] as THREE.Mesh[]) m.material = ghost ? this.ghost : this.bone;
    return h;
  }
  private placeHead(h: Head, f: Frame, jaw: number) {
    h.group.position.copy(f.p);
    h.group.quaternion.setFromRotationMatrix(new THREE.Matrix4().makeBasis(f.t, f.up, f.side));
    h.jaw = jaw;
  }

  // Writes one vertebra.
  private put(counts: number[][], f: Frame, size: number, ribs: number, open: boolean, twist = 0, offset?: THREE.Vector3) {
    const k = ribs > 0.75 ? 2 : ribs > 0.2 ? 1 : size < BODY * 0.6 ? 3 : 0;
    const list = open ? this.ghosts : this.bones;
    const n = counts[open ? 1 : 0] as number[];
    const mesh = list[k] as THREE.InstancedMesh;
    if ((n[k] as number) >= mesh.instanceMatrix.count) return;
    const q = new THREE.Quaternion().setFromRotationMatrix(new THREE.Matrix4().makeBasis(f.t, f.up, f.side));
    if (twist) q.multiply(new THREE.Quaternion().setFromEuler(new THREE.Euler(twist, twist * 0.7, -twist * 0.5)));
    const p = offset ? f.p.clone().add(offset) : f.p;
    mesh.setMatrixAt(n[k] as number, new THREE.Matrix4().compose(p, q, new THREE.Vector3(size, size, size)));
    n[k] = (n[k] as number) + 1;
  }

  setStep(step: number) {
    for (const h of this.heads) if (h) h.group.visible = false;
    this.extras.clear();
    const model = this.model;
    const counts = [[0, 0, 0, 0], [0, 0, 0, 0]];
    const finish = () => {
      this.bones.forEach((m, k) => ((m.count = counts[0]![k]!), (m.instanceMatrix.needsUpdate = true)));
      this.ghosts.forEach((m, k) => ((m.count = counts[1]![k]!), (m.instanceMatrix.needsUpdate = true)));
    };
    if (!model || !this.curve || step < 1) return finish();
    const last = model.steps.length;
    const status = model.result?.outcome.status;
    const ending = step >= last;
    const headD = this.lengths[step - 1] ?? 0;
    const tailLen = Math.min(3, headD * 0.3);
    const broken = ending && status === "PARADOX";
    const forked = ending && status === "AMBIGUOUS";
    const ossified = (s: StepView | undefined) => !s || s.openUntil === undefined || (s.openUntil !== null && s.openUntil <= step);

    // The body, head to tail.
    let side: THREE.Vector3 | undefined;
    this.frames = [];
    // The recent run is the ribbed trunk; older history is the tail: past the cloaca a
    // snake has no ribs, and its vertebrae dwindle. Every step keeps its bone either way.
    for (let d = headD, i = 0, scale = 1; d >= 0; d -= SPACING * Math.max(0.5, scale), i++) {
      const f = this.frame(d, side);
      side = f.side;
      this.frames.push(f);
      const fromHead = headD - d;
      const past = Math.max(0, Math.min(1, (fromHead - TRUNK) / TAPER)); // 0 in the trunk, 1 in the tail
      const tip = d < tailLen ? Math.max(0.5, (d / tailLen) ** 0.8) : 1;
      scale = (fromHead < 0.3 ? 0.82 + fromHead * 0.6 : 1 - past * (1 - TAIL)) * tip;
      const ribs = fromHead < 0.35 ? 0.35 + fromHead * 1.8 : (1 - past) * (d < tailLen ? Math.max(0, (d / tailLen - 0.35) * 1.6) : 1);
      const size = BODY * scale;
      const s = model.steps[this.stepAt(d)];
      let open = !ossified(s);
      if (forked && fromHead < 1.4) open = true;
      if (broken && fromHead < 1.3) {
        const k = 1 - fromHead / 1.3;
        this.put(counts, f, size, ribs, open, k * 0.9 * jitter(i, 3), new THREE.Vector3(jitter(i, 1), jitter(i, 2) * 0.6 - k * 0.4, jitter(i, 4)).multiplyScalar(k * 0.42));
      } else this.put(counts, f, size, ribs, open);
    }

    // The head, looking along the way it is going.
    const hf = this.frame(headD);
    const s = model.steps[step - 1];
    const calling = s?.jump === "call" || (model.steps[step]?.jump === "call");
    const main = this.head(0, forked);
    if (broken) {
      const fallen = frameAt(hf.p.clone().addScaledVector(hf.t, 0.45).add(new THREE.Vector3(0, -0.35, 0)), hf.t.clone().applyAxisAngle(hf.up, 0.6).add(new THREE.Vector3(0, -0.5, 0)));
      this.placeHead(main, fallen, 1.05);
      main.group.rotateX(0.9);
    } else this.placeHead(main, hf, calling ? 0.72 : forked ? 0.45 : 0.12);

    // Ambiguity: a second neck and head, parting from the first. Neither is chosen.
    if (forked) {
      const branchD = Math.max(0, headD - 1.4);
      const pivot = this.frame(branchD);
      const turn = new THREE.Quaternion().setFromAxisAngle(UP, 0.75);
      let sd: THREE.Vector3 | undefined;
      for (let d = branchD; d <= headD; d += SPACING) {
        const f = this.frame(d, sd);
        sd = f.side;
        const p = f.p.clone().sub(pivot.p).applyQuaternion(turn).add(pivot.p);
        this.put(counts, frameAt(p, f.t.clone().applyQuaternion(turn), sd), BODY * 0.95, 1, true);
      }
      const ef = this.frame(headD);
      const p = ef.p.clone().sub(pivot.p).applyQuaternion(turn).add(pivot.p);
      this.placeHead(this.head(1, true), frameAt(p, ef.t.clone().applyQuaternion(turn)), 0.45);
    }

    // Unresolved: the way on, which the present could not take, as a ghost.
    if (ending && status === "UNRESOLVED") {
      let p = hf.p.clone();
      for (let d = 0; d < 1.6; d += SPACING) {
        p = hf.p.clone().addScaledVector(hf.t, d + HEAD * 2.2);
        this.put(counts, frameAt(p, hf.t), BODY * (1 - d / 2.4), 1, true);
      }
      this.placeHead(this.head(2, true), frameAt(p.clone().addScaledVector(hf.t, 0.15), hf.t), 0.1);
    }

    this.ouroboroi(model, step, counts);
    this.tendons(model, step);
    this.collars(model, step);
    finish();
  }

  // Self-causation: for each cycle the runtime closed on itself, a whole second skeleton
  // in a ring above the place the value was first needed. It grows as the steps between
  // run; when the cycle closes, the head takes its own tail.
  private ouroboroi(model: WorkbenchModel, step: number, counts: number[][]) {
    let headIndex = 3;
    for (const t of model.threads) {
      if (t.kind !== "self" || step < t.to) continue;
      const progress = Math.min(1, (step - t.to) / Math.max(1, t.from - t.to));
      const base = this.pointAtStep(t.to);
      const R = 1.9;
      const centre = base.clone().add(new THREE.Vector3(0, 1.2 + R, 0));
      const local = this.frame(this.lengths[t.to - 1] ?? 0);
      const ax = new THREE.Vector3(local.t.x, 0, local.t.z).normalize();
      if (ax.lengthSq() < 0.5) ax.set(1, 0, 0);
      const at = (a: number) => centre.clone().addScaledVector(ax, Math.cos(a) * R).addScaledVector(UP, Math.sin(a) * R);
      const tangent = (a: number) => ax.clone().multiplyScalar(-Math.sin(a)).addScaledVector(UP, Math.cos(a));
      const headArc = (HEAD * 1.55) / R; // the skull's length, as an angle
      const a0 = -Math.PI / 2 + 0.25; // the tail's tip
      const sweep = progress * (Math.PI * 2 - headArc * 0.72);
      const open = !t.settled;
      let side: THREE.Vector3 | undefined;
      for (let a = a0 + sweep, i = 0; a >= a0; a -= SPACING / R, i++) {
        const f = frameAt(at(a), tangent(a), side);
        side = f.side;
        this.frames.push(f);
        const fromTail = (a - a0) * R;
        this.put(counts, f, BODY * 0.9 * Math.min(1, 0.25 + fromTail / 1.6), fromTail < 0.6 ? 0 : 1, open);
      }
      const done = progress >= 1;
      this.placeHead(this.head(headIndex++, open), frameAt(at(a0 + sweep), tangent(a0 + sweep)), done && t.settled ? 0.36 : 0.75);
      // A faint hoop marks where the ring will close.
      const hoop = new THREE.LineLoop(
        new THREE.BufferGeometry().setFromPoints(Array.from({ length: 96 }, (_, k) => at((k / 96) * Math.PI * 2))),
        new THREE.LineDashedMaterial({ color: VERMILION, transparent: true, opacity: done ? 0.0 : 0.35, dashSize: 0.06, gapSize: 0.08, toneMapped: false }),
      );
      hoop.computeLineDistances();
      this.extras.add(hoop);
    }
  }

  // Circular dependency and mutual systems: tendons from the stating step back to the
  // bones it determined. A paradox's tendon snaps.
  private tendons(model: WorkbenchModel, step: number) {
    const red = new THREE.MeshStandardMaterial({ color: VERMILION, emissive: VERMILION, emissiveIntensity: 0.45, roughness: 0.5 });
    const grey = new THREE.MeshStandardMaterial({ color: 0x77736d, roughness: 0.7 });
    const tube = (curve: THREE.Curve<THREE.Vector3>, r: number, mat: THREE.Material) => this.extras.add(new THREE.Mesh(new THREE.TubeGeometry(curve, 48, r, 6, false), mat));
    const dorsal = (s: number) => this.pointAtStep(s).add(new THREE.Vector3(0, BODY * 0.55, 0));
    const groups = new Map<number, ThreadView[]>();
    for (const t of model.threads) {
      if (t.kind === "self" || step < t.from) continue;
      if (t.kind === "mutual") {
        groups.set(t.group, [...(groups.get(t.group) ?? []), t]);
        continue;
      }
      const a = dorsal(t.from), b = dorsal(t.to);
      const lift = 0.7 + a.distanceTo(b) * 0.12;
      const mid = a.clone().lerp(b, 0.5).add(new THREE.Vector3(0, lift, 0));
      const curve = new THREE.QuadraticBezierCurve3(a, mid, b);
      if (t.kind === "paradox") {
        // Snapped: two ends that do not meet.
        const pts = curve.getPoints(40);
        tube(new THREE.CatmullRomCurve3(pts.slice(0, 15)), 0.022, red);
        tube(new THREE.CatmullRomCurve3(pts.slice(25)), 0.022, red);
        for (const end of [pts[14], pts[25]] as THREE.Vector3[]) {
          const burst = new THREE.Mesh(new THREE.IcosahedronGeometry(0.05, 0), red);
          burst.position.copy(end);
          this.extras.add(burst);
        }
      } else tube(curve, t.settled ? 0.02 : 0.014, t.settled ? red : grey);
    }
    // One constraint, several unknowns: the tendons braid together, then part.
    for (const threads of groups.values()) {
      const t0 = threads[0] as ThreadView;
      const a = dorsal(t0.from);
      const knot = a.clone().add(new THREE.Vector3(0, 1.3, 0));
      const strands = threads.length;
      for (let k = 0; k < strands; k++) {
        const pts: THREE.Vector3[] = [];
        for (let i = 0; i <= 40; i++) {
          const u = i / 40;
          const ang = u * Math.PI * 5 + (k / strands) * Math.PI * 2;
          const r = 0.09 * Math.sin(u * Math.PI) + 0.02;
          pts.push(a.clone().lerp(knot, u).add(new THREE.Vector3(Math.cos(ang) * r, 0, Math.sin(ang) * r)));
        }
        tube(new THREE.CatmullRomCurve3(pts), 0.017, red);
        const t = threads[k] as ThreadView;
        const b = dorsal(t.to);
        const mid = knot.clone().lerp(b, 0.5).add(new THREE.Vector3(0, 0.6 + knot.distanceTo(b) * 0.1, 0));
        tube(new THREE.QuadraticBezierCurve3(knot, mid, b), 0.017, t.settled ? red : grey);
      }
    }
  }

  // Output spoken before its value was known wears a collar until the value comes.
  private collars(model: WorkbenchModel, step: number) {
    for (const [spoken, known] of model.held) {
      if (step < spoken) continue;
      const d = this.lengths[spoken - 1] ?? 0;
      const f = this.frame(d);
      const ring = new THREE.Mesh(
        new THREE.TorusGeometry(BODY * 1.08, 0.012, 8, 48),
        new THREE.MeshBasicMaterial({ color: step < known ? VERMILION : INK, transparent: true, opacity: step < known ? 0.95 : 0.45, toneMapped: false }),
      );
      ring.position.copy(f.p);
      ring.quaternion.setFromUnitVectors(new THREE.Vector3(0, 0, 1), f.t);
      this.extras.add(ring);
    }
  }

  // The jaw eases toward where it should be; called every frame.
  animate() {
    for (const h of this.heads) {
      if (!h?.group.visible) continue;
      h.hinge.rotation.z += (-h.jaw - h.hinge.rotation.z) * 0.18;
    }
  }

  bounds(): THREE.Box3 {
    const box = new THREE.Box3();
    for (const f of this.frames) box.expandByPoint(f.p);
    return box;
  }
}
