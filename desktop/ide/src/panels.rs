//! What stands around the building: the inspector, the timeline, the about plate.
//!
//! ponytail: plates over the viewport are opaque, because text drawn onto the overlay's
//! transparent pixels composites additively over the native surface.
use crate::gpui::*;
use crate::space::Space;
use gpui_kit::component::highlighter::{Diagnostic, DiagnosticSeverity};
use gpui_kit::component::input::Position;
use std::sync::{Arc, LazyLock};
use y3_scene::Theme;
use y3_scene::math::Formula;
use y3_scene::view;

/// An opaque card in the theme's ground.
pub fn plate(t: &Theme) -> Div {
    div().absolute().px(px(8.)).py(px(4.)).rounded(px(4.)).bg(ink(t.bg)).text_size(px(13.))
}

fn ink(colour: u32) -> Hsla {
    rgb(colour).into()
}

pub fn diagnostic(d: &view::Diagnostic) -> Diagnostic {
    let at = |line: i64, column: i64| Position::new(line.max(0) as u32, column.max(0) as u32);
    let severity = if d.severity == "error" { DiagnosticSeverity::Error } else { DiagnosticSeverity::Warning };
    let [l0, c0, l1, c1] = d.range;
    // One with no extent still has to be seen.
    let end = if (l1, c1) <= (l0, c0) { at(l0, c0 + 1) } else { at(l1, c1) };
    Diagnostic::new(at(l0, c0)..end, d.message.clone()).with_severity(severity).with_code(d.code.clone())
}

/// A formula as GPUI paints it: the outline the faces carry, `em` pixels to the em.
fn formula(f: Arc<Formula>, em: f32, colour: Hsla) -> AnyElement {
    let (w, h) = (px(f.w * em), px(f.h * em));
    canvas(
        |_, _, _| (),
        move |b, _, window, _| {
            let mut path = y3_scene::math::Path::builder();
            path.extend_from_paths(&[f.outline.as_slice()]);
            let mut path = PathBuilder::from(path).with_style(PathStyle::Fill(FillOptions { fill_rule: FillRule::NonZero }));
            path.scale(em);
            path.translate(b.origin);
            if let Ok(path) = path.build() {
                window.paint_path(path, colour);
            }
        },
    )
    .w(w)
    .h(h)
    .flex_none()
    .into_any_element()
}

const CARD: f32 = 360.0;

