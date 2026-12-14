//! A still of a program, headless: `still <file.y3> <out.ppm> [abyss|porcelain] [explode] [whole|isolate:k|section:k] [yaw] [zoom] [WxH]`.
//! Checks the whole path (bridge → mesh → renderer) without a host. Reading back is for this tool only.
use y3_scene::{Bridge, Builder, Camera, Display, Renderer, View, theme};

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let source = std::fs::read_to_string(&a[1]).expect("source");
    let theme = if a.get(3).map(String::as_str) == Some("porcelain") { theme::PORCELAIN } else { theme::ABYSS };
    let explode: f32 = a.get(4).and_then(|s| s.parse().ok()).unwrap_or(0.0);
    let view = match a.get(5).map(String::as_str).unwrap_or("whole").split_once(':') {
        Some(("isolate", k)) => View::Isolate(k.parse().unwrap()),
        Some(("section", k)) => View::Section(k.parse().unwrap()),
        _ => View::Whole,
    };
    let (w, h) = a.get(8).and_then(|s| s.split_once('x')).map(|(w, h)| (w.parse().unwrap(), h.parse().unwrap())).unwrap_or((1600u32, 1000u32));
    let bridge = Bridge::spawn(&Bridge::default_script()).expect("node");
    let t0 = std::time::Instant::now();
    let scene = bridge.scene(&source, &a[1]);
    let t_bridge = t0.elapsed();
    if let Some(e) = &scene.error { eprintln!("bridge: {e}"); }
    let mut camera = Camera::default();
    if let Some(y) = a.get(6).and_then(|s| s.parse::<f32>().ok()) { camera.yaw = y; }
    let display = Display { explode, view, yaw: camera.yaw, ..Default::default() };
    let mut builder = Builder::default();
    let mesh = builder.build(&scene, &theme, &display, 60.0);
    camera.fit(mesh.lo, mesh.hi, w as f32, h as f32);
    if let Some(z) = a.get(7).and_then(|s| s.parse::<f32>().ok()) { camera.ppu *= z; }
    let t1 = std::time::Instant::now();
    let mesh = builder.build(&scene, &theme, &display, camera.ppu);
    let t_mesh = t1.elapsed();

    let instance = wgpu::Instance::default();
    let adapter = pollster::block_on(instance.request_adapter(&Default::default())).expect("adapter");
    let (device, queue) = pollster::block_on(adapter.request_device(&Default::default())).expect("device");
    let format = wgpu::TextureFormat::Rgba8UnormSrgb;
    let target = device.create_texture(&wgpu::TextureDescriptor { label: None, size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 }, mip_level_count: 1, sample_count: 1, dimension: wgpu::TextureDimension::D2, format, usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC, view_formats: &[] });
    let mut r = Renderer::new(&device, format);
    r.upload(&device, &mesh);
    let mut enc = device.create_command_encoder(&Default::default());
    r.render(&device, &queue, &mut enc, &target.create_view(&Default::default()), [0, 0, w, h], &camera, theme.bg);
    let buf = device.create_buffer(&wgpu::BufferDescriptor { label: None, size: (w * h * 4) as u64, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
    enc.copy_texture_to_buffer(target.as_image_copy(), wgpu::TexelCopyBufferInfo { buffer: &buf, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(w * 4), rows_per_image: None } }, target.size());
    queue.submit([enc.finish()]);
    buf.slice(..).map_async(wgpu::MapMode::Read, |_| {});
    device.poll(wgpu::PollType::wait_indefinitely()).unwrap();
    let px = buf.slice(..).get_mapped_range();
    let mut out = format!("P6\n{w} {h}\n255\n").into_bytes();
    for p in px.chunks(4) { out.extend_from_slice(&p[..3]); }
    std::fs::write(&a[2], out).unwrap();
    println!("bridge {:?}  mesh {:?}  tris {}  lines {}  glass {}  cubes {}  routes {}  ppu {:.0}", t_bridge, t_mesh, mesh.solid.len() / 3, mesh.lines.len() / 2, mesh.glass.len() / 3, scene.cubes.len(), scene.routes.len(), camera.ppu);
}
