//! The Y3 language engine, as a native host uses it: the OCaml library (`engine/native`,
//! `y3_engine.h`) on a thread of its own. The OCaml runtime is started on that thread and
//! never touched from another, so no window ever waits on it and nothing has to be
//! registered with its collector; requests and answers cross as JSON text.
//!
//! ```no_run
//! let engine = y3_engine::Engine::load(&y3_engine::library_path())?;
//! let answer = engine.ask("view", serde_json::json!({ "source": "⟦\n[끝이다.]\n⟧\n" })).wait()?;
//! # Ok::<(), y3_engine::Error>(())
//! ```
use serde_json::Value;
use std::ffi::{c_char, c_int};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, mpsc};

type Start = unsafe extern "C" fn() -> c_int;
type Call = unsafe extern "C" fn(*const u8, usize, u64, *mut usize) -> *mut c_char;
type Free = unsafe extern "C" fn(*mut c_char);
type Cancel = unsafe extern "C" fn(u64);
type Stop = unsafe extern "C" fn();

/// The interface version this host speaks (Y3_ENGINE_ABI).
const ABI: c_int = 1;

#[derive(Debug, Clone, PartialEq)]
pub enum Error {
    /// The library is missing, is not an engine, or could not start.
    Load(String),
    /// The engine failed on this request: a fault in it, not in a program.
    Engine(String),
    /// The request was given up on.
    Cancelled,
    /// The engine thread has ended.
    Closed,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Load(m) => write!(f, "the language engine could not be loaded: {m}"),
            Self::Engine(m) => write!(f, "the language engine failed: {m}"),
            Self::Cancelled => write!(f, "cancelled"),
            Self::Closed => write!(f, "the language engine has closed"),
        }
    }
}

impl std::error::Error for Error {}

type Reply = mpsc::SyncSender<Result<Value, Error>>;
struct Request {
    ticket: u64,
    body: String,
    reply: Reply,
}

/// An answer on its way.
pub struct Pending {
    pub ticket: u64,
    answer: mpsc::Receiver<Result<Value, Error>>,
}

impl Pending {
    /// Blocks until the engine answers: call it off the window's thread.
    pub fn wait(self) -> Result<Value, Error> {
        self.answer.recv().unwrap_or(Err(Error::Closed))
    }
}

pub struct Engine {
    requests: Option<mpsc::Sender<Request>>,
    thread: Option<std::thread::JoinHandle<()>>,
    cancel: Cancel,
    next: AtomicU64,
    _library: Arc<libloading::Library>,
}

/// The engine library: the one Y3_ENGINE names, else beside the program, else the one the
/// repository's own build made.
pub fn library_path() -> PathBuf {
    let name = format!("{}y3_engine{}", if cfg!(windows) { "" } else { "lib" }, std::env::consts::DLL_SUFFIX);
    if let Some(path) = std::env::var_os("Y3_ENGINE") {
        return path.into();
    }
    let beside = std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.join(&name)));
    match beside {
        Some(path) if path.exists() => path,
        #[cfg(debug_assertions)]
        _ => Path::new(env!("CARGO_MANIFEST_DIR")).join("../../_build/default/engine/native").join(name),
        #[cfg(not(debug_assertions))]
        Some(path) => path,
        #[cfg(not(debug_assertions))]
        None => name.into(),
    }
}

fn open(path: &Path) -> Result<libloading::Library, Error> {
    let path = path.canonicalize().map_err(|e| Error::Load(format!("{}: {e}", path.display())))?;
    // The libraries it needs (GMP) are looked for beside it, not beside the program.
    #[cfg(windows)]
    let library = unsafe {
        use libloading::os::windows as win;
        win::Library::load_with_flags(&path, win::LOAD_WITH_ALTERED_SEARCH_PATH).map(Into::into)
    };
    #[cfg(not(windows))]
    let library = unsafe { libloading::Library::new(&path) };
    library.map_err(|e| Error::Load(format!("{}: {e}", path.display())))
}

