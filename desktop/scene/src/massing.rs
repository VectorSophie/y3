//! Where every structure stands. A cell is a cube at its own coordinates (column east, row
//! south, floor up), so the shape of the code is the shape of the building. A callable is
//! a structure of its own beside the cell that first calls it: touching it if it can, low
//! rather than high, resting on something rather than floating, and never on top of
//! another's cells. Placement is computed from the program, never random, and is only a
//! picture: no coordinate here goes back into it.
use crate::geometry::Key;
use crate::view::{Jump, Plane, PlaneKind, View};
use std::collections::{HashMap, HashSet};

/// The lattice position of each plane's cell (0, 0), at floor 0.
pub fn compose(view: &View) -> HashMap<&str, Key> {
    let mut at: HashMap<&str, Key> = HashMap::new();
    let mut site = Site::default();
    let plane: HashMap<&str, &Plane> = view.planes.iter().map(|p| (p.key.as_str(), p)).collect();
    for p in view.planes.iter().filter(|p| p.kind == PlaneKind::Floor) {
        at.insert(&p.key, (0, 0, 0));
        site.occupy(p, (0, 0, 0));
    }
    // The cell that first calls each callable, in the order they are called.
    let mut callers: Vec<(&str, Key)> = Vec::new();
    for w in view.path.windows(2) {
        let (from, to) = (&w[0], &w[1]);
        if to.jump != Some(Jump::Call) || from.plane == to.plane || callers.iter().any(|(k, _)| *k == to.plane) {
            continue;
        }
        if let (Some(o), Some(p)) = (at.get(from.plane.as_str()), plane.get(from.plane.as_str())) {
            callers.push((&to.plane, (o.0 + from.x, o.1 + p.z, o.2 + from.y)));
        }
    }
    let rank = |p: &Plane| callers.iter().position(|(k, _)| *k == p.key).unwrap_or(usize::MAX);
    let mut callables: Vec<&Plane> = view.planes.iter().filter(|p| p.kind == PlaneKind::Callable).collect();
    callables.sort_by_key(|p| rank(p));
    for p in callables {
        let (lo, hi) = (site.lo, site.hi);
        // One nothing calls: beside the whole, at its north-east ground corner.
        let beside = if at.is_empty() { (0, 0, 0) } else { (hi.0 + 1, 0, lo.2) };
        let caller = callers.iter().find(|(k, _)| *k == p.key).map_or(beside, |(_, c)| *c);
        let o = site.place(p, caller).unwrap_or((hi.0 + 2, 0, 0));
        at.insert(&p.key, o);
        site.occupy(p, o);
    }
    at
}

struct Site {
    taken: HashSet<Key>,
    floors: HashSet<Key>, // the main volume, whose roofs must stay readable
    lo: Key,
    hi: Key,
}

impl Default for Site {
    fn default() -> Self {
        Self { taken: HashSet::new(), floors: HashSet::new(), lo: (i32::MAX, i32::MAX, i32::MAX), hi: (i32::MIN, i32::MIN, i32::MIN) }
    }
}

impl Site {
    fn occupy(&mut self, p: &Plane, o: Key) {
        for (y, row) in p.cells.iter().enumerate() {
            for x in 0..row.len() {
                let k = (o.0 + x as i32, o.1 + p.z, o.2 + y as i32);
                self.taken.insert(k);
                if p.kind == PlaneKind::Floor {
                    self.floors.insert(k);
                }
                self.lo = (self.lo.0.min(k.0), self.lo.1.min(k.1), self.lo.2.min(k.2));
                self.hi = (self.hi.0.max(k.0), self.hi.1.max(k.1), self.hi.2.max(k.2));
            }
        }
    }

    // The free place near the caller that costs least.
    fn place(&self, p: &Plane, a: Key) -> Option<Key> {
        let mut best: Option<(Key, f64)> = None;
        for oy in (a.1 - 1).max(0)..=a.1 + 1 {
            for ox in a.0 - p.width - 1..=a.0 + 2 {
                for oz in a.2 - p.height - 1..=a.2 + 2 {
                    let Some(score) = self.cost(p, (ox, oy, oz), a) else { continue };
                    if best.is_none_or(|(_, b)| score < b) {
                        best = Some(((ox, oy, oz), score));
                    }
                }
            }
        }
        best.map(|(o, _)| o)
    }

    fn cost(&self, p: &Plane, o: Key, a: Key) -> Option<f64> {
        let (mut near, mut floating, mut covering) = (i32::MAX, 0, 0);
        for z in o.2..o.2 + p.height {
            for x in o.0..o.0 + p.width {
                if self.taken.contains(&(x, o.1, z)) {
                    return None;
                }
                near = near.min((x - a.0).abs() + (o.1 - a.1).abs() + (z - a.2).abs());
                floating += i32::from(o.1 > 0 && !self.taken.contains(&(x, o.1 - 1, z)));
                covering += i32::from(self.floors.contains(&(x, o.1 - 1, z)));
            }
        }
        let wide = self.hi.0.max(o.0 + p.width - 1) as i64 - self.lo.0.min(o.0) as i64;
        let deep = self.hi.2.max(o.2 + p.height - 1) as i64 - self.lo.2.min(o.2) as i64;
        Some(near as f64 * 3.0 + o.1 as f64 * 0.6 + floating as f64 / (p.width * p.height) as f64 * 2.0 + covering as f64 * 1.5 + (wide + deep) as f64 * 0.25)
    }
}
