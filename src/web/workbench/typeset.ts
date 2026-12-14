import { mathjax } from "@mathjax/src/js/mathjax.js";
import { TeX } from "@mathjax/src/js/input/tex.js";
import { SVG } from "@mathjax/src/js/output/svg.js";
import { liteAdaptor } from "@mathjax/src/js/adaptors/liteAdaptor.js";
import { RegisterHTMLHandler } from "@mathjax/src/js/handlers/html.js";
import "@mathjax/src/js/input/tex/base/BaseConfiguration.js";
import "@mathjax/src/js/input/tex/ams/AmsConfiguration.js";
import "@mathjax/src/js/input/tex/html/HtmlConfiguration.js";
import { MathJaxStix2Font } from "@mathjax/mathjax-stix2-font/js/svg.js";

// Mathematics typeset once, into a display list any surface can draw: STIX Two glyph
// outlines as SVG path data, rules as rectangles, and Korean runs as text in the
// interface's Korean face (MathJax has no Hangul; it lays out a box of the measured
// width, and the run is drawn there). Units are em, y down, origin at the top left;
// `ascent` is the baseline's distance from the top. A canvas, an SVG, or a native
// renderer draws the same list.

type M = readonly [number, number, number, number, number, number]; // a b c d e f
export type Op = { readonly k: "path"; readonly d: string; readonly m: M } | { readonly k: "rect"; readonly x: number; readonly y: number; readonly w: number; readonly h: number; readonly m: M } | { readonly k: "text"; readonly s: string; readonly m: M };
export type Typeset = { readonly w: number; readonly h: number; readonly ascent: number; readonly ops: readonly Op[] };

// Font ranges load on demand, from the bundle.
const ranges = import.meta.glob("/node_modules/@mathjax/mathjax-stix2-font/mjs/svg/dynamic/*.js");
mathjax.asyncLoad = (name: string) => {
  const load = ranges[`/node_modules/@mathjax/mathjax-stix2-font/mjs/svg/dynamic/${name.split("/").pop()!.replace(/(\.js)?$/u, ".js")}`];
  return load ? load() : Promise.reject(new Error(`no font range ${name}`));
};

const adaptor = liteAdaptor();
RegisterHTMLHandler(adaptor);
const doc = mathjax.document("", {
  InputJax: new TeX({ packages: ["base", "ams", "html"] }),
  OutputJax: new SVG({ fontData: MathJaxStix2Font, fontCache: "none", linebreaks: { inline: false } }),
});

const HANGUL = /[ᄀ-ᇿ㄰-㆏가-힣]/u;
const mul = (a: M, b: M): M => [a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1], a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3], a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5]];
const parse = (t: string | null): M => {
  let m: M = [1, 0, 0, 1, 0, 0];
  for (const [, f, args] of (t ?? "").matchAll(/(\w+)\(([^)]*)\)/gu)) {
    const n = args!.split(/[\s,]+/u).filter(Boolean).map(Number);
    if (f === "translate") m = mul(m, [1, 0, 0, 1, n[0] ?? 0, n[1] ?? 0]);
    if (f === "scale") m = mul(m, [n[0]!, 0, 0, n[1] ?? n[0]!, 0, 0]);
    if (f === "matrix") m = mul(m, n as unknown as M);
  }
  return m;
};

const cache = new Map<string, Promise<Typeset>>();

// `measure` gives a Korean run's advance in em, in the face it will be drawn in.
export function typeset(tex: string, measure: (s: string) => number): Promise<Typeset> {
  const key = tex;
  let hit = cache.get(key);
  if (!hit) cache.set(key, (hit = render(tex, measure)));
  return hit;
}

async function render(tex: string, measure: (s: string) => number): Promise<Typeset> {
  const runs: string[] = [];
  // \text{…} with Hangul becomes a box of the run's width and the face's height.
  const source = tex.replace(/\\text\{([^{}]*)\}/gu, (all, s: string) => {
    if (!HANGUL.test(s)) return all;
    runs.push(s);
    return `\\class{yk${runs.length - 1}}{\\rule[-0.16em]{${measure(s).toFixed(3)}em}{1.06em}}`;
  });
  const node = await mathjax.handleRetriesFor(() => doc.convert(source, { display: false }));
  const svg = adaptor.firstChild(node) as never;
  const [vx, vy, vw, vh] = (adaptor.getAttribute(svg, "viewBox") ?? "0 0 0 0").split(/\s+/u).map(Number) as [number, number, number, number];
  const ops: Op[] = [];
  // The root maps MathJax units (1000 an em, y up) to em with y down from the top left.
  const root: M = [1 / 1000, 0, 0, 1 / 1000, -vx / 1000, -vy / 1000];
  const walk = (n: never, m: M) => {
    if (adaptor.kind(n) === "#text") return;
    const kind = adaptor.kind(n);
    const here = mul(m, parse(adaptor.getAttribute(n, "transform")));
    const cls = /yk(\d+)/u.exec(adaptor.getAttribute(n, "class") ?? "")?.[1];
    if (cls !== undefined) {
      // The box sits on the baseline at the group's origin; the run is drawn there, its
      // glyphs 1000 units (an em) tall, upright (undoing the root's flip).
      ops.push({ k: "text", s: runs[Number(cls)]!, m: mul(here, [1000, 0, 0, -1000, 0, 0]) });
      return;
    }
    if (kind === "path") ops.push({ k: "path", d: adaptor.getAttribute(n, "d") ?? "", m: here });
    if (kind === "rect") {
      const v = (a: string) => Number(adaptor.getAttribute(n, a) ?? 0);
      ops.push({ k: "rect", x: v("x"), y: v("y"), w: v("width"), h: v("height"), m: here });
    }
    for (const c of adaptor.childNodes(n) as never[]) walk(c, here);
  };
  for (const c of adaptor.childNodes(svg) as never[]) walk(c, root);
  return { w: vw / 1000, h: vh / 1000, ascent: -vy / 1000, ops };
}

// Draws a display list at (x, y) (its top left) in `size` px per em.
export function draw(ctx: CanvasRenderingContext2D, t: Typeset, x: number, y: number, size: number, korean: string) {
  for (const op of t.ops) {
    const [a, b, c, d, e, f] = op.m;
    ctx.save();
    ctx.transform(size, 0, 0, size, x, y);
    ctx.transform(a, b, c, d, e, f);
    if (op.k === "path") ctx.fill(new Path2D(op.d));
    else if (op.k === "rect") ctx.fillRect(op.x, op.y, op.w, op.h);
    else {
      // One em is 1000 units here; draw at 100px and scale, for the font's hinting.
      ctx.scale(0.01, 0.01);
      ctx.font = `500 100px ${korean}`;
      ctx.textBaseline = "alphabetic";
      ctx.fillText(op.s, 0, 0);
    }
    ctx.restore();
  }
}