/// What the selected cell is and did: its statement; the execution at the playhead (its
/// latest at or before it); and, where time meets the cell, the system the solver kept.
pub fn inspector(s: &Space, cube: usize, cx: &mut Context<Space>) -> Option<AnyElement> {
    let c = s.scene.cubes.get(cube)?;
    let t = &s.theme;
    let now = s.scene.instance(c, s.display.t);
    let time = ink(t.time);
    let mut type_ = s.builder.type_.lock().unwrap_or_else(|e| e.into_inner());
    // A line too long for the card is set smaller, down to where it can still be read.
    let mut line = |tex: &str, em: f32, colour: Hsla| type_.set(tex).map(|f| formula(f.clone(), em.min((CARD - 30.0) / f.w.max(0.1)).max(8.0), colour));
    let row = |of: Vec<AnyElement>| div().flex().flex_wrap().items_center().gap_x(px(14.)).gap_y(px(4.)).children(of).into_any_element();
    let temporal = |tex: &str| tex.contains(['α', 'β', 'ε', 'π']) || tex.contains("\\overset");

    let mut rows: Vec<AnyElement> = vec![div().font_family("Sarasa Mono K").child(c.text.clone()).into_any_element()];
    rows.extend(c.math.as_ref().and_then(|m| line(&m.expanded, 19.0, ink(t.maths))));
    rows.push(row(c.space.iter().chain(now.map(|e| &e.heading)).filter_map(|x| line(x, 13.0, ink(t.space))).collect()));
    if let Some(e) = now {
        rows.extend(e.instance.iter().filter_map(|x| line(x, 15.0, if temporal(x) { time } else { ink(t.instance) })));
        rows.push(row(e.context.iter().filter_map(|x| line(x, 13.0, ink(t.context))).collect()));
    }
    // Its visits, each a way to that moment.
    if c.visits.len() > 1 {
        let here = now.map(|e| e.step);
        let visit = |&step: &u32| {
            let colour = if Some(step) == here { time } else { ink(t.edge.0).opacity(0.5) };
            div().id(("visit", step as usize)).size(px(9.)).rounded(px(1.)).bg(colour).cursor_pointer().on_click(cx.listener(move |s, _, _, cx| s.go(step, cx)))
        };
        rows.push(div().flex().flex_wrap().gap(px(3.)).children(c.visits.iter().take(48).map(visit)).into_any_element());
    }
    // What the run already said of it is not said twice.
    let told = |x: &&String| !now.is_some_and(|e| e.instance.contains(x));
    rows.extend(c.time.iter().filter(told).filter_map(|x| line(x, 13.0, time)));
    for system in s.scene.systems_of(c).take(2) {
        // The relation, and what follows from it under it.
        rows.extend(system.tex.split("\\qquad").filter_map(|part| line(part.trim(), 15.0, time)));
    }
    let card = plate(t)
        .id("inspector")
        .top(px(16.))
        .right(px(16.))
        .w(px(CARD))
        .p(px(14.))
        .border_1()
        .border_color(ink(t.maths).opacity(0.2))
        .text_color(ink(t.maths))
        .flex()
        .flex_col()
        .gap(px(9.))
        .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
        .children(rows);
    Some(card.into_any_element())
}

const EDGE: f32 = 10.0; // of the rule, inside its box

