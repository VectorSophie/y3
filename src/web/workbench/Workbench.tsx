import { useEffect, useMemo, useRef, useState } from "react";
import * as monaco from "monaco-editor";
import editorWorker from "monaco-editor/esm/vs/editor/editor.worker?worker";
import { describeProgramOutcome, PROGRAM_LABELS } from "../../v2";
import { buildModel, type SourceFiles, type StepView, type WorkbenchModel } from "./model";
import { WorkbenchScene, type Pick, type View } from "./scene";
import { COMPOSITIONS, type Composition } from "./architecture";
import { Timetable } from "./Timetable";
import ogamdo from "../../../examples/v2/verse/ogamdo.y3?raw";
import ouroboros from "../../../examples/v2/verse/ouroboros.y3?raw";
import simultaneous from "../../../examples/v2/verse/simultaneous.y3?raw";
import paradox from "../../../examples/v2/verse/paradox.y3?raw";
import thirteen from "../../../examples/v2/time/thirteen.y3?raw";
import settlement from "../../../examples/v2/time/settlement.y3?raw";
import marketMain from "../../../examples/v2/time/market/main.y3?raw";
import marketSellers from "../../../examples/v2/time/market/sellers.y3?raw";
import marketBuyers from "../../../examples/v2/time/market/buyers.y3?raw";
import year from "../../../examples/v2/time/market/year.y3?raw";
import "./workbench.css";

(self as unknown as { MonacoEnvironment: monaco.Environment }).MonacoEnvironment = { getWorker: () => new editorWorker() };

type Example = { title: string; source: string; path?: string; files?: SourceFiles };
const EXAMPLES: Record<string, Example> = {
  ogamdo: { title: "오감도", source: ogamdo },
  thirteen: { title: "십삼인의아해", source: thirteen },
  settlement: { title: "결산", source: settlement },
  market: { title: "시장", source: marketMain, path: "market/main.y3", files: { "market/sellers.y3": marketSellers, "market/buyers.y3": marketBuyers } },
  year: { title: "한해", source: year, path: "market/year.y3", files: { "market/sellers.y3": marketSellers, "market/buyers.y3": marketBuyers } },
  ouroboros: { title: "우로보로스", source: ouroboros },
  simultaneous: { title: "연립", source: simultaneous },
  paradox: { title: "역설", source: paradox },
};
const modelOf = (source: string, ex: Example | undefined) => buildModel(source, 4000, ex?.files ?? {}, ex?.path ?? "main.y3");

// Tense is the type tag of a sentence: acts (이다, verbs) are ink, relations (였다,
// 일 것이다) are vermilion, the colour time has in the scene.
let registered = false;
function registerY3(): void {
  if (registered) return;
  registered = true;
  monaco.languages.register({ id: "y3" });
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
  monaco.editor.defineTheme("y3-ink", {
    base: "vs-dark",
    inherit: true,
    rules: [
      { token: "comment", foreground: "6f6c66", fontStyle: "italic" },
      { token: "delimiter.plane", foreground: "f2f0ea", fontStyle: "bold" },
      { token: "relation", foreground: "ff4b2b" },
      { token: "time", foreground: "ff8a70" },
      { token: "operator", foreground: "c9c4b8", fontStyle: "italic" },
      { token: "string", foreground: "d9d2bf" },
      { token: "number", foreground: "b8c2d6" },
      { token: "blank", foreground: "5a5853" },
      { token: "meta", foreground: "6f6c66" },
    ],
    colors: {
      "editor.background": "#0c0c0d",
      "editor.foreground": "#e6e3dc",
      "editorLineNumber.foreground": "#3c3b38",
      "editorLineNumber.activeForeground": "#8a8780",
      "editor.lineHighlightBackground": "#151517",
      "editor.selectionBackground": "#3a3935",
      "editorCursor.foreground": "#ff4b2b",
      "editorIndentGuide.background1": "#1b1b1d",
    },
  });
}

// 「오감도 시제2호」: the call stack is ancestry. One call deep, 나 becomes my father.
function ancestry(depth: number): string {
  return depth === 0 ? "나" : `나의${"아버지의".repeat(depth - 1)}아버지`;
}

