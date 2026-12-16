//! The Y3 IDE: the source beside its building. The language is the OCaml engine
//! (`y3-engine`, on its own thread); the building is `y3-scene`; this is the window, with
//! gpui-kit's editor and a wgpu viewport composited by DirectComposition.
#![windows_subsystem = "windows"]

extern crate gpui_kit as gpui;
mod document;
mod highlight;
mod panels;
mod space;
mod viewport;

use gpui::*;
use std::borrow::Cow;
use std::path::PathBuf;
use std::sync::Arc;
use y3_engine::{Engine, library_path};
use y3_scene::theme;

fn main() {
    let path = std::env::args_os().nth(1).map(PathBuf::from);
    // A name with no file is a new file; one that cannot be read is said so, and not taken.
    let source = match path.as_ref().map(std::fs::read_to_string) {
        Some(Err(e)) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        Some(Ok(text)) => Ok(text),
        _ => Ok(space::BLANK.into()),
    };
    let engine = Engine::load(&library_path()).map(Arc::new);
    gpui_kit::application().with_assets(gpui_kit::assets::Assets).run(move |cx| {
        gpui_kit::init(cx);
        cx.text_system()
            .add_fonts(vec![Cow::Borrowed(include_bytes!("../../fonts/Pretendard-Medium.otf")), Cow::Borrowed(include_bytes!("../../fonts/SarasaMonoK-Regular.ttf"))])
            .expect("fonts");
        // As large as suits it, inside what the taskbar leaves (less the window's own frame).
        let room = cx.primary_display().map_or(size(px(1440.), px(880.)), |d| d.visible_bounds().size);
        let mut bounds = Bounds::centered(None, size(px(1440.).min(room.width - px(24.)), px(880.).min(room.height - px(48.))), cx);
        bounds.origin.y = bounds.origin.y.min(px(16.)).max(px(0.));
        let opts = WindowOptions {
            titlebar: Some(TitlebarOptions { title: Some("Y3".into()), ..Default::default() }),
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            ..Default::default()
        };
        gpui_kit::open_window(opts, cx, move |window, cx| {
            space::apply_ui_theme(&theme::PORCELAIN, window, cx);
            let (source, path) = match source {
                Ok(text) => (text, path),
                Err(e) => (format!("# {}: {e}\n", path.unwrap_or_default().display()), None),
            };
            let space = cx.new(|cx| space::Space::new(source, path, engine, window, cx));
            // The viewport has the keys until the editor is clicked.
            let focus = space.read(cx).focus.clone();
            window.focus(&focus, cx);
            space
        })
        .detach_and_log_err(cx);
    });
}
