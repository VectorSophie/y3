//! Two first-class palettes over the same geometry, notation and behaviour. Material,
//! outline, transparency, selection and diagnostic colours are separate fields.

#[derive(Clone, Debug)]
pub struct Theme {
    pub name: &'static str,
    pub bg: u32,
    /// Faces in order east, west, top, bottom, south, north: flat colour by orientation
    /// stands in for light. Ran, never ran, callable.
    pub ran: [u32; 6],
    pub quiet: [u32; 6],
    pub call: [u32; 6],
    /// Colour blocking by floor: each level's tint and how much of it the faces take.
    pub levels: &'static [u32],
    pub block: f32,
    pub edge: (u32, f32),
    pub maths: u32,      // the roof: the operation
    pub instance: u32,   // south: what the selected execution did
    pub space: u32,      // east: coordinates and heading
    pub time: u32,       // north: moments and temporal relations
    pub context: u32,    // west: frame, depth, arrival
    pub literal: u32,    // numbers and text in the source
    pub floor: (u32, f32), // dividing planes
    pub floor_edge: (u32, f32),
    pub glass: f32, // opacity of structures made transparent (above a section, outside an isolated floor)
    pub step: (u32, u32), // band top, band side
    pub moves: (u32, u32),
    pub ribbon: (u32, u32), // temporal relations
    pub selection: u32,
    pub cursor: u32,
    pub diagnostic: u32,
}

pub const ABYSS: Theme = Theme {
    name: "Abyss",
    bg: 0x000c18,
    ran: [0x1b3156, 0x132643, 0x2b4874, 0x0a1426, 0x12213a, 0x152a4a],
    quiet: [0x15284a, 0x0f1f39, 0x1f365b, 0x0a1426, 0x0e1b32, 0x10213c],
    call: [0x252a5a, 0x1b1f48, 0x363d78, 0x0c0d24, 0x181c42, 0x1d2250],
    levels: &[0x2b4874, 0x2b5874, 0x3a4878, 0x2b6070],
    block: 0.18,
    edge: (0x7d9cd0, 0.55),
    maths: 0xc6d4f2,
    instance: 0x9fb6e6,
    space: 0x7f96c8,
    time: 0xe58a76,
    context: 0x8aa0cc,
    literal: 0x86c5a4,
    floor: (0x6688cc, 0.07),
    floor_edge: (0x7d9cd0, 0.6),
    glass: 0.16,
    step: (0x5f7fbc, 0x263a66),
    moves: (0x4c6aa6, 0x263a66),
    ribbon: (0xdf634e, 0x7d3226),
    selection: 0xa9c2f0,
    cursor: 0xddbb88,
    diagnostic: 0xff5a3c,
};

pub const PORCELAIN: Theme = Theme {
    name: "Porcelain",
    bg: 0xf5f4f0,
    ran: [0xd4d8dd, 0xdfe2e6, 0xffffff, 0xc4c8ce, 0xe5e8eb, 0xd9dce0],
    quiet: [0xdcdfe3, 0xe4e6e9, 0xf6f6f4, 0xcccfd3, 0xeaecee, 0xe0e2e5],
    call: [0xcfd5e4, 0xdbe0ec, 0xf1f3fb, 0xc2c8d8, 0xe1e5f0, 0xd6dbe8],
    levels: &[0xffffff, 0xf3e9d8, 0xdfe9f3, 0xebe3f0],
    block: 0.55,
    edge: (0x343e4c, 0.85),
    maths: 0x182333,
    instance: 0x24344c,
    space: 0x4a5a72,
    time: 0xb3301f,
    context: 0x55647a,
    literal: 0x2c7a58,
    floor: (0x7f93b0, 0.12),
    floor_edge: (0x343e4c, 0.55),
    glass: 0.22,
    step: (0x5a78b0, 0x2e4470),
    moves: (0x3f5f9e, 0x2a3f6a),
    ribbon: (0xc43827, 0x7a2216),
    selection: 0x2f6fd6,
    cursor: 0xc8902e,
    diagnostic: 0xd7263d,
};

pub fn rgba(c: u32, a: f32) -> [f32; 4] {
    [((c >> 16) & 255) as f32 / 255.0, ((c >> 8) & 255) as f32 / 255.0, (c & 255) as f32 / 255.0, a]
}

/// `a` moved toward `b` by `t`, in sRGB (flat colours, as in the drawings).
pub fn mix(a: u32, b: u32, t: f32) -> u32 {
    let ch = |s: u32| {
        let (x, y) = (((a >> s) & 255) as f32, ((b >> s) & 255) as f32);
        ((x + (y - x) * t).round() as u32) << s
    };
    ch(16) | ch(8) | ch(0)
}
