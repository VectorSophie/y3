//! The runtime bridge (bridge/bridge.mjs, Node): one JSON request a line, one answer a line.
use serde::Deserialize;
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::Mutex;

/// A typeset formula: a display list in em units, y down, origin at the top left.
#[derive(Deserialize, Clone, Debug)]
pub struct Ts {
    pub w: f32,
    pub h: f32,
    pub ops: Vec<Op>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Op {
    pub k: String, // "path" | "rect" | "text" (a Korean run, Pretendard Medium, baseline at the origin)
    pub m: [f32; 6],
    pub d: Option<String>,
    pub x: Option<f32>,
    pub y: Option<f32>,
    pub w: Option<f32>,
    pub h: Option<f32>,
    pub s: Option<String>,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct Roof {
    pub glyph: Option<Ts>,
    pub compact: Option<Ts>,
    pub expanded: Option<Ts>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Cube {
    pub id: String,
    pub plane: String,
    pub x: i32,
    pub y: i32,
    pub at: [f32; 3],
    pub kind: String,
    pub text: String,
    #[serde(default)]
    pub editable: bool,
    pub range: Option<[u32; 4]>,
    #[serde(default)]
    pub visits: Vec<u32>,
    pub roof: Option<Roof>,
    #[serde(default)]
    pub temporal: bool,
    #[serde(default)]
    pub space: Vec<Ts>,
    #[serde(default)]
    pub time: Vec<Ts>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Blank {
    pub plane: String,
    pub x: i32,
    pub y: i32,
    pub at: [f32; 3],
}

#[derive(Deserialize, Clone, Debug)]
pub struct Floor {
    pub plane: String,
    pub kind: String,
    pub title: String,
    pub z: i32,
    pub y: f32,
    pub rect: [f32; 4], // x0, z0, x1, z1
    pub label: Option<Ts>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Step {
    pub step: u32,
    pub cell: String,
    #[serde(default)]
    pub instance: Vec<Ts>,
    #[serde(default)]
    pub context: Vec<Ts>,
    pub heading: Option<Ts>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Thread {
    pub kind: String,
    pub settled: bool,
    pub n: u32,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Route {
    pub style: String,
    pub points: Vec<[f32; 3]>,
    pub head: bool,
    pub ghost: bool,
    pub face: Option<[f32; 3]>,
    pub from: u32,
    pub to: u32,
    pub part: Option<String>,
    pub thread: Option<Thread>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct System {
    pub steps: Vec<u32>,
    pub tex: Option<Ts>,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Scene {
    pub cubes: Vec<Cube>,
    pub blanks: Vec<Blank>,
    pub floors: Vec<Floor>,
    pub steps: Vec<Step>,
    pub routes: Vec<Route>,
    pub systems: Vec<System>,
    pub levels: Vec<f32>,
    pub output: Vec<String>,
    pub status: Option<String>,
    pub diagnostics: Vec<String>,
    pub outcome: Option<Ts>,
    pub error: Option<String>,
}

impl Scene {
    /// The floor index (0 = lowest) of a lattice height.
    pub fn level(&self, y: f32) -> usize {
        self.levels.iter().position(|l| (l - y).abs() < 1e-3).unwrap_or(0)
    }
    /// The execution each cube shows: its latest at or before `t` (None: never ran by then).
    pub fn instance(&self, cube: &Cube, t: u32) -> Option<&Step> {
        self.steps.iter().rev().find(|s| s.step <= t && s.cell == cube.id)
    }
}

/// What an edit produced: the new source, or why it was refused (the source is untouched).
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Edit {
    pub source: Option<String>,
    pub summary: Option<String>,
    pub refused: Option<String>,
    pub error: Option<String>,
}

pub struct Bridge {
    io: Mutex<(ChildStdin, BufReader<ChildStdout>)>,
    child: Mutex<Child>,
}

impl Bridge {
    pub fn spawn(script: &Path) -> std::io::Result<Self> {
        let mut cmd = Command::new("node");
        cmd.arg(script).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        #[cfg(windows)]
        std::os::windows::process::CommandExt::creation_flags(&mut cmd, 0x0800_0000); // CREATE_NO_WINDOW
        let mut child = cmd.spawn()?;
        let io = (child.stdin.take().unwrap(), BufReader::new(child.stdout.take().unwrap()));
        Ok(Self { io: Mutex::new(io), child: Mutex::new(child) })
    }

    /// The bridge beside this crate, unless Y3_BRIDGE names another.
    pub fn default_script() -> std::path::PathBuf {
        std::env::var_os("Y3_BRIDGE").map(Into::into).unwrap_or_else(|| concat!(env!("CARGO_MANIFEST_DIR"), "/../bridge/bridge.mjs").into())
    }

    pub fn ask(&self, request: &Value) -> Value {
        let mut io = self.io.lock().unwrap();
        if writeln!(io.0, "{request}").and_then(|_| io.0.flush()).is_err() {
            return json!({ "error": "the bridge has closed" });
        }
        let mut line = String::new();
        let _ = io.1.read_line(&mut line);
        serde_json::from_str(&line).unwrap_or_else(|e| json!({ "error": format!("bridge: {e}") }))
    }

    pub fn scene(&self, source: &str, path: &str) -> Scene {
        let v = self.ask(&json!({ "op": "scene", "source": source, "path": path }));
        serde_json::from_value(v).unwrap_or_else(|e| Scene { error: Some(format!("scene: {e}")), ..Default::default() })
    }

    pub fn edit(&self, source: &str, path: &str, action: Value) -> Edit {
        let v = self.ask(&json!({ "op": "edit", "source": source, "path": path, "action": action }));
        serde_json::from_value(v).unwrap_or_default()
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        let _ = self.child.lock().unwrap().kill();
    }
}
