//! An orthographic orbit camera (axonometric by default) and picking by ray.
use crate::mesh::{Mesh, cross, dot, norm};

#[derive(Clone, Debug)]
pub struct Camera {
    pub yaw: f32,   // radians about +y; 0 looks from +z
    pub pitch: f32, // radians above the horizon
    pub target: [f32; 3],
    pub ppu: f32, // pixels per lattice unit
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Hit {
    Cube(usize),
    Route(usize),
}

const R: f32 = 400.0; // depth range either side of the target

impl Default for Camera {
    fn default() -> Self {
        Self { yaw: 0.62, pitch: 0.58, target: [0.0; 3], ppu: 60.0 }
    }
}

impl Camera {
    /// Looking direction, screen right, screen up.
    pub fn basis(&self) -> ([f32; 3], [f32; 3], [f32; 3]) {
        let (sy, cy, sp, cp) = (self.yaw.sin(), self.yaw.cos(), self.pitch.sin(), self.pitch.cos());
        let fwd = [-cp * sy, -sp, -cp * cy];
        let right = norm(cross(fwd, [0.0, 1.0, 0.0]));
        let up = cross(right, fwd);
        (fwd, right, up)
    }

    /// Rows of the view-projection: clip = (r0·p, r1·p, r2·p, 1), depth in [0, 1].
    pub fn rows(&self, w: f32, h: f32) -> [[f32; 4]; 3] {
        let (f, r, u) = self.basis();
        let (sx, sy) = (2.0 * self.ppu / w, 2.0 * self.ppu / h);
        let t = self.target;
        [
            [r[0] * sx, r[1] * sx, r[2] * sx, -dot(r, t) * sx],
            [u[0] * sy, u[1] * sy, u[2] * sy, -dot(u, t) * sy],
            [f[0] / (2.0 * R), f[1] / (2.0 * R), f[2] / (2.0 * R), 0.5 - dot(f, t) / (2.0 * R)],
        ]
    }

    pub fn orbit(&mut self, dx: f32, dy: f32) {
        self.yaw -= dx * 0.008;
        self.pitch = (self.pitch + dy * 0.008).clamp(-1.55, 1.5707);
    }

    pub fn pan(&mut self, dx: f32, dy: f32) {
        let (_, r, u) = self.basis();
        for i in 0..3 {
            self.target[i] += (-r[i] * dx + u[i] * dy) / self.ppu;
        }
    }

    /// Zoom by `k`, keeping the point under (x, y) where it is.
    pub fn zoom(&mut self, k: f32, x: f32, y: f32, w: f32, h: f32) {
        let (_, r, u) = self.basis();
        let (ox, oy) = (x - w / 2.0, -(y - h / 2.0));
        let before = self.ppu;
        self.ppu = (self.ppu * k).clamp(6.0, 1200.0);
        let (dx, dy) = (ox / before - ox / self.ppu, oy / before - oy / self.ppu);
        for i in 0..3 {
            self.target[i] += r[i] * dx + u[i] * dy;
        }
    }

    /// The whole drawing in view, centred.
    pub fn fit(&mut self, lo: [f32; 3], hi: [f32; 3], w: f32, h: f32) {
        let (_, r, u) = self.basis();
        let (mut a, mut b) = ([f32::MAX; 2], [f32::MIN; 2]);
        for k in 0..8 {
            let p = [if k & 1 != 0 { hi[0] } else { lo[0] }, if k & 2 != 0 { hi[1] } else { lo[1] }, if k & 4 != 0 { hi[2] } else { lo[2] }];
            let q = [dot(p, r), dot(p, u)];
            for i in 0..2 {
                a[i] = a[i].min(q[i]);
                b[i] = b[i].max(q[i]);
            }
        }
        self.ppu = ((w - 60.0) / (b[0] - a[0]).max(0.1)).min((h - 80.0) / (b[1] - a[1]).max(0.1)).clamp(6.0, 240.0);
        let (cx, cy) = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0);
        // The target on the drawing's centre plane, so orbiting turns about the middle.
        let mid = [(lo[0] + hi[0]) / 2.0, (lo[1] + hi[1]) / 2.0, (lo[2] + hi[2]) / 2.0];
        let (mr, mu) = (dot(mid, r), dot(mid, u));
        for i in 0..3 {
            self.target[i] = mid[i] + r[i] * (cx - mr) + u[i] * (cy - mu);
        }
    }

