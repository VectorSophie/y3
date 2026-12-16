//! The real engine library, from a real host thread. One process has one engine, so every
//! check shares it.
use serde_json::{Value, json};
use std::time::{Duration, Instant};
use y3_engine::{Engine, Error, library_path};

const LIGHTHOUSE: &str = include_str!("../../../examples/space/lighthouse.y3");
/// Runs until it is stopped: the limit is far past what a test would wait for.
const ENDLESS: &str = "⟦\n[x는 0i64이다.]\n[여기가 처음이다.]\n[x에 1i64를 더한다.]\n[끝은 처음이다.]\n⟧\n";

#[test]
fn engine() {
    assert!(matches!(Engine::load("nowhere/y3_engine.dll".as_ref()), Err(Error::Load(_))));
    let engine = Engine::load(&library_path()).expect("build it first: dune build, at the top of the repository");
    let ask = |op: &str, fields: Value| engine.ask(op, fields).wait();

    // Answers, and Korean across the boundary.
    let view = ask("view", json!({ "source": LIGHTHOUSE })).unwrap();
    assert_eq!(view["status"], "HALT");
    assert_eq!(view["modules"][0], "등대");
    assert!(view["planes"][0]["cells"][0][0]["math"]["expanded"].as_str().unwrap().contains("\\gets"));

    // A fault is an error on that request; the engine goes on.
    assert!(matches!(ask("no such operation", json!({})), Err(Error::Engine(m)) if m.contains("unknown op")));
    assert!(matches!(ask("view", json!({ "source": 3 })), Err(Error::Engine(_))));
    assert!(matches!(ask("workspace.undo", json!({ "workspace": 99 })), Err(Error::Engine(_))));

    // The same request gives the same answer, whatever ran between.
    for _ in 0..300 {
        assert_eq!(ask("view", json!({ "source": LIGHTHOUSE })).unwrap(), view);
    }

    // From many threads at once, answers go to who asked.
    std::thread::scope(|s| {
        for n in 0..8 {
            let engine = &engine;
            s.spawn(move || {
                for k in 0..40 {
                    let text = format!("{}", n * 1000 + k);
                    let r = engine.ask("runSource", json!({ "source": format!("⟦\n[{text}을 말한다.]\n[끝이다.]\n⟧\n") })).wait().unwrap();
                    assert_eq!(r["result"]["output"][0], text);
                }
            });
        }
    });

    // Work nobody waits for stops, promptly, and what was asked later is unharmed.
    let long = engine.ask("runSource", json!({ "source": ENDLESS, "maxSteps": 2_000_000_000u64 }));
    let queued = engine.ask("view", json!({ "source": LIGHTHOUSE }));
    std::thread::sleep(Duration::from_millis(150));
    let asked = Instant::now();
    engine.cancel_all();
    let after = engine.ask("view", json!({ "source": LIGHTHOUSE }));
    assert_eq!(long.wait(), Err(Error::Cancelled));
    assert!(asked.elapsed() < Duration::from_secs(1), "{:?}", asked.elapsed());
    assert_eq!(queued.wait(), Err(Error::Cancelled));
    assert_eq!(after.wait().unwrap(), view);

    // Deep nesting and a big program are answers or errors, never a crash.
    let deep = format!("⟦\n[x는 {}1{}이다.]\n⟧\n", "(".repeat(20_000), ")".repeat(20_000));
    let _ = ask("view", json!({ "source": deep }));
    let big = format!("⟦\n{}[끝이다.]\n⟧\n", (0..3000).map(|i| format!("[x{i}는 {i}이다.]\n")).collect::<String>());
    assert_eq!(ask("view", json!({ "source": big })).unwrap()["path"].as_array().unwrap().len(), 3001);

    // An open document keeps its cells' identities and its history.
    let opened = ask("workspace.open", json!({ "source": "⟦\n[x는 1이다.]\n[x를 말한다.]\n⟧\n" })).unwrap();
    let workspace = opened["workspace"].clone();
    let id = |v: &Value, y: usize, x: usize| v["view"]["planes"][0]["cells"][y][x]["id"].clone();
    let first = id(&opened, 0, 0);
    let place = |x: i32, y: i32| json!({ "plane": "z0", "x": x, "y": y });
    let moved = ask("workspace.act", json!({ "workspace": workspace, "action": { "kind": "move", "from": place(0, 0), "to": place(1, 1) } })).unwrap();
    assert_eq!(id(&moved, 1, 1), first);
    let refused = ask("workspace.act", json!({ "workspace": workspace, "action": { "kind": "move", "from": place(1, 1), "to": place(0, 1) } })).unwrap();
    assert!(refused["refused"].as_str().unwrap().contains("never overwrites"));
    let back = ask("workspace.undo", json!({ "workspace": workspace })).unwrap();
    assert_eq!((id(&back, 0, 0), &back["source"]), (first, &opened["source"]));
}