const MARKS: Record<string, string> = { RETRO: "소급", SELF_CAUSED: "자기원인" };

export function Workbench() {
  const params = useMemo(() => new URLSearchParams(window.location.search), []);
  const [example, setExample] = useState(params.get("ex") ?? "ogamdo");
  const [source, setSource] = useState(EXAMPLES[example]?.source ?? ogamdo);
  const [model, setModel] = useState<WorkbenchModel>(() => modelOf(source, EXAMPLES[example]));
  const [focused, setFocused] = useState<string | null>(null);
  const [editing, setEditing] = useState<{ pick: Pick; rect: DOMRect; text: string; at: { from: number; to: number } } | null>(null);
  const [drawer, setDrawer] = useState(params.get("source") !== "0");
  const [step, setStep] = useState(() => Number(params.get("step") ?? 0) || model.steps.length);
  const [playing, setPlaying] = useState(false);
  const [view, setView] = useState<View>((params.get("view") as View) ?? "axonometric");
  const [spread, setSpread] = useState(Number(params.get("spread") ?? 0.12));
  const [composition, setComposition] = useState<Composition>((params.get("comp") as Composition) ?? "stanza");
  const [timetable, setTimetable] = useState(params.get("table") === "1");
  const lab = params.get("lab") === "1";
  const editorHost = useRef<HTMLDivElement>(null);
  const sceneHost = useRef<HTMLDivElement>(null);
  const editor = useRef<monaco.editor.IStandaloneCodeEditor | null>(null);
  const scene = useRef<WorkbenchScene | null>(null);
  const decorations = useRef<monaco.editor.IEditorDecorationsCollection | null>(null);

  useEffect(() => {
    registerY3();
    if (!editorHost.current) return;
    const ed = monaco.editor.create(editorHost.current, {
      value: source,
      language: "y3",
      theme: "y3-ink",
      fontFamily: '"IBM Plex Mono", "IBM Plex Sans KR", "Cambria Math", "Segoe UI Symbol", "Noto Sans Math", monospace',
      fontSize: 13.5,
      lineHeight: 22,
      minimap: { enabled: false },
      scrollBeyondLastLine: false,
      renderLineHighlight: "line",
      automaticLayout: true,
      padding: { top: 14 },
      glyphMargin: false,
      folding: false,
      lineNumbersMinChars: 3,
      overviewRulerLanes: 0,
      bracketPairColorization: { enabled: false },
      unicodeHighlight: { ambiguousCharacters: false, invisibleCharacters: false },
      matchBrackets: "never",
      guides: { indentation: false },
      scrollbar: { verticalScrollbarSize: 6, horizontalScrollbarSize: 6 },
    });
    editor.current = ed;
    decorations.current = ed.createDecorationsCollection();
    const sub = ed.onDidChangeModelContent(() => setSource(ed.getValue()));
    return () => {
      sub.dispose();
      ed.dispose();
    };
  }, []);

  useEffect(() => {
    if (!sceneHost.current) return;
    const s = new WorkbenchScene(sceneHost.current);
    scene.current = s;
    s.onFocus = (plane) => {
      setFocused(plane);
      setEditing(null);
    };
    // Keyboard: Esc leaves a plane; [ and ] enter the previous or next plane; outside the
    // editor, ← and → step through the run.
    const keys = (e: KeyboardEvent) => {
      const typing = e.target instanceof HTMLInputElement || (e.target as HTMLElement | null)?.closest?.(".monaco-editor");
      if (typing) return;
      if (e.key === "Escape") s.focus(null);
      if (e.key === "[" || e.key === "]") {
        const keysOf = [...s.debug.placed.keys()];
        const i = s.focused ? keysOf.indexOf(s.focused) : e.key === "]" ? -1 : keysOf.length;
        const next = keysOf[(i + (e.key === "]" ? 1 : -1) + keysOf.length) % keysOf.length];
        if (next) s.focus(next);
      }
      if (e.key === "ArrowRight") setStep((v) => v + 1);
      if (e.key === "ArrowLeft") setStep((v) => Math.max(1, v - 1));
    };
    window.addEventListener("keydown", keys);
    (window as unknown as { y3scene: WorkbenchScene }).y3scene = s;
    return () => {
      window.removeEventListener("keydown", keys);
      s.dispose();
    };
  }, []);

  // Rebuild from the source, debounced: every edit recompiles and reruns.
  useEffect(() => {
    const timer = setTimeout(() => {
      const next = modelOf(source, EXAMPLES[example]);
      setModel(next);
      setStep((s) => (s > next.steps.length || s === 0 ? next.steps.length : s));
    }, 260);
    return () => clearTimeout(timer);
  }, [source, example]);

  useEffect(() => {
    scene.current?.setModel(model);
    scene.current?.setStep(step);
  }, [model]);
  useEffect(() => scene.current?.setStep(step), [step]);
  // Clicking a cell finds when it ran: its latest execution up to now, else its first.
  useEffect(() => {
    if (!scene.current) return;
    scene.current.onPick = ({ plane, x, y }) => {
      const runs = model.steps.filter((s) => s.plane === plane && s.x === x && s.y === y);
      const hit = [...runs].reverse().find((s) => s.step <= step) ?? runs[0];
      if (hit) setStep(hit.step);
    };
    // Inside a plane, a click opens the cell for writing, where it stands.
    scene.current.onCell = (pick, rect) => {
      const cell = model.planes.find((p) => p.key === pick.plane)?.cells[pick.y]?.[pick.x];
      if (!cell?.at) return;
      setEditing({ pick, rect, text: cell.text ?? "", at: cell.at });
    };
  }, [model, step]);
  useEffect(() => {
    const ed = editor.current;
    if (ed) requestAnimationFrame(() => ed.layout());
  }, [drawer]);

  // Writes a cell back into the source: the sentence replaces the cell's text, in
  // whichever notation the plane is written.
  const commit = (text: string) => {
    if (!editing) return;
    const { from, to } = editing.at;
    const old = source.slice(from, to);
    const sentence = text.trim();
    const written = old.startsWith("[") ? `[${sentence || " "}]` : sentence || "·";
    const next = source.slice(0, from) + written + source.slice(to);
    setEditing(null);
    editor.current?.setValue(next);
    setSource(next);
  };
  useEffect(() => scene.current?.setSpread(spread), [spread]);
  useEffect(() => scene.current?.setComposition(composition), [composition]);
  useEffect(() => {
    if (step > model.steps.length) setStep(model.steps.length);
  }, [step, model.steps.length]);
  useEffect(() => scene.current?.setView(view), [view]);

  useEffect(() => {
    if (!playing) return;
    const timer = setInterval(() => {
      setStep((s) => {
        if (s >= model.steps.length) {
          setPlaying(false);
          return s;
        }
        return s + 1;
      });
    }, 110);
    return () => clearInterval(timer);
  }, [playing, model.steps.length]);

  const current: StepView | undefined = model.steps[step - 1];

  // The current cell's source line, highlighted in the editor.
  useEffect(() => {
    const result = model.result;
    const entry = result?.trace[step - 1];
    const ed = editor.current;
    if (!ed || !entry || !current) {
      decorations.current?.set([]);
      return;
    }
    const cell = model.planes.find((p) => p.key === current.plane)?.cells[current.y]?.[current.x];
    const text = ed.getModel();
    const line = cell?.at && text ? text.getPositionAt(cell.at.from).lineNumber - 1 : -1;
    decorations.current?.set(
      line >= 0 ? [{ range: new monaco.Range(line + 1, 1, line + 1, 1), options: { isWholeLine: true, className: "y3-current-line", linesDecorationsClassName: "y3-current-gutter" } }] : [],
    );
    if (line >= 0 && !playing) ed.revealLineInCenterIfOutsideViewport(line + 1);
  }, [step, model, current, playing]);

  const pick = (key: string) => {
    setExample(key);
    const next = EXAMPLES[key]?.source ?? "";
    editor.current?.setValue(next);
    setSource(next);
    setStep(0);
    scene.current?.focus(null, true);
  };
  const focusedPlane = model.planes.find((p) => p.key === focused);

  const outcome = model.result?.outcome;
  const status = outcome?.status;
  const total = model.steps.length;

  return (
    <div className={`wb ${drawer ? "" : "no-source"}`}>
      <header className="wb-head">
        <div className="wb-mark">
          <span className="wb-y3">Y3</span>
          <span className="wb-sub">이상 · 공간에서는 움직이고, 시간에서는 진술한다</span>
        </div>
        <nav className="wb-examples">
          {Object.entries(EXAMPLES).map(([key, ex]) => (
            <button key={key} className={key === example ? "on" : ""} onClick={() => pick(key)}>
              {ex.title}
            </button>
          ))}
        </nav>
        <div className={`wb-status s-${status ?? "none"}`}>
          {status ? (
            <>
              <span className="k">진단</span> {PROGRAM_LABELS[status]} <span className="en">{status}</span>
            </>
          ) : (
            <span className="k">—</span>
          )}
        </div>
      </header>

      <section className="wb-source">
        <div className="wb-panel-title">
          <span>원문</span>
          <span className="muted">source</span>
        </div>
        <div className="wb-editor" ref={editorHost} />
        {model.diagnostics.length > 0 && (
          <div className="wb-diagnostics">
            {model.diagnostics.map((d) => (
              <div key={d}>{d}</div>
            ))}
          </div>
        )}
      </section>

      <section className={`wb-stage ${timetable ? "with-table" : ""}`}>
        <div className="wb-canvas" ref={sceneHost} />
        <div className="wb-crumbs">
          <button className={drawer ? "on" : ""} onClick={() => setDrawer((d) => !d)}>
            원문
          </button>
          <span className="sep" />
          <button onClick={() => scene.current?.focus(null)}>부지</button>
          {focusedPlane && (
            <>
              <span className="arrow">›</span>
              <span>{focusedPlane.module}</span>
              <span className="arrow">›</span>
              <span className="here">{focusedPlane.title}</span>
              <span className="hint">눌러 고치기 · Esc 나가기</span>
            </>
          )}
          {!focusedPlane && <span className="hint">두 번 눌러 들어가기</span>}
        </div>
        {editing && (
          <input
            className="wb-cell-editor"
            autoFocus
            defaultValue={editing.text}
            style={{ left: editing.rect.left, top: editing.rect.top, width: Math.max(180, editing.rect.width), height: Math.max(30, editing.rect.height) }}
            onKeyDown={(e) => {
              if (e.key === "Enter") commit((e.target as HTMLInputElement).value);
              if (e.key === "Escape") setEditing(null);
            }}
            onBlur={() => setEditing(null)}
          />
        )}
        <div className="wb-stage-tools">
          {(["axonometric", "plan", "elevation"] as const).map((v) => (
            <button key={v} className={v === view ? "on" : ""} onClick={() => setView(v)}>
              {{ axonometric: "축측", plan: "평면", elevation: "입면" }[v]}
            </button>
          ))}
          <span className="sep" />
          <label className="wb-spread" title="compact … exploded">
            <span>층간</span>
            <input type="range" min={0} max={1} step={0.01} value={spread} onChange={(e) => setSpread(Number(e.target.value))} />
          </label>
          <span className="sep" />
          <button className={timetable ? "on" : ""} onClick={() => setTimetable((t) => !t)}>
            시간표
          </button>
          {lab && (
            <>
              <span className="sep" />
              {COMPOSITIONS.map((c) => (
                <button key={c} className={c === composition ? "on" : ""} onClick={() => setComposition(c)}>
                  {{ stanza: "A 연", articulated: "B 엇", section: "C 단면" }[c]}
                </button>
              ))}
            </>
          )}
        </div>
        {timetable && <Timetable model={model} step={step} onStep={setStep} />}
        <div className="wb-legend">
          <span><i className="t-solid" />정해짐</span>
          <span><i className="t-open" />열림</span>
          <span><i className="t-broken" />모순</span>
          <span><i className="t-ring" />자기원인</span>
        </div>
      </section>

      <aside className="wb-inspector">
        <div className="wb-panel-title">
          <span>제{step}보</span>
          <span className="muted">
            {step}/{total}
          </span>
        </div>
        {current ? (
          <div className="wb-block">
            <div className="wb-ancestry">
              {ancestry(current.depth)}
              {current.frame && <span className="frame">{current.frame}</span>}
            </div>
            <div className="wb-sentence">{current.sentence ?? "·"}</div>
            <div className="wb-where">
              {model.planes.find((p) => p.key === current.plane)?.title} ({current.x},{current.y}){current.visit > 0 && <span> · {current.visit + 1}번째</span>}
            </div>
            <ul className="wb-effects">
              {current.effects.map((e, i) => (
                <li key={i} className={/constraint|retro|self-caused|channel|held|contradiction/u.test(e) ? "t" : ""}>
                  {e}
                </li>
              ))}
            </ul>
          </div>
        ) : null}
        <div className="wb-panel-title small">
          <span>기호</span>
          <span className="muted">symbols</span>
        </div>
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
        <div className="wb-panel-title small">
          <span>출력</span>
          <span className="muted">output</span>
        </div>
        <pre className="wb-output">{(model.result?.output ?? []).join("\n")}</pre>
        {outcome && <div className={`wb-outcome s-${status}`}>{describeProgramOutcome(outcome)}</div>}
      </aside>

      <footer className="wb-time">
        <div className="wb-transport">
          <button onClick={() => setStep(1)}>⇤</button>
          <button onClick={() => setStep((s) => Math.max(1, s - 1))}>←</button>
          <button
            className="play"
            onClick={() => {
              if (step >= total) setStep(1);
              setPlaying((p) => !p);
            }}
          >
            {playing ? "❚❚" : "▶"}
          </button>
          <button onClick={() => setStep((s) => Math.min(total, s + 1))}>→</button>
          <button onClick={() => setStep(total)}>⇥</button>
        </div>
        <Timeline model={model} step={step} onStep={setStep} />
      </footer>
    </div>
  );
}

