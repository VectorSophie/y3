import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { Line2 } from "three/examples/jsm/lines/Line2.js";
import { LineGeometry } from "three/examples/jsm/lines/LineGeometry.js";
import { LineMaterial } from "three/examples/jsm/lines/LineMaterial.js";
import { LineSegments2 } from "three/examples/jsm/lines/LineSegments2.js";
import { LineSegmentsGeometry } from "three/examples/jsm/lines/LineSegmentsGeometry.js";
import { ABYSS, buildMassing, caption, type Mass, type Massing } from "./massing";
import type { StepView, ThreadView, WorkbenchModel } from "./model";

// The program's space. Movement is drawn as circulation: walking from cell to cell is a
// line along the modules' roofs; a jump back, a stair to another floor, a call or a
// return is an angular route on the structures' west side. Temporal relations run on a
// vermilion bus on the east side, from the step that stated them back to the cell whose
// value they settled. Routes keep 90° and 45° turns, a constant width on screen and an
// arrowhead; what a structure hides still shows, faintly, through it.

export type View = "axonometric" | "plan" | "section";
export type Pick = { plane: string; x: number; y: number };

type Head = { tip: THREE.Vector3; dir: THREE.Vector3; mesh: THREE.Mesh; size: number };
type Style = { color: number; width: number; opacity?: number; dashed?: boolean; head?: boolean };

export class Space {
  readonly renderer: THREE.WebGLRenderer;
  private readonly scene = new THREE.Scene();
  private readonly camera = new THREE.OrthographicCamera(-1, 1, 1, -1, -500, 500);
  private readonly controls: OrbitControls;
  private massing: Massing | null = null;
  private readonly routes = new THREE.Group();
  private heads: Head[] = [];
  private lineMaterials: LineMaterial[] = [];
  private readonly marks: Record<"cursor" | "selection" | "hover", LineSegments2>;
  private model: WorkbenchModel | null = null;
  private step = 0;
  private slice: number | null = null;
  private view: View = "axonometric";
  private selected: Pick | null = null;
  private tween: { from: THREE.Vector3; to: THREE.Vector3; fromTarget: THREE.Vector3; target: THREE.Vector3; fromZoom: number; zoom: number; start: number } | null = null;
  private raf = 0;
  onSelect: ((pick: Pick) => void) | null = null;
  onEdit: ((pick: Pick, rect: DOMRect) => void) | null = null;

  constructor(private readonly host: HTMLElement) {
    this.renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    host.appendChild(this.renderer.domElement);
    this.scene.background = new THREE.Color(ABYSS.bg);
    this.controls = new OrbitControls(this.camera, this.renderer.domElement);
    this.controls.enableDamping = true;
    this.controls.dampingFactor = 0.12;
    this.controls.screenSpacePanning = true;
    this.scene.add(this.routes);
    const mark = (color: number, width: number) => {
      const m = new LineSegments2(new LineSegmentsGeometry(), this.material(color, width, 1, false, false));
      m.renderOrder = 8;
      m.visible = false;
      this.scene.add(m);
      return m;
    };
    this.marks = { hover: mark(0x5577bb, 1.2), selection: mark(ABYSS.fg, 2), cursor: mark(ABYSS.gold, 2.6) };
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
  }

  private resize() {
    const w = Math.max(1, this.host.clientWidth), h = Math.max(1, this.host.clientHeight);
    this.renderer.setSize(w, h);
    const aspect = w / h;
    Object.assign(this.camera, { left: -aspect * 10, right: aspect * 10, top: 10, bottom: -10 });
    this.camera.updateProjectionMatrix();
    for (const m of this.lineMaterials) m.resolution.set(w, h);
  }

  private material(color: number, width: number, opacity: number, dashed: boolean, depthTest: boolean): LineMaterial {
    const m = new LineMaterial({ color, linewidth: width, worldUnits: false, dashed, dashSize: 0.16, gapSize: 0.11, transparent: true, opacity, depthTest, depthWrite: false });
    m.resolution.set(this.host.clientWidth || 1, this.host.clientHeight || 1);
    this.lineMaterials.push(m);
    return m;
  }

