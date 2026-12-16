//! The Y3 architecture for native hosts. The engine (`y3-engine`) says what a program is
//! and did; this crate turns that into a building: where its cubes stand, how its routes
//! run, its mathematics typeset on the faces, drawn with wgpu into whatever texture a host
//! gives it. It knows no language and no GPUI: the IDE (desktop/ide) hosts it, and so
//! could any other window. Nothing here can change a program.
pub mod camera;
pub mod geometry;
pub mod massing;
pub mod math;
pub mod mesh;
pub mod render;
pub mod routes;
pub mod scene;
pub mod theme;
pub mod view;

pub use camera::{Camera, Hit};
pub use math::Typesetter;
pub use mesh::{Builder, Display, Mesh, View};
pub use render::Renderer;
pub use scene::Scene;
pub use theme::Theme;
