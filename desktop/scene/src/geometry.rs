//! Points on the lattice: x east, y up, z south.
pub type P = [f64; 3];
pub type Key = (i32, i32, i32);

pub const UP: P = [0.0, 1.0, 0.0];

pub fn add(a: P, b: P) -> P {
    [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
}
pub fn sub(a: P, b: P) -> P {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
pub fn mul(a: P, s: f64) -> P {
    [a[0] * s, a[1] * s, a[2] * s]
}
/// `a` moved `s` along `d`.
pub fn along(a: P, d: P, s: f64) -> P {
    add(a, mul(d, s))
}
pub fn lerp(a: P, b: P, t: f64) -> P {
    along(a, sub(b, a), t)
}
pub fn dot(a: P, b: P) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
pub fn distance(a: P, b: P) -> f64 {
    let d = sub(a, b);
    dot(d, d).sqrt()
}
pub fn unit(a: P) -> P {
    let l = dot(a, a).sqrt();
    if l == 0.0 { a } else { mul(a, 1.0 / l) }
}
/// The lattice cell a point is in.
pub fn cell(p: P) -> Key {
    (p[0].floor() as i32, p[1].floor() as i32, p[2].floor() as i32)
}

/// Repeated points and points on a straight run removed.
pub fn clean(points: &[P]) -> Vec<P> {
    let mut out: Vec<P> = Vec::new();
    for p in points {
        if out.last().is_none_or(|q| distance(*q, *p) > 1e-4) {
            out.push(*p);
        }
    }
    for i in (1..out.len().saturating_sub(1)).rev() {
        if dot(unit(sub(out[i], out[i - 1])), unit(sub(out[i + 1], out[i]))) > 0.9999 {
            out.remove(i);
        }
    }
    out
}

/// Level corners cut at 45°; folds up and down stay square.
pub fn chamfer(points: &[P], c: f64) -> Vec<P> {
    let p = clean(points);
    if p.len() < 3 {
        return p;
    }
    let mut out = vec![p[0]];
    for w in p.windows(3) {
        let [a, q, b] = [w[0], w[1], w[2]];
        let level = (a[1] - q[1]).abs() < 1e-4 && (b[1] - q[1]).abs() < 1e-4;
        let k = if level { c.min(distance(a, q) / 2.0).min(distance(q, b) / 2.0) } else { 0.0 };
        if k == 0.0 {
            out.push(q);
        } else {
            out.push(along(q, unit(sub(a, q)), k));
            out.push(along(q, unit(sub(b, q)), k));
        }
    }
    out.push(p[p.len() - 1]);
    out
}

/// Pieces of a route, for a band that is dashed (a relation left open).
pub fn dashes(points: &[P], on: f64, off: f64) -> Vec<Vec<P>> {
    let mut out = Vec::new();
    let (mut piece, mut drawing, mut left) = (vec![points[0]], true, on);
    for w in points.windows(2) {
        let (mut a, b) = (w[0], w[1]);
        while distance(a, b) > 1e-6 {
            let step = left.min(distance(a, b));
            let p = along(a, unit(sub(b, a)), step);
            if drawing {
                piece.push(p);
            }
            left -= step;
            a = p;
            if left <= 1e-6 {
                let done = std::mem::replace(&mut piece, vec![p]);
                if drawing {
                    out.push(done);
                }
                drawing = !drawing;
                left = if drawing { on } else { off };
            }
        }
    }
    if drawing && piece.len() > 1 {
        out.push(piece);
    }
    out
}

/// A flat band folds cleanly between a level run and a vertical one only when the level
/// runs at both ends of the vertical are parallel: the crease is then across the band.
/// Where they are not, a short stub continues the run before the rise (or anticipates the
/// run after a drop), so the turn in plan happens on a level corner, which is cut flat.
pub fn folds(path: &[P], stub: f64) -> Vec<P> {
    let mut pts = clean(path);
    let level = |a: P, b: P| (a[1] - b[1]).abs() < 1e-4;
    let plan = |a: P, b: P| unit([b[0] - a[0], 0.0, b[2] - a[2]]);
    let mut i = 1;
    while i + 2 < pts.len() {
        let [a, p, q, b] = [pts[i - 1], pts[i], pts[i + 1], pts[i + 2]];
        if level(a, p) && level(q, b) && !level(p, q) {
            let (before, after) = (plan(a, p), plan(q, b));
            if dot(before, after).abs() <= 0.999 {
                if q[1] > p[1] {
                    pts.insert(i + 2, along(q, before, stub)); // rising: carry on, then turn
                } else {
                    pts.insert(i, along(p, after, -stub)); // dropping: turn, then fall in line
                }
                i += 1;
            }
        }
        i += 1;
    }
    pts
}

/// A paradox: the route cut across the middle of its longest run, the far part shifted
/// sideways, out of line with the near one.
pub fn fracture(path: &[P]) -> (Vec<P>, Vec<P>) {
    let pts = clean(path);
    let mut at = 0;
    for i in 1..pts.len().saturating_sub(1) {
        if distance(pts[i], pts[i + 1]) > distance(pts[at], pts[at + 1]) {
            at = i;
        }
    }
    let (a, b) = (pts[at], pts[at + 1]);
    let dir = unit(sub(b, a));
    let (mid, half) = (lerp(a, b, 0.5), (distance(a, b) / 4.0).min(0.22));
    let shift = if dir[1].abs() > 0.9 { [0.18, 0.0, 0.0] } else { [0.0, 0.22, 0.0] };
    let mut near = pts[..=at].to_vec();
    near.push(along(mid, dir, -half));
    let mut far = vec![add(along(mid, dir, half), shift)];
    let rest = &pts[at + 1..];
    far.extend(rest.iter().enumerate().map(|(i, p)| if i + 1 < rest.len() { add(*p, shift) } else { *p }));
    (near, far)
}
