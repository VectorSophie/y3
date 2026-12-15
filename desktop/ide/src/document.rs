//! The open document, as the engine keeps it: what is asked of it, and its answers. All of
//! this happens away from the window: the engine runs on its own thread, and the scene is
//! put together and its formulas set on a background one.
use crate::highlight::Token;
use serde::Deserialize;
use serde_json::{Value, json};
use std::path::Path;
use std::sync::Arc;
use y3_engine::{Engine, Error};
use y3_scene::{Builder, Scene, view};

/// The document after a change: its text, and the building it is now.
pub struct State {
    pub source: String,
    pub summary: Option<String>,
    pub tokens: Vec<Token>,
    pub scene: Scene,
}

pub enum Answer {
    State(Box<State>),
    /// The edit was not made, and why.
    Refused(String),
    /// There was nothing to undo.
    Nothing,
    Failed(Error),
}

#[derive(Deserialize)]
struct Raw {
    workspace: Option<u32>,
    source: String,
    summary: Option<String>,
    tokens: Vec<Token>,
    view: view::View,
}

/// A request on its way; `wait` blocks, so it is for a background task.
pub struct Ask {
    pending: y3_engine::Pending,
    builder: Builder,
    workspace: Arc<std::sync::OnceLock<u32>>,
}

#[derive(Clone)]
pub struct Document {
    engine: Arc<Engine>,
    builder: Builder,
    workspace: Arc<std::sync::OnceLock<u32>>,
}

impl Document {
    /// Opens a text. `path` is where it is (or None for a new one): its modules, locked
    /// packages and foreign libraries are found beside it.
    pub fn open(engine: Arc<Engine>, builder: Builder, source: &str, path: Option<&Path>) -> (Self, Ask) {
        let this = Self { engine, builder, workspace: Arc::default() };
        let ask = this.request("workspace.open", json!({ "source": source, "path": path }));
        (this, ask)
    }

    /// Asks for a change (or, with "text", only for the state). The host's own text goes
    /// with every request, so the engine acts on what is on screen. None until it is open.
    pub fn ask(&self, op: &str, source: &str, mut fields: Value) -> Option<Ask> {
        fields["workspace"] = json!(self.workspace.get()?);
        fields["source"] = json!(source);
        Some(self.request(&format!("workspace.{op}"), fields))
    }

    fn request(&self, op: &str, fields: Value) -> Ask {
        Ask { pending: self.engine.ask(op, fields), builder: self.builder.clone(), workspace: self.workspace.clone() }
    }

    /// Gives up on what was asked before this: it is about a text that has changed.
    pub fn forget(&self) {
        if self.workspace.get().is_some() {
            self.engine.cancel_all();
        }
    }

    pub fn close(&self) {
        if let Some(n) = self.workspace.get() {
            self.engine.ask("workspace.close", json!({ "workspace": n }));
        }
    }
}

impl Ask {
    pub fn wait(self) -> Answer {
        let mut value = match self.pending.wait() {
            Ok(Value::Null) => return Answer::Nothing,
            Ok(v) => v,
            Err(e) => return Answer::Failed(e),
        };
        if let Some(Value::String(why)) = value.get_mut("refused").map(Value::take) {
            return Answer::Refused(why);
        }
        match serde_json::from_value::<Raw>(value) {
            Ok(raw) => {
                if let Some(n) = raw.workspace {
                    let _ = self.workspace.set(n);
                }
                let scene = Scene::new(raw.view);
                scene.warm(&mut self.builder.type_.lock().unwrap_or_else(|e| e.into_inner()));
                Answer::State(Box::new(State { source: raw.source, summary: raw.summary, tokens: raw.tokens, scene }))
            }
            Err(e) => Answer::Failed(Error::Engine(e.to_string())),
        }
    }
}