  setModel(model: WorkbenchModel): void {
    const first = this.model === null;
    this.model = model;
    if (this.massing) this.scene.remove(this.massing.root);
    this.massing = buildMassing(model);
    this.scene.add(this.massing.root);
    this.setSlice(this.slice);
    this.setStep(Math.min(this.step, model.steps.length));
    this.select(this.selected);
    if (first) this.frame(true);
  }

  get floors(): { z: number; title: string }[] {
    return (this.model?.planes ?? []).filter((p) => p.kind === "floor").map((p) => ({ z: p.z, title: p.title }));
  }

  // Floors above `z` stand as outlines only, so a lower floor can be read and edited.
  setSlice(z: number | null): void {
    this.slice = z;
    for (const m of this.massing?.masses.values() ?? []) {
      const cut = z !== null && m.plane.kind === "floor" && m.plane.z > z;
      m.solid.visible = !cut;
      (m.edges.material as THREE.LineBasicMaterial).opacity = cut ? 0.14 : 0.9;
    }
  }

  private visible(m: Mass) {
    return m.solid.visible;
  }

  setStep(step: number): void {
    this.step = step;
    this.draw();
    const s = this.model?.steps[step - 1];
    this.outline(this.marks.cursor, s ? this.massing?.masses.get(s.plane)?.box(s.x, s.y) ?? null : null);
  }

  select(pick: Pick | null): void {
    this.selected = pick;
    this.outline(this.marks.selection, pick ? this.massing?.masses.get(pick.plane)?.box(pick.x, pick.y) ?? null : null);
  }

  private outline(mark: LineSegments2, box: THREE.Box3 | null) {
    mark.visible = !!box;
    if (!box) return;
    const b = box.clone().expandByScalar(0.025);
    (mark.geometry as LineSegmentsGeometry).fromEdgesGeometry(new THREE.EdgesGeometry(new THREE.BoxGeometry(...b.getSize(new THREE.Vector3()).toArray())));
    mark.position.copy(b.getCenter(new THREE.Vector3()));
  }

  // ---- Routes.

  private polyline(points: THREE.Vector3[], s: Style) {
    const pts = chamfer(clean(points));
    if (pts.length < 2) return;
    if (s.head) {
      // Stop the line under the arrowhead, so its end does not show past the tip.
      const tip = pts[pts.length - 1]!, prev = pts[pts.length - 2]!;
      const dir = tip.clone().sub(prev).normalize();
      const back = Math.min(tip.distanceTo(prev) * 0.9, 8 * this.worldPerPixel());
      pts[pts.length - 1] = tip.clone().addScaledVector(dir, -back);
      this.head(tip, dir, s.color, s.opacity ?? 1, s.width);
    }
    const g = new LineGeometry();
    g.setPositions(pts.flatMap((p) => [p.x, p.y, p.z]));
    for (const ghost of [true, false]) {
      const line = new Line2(g, this.material(s.color, ghost ? Math.max(1, s.width * 0.7) : s.width, (s.opacity ?? 1) * (ghost ? 0.25 : 1), !!s.dashed, !ghost));
      line.computeLineDistances();
      line.renderOrder = ghost ? 3 : 4;
      this.routes.add(line);
    }
  }

