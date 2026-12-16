//! Regenerates the icons from the canonical logo (`ide/assets/y3-logo.svg`):
//! `cargo run -p y3-ide --example icons` (from desktop/). The logo's shapes are used as they
//! are, centred by their drawn extent. Writes ide/assets/y3.ico and ide/assets/y3-128.png on
//! a dark tile, so the gold and pale blue read on light taskbars and Porcelain, and
//! ../docs/images/y3-icon.svg with no tile.
use std::fmt::Write as _;

const TILE: &str = "#000c18"; // Abyss background

/// The logo in a square, on a rounded tile if `radius` is given; `fill` is the share of the
/// square the mark's height takes.
fn icon(logo: &str, fill: f32, radius: Option<f32>) -> String {
    let body = &logo[logo.find("<path").expect("paths")..logo.rfind("/>").expect("end") + 2];
    // The drawn extent of the mark, strokes included, in the logo's own units.
    let tree = resvg::usvg::Tree::from_str(logo, &Default::default()).expect("logo");
    let b = tree.root().abs_stroke_bounding_box();
    let s = fill * 460.0 / b.height();
    let (tx, ty) = (230.0 - s * (b.left() + b.right()) / 2.0, 230.0 - s * (b.top() + b.bottom()) / 2.0);
    let tile = radius.map(|r| format!(r#"<rect width="460" height="460" rx="{r}" fill="{TILE}"/>"#)).unwrap_or_default();
    let mut out = String::new();
    write!(out, r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 460 460"><title>Y3</title>{tile}<g transform="translate({tx:.2} {ty:.2}) scale({s:.4})">{body}</g></svg>"#).unwrap();
    out
}

fn png(svg: &str, size: u32) -> Vec<u8> {
    let tree = resvg::usvg::Tree::from_str(svg, &Default::default()).expect("svg");
    let mut map = resvg::tiny_skia::Pixmap::new(size, size).unwrap();
    let k = size as f32 / 460.0;
    resvg::render(&tree, resvg::tiny_skia::Transform::from_scale(k, k), &mut map.as_mut());
    map.encode_png().unwrap()
}

fn main() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let logo = std::fs::read_to_string(root.join("desktop/ide/assets/y3-logo.svg")).expect("y3-logo.svg");
    // Small sizes give the mark more of the tile, so its strokes survive.
    let at = |size: u32| match size {
        ..=16 => icon(&logo, 0.94, Some(60.0)),
        ..=32 => icon(&logo, 0.88, Some(76.0)),
        _ => icon(&logo, 0.80, Some(92.0)),
    };
    // ICO with PNG entries (Windows Vista and later).
    let sizes = [16u32, 20, 24, 32, 40, 48, 64, 256];
    let images: Vec<Vec<u8>> = sizes.iter().map(|&n| png(&at(n), n)).collect();
    let mut ico = vec![0, 0, 1, 0];
    ico.extend((sizes.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * sizes.len() as u32;
    for (n, data) in sizes.iter().zip(&images) {
        let b = if *n >= 256 { 0 } else { *n as u8 };
        ico.extend([b, b, 0, 0, 1, 0, 32, 0]);
        ico.extend((data.len() as u32).to_le_bytes());
        ico.extend(offset.to_le_bytes());
        offset += data.len() as u32;
    }
    for data in &images {
        ico.extend(data);
    }
    let assets = root.join("desktop/ide/assets");
    std::fs::create_dir_all(&assets).unwrap();
    std::fs::write(assets.join("y3.ico"), ico).unwrap();
    std::fs::write(assets.join("y3-128.png"), png(&at(128), 128)).unwrap();
    std::fs::write(root.join("docs/images/y3-icon.svg"), icon(&logo, 0.80, None)).unwrap();
    println!("icons written for sizes {sizes:?}");
}
