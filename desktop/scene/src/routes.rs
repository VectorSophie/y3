//! Where the bands go, as polylines on the lattice. Execution: a chevron on the roofs for
//! a plain step, a stair on a free wall between floors, a run along the roof gutters for a
//! jump on one level, otherwise a route just clear of the roofs it crosses. Time: from the
//! face of the cell that stated a relation to the cell it settled, through the free space
//! beside the structure where it can, over the local roofs where it cannot.
use crate::geometry::*;
use crate::view::{Jump, Thread, ThreadKind, View, Visit};
use std::collections::{HashMap, HashSet};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Style {
    Step,
    Move,
    Time,
}

#[derive(Clone, Debug)]
pub struct Route {
    pub style: Style,
    pub points: Vec<P>,
    pub head: bool,
    /// Drawn faintly through what hides it.
    pub ghost: bool,
    /// The wall a vertical run lies on.
    pub face: Option<P>,
    /// The steps it joins.
    pub from: u32,
    pub to: u32,
    /// The relation it draws, and how many like it.
    pub thread: Option<(Thread, u32)>,
}

const GAP: f64 = crate::mesh::GAP as f64;
// Band thicknesses, so routes sit on the faces rather than in them.
const STEP: f64 = 0.015;
const MOVE: f64 = 0.03;
const TIME: f64 = 0.085;
const WEST: P = [-1.0, 0.0, 0.0];
const SOUTH: P = [0.0, 0.0, 1.0];
const EAST: P = [1.0, 0.0, 0.0];
const NORTH: P = [0.0, 0.0, -1.0];
const SIDES: [P; 4] = [WEST, SOUTH, EAST, NORTH];

#[derive(Clone, Copy)]
struct Port {
    p: P,
    out: P,
}

struct Site<'a> {
    filled: &'a HashSet<Key>,
    top: i32,
}

impl Site<'_> {
    fn free(&self, p: P) -> bool {
        !self.filled.contains(&cell(p))
    }

    fn open_above(&self, c: P) -> bool {
        let (x, y, z) = cell(c);
        (y + 1..=self.top).all(|y| !self.filled.contains(&(x, y, z)))
    }

    /// Where a band meets a cell: on its roof if nothing stands over it, else on a free side.
    fn port(&self, c: P, toward: P, thick: f64) -> Port {
        if self.open_above(c) {
            return Port { p: [c[0] + 0.5, c[1] + 1.0 - GAP / 2.0 + thick + 0.01, c[2] + 0.5], out: UP };
        }
        let mut sides = SIDES;
        sides.sort_by(|a, b| dot(*b, toward).total_cmp(&dot(*a, toward)));
        let side = sides.into_iter().find(|d| self.free(add(c, *d))).unwrap_or(sides[0]);
        Port { p: [c[0] + 0.5 + side[0] * 0.47, c[1] + 0.5, c[2] + 0.5 + side[2] * 0.47], out: side }
    }

    /// The highest roof under a route's way from one column to another.
    fn ceiling(&self, a: P, b: P) -> f64 {
        let within = |v: f64, a: f64, b: f64| v >= a.min(b) - 0.6 && v <= a.max(b) + 0.6;
        let under = |&&(x, _, z): &&Key| {
            let (x, z) = (x as f64 + 0.5, z as f64 + 0.5);
            ((z - a[2]).abs() < 0.6 && within(x, a[0], b[0])) || ((x - b[0]).abs() < 0.6 && within(z, a[2], b[2]))
        };
        self.filled.iter().filter(under).map(|k| k.1 + 1).max().unwrap_or(0).max(0) as f64
    }

    fn over(&self, a: Port, b: Port, height: impl FnOnce(f64) -> f64, off: f64) -> Vec<P> {
        let (a1, b1) = (along(a.p, a.out, off), along(b.p, b.out, off));
        let cruise = height(self.ceiling(a1, b1)).max(a1[1]).max(b1[1]);
        vec![a.p, a1, [a1[0], cruise, a1[2]], [b1[0], cruise, a1[2]], [b1[0], cruise, b1[2]], b1, b.p]
    }

    /// Every lattice cell a polyline passes through is empty.
    fn clear(&self, pts: &[P]) -> bool {
        pts.windows(2).all(|w| {
            let n = (distance(w[0], w[1]) / 0.2).ceil() as i32;
            // A run of no length has nowhere to pass through.
            n == 0 || (0..=n).all(|k| self.free(lerp(w[0], w[1], k as f64 / n as f64)))
        })
    }

    /// A jump within one level, laid flat along the gutters between the roofs (where the
    /// roofs' margins meet); None where something stands on the way.
    fn gutter(&self, a: P, b: P) -> Option<Vec<P>> {
        if a[1] != b[1] {
            return None;
        }
        let y = a[1] + 1.0 - GAP / 2.0 + MOVE + 0.004;
        let (east, south) = (b[0] - a[0], b[2] - a[2]);
        let gx = if east == 0.0 || east > 0.0 { a[0] + 1.0 } else { a[0] };
        let gz = if south == 0.0 { a[2] + 1.0 } else if south > 0.0 { b[2] } else { b[2] + 1.0 };
        let pts = if east == 0.0 {
            vec![[gx, y, a[2] + 0.5], [gx, y, b[2] + 0.5]]
        } else if south == 0.0 {
            vec![[a[0] + 0.5, y, gz], [b[0] + 0.5, y, gz]]
        } else {
            vec![[gx, y, a[2] + 0.5], [gx, y, gz], [b[0] + 0.5, y, gz]]
        };
        let above = a[1] as i32 + 1;
        let hit = |p: P| [(-0.49, -0.49), (0.49, -0.49), (-0.49, 0.49), (0.49, 0.49)].iter().any(|(dx, dz)| self.filled.contains(&((p[0] + dx).floor() as i32, above, (p[2] + dz).floor() as i32)));
        let blocked = pts.windows(2).any(|w| (0..=4).any(|t| hit(lerp(w[0], w[1], t as f64 * 0.25))));
        (!blocked).then_some(pts)
    }
}

