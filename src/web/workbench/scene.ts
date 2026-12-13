import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { EffectComposer } from "three/examples/jsm/postprocessing/EffectComposer.js";
import { RenderPass } from "three/examples/jsm/postprocessing/RenderPass.js";
import { OutputPass } from "three/examples/jsm/postprocessing/OutputPass.js";
import { buildArchitecture, CELL_D, CELL_W, INK, type Placed } from "./architecture";
const VERMILION = 0xff4b2b;
import type { StepView, WorkbenchModel } from "./model";

// The workbench's space: the program as buildings on a site; the current step as a
// cursor; the run's temporal relations as arcs between the cells they join.

export type View = "axonometric" | "plan" | "elevation";
export type Pick = { plane: string; x: number; y: number };

export class WorkbenchScene {
  readonly renderer: THREE.WebGLRenderer;
  private readonly site = new THREE.Scene();
  private readonly paper = new THREE.Scene(); // drawn last: the entered plane's sentences, over the body
  private readonly camera = new THREE.OrthographicCamera(-1, 1, 1, -1, -500, 500);
  private readonly controls: OrbitControls;
  private readonly composer: EffectComposer;
  private architecture: THREE.Group | null = null;
  private placed = new Map<string, Placed>();
  private readonly threads = new THREE.Group(); // temporal relations, as arcs between cells
  private readonly cursor: THREE.LineLoop;
  private readonly hover: THREE.LineLoop;
  private model: WorkbenchModel | null = null;
  private cellAt: ((s: StepView) => THREE.Vector3) | null = null;
  private step = 0;
  private spread = 1;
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
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.toneMappingExposure = 0.85;
    host.appendChild(this.renderer.domElement);
    this.site.background = new THREE.Color(0x070708);

    this.controls = new OrbitControls(this.camera, this.renderer.domElement);
    this.controls.enableDamping = true;
    this.controls.dampingFactor = 0.12;
    this.controls.screenSpacePanning = true;

