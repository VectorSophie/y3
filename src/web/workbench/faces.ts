import * as THREE from "three";
import type { PlaneView, StepView } from "./model";
import { draw, typeset, type Typeset } from "./typeset";
import { ensure, MONO, UI } from "../fonts/fonts";
import { breakLines } from "./pack";

// The faces of a structure's cubes as bounded typographic surfaces. Each cube carries
// what its cell does, as mathematics, on the faces the default view sees: the roof, the
// south side (A) and the east side (B). How much is said depends on how large a cube is
// on screen (semantic zoom):
//   0  nothing (the structures' names are drawn as labels)
//   1  roof: a glyph                          Δ⁻
//   2  roof: the compact form                 Δ⁻x
//   3  roof: the statement; A: this run's values; B: where and when
//   4  roof: the sentence as written; A: the statement and this run's values; B: as at 3
// "This run" is the cell's latest execution at or before the playhead. Text is set inside
// a 13% margin, centred, never shrunk below legibility (a shorter form is chosen instead),
// and clipped to its face.

export const LEVELS = [26, 60, 120, 240]; // pixels per lattice unit at which each level begins
const PAD = 0.13;
const MAX = { glyph: 0.36, compact: 0.22, expanded: 0.15, sentence: 0.125, side: 0.13 }; // em, in face widths
const MIN_PX = 7.5; // the smallest em, in screen pixels, a face may use
const INK = { roof: "#c9d8f7", quiet: "#6d82b8", side: "#9fb3e0", value: "#e8efff", time: "#ff7a5c", where: "#7189c4" };

type Block = { readonly t: Typeset; readonly ink: string } | { readonly lines: readonly string[]; readonly w: number; readonly ink: string };
type Face = "roof" | "a" | "b";

let pen: CanvasRenderingContext2D | null = null;
const measurer = () => (pen ??= document.createElement("canvas").getContext("2d") as CanvasRenderingContext2D);
export const koreanEm = (s: string) => {
  const c = measurer();
  c.font = `500 100px ${UI}`;
  return c.measureText(s).width / 100;
};
const monoEm = (s: string) => {
  const c = measurer();
  c.font = `400 100px ${MONO}`;
  return c.measureText(s).width / 100;
};
const runs = (tex: string) => [...tex.matchAll(/\\text\{([^{}]*)\}/gu)].map((m) => m[1]).join("");
const temporal = (tex: string) => /[αβεπ]|\\alpha|\\beta|overset\{!\}/u.test(tex);

export class Faces {
  readonly object = new THREE.Group();
  private readonly canvases: Record<Face, HTMLCanvasElement>;
  private readonly textures: Record<Face, THREE.CanvasTexture>;
  private readonly visits = new Map<string, number[]>(); // "x,y" → steps that ran it
  private level = -1;
  private tile = 0;
  private ppu = 0;
  private step = 0;
  private shown = new Map<string, number>(); // "x,y" → the step its sides show
  private full = 0; // full repaints begun: an older one's result is dropped

  constructor(
    private readonly plane: PlaneView,
    private readonly floor: number,
    box: (x: number, y: number) => THREE.Box3,
    private readonly steps: readonly StepView[],
    private readonly ran: ReadonlySet<string>,
  ) {
    for (const s of steps) if (s.plane === plane.key) {
      const k = `${s.x},${s.y}`;
      if (!this.visits.has(k)) this.visits.set(k, []);
      this.visits.get(k)!.push(s.step);
    }
    const make = () => document.createElement("canvas");
    this.canvases = { roof: make(), a: make(), b: make() };
    this.textures = { roof: this.texture(this.canvases.roof), a: this.texture(this.canvases.a), b: this.texture(this.canvases.b) };
    const quads: Record<Face, number[][]> = { roof: [], a: [], b: [] };
    const e = 0.002;
    plane.cells.forEach((row, y) =>
      row.forEach((c, x) => {
        if (c.text === null) return;
        const b = box(x, y);
        const [x0, y0, z0, x1, y1, z1] = [b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z];
        // Corners top-left, top-right, bottom-left, bottom-right as the face is read.
        quads.roof.push([x, y, x0, y1 + e, z0, x1, y1 + e, z0, x0, y1 + e, z1, x1, y1 + e, z1]);
        quads.a.push([x, y, x0, y1, z1 + e, x1, y1, z1 + e, x0, y0, z1 + e, x1, y0, z1 + e]);
        quads.b.push([x, y, x1 + e, y1, z1, x1 + e, y1, z0, x1 + e, y0, z1, x1 + e, y0, z0]);
      }),
    );
    for (const face of ["roof", "a", "b"] as const) {
      const pos: number[] = [], uv: number[] = [], index: number[] = [];
      for (const [x, y, ...p] of quads[face]) {
        const n = pos.length / 3;
        pos.push(...p);
        const [u0, u1, v0, v1] = [x! / plane.width, (x! + 1) / plane.width, 1 - y! / plane.height, 1 - (y! + 1) / plane.height];
        uv.push(u0, v0, u1, v0, u0, v1, u1, v1);
        index.push(n, n + 2, n + 1, n + 1, n + 2, n + 3);
      }
      const g = new THREE.BufferGeometry().setAttribute("position", new THREE.Float32BufferAttribute(pos, 3)).setAttribute("uv", new THREE.Float32BufferAttribute(uv, 2));
      g.setIndex(index);
      const mesh = new THREE.Mesh(g, new THREE.MeshBasicMaterial({ map: this.textures[face], transparent: true, depthWrite: false, polygonOffset: true, polygonOffsetFactor: -1 }));
      mesh.renderOrder = 1;
      this.object.add(mesh);
    }
  }

