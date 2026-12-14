import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { LineMaterial } from "three/examples/jsm/lines/LineMaterial.js";
import { LineSegments2 } from "three/examples/jsm/lines/LineSegments2.js";
import { LineSegmentsGeometry } from "three/examples/jsm/lines/LineSegmentsGeometry.js";
import { band, chamfer, clean, dashes, type BandStyle } from "./bands";
import { ABYSS, GAP, buildMassing, type Mass, type Massing } from "./massing";
import type { StepView, ThreadView, WorkbenchModel } from "./model";

// The program's space. Jumps of execution — back to a loop's start, to another floor, into
// a call — are blue bands that leave a cell, rise just clear of the roofs and come down on
// the other cell. Temporal relations are vermilion bands that rise above the whole
// structure and come down on the cell whose value they settled: solid when settled,
// broken into pieces when left open, fractured for a paradox, with a ring where a cycle
// closed on itself. A plain step to the next cell is a small chevron on the roofs.
// Close up the roofs carry their sentences; from afar, strokes and the structures' names.

export type View = "axonometric" | "plan" | "section";
export type Pick = { plane: string; x: number; y: number };

const TIME: BandStyle = { width: 0.42, thick: 0.085, top: 0xe8674d, side: 0x8f3627, head: true };
const MOVE: BandStyle = { width: 0.11, thick: 0.03, top: 0x4c6aa6, side: 0x263a66, head: true };
const STEP: BandStyle = { width: 0.08, thick: 0.015, top: 0x5f7fbc, side: 0x263a66, head: true };
const SIDES = [new THREE.Vector3(-1, 0, 0), new THREE.Vector3(0, 0, 1), new THREE.Vector3(1, 0, 0), new THREE.Vector3(0, 0, -1)];

type Port = { p: THREE.Vector3; out: THREE.Vector3 };
type Label = { el: HTMLElement; at: THREE.Vector3 };

export class Space {
  readonly renderer: THREE.WebGLRenderer;
  private readonly scene = new THREE.Scene();
  private readonly camera = new THREE.OrthographicCamera(-1, 1, 1, -1, -500, 500);
  private readonly controls: OrbitControls;
  private massing: Massing | null = null;
  private readonly routes = new THREE.Group();
  private readonly layer: HTMLDivElement; // names, over the canvas
  private labels: Label[] = [];
  private readonly marks: Record<"cursor" | "selection" | "hover", LineSegments2>;
  private readonly markMaterials: LineMaterial[] = [];
  private model: WorkbenchModel | null = null;
  private step = 0;
  private slice: number | null = null;
  private view: View = "axonometric";
  private selected: Pick | null = null;
  inset = 0; // px on the left covered by the source card
  private tween: { from: THREE.Vector3; to: THREE.Vector3; fromTarget: THREE.Vector3; target: THREE.Vector3; fromZoom: number; zoom: number; start: number } | null = null;
  private raf = 0;
  onSelect: ((pick: Pick) => void) | null = null;
  onEdit: ((pick: Pick, rect: DOMRect) => void) | null = null;

  constructor(private readonly host: HTMLElement) {
    this.renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    host.appendChild(this.renderer.domElement);
    this.layer = Object.assign(document.createElement("div"), { className: "y3-labels" });
    host.appendChild(this.layer);
    this.scene.background = new THREE.Color(ABYSS.bg);
    this.controls = new OrbitControls(this.camera, this.renderer.domElement);
    this.controls.enableDamping = true;
    this.controls.dampingFactor = 0.12;
    this.controls.screenSpacePanning = true;
    this.scene.add(this.routes);
    const mark = (color: number, width: number) => {
      const material = new LineMaterial({ color, linewidth: width, worldUnits: false, transparent: true, depthTest: false });
      this.markMaterials.push(material);
      const m = new LineSegments2(new LineSegmentsGeometry(), material);
      m.renderOrder = 8;
      m.visible = false;
      this.scene.add(m);
      return m;
    };
    this.marks = { hover: mark(0x8fb0e8, 1.2), selection: mark(0xa9c2f0, 2), cursor: mark(ABYSS.gold, 2.8) };
    this.bindPointer();
    this.resize();
    new ResizeObserver(() => this.resize()).observe(host);
    const frame = () => {
      this.raf = requestAnimationFrame(frame);
      this.tick();
    };
    frame();
  }

