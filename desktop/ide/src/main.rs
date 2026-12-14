// Experiment 1. gpui-kit's editor beside Y3's architecture, drawn by wgpu (DX12) into a
// DirectComposition visual that gpui-fast places between GPUI's base content and its
// overlays: depth-tested, multisampled, composited by the system, never read back.
// The language, runtime, notation, routes and edits are the TypeScript ones (../bridge);
// geometry and drawing are y3-scene's, shared with the Floem experiment.
//
//   drag empty space: orbit · right drag: pan · wheel: zoom        (camera)
//   T theme · E explode · I isolate a floor · S section · [ ] playhead · F fit   (display)
//   drag a cube: move its sentence · Delete: blank · Shift+Delete: VOID   (program: edits the source)

extern crate gpui_kit as gpui;
use gpui_kit::component::input::{Editor, EditorState, InputEvent, Position};
use gpui_kit::component::{Theme as UiTheme, ThemeMode};
use gpui_kit::*;
use std::borrow::Cow;
use std::sync::Arc;
use std::time::{Duration, Instant};
use y3_scene::{Bridge, Builder, Camera, Display, Hit, Mesh, Renderer, Scene, Theme, View, theme};

struct Gpu {
    surface: wgpu::Surface<'static>,
    device: wgpu::Device,
    queue: wgpu::Queue,
    renderer: Renderer,
    size: (u32, u32),
    native: WindowCompositionSurface,
    _visual: windows::Win32::Graphics::DirectComposition::IDCompositionVisual,
}

#[derive(Clone, Copy)]
enum Drag {
    Camera { last: Point<Pixels>, moved: bool },
    Cell { cube: usize, target: Option<(i32, i32)>, grab: Option<[f32; 3]> },
}

struct Space {
    editor: Entity<EditorState>,
    bridge: Arc<Bridge>,
    path: String,
    scene: Scene,
    builder: Builder,
    mesh: Mesh,
    rebuild: bool,
    built_ppu: f32,
    theme: Theme,
    display: Display,
    camera: Camera,
    gpu: Option<Gpu>,
    bounds: Bounds<Pixels>,
    scale: f32,
    drag: Option<Drag>,
    epoch: u64,
    focus: FocusHandle,
    message: String,
    frame: (f32, f32), // mesh ms, draw ms (CPU: build, encode, submit, present)
    frames: std::collections::VecDeque<Instant>,
    fitted: bool,
    about: bool,
    _subscriptions: Vec<Subscription>,
}

impl Space {
    fn new(source: String, path: String, bridge: Arc<Bridge>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let editor = cx.new(|cx| EditorState::new(window, cx).line_number(true).default_value(source));
        let subs = vec![cx.subscribe(&editor, |this, _, e: &InputEvent, cx| {
            if matches!(e, InputEvent::Change) {
                this.refresh(cx);
            }
        })];
        let mut this = Self {
            editor,
            bridge,
            path,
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
            scale: 1.0,
            drag: None,
            epoch: 0,
            focus: cx.focus_handle(),
            message: String::new(),
            frame: (0.0, 0.0),
            frames: Default::default(),
            fitted: false,
            about: false,
            _subscriptions: subs,
        };
        this.refresh(cx);
        this
    }