    this.site.add(this.threads);
    const loop = (color: number, opacity: number) =>
      new THREE.LineLoop(
        new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(0.05, 0.02, 0.05), new THREE.Vector3(CELL_W - 0.05, 0.02, 0.05), new THREE.Vector3(CELL_W - 0.05, 0.02, CELL_D - 0.05), new THREE.Vector3(0.05, 0.02, CELL_D - 0.05)]),
        new THREE.LineBasicMaterial({ color, transparent: true, opacity, toneMapped: false }),
      );
    this.cursor = loop(VERMILION, 1);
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

  private rebuild() {
    const model = this.model;
    if (!model) return;
    if (this.architecture) this.site.remove(this.architecture);
    const built = buildArchitecture(model, this.spread);
    this.architecture = built.root;
    this.placed = built.placed;
    this.site.add(built.root);
    this.cellAt = built.cellAt;
    this.setStep(this.step);
    this.lay();
  }

  setStep(step: number): void {
    this.step = step;
    this.drawThreads(step);
    const s = this.model?.steps[step - 1];
    const p = s ? this.placed.get(s.plane) : undefined;
    this.cursor.visible = !!p;
    if (s && p) this.cursor.position.copy(p.origin).add(p.at(s.x, s.y));
  }

  // Each relation the run recorded, once its later step has happened: an arc from the
  // stating cell back to the cell whose value it determined. Unsettled ones are dashed.
  private drawThreads(step: number) {
    this.threads.clear();
    const model = this.model, at = this.cellAt;
    if (!model || !at) return;
    for (const t of model.threads) {
      const from = model.steps[t.from - 1], to = model.steps[t.to - 1];
      if (!from || !to || step < t.from) continue;
      const a = at(from).add(new THREE.Vector3(0, 0.05, 0)), b = at(to).add(new THREE.Vector3(0, 0.05, 0));
      const mid = a.clone().lerp(b, 0.5).add(new THREE.Vector3(0, 0.2 + a.distanceTo(b) * 0.12, 0));
      const pts = new THREE.QuadraticBezierCurve3(a, mid, b).getPoints(48);
      const mat = t.settled && t.kind !== "paradox"
        ? new THREE.LineBasicMaterial({ color: VERMILION, toneMapped: false })
        : new THREE.LineDashedMaterial({ color: VERMILION, dashSize: 0.08, gapSize: 0.08, toneMapped: false });
      const line = new THREE.Line(new THREE.BufferGeometry().setFromPoints(pts), mat);
      line.computeLineDistances();
      this.threads.add(line);
    }
  }

  setExploded(exploded: boolean): void {
    const spread = exploded ? 1 : 0;
    if (spread === this.spread) return;
    this.spread = spread;
    this.rebuild();
  }

  setView(view: View, instant = false): void {
    this.view = view;
    if (this.focused) this.focus(this.focused, instant);
    else this.frameAll(instant);
  }

  private direction(view: View) {
    return view === "plan" ? new THREE.Vector3(0, 1, 0.0015) : view === "elevation" ? new THREE.Vector3(0, 0.12, 1) : new THREE.Vector3(1, 0.95, 1.15);
  }

  private bounds(): THREE.Box3 {
    const box = new THREE.Box3();
    for (const p of this.placed.values()) {
      box.expandByPoint(p.origin);
      box.expandByPoint(p.origin.clone().add(new THREE.Vector3(p.size.x, 0, p.size.y)));
    }
    if (box.isEmpty()) box.set(new THREE.Vector3(-5, 0, -5), new THREE.Vector3(5, 5, 5));
    return box;
  }

  private fly(box: THREE.Box3, view: View, instant: boolean, margin = 1.15) {
    const target = box.getCenter(new THREE.Vector3());
    const dir = this.direction(view).normalize();
    const to = target.clone().addScaledVector(dir, 120);
    // Zoom so the box's projected extent fits the view.
    const probe = new THREE.Object3D();
    probe.position.copy(to);
    probe.lookAt(target);
    probe.updateMatrixWorld();
    const inv = probe.matrixWorld.clone().invert();
    let w = 0, h = 0;
    for (const x of [box.min.x, box.max.x]) for (const y of [box.min.y, box.max.y]) for (const z of [box.min.z, box.max.z]) {
      const p = new THREE.Vector3(x, y, z).applyMatrix4(inv);
      const c = target.clone().applyMatrix4(inv);
      w = Math.max(w, Math.abs(p.x - c.x));
      h = Math.max(h, Math.abs(p.y - c.y));
    }
    const zoom = Math.min((this.camera.right - this.camera.left) / 2 / Math.max(0.5, w * margin), (this.camera.top - this.camera.bottom) / 2 / Math.max(0.5, h * margin));
    this.tween = { from: this.camera.position.clone(), to, fromTarget: this.controls.target.clone(), target, fromZoom: this.camera.zoom, zoom, start: instant ? -1e9 : performance.now() };
  }

  frameAll(instant = false) {
    this.fly(this.bounds(), this.view, instant);
  }

  // Entering a plane: the camera comes down over it until its sentences can be read and
  // edited where they stand.
  focus(plane: string | null, instant = false) {
    this.focused = plane;
    this.onFocus?.(plane);
    this.lay();
    const p = plane ? this.placed.get(plane) : undefined;
    if (!p) return this.frameAll(instant);
    const box = new THREE.Box3(p.origin.clone().add(new THREE.Vector3(0, -0.1, -0.3)), p.origin.clone().add(new THREE.Vector3(p.size.x, 0.1, p.size.y)));
    this.fly(box, this.view === "elevation" ? "axonometric" : this.view, instant, 1.08);
  }

  private lay() {
    this.paper.clear();
    const p = this.focused ? this.placed.get(this.focused) : undefined;
    if (p) this.paper.add(p.sheet);
  }

  // A cell's rectangle on screen, for an editor laid over it.
  cellRect(plane: string, x: number, y: number): DOMRect | null {
    const p = this.placed.get(plane);
    if (!p) return null;
    const r = this.renderer.domElement.getBoundingClientRect();
    const xs: number[] = [], ys: number[] = [];
    for (const [dx, dz] of [[0, 0], [1, 0], [0, 1], [1, 1]] as const) {
      const v = p.origin.clone().add(p.at(x, y)).add(new THREE.Vector3(dx * CELL_W, 0, dz * CELL_D)).project(this.camera);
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
    const found = ray.intersectObjects([...this.placed.values()].map((p) => p.pick))[0];
    if (!found) return null;
    const key = found.object.userData.plane as string;
    const p = this.placed.get(key) as Placed;
    const local = found.point.clone().sub(p.origin);
    const c = p.cell(local);
    return c ? { plane: key, ...c } : null;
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
      const pick = this.hit(e);
      if (pick && pick.plane !== this.focused) this.focus(pick.plane);
    });
    el.addEventListener("pointermove", (e) => {
      const pick = this.hit(e);
      const p = pick ? this.placed.get(pick.plane) : undefined;
      this.hover.visible = !!p;
      el.style.cursor = p ? (this.focused === pick?.plane ? "text" : "pointer") : "";
      if (pick && p) this.hover.position.copy(p.origin).add(p.at(pick.x, pick.y)).add(new THREE.Vector3(0, 0.01, 0));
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
    this.controls.update();
    const t0 = performance.now();
    this.composer.render();
    this.frameTimes.push(performance.now() - t0);
    if (this.frameTimes.length > 120) this.frameTimes.shift();
  }

  // For the screenshot harness and debugging.
  get debug() {
    return { camera: this.camera, controls: this.controls, renderer: this.renderer };
  }
}
