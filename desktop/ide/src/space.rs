//! The window: the source beside its building, the run along the foot. Looking (camera and
//! display) and editing are separate gestures; an edit is a request to the engine, which
//! answers with the new source and what it now is.
use crate::document::{Answer, Ask, Document, State};
use crate::gpui::*;
use crate::highlight::{Highlighter, Token};
use crate::panels;
use crate::viewport::Gpu;
use gpui_kit::component::input::{Editor, EditorState, InputEvent, Position};
use gpui_kit::component::{Theme as UiTheme, ThemeMode};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Duration, Instant};
use y3_engine::{Engine, Error};
use y3_scene::{Builder, Camera, Display, Hit, Mesh, Scene, Theme, View, theme};

/// What a new window holds.
pub const BLANK: &str = "⟦ 일층\n    수는 1이다.\n    수를 말한다.\n    끝이다.\n⟧\n";
/// The pause after typing before the program runs again.
const PAUSE: Duration = Duration::from_millis(150);
/// A step, when the run is played.
const BEAT: Duration = Duration::from_millis(140);

type Then = fn(&mut Space, &mut Window, &mut Context<Space>);

/// What the foot of the viewport says: something done, or something wrong.
#[derive(Clone, Default)]
struct Note {
    text: String,
    wrong: bool,
}

fn said(text: impl Into<String>) -> Note {
    Note { text: text.into(), wrong: false }
}

fn wrong(text: impl ToString) -> Note {
    Note { text: text.to_string(), wrong: true }
}

#[derive(Clone, Copy)]
enum Drag {
    Camera { last: Point<Pixels>, moved: bool },
    Cell { cube: usize, target: Option<(i32, i32)>, grab: Option<[f32; 3]> },
}

pub struct Space {
    editor: Entity<EditorState>,
    engine: Result<Arc<Engine>, Error>,
    document: Option<Document>,
    path: Option<PathBuf>,
    /// The text as it is on disk, and as the engine last had it.
    saved: String,
    known: String,
    highlighter: Highlighter,
    tokens: Vec<Token>,
    pub scene: Scene,
    pub builder: Builder,
    mesh: Mesh,
    rebuild: bool,
    built_ppu: f32,
    pub theme: Theme,
    pub display: Display,
    camera: Camera,
    gpu: Option<Gpu>,
    bounds: Bounds<Pixels>,
    /// Where the timeline is, for its pointer.
    pub rule: Bounds<Pixels>,
    scale: f32,
    drag: Option<Drag>,
    epoch: u64,
    pub playing: Option<Task<()>>,
    pub focus: FocusHandle,
    message: Note,
    frame: (f32, f32), // mesh ms, draw ms (CPU: build, encode, submit, present)
    frames: std::collections::VecDeque<Instant>,
    meter: bool,
    fitted: bool,
    about: bool,
    _subscriptions: Vec<Subscription>,
}

impl Space {
    pub fn new(source: String, path: Option<PathBuf>, engine: Result<Arc<Engine>, Error>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let editor = cx.new(|cx| EditorState::new(window, cx).line_number(true));
        let highlighter = Highlighter::default();
        let factory = highlighter.clone();
        editor.update(cx, |s, cx| s.set_highlighter_factory(Rc::new(move |_| Some(Box::new(factory.clone()))), cx));
        let subs = vec![cx.subscribe_in(&editor, window, |this, _, e: &InputEvent, window, cx| {
            if matches!(e, InputEvent::Change) {
                this.typed(window, cx);
            }
        })];
        let handle = cx.entity().downgrade();
        window.on_window_should_close(cx, move |window, cx| handle.update(cx, |s, cx| s.may_close(window, cx)).unwrap_or(true));
        let mut this = Self {
            editor,
            engine,
            document: None,
            path: None,
            saved: String::new(),
            known: String::new(),
            highlighter,
            tokens: Vec::new(),
            scene: Scene::default(),
            builder: Builder::default(),
            mesh: Mesh::default(),
            rebuild: true,
            built_ppu: 0.0,
            theme: theme::PORCELAIN,
            display: Display::default(),
            camera: Camera::default(),
            gpu: None,
            bounds: Bounds::default(),
            rule: Bounds::default(),
            scale: 1.0,
            drag: None,
            epoch: 0,
            playing: None,
            focus: cx.focus_handle(),
            message: Note::default(),
            frame: (0.0, 0.0),
            frames: Default::default(),
            meter: false,
            fitted: false,
            about: false,
            _subscriptions: subs,
        };
        this.show(source, path, window, cx);
        this
    }