    // Every edit reruns the program in the bridge, after a pause; a source that does not
    // compile keeps the last building and says why.
    fn refresh(&mut self, cx: &mut Context<Self>) {
        self.epoch += 1;
        let epoch = self.epoch;
        let source = self.editor.read(cx).value().to_string();
        let (bridge, path) = (self.bridge.clone(), self.path.clone());
        cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(150)).await;
            let scene = cx.background_executor().spawn(async move { bridge.scene(&source, &path) }).await;
            let _ = this.update(cx, |s, cx| {
                if s.epoch != epoch {
                    return;
                }
                if scene.cubes.is_empty() && !s.scene.cubes.is_empty() {
                    s.message = scene.error.clone().or_else(|| scene.diagnostics.first().cloned()).unwrap_or_else(|| "no building".into());
                    s.scene.diagnostics = scene.diagnostics;
                } else {
                    s.message.clear();
                    s.scene = scene;
                    s.builder.scene_changed();
                    if s.display.t != u32::MAX && s.display.t as usize > s.scene.steps.len() {
                        s.display.t = u32::MAX;
                    }
                }
                s.rebuild = true;
                cx.notify();
            });
        })
        .detach();
    }

    fn size(&self) -> (f32, f32) {
        (f32::from(self.bounds.size.width) * self.scale, f32::from(self.bounds.size.height) * self.scale)
    }

    fn local(&self, p: Point<Pixels>) -> (f32, f32) {
        (f32::from(p.x - self.bounds.origin.x) * self.scale, f32::from(p.y - self.bounds.origin.y) * self.scale)
    }

    // ---- The GPU viewport: created on first paint, placed and drawn on every paint.

    fn draw(&mut self, window: &mut Window) -> anyhow::Result<()> {
        if self.gpu.is_none() {
            self.gpu = Some(create_gpu(window)?);
        }
        let dev = self.bounds.to_device_pixels(self.scale);
        let (w, h) = (dev.size.width.0.max(1) as u32, dev.size.height.0.max(1) as u32);
        if !self.fitted && !self.scene.cubes.is_empty() {
            self.mesh = self.builder.build(&self.scene, &self.theme, &self.display, self.camera.ppu);
            self.camera.fit(self.mesh.lo, self.mesh.hi, w as f32, h as f32);
            self.fitted = true;
            self.rebuild = true;
        }
        // Semantic zoom and roof orientation depend on the camera: rebuild when they move enough.
        let quarter = |y: f32| ((y / std::f32::consts::FRAC_PI_2).round() as i32).rem_euclid(4);
        if (self.camera.ppu / self.built_ppu.max(1e-3) - 1.0).abs() > 0.08 || quarter(self.camera.yaw) != quarter(self.display.yaw) {
            self.rebuild = true;
        }
        let gpu = self.gpu.as_mut().unwrap();
        let t0 = Instant::now();
        if self.rebuild {
            self.display.yaw = self.camera.yaw;
            self.mesh = self.builder.build(&self.scene, &self.theme, &self.display, self.camera.ppu);
            gpu.renderer.upload(&gpu.device, &self.mesh);
            self.built_ppu = self.camera.ppu;
            self.rebuild = false;
            self.frame.0 = t0.elapsed().as_secs_f32() * 1000.0;
        }
        let t1 = Instant::now();
        if gpu.size != (w, h) {
            gpu.surface.configure(&gpu.device, &surface_config(w, h));
            gpu.size = (w, h);
        }
        // Placing the visual also commits the composition device: the swap chain the
        // configure above set as its content becomes visible with it.
        gpu.native.platform_surface()?.set_bounds(dev)?;
        let frame = match gpu.surface.get_current_texture() {
            Ok(f) => f,
            Err(_) => {
                gpu.surface.configure(&gpu.device, &surface_config(w, h));
                gpu.surface.get_current_texture()?
            }
        };
        let view = frame.texture.create_view(&Default::default());
        let mut enc = gpu.device.create_command_encoder(&Default::default());
        gpu.renderer.render(&gpu.device, &gpu.queue, &mut enc, &view, [0, 0, w, h], &self.camera, self.theme.bg);
        gpu.queue.submit([enc.finish()]);
        frame.present();
        self.frame.1 = t1.elapsed().as_secs_f32() * 1000.0;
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
            Some(Hit::Cube(i)) if self.scene.cubes[i].editable => Drag::Cell { cube: i, target: None, grab: None },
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
                let c = &self.scene.cubes[cube];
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
                    (true, _, _) => String::new(),
                    (_, true, _) => "west or north of the plane: growing that way renumbers its cells".into(),
                    (_, _, true) => format!("swap with ({tx}, {ty})"),
                    _ => format!("move to ({tx}, {ty})"),
                };
                self.rebuild = true;
            }
            None => return,
        }
        cx.notify();
    }

    fn on_up(&mut self, e: &MouseUpEvent, window: &mut Window, cx: &mut Context<Self>) {
        let drag = self.drag.take();
        match drag {
            Some(Drag::Cell { cube, target: Some((tx, ty)), .. }) => {
                self.display.preview = None;
                self.rebuild = true;
                let c = &self.scene.cubes[cube];
                let action = serde_json::json!({ "kind": "move", "swap": true, "from": { "plane": c.plane, "x": c.x, "y": c.y }, "to": { "plane": c.plane, "x": tx, "y": ty } });
                self.apply(action, window, cx);
            }
            Some(Drag::Camera { moved: true, .. }) => {}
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
        self.display.selected = None;
        self.display.route = None;
        let range = match hit {
            Some(Hit::Cube(i)) => {
                self.display.selected = Some(i);
                self.scene.cubes[i].range
            }
            Some(Hit::Route(i)) => {
                self.display.route = Some(i);
                let from = self.scene.routes[i].from;
                let cell = self.scene.steps.iter().find(|s| s.step == from).map(|s| s.cell.clone());
                self.scene.cubes.iter().find(|c| Some(&c.id) == cell.as_ref()).and_then(|c| c.range)
            }
            None => None,
        };
        if let Some(r) = range {
            self.editor.update(cx, |s, cx| s.set_cursor_position(Position::new(r[0], r[1]), window, cx));
        }
        self.rebuild = true;
    }

    // A program edit: the bridge applies it with the editor model's own commands; the new
    // source replaces the text as one edit, so the editor's undo takes it back whole.
    fn apply(&mut self, action: serde_json::Value, window: &mut Window, cx: &mut Context<Self>) {
        let source = self.editor.read(cx).value().to_string();
        let edit = self.bridge.edit(&source, &self.path, action);
        if let Some(new) = edit.source {
            self.message = edit.summary.unwrap_or_default();
            self.editor.update(cx, |s, cx| s.replace_all(new, window, cx));
            self.refresh(cx);
        } else {
            self.message = edit.refused.or(edit.error).unwrap_or_else(|| "refused".into());
        }
    }

    fn on_key(&mut self, e: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let k = e.keystroke.key.as_str();
        let floors = self.scene.levels.len().max(1);
        match k {
            "t" => {
                self.theme = if self.theme.name == "Abyss" { theme::PORCELAIN } else { theme::ABYSS };
                apply_ui_theme(&self.theme, window, cx);
            }
            "e" => {
                self.display.explode = [0.0, 0.8, 1.6][([0.0, 0.8, 1.6].iter().position(|v| *v == self.display.explode).unwrap_or(0) + 1) % 3];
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
                    View::Section(k) if k + 1 < floors - 1 => View::Section(k + 1),
                    View::Section(_) => View::Whole,
                    _ if floors > 1 => View::Section(0),
                    v => v,
                }
            }
            "[" | "]" => {
                let n = self.scene.steps.len() as u32;
                let t = self.display.t.min(n);
                self.display.t = if k == "[" { t.saturating_sub(1).max(1) } else { (t + 1).min(n) };
            }
            "f" => self.fitted = false,
            "f1" => self.about = !self.about,
            "escape" => self.about = false,
            "delete" => {
                if let Some(c) = self.display.selected.and_then(|i| self.scene.cubes.get(i)) {
                    let kind = if e.keystroke.modifiers.shift { "void" } else { "blank" };
                    let action = serde_json::json!({ "kind": kind, "at": { "plane": c.plane, "x": c.x, "y": c.y } });
                    self.display.selected = None;
                    self.apply(action, window, cx);
                }
            }
            _ => return,
        }
        self.rebuild = true;
        cx.notify();
    }

    fn hud(&self) -> String {
        let s = &self.scene;
        let t = if self.display.t == u32::MAX { s.steps.len() as u32 } else { self.display.t };
        let view = match self.display.view {
            View::Whole => String::new(),
            View::Isolate(k) => format!("  π{k} only"),
            View::Section(k) => format!("  section above π{k}"),
        };
        format!(
            "{}{}   {}   t = {t} / {}{}{}   ·   {}   ·   mesh {:.1} ms  draw {:.1} ms  {} fps",
            s.error.as_ref().map(|e| format!("[{e}] ")).unwrap_or_else(|| format!("{} cubes  ", s.cubes.len())),
            s.output.join(" · "),
            s.status.clone().unwrap_or_default(),
            s.steps.len(),
            if self.display.explode > 0.0 { format!("  exploded ×{}", self.display.explode) } else { String::new() },
            view,
            self.theme.name,
            self.frame.0,
            self.frame.1,
            self.frames.len()
        )
    }
}

