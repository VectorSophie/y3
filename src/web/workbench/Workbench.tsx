import { useEffect, useMemo, useRef, useState } from "react";
import * as monaco from "monaco-editor";
import editorWorker from "monaco-editor/esm/vs/editor/editor.worker?worker";
import { describeProgramOutcome, PROGRAM_LABELS } from "../../v2";
import { buildModel, type WorkbenchModel } from "./model";
import { Space, type Pick, type View } from "./scene";
import { Timetable } from "./Timetable";
import "./workbench.css";

(self as unknown as { MonacoEnvironment: monaco.Environment }).MonacoEnvironment = { getWorker: () => new editorWorker() };

// The examples are ordinary files, by their paths under examples/v2.
const EXAMPLES: Record<string, string> = Object.fromEntries(
  Object.entries(import.meta.glob("../../../examples/v2/**/*.y3", { query: "?raw", import: "default", eager: true }) as Record<string, string>).map(([k, v]) => [k.replace(/^.*examples\/v2\//u, ""), v]),
);
const dirOf = (path: string) => path.split("/").slice(0, -1).join("/");
// A file's imports are its neighbours.
const modelOf = (path: string, docs: Record<string, string>) =>
  buildModel(docs[path] ?? "", 4000, Object.fromEntries(Object.entries(docs).filter(([p]) => p !== path && dirOf(p) === dirOf(path))), path);

let registered = false;
function registerY3(): void {
  if (registered) return;
  registered = true;
  monaco.languages.register({ id: "y3", extensions: [".y3"] });
  monaco.languages.setMonarchTokensProvider("y3", {
    tokenizer: {
      root: [
        [/^\s*#.*$/, "comment"],
        [/^\+\+\+$/, "meta"],
        [/[⟦⟧※]/, "delimiter.plane"],
        [/"([^"\\]|\\.)*"/, "string"],
        [/(이었다|였다|일 것이다)(?=\.)/, "relation"],
        [/(처음|끝|다음에서|전으로|미정|이때|다음 \S+ 때의|\S+ 때의)/, "time"],
        [/(컸다|작았다|같았다)(?=\.)/, "relation"],
        [/(더하기|빼기|곱하기|나누기)/, "operator"],
        [/-?\d+(bigint|i\d+|u\d+|f\d+)?/, "number"],
        [/(→|->|:)/, "delimiter"],
        [/·/, "blank"],
      ],
    },
  });
  // Abyss, with time in vermilion as in the space.
  monaco.editor.defineTheme("y3-abyss", {
    base: "vs-dark",
    inherit: true,
    rules: [
      { token: "", foreground: "7d9be0" },
      { token: "comment", foreground: "384887" },
      { token: "meta", foreground: "384887" },
      { token: "delimiter.plane", foreground: "6688cc", fontStyle: "bold" },
      { token: "delimiter", foreground: "9966b8" },
      { token: "relation", foreground: "ff4b2b" },
      { token: "time", foreground: "ff7a5c" },
      { token: "operator", foreground: "9966b8" },
      { token: "string", foreground: "22aa44" },
      { token: "number", foreground: "f280d0" },
      { token: "blank", foreground: "2b3c5d" },
    ],
    colors: {
      "editor.background": "#000c18",
      "editor.foreground": "#7d9be0",
      "editor.lineHighlightBackground": "#082050",
      "editor.selectionBackground": "#770811",
      "editorCursor.foreground": "#ddbb88",
      "editorLineNumber.foreground": "#406385",
      "editorLineNumber.activeForeground": "#80a2c2",
      "editorWidget.background": "#262641",
      "editorIndentGuide.background1": "#0a1830",
    },
  });
}

const MARKS: Record<string, string> = { RETRO: "소급", SELF_CAUSED: "자기원인" };
type Tab = "output" | "symbols" | "timetable" | "problems";
type Editing = { pick: Pick; rect: DOMRect; text: string; at: { from: number; to: number } };
type Handle = { getFile(): Promise<File>; createWritable(): Promise<{ write(t: string): Promise<void>; close(): Promise<void> }> };
type Picker = { showOpenFilePicker?: (o?: object) => Promise<Handle[]>; showSaveFilePicker?: (o?: object) => Promise<Handle> };
const TYPES = { types: [{ description: "Y3", accept: { "text/plain": [".y3"] } }] };

export function Workbench() {
  const params = useMemo(() => new URLSearchParams(window.location.search), []);
  const [docs, setDocs] = useState<Record<string, string>>(EXAMPLES);
  const [saved, setSaved] = useState<Record<string, string>>(EXAMPLES);
  const [path, setPath] = useState(params.get("file") ?? "verse/ogamdo.y3");
  const [model, setModel] = useState<WorkbenchModel>(() => modelOf(path, docs));
  const [step, setStep] = useState(() => Number(params.get("step") ?? 0) || model.steps.length);
  const [playing, setPlaying] = useState(false);
  const [tab, setTab] = useState<Tab>((params.get("tab") as Tab) ?? "output");
  const [view, setView] = useState<View>((params.get("view") as View) ?? "axonometric");
  const [slice, setSlice] = useState<number | null>(params.get("slice") === null ? null : Number(params.get("slice")));
  const [editing, setEditing] = useState<Editing | null>(null);
  const [caret, setCaret] = useState({ line: 1, column: 1 });
  const editorHost = useRef<HTMLDivElement>(null);
  const spaceHost = useRef<HTMLDivElement>(null);
  const editor = useRef<monaco.editor.IStandaloneCodeEditor | null>(null);
  const models = useRef(new Map<string, monaco.editor.ITextModel>());
  const handles = useRef(new Map<string, Handle>());
  const space = useRef<Space | null>(null);
  const lineMark = useRef<monaco.editor.IEditorDecorationsCollection | null>(null);
  const pathRef = useRef(path);
  pathRef.current = path;

  const textModel = (p: string, text: string) => {
    let m = models.current.get(p);
    if (!m) {
      m = monaco.editor.createModel(text, "y3", monaco.Uri.file(p));
      models.current.set(p, m);
    }
    return m;
  };

  useEffect(() => {
    registerY3();
    if (!editorHost.current) return;
    const ed = monaco.editor.create(editorHost.current, {
      model: textModel(path, docs[path] ?? ""),
      theme: "y3-abyss",
      fontFamily: '"IBM Plex Mono", "IBM Plex Sans KR", "Cambria Math", "Segoe UI Symbol", monospace',
      fontSize: 14,
      lineHeight: 22,
      minimap: { enabled: false },
      scrollBeyondLastLine: false,
      automaticLayout: true,
      padding: { top: 8 },
      unicodeHighlight: { ambiguousCharacters: false, invisibleCharacters: false },
      bracketPairColorization: { enabled: false },
      scrollbar: { verticalScrollbarSize: 8, horizontalScrollbarSize: 8 },
    });
    editor.current = ed;
    lineMark.current = ed.createDecorationsCollection();
    const subs = [
      ed.onDidChangeModelContent(() => setDocs((d) => ({ ...d, [pathRef.current]: ed.getValue() }))),
      ed.onDidChangeCursorPosition((e) => setCaret({ line: e.position.lineNumber, column: e.position.column })),
    ];
    return () => {
      subs.forEach((s) => s.dispose());
      ed.dispose();
    };
  }, []);

  useEffect(() => {
    if (!spaceHost.current) return;
    const s = new Space(spaceHost.current);
    space.current = s;
    (window as unknown as { y3space: Space }).y3space = s;
    return () => s.dispose();
  }, []);

  // Every edit recompiles and reruns, after a pause.
  const source = docs[path];
  useEffect(() => {
    const timer = setTimeout(() => {
      const next = modelOf(path, docs);
      setModel(next);
      setStep((s) => (s > next.steps.length || s === 0 ? next.steps.length : s));
    }, 220);
    return () => clearTimeout(timer);
  }, [source, path]);

  useEffect(() => {
    space.current?.setModel(model);
    space.current?.setStep(step);
    // Problems where they are, in the text.
    const m = editor.current?.getModel();
    if (m)
      monaco.editor.setModelMarkers(
        m,
        "y3",
        model.diagnostics.map((d) => {
          const [, line, column, message] = /^(\d+):(\d+) (.*)$/su.exec(d) ?? [, "1", "1", d];
          return { severity: monaco.MarkerSeverity.Error, message: message ?? d, startLineNumber: Number(line), startColumn: Number(column), endLineNumber: Number(line), endColumn: Number(column) + 1 };
        }),
      );
  }, [model]);
  useEffect(() => space.current?.setStep(step), [step]);
  useEffect(() => space.current?.setView(view), [view]);
  useEffect(() => {
    space.current?.setSlice(slice);
    space.current?.frame();
  }, [slice]);

  // Where a cell is written, and which cell a position in the text is in.
  const cellAt = (pick: Pick) => model.planes.find((p) => p.key === pick.plane)?.cells[pick.y]?.[pick.x];
  const rangeOf = (at: { from: number; to: number }) => {
    const m = editor.current!.getModel()!;
    const a = m.getPositionAt(at.from), b = m.getPositionAt(at.to);
    return new monaco.Range(a.lineNumber, a.column, b.lineNumber, b.column);
  };

  // The caret selects its cell in the space; a cell selected in the space selects its text.
  useEffect(() => {
    const m = editor.current?.getModel();
    if (!m) return;
    const offset = m.getOffsetAt({ lineNumber: caret.line, column: caret.column });
    for (const p of model.planes)
      for (const [y, row] of p.cells.entries())
        for (const [x, c] of row.entries())
          if (c.at && offset >= c.at.from && offset <= c.at.to) return space.current?.select({ plane: p.key, x, y });
    space.current?.select(null);
  }, [caret, model]);

  useEffect(() => {
    const s = space.current;
    if (!s) return;
    s.onSelect = (pick) => {
      const cell = cellAt(pick);
      if (cell?.at) {
        const r = rangeOf(cell.at);
        editor.current?.setSelection(r);
        editor.current?.revealRangeInCenterIfOutsideViewport(r);
      }
      s.select(pick);
      const runs = model.steps.filter((t) => t.plane === pick.plane && t.x === pick.x && t.y === pick.y);
      const hit = [...runs].reverse().find((t) => t.step <= step) ?? runs[0];
      if (hit) setStep(hit.step);
    };
    s.onEdit = (pick, rect) => {
      const cell = cellAt(pick);
      if (cell?.at) setEditing({ pick, rect, text: cell.text ?? "", at: cell.at });
    };
  }, [model, step]);

  // A sentence written in the space goes into the text as an ordinary, undoable edit.
  const commit = (text: string) => {
    if (!editing || !editor.current) return;
    const old = (docs[path] ?? "").slice(editing.at.from, editing.at.to);
    const sentence = text.trim();
    editor.current.executeEdits("space", [{ range: rangeOf(editing.at), text: old.startsWith("[") ? `[${sentence || " "}]` : sentence || "·" }]);
    editor.current.pushUndoStop();
    setEditing(null);
  };

  const open = (p: string, text?: string) => {
    if (text !== undefined) {
      setDocs((d) => ({ ...d, [p]: text }));
      setSaved((d) => ({ ...d, [p]: text }));
    }
    setPath(p);
    editor.current?.setModel(textModel(p, text ?? docs[p] ?? ""));
    setStep(0);
    setSlice(null);
    setEditing(null);
    space.current?.select(null);
    setTimeout(() => space.current?.frame(), 300);
  };

  const openLocal = async () => {
    const w = window as unknown as Picker;
    if (w.showOpenFilePicker) {
      const [h] = await w.showOpenFilePicker(TYPES).catch(() => [] as Handle[]);
      if (!h) return;
      const file = await h.getFile();
      handles.current.set(file.name, h);
      return open(file.name, await file.text());
    }
    const input = Object.assign(document.createElement("input"), { type: "file", accept: ".y3" });
    input.onchange = async () => input.files?.[0] && open(input.files[0].name, await input.files[0].text());
    input.click();
  };

  const save = async () => {
    const text = docs[path] ?? "";
    const w = window as unknown as Picker;
    let h = handles.current.get(path);
    if (!h && w.showSaveFilePicker) h = await w.showSaveFilePicker({ suggestedName: path.split("/").pop(), ...TYPES }).catch(() => undefined);
    if (h) {
      const out = await h.createWritable();
      await out.write(text);
      await out.close();
      handles.current.set(path, h);
    } else if (!w.showSaveFilePicker) {
      const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(new Blob([text])), download: path.split("/").pop() });
      a.click();
    } else return;
    setSaved((d) => ({ ...d, [path]: text }));
  };

  const total = model.steps.length;
  const play = () => {
    if (step >= total) setStep(1);
    setPlaying((p) => !p);
  };

  useEffect(() => {
    const keys = (e: KeyboardEvent) => {
      const mod = e.ctrlKey || e.metaKey;
      if (mod && e.key.toLowerCase() === "s") {
        e.preventDefault();
        void save();
      } else if (mod && e.key.toLowerCase() === "o") {
        e.preventDefault();
        void openLocal();
      } else if (e.key === "F5" || (mod && e.key === "Enter")) {
        e.preventDefault();
        setStep(1);
        setPlaying(true);
      }
      const typing = e.target instanceof HTMLInputElement || (e.target as HTMLElement | null)?.closest?.(".monaco-editor");
      if (typing) return;
      if (e.key === "ArrowRight") setStep((v) => Math.min(total, v + 1));
      if (e.key === "ArrowLeft") setStep((v) => Math.max(1, v - 1));
    };
    window.addEventListener("keydown", keys);
    return () => window.removeEventListener("keydown", keys);
  });

  useEffect(() => {
    if (!playing) return;
    const timer = setInterval(() => setStep((s) => (s >= total ? (setPlaying(false), s) : s + 1)), 90);
    return () => clearInterval(timer);
  }, [playing, total]);
  useEffect(() => {
    if (step > total) setStep(total);
  }, [step, total]);

  const current = model.steps[step - 1];
  // The current cell's line in the text.
  useEffect(() => {
    const ed = editor.current;
    const cell = current && model.planes.find((p) => p.key === current.plane)?.cells[current.y]?.[current.x];
    const m = ed?.getModel();
    if (!ed || !m || !cell?.at) return void lineMark.current?.set([]);
    const line = m.getPositionAt(cell.at.from).lineNumber;
    lineMark.current?.set([{ range: new monaco.Range(line, 1, line, 1), options: { isWholeLine: true, className: "y3-current-line", linesDecorationsClassName: "y3-current-gutter" } }]);
    if (playing) ed.revealLineInCenterIfOutsideViewport(line);
  }, [step, model, current, playing]);

  const status = model.result?.outcome.status;
  const tree = useMemo(() => {
    const dirs = new Map<string, string[]>();
    for (const p of Object.keys(docs).sort()) {
      const d = dirOf(p);
      if (!dirs.has(d)) dirs.set(d, []);
      dirs.get(d)!.push(p);
    }
    return [...dirs];
  }, [docs]);
  const floors = model.planes.filter((p) => p.kind === "floor");
  const where = current && model.planes.find((p) => p.key === current.plane);

  return (
    <div className="wb">
      <nav className="wb-files">
        <div className="wb-files-head">
          <span>examples</span>
          <button title="열기 (Ctrl+O)" onClick={() => void openLocal()}>
            열기
          </button>
        </div>
        {tree.map(([dir, files]) => (
          <div key={dir}>
            {dir && <div className="dir">{dir}</div>}
            {files.map((f) => (
              <button key={f} className={`file ${f === path ? "on" : ""}`} style={{ paddingLeft: 12 + dir.split("/").filter(Boolean).length * 10 }} onClick={() => open(f)}>
                {f.split("/").pop()}
                {docs[f] !== saved[f] && <i className="dirty" />}
              </button>
            ))}
          </div>
        ))}
      </nav>

      <section className="wb-editor-area">
        <div className="wb-tabs">
          <span className="tab">
            {path.split("/").pop()}
            {docs[path] !== saved[path] && <i className="dirty" />}
          </span>
        </div>
        <div className="wb-editor" ref={editorHost} />
      </section>

      <section className="wb-space">
        <div className="wb-canvas" ref={spaceHost} />
        <div className="wb-space-tools">
          {(["axonometric", "plan", "section"] as const).map((v) => (
            <button key={v} className={v === view ? "on" : ""} onClick={() => setView(v)}>
              {{ axonometric: "축측", plan: "평면", section: "단면" }[v]}
            </button>
          ))}
        </div>
        {floors.length > 1 && (
          <div className="wb-floors">
            {[...floors].reverse().map((f) => (
              <button key={f.z} className={slice === f.z ? "on" : ""} onClick={() => setSlice(slice === f.z ? null : f.z)} title="이 층까지 보기">
                {f.title}
              </button>
            ))}
          </div>
        )}
        {editing && (
          <input
            className="wb-cell-editor"
            autoFocus
            defaultValue={editing.text}
            style={{ left: editing.rect.left, top: editing.rect.top + editing.rect.height / 2 - 16, width: Math.max(220, editing.rect.width) }}
            onKeyDown={(e) => {
              if (e.key === "Enter") commit((e.target as HTMLInputElement).value);
              if (e.key === "Escape") setEditing(null);
            }}
            onBlur={() => setEditing(null)}
          />
        )}
      </section>

      <section className="wb-panel">
        <div className="wb-panel-head">
          {(["output", "symbols", "timetable", ...(model.diagnostics.length ? ["problems" as const] : [])] as Tab[]).map((t) => (
            <button key={t} className={t === tab ? "on" : ""} onClick={() => setTab(t)}>
              {{ output: "출력", symbols: "기호", timetable: "시간표", problems: `문제 ${model.diagnostics.length}` }[t]}
            </button>
          ))}
          <div className="wb-transport">
            <button onClick={() => setStep((s) => Math.max(1, s - 1))} title="←">
              ‹
            </button>
            <button onClick={play} title="F5">
              {playing ? "❚❚" : "▶"}
            </button>
            <button onClick={() => setStep((s) => Math.min(total, s + 1))} title="→">
              ›
            </button>
            <input type="range" min={1} max={Math.max(1, total)} value={step} onChange={(e) => setStep(Number(e.target.value))} />
            <span className="count">
              {step}/{total}
            </span>
          </div>
        </div>
        <div className="wb-panel-body">
          {tab === "output" && (
            <pre className="wb-output">
              {(model.result?.output ?? []).join("\n")}
              {model.result && <div className={`outcome s-${status}`}>{describeProgramOutcome(model.result.outcome)}</div>}
            </pre>
          )}
          {tab === "symbols" && (
            <table className="wb-symbols">
              <tbody>
                {(model.result?.symbols ?? []).map((s) => (
                  <tr key={s.label} className={s.resolvedAt !== null && s.resolvedAt > step ? "future" : ""}>
                    <td className="l">{s.label}</td>
                    <td>{s.noun}</td>
                    <td className="v">{s.resolvedAt !== null && s.resolvedAt <= step ? s.value : s.state === "resolved" ? "…" : "?"}</td>
                    <td className="m">{s.mark ? MARKS[s.mark] : s.loop ? "고리" : ""}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {tab === "timetable" && <Timetable model={model} step={step} onStep={setStep} />}
          {tab === "problems" && (
            <ul className="wb-problems">
              {model.diagnostics.map((d) => (
                <li key={d}>{d}</li>
              ))}
            </ul>
          )}
        </div>
      </section>

      <footer className={`wb-status s-${status ?? "none"}`}>
        <span>{status ? PROGRAM_LABELS[status] : model.diagnostics.length ? `문제 ${model.diagnostics.length}` : ""}</span>
        {current && where && (
          <span className="here">
            {where.title} ({current.x},{current.y}){current.frame ? ` · ${current.frame}` : ""}
          </span>
        )}
        <span className="right">
          줄 {caret.line}, 칸 {caret.column}
        </span>
        <span>Y3</span>
      </footer>
    </div>
  );
}
