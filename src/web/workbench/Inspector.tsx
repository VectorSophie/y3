import { useEffect, useState } from "react";
import type { WorkbenchModel } from "./model";
import { name, symbols, system } from "./notation";
import { typeset, type Typeset } from "./typeset";
import { koreanEm } from "./faces";
import { ensure, UI } from "../fonts/fonts";
import type { Pick } from "./scene";

// Mathematics in the page: the same display list the faces draw, as inline SVG.
export function Tex({ tex, size = 15, className }: { tex: string; size?: number; className?: string }) {
  const [t, setT] = useState<Typeset | null>(null);
  useEffect(() => {
    let live = true;
    void ensure([...tex.matchAll(/\\text\{([^{}]*)\}/gu)].map((m) => m[1]).join(""))
      .then(() => typeset(tex, koreanEm))
      .then((r) => live && setT(r), () => live && setT(null));
    return () => {
      live = false;
    };
  }, [tex]);
  if (!t) return <span className={className} style={{ display: "inline-block", height: size * 1.2 }} />;
  return (
    <svg className={className} width={t.w * size} height={t.h * size} viewBox={`0 0 ${t.w} ${t.h}`} style={{ verticalAlign: `${-(t.h - t.ascent) * size}px`, overflow: "visible" }} fill="currentColor">
      {t.ops.map((o, i) =>
        o.k === "path" ? (
          <path key={i} d={o.d} transform={`matrix(${o.m.join(" ")})`} />
        ) : o.k === "rect" ? (
          <rect key={i} x={o.x} y={o.y} width={o.w} height={o.h} transform={`matrix(${o.m.join(" ")})`} />
        ) : (
          <text key={i} transform={`matrix(${o.m.join(" ")}) scale(0.01)`} fontSize={100} fontFamily={UI.replace(/"/gu, "")} fontWeight={500}>
            {o.s}
          </text>
        ),
      )}
    </svg>
  );
}

const STATUS: Record<string, string> = { HALT: "", PARADOX: "S = \\varnothing", AMBIGUOUS: "\\text{출력 미정}", UNRESOLVED: "\\text{미해결}" };

// What the selected cell is and did: its statement; the execution under the playhead
// (its latest run at or before it); and, where time meets the cell, the system the
// solver kept, with the runtime's own verdicts.
export function Inspector({ model, pick, step, onStep }: { model: WorkbenchModel; pick: Pick; step: number; onStep: (s: number) => void }) {
  const plane = model.planes.find((p) => p.key === pick.plane);
  const cell = plane?.cells[pick.y]?.[pick.x];
  if (!plane || !cell || cell.text === null) return null;
  const runs = model.steps.filter((s) => s.plane === pick.plane && s.x === pick.x && s.y === pick.y);
  const now = [...runs].reverse().find((s) => s.step <= step);
  const here = new Set(runs.map((s) => s.step));
  const temporal = model.result?.temporal;
  const resolved = new Map((model.result?.symbols ?? []).filter((s) => s.state === "resolved").map((s) => [s.label, String(s.value)]));
  const born = (model.result?.symbols ?? []).filter((s) => here.has(s.born));
  const mine = new Set(born.map((s) => s.label));
  const constraint = temporal?.constraints.find((c) => here.has(c.step)) ?? temporal?.constraints.find((c) => temporal.edges.some((e) => e.kind === "mentions" && e.constraint === c.id && mine.has(e.symbol)));
  const sys = temporal && constraint ? system(temporal, constraint.id, resolved) : null;
  const z = plane.kind === "floor" ? plane.z : 0;
  return (
    <div className="y3-card y3-inspector">
      <div className="sentence">{cell.text}</div>
      {cell.math && <Tex tex={cell.math.expanded} size={19} className="statement" />}
      <div className="where">
        <Tex tex={`p = (${pick.x}, ${pick.y}, ${z})`} size={14} />
        {now && <Tex tex={`k = ${now.step}${now.frame ? `,\\ ${name(now.frame.replace(/#(\d+)$/u, ""))}\\#${now.frame.replace(/^.*#/u, "")}` : ""}`} size={14} />}
        {runs.length > 1 && (
          <span className="visits">
            {runs.slice(0, 24).map((r) => (
              <button key={r.step} className={r === now ? "on" : ""} onClick={() => onStep(r.step)} title={`k = ${r.step}`} />
            ))}
          </span>
        )}
      </div>
      {now && now.math.length > 0 && (
        <div className="values">
          {now.math.map((m, i) => (
            <Tex key={i} tex={m} size={15} className={/[αβεπ]|overset/u.test(m) ? "time" : ""} />
          ))}
        </div>
      )}
      {born.length > 0 && (
        <div className="symbols">
          {born.map((s) => (
            <span key={s.label} className={s.mark ? "time" : ""}>
              <Tex tex={`${symbols(s.label)} = ${s.state === "resolved" ? `${s.value}` : "?"}`} size={14} />
              {s.mark && <em>{s.mark === "SELF_CAUSED" ? "자기원인" : "소급"}</em>}
            </span>
          ))}
        </div>
      )}
      {sys && <Tex tex={sys} size={15} className="system" />}
      {sys && model.result && STATUS[model.result.outcome.status] && <Tex tex={STATUS[model.result.outcome.status]!} size={14} className="time" />}
    </div>
  );
}
