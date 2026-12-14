//! The scene as triangles and lines, in display space. Display transforms (exploding the
//! floors, isolating one, a section that turns what is above it to glass) move and fade
//! what is drawn; they never touch a cube's lattice coordinates, which stay the program's.
use crate::bridge::{Cube, Scene, Ts};
use crate::glyph::Glyphs;
use crate::theme::{Theme, mix, rgba};

#[repr(C)]
#[derive(Clone, Copy, Debug, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    pub pos: [f32; 3],
    pub col: [f32; 4],
}

#[derive(Default)]
pub struct Mesh {
    pub solid: Vec<Vertex>, // depth-tested, depth-writing
    pub glass: Vec<Vertex>, // depth-tested, blended, no depth write: planes, transparent storeys
    pub xray: Vec<Vertex>,  // blended over everything: routes faintly through the mass
    pub lines: Vec<Vertex>, // outlines
    /// What can be picked, where it is drawn: cubes (index, min, max) and routes.
    pub boxes: Vec<(usize, [f32; 3], [f32; 3])>,
    pub paths: Vec<(usize, Vec<[f32; 3]>, f32)>,
    pub lo: [f32; 3],
    pub hi: [f32; 3],
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum View {
    Whole,
    Isolate(usize), // only this floor
    Section(usize), // floors above this one as glass
}

#[derive(Clone, Debug)]
pub struct Display {
    pub explode: f32, // added height per floor, in cubes
    pub view: View,
    pub t: u32, // the playhead: each cube shows its latest execution at or before it
    pub selected: Option<usize>,
    pub route: Option<usize>,
    /// The camera's yaw: roofs turn their reading direction toward the viewer, by quarters.
    pub yaw: f32,
    /// A cell being moved: where it would land (display space, the cube's corner) and how
    /// (the colour says move, swap or refused). Display only, until it is dropped.
    pub preview: Option<([f32; 3], u32)>,
}

impl Default for Display {
    fn default() -> Self {
        Self { explode: 0.0, view: View::Whole, t: u32::MAX, selected: None, route: None, yaw: 0.62, preview: None }
    }
}

const GAP: f32 = 0.06;
const S: f32 = 1.0 - GAP;
const LIFT: f32 = 0.004; // inscriptions above their face

#[derive(Clone, Copy, PartialEq)]
enum Mode {
    Solid,
    Glass,
    Hidden,
}

#[derive(Default)]
pub struct Builder {
    glyphs: Glyphs,
}

type V3 = [f32; 3];
fn add(a: V3, b: V3) -> V3 {
    [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
}
fn sub(a: V3, b: V3) -> V3 {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
fn mul(a: V3, s: f32) -> V3 {
    [a[0] * s, a[1] * s, a[2] * s]
}
pub(crate) fn dot(a: V3, b: V3) -> f32 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
pub(crate) fn cross(a: V3, b: V3) -> V3 {
    [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
}
fn len(a: V3) -> f32 {
    dot(a, a).sqrt()
}
pub(crate) fn norm(a: V3) -> V3 {
    let l = len(a);
    if l < 1e-9 { [0.0; 3] } else { mul(a, 1.0 / l) }
}

impl Builder {
    /// Call when the scene is replaced: glyph triangles are cached per formula.
    pub fn scene_changed(&mut self) {
        self.glyphs.clear();
    }

    /// `ppu`: pixels per lattice unit on screen, for semantic zoom.
    pub fn build(&mut self, scene: &Scene, theme: &Theme, d: &Display, ppu: f32) -> Mesh {
        let mut m = Mesh { lo: [f32::MAX; 3], hi: [f32::MIN; 3], ..Default::default() };
        let levels = scene.levels.len().max(1);
        let mode = |level: usize| match d.view {
            View::Whole => Mode::Solid,
            View::Isolate(k) => if level == k { Mode::Solid } else { Mode::Hidden },
            View::Section(k) => if level <= k { Mode::Solid } else { Mode::Glass },
        };
        let lift = |level: usize| d.explode * level as f32;
        // A point of a route belongs to the storey it rests on or in: a port just over a
        // roof stays with the cube below it.
        let storey = |y: f32| scene.levels.iter().rposition(|l| *l <= y - 0.12).unwrap_or(0);

        // ---- Floors: translucent dividing planes, crisp edges, a label.
        for f in &scene.floors {
            let level = scene.level(f.y);
            let md = mode(level);
            if md == Mode::Hidden {
                continue;
            }
            let y = f.y + lift(level) - 0.014;
            let p = 0.18;
            let [x0, z0, x1, z1] = [f.rect[0] - p, f.rect[1] - p, f.rect[2] + p, f.rect[3] + p];
            let q = [[x0, y, z0], [x1, y, z0], [x1, y, z1], [x0, y, z1]];
            let tint = level_tint(theme, theme.floor.0, level);
            let a = if md == Mode::Glass { theme.floor.1 * 0.5 } else { theme.floor.1 };
            quad(&mut m.glass, q, rgba(tint, a));
            for i in 0..4 {
                line(&mut m.lines, q[i], q[(i + 1) % 4], rgba(theme.floor_edge.0, theme.floor_edge.1 * if md == Mode::Glass { 0.4 } else { 1.0 }));
            }
            if let Some(ts) = &f.label {
                // Outside the south-west corner, lying on the plane, reading east.
                let s = 0.3;
                let o = [x0 + ts.w * s / 2.0, y, z1 + 0.08 + ts.h * s / 2.0];
                self.inscribe(&mut m.solid, ts, o, [1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0], s, rgba(theme.floor_edge.0, 1.0));
            }
        }

        // ---- Blanks: a cell with no sentence is still a place; VOID is nothing.
        for b in &scene.blanks {
            let level = scene.level(b.at[1]);
            if mode(level) != Mode::Solid {
                continue;
            }
            let y = b.at[1] + lift(level) + 0.002;
            let (x0, z0, x1, z1) = (b.at[0] + 0.2, b.at[2] + 0.2, b.at[0] + 0.8, b.at[2] + 0.8);
            let q = [[x0, y, z0], [x1, y, z0], [x1, y, z1], [x0, y, z1]];
            for i in 0..4 {
                line(&mut m.lines, q[i], q[(i + 1) % 4], rgba(theme.edge.0, theme.edge.1 * 0.3));
            }
        }

        // ---- Cubes.
        let occupied: std::collections::HashSet<(i32, i32, i32)> = scene.cubes.iter().map(|c| key(c.at)).collect();
        for (i, c) in scene.cubes.iter().enumerate() {
            let level = scene.level(c.at[1]);
            let md = mode(level);
            if md == Mode::Hidden {
                continue;
            }
            let base = add(c.at, [GAP / 2.0, GAP / 2.0 + lift(level), GAP / 2.0]);
            let top = add(base, [S, S, S]);
            m.boxes.push((i, base, top));
            grow(&mut m, base, top);
            let palette = if c.kind == "callable" { theme.call } else if c.visits.is_empty() { theme.quiet } else { theme.ran };
            let alpha = if md == Mode::Glass { theme.glass } else { 1.0 };
            let target = if md == Mode::Glass { &mut m.glass } else { &mut m.solid };
            let [x0, y0, z0] = base;
            let [x1, y1, z1] = top;
            // east, west, top, bottom, south, north
            let faces: [((i32, i32, i32), [V3; 4]); 6] = [
                ((1, 0, 0), [[x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]]),
                ((-1, 0, 0), [[x0, y0, z0], [x0, y0, z1], [x0, y1, z1], [x0, y1, z0]]),
                ((0, 1, 0), [[x0, y1, z0], [x0, y1, z1], [x1, y1, z1], [x1, y1, z0]]),
                ((0, -1, 0), [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]]),
                ((0, 0, 1), [[x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]]),
                ((0, 0, -1), [[x0, y0, z0], [x0, y1, z0], [x1, y1, z0], [x1, y0, z0]]),
            ];
            let k0 = key(c.at);
            let mut shown = [false; 6];
            for (f, (o, q)) in faces.iter().enumerate() {
                let n = (k0.0 + o.0, k0.1 + o.1, k0.2 + o.2);
                // A face against a neighbour is hidden, unless the floors are pulled apart.
                if occupied.contains(&n) && (d.explode == 0.0 || o.1 == 0) {
                    continue;
                }
                shown[f] = true;
                quad(target, *q, rgba(level_tint(theme, palette[f], level), alpha));
            }
            let sel = d.selected == Some(i);
            let edge = if sel { rgba(theme.selection, 1.0) } else { rgba(theme.edge.0, theme.edge.1 * if md == Mode::Glass { 0.35 } else { 1.0 }) };
            for (a, b) in box_edges(base, top) {
                line(&mut m.lines, a, b, edge);
            }
            if md == Mode::Solid {
                self.faces(&mut m.solid, scene, c, theme, d, ppu, base, shown);
            }
        }

        // ---- Routes: bands folded at every corner, the same routes the web draws.
        for (i, r) in scene.routes.iter().enumerate() {
            let lv: Vec<usize> = r.points.iter().map(|p| storey(p[1])).collect();
            let md = match d.view {
                View::Isolate(k) if lv.iter().any(|l| *l != k) => Mode::Hidden,
                View::Section(k) if lv.iter().any(|l| *l > k) => Mode::Glass,
                _ => Mode::Solid,
            };
            if md == Mode::Hidden {
                continue;
            }
            let pts: Vec<V3> = r.points.iter().zip(&lv).map(|(p, l)| add(*p, [0.0, lift(*l), 0.0])).collect();
            let (width, thick, (top, side), ghost) = match r.style.as_str() {
                "time" => (0.42, 0.085, theme.ribbon, 0.14),
                "move" => (0.11, 0.03, theme.moves, 0.06),
                _ => (0.08, 0.015, theme.step, 0.06),
            };
            let (top, side) = if d.route == Some(i) { (theme.selection, mix(theme.selection, 0, 0.4)) } else { (top, side) };
            let a = if md == Mode::Glass { theme.glass } else { 1.0 };
            let mut tris = Vec::new();
            band(&pts, width, thick, rgba(top, a), rgba(side, a), r.head, r.face, &mut tris);
            for v in &tris {
                grow(&mut m, v.pos, v.pos);
            }
            if r.ghost && md == Mode::Solid {
                m.xray.extend(tris.iter().map(|v| Vertex { pos: v.pos, col: rgba(top, ghost) }));
            }
            if md == Mode::Glass { &mut m.glass } else { &mut m.solid }.extend(tris);
            m.paths.push((i, pts, width));
        }
        if let Some((at, col)) = d.preview {
            let (a, b) = (add(at, [GAP / 2.0; 3]), add(at, [1.0 - GAP / 2.0; 3]));
            for (p, q) in box_edges(a, b) {
                line(&mut m.lines, p, q, rgba(col, 1.0));
            }
            let [x0, y0, z0] = a;
            let [x1, _, z1] = b;
            quad(&mut m.glass, [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]], rgba(col, 0.35));
        }
        if m.lo[0] > m.hi[0] {
            (m.lo, m.hi) = ([0.0; 3], [1.0; 3]);
        }
        let _ = levels;
        m
    }

    // The faces of one cube, each with its own meaning:
    //   roof   the operation;                    south  what the selected execution did;
    //   east   where: coordinates, heading;      north  when: moments, temporal relations;
    //   west   in which context it ran.
    #[allow(clippy::too_many_arguments)]
    fn faces(&mut self, out: &mut Vec<Vertex>, scene: &Scene, c: &Cube, theme: &Theme, d: &Display, ppu: f32, base: V3, shown: [bool; 6]) {
        let mid = add(base, [S / 2.0; 3]);
        let h = S / 2.0;
        let now = scene.instance(c, d.t);
        // Roof axes: text right and text down, turned by quarters so it reads upright.
        let q = ((d.yaw / std::f32::consts::FRAC_PI_2).round() as i32).rem_euclid(4);
        let (ru, rv) = match q { 0 => ([1.0, 0.0, 0.0], [0.0, 0.0, 1.0]), 1 => ([0.0, 0.0, -1.0], [1.0, 0.0, 0.0]), 2 => ([-1.0, 0.0, 0.0], [0.0, 0.0, -1.0]), _ => ([0.0, 0.0, 1.0], [-1.0, 0.0, 0.0]) };
        // Information density by projected size: how many lines a side may carry.
        let lines = if ppu < 45.0 { 0 } else if ppu < 80.0 { 1 } else if ppu < 140.0 { 2 } else { 4 };
        if shown[2] {
            if let Some(r) = &c.roof {
                // The longest form that is still legible.
                let pick = [(&r.expanded, 110.0), (&r.compact, 0.0), (&r.glyph, 0.0)];
                for (ts, need) in pick {
                    let Some(ts) = ts else { continue };
                    if ppu < need {
                        continue;
                    }
                    if self.face(out, &[ts], add(mid, [0.0, h, 0.0]), ru, rv, [0.0, 1.0, 0.0], 0.26, ppu, rgba(theme.maths, 1.0)) {
                        break;
                    }
                }
            }
        }
        if lines == 0 {
            return;
        }
        let down = [0.0, -1.0, 0.0];
        if shown[4] {
            if let Some(s) = now {
                let ls: Vec<&Ts> = s.instance.iter().take(lines).collect();
                self.face(out, &ls, add(mid, [0.0, 0.0, h]), [1.0, 0.0, 0.0], down, [0.0, 0.0, 1.0], 0.16, ppu, rgba(theme.instance, 1.0));
            }
        }
        if shown[0] {
            let mut ls: Vec<&Ts> = c.space.iter().collect();
            if let Some(hd) = now.and_then(|s| s.heading.as_ref()) {
                ls.insert(1.min(ls.len()), hd);
            }
            ls.truncate(lines);
            self.face(out, &ls, add(mid, [h, 0.0, 0.0]), [0.0, 0.0, -1.0], down, [1.0, 0.0, 0.0], 0.16, ppu, rgba(theme.space, 1.0));
        }
        if shown[5] {
            let ls: Vec<&Ts> = c.time.iter().take(lines).collect();
            self.face(out, &ls, add(mid, [0.0, 0.0, -h]), [-1.0, 0.0, 0.0], down, [0.0, 0.0, -1.0], 0.16, ppu, rgba(theme.time, 1.0));
        }
        if shown[1] {
            if let Some(s) = now {
                let ls: Vec<&Ts> = s.context.iter().take(lines).collect();
                self.face(out, &ls, add(mid, [-h, 0.0, 0.0]), [0.0, 0.0, 1.0], down, [-1.0, 0.0, 0.0], 0.16, ppu, rgba(theme.context, 1.0));
            }
        }
    }

    /// Lines of mathematics on one face: stacked, each centred, the block centred and
    /// padded, scaled to fit (so nothing crosses the face's edge). Lines that would be
    /// too small to read are dropped from the end; false if none is legible.
    #[allow(clippy::too_many_arguments)]
    fn face(&mut self, out: &mut Vec<Vertex>, lines: &[&Ts], centre: V3, u: V3, v: V3, n: V3, cap: f32, ppu: f32, col: [f32; 4]) -> bool {
        const AVAIL: f32 = S - 0.16;
        const LEAD: f32 = 0.3; // between lines, in em
        const LEGIBLE: f32 = 7.5; // pixels per em
        let mut k = lines.len();
        while k > 0 {
            let w = lines[..k].iter().map(|t| t.w).fold(0.0, f32::max);
            let hh: f32 = lines[..k].iter().map(|t| t.h).sum::<f32>() + LEAD * (k - 1) as f32;
            let s = (AVAIL / w.max(1e-3)).min(AVAIL / hh.max(1e-3)).min(cap);
            if s * ppu >= LEGIBLE {
                let mut y = -hh / 2.0;
                for t in &lines[..k] {
                    let o = add(add(centre, mul(v, (y + t.h / 2.0) * s)), mul(n, LIFT));
                    self.inscribe(out, t, o, u, v, n, s, col);
                    y += t.h + LEAD;
                }
                return true;
            }
            k -= 1;
        }
        false
    }

    /// One formula laid on a plane: centred at `o`, em axes `u` (right) and `v` (down).
    #[allow(clippy::too_many_arguments)]
    fn inscribe(&mut self, out: &mut Vec<Vertex>, t: &Ts, o: V3, u: V3, v: V3, n: V3, s: f32, col: [f32; 4]) {
        let tris = self.glyphs.get(t);
        let o = add(o, mul(n, LIFT));
        for p in tris.iter() {
            let pos = add(add(o, mul(u, (p[0] - t.w / 2.0) * s)), mul(v, (p[1] - t.h / 2.0) * s));
            out.push(Vertex { pos, col });
        }
    }
}

fn key(p: V3) -> (i32, i32, i32) {
    (p[0].round() as i32, p[1].round() as i32, p[2].round() as i32)
}

fn grow(m: &mut Mesh, a: V3, b: V3) {
    for i in 0..3 {
        m.lo[i] = m.lo[i].min(a[i]);
        m.hi[i] = m.hi[i].max(b[i]);
    }
}

// Colour blocking: a floor's faces take its tint, as a ratio to the ground floor's, so
// every face keeps its light and only the hue of the storey changes.
fn level_tint(theme: &Theme, c: u32, level: usize) -> u32 {
    if theme.levels.is_empty() || level == 0 {
        return c;
    }
    let (t, g) = (theme.levels[level % theme.levels.len()], theme.levels[0]);
    let ch = |s: u32| {
        let r = ((t >> s) & 255) as f32 / (((g >> s) & 255) as f32).max(1.0);
        let x = ((c >> s) & 255) as f32 * (1.0 + theme.block * (r - 1.0));
        (x.round().clamp(0.0, 255.0) as u32) << s
    };
    ch(16) | ch(8) | ch(0)
}

fn quad(out: &mut Vec<Vertex>, q: [V3; 4], col: [f32; 4]) {
    for i in [0, 1, 2, 0, 2, 3] {
        out.push(Vertex { pos: q[i], col });
    }
}

fn tri(out: &mut Vec<Vertex>, a: V3, b: V3, c: V3, col: [f32; 4]) {
    for p in [a, b, c] {
        out.push(Vertex { pos: p, col });
    }
}

fn line(out: &mut Vec<Vertex>, a: V3, b: V3, col: [f32; 4]) {
    out.push(Vertex { pos: a, col });
    out.push(Vertex { pos: b, col });
}

fn box_edges(a: V3, b: V3) -> Vec<(V3, V3)> {
    let c = |i: u8| [if i & 1 != 0 { b[0] } else { a[0] }, if i & 2 != 0 { b[1] } else { a[1] }, if i & 4 != 0 { b[2] } else { a[2] }];
    let mut out = Vec::new();
    for i in 0u8..8 {
        for bit in [1u8, 2, 4] {
            if i & bit == 0 {
                out.push((c(i), c(i | bit)));
            }
        }
    }
    out
}

/// Repeated points and points on a straight run removed.
fn clean(points: &[V3]) -> Vec<V3> {
    let mut out: Vec<V3> = Vec::new();
    for p in points {
        if out.last().is_none_or(|q| len(sub(*p, *q)) > 1e-4) {
            out.push(*p);
        }
    }
    let mut i = out.len().saturating_sub(2);
    while i > 0 {
        let a = norm(sub(out[i], out[i - 1]));
        let b = norm(sub(out[i + 1], out[i]));
        if dot(a, b) > 0.9999 {
            out.remove(i);
        }
        i -= 1;
    }
    out
}

/// A route as a solid band (bands.ts, ported): a flat strip of constant width swept along
/// straight runs, folded like card at every corner about its width, thickened, ended with
/// a wide head. Broad faces light, edges dark.
#[allow(clippy::too_many_arguments)]
fn band(path: &[V3], width: f32, thick: f32, top: [f32; 4], side: [f32; 4], head: bool, face: Option<V3>, out: &mut Vec<Vertex>) {
    let mut pts = clean(path);
    if pts.len() < 2 {
        return;
    }
    let n = pts.len();
    let end = pts[n - 1];
    let last = norm(sub(end, pts[n - 2]));
    let head_len = if head { (width * 2.2).min(len(sub(end, pts[n - 2])) * 0.8) } else { 0.0 };
    if head {
        pts[n - 1] = add(end, mul(last, -head_len));
    }
    let dirs: Vec<V3> = pts.windows(2).map(|w| norm(sub(w[1], w[0]))).collect();
    let mut widths: Vec<V3> = dirs.iter().map(|d| if (d[0] * d[0] + d[2] * d[2]).sqrt() > 1e-3 { norm([d[2], 0.0, -d[0]]) } else { [0.0; 3] }).collect();
    if let Some(f) = face {
        for i in 0..widths.len() {
            if len(widths[i]) == 0.0 {
                widths[i] = norm(cross(f, dirs[i]));
            }
        }
    }
    let first = widths.iter().copied().find(|w| len(*w) > 0.0).unwrap_or([1.0, 0.0, 0.0]);
    for i in 0..widths.len() {
        if len(widths[i]) == 0.0 {
            widths[i] = if i > 0 && len(widths[i - 1]) > 0.0 { widths[i - 1] } else { first };
        }
    }
    for i in 1..widths.len() {
        if dot(widths[i], widths[i - 1]) < 0.0 {
            widths[i] = mul(widths[i], -1.0);
        }
    }
    let normals: Vec<V3> = dirs.iter().zip(&widths).map(|(d, w)| norm(cross(*d, *w))).collect();
    let frame = |i: usize| {
        let a = i.saturating_sub(1);
        let b = i.min(dirs.len() - 1);
        let w = norm(add(widths[a], widths[b]));
        let nn = norm(add(normals[a], normals[b]));
        let miter = 1.0 / dot(w, widths[b]).max(0.35);
        (mul(w, width / 2.0 * miter), mul(nn, thick))
    };
    let sections: Vec<[V3; 4]> = pts
        .iter()
        .enumerate()
        .map(|(i, p)| {
            let (w, nn) = frame(i);
            [add(*p, w), sub(*p, w), sub(add(*p, w), nn), sub(sub(*p, w), nn)] // tl, tr, bl, br
        })
        .collect();
    for s in sections.windows(2) {
        let (a, b) = (s[0], s[1]);
        quad(out, [a[0], a[1], b[1], b[0]], top);
        quad(out, [a[3], a[2], b[2], b[3]], top);
        quad(out, [a[2], a[0], b[0], b[2]], side);
        quad(out, [a[1], a[3], b[3], b[1]], side);
    }
    let f = sections[0];
    quad(out, [f[1], f[0], f[2], f[3]], side);
    if head {
        let base = pts[pts.len() - 1];
        let w = mul(widths[widths.len() - 1], width * 1.25);
        let nn = mul(normals[normals.len() - 1], thick);
        let (l, r) = (add(base, w), sub(base, w));
        let (lb, rb, eb) = (sub(l, nn), sub(r, nn), sub(end, nn));
        tri(out, l, r, end, top);
        tri(out, rb, lb, eb, top);
        quad(out, [l, lb, eb, end], side);
        quad(out, [end, eb, rb, r], side);
        quad(out, [r, rb, lb, l], side);
    }
}
