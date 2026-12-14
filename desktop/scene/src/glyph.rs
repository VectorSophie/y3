//! Typeset formulas as triangles in em space (y down), from the display list: MathJax's
//! STIX Two paths, rules, and Korean runs outlined from Pretendard Medium. Vector, so a
//! face's inscription stays sharp at any zoom and is occluded like the face itself.
use crate::bridge::Ts;
use lyon_tessellation::path::Path;
use lyon_tessellation::path::math::point;
use lyon_tessellation::{BuffersBuilder, FillOptions, FillRule, FillTessellator, FillVertex, VertexBuffers};
use std::collections::HashMap;

static PRETENDARD: &[u8] = include_bytes!("../../fonts/Pretendard-Medium.otf");

#[derive(Default)]
pub struct Glyphs {
    cache: HashMap<usize, std::rc::Rc<Vec<[f32; 2]>>>,
}

impl Glyphs {
    /// Valid while the scene that owns `ts` is alive: cleared when the scene changes.
    pub fn clear(&mut self) {
        self.cache.clear();
    }

    pub fn get(&mut self, ts: &Ts) -> std::rc::Rc<Vec<[f32; 2]>> {
        self.cache.entry(ts as *const Ts as usize).or_insert_with(|| std::rc::Rc::new(tessellate(ts))).clone()
    }
}

fn tessellate(ts: &Ts) -> Vec<[f32; 2]> {
    let mut b = Path::builder();
    for op in &ts.ops {
        let m = op.m;
        let at = |x: f32, y: f32| point(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
        match op.k.as_str() {
            "path" => svg(op.d.as_deref().unwrap_or(""), &mut b, &at),
            "rect" => {
                let (x, y, w, h) = (op.x.unwrap_or(0.0), op.y.unwrap_or(0.0), op.w.unwrap_or(0.0), op.h.unwrap_or(0.0));
                b.begin(at(x, y));
                b.line_to(at(x + w, y));
                b.line_to(at(x + w, y + h));
                b.line_to(at(x, y + h));
                b.end(true);
            }
            _ => korean(op.s.as_deref().unwrap_or(""), &mut b, &at),
        }
    }
    let path = b.build();
    let mut out: VertexBuffers<[f32; 2], u32> = VertexBuffers::new();
    let ok = FillTessellator::new().tessellate_path(
        &path,
        &FillOptions::tolerance(0.004).with_fill_rule(FillRule::NonZero),
        &mut BuffersBuilder::new(&mut out, |v: FillVertex| v.position().to_array()),
    );
    if ok.is_err() {
        return Vec::new();
    }
    out.indices.iter().map(|&i| out.vertices[i as usize]).collect()
}

fn svg(d: &str, b: &mut lyon_tessellation::path::path::Builder, at: &dyn Fn(f32, f32) -> lyon_tessellation::path::math::Point) {
    use svgtypes::SimplePathSegment as S;
    let mut open = false;
    for seg in svgtypes::SimplifyingPathParser::from(d).flatten() {
        match seg {
            S::MoveTo { x, y } => {
                if open {
                    b.end(true);
                }
                b.begin(at(x as f32, y as f32));
                open = true;
            }
            S::LineTo { x, y } => {
                b.line_to(at(x as f32, y as f32));
            }
            S::Quadratic { x1, y1, x, y } => {
                b.quadratic_bezier_to(at(x1 as f32, y1 as f32), at(x as f32, y as f32));
            }
            S::CurveTo { x1, y1, x2, y2, x, y } => {
                b.cubic_bezier_to(at(x1 as f32, y1 as f32), at(x2 as f32, y2 as f32), at(x as f32, y as f32));
            }
            S::ClosePath => {
                if open {
                    b.end(true);
                    open = false;
                }
            }
        }
    }
    if open {
        b.end(true);
    }
}

// A Korean run: an em tall, its baseline at the origin; Hangul needs no shaping.
fn korean(s: &str, b: &mut lyon_tessellation::path::path::Builder, at: &dyn Fn(f32, f32) -> lyon_tessellation::path::math::Point) {
    let Ok(face) = ttf_parser::Face::parse(PRETENDARD, 0) else { return };
    let em = face.units_per_em() as f32;
    let mut pen = 0.0;
    for c in s.chars() {
        let Some(g) = face.glyph_index(c) else {
            pen += 0.5;
            continue;
        };
        let mut o = Outline { b: &mut *b, at, pen, em, open: false };
        face.outline_glyph(g, &mut o);
        if o.open {
            o.b.end(true);
        }
        pen += face.glyph_hor_advance(g).unwrap_or(0) as f32 / em;
    }
}

struct Outline<'a, 'b> {
    b: &'a mut lyon_tessellation::path::path::Builder,
    at: &'b dyn Fn(f32, f32) -> lyon_tessellation::path::math::Point,
    pen: f32,
    em: f32,
    open: bool,
}

impl Outline<'_, '_> {
    fn p(&self, x: f32, y: f32) -> lyon_tessellation::path::math::Point {
        (self.at)(self.pen + x / self.em, -y / self.em)
    }
}

impl ttf_parser::OutlineBuilder for Outline<'_, '_> {
    fn move_to(&mut self, x: f32, y: f32) {
        if self.open {
            self.b.end(true);
        }
        let p = self.p(x, y);
        self.b.begin(p);
        self.open = true;
    }
    fn line_to(&mut self, x: f32, y: f32) {
        let p = self.p(x, y);
        self.b.line_to(p);
    }
    fn quad_to(&mut self, x1: f32, y1: f32, x: f32, y: f32) {
        let (c, p) = (self.p(x1, y1), self.p(x, y));
        self.b.quadratic_bezier_to(c, p);
    }
    fn curve_to(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) {
        let (c1, c2, p) = (self.p(x1, y1), self.p(x2, y2), self.p(x, y));
        self.b.cubic_bezier_to(c1, c2, p);
    }
    fn close(&mut self) {
        if self.open {
            self.b.end(true);
            self.open = false;
        }
    }
}