  private texture(c: HTMLCanvasElement) {
    const t = new THREE.CanvasTexture(c);
    t.colorSpace = THREE.SRGBColorSpace;
    t.anisotropy = 8;
    t.generateMipmaps = true;
    t.minFilter = THREE.LinearMipmapLinearFilter;
    return t;
  }

  // The level for a scale, with hysteresis so it does not flicker at a boundary.
  static levelFor(ppu: number, current: number): number {
    let level = 0;
    for (const [i, at] of LEVELS.entries()) if (ppu >= at * (i + 1 <= current ? 0.86 : 1)) level = i + 1;
    return level;
  }

  setScale(ppu: number): void {
    const level = Faces.levelFor(ppu, this.level);
    this.ppu = ppu;
    if (level === this.level) return;
    this.level = level;
    void this.paintAll();
  }

  setStep(step: number): void {
    this.step = step;
    if (this.level < 3) return;
    const changed = [...this.visits.keys()].filter((k) => this.instance(k) !== (this.shown.get(k) ?? 0));
    if (changed.length) void this.paint(changed, ["a"]);
  }

  private instance(k: string): number {
    const v = this.visits.get(k);
    if (!v) return 0;
    let found = 0;
    for (const s of v) if (s <= this.step) found = s;
    return found;
  }

  private cellKeys() {
    const out: string[] = [];
    this.plane.cells.forEach((row, y) => row.forEach((c, x) => c.text !== null && out.push(`${x},${y}`)));
    return out;
  }

  private async paintAll() {
    const tileFor = [0, 64, 128, 192, 256][this.level]!;
    this.tile = Math.max(16, Math.min(tileFor, Math.floor(4096 / Math.max(this.plane.width, this.plane.height))));
    for (const face of ["roof", "a", "b"] as const) {
      const c = this.canvases[face];
      c.width = this.plane.width * this.tile;
      c.height = this.plane.height * this.tile;
    }
    // A resized canvas needs a new texture upload of its new size.
    for (const face of ["roof", "a", "b"] as const) this.textures[face].dispose();
    await this.paint(this.cellKeys(), ["roof", "a", "b"], true);
  }

  // What each face of a cell says at the current level.
  private content(k: string, face: Face): { tex: string[]; sentence?: string; max: number; ink: string[] } | null {
    const [x, y] = k.split(",").map(Number) as [number, number];
    const cell = this.plane.cells[y]![x]!;
    const math = cell.math;
    const on = this.ran.has(k);
    const level = this.level;
    if (level === 0) return null;
    if (face === "roof") {
      if (!math) return level >= 2 ? { tex: [], sentence: cell.text!, max: MAX.sentence, ink: [on ? INK.roof : INK.quiet] } : null;
      if (level === 4) return { tex: [], sentence: cell.text!, max: MAX.sentence, ink: [on ? INK.roof : INK.quiet] };
      const tex = level === 1 ? math.glyph : level === 2 ? math.compact : math.expanded;
      return { tex: [tex], max: level === 1 ? MAX.glyph : level === 2 ? MAX.compact : MAX.expanded, ink: [temporal(tex) ? INK.time : on ? INK.roof : INK.quiet] };
    }
    if (level < 3) return null;
    if (face === "b") {
      const s = this.instance(k);
      const where = `p = (${x}, ${y}, ${this.floor})`;
      const when = s ? `k = ${s}` : "k = \\varnothing";
      const loops = this.plane.anchors.find((a) => a.x === x && a.y === y)?.iterations;
      const lines = [where, when, ...(loops ? [`i_{\\max} = ${loops}`] : [])];
      return { tex: lines, max: MAX.side, ink: lines.map(() => INK.where) };
    }
    const s = this.instance(k);
    const values = s ? (this.steps[s - 1]?.math ?? []).slice(0, 3) : [];
    const lines = [...(level === 4 && math ? [math.expanded] : []), ...values];
    if (!lines.length) return null;
    return { tex: lines, max: MAX.side, ink: lines.map((l, i) => (temporal(l) ? INK.time : level === 4 && math && i === 0 ? INK.side : INK.value)) };
  }

