//! Mathematics for the faces: TeX in, triangles out. math-core reads the TeX, formel lays
//! it out with STIX Two Math's own MATH table, and the outlines are filled once, in em
//! space. Vector, so an inscription stays sharp at any zoom and is hidden like the face it
//! is on. Korean runs are Pretendard Medium, boxes of their true advance in the layout.
use formel::host::Fragment;
use formel::shaper::Shaper;
use formel::standalone::{MathDocument, StyleOptions};
pub use lyon_tessellation::path::Path;
use lyon_tessellation::path::math::{Point, point};
use lyon_tessellation::path::path::Builder as PathBuilder;
use lyon_tessellation::{BuffersBuilder, FillOptions, FillRule, FillTessellator, FillVertex, VertexBuffers};
use math_core::{LatexToMathML, MathDisplay};
use std::collections::HashMap;
use std::fmt::Write;
use std::sync::Arc;
use ttf_parser::{Face, GlyphId};

static STIX: &[u8] = include_bytes!("../../fonts/STIXTwoMath-Regular.otf");
static PRETENDARD: &[u8] = include_bytes!("../../fonts/Pretendard-Medium.otf");
/// A Korean run's box: an em of Hangul, as it stands on the baseline.
const RISE: f32 = 0.9;
const DROP: f32 = 0.16;

/// A typeset formula in em units, y down, origin at the top left: its outline, and the
/// same filled with triangles.
#[derive(Debug, Default)]
pub struct Formula {
    pub w: f32,
    pub h: f32,
    pub outline: Path,
    pub tris: Vec<[f32; 2]>,
}

/// Sets formulas, each once.
pub struct Typesetter {
    tex: LatexToMathML,
    math: Shaper,
    stix: Face<'static>,
    korean: Face<'static>,
    cache: HashMap<String, Option<Arc<Formula>>>,
}

impl Default for Typesetter {
    fn default() -> Self {
        Self {
            tex: LatexToMathML::new(Default::default(), vec![]).expect("no macros to fail"),
            math: Shaper::from_static(STIX, 0).expect("STIX Two Math has a MATH table"),
            stix: Face::parse(STIX, 0).expect("the font is whole"),
            korean: Face::parse(PRETENDARD, 0).expect("the font is whole"),
            cache: HashMap::new(),
        }
    }
}

impl Typesetter {
    /// The formula set, or None where the TeX means nothing to the reader.
    pub fn set(&mut self, tex: &str) -> Option<Arc<Formula>> {
        if let Some(hit) = self.cache.get(tex) {
            return hit.clone();
        }
        // ponytail: dropped whole when it grows large; a run's own formulas are re-set in milliseconds
        if self.cache.len() > 20_000 {
            self.cache.clear();
        }
        let set = self.typeset(tex).map(Arc::new);
        self.cache.insert(tex.into(), set.clone());
        set
    }

    fn typeset(&self, tex: &str) -> Option<Formula> {
        let (source, words) = take_words(tex);
        let mut ml = self.tex.convert_with_local_state(&source, MathDisplay::Inline).ok()?.mathml;
        for (i, run) in words.iter().enumerate() {
            let set = if run.chars().any(is_hangul) {
                format!("<mspace class=\"{i}\" width=\"{}em\" height=\"{RISE}em\" depth=\"{DROP}em\"/>", self.advance(run))
            } else {
                format!("<mtext>{}</mtext>", escape(run))
            };
            ml = ml.replacen(&format!("<mtext>{}</mtext>", mark(i)), &set, 1);
        }
        // \triangleright is the small triangle in TeX's own fonts; math-core takes the large one.
        let ml = ml.replace('▷', "▹");
        let doc = formel::mathmlparser::parse(ml.as_bytes()).ok()?;
        let root = doc.root()?;
        let set = formel::layout(&doc, &self.math, StyleOptions { font_size: 1.0, ..Default::default() });
        let mut path = Path::builder();
        self.draw(&doc, &set.layouts, &words, root, [0.0, 0.0], &mut path);
        let size = set.layouts[&root].size;
        let outline = path.build();
        Some(Formula { w: size.width, h: size.height, tris: fill(&outline), outline })
    }