/// Every route of a run. `place` is a step's cell, its lower corner; `filled` the cells drawn.
pub fn routes(view: &View, place: impl Fn(&Visit) -> Option<P>, filled: &HashSet<Key>) -> Vec<Route> {
    let site = Site { filled, top: filled.iter().map(|k| k.1 + 1).max().unwrap_or(0).max(0) };
    let mut out = Vec::new();
    executions(view, &place, &site, &mut out);
    relations(view, &place, &site, &mut out);
    out
}

// Each transition the run made, once.
fn executions(view: &View, place: &impl Fn(&Visit) -> Option<P>, site: &Site, out: &mut Vec<Route>) {
    let mut seen = HashSet::new();
    let mut lane = 0;
    for w in view.path.windows(2) {
        let (a, b) = (&w[0], &w[1]);
        if b.jump == Some(Jump::Return) || !seen.insert(((&a.plane, a.x, a.y), (&b.plane, b.x, b.y))) {
            continue;
        }
        let (Some(p), Some(q)) = (place(a), place(b)) else { continue };
        let d = sub(q, p);
        let route = |style, points, ghost, face| Route { style, points, head: true, ghost, face, from: a.step, to: b.step, thread: None };
        if b.jump.is_none() && d[0].abs() + d[2].abs() == 1.0 && d[1] == 0.0 {
            if site.open_above(p) && site.open_above(q) {
                let mid = add(mul(add(p, q), 0.5), [0.5, 1.0 - GAP / 2.0 + STEP + 0.012, 0.5]);
                out.push(route(Style::Step, vec![along(mid, d, -0.1), along(mid, d, 0.1)], false, None));
            }
            continue;
        }
        if b.jump == Some(Jump::Floor) && d[0] == 0.0 && d[2] == 0.0 {
            // A stair, on a free wall of both cells, in the wall's right margin.
            let side = SIDES.into_iter().find(|s| site.free(add(p, *s)) && site.free(add(q, *s))).unwrap_or(SIDES[0]);
            let right = [-side[2], 0.0, side[0]];
            let at = |c: P, y: f64| along(along([c[0] + 0.5, y, c[2] + 0.5], side, 0.5 - GAP / 2.0 + MOVE + 0.004), right, 0.5 - GAP / 2.0 - 0.07);
            let up = if q[1] > p[1] { 1.0 } else { -1.0 };
            out.push(route(Style::Move, vec![at(p, p[1] + 0.5 - up * 0.3), at(q, q[1] + 0.5 + up * 0.2)], true, Some(side)));
            continue;
        }
        if let Some(g) = site.gutter(p, q) {
            out.push(route(Style::Move, g, false, None));
            continue;
        }
        let toward = unit([d[0], 0.0, d[2]]);
        let rise = (lane % 4) as f64 * 0.16;
        lane += 1;
        let path = site.over(site.port(p, toward, MOVE), site.port(q, mul(toward, -1.0), MOVE), |h| h + 0.22 + rise, 0.32);
        out.push(route(Style::Move, chamfer(&folds(&path, 0.25), 0.25), true, None));
    }
}

