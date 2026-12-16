//! A program as a building: the engine's view, put in place. Coordinates are display
//! only; each cube knows the cell it draws, and an edit names that cell, not a place.
use crate::geometry::{Key, P};
use crate::massing::compose;
use crate::math::Typesetter;
use crate::routes::{Route, routes};
use crate::view::{Diagnostic, Execution, Jump, Math, PlaneKind, System, Thread, View};
use std::collections::{HashMap, HashSet};

#[derive(Clone, Debug, Default)]
pub struct Scene {
    pub cubes: Vec<Cube>,
    pub blanks: Vec<Blank>,
    pub floors: Vec<Floor>,
    pub routes: Vec<Route>,
    /// The heights anything stands at, lowest first.
    pub levels: Vec<f32>,
    /// The cube each step ran, by step (from 1); None for a blank.
    pub path: Vec<Option<usize>>,
    /// How each step came to its cell, by step (from 1).
    pub jumps: Vec<Option<Jump>>,
    pub executions: HashMap<u32, Execution>,
    pub threads: Vec<Thread>,
    pub systems: Vec<System>,
    pub output: Vec<String>,
    pub status: Option<String>,
    pub diagnostics: Vec<Diagnostic>,
}

#[derive(Clone, Debug)]
pub struct Cube {
    /// The cell's identity, kept across edits (its place, for a program not open for editing).
    pub id: String,
    pub plane: String,
    pub x: i32,
    pub y: i32,
    pub at: [f32; 3],
    pub kind: PlaneKind,
    pub text: String,
    /// Where its sentence is in the source; None for a cell of another file.
    pub range: Option<[u32; 4]>,
    pub visits: Vec<u32>,
    pub math: Option<Math>,
    pub temporal: bool,
    pub space: Vec<String>,
    pub time: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct Blank {
    pub plane: String,
    pub x: i32,
    pub y: i32,
    pub at: [f32; 3],
}

#[derive(Clone, Debug)]
pub struct Floor {
    pub plane: String,
    pub kind: PlaneKind,
    pub title: String,
    pub signature: Option<String>,
    pub y: f32,
    pub rect: [f32; 4], // x0, z0, x1, z1
    pub label: String,
}

impl Scene {
    pub fn new(view: View) -> Self {
        let mut s = Self::default();
        let origins = compose(&view);
        let mut filled: HashSet<Key> = HashSet::new();
        let mut place: HashMap<(&str, i32, i32), (Key, Option<usize>)> = HashMap::new();
        for p in &view.planes {
            let o = origins[p.key.as_str()];
            let y0 = o.1 + p.z;
            for (y, row) in p.cells.iter().enumerate() {
                for (x, c) in row.iter().enumerate() {
                    let (x, y) = (x as i32, y as i32);
                    let k = (o.0 + x, y0, o.2 + y);
                    let at = [k.0 as f32, k.1 as f32, k.2 as f32];
                    s.levels.push(at[1]);
                    let cube = c.text.as_ref().map(|text| {
                        filled.insert(k);
                        s.cubes.push(Cube {
                            id: c.id.clone().unwrap_or_else(|| format!("{}:{x},{y}", p.key)),
                            plane: p.key.clone(), x, y, at, kind: p.kind, text: text.clone(), range: c.range, visits: c.visits.clone(),
                            math: c.math.clone(), temporal: c.temporal, space: c.space.clone(), time: c.time.clone(),
                        });
                        s.cubes.len() - 1
                    });
                    // A blank (·) is still a cell; VOID is not drawn at all and is not listed.
                    if cube.is_none() && c.range.is_some() {
                        s.blanks.push(Blank { plane: p.key.clone(), x, y, at });
                    }
                    place.insert((&p.key, x, y), (k, cube));
                }
            }
            s.floors.push(Floor {
                plane: p.key.clone(), kind: p.kind, title: p.title.clone(), signature: p.signature.clone(), y: y0 as f32,
                rect: [o.0 as f32, o.2 as f32, (o.0 + p.width) as f32, (o.2 + p.height) as f32], label: p.label.clone(),
            });
        }
        s.levels.sort_by(f32::total_cmp);
        s.levels.dedup();
        let find = |v: &crate::view::Visit| place.get(&(v.plane.as_str(), v.x, v.y)).copied();
        s.path = view.path.iter().map(|v| find(v).and_then(|p| p.1)).collect();
        s.routes = routes(&view, |v| find(v).map(|(k, _)| -> P { [k.0 as f64, k.1 as f64, k.2 as f64] }), &filled);
        s.executions = view.executions.into_iter().map(|e| (e.step, e)).collect();
        s.jumps = view.path.iter().map(|v| v.jump).collect();
        s.threads = view.threads;
        s.systems = view.systems;
        s.output = view.output;
        s.status = view.status;
        s.diagnostics = view.diagnostics;
        s
    }

    pub fn steps(&self) -> u32 {
        self.path.len() as u32
    }

    /// The floor index (0 = lowest) of a lattice height.
    pub fn level(&self, y: f32) -> usize {
        self.levels.iter().position(|l| (l - y).abs() < 1e-3).unwrap_or(0)
    }

    /// The execution a cube shows: its latest at or before `t` (None: never ran by then).
    pub fn instance(&self, cube: &Cube, t: u32) -> Option<&Execution> {
        let ran = cube.visits.partition_point(|s| *s <= t);
        cube.visits[..ran].iter().rev().find_map(|s| self.executions.get(s))
    }

    /// The cube that ran at a step.
    pub fn ran(&self, step: u32) -> Option<usize> {
        *self.path.get((step as usize).checked_sub(1)?)?
    }

    /// The solver's systems a cell had a part in: it stated one of the constraints, or a
    /// relation through time joins it to a cell that did.
    pub fn systems_of(&self, cube: &Cube) -> impl Iterator<Item = &System> {
        let mut steps: HashSet<u32> = cube.visits.iter().copied().collect();
        for t in &self.threads {
            if cube.visits.contains(&t.from) || cube.visits.contains(&t.to) {
                steps.extend([t.from, t.to]);
            }
        }
        self.systems.iter().filter(move |s| s.steps.iter().any(|k| steps.contains(k)))
    }

    /// Sets what the building shows when it appears, so the first frame does not wait.
    pub fn warm(&self, type_: &mut Typesetter) {
        for f in &self.floors {
            type_.set(&f.label);
        }
        for c in &self.cubes {
            let math = c.math.iter().flat_map(|m| [&m.glyph, &m.compact, &m.expanded]);
            let now = self.instance(c, u32::MAX).into_iter().flat_map(|e| e.instance.iter().chain(&e.context).chain([&e.heading]));
            for tex in math.chain(&c.space).chain(&c.time).chain(now) {
                type_.set(tex);
            }
        }
    }
}