    fn draw(&self, doc: &MathDocument, layouts: &Layouts, words: &[String], node: usize, from: [f32; 2], out: &mut PathBuilder) {
        let Some(l) = layouts.get(&node) else { return };
        let [x, y] = [from[0] + l.location.x, from[1] + l.location.y];
        for f in &l.fragments {
            match f {
                Fragment::Glyphs { origin, font_size, glyphs } => {
                    for g in glyphs {
                        outline(&self.stix, GlyphId(g.glyph as u16), [x + origin.x + g.offset.x, y + origin.y + g.offset.y], *font_size, out);
                    }
                }
                Fragment::Rule(r) | Fragment::DashedRule(r) => {
                    let (x, y) = (x + r.origin.x, y + r.origin.y);
                    out.begin(point(x, y));
                    out.line_to(point(x + r.size.width, y));
                    out.line_to(point(x + r.size.width, y + r.size.height));
                    out.line_to(point(x, y + r.size.height));
                    out.end(true);
                }
                Fragment::Line { .. } => {} // \cancel: the notation has none
            }
        }
        if let Some(run) = doc.attribute(node, "class").and_then(|i| words.get(i.parse::<usize>().ok()?)) {
            // In a script its box is smaller, and so is it.
            let (mut pen, em) = (x, l.size.width / self.advance(run).max(1e-3));
            for c in run.chars() {
                if let Some(g) = self.korean.glyph_index(c) {
                    outline(&self.korean, g, [pen, y + l.baseline], em, out);
                }
                pen += self.advance(c.encode_utf8(&mut [0; 4])) * em;
            }
        }
        for &c in &doc.node(node).children {
            self.draw(doc, layouts, words, c, [x, y], out);
        }
    }

    // Hangul needs no shaping: a run is as wide as its characters.
    fn advance(&self, s: &str) -> f32 {
        let em = self.korean.units_per_em() as f32;
        s.chars().map(|c| self.korean.glyph_index(c).and_then(|g| self.korean.glyph_hor_advance(g)).map_or(0.6, |a| a as f32 / em)).sum()
    }
}

type Layouts = HashMap<usize, formel::host::NodeLayout>;

fn is_hangul(c: char) -> bool {
    matches!(c, '\u{1100}'..='\u{11ff}' | '\u{3130}'..='\u{318f}' | '\u{ac00}'..='\u{d7a3}')
}

fn mark(i: usize) -> String {
    format!("w{i}w")
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace(' ', "\u{a0}")
}

/// `\text{…}` is literal in the notation (it holds no braces), so what TeX would read into
/// it, % or _ or $, never reaches TeX: each is a mark here and put back in the MathML.
fn take_words(tex: &str) -> (String, Vec<String>) {
    let tex = bare_relations(tex);
    let (mut out, mut rest, mut words) = (String::new(), tex.as_str(), Vec::new());
    while let Some((before, after)) = rest.split_once("\\text{") {
        let Some((word, next)) = after.split_once('}') else { break };
        let _ = write!(out, "{before}\\text{{{}}}", mark(words.len()));
        words.push(word.to_string());
        rest = next;
    }
    (out + rest, words)
}

/// `\mathrel{…}` without its wrapper. What the notation puts in one, a relation with a mark
/// over it, is already spaced as a relation; math-core would space it twice over, and bare
/// braces would make it an ordinary symbol.
fn bare_relations(tex: &str) -> String {
    let (mut out, mut rest) = (String::new(), tex);
    while let Some((before, after)) = rest.split_once("\\mathrel{") {
        let mut depth = 1;
        let end = after.find(|c| {
            depth += i32::from(c == '{') - i32::from(c == '}');
            depth == 0
        });
        let Some(end) = end else { break };
        out += before;
        out += &after[..end];
        rest = &after[end + 1..];
    }
    out + rest
}

fn fill(path: &Path) -> Vec<[f32; 2]> {
    let mut out: VertexBuffers<[f32; 2], u32> = VertexBuffers::new();
    let mut sink = BuffersBuilder::new(&mut out, |v: FillVertex| v.position().to_array());
    if FillTessellator::new().tessellate_path(path, &FillOptions::tolerance(0.004).with_fill_rule(FillRule::NonZero), &mut sink).is_err() {
        return Vec::new();
    }
    out.indices.iter().map(|&i| out.vertices[i as usize]).collect()
}

fn outline(face: &Face, glyph: GlyphId, at: [f32; 2], em: f32, out: &mut PathBuilder) {
    let mut o = Outline { out, at, scale: em / face.units_per_em() as f32, open: false };
    face.outline_glyph(glyph, &mut o);
    ttf_parser::OutlineBuilder::close(&mut o);
}

