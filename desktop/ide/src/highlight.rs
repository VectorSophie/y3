//! Colour for the source: the engine's own tokens, so nothing here reads Y3. They arrive
//! with each answer; until the next one, an edit moves the marks after it along.
use crate::gpui::*;
use gpui_kit::component::input::{EditorState, FoldRange, HighlightStyleResolver, InputEdit, InputHighlighter, Position, Rope, RopeExt};
use serde::Deserialize;
use std::cell::RefCell;
use std::ops::Range;
use std::rc::Rc;
use y3_scene::Theme;

#[derive(Deserialize, Clone, Debug)]
pub struct Token {
    line: u32,
    column: u32,
    length: u32,
    #[serde(rename = "type")]
    kind: String,
}

#[derive(Default)]
struct Marks {
    spans: Vec<(Range<usize>, u32)>,
}

#[derive(Clone, Default)]
pub struct Highlighter(Rc<RefCell<Marks>>);

impl Highlighter {
    pub fn set(&self, tokens: &[Token], text: &Rope, theme: &Theme) {
        let mut last = 0;
        self.0.borrow_mut().spans = tokens
            .iter()
            .filter_map(|t| {
                let at = |column| text.position_to_offset(&Position::new(t.line.saturating_sub(1), column));
                let (from, to) = (at(t.column.saturating_sub(1)).max(last), at(t.column.saturating_sub(1) + t.length));
                let colour = match t.kind.as_str() {
                    "temporal" => theme.time,
                    "keyword" => theme.moves.0,
                    "comment" => theme.edge.0,
                    "literal" => theme.literal,
                    "callable" | "type" | "variant" | "module" | "plane" => theme.instance,
                    _ => return None, // a program's own nouns are the plain ink
                };
                last = to.max(last);
                (from < to).then_some((from..to, colour))
            })
            .collect();
    }
}

impl InputHighlighter for Highlighter {
    fn language(&self) -> SharedString {
        "y3".into()
    }

    fn update(&mut self, edit: Option<InputEdit>, _: &Rope, _: bool, _: &mut Window, _: &mut Context<EditorState>) {
        let Some(e) = edit else { return };
        self.0.borrow_mut().spans.retain_mut(|(r, _)| {
            if r.start >= e.old_end_byte {
                *r = r.start - e.old_end_byte + e.new_end_byte..r.end - e.old_end_byte + e.new_end_byte;
            }
            r.end <= e.start_byte || r.start >= e.new_end_byte
        });
    }

    fn styles(&self, range: &Range<usize>, _: &dyn HighlightStyleResolver) -> Vec<(Range<usize>, HighlightStyle)> {
        let mut out = Vec::new();
        let mut at = range.start;
        for (r, colour) in &self.0.borrow().spans {
            let (from, to) = (r.start.max(at), r.end.min(range.end));
            if from >= to {
                continue;
            }
            if at < from {
                out.push((at..from, HighlightStyle::default()));
            }
            out.push((from..to, HighlightStyle { color: Some(rgb(*colour).into()), ..Default::default() }));
            at = to;
        }
        if at < range.end {
            out.push((at..range.end, HighlightStyle::default()));
        }
        out
    }

    fn fold_ranges(&self, _: &Rope) -> Vec<FoldRange> {
        Vec::new()
    }
}
