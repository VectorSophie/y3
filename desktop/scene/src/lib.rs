//! The Y3 architecture for native hosts. The TypeScript bridge owns the language, the
//! runtime, the notation, the routes and the edits; this crate turns its scene into
//! geometry and draws it with wgpu into whatever texture a host gives it. It knows
//! nothing of GPUI: the IDE (desktop/ide) hosts it, and so could any other window.
pub mod bridge;
pub mod camera;
mod glyph;
pub mod mesh;
pub mod render;
pub mod theme;

pub use bridge::{Bridge, Scene};
pub use camera::{Camera, Hit};
pub use mesh::{Builder, Display, Mesh, View};
pub use render::Renderer;
pub use theme::Theme;