  dispose(): void {
    cancelAnimationFrame(this.raf);
    this.controls.dispose();
    this.renderer.dispose();
    this.renderer.domElement.remove();
    this.layer.remove();
  }

  private resize() {
    const w = Math.max(1, this.host.clientWidth), h = Math.max(1, this.host.clientHeight);
    this.renderer.setSize(w, h);
    const aspect = w / h;
    Object.assign(this.camera, { left: -aspect * 10, right: aspect * 10, top: 10, bottom: -10 });
    this.camera.updateProjectionMatrix();
    for (const m of this.markMaterials) m.resolution.set(w, h);
  }

  setModel(model: WorkbenchModel): void {
    const first = this.model === null;
    this.model = model;
    if (this.massing) this.scene.remove(this.massing.root);
    this.massing = buildMassing(model);
    this.scene.add(this.massing.root);
    this.lod();
    this.name();
    this.setSlice(this.slice);
    this.setStep(Math.min(this.step, model.steps.length));
    this.select(this.selected);
    if (first) this.frame(true);
  }

  // Floors above `z` stand as outlines only, so a lower floor can be read and edited.
  setSlice(z: number | null): void {
    this.slice = z;
    for (const m of this.massing?.masses.values() ?? []) {
      const cut = z !== null && m.plane.kind === "floor" && m.plane.z > z;
      m.solid.visible = !cut;
      (m.edges.material as THREE.LineBasicMaterial).opacity = cut ? 0.12 : 0.55;
    }
    this.draw();
  }

  setStep(step: number): void {
    this.step = step;
    for (const m of this.massing?.masses.values() ?? []) m.faces.setStep(step);
    this.draw();
    const s = this.model?.steps[step - 1];
    this.outline(this.marks.cursor, s ? this.cellBox(s) : null);
  }

  select(pick: Pick | null): void {
    this.selected = pick;
    this.outline(this.marks.selection, pick ? this.cellBox(pick) : null);
  }

  // A cell's outline box: a blank cell is marked flat on its floor, where its dot is.
  private cellBox(c: { plane: string; x: number; y: number }): THREE.Box3 | null {
    const m = this.massing?.masses.get(c.plane), b = m?.box(c.x, c.y);
    if (!m || !b) return null;
    if (m.plane.cells[c.y]?.[c.x]?.text === null) b.max.y = b.min.y + 0.01;
    return b;
  }

  private outline(mark: LineSegments2, box: THREE.Box3 | null) {
    mark.visible = !!box;
    if (!box) return;
    const b = box.clone().expandByScalar(0.02);
    (mark.geometry as LineSegmentsGeometry).fromEdgesGeometry(new THREE.EdgesGeometry(new THREE.BoxGeometry(...b.getSize(new THREE.Vector3()).toArray())));
    mark.position.copy(b.getCenter(new THREE.Vector3()));
  }

  // ---- Names: each structure's, and each floor's at the west edge of its level.

