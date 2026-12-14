import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { LineMaterial } from "three/examples/jsm/lines/LineMaterial.js";
import { LineSegments2 } from "three/examples/jsm/lines/LineSegments2.js";
import { LineSegmentsGeometry } from "three/examples/jsm/lines/LineSegmentsGeometry.js";
import { band, type BandStyle } from "./bands";
import { ABYSS, GAP, buildMassing, type Mass, type Massing } from "./massing";
import type { StepView, WorkbenchModel } from "./model";
import { middle, routes } from "./routes";

// The program's space. Jumps of execution — back to a loop's start, to another floor, into
// a call — are blue bands that leave a cell, rise just clear of the roofs and come down on
// the other cell. Temporal relations are vermilion bands that rise above the whole
// structure and come down on the cell whose value they settled: solid when settled,
// broken into pieces when left open, fractured for a paradox, with a ring where a cycle
// closed on itself. A plain step to the next cell is a small chevron on the roofs.
// Close up the roofs carry their sentences; from afar, strokes and the structures' names.

export type View = "axonometric" | "plan" | "section";
export type Pick = { plane: string; x: number; y: number };

const TIME: BandStyle = { width: 0.42, thick: 0.085, top: 0xdf634e, side: 0x7d3226, head: true };
const MOVE: BandStyle = { width: 0.11, thick: 0.03, top: 0x4c6aa6, side: 0x263a66, head: true };
const STEP: BandStyle = { width: 0.08, thick: 0.015, top: 0x5f7fbc, side: 0x263a66, head: true };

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

  private draw() {
    for (const o of this.routes.children) (o as THREE.Mesh).geometry?.dispose();
    this.routes.clear();
    for (const l of this.labels.filter((l) => l.el.classList.contains("count"))) l.el.remove();
    this.labels = this.labels.filter((l) => !l.el.classList.contains("count"));
    const model = this.model, massing = this.massing;
    if (!model || !massing) return;
    const masses = massing.masses;
    const filled = new Set([...massing.occupied]);
    // Floors sliced away are not obstacles.
    for (const m of masses.values()) if (!m.solid.visible) m.plane.cells.forEach((row, y) => row.forEach((_, x) => filled.delete(`${m.origin.x + x},${m.origin.y + m.plane.z},${m.origin.z + y}`)));
    const lattice = (s: StepView) => {
      const m = masses.get(s.plane)!;
      return new THREE.Vector3(m.origin.x + s.x, m.origin.y + (m.plane.kind === "floor" ? m.plane.z : 0), m.origin.z + s.y);
    };
    const live = (plane: string) => masses.get(plane)?.solid.visible ?? false;
    for (const r of routes({ model, step: this.step, lattice, filled, live })) {
      const style = r.style === "time" ? TIME : r.style === "move" ? MOVE : STEP;
      this.add(r.points, { ...style, head: r.head, ...(r.face ? { face: r.face } : {}) }, r.ghost);
      if (r.thread && r.thread.n > 1 && r.part !== "ring" && r.part !== "near" && (r.part !== "dash" || r.head)) {
        const el = Object.assign(document.createElement("div"), { className: "y3-label count", textContent: `×${r.thread.n}` });
        this.layer.appendChild(el);
        this.labels.push({ el, at: middle(r.points) });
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
