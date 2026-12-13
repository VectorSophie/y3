import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { EffectComposer } from "three/examples/jsm/postprocessing/EffectComposer.js";
import { RenderPass } from "three/examples/jsm/postprocessing/RenderPass.js";
import { OutputPass } from "three/examples/jsm/postprocessing/OutputPass.js";
import { buildArchitecture, caption, INK, type Composition, type Placed } from "./architecture";
import type { ThreadView, WorkbenchModel } from "./model";
const VERMILION = 0xff4b2b;

// The workbench's space: the program as a compact layered object; the current step as a
// cursor; the run's temporal relations as traces that leave their cells by ports on the
// front face of the stack and travel along it, like vias in a chip, so no layer hides them.

export type View = "axonometric" | "plan" | "elevation";
export type Pick = { plane: string; x: number; y: number };

export class WorkbenchScene {
  readonly renderer: THREE.WebGLRenderer;
  private readonly site = new THREE.Scene();
  private readonly paper = new THREE.Scene(); // drawn last: the entered plane's sentences, over the body
  private readonly camera = new THREE.OrthographicCamera(-1, 1, 1, -1, -500, 500);
  private readonly controls: OrbitControls;
  private readonly composer: EffectComposer;
  private architecture: ReturnType<typeof buildArchitecture> | null = null;
  private placed = new Map<string, Placed>();
  private targets = new Map<string, THREE.Vector3>();
  private readonly threads = new THREE.Group();
  private readonly cursor: THREE.LineLoop;
  private readonly hover: THREE.LineLoop;
  private model: WorkbenchModel | null = null;
  private step = 0;
  private spread = 0;
  private composition: Composition = "stanza";
  private view: View = "axonometric";
  focused: string | null = null;
  private tween: { from: THREE.Vector3; to: THREE.Vector3; fromTarget: THREE.Vector3; target: THREE.Vector3; fromZoom: number; zoom: number; start: number } | null = null;
  private raf = 0;
  frameTimes: number[] = [];
  onPick: ((pick: Pick) => void) | null = null;
  onCell: ((pick: Pick, rect: DOMRect) => void) | null = null;
  onFocus: ((plane: string | null) => void) | null = null;