  private name() {
    this.layer.replaceChildren();
    this.labels = [];
    const add = (text: string, at: THREE.Vector3, kind: string) => {
      const el = Object.assign(document.createElement("div"), { className: `y3-label ${kind}`, textContent: text });
      this.layer.appendChild(el);
      this.labels.push({ el, at });
    };
    for (const m of this.massing?.masses.values() ?? []) {
      const b = m.box(0, 0);
      if (!b) continue;
      if (m.plane.kind === "callable") add(m.plane.title, new THREE.Vector3(b.min.x, b.max.y, b.min.z), "callable");
      else {
        // A floor is named at the west face of its westernmost, then northernmost, sentence.
        let first: THREE.Box3 | null = null;
        m.plane.cells.forEach((row, y) => row.forEach((c, x) => {
          const cb = m.box(x, y)!;
          if (c.text !== null && (!first || cb.min.x < first.min.x || (cb.min.x === first.min.x && cb.min.z < first.min.z))) first = cb;
        }));
        const f = (first ?? b) as THREE.Box3;
        add(m.plane.title, new THREE.Vector3(f.min.x - 0.1, (f.min.y + f.max.y) / 2, (f.min.z + f.max.z) / 2), "floor");
      }
    }
  }

  private placeLabels() {
    const w = this.host.clientWidth, h = this.host.clientHeight;
    for (const l of this.labels) {
      const v = l.at.clone().project(this.camera);
      l.el.style.transform = `translate(${((v.x + 1) / 2) * w}px, ${((1 - v.y) / 2) * h}px)`;
    }
  }

  // Faces say more as cubes grow on screen (faces.ts).
  private lod() {
    const ppu = (this.host.clientHeight * this.camera.zoom) / (this.camera.top - this.camera.bottom);
    for (const m of this.massing?.masses.values() ?? []) m.faces.setScale(ppu);
  }


  // ---- Routes.

  private add(path: THREE.Vector3[], style: BandStyle, ghost = true) {
    const g = band(path, style);
    const solid = new THREE.Mesh(g, new THREE.MeshBasicMaterial({ vertexColors: true }));
    solid.renderOrder = 2;
    this.routes.add(solid);
    if (ghost) {
      // What the mass hides still shows, faintly, through it.
      const through = new THREE.Mesh(g, new THREE.MeshBasicMaterial({ color: style.top, transparent: true, opacity: style === TIME ? 0.14 : 0.06, depthTest: false, depthWrite: false }));
      through.renderOrder = 3;
      this.routes.add(through);
    }
  }

  // A jump within one level, laid flat along the gutters between the roofs (where the
  // roofs' margins meet), from the side of the first cell to the edge of the second; null
  // where something stands on the way.
  private gutter(A: THREE.Vector3, B: THREE.Vector3, filled: ReadonlySet<string>): THREE.Vector3[] | null {
    if (A.y !== B.y) return null;
    const y = A.y + 1 - GAP / 2 + MOVE.thick + 0.004;
    const sx = Math.sign(B.x - A.x), sz = Math.sign(B.z - A.z);
    // Along the column's east gutter (or the row's south one) when the cells share it.
    const gx = sx === 0 ? A.x + 1 : A.x + (sx > 0 ? 1 : 0);
    const gz = sz === 0 ? A.z + 1 : B.z + (sz > 0 ? 0 : 1);
    const pts = sx === 0
      ? [new THREE.Vector3(gx, y, A.z + 0.5), new THREE.Vector3(gx, y, B.z + 0.5)]
      : sz === 0
        ? [new THREE.Vector3(A.x + 0.5, y, gz), new THREE.Vector3(B.x + 0.5, y, gz)]
        : [new THREE.Vector3(gx, y, A.z + 0.5), new THREE.Vector3(gx, y, gz), new THREE.Vector3(B.x + 0.5, y, gz)];
    // Nothing may stand on the roofs either side of the way.
    for (let i = 1; i < pts.length; i++) {
      const a = pts[i - 1]!, b = pts[i]!;
      for (let t = 0; t <= 1.0001; t += 0.25) {
        const p = a.clone().lerp(b, t);
        for (const [dx, dz] of [[-0.5, -0.5], [0.5, -0.5], [-0.5, 0.5], [0.5, 0.5]] as const)
          if (filled.has(`${Math.floor(p.x + dx * 0.98)},${A.y + 1},${Math.floor(p.z + dz * 0.98)}`)) return null;
      }
    }
    return pts;
  }

