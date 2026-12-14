// The building in a webview canvas: the same projection, painting and picking as the
// native viewer (y3-space/src/main.rs), so the two hosts can be compared like for like.
const vscode = acquireVsCodeApi();
const cv = document.querySelector("canvas"), ctx = cv.getContext("2d"), bar = document.getElementById("s");
const GAP = 0.06;
let scene = { cubes: [], tris: [], colors: [] }, cam = { yaw: Math.atan2(1, 1.3), pitch: 0.5, zoom: 60, pan: [0, 0] }, centre = [0, 0, 0];
let selected = null, drag = null, bridgeMs = 0;
const paths = new Map();
const P = (d) => paths.get(d) ?? paths.set(d, new Path2D(d)).get(d);

function axes() {
  const d = [Math.cos(cam.pitch) * Math.sin(cam.yaw), Math.sin(cam.pitch), Math.cos(cam.pitch) * Math.cos(cam.yaw)];
  const r = norm([-d[2], 0, d[0]]).map((v) => -v);
  const f = d.map((v) => -v);
  const u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]];
  return [d, r, u];
}
const norm = (v) => { const l = Math.hypot(...v) || 1; return v.map((x) => x / l); };
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
function project(p, [d, r, u] = axes()) {
  const q = [p[0] - centre[0], p[1] - centre[1], p[2] - centre[2]];
  return [innerWidth / 2 + cam.pan[0] + dot(q, r) * cam.zoom, innerHeight / 2 + cam.pan[1] - dot(q, u) * cam.zoom, dot(q, d)];
}

function fit() {
  if (!scene.cubes.length) return;
  const pts = [];
  for (let i = 0; i < scene.tris.length; i += 3) pts.push(scene.tris.slice(i, i + 3));
  const lo = [1e9, 1e9, 1e9], hi = [-1e9, -1e9, -1e9];
  for (const c of scene.cubes) for (let k = 0; k < 8; k++) {
    const p = [c.at[0] + (k & 1), c.at[1] + (k >> 1 & 1), c.at[2] + (k >> 2 & 1)];
    pts.push(p);
    for (let i = 0; i < 3; i++) lo[i] = Math.min(lo[i], p[i]), hi[i] = Math.max(hi[i], p[i]);
  }
  centre = lo.map((v, i) => (v + hi[i]) / 2);
  cam.zoom = 1; cam.pan = [0, 0];
  const s = pts.map((p) => project(p));
  const [ax, bx, ay, by] = [Math.min(...s.map((p) => p[0])), Math.max(...s.map((p) => p[0])), Math.min(...s.map((p) => p[1])), Math.max(...s.map((p) => p[1]))];
  const z = Math.min(Math.max(Math.min((innerWidth - 80) / (bx - ax || 1), (innerHeight - 120) / (by - ay || 1)), 8), 240);
  cam.zoom = z;
  cam.pan = [-((ax + bx) / 2 - innerWidth / 2) * z, -((ay + by) / 2 - innerHeight / 2) * z - 10];
}

function polys() {
  const A = axes(), [d] = A, out = [];
  const occupied = new Set(scene.cubes.map((c) => c.at.join(",")));
  scene.cubes.forEach((c, i) => {
    const [x0, y0, z0] = c.at.map((v) => v + GAP / 2), [x1, y1, z1] = c.at.map((v) => v + 1 - GAP / 2);
    const colors = c.kind === "callable" ? ["#252a5a", "#1b1f48", "#363d78", "#0c0d24", "#181c42", "#1d2250"]
      : c.ran ? ["#1b3156", "#132643", "#2b4874", "#0a1426", "#12213a", "#152a4a"] : ["#15284a", "#0f1f39", "#1f365b", "#0a1426", "#0e1b32", "#10213c"];
    const faces = [
      [[1, 0, 0], [[x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]]],
      [[-1, 0, 0], [[x0, y0, z0], [x0, y0, z1], [x0, y1, z1], [x0, y1, z0]]],
      [[0, 1, 0], [[x0, y1, z0], [x0, y1, z1], [x1, y1, z1], [x1, y1, z0]]],
      [[0, -1, 0], [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]]],
      [[0, 0, 1], [[x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]]],
      [[0, 0, -1], [[x0, y0, z0], [x0, y1, z0], [x1, y1, z0], [x1, y0, z0]]],
    ];
    faces.forEach(([n, q], k) => {
      if (dot(n, d) <= 0 || occupied.has(c.at.map((v, j) => v + n[j]).join(","))) return;
      const pts = q.map((p) => project(p, A));
      const depth = project([(x0 + x1) / 2 + n[0] / 2, (y0 + y1) / 2 + n[1] / 2, (z0 + z1) / 2 + n[2] / 2], A)[2];
      out.push({ pts, depth, fill: colors[k], cube: i, roof: k === 2 });
    });
  });
  const t = scene.tris, col = scene.colors;
  for (let k = 0; k < t.length / 9; k++) {
    const pts = [0, 1, 2].map((j) => project(t.slice(k * 9 + j * 3, k * 9 + j * 3 + 3), A));
    const c = col.slice(k * 9, k * 9 + 3).map((v) => Math.round(v * 255));
    out.push({ pts, depth: (pts[0][2] + pts[1][2] + pts[2][2]) / 3 + 0.02, fill: `rgb(${c})`, cube: null });
  }
  return out.sort((a, b) => a.depth - b.depth);
}