struct Outline<'a> {
    out: &'a mut PathBuilder,
    at: [f32; 2],
    scale: f32,
    open: bool,
}

impl Outline<'_> {
    fn p(&self, x: f32, y: f32) -> Point {
        point(self.at[0] + x * self.scale, self.at[1] - y * self.scale)
    }
}

impl ttf_parser::OutlineBuilder for Outline<'_> {
    fn move_to(&mut self, x: f32, y: f32) {
        self.close();
        self.out.begin(self.p(x, y));
        self.open = true;
    }
    fn line_to(&mut self, x: f32, y: f32) {
        self.out.line_to(self.p(x, y));
    }
    fn quad_to(&mut self, x1: f32, y1: f32, x: f32, y: f32) {
        self.out.quadratic_bezier_to(self.p(x1, y1), self.p(x, y));
    }
    fn curve_to(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) {
        self.out.cubic_bezier_to(self.p(x1, y1), self.p(x2, y2), self.p(x, y));
    }
    fn close(&mut self) {
        if self.open {
            self.out.end(true);
            self.open = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(tex: &str) -> Arc<Formula> {
        Typesetter::default().set(tex).unwrap_or_else(|| panic!("{tex} is not set"))
    }

    // The ink: how far it reaches on each side.
    fn ink(f: &Formula) -> [f32; 4] {
        f.tris.iter().fold([f32::MAX, f32::MAX, f32::MIN, f32::MIN], |b, p| [b[0].min(p[0]), b[1].min(p[1]), b[2].max(p[0]), b[3].max(p[1])])
    }

    #[test]
    fn sets_the_notation() {
        for tex in [
            r"\text{수} \gets \alpha,\ \alpha \in \mathbb{Z}", r"α_{1} \mathrel{\overset{!}{=}} 2\,α_{1} - 3", r"t_{\text{점등}}^{+}", r"(d, u) \gets (\hat{\mathbf{x}}, \hat{\mathbf{z}})",
            r"\begin{bmatrix}1 & 1\\3 & -5\end{bmatrix}\begin{bmatrix}α_{1}\\α_{2}\end{bmatrix} = \begin{bmatrix}16\\0\end{bmatrix} \qquad \therefore\ (α_{1}, α_{2}) = (10, 6),\ |S| = 1",
            r"\circlearrowright_{i}", r"S = \varnothing", r"\Diamond\; \hookleftarrow", r"\Delta^{\div} n", r"\frac{\text{합}}{2^{n}}", r"\operatorname{trunc}(\mathit{ab} / 2)", r"\blacksquare", r"\updownarrow",
        ] {
            let f = set(tex);
            let [x0, y0, x1, y1] = ink(&f);
            assert!(!f.tris.is_empty(), "{tex}: nothing drawn");
            // Every face scales a formula by its box, so ink outside it would cross the edge.
            assert!(x0 > -0.08 && y0 > -0.08 && x1 < f.w + 0.08 && y1 < f.h + 0.08, "{tex}: ink {:?} outside {} x {}", [x0, y0, x1, y1], f.w, f.h);
        }
    }

    #[test]
    fn korean_in_a_script_is_script_sized() {
        let tall = |f: &Formula| { let [_, y0, _, y1] = ink(f); y1 - y0 };
        assert!(tall(&set(r"x_{\text{점등}}")) < 1.3 * tall(&set(r"\text{점등}")));
        assert!(set(r"x_{\text{점등}}").w < set(r"x\text{점등}").w - 0.3);
    }

    #[test]
    fn an_imposed_relation_is_spaced_as_one() {
        let plain = set("a = b").w;
        for tex in [r"a \mathrel{\overset{!}{=}} b", r"a \mathrel{\overset{!}{\le}} b"] {
            assert!((set(tex).w - plain).abs() < 0.06, "{tex}: {} against {plain}", set(tex).w);
        }
        assert!((set(r"\text{합} \mathrel{\overset{!}{=}} 16").w - set(r"\text{합} = 16").w).abs() < 0.06);
    }

    #[test]
    fn words_are_literal() {
        for word in ["50% a_b $x$ #1 & <i>", "“글”", "한글 50%"] {
            assert!(set(&format!("\\text{{{word}}}")).w > 1.5, "{word}");
        }
        assert!(Typesetter::default().set(r"\nosuchcommand{x}").is_none());
    }
}