    // ---- The document.

    fn source(&self, cx: &App) -> String {
        self.editor.read(cx).value().to_string()
    }

    fn dirty(&self, cx: &App) -> bool {
        self.source(cx) != self.saved
    }

    /// Shows a text in place of the one that was open.
    fn show(&mut self, source: String, path: Option<PathBuf>, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(old) = self.document.take() {
            old.forget();
            old.close();
        }
        self.saved = source.clone();
        self.known = source.clone();
        self.tokens.clear();
        self.scene = Scene::default();
        self.display = Display { yaw: self.camera.yaw, explode: self.display.explode, ..Default::default() };
        self.playing = None;
        self.fitted = false;
        self.rebuild = true;
        self.message = Note::default();
        self.editor.update(cx, |s, cx| s.set_value(source.clone(), window, cx));
        // A path the engine is given is whole: what is beside the file is found from there.
        self.path = path.map(|p| std::path::absolute(&p).unwrap_or(p));
        match &self.engine {
            Ok(engine) => {
                let (document, ask) = Document::open(engine.clone(), self.builder.clone(), &source, self.path.as_deref());
                self.document = Some(document);
                self.answer(ask, window, cx);
            }
            Err(e) => self.message = wrong(e),
        }
        self.title(window, cx);
    }

    fn title(&self, window: &mut Window, cx: &App) {
        let name = self.path.as_ref().and_then(|p| p.file_name()).map_or("새 글".into(), |n| n.to_string_lossy());
        window.set_window_title(&format!("{}{name} — Y3", if self.dirty(cx) { "● " } else { "" }));
    }

    // The source changed under the keys: it runs again after a pause. Whatever was still
    // being worked out is about a text that is gone.
    fn typed(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.title(window, cx);
        if self.source(cx) == self.known {
            return;
        }
        self.epoch += 1;
        let epoch = self.epoch;
        if let Some(d) = &self.document {
            d.forget();
        }
        cx.spawn_in(window, async move |this, cx| {
            cx.background_executor().timer(PAUSE).await;
            let _ = this.update_in(cx, |s, window, cx| {
                if s.epoch == epoch {
                    s.ask("text", json!({}), window, cx);
                }
            });
        })
        .detach();
    }

    fn ask(&mut self, op: &str, fields: Value, window: &mut Window, cx: &mut Context<Self>) {
        let source = self.source(cx);
        if let Some(ask) = self.document.as_ref().and_then(|d| d.ask(op, &source, fields)) {
            self.known = source;
            self.answer(ask, window, cx);
        }
    }

    /// Edits the program: the engine makes the change with its own commands, or refuses it.
    fn act(&mut self, action: Value, window: &mut Window, cx: &mut Context<Self>) {
        self.ask("act", json!({ "action": action }), window, cx);
    }

