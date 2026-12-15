//! What the engine says a program is (`engine/lib/view`): planes and cells, their
//! mathematics as TeX, what each execution did, relations through time. Facts only;
//! where anything stands, and how it looks, is decided here in the scene library.
use serde::Deserialize;

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct View {
    pub modules: Vec<String>,
    pub planes: Vec<Plane>,
    pub path: Vec<Visit>,
    pub executions: Vec<Execution>,
    pub threads: Vec<Thread>,
    pub systems: Vec<System>,
    pub output: Vec<String>,
    pub status: Option<String>,
    pub outcome: Option<String>,
    pub diagnostics: Vec<Diagnostic>,
}

#[derive(Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum PlaneKind {
    Floor,
    Callable,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Plane {
    pub key: String,
    pub kind: PlaneKind,
    pub title: String,
    pub signature: Option<String>,
    pub z: i32,
    pub width: i32,
    pub height: i32,
    pub label: String,
    pub cells: Vec<Vec<Cell>>,
}

/// `text` is None for a cell with no sentence: a blank if the source has it, VOID if not.
#[derive(Deserialize, Clone, Debug)]
pub struct Cell {
    pub id: Option<String>,
    pub text: Option<String>,
    /// Line, column, end line, end column: 0-based, UTF-16 columns.
    pub range: Option<[u32; 4]>,
    #[serde(default)]
    pub visits: Vec<u32>,
    pub math: Option<Math>,
    #[serde(default)]
    pub temporal: bool,
    #[serde(default)]
    pub space: Vec<String>,
    #[serde(default)]
    pub time: Vec<String>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Math {
    pub glyph: String,
    pub compact: String,
    pub expanded: String,
}

/// One step of the run: where the pointer stood and how it came there.
#[derive(Deserialize, Clone, Debug)]
pub struct Visit {
    pub step: u32,
    pub plane: String,
    pub x: i32,
    pub y: i32,
    pub jump: Option<Jump>,
}

#[derive(Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Jump {
    Call,
    Return,
    Back,
    Floor,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Execution {
    pub step: u32,
    pub sentence: Option<String>,
    pub effects: Vec<String>,
    pub instance: Vec<String>,
    pub context: Vec<String>,
    pub heading: String,
}

#[derive(Deserialize, Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum ThreadKind {
    #[serde(rename = "self")]
    Itself,
    Retro,
    Mutual,
    Paradox,
}

/// A relation through time, from the step that stated it to the step it settled.
#[derive(Deserialize, Clone, Debug)]
pub struct Thread {
    pub kind: ThreadKind,
    pub from: u32,
    pub to: u32,
    pub label: String,
    pub settled: bool,
    pub group: i32,
}

#[derive(Deserialize, Clone, Debug)]
pub struct System {
    pub steps: Vec<u32>,
    pub tex: String,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Diagnostic {
    pub severity: String,
    pub code: String,
    pub message: String,
    pub range: [i64; 4],
    pub path: Option<String>,
}