fn surface_config(w: u32, h: u32) -> wgpu::SurfaceConfiguration {
    wgpu::SurfaceConfiguration {
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        format: wgpu::TextureFormat::Bgra8Unorm,
        width: w,
        height: h,
        present_mode: wgpu::PresentMode::AutoNoVsync,
        desired_maximum_frame_latency: 2,
        alpha_mode: wgpu::CompositeAlphaMode::PreMultiplied,
        view_formats: vec![],
    }
}

// A native surface in the window's composition tree, and a DX12 swap chain as its content.
fn create_gpu(window: &mut Window) -> anyhow::Result<Gpu> {
    use windows::Win32::Graphics::DirectComposition::IDCompositionVisual;
    use windows::core::{IUnknown, Interface};
    let composition = window.enable_window_composition()?;
    let native = composition.create_native_surface()?;
    let handle = native.platform_surface()?.platform_handle()?;
    let unknown = handle.downcast::<IUnknown>().map_err(|_| anyhow::anyhow!("the native surface is not a DirectComposition visual"))?;
    let visual: IDCompositionVisual = unknown.cast()?;
    let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor { backends: wgpu::Backends::DX12, ..Default::default() });
    // SAFETY: the visual outlives the surface (both are kept in Gpu, the surface first).
    let surface = unsafe { instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CompositionVisual(visual.as_raw())) }?;
    let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions { compatible_surface: Some(&surface), ..Default::default() }))?;
    let (device, queue) = pollster::block_on(adapter.request_device(&Default::default()))?;
    let renderer = Renderer::new(&device, wgpu::TextureFormat::Bgra8Unorm);
    Ok(Gpu { surface, device, queue, renderer, size: (0, 0), native, _visual: visual })
}

