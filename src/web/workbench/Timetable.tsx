import { useEffect, useMemo, useRef, useState } from "react";
import type { WorkbenchModel } from "./model";

// The run as a graphical timetable, after Ibry and Marey: time runs left to right, the
// program's sentences are the stations, top to bottom in reading order, plane by plane.
// Each activation is a train: its line steps down through the sentences it runs, climbs
// back when a loop sends it back, and waits level while a call it made is running. Calls
// are thin ties to the callee's first station. Temporal relations are vermilion: from
// the step that stated or closed them back to the step whose value they settled; solid
// when settled, dashed when left open, broken for a paradox, ringed when self-caused.
// Outputs held until known are a vermilion wait. Everything is from the trace.

export function Timetable({ model, step, onStep }: { model: WorkbenchModel; step: number; onStep: (s: number) => void }) {
  const host = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ w: 800, h: 240 });
  useEffect(() => {
    const el = host.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setSize({ w: el.clientWidth, h: el.clientHeight }));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  const layout = useMemo(() => {
    const station = new Map<string, number>();
    const bands: { title: string; from: number; to: number; stanzas: number[] }[] = [];
    for (const p of model.planes) {
      const from = station.size;
      const stanzas: number[] = [];
      p.cells.forEach((row, y) => {
        if (p.stanzas.includes(y) && y > 0) stanzas.push(station.size);
        row.forEach((c, x) => {
          if (c.text !== null) station.set(`${p.key}:${x},${y}`, station.size);
        });
      });
      if (station.size > from) bands.push({ title: p.kind === "callable" ? `${p.title}` : p.title, from, to: station.size, stanzas });
    }
    return { station, bands, count: Math.max(1, station.size) };
  }, [model]);

  const L = 92, R = 12, T = 10, B = 14;
  const total = Math.max(1, model.steps.length);
  const X = (s: number) => L + ((s - 1) / Math.max(1, total - 1)) * (size.w - L - R);
  const Y = (i: number) => T + ((i + 0.5) / layout.count) * (size.h - T - B);
  const at = (s: number) => {
    const v = model.steps[s - 1];
    return v ? layout.station.get(`${v.plane}:${v.x},${v.y}`) ?? 0 : 0;
  };

  // Trains: one polyline per activation.
  const trains = new Map<string, number[]>();
  for (const s of model.steps) {
    const k = s.frame ?? "·";
    if (!trains.has(k)) trains.set(k, []);
    trains.get(k)!.push(s.step);
  }
  const dx = Math.min(4, (size.w - L - R) / total / 2);
  const trainPath = (steps: number[]) =>
    steps
      .map((s, i) => {
        if (i === 0) return `M${X(s)},${Y(at(s))}`;
        const prev = steps[i - 1] as number;
        // Waiting: level at its station until its next step, then the move.
        return `L${X(s) - dx},${Y(at(prev))} L${X(s)},${Y(at(s))}`;
      })
      .join(" ");

  const scrub = (e: React.PointerEvent) => {
    const r = host.current?.getBoundingClientRect();
    if (!r) return;
    const s = Math.round(((e.clientX - r.left - L) / (size.w - L - R)) * (total - 1) + 1);
    onStep(Math.max(1, Math.min(total, s)));
  };

  return (
    <div className="wb-timetable" ref={host}>
      <svg
        width={size.w}
        height={size.h}
        onPointerDown={(e) => {
          (e.target as Element).setPointerCapture?.(e.pointerId);
          scrub(e);
        }}
        onPointerMove={(e) => e.buttons === 1 && scrub(e)}
      >
        {layout.bands.map((b, i) => (
          <g key={i}>
            <line x1={L - 6} x2={size.w - R} y1={Y(b.from) - (Y(1) - Y(0)) / 2} y2={Y(b.from) - (Y(1) - Y(0)) / 2} className="band" />
            {b.stanzas.map((s) => (
              <line key={s} x1={L} x2={size.w - R} y1={Y(s) - (Y(1) - Y(0)) / 2} y2={Y(s) - (Y(1) - Y(0)) / 2} className="stanza" />
            ))}
            <text x={L - 10} y={Y(b.from) + 4} className="station">
              {b.title}
            </text>
          </g>
        ))}
        {[...trains].map(([frame, steps]) => (
          <path key={frame} d={trainPath(steps)} className={`train ${frame === "·" ? "main" : ""}`} />
        ))}
        {model.steps.map((s) =>
          s.jump === "call" ? (
            <line key={s.step} x1={X(s.step - 1)} y1={Y(at(s.step - 1))} x2={X(s.step)} y2={Y(at(s.step))} className="call" />
          ) : null,
        )}
        {[...model.held].map(([spoken, known]) => (
          <g key={spoken} className={step >= spoken ? "" : "future"}>
            <line x1={X(spoken)} x2={X(known)} y1={Y(at(spoken))} y2={Y(at(spoken))} className="held" />
            <circle cx={X(known)} cy={Y(at(spoken))} r={2.2} className="known" />
          </g>
        ))}
        {model.threads.map((t, i) => {
          const ax = X(t.from), ay = Y(at(t.from)), bx = X(t.to), by = Y(at(t.to));
          const bulge = Math.max(10, Math.abs(ax - bx) * 0.25);
          const d = `M${ax},${ay} C${ax},${ay - bulge} ${bx},${by - bulge} ${bx},${by}`;
          return (
            <g key={i} className={`rel ${t.kind} ${t.settled ? "" : "open"} ${step >= t.from ? "" : "future"}`}>
              <path d={d} pathLength={t.kind === "paradox" ? 100 : undefined} />
              <circle cx={bx} cy={by} r={2.4} />
              {t.kind === "self" && <circle cx={ax} cy={ay} r={5} className="ring" />}
            </g>
          );
        })}
        <line x1={X(step)} x2={X(step)} y1={T - 4} y2={size.h - B + 6} className="playhead" />
        <circle cx={X(step)} cy={Y(at(step))} r={3} className="now" />
      </svg>
    </div>
  );
}
