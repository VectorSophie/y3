//! The architecture drawn with wgpu: multisampled, depth-tested, into its own targets,
//! then copied by a draw (no CPU readback) into a rectangle of whatever texture the host
//! presents: a composition swap chain under GPUI, the frame itself under Floem.
use crate::camera::Camera;
use crate::mesh::{Mesh, Vertex};
use wgpu::util::DeviceExt;

const SAMPLES: u32 = 4;
const DEPTH: wgpu::TextureFormat = wgpu::TextureFormat::Depth32Float;

const SHADER: &str = r#"
struct U { r0: vec4f, r1: vec4f, r2: vec4f, opt: vec4f };
@group(0) @binding(0) var<uniform> u: U;
struct Out { @builtin(position) p: vec4f, @location(0) c: vec4f };
fn lin(c: vec3f) -> vec3f { return select(pow((c + vec3f(0.055)) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(0.04045)); }
fn vert(pos: vec3f, col: vec4f, bias: f32) -> Out {
  let q = vec4f(pos, 1.0);
  var o: Out;
  o.p = vec4f(dot(u.r0, q), dot(u.r1, q), dot(u.r2, q) - bias, 1.0);
  var rgb = col.rgb;
  if (u.opt.x > 0.5) { rgb = lin(rgb); }
  o.c = vec4f(rgb * col.a, col.a);
  return o;
}
@vertex fn vs(@location(0) pos: vec3f, @location(1) col: vec4f) -> Out { return vert(pos, col, 0.0); }
@vertex fn vs_line(@location(0) pos: vec3f, @location(1) col: vec4f) -> Out { return vert(pos, col, 0.0008); }
@fragment fn fs(i: Out) -> @location(0) vec4f { return i.c; }

@group(0) @binding(0) var img: texture_2d<f32>;
@group(0) @binding(1) var<uniform> origin: vec4f;
@vertex fn blit_vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let x = f32((i << 1u) & 2u);
  let y = f32(i & 2u);
  return vec4f(x * 2.0 - 1.0, 1.0 - y * 2.0, 0.0, 1.0);
}
@fragment fn blit_fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  return textureLoad(img, vec2i(p.xy - origin.xy), 0);
}
"#;

struct Targets {
    size: (u32, u32),
    color: wgpu::TextureView,
    depth: wgpu::TextureView,
    bind: wgpu::BindGroup,
}

pub struct Renderer {
    format: wgpu::TextureFormat,
    uniforms: wgpu::Buffer,
    origin: wgpu::Buffer,
    bind: wgpu::BindGroup,
    solid: wgpu::RenderPipeline,
    glass: wgpu::RenderPipeline,
    xray: wgpu::RenderPipeline,
    lines: wgpu::RenderPipeline,
    blit: wgpu::RenderPipeline,
    blit_layout: wgpu::BindGroupLayout,
    buffers: [Option<(wgpu::Buffer, u32)>; 4],
    targets: Option<Targets>,
    resolve: Option<wgpu::Texture>,
}