  private head(tip: THREE.Vector3, dir: THREE.Vector3, color: number, opacity: number, width: number) {
    const geo = new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(new Float32Array(9), 3));
    const mesh = new THREE.Mesh(geo, new THREE.MeshBasicMaterial({ color, transparent: true, opacity, depthTest: false, side: THREE.DoubleSide }));
    mesh.renderOrder = 6;
    mesh.frustumCulled = false;
    this.heads.push({ tip, dir, mesh, size: 7 + width * 2 });
    this.routes.add(mesh);
  }

  private worldPerPixel() {
    return (this.camera.top - this.camera.bottom) / this.camera.zoom / Math.max(1, this.host.clientHeight);
  }

  // Arrowheads keep their size on screen and turn to face the camera.
  private orientHeads() {
    const wpp = this.worldPerPixel();
    const view = this.camera.getWorldDirection(new THREE.Vector3());
    for (const h of this.heads) {
      let side = h.dir.clone().cross(view);
      if (side.lengthSq() < 1e-6) side = h.dir.clone().cross(this.camera.up);
      side.normalize();
      const L = h.size * wpp, half = h.size * 0.42 * wpp;
      const base = h.tip.clone().addScaledVector(h.dir, -L);
      const a = base.clone().addScaledVector(side, half), b = base.clone().addScaledVector(side, -half);
      const pos = h.mesh.geometry.getAttribute("position") as THREE.BufferAttribute;
      pos.set([h.tip.x, h.tip.y, h.tip.z, a.x, a.y, a.z, b.x, b.y, b.z]);
      pos.needsUpdate = true;
      h.mesh.geometry.computeBoundingSphere();
    }
  }

  private draw() {
    for (const o of this.routes.children) {
      const mesh = o as THREE.Mesh;
      mesh.geometry?.dispose();
    }
    this.routes.clear();
    this.heads = [];
    for (const m of this.lineMaterials.splice(3)) m.dispose(); // the first three are the marks'
    const model = this.model, masses = this.massing?.masses;
    if (!model || !masses) return;
    const box = (s: StepView) => masses.get(s.plane)?.box(s.x, s.y) ?? null;
    const west = (b: THREE.Box3) => new THREE.Vector3(b.min.x, (b.min.y + b.max.y) / 2, (b.min.z + b.max.z) / 2);
    const east = (b: THREE.Box3) => new THREE.Vector3(b.max.x, (b.min.y + b.max.y) / 2, (b.min.z + b.max.z) / 2);
    const via = (a: THREE.Vector3, b: THREE.Vector3, x: number) => [a, new THREE.Vector3(x, a.y, a.z), new THREE.Vector3(x, b.y, a.z), new THREE.Vector3(x, b.y, b.z), b];

    // Execution: each transition the run has made so far, once.
    const seen = new Set<string>();
    const lanes = new Map<string, number>();
    for (let i = 1; i < Math.min(this.step, model.steps.length); i++) {
      const a = model.steps[i - 1]!, b = model.steps[i]!;
      const key = `${a.plane}:${a.x},${a.y}>${b.plane}:${b.x},${b.y}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const A = box(a), B = box(b);
      if (!A || !B) continue;
      const adjacent = a.plane === b.plane && Math.abs(a.x - b.x) + Math.abs(a.y - b.y) === 1;
      if (adjacent && b.jump === null) {
        // A walk along the roofs, near the module's north-west edges, clear of the text.
        const roof = A.max.y + 0.01;
        const p = (c: THREE.Box3) => new THREE.Vector3(c.min.x + 0.09, roof, (c.min.z + c.max.z) / 2);
        const q = (c: THREE.Box3) => new THREE.Vector3((c.min.x + c.max.x) / 2, roof, c.min.z + 0.08);
        const [from, to] = a.x === b.x ? [p(A), p(B)] : [q(A), q(B)];
        this.polyline([from, to], { color: 0x3a5a94, width: 1.6, head: true });
        continue;
      }
      const ma = masses.get(a.plane)!, mb = masses.get(b.plane)!;
      if (a.plane === b.plane || (b.jump === "floor" && ma.plane.kind === "floor" && mb.plane.kind === "floor")) {
        // A jump back, a recursive call, or a stair: on the west side, one lane each.
        const k = b.jump === "floor" ? -1 : (lanes.get(a.plane) ?? 0);
        if (k >= 0) lanes.set(a.plane, k + 1);
        const x = Math.min(ma.min, mb.min) - (k < 0 ? 0.28 : 0.55 + k * 0.24);
        this.polyline(via(west(A), west(B), x), { color: ABYSS.fg, width: 2.4, opacity: b.jump === "return" ? 0.5 : 0.9, head: true });
        continue;
      }
      // A call or return between structures: across the corridor that separates them.
      const leftward = (B.min.x + B.max.x) / 2 < (A.min.x + A.max.x) / 2;
      const pa = leftward ? west(A) : east(A), pb = leftward ? east(B) : west(B);
      const x = (pa.x + pb.x) / 2 + (b.jump === "return" ? 0.2 : 0);
      this.polyline(via(pa, pb, x), { color: ABYSS.fg, width: 2.4, opacity: b.jump === "return" ? 0.45 : 0.9, dashed: b.jump === "return", head: true });
    }

    // Time: each relation once its later step has happened; relations that join the same
    // two cells the same way are one route with their count.
    const routes = new Map<string, { t: ThreadView; n: number }>();
    for (const t of model.threads) {
      const from = model.steps[t.from - 1], to = model.steps[t.to - 1];
      if (!from || !to || this.step < t.from) continue;
      const key = `${from.plane}:${from.x},${from.y}>${to.plane}:${to.x},${to.y}:${t.kind}:${t.settled}`;
      const r = routes.get(key);
      if (r) r.n += 1;
      else routes.set(key, { t, n: 1 });
    }
    const bus = new Map<string, number>();
    for (const { t, n } of routes.values()) {
      const from = model.steps[t.from - 1]!, to = model.steps[t.to - 1]!;
      const A = box(from), B = box(to);
      if (!A || !B) continue;
      const lane = t.kind === "mutual" ? `g${t.group}` : `${from.plane}${from.x},${from.y}>${to.plane}${to.x},${to.y}`;
      if (!bus.has(lane)) bus.set(lane, bus.size);
      const x = Math.max(masses.get(from.plane)!.max, masses.get(to.plane)!.max) + 0.5 + bus.get(lane)! * 0.26;
      const path = via(east(A), east(B), x);
      const style: Style = { color: ABYSS.time, width: 3.4, dashed: !t.settled && t.kind !== "paradox", head: true };
      if (t.kind === "paradox") {
        const [first, second] = broken(path);
        this.polyline(first, { ...style, head: false });
        this.polyline(second, style);
      } else this.polyline(path, style);
      for (const p of [east(A), east(B)]) this.pad(p);
      if (t.kind === "self") this.ring(east(A).add(new THREE.Vector3(0.18, 0, 0)));
      if (n > 1) {
        const c = caption(`×${n}`, 0.22, "#ff4b2b");
        c.rotation.set(0, Math.PI / 2, 0);
        c.position.set(x + 0.04, (east(A).y + east(B).y) / 2 + 0.2, (A.min.z + A.max.z) / 2);
        this.routes.add(c);
      }
    }
    this.orientHeads();
  }

  // Where a temporal route meets a module: a pad on its east face.
  private pad(p: THREE.Vector3) {
    const pad = new THREE.Mesh(new THREE.PlaneGeometry(0.16, 0.16), new THREE.MeshBasicMaterial({ color: ABYSS.time, side: THREE.DoubleSide }));
    pad.rotation.y = Math.PI / 2;
    pad.position.copy(p).add(new THREE.Vector3(0.005, 0, 0));
    this.routes.add(pad);
  }

  // Self-caused: a ring where the cycle closed.
  private ring(c: THREE.Vector3) {
    const pts = Array.from({ length: 25 }, (_, k) => c.clone().add(new THREE.Vector3(0, Math.sin((k / 24) * Math.PI * 2) * 0.16, Math.cos((k / 24) * Math.PI * 2) * 0.16)));
    const g = new LineGeometry();
    g.setPositions(pts.flatMap((p) => [p.x, p.y, p.z]));
    this.routes.add(new Line2(g, this.material(ABYSS.time, 2.4, 1, false, false)));
  }

  // ---- Camera.

  setView(view: View, instant = false): void {
    this.view = view;
    this.frame(instant);
  }

  frame(instant = false) {
    const box = new THREE.Box3();
    for (const m of this.massing?.masses.values() ?? []) {
      if (!this.visible(m)) continue;
      m.plane.cells.forEach((row, y) => row.forEach((_, x) => box.union(m.box(x, y)!)));
    }
    if (box.isEmpty()) box.set(new THREE.Vector3(-5, 0, -5), new THREE.Vector3(5, 5, 5));
    box.expandByVector(new THREE.Vector3(1.2, 0, 0.3));
    this.fly(box, instant);
  }

  private fly(box: THREE.Box3, instant: boolean) {
    const target = box.getCenter(new THREE.Vector3());
    const dir = (this.view === "plan" ? new THREE.Vector3(0, 1, 0.001) : this.view === "section" ? new THREE.Vector3(1, 0.001, 0) : new THREE.Vector3(1, 0.95, 1.25)).normalize();
    const to = target.clone().addScaledVector(dir, 150);
    const probe = new THREE.Object3D();
    probe.position.copy(to);
    probe.lookAt(target);
    probe.updateMatrixWorld();
    const inv = probe.matrixWorld.clone().invert();
    const c = target.clone().applyMatrix4(inv);
    let w = 0, h = 0;
    for (const x of [box.min.x, box.max.x]) for (const y of [box.min.y, box.max.y]) for (const z of [box.min.z, box.max.z]) {
      const p = new THREE.Vector3(x, y, z).applyMatrix4(inv);
      w = Math.max(w, Math.abs(p.x - c.x));
      h = Math.max(h, Math.abs(p.y - c.y));
    }
    const zoom = Math.min((this.camera.right - this.camera.left) / 2 / Math.max(0.5, w * 1.08), (this.camera.top - this.camera.bottom) / 2 / Math.max(0.5, h * 1.08));
    this.tween = { from: this.camera.position.clone(), to, fromTarget: this.controls.target.clone(), target, fromZoom: this.camera.zoom, zoom, start: instant ? -1e9 : performance.now() };
  }

  // A module's roof on screen, for an editor laid over it.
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
    const live = [...masses.values()].filter((m) => this.visible(m));
    const found = ray.intersectObjects(live.map((m) => m.pick))[0];
    if (!found || found.instanceId === undefined) return null;
    const key = found.object.userData.plane as string;
    const cell = masses.get(key)!.cells[found.instanceId]!;
    return { plane: key, ...cell };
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
      this.outline(this.marks.hover, pick ? this.massing?.masses.get(pick.plane)?.box(pick.x, pick.y) ?? null : null);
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
    this.orientHeads();
    this.renderer.render(this.scene, this.camera);
  }

  get debug() {
    return { camera: this.camera, controls: this.controls, massing: this.massing };
  }
}

// Drop repeated points and points on a straight run.
function clean(points: THREE.Vector3[]): THREE.Vector3[] {
  const out: THREE.Vector3[] = [];
  for (const p of points) if (!out.length || out[out.length - 1]!.distanceTo(p) > 1e-4) out.push(p);
  for (let i = out.length - 2; i > 0; i--) {
    const a = out[i]!.clone().sub(out[i - 1]!).normalize(), b = out[i + 1]!.clone().sub(out[i]!).normalize();
    if (a.dot(b) > 0.9999) out.splice(i, 1);
  }
  return out;
}

// Cut every corner at 45°.
function chamfer(pts: THREE.Vector3[], c = 0.14): THREE.Vector3[] {
  if (pts.length < 3) return pts;
  const out = [pts[0]!];
  for (let i = 1; i < pts.length - 1; i++) {
    const a = pts[i - 1]!, p = pts[i]!, b = pts[i + 1]!;
    const k = Math.min(c, a.distanceTo(p) / 2, p.distanceTo(b) / 2);
    out.push(p.clone().addScaledVector(a.clone().sub(p).normalize(), k), p.clone().addScaledVector(b.clone().sub(p).normalize(), k));
  }
  out.push(pts[pts.length - 1]!);
  return out;
}

// A paradox: the route is cut across the middle of its longest run.
function broken(path: THREE.Vector3[]): [THREE.Vector3[], THREE.Vector3[]] {
  const pts = clean(path);
  let at = 0;
  for (let i = 1; i < pts.length - 1; i++) if (pts[i]!.distanceTo(pts[i + 1]!) > pts[at]!.distanceTo(pts[at + 1]!)) at = i;
  const a = pts[at]!, b = pts[at + 1]!, dir = b.clone().sub(a).normalize();
  const mid = a.clone().lerp(b, 0.5), half = Math.min(0.2, a.distanceTo(b) / 4);
  return [[...pts.slice(0, at + 1), mid.clone().addScaledVector(dir, -half)], [mid.clone().addScaledVector(dir, half), ...pts.slice(at + 1)]];
}