  constructor(private readonly host: HTMLElement) {
    this.renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    host.appendChild(this.renderer.domElement);
    this.site.background = new THREE.Color(0x070708);

    this.controls = new OrbitControls(this.camera, this.renderer.domElement);
    this.controls.enableDamping = true;
    this.controls.dampingFactor = 0.12;
    this.controls.screenSpacePanning = true;

    this.site.add(this.threads);
    // A unit square on the xz plane; scaled to whichever tile it marks.
    const loop = (color: number, opacity: number) =>
      new THREE.LineLoop(
        new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(0, 0, 0), new THREE.Vector3(1, 0, 0), new THREE.Vector3(1, 0, 1), new THREE.Vector3(0, 0, 1)]),
        new THREE.LineBasicMaterial({ color, transparent: true, opacity, toneMapped: false, depthTest: false }),
      );
    this.cursor = loop(VERMILION, 1);
    this.cursor.renderOrder = 5;
    this.hover = loop(INK, 0.7);
    this.hover.visible = false;
    this.site.add(this.cursor, this.hover);

    this.composer = new EffectComposer(this.renderer);
    this.composer.addPass(new RenderPass(this.site, this.camera));
    const notes = new RenderPass(this.paper, this.camera);
    notes.clear = false;
    this.composer.addPass(notes);
    this.composer.addPass(new OutputPass());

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
    this.composer.setSize(w, h);
    const aspect = w / h;
    this.camera.left = -aspect * 10;
    this.camera.right = aspect * 10;
    this.camera.top = 10;
    this.camera.bottom = -10;
    this.camera.updateProjectionMatrix();
  }

  setModel(model: WorkbenchModel): void {
    const first = this.model === null;
    this.model = model;
    this.rebuild();
    if (first) this.frameAll(true);
  }

  setComposition(c: Composition): void {
    if (c === this.composition) return;
    this.composition = c;
    this.rebuild();
    this.frameAll();
  }

  // Compact (0) … exploded (1), continuously.
  setSpread(spread: number): void {
    this.spread = spread;
    this.arrange(false);
  }

  private rebuild() {
    const model = this.model;
    if (!model) return;
    if (this.architecture) this.site.remove(this.architecture.root);
    this.architecture = buildArchitecture(model, this.composition);
    this.placed = this.architecture.placed;
    if (this.focused && !this.placed.has(this.focused)) this.focused = null;
    this.site.add(this.architecture.root);
    this.arrange(true);
    this.lay();
  }

  // New targets for every layer; `instant` puts them there, otherwise tick() moves them.
  private arrange(instant: boolean) {
    if (!this.architecture) return;
    this.targets = this.architecture.arrange(this.spread, this.focused);
    for (const [key, p] of this.placed) {
      const fade = this.focused && key !== this.focused ? 0.28 : 1;
      p.group.traverse((o) => {
        const m = (o as THREE.Mesh).material as THREE.Material | undefined;
        if (!m || !("opacity" in m)) return;
        m.userData.base ??= m.opacity;
        m.userData.transparent ??= m.transparent;
        m.opacity = m.userData.base * fade;
        m.transparent = m.userData.transparent || fade < 1;
      });
      if (instant) this.moveTo(p, this.targets.get(key) ?? p.origin);
    }
    if (instant) this.drawMoving();
  }

  private moveTo(p: Placed, v: THREE.Vector3) {
    p.origin.copy(v);
    p.group.position.copy(v);
    p.sheet.position.copy(v);
  }

  private drawMoving() {
    this.setStep(this.step);
  }

  setStep(step: number): void {
    this.step = step;
    this.drawThreads(step);
    const s = this.model?.steps[step - 1];
    const p = s ? this.placed.get(s.plane) : undefined;
    const r = s && p ? p.rect(s.x, s.y) : null;
    this.cursor.visible = !!r;
    if (p && r) this.mark(this.cursor, p, r);
  }

  private mark(loop: THREE.LineLoop, p: Placed, r: { x: number; z: number; w: number; d: number }) {
    loop.position.copy(p.origin).add(new THREE.Vector3(r.x, 0.012, r.z));
    loop.scale.set(r.w, 1, r.d);
  }

  // Each relation the run recorded, once its later step has happened, as a trace: from
  // the stating cell straight to the front edge of its layer (a port), along the front of
  // the stack (a riser), and into the cell whose value it determined. Relations settled
  // by one constraint share a riser. Kinds stay distinct: solid when settled; dashed
  // when left open; broken across the riser for a paradox; a ring at the port for a
  // cycle the runtime judged self-caused.
  private drawThreads(step: number) {
    this.threads.clear();
    const model = this.model, arch = this.architecture;
    if (!model || !arch) return;
    let front = -Infinity;
    for (const p of this.placed.values()) front = Math.max(front, p.origin.z + p.size.y);
    const lanes = new Map<string, number>();
    const laneOf = (t: ThreadView) => {
      const key = t.kind === "mutual" ? `g${t.group}` : `${t.from}>${t.to}`;
      if (!lanes.has(key)) lanes.set(key, lanes.size);
      return lanes.get(key) as number;
    };
    const mats = new Map<string, THREE.LineBasicMaterial>();
    const material = (dash: boolean, opacity: number) => {
      const key = `${dash}${opacity}`;
      if (!mats.has(key)) mats.set(key, dash ? new THREE.LineDashedMaterial({ color: VERMILION, dashSize: 0.07, gapSize: 0.06, toneMapped: false, transparent: true, opacity }) : new THREE.LineBasicMaterial({ color: VERMILION, toneMapped: false, transparent: true, opacity }));
      return mats.get(key) as THREE.LineBasicMaterial;
    };
    // Relations that join the same two cells the same way (one per activation, say) are
    // one trace, with their count.
    const routes = new Map<string, { t: ThreadView; n: number }>();
    for (const t of model.threads) {
      const from = model.steps[t.from - 1], to = model.steps[t.to - 1];
      if (!from || !to || step < t.from) continue;
      const key = `${from.plane}:${from.x},${from.y}>${to.plane}:${to.x},${to.y}:${t.kind}:${t.settled}`;
      const r = routes.get(key);
      if (r) r.n += 1;
      else routes.set(key, { t, n: 1 });
    }
    for (const { t, n } of routes.values()) {
      const from = model.steps[t.from - 1]!, to = model.steps[t.to - 1]!;
      const touches = !this.focused || from.plane === this.focused || to.plane === this.focused;
      const a = arch.cellAt(from).setY(0), b = arch.cellAt(to).setY(0);
      const pa = this.placed.get(from.plane), pb = this.placed.get(to.plane);
      if (!pa || !pb) continue;
      a.y = pa.origin.y + 0.014;
      b.y = pb.origin.y + 0.014;
      const z = front + 0.1 + laneOf(t) * 0.05;
      const path = [a, new THREE.Vector3(a.x, a.y, z), new THREE.Vector3(a.x, b.y, z), new THREE.Vector3(b.x, b.y, z), b];
      const segments = t.kind === "paradox" ? broken(path) : [path];
      for (const pts of segments) {
        const line = new THREE.Line(new THREE.BufferGeometry().setFromPoints(pts), material(!t.settled && t.kind !== "paradox", touches ? 1 : 0.25));
        line.computeLineDistances();
        line.renderOrder = 4;
        this.threads.add(line);
      }
      // Ports: where the trace leaves and enters a layer.
      for (const [p, q] of [[a, pa], [b, pb]] as const) {
        const port = new THREE.Mesh(new THREE.PlaneGeometry(0.07, 0.07), new THREE.MeshBasicMaterial({ color: VERMILION, toneMapped: false, side: THREE.DoubleSide, transparent: true, opacity: touches ? 1 : 0.25 }));
        port.rotation.x = -Math.PI / 2;
        port.position.set(p.x, p.y, q.origin.z + q.size.y);
        this.threads.add(port);
      }
      if (n > 1) {
        const count = caption(`×${n}`, 0.13, 0.9, "255,75,43");
        count.position.set(a.x + 0.05, (a.y + b.y) / 2, z);
        this.threads.add(count);
      }
      if (t.kind === "self") {
        const ring = new THREE.LineLoop(new THREE.BufferGeometry().setFromPoints(Array.from({ length: 24 }, (_, k) => new THREE.Vector3(Math.cos((k / 24) * Math.PI * 2) * 0.09, 0, Math.sin((k / 24) * Math.PI * 2) * 0.09))), material(false, touches ? 1 : 0.25));
        ring.position.set(a.x, a.y, z);
        this.threads.add(ring);
      }
    }
  }

  setView(view: View, instant = false): void {
    this.view = view;
    if (this.focused) this.focus(this.focused, instant);
    else this.frameAll(instant);
  }

  private direction(view: View) {
    return view === "plan" ? new THREE.Vector3(0, 1, 0.0015) : view === "elevation" ? new THREE.Vector3(0, 0.04, 1) : new THREE.Vector3(1, 0.95, 1.15);
  }

  private bounds(): THREE.Box3 {
    const box = new THREE.Box3();
    for (const [key, p] of this.placed) {
      const o = this.targets.get(key) ?? p.origin;
      box.expandByPoint(o);
      box.expandByPoint(o.clone().add(new THREE.Vector3(p.size.x, 0, p.size.y)));
    }
    if (box.isEmpty()) box.set(new THREE.Vector3(-5, 0, -5), new THREE.Vector3(5, 5, 5));
    return box;
  }

  private fly(box: THREE.Box3, view: View, instant: boolean, margin = 1.15) {
    const target = box.getCenter(new THREE.Vector3());
    const dir = this.direction(view).normalize();
    const to = target.clone().addScaledVector(dir, 120);
    const probe = new THREE.Object3D();
    probe.position.copy(to);
    probe.lookAt(target);
    probe.updateMatrixWorld();
    const inv = probe.matrixWorld.clone().invert();
    let w = 0, h = 0;
    const c = target.clone().applyMatrix4(inv);
    for (const x of [box.min.x, box.max.x]) for (const y of [box.min.y, box.max.y]) for (const z of [box.min.z, box.max.z]) {
      const p = new THREE.Vector3(x, y, z).applyMatrix4(inv);
      w = Math.max(w, Math.abs(p.x - c.x));
      h = Math.max(h, Math.abs(p.y - c.y));
    }
    const zoom = Math.min((this.camera.right - this.camera.left) / 2 / Math.max(0.5, w * margin), (this.camera.top - this.camera.bottom) / 2 / Math.max(0.5, h * margin));
    this.tween = { from: this.camera.position.clone(), to, fromTarget: this.controls.target.clone(), target, fromZoom: this.camera.zoom, zoom, start: instant ? -1e9 : performance.now() };
  }

  frameAll(instant = false) {
    this.fly(this.bounds(), this.view, instant);
  }

  // Entering a plane: the layers above it lift away, the rest dims, and the camera comes
  // down over it until its sentences can be read and edited where they stand.
  focus(plane: string | null, instant = false) {
    this.focused = plane;
    this.onFocus?.(plane);
    this.arrange(instant);
    this.lay();
    const p = plane ? this.placed.get(plane) : undefined;
    if (!p) return this.frameAll(instant);
    const o = this.targets.get(plane as string) ?? p.origin;
    const box = new THREE.Box3(o.clone().add(new THREE.Vector3(0, -0.05, -0.25)), o.clone().add(new THREE.Vector3(p.size.x, 0.05, p.size.y)));
    this.fly(box, this.view === "elevation" ? "axonometric" : this.view, instant, 1.08);
  }

  private lay() {
    this.paper.clear();
    const p = this.focused ? this.placed.get(this.focused) : undefined;
    if (p) this.paper.add(p.sheet);
  }

  // A cell's rectangle on screen, for an editor laid over it.
  cellRect(plane: string, x: number, y: number): DOMRect | null {
    const p = this.placed.get(plane), c = p?.rect(x, y);
    if (!p || !c) return null;
    const r = this.renderer.domElement.getBoundingClientRect();
    const xs: number[] = [], ys: number[] = [];
    for (const [dx, dz] of [[0, 0], [1, 0], [0, 1], [1, 1]] as const) {
      const v = p.origin.clone().add(new THREE.Vector3(c.x + dx * c.w, 0, c.z + dz * c.d)).project(this.camera);
      xs.push(r.left + ((v.x + 1) / 2) * r.width);
      ys.push(r.top + ((1 - v.y) / 2) * r.height);
    }
    return new DOMRect(Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys));
  }

  private hit(e: PointerEvent | MouseEvent): Pick | null {
    const r = this.renderer.domElement.getBoundingClientRect();
    const ndc = new THREE.Vector2(((e.clientX - r.left) / r.width) * 2 - 1, -((e.clientY - r.top) / r.height) * 2 + 1);
    const ray = new THREE.Raycaster();
    ray.setFromCamera(ndc, this.camera);
    // Once inside a plane, only that plane answers.
    const candidates = [...this.placed.values()].filter((p) => !this.focused || p.plane.key === this.focused);
    for (const found of ray.intersectObjects(candidates.map((p) => p.pick))) {
      const key = found.object.userData.plane as string;
      const p = this.placed.get(key) as Placed;
      const c = p.cell(found.point.clone().sub(p.origin));
      if (c) return { plane: key, ...c };
    }
    return null;
  }

  private bindPointer() {
    const el = this.renderer.domElement;
    let down: { x: number; y: number } | null = null;
    el.addEventListener("pointerdown", (e) => (down = { x: e.clientX, y: e.clientY }));
    el.addEventListener("pointerup", (e) => {
      if (!down || Math.hypot(e.clientX - down.x, e.clientY - down.y) > 4) return;
      const pick = this.hit(e);
      if (!pick) return;
      const rect = this.cellRect(pick.plane, pick.x, pick.y);
      if (this.focused === pick.plane && rect && this.onCell) this.onCell(pick, rect);
      else this.onPick?.(pick);
    });
    el.addEventListener("dblclick", (e) => {
      const before = this.focused;
      this.focused = null; // any plane may be entered from anywhere
      const pick = this.hit(e);
      this.focused = before;
      if (pick && pick.plane !== this.focused) this.focus(pick.plane);
    });
    el.addEventListener("pointermove", (e) => {
      const pick = this.hit(e);
      const p = pick ? this.placed.get(pick.plane) : undefined;
      const r = pick && p ? p.rect(pick.x, pick.y) : null;
      this.hover.visible = !!r;
      el.style.cursor = p ? (this.focused === pick?.plane ? "text" : "pointer") : "";
      if (p && r) this.mark(this.hover, p, r);
    });
  }

  private tick() {
    const tw = this.tween;
    if (tw) {
      const t = Math.min(1, (performance.now() - tw.start) / 700);
      const e = 1 - (1 - t) ** 3;
      this.camera.position.lerpVectors(tw.from, tw.to, e);
      this.controls.target.lerpVectors(tw.fromTarget, tw.target, e);
      this.camera.zoom = tw.fromZoom + (tw.zoom - tw.fromZoom) * e;
      this.camera.updateProjectionMatrix();
      if (t >= 1) this.tween = null;
    }
    // Layers glide to where `arrange` put them.
    let moving = false;
    for (const [key, p] of this.placed) {
      const to = this.targets.get(key);
      if (!to || p.origin.distanceToSquared(to) < 1e-7) continue;
      this.moveTo(p, p.origin.clone().lerp(to, 0.16));
      moving = true;
    }
    if (moving) this.drawMoving();
    this.controls.update();
    const t0 = performance.now();
    this.composer.render();
    this.frameTimes.push(performance.now() - t0);
    if (this.frameTimes.length > 120) this.frameTimes.shift();
  }

  // For the screenshot harness and debugging.
  get debug() {
    return { camera: this.camera, controls: this.controls, renderer: this.renderer, placed: this.placed };
  }
}

// A paradox: the trace is cut across the middle of its riser.
function broken(path: THREE.Vector3[]): THREE.Vector3[][] {
  const [a, b, c, d, e] = path as [THREE.Vector3, THREE.Vector3, THREE.Vector3, THREE.Vector3, THREE.Vector3];
  const mid = b.clone().lerp(c, 0.5), half = Math.max(0.06, b.distanceTo(c) * 0.12);
  const dir = c.clone().sub(b).normalize();
  if (b.distanceTo(c) < 0.2) {
    const m2 = c.clone().lerp(d, 0.5), dir2 = d.clone().sub(c).normalize();
    return [[a, b, c, m2.clone().addScaledVector(dir2, -0.08)], [m2.clone().addScaledVector(dir2, 0.08), d, e]];
  }
  return [[a, b, mid.clone().addScaledVector(dir, -half)], [mid.clone().addScaledVector(dir, half), c, d, e]];
}