// Execution time left to right. The band is call depth; arcs above are the temporal
// threads, drawn from the later step back to the earlier one.
function Timeline({ model, step, onStep }: { model: WorkbenchModel; step: number; onStep: (s: number) => void }) {
  const ref = useRef<SVGSVGElement>(null);
  const total = Math.max(1, model.steps.length);
  const W = 1000;
  const H = 84;
  const x = (s: number) => ((s - 0.5) / total) * W;
  const maxDepth = Math.max(1, ...model.steps.map((s) => s.depth));
  const base = H - 14;
  const depthPath = model.steps.map((s, i) => `${i === 0 ? "M" : "L"}${x(s.step - 0.5)},${base - (s.depth / maxDepth) * 22} L${x(s.step + 0.5)},${base - (s.depth / maxDepth) * 22}`).join(" ");
  const scrub = (e: React.PointerEvent) => {
    const r = ref.current?.getBoundingClientRect();
    if (!r) return;
    const s = Math.round(((e.clientX - r.left) / r.width) * total + 0.5);
    onStep(Math.max(1, Math.min(total, s)));
  };
  return (
    <svg
      ref={ref}
      className="wb-timeline"
      viewBox={`0 0 ${W} ${H}`}
      preserveAspectRatio="none"
      onPointerDown={(e) => {
        (e.target as Element).setPointerCapture?.(e.pointerId);
        scrub(e);
      }}
      onPointerMove={(e) => e.buttons === 1 && scrub(e)}
    >
      <path d={`${depthPath} L${W},${base} L0,${base} Z`} className="depth" />
      {model.steps.map((s) => (
        <line key={s.step} x1={x(s.step)} x2={x(s.step)} y1={base} y2={base + (s.jump ? 7 : 4)} className={s.jump ? "tick j" : "tick"} />
      ))}
      {model.threads.map((t, i) => {
        const a = x(t.from);
        const b = x(t.to);
        const h = Math.min(base - 6, 12 + Math.abs(a - b) * 0.2);
        return <path key={i} d={`M${a},${base} C${a},${base - h} ${b},${base - h} ${b},${base}`} className={`arc ${t.kind} ${t.settled ? "" : "open"} ${step >= t.from ? "" : "future"}`} />;
      })}
      {[...model.held].map(([spoken]) => (
        <circle key={spoken} cx={x(spoken)} cy={base} r={2.6} className="held" />
      ))}
      <line x1={x(step)} x2={x(step)} y1={0} y2={H} className="playhead" />
    </svg>
  );
}