/// The run along a rule: a tick for a step (or for several, when there are many), longer
/// where execution jumped; vermilion brackets where one moment settled another; the
/// playhead. Drag along it to move through the run.
pub fn timeline(s: &Space, cx: &mut Context<Space>) -> AnyElement {
    let (total, at, t) = (s.scene.steps(), s.at(), &s.theme);
    let (dark, time, rule) = (ink(t.maths), ink(t.ribbon.0), ink(t.edge.0));
    let jumps: Vec<bool> = s.scene.jumps.iter().map(|j| j.is_some()).collect();
    let threads: Vec<(u32, u32, bool)> = s.scene.threads.iter().map(|t| (t.from, t.to, t.settled)).collect();
    let entity = cx.entity();
    let paint = move |b: Bounds<Pixels>, window: &mut Window| {
        let (left, w) = (f32::from(b.origin.x) + EDGE, f32::from(b.size.width) - 2.0 * EDGE);
        let base = f32::from(b.origin.y) + 31.0;
        let x = |step: u32| left + step.saturating_sub(1) as f32 / total.saturating_sub(1).max(1) as f32 * w;
        let mut bar = |x0: f32, y0: f32, x1: f32, y1: f32, colour: Hsla| window.paint_quad(fill(Bounds::from_corners(point(px(x0), px(y0)), point(px(x1), px(y1))), colour));
        bar(left - EDGE / 2.0, base, left + w + EDGE / 2.0, base + 1.0, rule.opacity(0.5));
        let every = (total as f32 / (w / 6.0).max(1.0)).ceil().max(1.0) as u32;
        let mut last = f32::MIN; // jumps closer than the eye can part are one
        for (i, jump) in jumps.iter().enumerate() {
            let step = i as u32 + 1;
            if *jump && x(step) - last >= 3.0 {
                last = x(step);
                bar(x(step), base - 9.0, x(step) + 1.0, base, dark.opacity(0.75));
            } else if !jump && step % every == 0 {
                bar(x(step), base - 5.0, x(step) + 1.0, base, rule.opacity(0.7));
            }
        }
        for (from, to, settled) in &threads {
            let (a, b) = (x(*from.min(to)), x(*from.max(to)));
            let top = base - 12.0 - (3.0 + (b - a) * 0.05).min(12.0);
            let colour = time.opacity(if at >= *from { 1.0 } else { 0.35 });
            let (on, off) = if *settled { (f32::MAX, 0.0) } else { (4.0, 3.0) };
            let mut dash = a;
            while dash < b {
                bar(dash, top, (dash + on).min(b), top + 1.5, colour);
                dash += on + off;
            }
            bar(a, top, a + 1.5, base - 11.0, colour);
            bar(b, top, b + 1.5, base - 11.0, colour);
        }
        if total > 0 {
            bar(x(at) - 1.0, f32::from(b.origin.y) + 4.0, x(at) + 1.0, base + 7.0, time);
        }
    };
    let scrub = |s: &mut Space, x: Pixels, cx: &mut Context<Space>| {
        let along = (f32::from(x - s.rule.origin.x) - EDGE) / (f32::from(s.rule.size.width) - 2.0 * EDGE).max(1.0);
        s.playing = None;
        s.go((along.clamp(0.0, 1.0) * s.scene.steps().saturating_sub(1) as f32).round() as u32 + 1, cx);
    };
    let ticks = div()
        .id("rule")
        .flex_1()
        .h_full()
        .relative()
        .cursor_pointer()
        .child(
            canvas(
                |_, _, _| (),
                move |b, _, window, cx| {
                    entity.update(cx, |s, _| s.rule = b);
                    paint(b, window);
                },
            )
            .absolute()
            .size_full(),
        )
        .on_mouse_down(
            MouseButton::Left,
            cx.listener(move |s, e: &MouseDownEvent, window, cx| {
                window.focus(&s.focus.clone(), cx);
                scrub(s, e.position.x, cx);
            }),
        )
        .on_mouse_move(cx.listener(move |s, e: &MouseMoveEvent, _, cx| {
            if e.pressed_button == Some(MouseButton::Left) {
                scrub(s, e.position.x, cx);
            }
        }));
    div()
        .h(px(44.))
        .w_full()
        .flex()
        .items_center()
        .border_t_1()
        .border_color(rule.opacity(0.25))
        .text_size(px(13.))
        .text_color(dark.opacity(0.75))
        .child(div().id("play").w(px(38.)).flex().justify_center().cursor_pointer().child(if s.playing.is_some() { "❚❚" } else { "▶" }).on_click(cx.listener(|s, _, _, cx| s.play(cx))))
        .child(ticks)
        .child(div().w(px(84.)).flex().justify_center().child(format!("{at} / {total}")))
        .into_any_element()
}

/// F1: what this is.
pub fn about(t: &Theme) -> AnyElement {
    static LOGO: LazyLock<Arc<Image>> = LazyLock::new(|| Arc::new(Image::from_bytes(ImageFormat::Png, include_bytes!("../assets/y3-128.png").to_vec())));
    let faint = |text: &'static str| div().opacity(0.7).child(text);
    plate(t)
        .top(px(16.))
        .right(px(16.))
        .w(px(320.))
        .p(px(14.))
        .border_1()
        .border_color(ink(t.maths).opacity(0.25))
        .text_color(ink(t.maths))
        .flex()
        .gap(px(12.))
        .child(img(LOGO.clone()).size(px(56.)).flex_none())
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(3.))
                .child(div().text_size(px(15.)).child(format!("Y3 {}", env!("CARGO_PKG_VERSION"))))
                .child("Korean sentences, executed as architecture in space and time.")
                .child(faint("MIT · GPUI (gpui-kit) and wgpu · GMP (LGPL)"))
                .child(faint("STIX Two, Pretendard, Sarasa Mono K (OFL)"))
                .child(faint("F1 or Esc to close")),
        )
        .into_any_element()
}
