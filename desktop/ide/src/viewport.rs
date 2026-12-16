//! The GPU viewport: a DX12 swap chain as the content of a DirectComposition visual that
//! gpui-fast places between GPUI's base content and its overlays. Depth-tested,
//! multisampled, composited by the system, never read back.
use crate::gpui::*;
use y3_scene::{Camera, Mesh, Renderer, Theme};

pub struct Gpu {
    surface: wgpu::Surface<'static>,
    device: wgpu::Device,
    queue: wgpu::Queue,
    renderer: Renderer,
    size: (u32, u32),
    native: WindowCompositionSurface,
    _visual: windows::Win32::Graphics::DirectComposition::IDCompositionVisual,
}

impl Gpu {
    // A native surface in the window's composition tree, and a swap chain as its content.
    pub fn new(window: &mut Window) -> anyhow::Result<Self> {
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
        Ok(Self { surface, device, queue, renderer, size: (0, 0), native, _visual: visual })
    }

    pub fn upload(&mut self, mesh: &Mesh) {
        self.renderer.upload(&self.device, mesh);
    }

    pub fn draw(&mut self, bounds: Bounds<DevicePixels>, camera: &Camera, theme: &Theme) -> anyhow::Result<()> {
        let (w, h) = (bounds.size.width.0.max(1) as u32, bounds.size.height.0.max(1) as u32);
        if self.size != (w, h) {
            self.surface.configure(&self.device, &surface_config(w, h));
            self.size = (w, h);
        }
        // Placing the visual also commits the composition device: the swap chain the
        // configure above set as its content becomes visible with it.
        self.native.platform_surface()?.set_bounds(bounds)?;
        let frame = match self.surface.get_current_texture() {
            Ok(f) => f,
            Err(_) => {
                self.surface.configure(&self.device, &surface_config(w, h));
                self.surface.get_current_texture()?
            }
        };
        let view = frame.texture.create_view(&Default::default());
        let mut enc = self.device.create_command_encoder(&Default::default());
        self.renderer.render(&self.device, &self.queue, &mut enc, &view, [0, 0, w, h], camera, theme.bg);
        self.queue.submit([enc.finish()]);
        frame.present();
        Ok(())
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