  private draw() {
    for (const o of this.routes.children) (o as THREE.Mesh).geometry?.dispose();
    this.routes.clear();
    for (const l of this.labels.filter((l) => l.el.classList.contains("count"))) l.el.remove();
    this.labels = this.labels.filter((l) => !l.el.classList.contains("count"));
    const model = this.model, massing = this.massing;
    if (!model || !massing) return;
    const masses = massing.masses;
    const live = (plane: string) => masses.get(plane)?.solid.visible ?? false;
    const filled = new Set([...massing.occupied]);
    // Floors sliced away are not obstacles.
    for (const m of masses.values()) if (!m.solid.visible) m.plane.cells.forEach((row, y) => row.forEach((_, x) => filled.delete(`${m.origin.x + x},${m.origin.y + m.plane.z},${m.origin.z + y}`)));
    const lattice = (s: StepView) => {
      const m = masses.get(s.plane)!;
      return new THREE.Vector3(m.origin.x + s.x, m.origin.y + (m.plane.kind === "floor" ? m.plane.z : 0), m.origin.z + s.y);
    };
    const free = (v: THREE.Vector3) => !filled.has(`${v.x},${v.y},${v.z}`);
    let top = 0;
    for (const k of filled) top = Math.max(top, Number(k.split(",")[1]) + 1);
    const openAbove = (c: THREE.Vector3) => {
      for (let y = c.y + 1; y <= top; y++) if (!free(new THREE.Vector3(c.x, y, c.z))) return false;
      return true;
    };
    // Where a band meets a cell: on its roof if nothing stands over it, else on a free side.
    const port = (c: THREE.Vector3, toward: THREE.Vector3, s: BandStyle): Port => {
      if (openAbove(c)) return { p: new THREE.Vector3(c.x + 0.5, c.y + 1 - GAP / 2 + s.thick + 0.01, c.z + 0.5), out: new THREE.Vector3(0, 1, 0) };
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

    // Execution: each transition the run has made so far, once.
    const seen = new Set<string>();
    let lane = 0;
    for (let i = 1; i < Math.min(this.step, model.steps.length); i++) {
      const a = model.steps[i - 1]!, b = model.steps[i]!;
      const k = `${a.plane}:${a.x},${a.y}>${b.plane}:${b.x},${b.y}`;
      if (seen.has(k) || !live(a.plane) || !live(b.plane) || b.jump === "return") continue;
      seen.add(k);
      const A = lattice(a), B = lattice(b);
      const d = B.clone().sub(A);
      if (b.jump === null && Math.abs(d.x) + Math.abs(d.z) === 1 && d.y === 0) {
        if (!openAbove(A) || !openAbove(B)) continue;
        const mid = A.clone().add(B).multiplyScalar(0.5).add(new THREE.Vector3(0.5, 1 - GAP / 2 + STEP.thick + 0.012, 0.5));
        this.add([mid.clone().addScaledVector(d, -0.1), mid.clone().addScaledVector(d, 0.1)], STEP, false);
        continue;
      }
      if (b.jump === "floor" && d.x === 0 && d.z === 0) {
        // A stair: laid on a free wall of both cells, in the wall's margin, clear of what
        // the wall says.
        const side = SIDES.find((s) => free(A.clone().add(s)) && free(B.clone().add(s))) ?? SIDES[0]!;
        const along = new THREE.Vector3(-side.z, 0, side.x); // the wall's horizontal, toward its right edge
        const at = (c: THREE.Vector3, y: number) => new THREE.Vector3(c.x + 0.5, y, c.z + 0.5).addScaledVector(side, 0.5 - GAP / 2 + MOVE.thick + 0.004).addScaledVector(along, 0.5 - GAP / 2 - 0.07);
        const up = B.y > A.y ? 1 : -1;
        this.add([at(A, A.y + 0.5 - up * 0.3), at(B, B.y + 0.5 + up * 0.2)], { ...MOVE, face: side });
        continue;
      }
      const gutter = this.gutter(A, B, filled);
      if (gutter) {
        this.add(gutter, MOVE, false);
        continue;
      }
      const toward = d.clone().setY(0).normalize();
      const path = over(port(A, toward, MOVE), port(B, toward.clone().negate(), MOVE), (h) => h + 0.22 + (lane++ % 4) * 0.16, 0.32);
      this.add(chamfer(path, 0.25), MOVE);
    }

    // Time: each relation once its later step has happened; relations that join the same
    // two cells the same way are one band, with their count.
    const routes = new Map<string, { t: ThreadView; n: number }>();
    for (const t of model.threads) {
      const from = model.steps[t.from - 1], to = model.steps[t.to - 1];
      if (!from || !to || this.step < t.from) continue;
      const k = `${from.plane}:${from.x},${from.y}>${to.plane}:${to.x},${to.y}:${t.kind}:${t.settled}`;
      const r = routes.get(k);
      if (r) r.n += 1;
      else routes.set(k, { t, n: 1 });
    }
    const lanes = new Map<string, number>();
    for (const { t, n } of routes.values()) {
      const from = model.steps[t.from - 1]!, to = model.steps[t.to - 1]!;
      if (!live(from.plane) || !live(to.plane)) continue;
      const A = lattice(from), B = lattice(to);
      const id = t.kind === "mutual" ? `g${t.group}` : `${A.toArray()}>${B.toArray()}`;
      if (!lanes.has(id)) lanes.set(id, lanes.size);
      const toward = B.clone().sub(A).setY(0);
      if (toward.lengthSq() > 0) toward.normalize();
      // Time meets a cell on its back (north, else west): the faces the view does not read.
      const back = (c: THREE.Vector3): Port => {
        const side = [SIDES[3]!, SIDES[0]!, SIDES[2]!, SIDES[1]!].find((d) => free(c.clone().add(d)));
        return side ? { p: new THREE.Vector3(c.x + 0.5 + side.x * (0.5 - GAP / 2), c.y + 0.62, c.z + 0.5 + side.z * (0.5 - GAP / 2)), out: side.clone() } : port(c, toward, TIME);
      };
      const pa = back(A), pb = back(B);
      const path = chamfer(over(pa, pb, () => top + 0.7 + lanes.get(id)! * 0.42, 0.45), 0.4);
      if (t.kind === "paradox") {
        // Fractured: cut across its longest run, the far half knocked out of line.
        const [near, far] = fracture(path);
        this.add(near, { ...TIME, head: false });
        this.add(far, TIME);
      } else if (!t.settled) {
        const pieces = dashes(path, 0.55, 0.3);
        pieces.forEach((piece, i) => this.add(piece, { ...TIME, head: i === pieces.length - 1 }));
      } else this.add(path, TIME);
      if (t.kind === "self") {
        // A cycle that caused itself: a ring of band around its cell, above the route.
        const c = new THREE.Vector3(A.x + 0.5, path[2]!.y + 0.45, A.z + 0.5), r = 0.75;
        const ring = [0, 1, 2, 3, 4, 5].map((k) => new THREE.Vector3(c.x + Math.cos((k / 6) * Math.PI * 2) * r, c.y, c.z + Math.sin((k / 6) * Math.PI * 2) * r));
        this.add([...ring, ring[0]!.clone().lerp(ring[1]!, 0.55)], TIME);
      }
      if (n > 1) {
        const el = Object.assign(document.createElement("div"), { className: "y3-label count", textContent: `×${n}` });
        this.layer.appendChild(el);
        this.labels.push({ el, at: path[3]!.clone().lerp(path[4] ?? path[3]!, 0.5) });
      }
    }
  }

  // ---- Camera.

  setView(view: View, instant = false): void {
    this.view = view;
    this.frame(instant);
  }

  // Frame what stands (and the bands over it) in the part of the window nothing covers:
  // right of the source card, between the header and the timeline.
  frame(instant = false) {
    const points: THREE.Vector3[] = [];
    for (const m of this.massing?.masses.values() ?? []) {
      if (!m.solid.visible) continue;
      m.plane.cells.forEach((row, y) => row.forEach((c, x) => {
        if (c.text === null) return;
        const b = m.box(x, y)!;
        for (const px of [b.min.x, b.max.x]) for (const py of [b.min.y, b.max.y]) for (const pz of [b.min.z, b.max.z]) points.push(new THREE.Vector3(px, py, pz));
      }));
    }
    for (const o of this.routes.children) {
      const a = (o as THREE.Mesh).geometry?.getAttribute("position");
      if (a) for (let i = 0; i < a.count; i += 3) points.push(new THREE.Vector3(a.getX(i), a.getY(i), a.getZ(i)));
    }
    if (!points.length) points.push(new THREE.Vector3(-5, 0, -5), new THREE.Vector3(5, 5, 5));
    this.fly(points, instant);
  }

  private fly(points: readonly THREE.Vector3[], instant: boolean) {
    const box = new THREE.Box3().setFromPoints([...points]);
    const centre = box.getCenter(new THREE.Vector3());
    const dir = (this.view === "plan" ? new THREE.Vector3(0, 1, 0.001) : this.view === "section" ? new THREE.Vector3(1, 0.001, 0) : new THREE.Vector3(1, 0.9, 1.3)).normalize();
    const probe = this.camera.clone();
    probe.position.copy(centre).addScaledVector(dir, 150);
    probe.lookAt(centre);
    probe.updateMatrixWorld();
    const local = points.map((p) => p.clone().applyMatrix4(probe.matrixWorldInverse));
    const [x0, x1, y0, y1] = [Math.min(...local.map((p) => p.x)), Math.max(...local.map((p) => p.x)), Math.min(...local.map((p) => p.y)), Math.max(...local.map((p) => p.y))];
    const W = this.host.clientWidth || 1, H = this.host.clientHeight || 1;
    const L = this.inset + 24, R = W - 56, T = 52 + 28, B = H - 62 - 28;
    const spanX = this.camera.right - this.camera.left, spanY = this.camera.top - this.camera.bottom;
    const zoom = Math.min(((R - L) * spanX) / (W * Math.max(0.5, x1 - x0)), ((B - T) * spanY) / (H * Math.max(0.5, y1 - y0)));
    // The extents' middle goes to the free area's middle.
    const mid = new THREE.Vector3((x0 + x1) / 2, (y0 + y1) / 2, 0);
    const dx = (((L + R) / 2 - W / 2) * spanX) / (W * zoom), dy = (((T + B) / 2 - H / 2) * spanY) / (H * zoom);
    const right = new THREE.Vector3(1, 0, 0).applyQuaternion(probe.quaternion), up = new THREE.Vector3(0, 1, 0).applyQuaternion(probe.quaternion);
    const midWorld = mid.clone().setZ(local[0]!.z).applyMatrix4(probe.matrixWorld);
    // Project the middle onto the plane through the centre facing the camera.
    const onPlane = midWorld.clone().addScaledVector(dir, -midWorld.clone().sub(centre).dot(dir));
    const target = onPlane.addScaledVector(right, -dx).addScaledVector(up, dy);
    const to = target.clone().addScaledVector(dir, 150);
    this.tween = { from: this.camera.position.clone(), to, fromTarget: this.controls.target.clone(), target, fromZoom: this.camera.zoom, zoom, start: instant ? -1e9 : performance.now() };
  }

  // Fly to a cell, close enough to read it.
  focus(pick: Pick) {
    const b = this.massing?.masses.get(pick.plane)?.box(pick.x, pick.y);
    if (!b) return;
    const e = b.clone().expandByScalar(1.2);
    this.fly([e.min, e.max, new THREE.Vector3(e.min.x, e.max.y, e.min.z), new THREE.Vector3(e.max.x, e.min.y, e.max.z), new THREE.Vector3(e.min.x, e.min.y, e.max.z), new THREE.Vector3(e.max.x, e.max.y, e.min.z), new THREE.Vector3(e.min.x, e.max.y, e.max.z), new THREE.Vector3(e.max.x, e.min.y, e.min.z)], false);
  }

  // A cell's roof on screen, for an editor laid over it.
  cellRect(plane: string, x: number, y: number): DOMRect | null {
    const b = this.massing?.masses.get(plane)?.box(x, y);
    if (!b) return null;
    const r = this.renderer.domElement.getBoundingClientRect();
    const xs: number[] = [], ys: number[] = [];
    for (const [px, pz] of [[b.min.x, b.min.z], [b.max.x, b.min.z], [b.min.x, b.max.z], [b.max.x, b.max.z]] as const) {
      const v = new THREE.Vector3(px, b.max.y, pz).project(this.camera);
      xs.push(r.left + ((v.x + 1) / 2) * r.width);
      ys.push(r.top + ((1 - v.y) / 2) * r.height);
    }
    return new DOMRect(Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys));
  }