  private async paint(keys: readonly string[], faces: readonly Face[], full = false) {
    const version = full ? ++this.full : this.full;
    const jobs = keys.flatMap((k) => faces.map((face) => ({ k, face, c: this.content(k, face) })));
    const korean = jobs.map((j) => (j.c ? j.c.tex.map(runs).join("") + (j.c.sentence ?? "") : "")).join("");
    await ensure(korean);
    const sets = await Promise.all(jobs.map((j) => Promise.all((j.c?.tex ?? []).map((t) => typeset(t, koreanEm).catch(() => null)))));
    if (version !== this.full) return; // a newer full paint is under way
    const T = this.tile;
    const touched = new Set<Face>();
    jobs.forEach((j, i) => {
      const [x, y] = j.k.split(",").map(Number) as [number, number];
      const ctx = this.canvases[j.face].getContext("2d") as CanvasRenderingContext2D;
      ctx.clearRect(x * T, y * T, T, T);
      touched.add(j.face);
      if (j.face === "a") this.shown.set(j.k, this.instance(j.k));
      if (!j.c) return;
      const blocks: Block[] = j.c.sentence !== undefined ? [] : sets[i]!.flatMap((t, n) => (t ? [{ t, ink: j.c!.ink[n]! }] : []));
      if (j.c.sentence !== undefined) {
        // The sentence, wrapped to the face at its size, in the source's face.
        const em = j.c.max;
        const lines = breakLines(j.c.sentence, (1 - 2 * PAD) / em, monoEm);
        if (lines.length > 5) return;
        blocks.push({ lines, w: Math.max(...lines.map(monoEm)), ink: j.c.ink[0]! });
      }
      // One size for every face of a kind: a block may shrink a little to fit, then a
      // shorter form or fewer lines are used instead.
      const least = Math.max((MIN_PX / Math.max(1, this.ppu)) * T, j.c.max * T * 0.7);
      if (!inscribe(ctx, x * T, y * T, T, blocks, j.c.max, least) && j.face === "roof" && j.c.tex.length && this.level > 1) {
        const math = this.plane.cells[y]![x]!.math!;
        void typeset(this.level === 3 ? math.compact : math.glyph, koreanEm).then((t) => inscribe(ctx, x * T, y * T, T, [{ t, ink: j.c!.ink[0]! }], this.level === 3 ? MAX.compact : MAX.glyph, 0) && (this.textures.roof.needsUpdate = true));
      }
    });
    for (const f of touched) this.textures[f].needsUpdate = true;
  }
}

// Sets blocks one above another, centred in a tile, at one size: the largest that fits
// within `max` (em per face width); nothing if that is smaller than `min` (tile px per
// em), so a face says less rather than something unreadable.
function inscribe(ctx: CanvasRenderingContext2D, x0: number, y0: number, T: number, blocks: readonly Block[], max: number, min: number): boolean {
  if (!blocks.length) return false;
  const lead = 0.38, line = 1.32;
  const w = (b: Block) => ("t" in b ? b.t.w : b.w);
  const h = (b: Block) => ("t" in b ? b.t.h : b.lines.length * line);
  const inner = T * (1 - 2 * PAD);
  // Drop trailing blocks until the rest fit legibly.
  let use = [...blocks];
  let size = 0;
  for (; use.length; use = use.slice(0, -1)) {
    const height = use.reduce((s, b) => s + h(b), 0) + lead * (use.length - 1);
    size = Math.min(max * T, inner / Math.max(...use.map(w)), inner / height);
    if (size >= min) break;
  }
  if (!use.length) return false;
  const height = use.reduce((s, b) => s + h(b), 0) + lead * (use.length - 1);
  ctx.save();
  ctx.beginPath();
  ctx.rect(x0, y0, T, T);
  ctx.clip();
  let y = y0 + (T - height * size) / 2;
  for (const b of use) {
    const x = x0 + (T - w(b) * size) / 2;
    ctx.fillStyle = b.ink;
    if ("t" in b) draw(ctx, b.t, x, y, size, UI);
    else {
      ctx.font = `400 ${size}px ${MONO}`;
      ctx.textBaseline = "alphabetic";
      b.lines.forEach((l, i) => ctx.fillText(l, x0 + (T - (ctx.measureText(l).width)) / 2, y + (i * line + 0.98) * size));
    }
    y += (h(b) + lead) * size;
  }
  ctx.restore();
  return true;
}