    /// The ray under (x, y): origin far in front, and direction.
    pub fn ray(&self, x: f32, y: f32, w: f32, h: f32) -> ([f32; 3], [f32; 3]) {
        let (f, r, u) = self.basis();
        let (dx, dy) = ((x - w / 2.0) / self.ppu, -(y - h / 2.0) / self.ppu);
        (std::array::from_fn(|i| self.target[i] + r[i] * dx + u[i] * dy - f[i] * R), f)
    }

    /// Where the ray under (x, y) meets the level plane at height `y0`.
    pub fn on_level(&self, x: f32, y: f32, w: f32, h: f32, y0: f32) -> Option<[f32; 3]> {
        let (o, d) = self.ray(x, y, w, h);
        (d[1].abs() > 1e-4).then(|| {
            let t = (y0 - o[1]) / d[1];
            std::array::from_fn(|i| o[i] + d[i] * t)
        })
    }

    /// What is drawn under (x, y): the nearest cube or route.
    pub fn pick(&self, mesh: &Mesh, x: f32, y: f32, w: f32, h: f32) -> Option<Hit> {
        let (o, f) = self.ray(x, y, w, h);
        let mut best: Option<(f32, Hit)> = None;
        for (i, lo, hi) in &mesh.boxes {
            let (mut t0, mut t1) = (0.0f32, f32::MAX);
            for k in 0..3 {
                if f[k].abs() < 1e-9 {
                    if o[k] < lo[k] || o[k] > hi[k] {
                        t1 = -1.0;
                    }
                    continue;
                }
                let (a, b) = ((lo[k] - o[k]) / f[k], (hi[k] - o[k]) / f[k]);
                t0 = t0.max(a.min(b));
                t1 = t1.min(a.max(b));
            }
            if t0 <= t1 && best.is_none_or(|(t, _)| t0 < t) {
                best = Some((t0, Hit::Cube(*i)));
            }
        }
        for (i, pts, width) in &mesh.paths {
            for s in pts.windows(2) {
                if let Some(t) = ray_segment(o, f, s[0], s[1], width / 2.0 + 3.0 / self.ppu) {
                    if best.is_none_or(|(b, _)| t < b) {
                        best = Some((t, Hit::Route(*i)));
                    }
                }
            }
        }
        best.map(|(_, h)| h)
    }
}

// Where the ray passes within `r` of segment ab: the distance along the ray.
fn ray_segment(o: [f32; 3], d: [f32; 3], a: [f32; 3], b: [f32; 3], r: f32) -> Option<f32> {
    let ab: [f32; 3] = std::array::from_fn(|i| b[i] - a[i]);
    let ao: [f32; 3] = std::array::from_fn(|i| o[i] - a[i]);
    let (aa, ad, dd) = (dot(ab, ab), dot(ab, d), dot(d, d));
    let den = aa * dd - ad * ad;
    let s = if den.abs() < 1e-9 { 0.0 } else { ((dot(ab, ao) * dd - ad * dot(d, ao)) / den).clamp(0.0, 1.0) };
    let p: [f32; 3] = std::array::from_fn(|i| a[i] + ab[i] * s);
    let t = dot(std::array::from_fn(|i| p[i] - o[i]), d) / dd;
    let q: [f32; 3] = std::array::from_fn(|i| o[i] + d[i] * t - p[i]);
    (dot(q, q).sqrt() <= r && t > 0.0).then_some(t)
}