// A display list centred on (cx, cy), s px per em.
function math(t, cx, cy, s, ink) {
  const ox = cx - (t.w * s) / 2, oy = cy - (t.h * s) / 2;
  ctx.fillStyle = ink;
  for (const op of t.ops) {
    const m = op.m;
    ctx.save();
    ctx.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
    ctx.translate(ox, oy); ctx.scale(s, s); ctx.transform(m[0], m[1], m[2], m[3], m[4], m[5]);
    if (op.k === "path") ctx.fill(P(op.d));
    else if (op.k === "rect") ctx.fillRect(op.x, op.y, op.w, op.h);
    else { ctx.scale(0.01, 0.01); ctx.font = "500 100px Pretendard"; ctx.fillText(op.s, 0, 0); }
    ctx.restore();
  }
}

function draw() {
  const t0 = performance.now();
  cv.width = innerWidth * devicePixelRatio; cv.height = innerHeight * devicePixelRatio;
  ctx.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
  ctx.fillStyle = "#000c18"; ctx.fillRect(0, 0, innerWidth, innerHeight);
  const z = cam.zoom;
  for (const p of polys()) {
    ctx.beginPath(); p.pts.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y))); ctx.closePath();
    ctx.fillStyle = p.fill; ctx.fill();
    if (p.cube !== null) { ctx.strokeStyle = p.cube === selected ? "#ddbb88" : "rgba(118,152,214,.55)"; ctx.lineWidth = 1; ctx.stroke(); }
    if (p.roof) {
      const c = scene.cubes[p.cube];
      const t = z < 26 ? null : z < 60 ? c.glyph : z < 140 ? c.compact : c.expanded ?? c.compact;
      if (t) {
        const max = z < 60 ? 0.36 : z < 140 ? 0.22 : 0.15, s = Math.min(max * z, (z * 0.62) / Math.max(t.w, 0.1));
        if (s >= 7) math(t, p.pts.reduce((a, q) => a + q[0], 0) / 4, p.pts.reduce((a, q) => a + q[1], 0) / 4, s, c.ran ? "#c9d8f7" : "#6d82b8");
      }
    }
  }
  const c = scene.cubes[selected];
  if (c?.expanded) math(c.expanded, 30 + c.expanded.w * 11, 36, 22, "#dbe6ff");
  bar.textContent = `${(scene.output ?? []).join(" · ")}  ${scene.status ?? ""}  ${scene.error ?? scene.diagnostics?.[0] ?? ""}  draw ${(performance.now() - t0).toFixed(1)} ms · bridge ${bridgeMs} ms`;
}

const inside = (pts, x, y) => {
  let c = false;
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++)
    if ((pts[i][1] > y) !== (pts[j][1] > y) && x < ((pts[j][0] - pts[i][0]) * (y - pts[i][1])) / (pts[j][1] - pts[i][1]) + pts[i][0]) c = !c;
  return c;
};

addEventListener("message", ({ data }) => {
  const first = !scene.cubes.length;
  scene = !data.scene.cubes?.length && !first ? { ...scene, diagnostics: data.scene.diagnostics, error: data.scene.error } : data.scene;
  bridgeMs = data.bridgeMs;
  if (first) fit();
  draw();
});
cv.addEventListener("pointerdown", (e) => { drag = { x: e.clientX, y: e.clientY, yaw: cam.yaw, pitch: cam.pitch, pan: [...cam.pan], b: e.button, moved: false }; cv.setPointerCapture(e.pointerId); });
cv.addEventListener("pointermove", (e) => {
  if (!drag) return;
  const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
  if (Math.abs(dx) + Math.abs(dy) < 4) return;
  drag.moved = true;
  if (drag.b === 0) { cam.yaw = drag.yaw - dx * 0.008; cam.pitch = Math.min(1.55, Math.max(0.05, drag.pitch + dy * 0.008)); }
  else cam.pan = [drag.pan[0] + dx, drag.pan[1] + dy];
  draw();
});
cv.addEventListener("pointerup", (e) => {
  const was = drag; drag = null;
  if (!was || was.moved || was.b !== 0) return;
  const hit = polys().reverse().find((p) => inside(p.pts, e.clientX, e.clientY));
  selected = hit?.cube ?? null;
  draw();
  const c = scene.cubes[selected];
  if (c) vscode.postMessage({ type: "pick", line: c.line, col: c.col });
});
cv.addEventListener("contextmenu", (e) => e.preventDefault());
cv.addEventListener("wheel", (e) => { cam.zoom = Math.min(900, Math.max(6, cam.zoom * 1.12 ** (-e.deltaY / 100))); draw(); }, { passive: true });
addEventListener("resize", () => { fit(); draw(); });
document.fonts.load('500 16px Pretendard', "서추").then(draw);
vscode.postMessage({ type: "ready" });
