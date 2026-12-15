import { useEffect, useMemo, useRef, useState } from "react";
import * as monaco from "monaco-editor";
import editorWorker from "monaco-editor/esm/vs/editor/editor.worker?worker";
import { PROGRAM_LABELS } from "../../v2";
import { buildModel, type WorkbenchModel } from "./model";
import { Space, type Pick, type View } from "./scene";
import { Timetable } from "./Timetable";
import { Inspector } from "./Inspector";
import "./workbench.css";
import { ensure, MONO } from "../fonts/fonts";

(self as unknown as { MonacoEnvironment: monaco.Environment }).MonacoEnvironment = { getWorker: () => new editorWorker() };

// The examples are ordinary files, by their paths under examples/ (the legacy grid programs aside).
const EXAMPLES: Record<string, string> = Object.fromEntries(
  Object.entries(import.meta.glob(["../../../examples/**/*.y3", "!../../../examples/legacy/**"], { query: "?raw", import: "default", eager: true }) as Record<string, string>).map(([k, v]) => [k.replace(/^.*examples\//u, ""), v]),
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
        [/(동|서|남|북|오른|왼|위|아래)(쪽을|를|층으로) (본다|간다)/, "move"],
        [/(더하기|빼기|곱하기|나누기)/, "operator"],
        [/-?\d+(bigint|i\d+|u\d+|f\d+)?/, "number"],
        [/(→|->|:)/, "delimiter"],
        [/·/, "blank"],
      ],
    },
  });
  monaco.editor.defineTheme("y3-abyss", {
    base: "vs-dark",
    inherit: true,
    rules: [
      { token: "", foreground: "a9bfee" },
      { token: "comment", foreground: "384887" },
      { token: "meta", foreground: "384887" },
      { token: "delimiter.plane", foreground: "6688cc" },
      { token: "delimiter", foreground: "6688cc" },
      { token: "relation", foreground: "ff6a4a" },
      { token: "time", foreground: "ff6a4a" },
      { token: "move", foreground: "7f9fd8" },
      { token: "operator", foreground: "9966b8" },
      { token: "string", foreground: "22aa44" },
      { token: "number", foreground: "f280d0" },
      { token: "blank", foreground: "2b3c5d" },
    ],
    colors: {
      "editor.background": "#00000000",
      "editor.foreground": "#a9bfee",
      "editor.lineHighlightBackground": "#08205066",
      "editor.lineHighlightBorder": "#00000000",
      "editor.selectionBackground": "#770811",
      "editorCursor.foreground": "#ddbb88",
      "editorLineNumber.foreground": "#24345a",
      "editorLineNumber.activeForeground": "#6688cc",
      "editorWidget.background": "#262641",
      "editorIndentGuide.background1": "#00000000",
      "scrollbarSlider.background": "#1f223066",
    },
  });
}

type Mode = "literary" | "composition" | "spatial";
const MODES: readonly Mode[] = ["literary", "composition", "spatial"];
const MODE_NAMES: Record<Mode, string> = { literary: "글", composition: "짜임", spatial: "공간" };
type Editing = { pick: Pick; rect: DOMRect; text: string; at: { from: number; to: number } };
type Handle = { getFile(): Promise<File>; createWritable(): Promise<{ write(t: string): Promise<void>; close(): Promise<void> }> };
type Picker = { showOpenFilePicker?: (o?: object) => Promise<Handle[]>; showSaveFilePicker?: (o?: object) => Promise<Handle> };
type Command = { label: string; hint?: string; run: () => void };
const TYPES = { types: [{ description: "Y3", accept: { "text/plain": [".y3"] } }] };
const MARKS: Record<string, string> = { RETRO: "소급", SELF_CAUSED: "자기원인" };