    fn answer(&mut self, ask: Ask, window: &mut Window, cx: &mut Context<Self>) {
        self.epoch += 1;
        let epoch = self.epoch;
        let asked = self.known.clone();
        cx.spawn_in(window, async move |this, cx| {
            let answer = cx.background_executor().spawn(async move { ask.wait() }).await;
            let _ = this.update_in(cx, |s, window, cx| {
                match answer {
                    // Typed since: the answer is about another text. Ask about this one,
                    // unless the pause that began with the typing will.
                    _ if s.source(cx) != asked => {
                        if s.epoch == epoch {
                            s.ask("text", json!({}), window, cx);
                        }
                    }
                    Answer::State(state) if s.epoch == epoch => s.accept(*state, window, cx),
                    Answer::State(_) | Answer::Failed(Error::Cancelled) => {}
                    Answer::Refused(why) => s.message = wrong(why),
                    Answer::Nothing => s.message = said("nothing more to undo or redo"),
                    Answer::Failed(e) => s.message = wrong(e),
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn accept(&mut self, state: State, window: &mut Window, cx: &mut Context<Self>) {
        let State { source, summary, tokens, scene } = state;
        self.known = source.clone();
        self.replace(&source, window, cx);
        self.message = said(summary.unwrap_or_default());
        let chosen = self.display.selected.and_then(|i| self.scene.cubes.get(i)).map(|c| c.id.clone());
        self.display.route = None;
        let broken = scene.diagnostics.iter().find(|d| d.severity == "error").map(|d| d.message.clone());
        // A source that does not compile keeps the last building, and says why.
        if scene.cubes.is_empty() && !self.scene.cubes.is_empty() {
            self.message = wrong(broken.as_deref().unwrap_or("no cells"));
            self.scene.diagnostics = scene.diagnostics;
        } else {
            if let Some(why) = &broken {
                self.message = wrong(why);
            }
            self.scene = scene;
            // A cell is the same cell wherever it went.
            self.display.selected = chosen.and_then(|id| self.scene.cubes.iter().position(|c| c.id == id));
            if self.display.t > self.scene.steps() {
                self.display.t = u32::MAX;
            }
        }
        // Nothing is known of the words of a text that does not parse: they keep the colours
        // they had.
        if broken.is_none() || !tokens.is_empty() {
            self.tokens = tokens;
            self.colour(cx);
        }
        self.diagnose(cx);
        if self.focus.is_focused(window) {
            self.point(window, cx);
        }
        self.rebuild = true;
        self.title(window, cx);
    }

    /// Puts a new text in the editor as one change, touching only what differs, so the
    /// cursor and the scroll stay where they were.
    fn replace(&mut self, new: &str, window: &mut Window, cx: &mut Context<Self>) {
        let old = self.source(cx);
        let Some((range, text)) = difference(&old, new) else { return };
        self.editor.update(cx, |s, cx| s.replace_text_in_range(Some(range), text, window, cx));
    }

    fn colour(&mut self, cx: &mut Context<Self>) {
        let (highlighter, tokens, theme) = (&self.highlighter, &self.tokens, &self.theme);
        self.editor.update(cx, |s, cx| {
            highlighter.set(tokens, s.text(), theme);
            s.refresh(cx);
        });
    }

    fn diagnose(&mut self, cx: &mut Context<Self>) {
        let here = |p: &str| self.path.as_deref().is_some_and(|q| Path::new(p) == q);
        let found: Vec<_> = self.scene.diagnostics.iter().filter(|d| d.path.as_deref().is_none_or(here)).map(panels::diagnostic).collect();
        self.editor.update(cx, |s, cx| {
            let text = s.text().clone();
            if let Some(set) = s.diagnostics_mut() {
                set.reset(&text);
                set.extend(found);
            }
            cx.notify();
        });
    }

    // The text's cursor at the selected cell's sentence.
    fn point(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let at = self.display.selected.and_then(|i| self.scene.cubes.get(i)).and_then(|c| c.range);
        if let Some(r) = at {
            self.editor.update(cx, |s, cx| s.set_cursor_position(Position::new(r[0], r[1]), window, cx));
        }
    }

    // ---- Files.

    fn save(&mut self, elsewhere: bool, then: Option<Then>, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(path) = self.path.clone().filter(|_| !elsewhere) {
            if self.write(&path, window, cx) && let Some(then) = then {
                then(self, window, cx);
            }
            return;
        }
        let folder = self.path.as_ref().and_then(|p| p.parent()).map(Path::to_path_buf).or_else(|| std::env::current_dir().ok()).unwrap_or_default();
        let name = self.path.as_ref().and_then(|p| p.file_name()).map_or("새 글.y3".into(), |n| n.to_string_lossy().into_owned());
        let chosen = cx.prompt_for_new_path(&folder, Some(&name));
        cx.spawn_in(window, async move |this, cx| {
            let Ok(Ok(Some(mut path))) = chosen.await else { return };
            if path.extension().is_none() {
                path.set_extension("y3");
            }
            let _ = this.update_in(cx, |s, window, cx| {
                if !s.write(&path, window, cx) {
                    return;
                }
                if let Some(then) = then {
                    return then(s, window, cx);
                }
                // Its modules are now looked for beside the new file.
                let (source, camera) = (s.source(cx), s.camera.clone());
                s.show(source, Some(path), window, cx);
                (s.camera, s.fitted) = (camera, true);
            });
        })
        .detach();
    }

    // Written beside the file and then put in its place, so a failure leaves the old one whole.
    fn write(&mut self, path: &Path, window: &mut Window, cx: &mut Context<Self>) -> bool {
        let source = self.source(cx);
        let beside = path.with_extension("y3.saving");
        let written = std::fs::write(&beside, &source).and_then(|_| std::fs::rename(&beside, path));
        self.message = match &written {
            Ok(()) => said("saved"),
            Err(e) => wrong(format!("not saved: {e}")),
        };
        if written.is_ok() {
            self.saved = source;
        } else {
            let _ = std::fs::remove_file(&beside);
        }
        self.title(window, cx);
        cx.notify();
        written.is_ok()
    }

    /// Does `then`, after asking about changes it would lose.
    fn leaving(&mut self, then: Then, window: &mut Window, cx: &mut Context<Self>) {
        if !self.dirty(cx) {
            return then(self, window, cx);
        }
        let asked = window.prompt(PromptLevel::Warning, "Save the changes?", Some("They are lost otherwise."), &["Save", "Don't save", "Cancel"], cx);
        cx.spawn_in(window, async move |this, cx| {
            let choice = asked.await;
            let _ = this.update_in(cx, |s, window, cx| match choice {
                Ok(0) => s.save(false, Some(then), window, cx),
                Ok(1) => then(s, window, cx),
                _ => {}
            });
        })
        .detach();
    }

    fn may_close(&mut self, window: &mut Window, cx: &mut Context<Self>) -> bool {
        let clean = !self.dirty(cx);
        if !clean {
            self.leaving(|_, window, _| window.remove_window(), window, cx);
        }
        clean
    }

    fn choose(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let chosen = cx.prompt_for_paths(PathPromptOptions { files: true, directories: false, multiple: false, prompt: None });
        cx.spawn_in(window, async move |this, cx| {
            let Ok(Ok(Some(paths))) = chosen.await else { return };
            let _ = this.update_in(cx, |s, window, cx| {
                if let Some(path) = paths.into_iter().next() {
                    s.load(path, window, cx);
                }
            });
        })
        .detach();
    }

    fn load(&mut self, path: PathBuf, window: &mut Window, cx: &mut Context<Self>) {
        match std::fs::read_to_string(&path) {
            Ok(source) => self.show(source, Some(path), window, cx),
            Err(e) => self.message = wrong(format!("{}: {e}", path.display())),
        }
        cx.notify();
    }

    fn dropped(&mut self, paths: &ExternalPaths, window: &mut Window, cx: &mut Context<Self>) {
        match paths.paths().first() {
            Some(_) if self.dirty(cx) => self.message = wrong("save the changes before opening another file"),
            Some(path) => self.load(path.clone(), window, cx),
            None => {}
        }
        cx.notify();
    }

    // ---- The viewport: created on first paint, placed and drawn on every paint.

    fn size(&self) -> (f32, f32) {
        (f32::from(self.bounds.size.width) * self.scale, f32::from(self.bounds.size.height) * self.scale)
    }

    fn local(&self, p: Point<Pixels>) -> (f32, f32) {
        (f32::from(p.x - self.bounds.origin.x) * self.scale, f32::from(p.y - self.bounds.origin.y) * self.scale)
    }

    fn draw(&mut self, window: &mut Window) -> anyhow::Result<()> {
        if self.gpu.is_none() {
            self.gpu = Some(Gpu::new(window)?);
        }
        let device = self.bounds.to_device_pixels(self.scale);
        let (w, h) = (device.size.width.0.max(1) as f32, device.size.height.0.max(1) as f32);
        if !self.fitted && !self.scene.cubes.is_empty() {
            self.mesh = self.builder.build(&self.scene, &self.theme, &self.display, self.camera.ppu);
            self.camera.fit(self.mesh.lo, self.mesh.hi, w, h);
            self.fitted = true;
            self.rebuild = true;
        }
        // Semantic zoom and roof orientation depend on the camera: rebuild when they move enough.
        let quarter = |y: f32| ((y / std::f32::consts::FRAC_PI_2).round() as i32).rem_euclid(4);
        if (self.camera.ppu / self.built_ppu.max(1e-3) - 1.0).abs() > 0.08 || quarter(self.camera.yaw) != quarter(self.display.yaw) {
            self.rebuild = true;
        }
        let gpu = self.gpu.as_mut().unwrap();
        let start = Instant::now();
        if self.rebuild {
            self.display.yaw = self.camera.yaw;
            self.mesh = self.builder.build(&self.scene, &self.theme, &self.display, self.camera.ppu);
            gpu.upload(&self.mesh);
            self.built_ppu = self.camera.ppu;
            self.rebuild = false;
            self.frame.0 = start.elapsed().as_secs_f32() * 1000.0;
        }
        let start = Instant::now();
        gpu.draw(device, &self.camera, &self.theme)?;
        self.frame.1 = start.elapsed().as_secs_f32() * 1000.0;
        let now = Instant::now();
        self.frames.push_back(now);
        while self.frames.front().is_some_and(|t| now - *t > Duration::from_secs(1)) {
            self.frames.pop_front();
        }
        Ok(())
    }

    // ---- Input. Camera, display and program manipulation are separate gestures.

    fn on_down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        let (x, y) = self.local(e.position);
        let (w, h) = self.size();
        let hit = if e.button == MouseButton::Left { self.camera.pick(&self.mesh, x, y, w, h) } else { None };
        self.drag = Some(match hit {
            Some(Hit::Cube(i)) if self.scene.cubes[i].range.is_some() => Drag::Cell { cube: i, target: None, grab: None },
            _ => Drag::Camera { last: e.position, moved: false },
        });
    }

    fn on_move(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        match self.drag {
            Some(Drag::Camera { last, moved }) => {
                let (dx, dy) = (f32::from(e.position.x - last.x) * self.scale, f32::from(e.position.y - last.y) * self.scale);
                if !moved && dx.abs() + dy.abs() < 3.0 {
                    return;
                }
                match e.pressed_button {
                    Some(MouseButton::Left) => self.camera.orbit(dx, dy),
                    Some(MouseButton::Right) | Some(MouseButton::Middle) => self.camera.pan(dx, dy),
                    _ => return,
                }
                self.drag = Some(Drag::Camera { last: e.position, moved: true });
            }
            Some(Drag::Cell { cube, grab, .. }) => {
                // Snap to the lattice on the cube's own floor, as drawn, by how far the
                // pointer has travelled on that floor (a roof grab is not a base point).
                let Some(c) = self.scene.cubes.get(cube) else { return };
                let level = self.scene.level(c.at[1]);
                let y0 = c.at[1] + self.display.explode * level as f32;
                let (x, y) = self.local(e.position);
                let (w, h) = self.size();
                let Some(p) = self.camera.on_level(x, y, w, h, y0) else { return };
                let g = grab.unwrap_or(p);
                let (ox, oz) = (c.at[0] - c.x as f32, c.at[2] - c.y as f32);
                let (tx, ty) = (c.x + (p[0] - g[0]).round() as i32, c.y + (p[2] - g[2]).round() as i32);
                let same = (tx, ty) == (c.x, c.y);
                let occupied = self.scene.cubes.iter().any(|o| o.plane == c.plane && (o.x, o.y) == (tx, ty));
                let colour = if tx < 0 || ty < 0 { self.theme.diagnostic } else if occupied && !same { self.theme.cursor } else { self.theme.selection };
                self.display.preview = (!same).then_some(([ox + tx as f32, y0, oz + ty as f32], colour));
                self.drag = Some(Drag::Cell { cube, target: (!same && tx >= 0 && ty >= 0).then_some((tx, ty)), grab: Some(g) });
                self.message = match (same, tx < 0 || ty < 0, occupied) {
                    (true, _, _) => Note::default(),
                    (_, true, _) => wrong("west or north of the plane: growing that way renumbers its cells"),
                    (_, _, true) => said(format!("swap with ({tx}, {ty})")),
                    _ => said(format!("move to ({tx}, {ty})")),
                };
                self.rebuild = true;
            }
            None => return,
        }
        cx.notify();
    }

    fn on_up(&mut self, e: &MouseUpEvent, window: &mut Window, cx: &mut Context<Self>) {
        // A release that began somewhere else (on the timeline, in a card) is not ours.
        let Some(drag) = self.drag.take() else { return };
        match drag {
            Drag::Cell { cube, target: Some((tx, ty)), .. } => {
                self.display.preview = None;
                self.rebuild = true;
                self.display.selected = Some(cube);
                if let Some(c) = self.scene.cubes.get(cube) {
                    self.act(json!({ "kind": "move", "swap": true, "from": { "plane": c.plane, "x": c.x, "y": c.y }, "to": { "plane": c.plane, "x": tx, "y": ty } }), window, cx);
                }
            }
            Drag::Camera { moved: true, .. } => {}
            _ => {
                self.display.preview = None;
                let (x, y) = self.local(e.position);
                let (w, h) = self.size();
                self.select(self.camera.pick(&self.mesh, x, y, w, h), window, cx);
            }
        }
        cx.notify();
    }

    fn on_wheel(&mut self, e: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let dy = match e.delta {
            ScrollDelta::Pixels(p) => f32::from(p.y) / 40.0,
            ScrollDelta::Lines(l) => l.y,
        };
        let (x, y) = self.local(e.position);
        let (w, h) = self.size();
        self.camera.zoom(1.12f32.powf(dy), x, y, w, h);
        cx.notify();
    }

    // The cell chosen in space is the sentence chosen in the text; a route shows the step
    // it comes from.
    fn select(&mut self, hit: Option<Hit>, window: &mut Window, cx: &mut Context<Self>) {
        (self.display.selected, self.display.route) = match hit {
            Some(Hit::Cube(i)) => (Some(i), None),
            Some(Hit::Route(i)) => (self.scene.routes.get(i).and_then(|r| self.scene.ran(r.from)), Some(i)),
            None => (None, None),
        };
        self.point(window, cx);
        self.rebuild = true;
    }

    // ---- The run.

    pub fn at(&self) -> u32 {
        self.display.t.min(self.scene.steps())
    }

    pub fn go(&mut self, step: u32, cx: &mut Context<Self>) {
        self.display.t = step.clamp(1, self.scene.steps().max(1));
        self.rebuild = true;
        cx.notify();
    }

    /// Plays the run from the playhead (from the start, when it is at the end), or stops.
    pub fn play(&mut self, cx: &mut Context<Self>) {
        cx.notify();
        if self.playing.take().is_some() {
            return;
        }
        if self.at() >= self.scene.steps() {
            self.go(1, cx);
        }
        self.playing = Some(cx.spawn(async move |this, cx| {
            let mut more = true;
            while more {
                cx.background_executor().timer(BEAT).await;
                more = this
                    .update(cx, |s, cx| {
                        s.go(s.at() + 1, cx);
                        let more = s.at() < s.scene.steps();
                        if !more {
                            s.playing = None;
                        }
                        more
                    })
                    .unwrap_or(false);
            }
        }));
    }

    // ---- Keys. With Ctrl, anywhere in the window; plain ones only in the viewport.

    fn on_command(&mut self, e: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let m = e.keystroke.modifiers;
        if !m.secondary(cx) || m.alt {
            return;
        }
        let in_space = self.focus.is_focused(window);
        match e.keystroke.key.as_str() {
            "s" => self.save(m.shift, None, window, cx),
            "o" => self.leaving(Self::choose, window, cx),
            "n" => self.leaving(|s, window, cx| s.show(BLANK.into(), None, window, cx), window, cx),
            // The editor has an undo of its own, for typing.
            "z" if in_space => self.ask(if m.shift { "redo" } else { "undo" }, json!({}), window, cx),
            "y" if in_space => self.ask("redo", json!({}), window, cx),
            _ => return,
        }
        cx.stop_propagation();
        cx.notify();
    }

    fn on_key(&mut self, e: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let m = e.keystroke.modifiers;
        if m.secondary(cx) || m.alt {
            return;
        }
        let floors = self.scene.levels.len().max(1);
        match e.keystroke.key.as_str() {
            "t" => {
                self.theme = if self.theme.name == "Abyss" { theme::PORCELAIN } else { theme::ABYSS };
                apply_ui_theme(&self.theme, window, cx);
                self.colour(cx);
            }
            "e" => {
                const APART: [f32; 3] = [0.0, 0.8, 1.6];
                self.display.explode = APART[(APART.iter().position(|v| *v == self.display.explode).unwrap_or(0) + 1) % 3];
                self.fitted = false;
            }
            "i" => {
                self.display.view = match self.display.view {
                    View::Isolate(k) if k + 1 < floors => View::Isolate(k + 1),
                    View::Isolate(_) => View::Whole,
                    _ => View::Isolate(0),
                }
            }
            "s" => {
                self.display.view = match self.display.view {
                    View::Section(k) if k + 2 < floors => View::Section(k + 1),
                    View::Section(_) => View::Whole,
                    _ if floors > 1 => View::Section(0),
                    v => v,
                }
            }
            // Axonometric, plan, elevation.
            view @ ("1" | "2" | "3") => {
                let axonometric = Camera::default();
                (self.camera.yaw, self.camera.pitch) = match view {
                    "1" => (axonometric.yaw, axonometric.pitch),
                    "2" => (0.0, std::f32::consts::FRAC_PI_2 - 1e-3),
                    _ => (0.0, 0.0),
                };
                self.fitted = false;
            }
            "[" | "left" => self.go(self.at().saturating_sub(1), cx),
            "]" | "right" => self.go(self.at() + 1, cx),
            "home" => self.go(1, cx),
            "end" => self.go(u32::MAX, cx),
            "space" => self.play(cx),
            "f" => self.fitted = false,
            "enter" if self.display.selected.is_some() => self.editor.update(cx, |s, cx| s.focus(window, cx)),
            "f1" => self.about = !self.about,
            "f12" => self.meter = !self.meter,
            "escape" if self.about => self.about = false,
            "escape" => self.select(None, window, cx),
            "delete" => {
                if let Some(c) = self.display.selected.and_then(|i| self.scene.cubes.get(i)) {
                    let kind = if m.shift { "void" } else { "blank" };
                    self.act(json!({ "kind": kind, "at": { "plane": c.plane, "x": c.x, "y": c.y } }), window, cx);
                }
            }
            _ => return,
        }
        self.rebuild = true;
        cx.notify();
    }

    fn hud(&self) -> String {
        let s = &self.scene;
        let mut parts = vec![s.output.join(" · "), s.status.clone().unwrap_or_default()];
        if self.display.explode > 0.0 {
            parts.push(format!("exploded ×{}", self.display.explode));
        }
        match self.display.view {
            View::Whole => {}
            View::Isolate(k) => parts.push(format!("level {k} only")),
            View::Section(k) => parts.push(format!("section above level {k}")),
        }
        if self.meter {
            parts.push(format!("{} cubes, mesh {:.1} ms, draw {:.1} ms, {} fps", s.cubes.len(), self.frame.0, self.frame.1, self.frames.len()));
        }
        parts.retain(|p| !p.is_empty());
        parts.join("   ")
    }
}

/// What to replace in `old` (UTF-16 offsets, as the editor counts) to make it `new`.
fn difference<'a>(old: &str, new: &'a str) -> Option<(std::ops::Range<usize>, &'a str)> {
    if old == new {
        return None;
    }
    let same = |pairs: &mut dyn Iterator<Item = (char, char)>| pairs.take_while(|(a, b)| a == b).map(|(a, _)| a.len_utf8()).sum::<usize>();
    let before = same(&mut old.chars().zip(new.chars()));
    let after = same(&mut old[before..].chars().rev().zip(new[before..].chars().rev()));
    let utf16 = |s: &str| s.encode_utf16().count();
    let from = utf16(&old[..before]);
    Some((from..from + utf16(&old[before..old.len() - after]), &new[before..new.len() - after]))
}

// The editor's palette follows the architecture's: gpui-kit's own Default Light under
// Porcelain (the original non-Abyss appearance), its Dark with Abyss's ground otherwise.
pub fn apply_ui_theme(t: &Theme, window: &mut Window, cx: &mut App) {
    let light = t.name == "Porcelain";
    UiTheme::change(if light { ThemeMode::Light } else { ThemeMode::Dark }, Some(window), cx);
    let ui = UiTheme::global_mut(cx);
    ui.mono_font_family = "Sarasa Mono K".into();
    ui.font_family = "Pretendard".into();
    if !light {
        ui.background = rgb(t.bg).into();
    }
    window.refresh();
}

impl Render for Space {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.scale = window.scale_factor();
        // The cursor in the text picks the cell in space.
        if self.drag.is_none() && !self.focus.is_focused(window) {
            let cursor = self.editor.read(cx).cursor_position();
            let here = (cursor.line, cursor.character);
            let at = self.scene.cubes.iter().position(|c| c.range.is_some_and(|r| (r[0], r[1]) <= here && here <= (r[2], r[3])));
            if at != self.display.selected && at.is_some() {
                (self.display.selected, self.display.route) = (at, None);
                self.rebuild = true;
            }
        }
        let entity = cx.entity();
        let (foreground, border) = (UiTheme::global(cx).foreground, UiTheme::global(cx).border);
        let warn: Hsla = rgb(self.theme.diagnostic).into();
        let muted = Hsla::from(rgb(self.theme.maths)).opacity(0.7);
        let (hud, message) = (self.hud(), self.message.clone());
        let inspector = self.display.selected.filter(|_| !self.about).and_then(|i| panels::inspector(self, i, cx));
        // The architecture is a native surface laid under this div; GPUI's base layer paints
        // nothing here. Input and labels live in the deferred layer, which is composited
        // above the surface and hit-tested there (handlers beneath a native surface are not
        // reached).
        let viewport = div()
            .flex_1()
            .w_full()
            .relative()
            .child(
                canvas(
                    |_, _, _| (),
                    move |bounds, _, window, cx| {
                        entity.update(cx, |s, _| {
                            s.bounds = bounds;
                            if let Err(e) = s.draw(window) {
                                s.message = wrong(format!("viewport: {e}"));
                            }
                        })
                    },
                )
                .absolute()
                .size_full(),
            )
            .child(deferred(
                div()
                    .id("space")
                    .track_focus(&self.focus)
                    .absolute()
                    .size_full()
                    .on_key_down(cx.listener(Self::on_key))
                    .on_mouse_down(MouseButton::Left, cx.listener(Self::on_down))
                    .on_mouse_down(MouseButton::Right, cx.listener(Self::on_down))
                    .on_mouse_down(MouseButton::Middle, cx.listener(Self::on_down))
                    .on_mouse_move(cx.listener(Self::on_move))
                    .on_mouse_up(MouseButton::Left, cx.listener(Self::on_up))
                    .on_mouse_up(MouseButton::Right, cx.listener(Self::on_up))
                    .on_mouse_up(MouseButton::Middle, cx.listener(Self::on_up))
                    .on_mouse_up_out(MouseButton::Left, cx.listener(Self::on_up))
                    .on_mouse_up_out(MouseButton::Right, cx.listener(Self::on_up))
                    .on_mouse_up_out(MouseButton::Middle, cx.listener(Self::on_up))
                    .on_scroll(cx.listener(Self::on_wheel))
                    .child(
                        panels::plate(&self.theme)
                            .bottom(px(10.))
                            .left(px(16.))
                            .flex()
                            .flex_col()
                            .gap(px(2.))
                            .text_color(muted)
                            .children((!message.text.is_empty()).then(|| div().text_color(if message.wrong { warn } else { muted }).child(message.text)))
                            .child(hud),
                    )
                    .children(inspector)
                    .children(self.about.then(|| panels::about(&self.theme))),
            ));
        div()
            .size_full()
            .flex()
            .bg(rgb(self.theme.bg))
            .text_color(foreground)
            .capture_key_down(cx.listener(Self::on_command))
            .on_drop(cx.listener(Self::dropped))
            .child(div().w(px(460.)).h_full().border_r_1().border_color(border).child(Editor::new(&self.editor).h_full()))
            .child(div().flex_1().h_full().flex().flex_col().child(viewport).child(panels::timeline(self, cx)))
    }
}

#[cfg(test)]
mod tests {
    use super::difference;

    #[test]
    fn replaces_only_what_differs() {
        let apply = |old: &str, new: &str| {
            let Some((r, text)) = difference(old, new) else { return old.to_string() };
            let units: Vec<u16> = old.encode_utf16().collect();
            String::from_utf16(&units[..r.start]).unwrap() + text + &String::from_utf16(&units[r.end..]).unwrap()
        };
        for (old, new) in [("", "가"), ("가나다", "가다"), ("가가가", "가가"), ("가가", "가가가"), ("😀수는 1이다.", "😀수는 12이다."), ("같다", "같다"), ("앞 뒤", "")] {
            assert_eq!(apply(old, new), new, "{old} → {new}");
        }
        assert_eq!(difference("😀수는 1이다.", "😀수는 2이다.").unwrap(), (5..6, "2"));
    }
}
