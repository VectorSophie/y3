//! Every example as a building, against the geometry in scenes.json: where each cube
//! stands and how each route runs. `Y3_BLESS=1 cargo test` writes the file anew; read its
//! diff, since a change there is a change in how every program looks.
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use y3_scene::{Builder, Display, Scene, Typesetter, theme, view};

fn programs(dir: &Path, out: &mut Vec<PathBuf>) {
    for entry in std::fs::read_dir(dir).unwrap().flatten() {
        match entry.path() {
            p if p.is_dir() => programs(&p, out),
            p if p.extension().is_some_and(|e| e == "y3") => out.push(p),
            _ => {}
        }
    }
}

fn round(p: impl IntoIterator<Item = f64>) -> Vec<f64> {
    p.into_iter().map(|v| (v * 1e4).round() / 1e4 + 0.0).collect()
}

fn geometry(s: &Scene) -> Value {
    let cubes: Vec<Value> = s.cubes.iter().map(|c| json!([c.plane, c.x, c.y, c.at.map(|v| v as i32)])).collect();
    let routes: Vec<Value> = s.routes.iter().map(|r| json!([format!("{:?}", r.style), r.from, r.to, r.head, r.ghost, r.points.iter().map(|p| round(*p)).collect::<Vec<_>>()])).collect();
    json!({ "cubes": cubes, "blanks": s.blanks.len(), "floors": s.floors.iter().map(|f| json!([f.plane, f.y, f.rect])).collect::<Vec<_>>(), "routes": routes })
}

#[test]
fn examples() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let engine = y3_engine::Engine::load(&y3_engine::library_path()).expect("build the engine library first: dune build, at the top of the repository");
    let mut files = Vec::new();
    programs(&root.join("examples"), &mut files);
    files.sort();
    assert!(files.len() > 20);
    let (mut seen, mut lost) = (serde_json::Map::new(), Vec::new());
    let mut type_ = Typesetter::default();
    for file in &files {
        let name = file.strip_prefix(&root).unwrap().to_string_lossy().replace('\\', "/");
        let answer = engine.ask("view", json!({ "source": std::fs::read_to_string(file).unwrap(), "path": name })).wait().unwrap();
        let v: view::View = serde_json::from_value(answer).expect("a view");
        let scene = Scene::new(v);
        seen.insert(name.clone(), geometry(&scene));
        // Every formula it could show is one the typesetter can set.
        let faces = scene.cubes.iter().flat_map(|c| c.math.iter().flat_map(|m| [&m.glyph, &m.compact, &m.expanded]).chain(&c.space).chain(&c.time));
        let runs = scene.executions.values().flat_map(|e| e.instance.iter().chain(&e.context).chain([&e.heading]));
        for tex in faces.chain(runs).chain(scene.systems.iter().map(|s| &s.tex)).chain(scene.floors.iter().map(|f| &f.label)) {
            if type_.set(tex).is_none_or(|f| f.tris.is_empty()) {
                lost.push(format!("{name}: {tex}"));
            }
        }
        // Looking at it another way moves what is drawn, never a cube's own place.
        let before: Vec<_> = scene.cubes.iter().map(|c| c.at).collect();
        Builder::default().build(&scene, &theme::PORCELAIN, &Display { explode: 1.6, view: y3_scene::View::Section(0), ..Default::default() }, 120.0);
        assert_eq!(before, scene.cubes.iter().map(|c| c.at).collect::<Vec<_>>());
    }
    assert!(lost.is_empty(), "not set:\n{}", lost.join("\n"));
    let golden = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/scenes.json");
    if std::env::var_os("Y3_BLESS").is_some() {
        let lines: Vec<String> = seen.iter().map(|(k, v)| format!("{}:{v}", json!(k))).collect();
        std::fs::write(&golden, format!("{{\n{}\n}}\n", lines.join(",\n"))).unwrap();
    }
    let want: Value = serde_json::from_str(&std::fs::read_to_string(&golden).expect("scenes.json")).unwrap();
    for (name, scene) in &seen {
        assert_eq!(Some(scene), want.get(name), "{name} stands differently");
    }
    assert_eq!(seen.len(), want.as_object().unwrap().len());
}