impl Engine {
    /// Loads the library and starts the runtime. One process has one engine.
    pub fn load(path: &Path) -> Result<Self, Error> {
        let library = Arc::new(open(path)?);
        fn symbol<T: Copy>(library: &libloading::Library, name: &str) -> Result<T, Error> {
            unsafe { library.get::<T>(name.as_bytes()) }.map(|s| *s).map_err(|e| Error::Load(e.to_string()))
        }
        let abi: Start = symbol(&library, "y3_engine_abi")?;
        let found = unsafe { abi() };
        if found != ABI {
            return Err(Error::Load(format!("it speaks interface {found}, not {ABI}")));
        }
        let start: Start = symbol(&library, "y3_engine_start")?;
        let call: Call = symbol(&library, "y3_engine_call")?;
        let free: Free = symbol(&library, "y3_engine_free")?;
        let cancel: Cancel = symbol(&library, "y3_engine_cancel")?;
        let stop: Stop = symbol(&library, "y3_engine_stop")?;
        let (requests, inbox) = mpsc::channel::<Request>();
        let (started, ready) = mpsc::sync_channel(1);
        let thread = std::thread::Builder::new()
            .name("y3 engine".into())
            .stack_size(64 << 20) // C stubs and the runtime's own recursion run on it
            .spawn(move || {
                let ok = unsafe { start() } == 1;
                let _ = started.send(ok);
                if !ok {
                    return;
                }
                for Request { ticket, body, reply } in inbox {
                    let mut length = 0usize;
                    let answer = unsafe { call(body.as_ptr(), body.len(), ticket, &mut length) };
                    let parsed = if answer.is_null() {
                        Err(Error::Engine("out of memory".into()))
                    } else {
                        let text = unsafe { std::slice::from_raw_parts(answer.cast::<u8>(), length) };
                        let parsed = serde_json::from_slice(text).map_err(|e| Error::Engine(e.to_string()));
                        unsafe { free(answer) };
                        parsed
                    };
                    let _ = reply.send(parsed.and_then(unwrap)); // the asker may have gone
                }
                unsafe { stop() };
            })
            .map_err(|e| Error::Load(e.to_string()))?;
        if ready.recv() != Ok(true) {
            let _ = thread.join();
            return Err(Error::Load("its runtime did not start (one process has one engine)".into()));
        }
        Ok(Self { requests: Some(requests), thread: Some(thread), cancel, next: AtomicU64::new(1), _library: library })
    }

    /// Sends a request (an operation of the engine protocol and its fields) and returns at once.
    pub fn ask(&self, op: &str, mut fields: Value) -> Pending {
        let ticket = self.next.fetch_add(1, Ordering::Relaxed);
        if let Some(map) = fields.as_object_mut() {
            map.insert("op".into(), op.into());
        }
        let (reply, answer) = mpsc::sync_channel(1);
        if let Some(requests) = &self.requests {
            let _ = requests.send(Request { ticket, body: fields.to_string(), reply });
        }
        Pending { ticket, answer }
    }

    /// Gives up on every request made so far, and on nothing made later.
    pub fn cancel_all(&self) {
        self.cancel_up_to(self.next.load(Ordering::Relaxed).saturating_sub(1));
    }

    /// Gives up on requests up to this one.
    pub fn cancel_up_to(&self, ticket: u64) {
        unsafe { (self.cancel)(ticket) };
    }
}

fn unwrap(mut answer: Value) -> Result<Value, Error> {
    if answer.get("cancelled").is_some() {
        return Err(Error::Cancelled);
    }
    match answer.get("error") {
        Some(e) => Err(Error::Engine(e.as_str().unwrap_or("unknown").into())),
        None => Ok(answer.get_mut("result").map(Value::take).unwrap_or(Value::Null)),
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        self.cancel_all();
        drop(self.requests.take()); // the thread finishes its queue and stops the runtime
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