  private hit(e: MouseEvent): Pick | null {
    const masses = this.massing?.masses;
    if (!masses) return null;
    const r = this.renderer.domElement.getBoundingClientRect();
    const ray = new THREE.Raycaster();
    ray.setFromCamera(new THREE.Vector2(((e.clientX - r.left) / r.width) * 2 - 1, -((e.clientY - r.top) / r.height) * 2 + 1), this.camera);
    const live = [...masses.values()].filter((m: Mass) => m.solid.visible);
    const hits = ray.intersectObjects(live.map((m) => m.pick)).filter((h) => h.instanceId !== undefined);
    const cellOf = (h: THREE.Intersection) => ({ plane: h.object.userData.plane as string, ...masses.get(h.object.userData.plane as string)!.cells[h.instanceId!]! });
    const blank = (h: THREE.Intersection) => { const c = cellOf(h); return masses.get(c.plane)!.plane.cells[c.y]?.[c.x]?.text === null; };
    // A blank cell's slab lying on a sentence's roof does not hide the sentence.
    const first = hits[0], solid = hits.find((h) => !blank(h));
    const found = first && solid && blank(first) && solid.distance - first.distance < 0.5 ? solid : first;
    return found ? cellOf(found) : null;
  }

  private bindPointer() {
    const el = this.renderer.domElement;
    let down: { x: number; y: number } | null = null;
    el.addEventListener("pointerdown", (e) => (down = { x: e.clientX, y: e.clientY }));
    el.addEventListener("pointerup", (e) => {
      if (!down || Math.hypot(e.clientX - down.x, e.clientY - down.y) > 4) return;
      const pick = this.hit(e);
      if (pick) this.onSelect?.(pick);
    });
    el.addEventListener("dblclick", (e) => {
      const pick = this.hit(e);
      const rect = pick && this.cellRect(pick.plane, pick.x, pick.y);
      if (pick && rect) this.onEdit?.(pick, rect);
    });
    el.addEventListener("pointermove", (e) => {
      if (e.buttons) return;
      const pick = this.hit(e);
      this.outline(this.marks.hover, pick ? this.cellBox(pick) : null);
      el.style.cursor = pick ? "pointer" : "";
    });
  }

  private tick() {
    const tw = this.tween;
    if (tw) {
      const t = Math.min(1, (performance.now() - tw.start) / 600);
      const e = 1 - (1 - t) ** 3;
      this.camera.position.lerpVectors(tw.from, tw.to, e);
      this.controls.target.lerpVectors(tw.fromTarget, tw.target, e);
      this.camera.zoom = tw.fromZoom + (tw.zoom - tw.fromZoom) * e;
      this.camera.updateProjectionMatrix();
      if (t >= 1) this.tween = null;
    }
    this.controls.update();
    this.lod();
    this.placeLabels();
    this.renderer.render(this.scene, this.camera);
  }

  get debug() {
    return { camera: this.camera, controls: this.controls, massing: this.massing };
  }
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