// The editor's palette follows the architecture's: gpui-kit's own Default Light under
// Porcelain (the original non-Abyss appearance), its Dark with Abyss's ground otherwise.
fn apply_ui_theme(t: &Theme, window: &mut Window, cx: &mut App) {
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
        let cur = self.editor.read(cx).cursor_position();
        if self.drag.is_none() && self.display.route.is_none() {
            let at = self.scene.cubes.iter().position(|c| c.range.is_some_and(|r| (r[0], r[1]) <= (cur.line, cur.character) && (cur.line, cur.character) <= (r[2], r[3])));
            if at != self.display.selected && at.is_some() {
                self.display.selected = at;
                self.rebuild = true;
            }
        }
        let entity = cx.entity();
        let ui = UiTheme::global(cx);
        let (fg, border) = (ui.foreground, ui.border);
        let hud = self.hud();
        let message = self.message.clone();
        let warn: Hsla = rgb(self.theme.diagnostic).into();
        let muted = Hsla::from(rgb(self.theme.maths)).opacity(0.7);
        div()
            .size_full()
            .flex()
            .bg(rgb(self.theme.bg))
            .text_color(fg)
            .child(div().w(px(460.)).h_full().border_r_1().border_color(border).child(Editor::new(&self.editor).h_full()))
            .child(
                // The viewport: the architecture is a native surface laid under this div;
                // GPUI's base layer paints nothing here. Input and labels live in the
                // deferred layer, which is composited above the surface and hit-tested
                // there (bubble handlers beneath a native surface are not reached).
                div()
                    .flex_1()
                    .h_full()
                    .relative()
                    .child(
                        canvas(
                            |_, _, _| (),
                            move |bounds, _, window, cx| {
                                entity.update(cx, |s, _| {
                                    s.bounds = bounds;
                                    if let Err(e) = s.draw(window) {
                                        s.message = format!("viewport: {e}");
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
                            .on_scroll(cx.listener(Self::on_wheel))
                            .child(
                                div()
                                    .absolute()
                                    .bottom(px(10.))
                                    .left(px(16.))
                                    // ponytail: an opaque plate, because text drawn onto the overlay's
                                    // transparent pixels composites additively over the native surface.
                                    .bg(Hsla::from(rgb(self.theme.bg)))
                                    .px(px(6.))
                                    .py(px(2.))
                                    .rounded(px(4.))
                                    .flex()
                                    .flex_col()
                                    .gap(px(2.))
                                    .text_size(px(13.))
                                    .text_color(muted)
                                    .child(div().text_color(warn).child(message))
                                    .child(hud),
                            )
                            .children(self.about.then(|| about(&self.theme))),
                    )),
            )
    }
}

// F1: what this is, on a plate like the HUD's (see the note there).
fn about(t: &Theme) -> impl IntoElement {
    static LOGO: std::sync::LazyLock<Arc<Image>> =
        std::sync::LazyLock::new(|| Arc::new(Image::from_bytes(ImageFormat::Png, include_bytes!("../assets/y3-128.png").to_vec())));
    let ink = Hsla::from(rgb(t.maths));
    div()
        .absolute()
        .top(px(16.))
        .right(px(16.))
        .w(px(300.))
        .p(px(14.))
        .rounded(px(6.))
        .bg(Hsla::from(rgb(t.bg)))
        .border_1()
        .border_color(ink.opacity(0.25))
        .text_color(ink)
        .text_size(px(13.))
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
                .child(div().opacity(0.7).child("MIT · GPUI (gpui-kit) and wgpu · Pretendard, Sarasa Mono K (OFL)"))
                .child(div().opacity(0.7).child("F1 or Esc to close")),
        )
}

fn main() {
    let path = std::env::args().nth(1).unwrap_or_default();
    let source = std::fs::read_to_string(&path).unwrap_or_else(|_| "⟦ 일층\n    수는 1이다.\n    수를 말한다.\n    끝이다.\n⟧\n".into());
    let bridge = Arc::new(Bridge::spawn(&Bridge::default_script()).expect("node and the bridge"));
    gpui_kit::application().with_assets(gpui_kit::assets::Assets).run(move |cx| {
        gpui_kit::init(cx);
        cx.text_system()
            .add_fonts(vec![Cow::Borrowed(include_bytes!("../../fonts/Pretendard-Medium.otf")), Cow::Borrowed(include_bytes!("../../fonts/SarasaMonoK-Regular.ttf"))])
            .expect("fonts");
        let opts = WindowOptions { titlebar: Some(TitlebarOptions { title: Some(format!("Y3 — {}", std::path::Path::new(&path).file_name().map_or("공간".into(), |n| n.to_string_lossy())).into()), ..Default::default() }), window_bounds: Some(WindowBounds::Windowed(Bounds::centered(None, size(px(1440.), px(880.)), cx))), ..Default::default() };
        let (source, path, bridge) = (source.clone(), path.clone(), bridge.clone());
        gpui_kit::open_window(opts, cx, move |window, cx| {
            apply_ui_theme(&theme::PORCELAIN, window, cx);
            let space = cx.new(|cx| Space::new(source, path, bridge, window, cx));
            // The viewport has the keys until the editor is clicked.
            let focus = space.read(cx).focus.clone();
            window.focus(&focus, cx);
            space
        })
        .detach_and_log_err(cx);
    });
}