export function Workbench() {
  const params = useMemo(() => new URLSearchParams(window.location.search), []);
  const [docs, setDocs] = useState<Record<string, string>>(EXAMPLES);
  const [saved, setSaved] = useState<Record<string, string>>(EXAMPLES);
  const [path, setPath] = useState(params.get("file") ?? "space/twin.y3");
  const [model, setModel] = useState<WorkbenchModel>(() => modelOf(path, docs));
  const [step, setStep] = useState(() => Number(params.get("step") ?? 0) || model.steps.length);
  const [playing, setPlaying] = useState(false);
  const [view, setView] = useState<View>((params.get("view") as View) ?? "axonometric");
  const [slice, setSlice] = useState<number | null>(params.get("slice") === null ? null : Number(params.get("slice")));
  // How the window is shared: the text first (literary), text and structure (composition),
  // or the structure, with the mathematics of what is selected (spatial).
  const [mode, setMode] = useState<Mode>((params.get("mode") as Mode) ?? (params.get("source") === "0" ? "spatial" : "composition"));
  const source = mode !== "spatial";
  const [picked, setPicked] = useState<Pick | null>(null);
  const [inspect, setInspect] = useState(params.get("inspect") === "1"); // a cell chosen in the space
  const [table, setTable] = useState(params.get("table") === "1");
  const [symbols, setSymbols] = useState(params.get("symbols") === "1");
  const [palette, setPalette] = useState<string | null>(null);
  const [cursor, setCursor] = useState(0);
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

  const textModel = (p: string, content: string) => {
    let m = models.current.get(p);
    if (!m) {
      m = monaco.editor.createModel(content, "y3", monaco.Uri.file(p));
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
      fontFamily: MONO,
      fontSize: 14.5,
      lineHeight: 24,
      lineNumbers: "off",
      glyphMargin: false,
      folding: false,
      lineDecorationsWidth: 10,
      minimap: { enabled: false },
      scrollBeyondLastLine: false,
      automaticLayout: true,
      overviewRulerLanes: 0,
      hideCursorInOverviewRuler: true,
      renderLineHighlight: "line",
      padding: { top: 6, bottom: 12 },
      guides: { indentation: false },
      unicodeHighlight: { ambiguousCharacters: false, invisibleCharacters: false },
      bracketPairColorization: { enabled: false },
      matchBrackets: "never",
      scrollbar: { verticalScrollbarSize: 6, horizontalScrollbarSize: 6, useShadows: false },
    });
    editor.current = ed;
    // Monaco measures its glyphs once: again when the source face has arrived.
    void ensure("가A·⟦", ["400"]).then(() => monaco.editor.remeasureFonts());
    (window as unknown as { y3editor: typeof ed }).y3editor = ed; // for the test harness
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
  const text = docs[path];
  useEffect(() => {
    const timer = setTimeout(() => {
      const next = modelOf(path, docs);
      setModel(next);
      setStep((s) => (s > next.steps.length || s === 0 ? next.steps.length : s));
    }, 220);
    return () => clearTimeout(timer);
  }, [text, path]);

  useEffect(() => {
    space.current?.setModel(model);
    space.current?.setStep(step);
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
  // The object is framed in the part of the canvas the source card leaves free.
  useEffect(() => {
    const s = space.current;
    if (!s) return;
    // After the card has moved.
    const timer = setTimeout(() => {
      s.inset = source ? (document.querySelector(".y3-source")?.getBoundingClientRect().right ?? 0) + 12 : 0;
      s.frame();
    }, 380);
    return () => clearTimeout(timer);
  }, [mode]);
  useEffect(() => space.current?.setStep(step), [step]);
  useEffect(() => space.current?.setView(view), [view]);
  useEffect(() => {
    space.current?.setSlice(slice);
    space.current?.frame();
  }, [slice]);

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
          if (c.at && offset >= c.at.from && offset <= c.at.to) return space.current?.select({ plane: p.key, x, y }), setPicked({ plane: p.key, x, y });
    space.current?.select(null);
    setPicked(null);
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
      setPicked(pick);
      setInspect(true);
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
  const commit = (value: string) => {
    if (!editing || !editor.current) return;
    const old = (docs[path] ?? "").slice(editing.at.from, editing.at.to);
    const sentence = value.trim();
    editor.current.executeEdits("space", [{ range: rangeOf(editing.at), text: old.startsWith("[") ? `[${sentence || " "}]` : sentence || "·" }]);
    editor.current.pushUndoStop();
    setEditing(null);
  };

  const open = (p: string, content?: string) => {
    if (content !== undefined) {
      setDocs((d) => ({ ...d, [p]: content }));
      setSaved((d) => ({ ...d, [p]: content }));
    }
    setPath(p);
    editor.current?.setModel(textModel(p, content ?? docs[p] ?? ""));
    setStep(0);
    setSlice(null);
    setEditing(null);
    space.current?.select(null);
    setPicked(null);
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
    const content = docs[path] ?? "";
    const w = window as unknown as Picker;
    let h = handles.current.get(path);
    if (!h && w.showSaveFilePicker) h = await w.showSaveFilePicker({ suggestedName: path.split("/").pop(), ...TYPES }).catch(() => undefined);
    if (h) {
      const out = await h.createWritable();
      await out.write(content);
      await out.close();
      handles.current.set(path, h);
    } else if (!w.showSaveFilePicker) {
      Object.assign(document.createElement("a"), { href: URL.createObjectURL(new Blob([content])), download: path.split("/").pop() }).click();
    } else return;
    setSaved((d) => ({ ...d, [path]: content }));
  };

  const total = model.steps.length;
  const run = () => {
    setStep(1);
    setPlaying(true);
  };

  const commands: Command[] = [
    ...Object.keys(docs).sort().map((p) => ({ label: p, run: () => open(p) })),
    { label: "열기…", hint: "Ctrl+O", run: () => void openLocal() },
    { label: "저장", hint: "Ctrl+S", run: () => void save() },
    { label: "실행", hint: "F5", run },
    { label: "글", hint: "Ctrl+1", run: () => setMode("literary") },
    { label: "짜임", hint: "Ctrl+2", run: () => setMode("composition") },
    { label: "공간", hint: "Ctrl+3", run: () => setMode("spatial") },
    { label: "시간표", hint: "T", run: () => setTable((v) => !v) },
    { label: "기호", run: () => setSymbols((v) => !v) },
    { label: "축측", hint: "1", run: () => setView("axonometric") },
    { label: "평면", hint: "2", run: () => setView("plan") },
    { label: "단면", hint: "3", run: () => setView("section") },
  ];
  const found = palette === null ? [] : commands.filter((c) => c.label.toLowerCase().includes(palette.toLowerCase()));

  useEffect(() => {
    const keys = (e: KeyboardEvent) => {
      const mod = e.ctrlKey || e.metaKey;
      const k = e.key.toLowerCase();
      if (mod && k === "s") return e.preventDefault(), void save();
      if (mod && k === "o") return e.preventDefault(), void openLocal();
      if (mod && (k === "p" || k === "k")) return e.preventDefault(), setPalette(""), setCursor(0);
      if (mod && k === "\\") return e.preventDefault(), setMode((m) => (m === "spatial" ? "composition" : "spatial"));
      if (mod && ["1", "2", "3"].includes(e.key)) return e.preventDefault(), setMode(MODES[Number(e.key) - 1]!);
      if (e.key === "F5" || (mod && e.key === "Enter")) return e.preventDefault(), run();
      const typing = e.target instanceof HTMLInputElement || (e.target as HTMLElement | null)?.closest?.(".monaco-editor");
      if (typing) return;
      if (e.key === "Escape") setPalette(null), setInspect(false);
      if (e.key === "ArrowRight") setStep((v) => Math.min(total, v + 1));
      if (e.key === "ArrowLeft") setStep((v) => Math.max(1, v - 1));
      if (e.key === " ") setPlaying((p) => !p);
      if (k === "t") setTable((v) => !v);
      if (e.key === "1") setView("axonometric");
      if (e.key === "2") setView("plan");
      if (e.key === "3") setView("section");
    };
    window.addEventListener("keydown", keys);
    return () => window.removeEventListener("keydown", keys);
  });

  useEffect(() => {
    if (!playing) return;
    const timer = setInterval(() => setStep((s) => (s >= total ? (setPlaying(false), s) : s + 1)), Math.max(12, Math.min(90, 9000 / Math.max(1, total))));
    return () => clearInterval(timer);
  }, [playing, total]);
  useEffect(() => {
    if (step > total) setStep(total);
  }, [step, total]);

  const current = model.steps[step - 1];
  // The current cell's sentence in the text.
  useEffect(() => {
    const ed = editor.current;
    const cell = current && model.planes.find((p) => p.key === current.plane)?.cells[current.y]?.[current.x];
    const m = ed?.getModel();
    if (!ed || !m || !cell?.at) return void lineMark.current?.set([]);
    const r = rangeOf(cell.at);
    lineMark.current?.set([{ range: r, options: { inlineClassName: "y3-now", linesDecorationsClassName: "y3-now-gutter" } }]);
    if (playing) ed.revealLineInCenterIfOutsideViewport(r.startLineNumber);
  }, [step, model, current, playing]);

  const status = model.result?.outcome.status;
  const floors = model.planes.filter((p) => p.kind === "floor");
  const output = model.result?.output ?? [];
  const dir = dirOf(path);

  return (
    <div className="y3">
      <div className="y3-space" ref={spaceHost} />

      <header className="y3-top">
        <span className="y3-mark">Y3.</span>
        <button className="y3-crumb" onClick={() => (setPalette(""), setCursor(0))} title="Ctrl+P">
          {dir && <span className="dir">{dir} / </span>}
          {path.split("/").pop()}
          {docs[path] !== saved[path] && <i className="dirty" />}
        </button>
        <span className="y3-spacer" />
        <nav className="y3-modes">
          {MODES.map((m, i) => (
            <button key={m} className={mode === m ? "on" : ""} onClick={() => setMode(m)} title={`Ctrl+${i + 1}`}>
              {MODE_NAMES[m]}
            </button>
          ))}
        </nav>
        <button onClick={run} title="실행 (F5)">
          ▶
        </button>
        <button onClick={() => (setPalette(""), setCursor(0))} title="Ctrl+P">
          ⌘
        </button>
      </header>

      <aside className={`y3-source ${mode}`}>
        <div className="y3-source-head">{path.split("/").pop()}</div>
        <div className="y3-editor" ref={editorHost} />
        {(output.length > 0 || model.diagnostics.length > 0 || status) && (
          <div className="y3-output">
            {model.diagnostics.map((d) => (
              <div key={d} className="problem">
                {d}
              </div>
            ))}
            {output.length > 0 && <pre>{output.join("\n")}</pre>}
            {status && <div className={`outcome s-${status}`}>{PROGRAM_LABELS[status]}</div>}
          </div>
        )}
      </aside>

      {floors.length > 1 && (
        <nav className="y3-floors">
          {[...floors].reverse().map((f) => (
            <button key={f.z} className={slice === f.z ? "on" : ""} onClick={() => setSlice(slice === f.z ? null : f.z)}>
              {f.title}
            </button>
          ))}
        </nav>
      )}

      {picked && (mode === "spatial" || inspect) && <Inspector model={model} pick={picked} step={step} onStep={setStep} />}

      {symbols && model.result && (
        <div className="y3-card y3-symbols">
          <table>
            <tbody>
              {model.result.symbols.map((s) => (
                <tr key={s.label} className={s.resolvedAt !== null && s.resolvedAt > step ? "future" : ""}>
                  <td className="l">{s.label}</td>
                  <td>{s.noun}</td>
                  <td className="v">{s.resolvedAt !== null && s.resolvedAt <= step ? s.value : s.state === "resolved" ? "…" : "?"}</td>
                  <td className="m">{s.mark ? MARKS[s.mark] : s.loop ? "고리" : ""}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {table && (
        <div className="y3-card y3-table">
          <Timetable model={model} step={step} onStep={setStep} />
        </div>
      )}

      <footer className="y3-time">
        <button onClick={() => (step >= total ? run() : setPlaying((p) => !p))} title="Space">
          {playing ? "❚❚" : "▶"}
        </button>
        <Ticks model={model} step={step} onStep={setStep} />
        <span className="count">{step}</span>
      </footer>

      {palette !== null && (
        <div className="y3-palette" onMouseDown={(e) => e.target === e.currentTarget && setPalette(null)}>
          <div className="box">
            <input
              autoFocus
              value={palette}
              onChange={(e) => (setPalette(e.target.value), setCursor(0))}
              onKeyDown={(e) => {
                if (e.key === "Escape") setPalette(null), setInspect(false);
                if (e.key === "ArrowDown") setCursor((c) => Math.min(found.length - 1, c + 1));
                if (e.key === "ArrowUp") setCursor((c) => Math.max(0, c - 1));
                if (e.key === "Enter" && found[cursor]) {
                  found[cursor].run();
                  setPalette(null);
                }
              }}
            />
            <ul>
              {found.slice(0, 14).map((c, i) => (
                <li key={c.label} className={i === cursor ? "on" : ""} onMouseDown={() => (c.run(), setPalette(null))}>
                  {c.label}
                  {c.hint && <span>{c.hint}</span>}
                </li>
              ))}
            </ul>
          </div>
        </div>
      )}

      {editing && (
        <input
          className="y3-cell-editor"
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
    </div>
  );
}

// The run along a rule: a tick per step (or per few, when there are many), longer where
// execution jumped, vermilion brackets where a later step settled an earlier one, and the
// playhead reaching up into the space.
function Ticks({ model, step, onStep }: { model: WorkbenchModel; step: number; onStep: (s: number) => void }) {
  const ref = useRef<SVGSVGElement>(null);
  const [w, setW] = useState(800);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setW(el.clientWidth));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  const total = Math.max(1, model.steps.length);
  const x = (s: number) => 4 + ((s - 1) / Math.max(1, total - 1)) * (w - 8);
  const every = Math.max(1, Math.ceil(total / (w / 7)));
  const H = 44, base = 32;
  const scrub = (e: React.PointerEvent) => {
    const r = ref.current?.getBoundingClientRect();
    if (r) onStep(Math.max(1, Math.min(total, Math.round(((e.clientX - r.left - 4) / (r.width - 8)) * (total - 1) + 1))));
  };
  return (
    <svg
      ref={ref}
      className="y3-ticks"
      height={H}
      onPointerDown={(e) => {
        (e.target as Element).setPointerCapture?.(e.pointerId);
        scrub(e);
      }}
      onPointerMove={(e) => e.buttons === 1 && scrub(e)}
    >
      <line x1={0} x2={w} y1={base} y2={base} className="rule" />
      {model.steps.map((s) =>
        s.jump || s.step % every === 0 ? <line key={s.step} x1={x(s.step)} x2={x(s.step)} y1={base - (s.jump ? 8 : 5)} y2={base} className={s.jump ? "jump" : "tick"} /> : null,
      )}
      {model.threads.map((t, i) => {
        const a = x(t.from), b = x(t.to), h = Math.min(16, 4 + Math.abs(a - b) * 0.08);
        return <path key={i} d={`M${a},${base - 10} L${a},${base - 10 - h} L${b},${base - 10 - h} L${b},${base - 10}`} className={`arc ${t.settled ? "" : "open"} ${step >= t.from ? "" : "future"}`} />;
      })}
      <line x1={x(step)} x2={x(step)} y1={-22} y2={H} className="playhead" />
    </svg>
  );
}