// Each relation; relations joining the same two cells the same way are one band, counted.
fn relations(view: &View, place: &impl Fn(&Visit) -> Option<P>, site: &Site, out: &mut Vec<Route>) {
    let visit = |step: u32| view.path.get((step as usize).checked_sub(1)?);
    let mut grouped: Vec<(&Thread, &Visit, &Visit, u32)> = Vec::new();
    let mut index = HashMap::new();
    for t in &view.threads {
        let (Some(a), Some(b)) = (visit(t.from), visit(t.to)) else { continue };
        let at = *index.entry(((&a.plane, a.x, a.y), (&b.plane, b.x, b.y), t.kind, t.settled)).or_insert_with(|| {
            grouped.push((t, a, b, 0));
            grouped.len() - 1
        });
        grouped[at].3 += 1;
    }
    #[derive(PartialEq, Eq, Hash)]
    enum Lane {
        Group(i32),
        Between(Key, Key),
    }
    let mut lanes = HashMap::new();
    for (t, a, b, n) in grouped {
        let (Some(p), Some(q)) = (place(a), place(b)) else { continue };
        let id = if t.kind == ThreadKind::Mutual { Lane::Group(t.group) } else { Lane::Between(cell(p), cell(q)) };
        let next = lanes.len();
        let lane = *lanes.entry(id).or_insert(next);
        let (high, row) = (lane as f64, (lane % 3) as f64);
        let toward = unit([q[0] - p[0], 0.0, q[2] - p[2]]);
        // Time meets a cell on a back face (north, else west, east, south): the faces the
        // view does not read. Each lane meets it a little higher.
        let back = |c: P| match [NORTH, WEST, EAST, SOUTH].into_iter().find(|d| site.free(add(c, *d))) {
            Some(side) => Port { p: [c[0] + 0.5 + side[0] * (0.5 - GAP / 2.0), c[1] + 0.3 + row * 0.2, c[2] + 0.5 + side[2] * (0.5 - GAP / 2.0)], out: side },
            None => site.port(c, toward, TIME),
        };
        let (pa, pb) = (back(p), back(q));
        // Through the free space beside the structure, at the stating cell's height, when
        // the way is clear; otherwise over the roofs it crosses, not the whole building.
        let off = 0.45 + row * 0.12;
        let (a1, b1) = (along(pa.p, pa.out, off), along(pb.p, pb.out, off));
        let beside = [pa.p, a1, [b1[0], a1[1], a1[2]], [b1[0], a1[1], b1[2]], b1, pb.p];
        let inside = pa.out[1] == 0.0 && pb.out[1] == 0.0 && site.clear(&beside[1..5]);
        let path = if inside { beside.to_vec() } else { site.over(pa, pb, |h| h + 0.55 + high * 0.38, off) };
        let path = chamfer(&folds(&path, 0.35), 0.4);
        let mut push = |points, head| out.push(Route { style: Style::Time, points, head, ghost: true, face: None, from: t.from, to: t.to, thread: Some((t.clone(), n)) });
        if t.kind == ThreadKind::Paradox {
            let (near, far) = fracture(&path);
            push(near, false);
            push(far, true);
        } else if !t.settled {
            let pieces = dashes(&path, 0.55, 0.3);
            let last = pieces.len();
            for (i, piece) in pieces.into_iter().enumerate() {
                push(piece, i + 1 == last);
            }
        } else {
            push(path.clone(), true);
        }
        if t.kind == ThreadKind::Itself {
            // A cycle that caused itself: a ring of band around its cell, above it.
            let (c, r) = ([p[0] + 0.5, path.iter().map(|p| p[1]).fold(f64::MIN, f64::max) + 0.45, p[2] + 0.5], 0.75);
            let mut ring: Vec<P> = (0..6).map(|k| (k as f64 / 6.0 * std::f64::consts::TAU).sin_cos()).map(|(s, k)| [c[0] + k * r, c[1], c[2] + s * r]).collect();
            ring.push(lerp(ring[0], ring[1], 0.55));
            push(ring, true);
        }
    }
}