impl Renderer {
    pub fn new(device: &wgpu::Device, format: wgpu::TextureFormat) -> Self {
        let module = device.create_shader_module(wgpu::ShaderModuleDescriptor { label: Some("y3"), source: wgpu::ShaderSource::Wgsl(SHADER.into()) });
        let uniforms = device.create_buffer(&wgpu::BufferDescriptor { label: None, size: 64, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let origin = device.create_buffer(&wgpu::BufferDescriptor { label: None, size: 16, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: None,
            entries: &[wgpu::BindGroupLayoutEntry { binding: 0, visibility: wgpu::ShaderStages::VERTEX, ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None }, count: None }],
        });
        let bind = device.create_bind_group(&wgpu::BindGroupDescriptor { label: None, layout: &layout, entries: &[wgpu::BindGroupEntry { binding: 0, resource: uniforms.as_entire_binding() }] });
        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: None, bind_group_layouts: &[&layout], push_constant_ranges: &[] });
        let premultiplied = Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING);
        let pipeline = |vs: &str, topology, write: bool, compare| {
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: None,
                layout: Some(&pl),
                vertex: wgpu::VertexState {
                    module: &module,
                    entry_point: Some(vs),
                    compilation_options: Default::default(),
                    buffers: &[wgpu::VertexBufferLayout { array_stride: std::mem::size_of::<Vertex>() as u64, step_mode: wgpu::VertexStepMode::Vertex, attributes: &wgpu::vertex_attr_array![0 => Float32x3, 1 => Float32x4] }],
                },
                fragment: Some(wgpu::FragmentState { module: &module, entry_point: Some("fs"), compilation_options: Default::default(), targets: &[Some(wgpu::ColorTargetState { format, blend: premultiplied, write_mask: wgpu::ColorWrites::ALL })] }),
                primitive: wgpu::PrimitiveState { topology, ..Default::default() },
                depth_stencil: Some(wgpu::DepthStencilState { format: DEPTH, depth_write_enabled: write, depth_compare: compare, stencil: Default::default(), bias: Default::default() }),
                multisample: wgpu::MultisampleState { count: SAMPLES, ..Default::default() },
                multiview: None,
                cache: None,
            })
        };
        use wgpu::{CompareFunction as C, PrimitiveTopology as T};
        let solid = pipeline("vs", T::TriangleList, true, C::LessEqual);
        let glass = pipeline("vs", T::TriangleList, false, C::LessEqual);
        let xray = pipeline("vs", T::TriangleList, false, C::Greater); // only where something nearer hides it
        let lines = pipeline("vs_line", T::LineList, false, C::LessEqual);

        let blit_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: None,
            entries: &[
                wgpu::BindGroupLayoutEntry { binding: 0, visibility: wgpu::ShaderStages::FRAGMENT, ty: wgpu::BindingType::Texture { sample_type: wgpu::TextureSampleType::Float { filterable: false }, view_dimension: wgpu::TextureViewDimension::D2, multisampled: false }, count: None },
                wgpu::BindGroupLayoutEntry { binding: 1, visibility: wgpu::ShaderStages::FRAGMENT, ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None }, count: None },
            ],
        });
        let bpl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: None, bind_group_layouts: &[&blit_layout], push_constant_ranges: &[] });
        let blit = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("y3 blit"),
            layout: Some(&bpl),
            vertex: wgpu::VertexState { module: &module, entry_point: Some("blit_vs"), compilation_options: Default::default(), buffers: &[] },
            fragment: Some(wgpu::FragmentState { module: &module, entry_point: Some("blit_fs"), compilation_options: Default::default(), targets: &[Some(format.into())] }),
            primitive: Default::default(),
            depth_stencil: None,
            multisample: Default::default(),
            multiview: None,
            cache: None,
        });
        Self { format, uniforms, origin, bind, solid, glass, xray, lines, blit, blit_layout, buffers: [None, None, None, None], targets: None, resolve: None }
    }

    pub fn upload(&mut self, device: &wgpu::Device, mesh: &Mesh) {
        let make = |v: &[Vertex]| (!v.is_empty()).then(|| (device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: None, contents: bytemuck::cast_slice(v), usage: wgpu::BufferUsages::VERTEX }), v.len() as u32));
        self.buffers = [make(&mesh.solid), make(&mesh.lines), make(&mesh.glass), make(&mesh.xray)];
    }

    fn targets(&mut self, device: &wgpu::Device, w: u32, h: u32) {
        if self.targets.as_ref().is_some_and(|t| t.size == (w, h)) {
            return;
        }
        let tex = |format, samples, usage| {
            device.create_texture(&wgpu::TextureDescriptor { label: None, size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 }, mip_level_count: 1, sample_count: samples, dimension: wgpu::TextureDimension::D2, format, usage, view_formats: &[] })
        };
        let color = tex(self.format, SAMPLES, wgpu::TextureUsages::RENDER_ATTACHMENT).create_view(&Default::default());
        let depth = tex(DEPTH, SAMPLES, wgpu::TextureUsages::RENDER_ATTACHMENT).create_view(&Default::default());
        let resolve = tex(self.format, 1, wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING);
        let view = resolve.create_view(&Default::default());
        let bind = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.blit_layout,
            entries: &[wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&view) }, wgpu::BindGroupEntry { binding: 1, resource: self.origin.as_entire_binding() }],
        });
        self.resolve = Some(resolve);
        self.targets = Some(Targets { size: (w, h), color, depth, bind });
    }

    /// Draws the uploaded mesh into `rect` (x, y, w, h in the target's pixels) of `target`,
    /// keeping whatever the target holds outside it.
    #[allow(clippy::too_many_arguments)]
    pub fn render(&mut self, device: &wgpu::Device, queue: &wgpu::Queue, encoder: &mut wgpu::CommandEncoder, target: &wgpu::TextureView, rect: [u32; 4], camera: &Camera, bg: u32) {
        let [x, y, w, h] = rect;
        if w == 0 || h == 0 {
            return;
        }
        self.targets(device, w, h);
        let rows = camera.rows(w as f32, h as f32);
        let srgb = if self.format.is_srgb() { 1.0f32 } else { 0.0 };
        let u: [[f32; 4]; 4] = [rows[0], rows[1], rows[2], [srgb, 0.0, 0.0, 0.0]];
        queue.write_buffer(&self.uniforms, 0, bytemuck::cast_slice(&u));
        queue.write_buffer(&self.origin, 0, bytemuck::cast_slice(&[x as f32, y as f32, 0.0, 0.0]));
        let t = self.targets.as_ref().unwrap();
        let view = self.resolve.as_ref().unwrap().create_view(&Default::default());
        let c = crate::theme::rgba(bg, 1.0).map(|v| if srgb > 0.5 { srgb_to_linear(v) } else { v } as f64);
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("y3 scene"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &t.color,
                    depth_slice: None,
                    resolve_target: Some(&view),
                    ops: wgpu::Operations { load: wgpu::LoadOp::Clear(wgpu::Color { r: c[0], g: c[1], b: c[2], a: 1.0 }), store: wgpu::StoreOp::Discard },
                })],
                depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment { view: &t.depth, depth_ops: Some(wgpu::Operations { load: wgpu::LoadOp::Clear(1.0), store: wgpu::StoreOp::Discard }), stencil_ops: None }),
                timestamp_writes: None,
                occlusion_query_set: None,
            });
            pass.set_bind_group(0, &self.bind, &[]);
            for (pipeline, b) in [(&self.solid, &self.buffers[0]), (&self.lines, &self.buffers[1]), (&self.glass, &self.buffers[2]), (&self.xray, &self.buffers[3])] {
                if let Some((buf, n)) = b {
                    pass.set_pipeline(pipeline);
                    pass.set_vertex_buffer(0, buf.slice(..));
                    pass.draw(0..*n, 0..1);
                }
            }
        }
        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("y3 blit"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment { view: target, depth_slice: None, resolve_target: None, ops: wgpu::Operations { load: wgpu::LoadOp::Load, store: wgpu::StoreOp::Store } })],
            depth_stencil_attachment: None,
            timestamp_writes: None,
            occlusion_query_set: None,
        });
        pass.set_pipeline(&self.blit);
        pass.set_bind_group(0, &t.bind, &[]);
        pass.set_viewport(x as f32, y as f32, w as f32, h as f32, 0.0, 1.0);
        pass.set_scissor_rect(x, y, w, h);
        pass.draw(0..3, 0..1);
    }
}

fn srgb_to_linear(c: f32) -> f32 {
    if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
}
