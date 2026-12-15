import type { Expr, Stmt } from "../../ir/hir";
import { showValue, type ConcreteValue } from "../../semantics/values";
import type { Effect } from "../../runtime/core";
import type { TemporalGraph } from "../../temporal/graph";

// The mathematics of a cell, as TeX: what its HIR does, at three lengths (a glyph, a
// compact form, the expanded statement), and what one execution of it did. Pure data:
// any renderer that reads TeX (MathJax here; MiTeX and Typst in a native editor) can set
// it. Names are the program's own nouns; symbols are the runtime's labels (α1, β2).

export type Notation = { readonly glyph: string; readonly compact: string; readonly expanded: string };

const HANGUL = /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]/u;
export const name = (s: string) => (HANGUL.test(s) ? `\\text{${s}}` : s.length > 1 ? `\\mathit{${s}}` : s);
const fn = (s: string) => (HANGUL.test(s) ? `\\text{${s}}` : `\\operatorname{${s}}`);
// α1 → α_{1}; works inside any runtime-formatted term or equation. Text in it is quoted,
// and stays text.
export const symbols = (s: string) => s.replace(/"((?:[^"\\]|\\.)*)"|([αβεπ])(\d+)|·|≠/gu, (all, text: string | undefined, symbol: string | undefined, n: string) => (text !== undefined ? words(`“${text}”`) : symbol ? `${symbol}_{${n}}` : all === "·" ? "\\," : "\\ne "));
// Words inside a formula: the characters that would end or escape the group are dropped.
export const words = (s: string) => `\\text{${s.replace(/[{}\\]/gu, "")}}`;
export function value(v: ConcreteValue): string {
  switch (v.kind) {
    case "int": return v.value.toString();
    case "float": return String(v.value);
    case "bool": return v.value ? "\\top" : "\\bot";
    case "text": return words(`“${v.value}”`);
    case "unit": return "()";
    default: return words(showValue(v)); // runes, data, collections, handles: as the trace shows them
  }
}
const integer = (e: Expr) => e.type.kind === "prim" && /^(i|u)\d+$|^bigint$/u.test(e.type.name);
const IMPOSED = "\\mathrel{\\overset{!}{=}}";
const PRINTLN = /println$/u;

export function expr(e: Expr, nouns: (id: number) => string, depth = 9): string {
  if (depth < 0) return "\\ldots";
  const x = (a: Expr) => expr(a, nouns, depth - 1);
  const wrap = (a: Expr) => (a.node === "Add" || a.node === "Sub" ? `(${x(a)})` : x(a));
  const args = (as: readonly Expr[]) => as.map(x).join(", ");
  switch (e.node) {
    case "Literal":
      return value(e.value);
    case "LoadNoun":
      return name(nouns(e.noun));
    case "LoadLocal":
      return name(e.local);
    case "Add":
      return `${x(e.left)} + ${x(e.right)}`;
    case "Sub":
      return `${x(e.left)} - ${e.right.node === "Add" || e.right.node === "Sub" ? `(${x(e.right)})` : x(e.right)}`;
    case "Mul":
      return `${wrap(e.left)} \\cdot ${wrap(e.right)}`;
    case "Div":
      // Integers divide truncating toward zero (semantics/numeric.ts).
      return integer(e) ? `\\operatorname{trunc}(${x(e.left)} / ${x(e.right)})` : `${wrap(e.left)} / ${wrap(e.right)}`;
    case "Compare":
      return `${x(e.left)} ${{ lt: "<", le: "\\le", gt: ">", ge: "\\ge" }[e.op]} ${x(e.right)}`;
    case "Eq":
      return `${x(e.left)} = ${x(e.right)}`;
    case "Not":
      return e.operand.node === "Eq" ? `${x(e.operand.left)} \\ne ${x(e.operand.right)}` : `\\neg(${x(e.operand)})`;
    case "Call":
      return `${fn(e.callee.split(".").pop()!)}(${args(e.args)})`;
    case "ForeignCall":
      return `${fn(e.foreign)}(${args(e.args)})`;
    case "TemporalAnchorRead":
      return `${name(nouns(e.noun))}(${e.moment === "start" ? "\\text{처음}" : "\\text{끝}"})`;
    case "TemporalMomentRead":
      return `${name(nouns(e.noun))}(t_{${name(e.moment)}}${e.next ? "^{+}" : ""})`;
    case "Construct":
      return `${name(e.variant ?? e.typeName)}(${args(e.args)})`;
    case "Field":
      return `${x(e.record)}.${name(e.field)}`;
    case "Match":
      return `\\operatorname{match} ${x(e.scrutinee)}`;
    case "SetField":
      return `${x(e.record)}[${name(e.field)} \\mapsto ${x(e.value)}]`;
    case "ArrayLiteral":
      return `[${args(e.elements)}]`;
    case "Index":
      return `${x(e.base)}_{${x(e.index)}}`;
    case "SetIndex":
      return `${x(e.base)}[${x(e.index)} \\mapsto ${x(e.value)}]`;
    case "Slice":
      return `${x(e.base)}_{[${x(e.from)}, ${x(e.to)})}`;
    case "Length":
      return `|${x(e.base)}|`;
  }
}

const TURN = { right: "d \\gets R_{u}^{-\\pi/2}\\, d", left: "d \\gets R_{u}^{+\\pi/2}\\, d", around: "d \\gets -d", up: "(d, u) \\gets (u, -d)", down: "(d, u) \\gets (-u, d)" } as const;
const COMPASS = { east: "\\hat{\\mathbf{x}}", west: "-\\hat{\\mathbf{x}}", south: "\\hat{\\mathbf{y}}", north: "-\\hat{\\mathbf{y}}" } as const;
const MOVE = { forward: "p + d", back: "p - d", right: "p + R_{u}^{-\\pi/2} d", left: "p + R_{u}^{+\\pi/2} d", up: "p + u", down: "p - u" } as const;

export function notate(s: Stmt, nouns: (id: number) => string, planeName: (id: string) => string = (id) => id.split(".").pop()!): Notation {
  const n = (id: number) => name(nouns(id));
  const e = (x: Expr) => expr(x, nouns);
  const short = (x: Expr) => expr(x, nouns, 2);
  switch (s.node) {
    case "StoreNoun": {
      const v = s.value;
      // 더한다, 뺀다, 곱한다, 나눈다: a store of the noun's own value changed by an amount.
      if ((v.node === "Add" || v.node === "Sub" || v.node === "Mul" || v.node === "Div") && v.left.node === "LoadNoun" && v.left.noun === s.noun) {
        const op = { Add: "+", Sub: "-", Mul: "\\times", Div: "\\div" }[v.node];
        return { glyph: `\\Delta^{${op}}`, compact: `\\Delta^{${op}} ${n(s.noun)}`, expanded: `${n(s.noun)} \\gets ${e(v)}` };
      }
      return { glyph: "\\gets", compact: `${n(s.noun)} \\gets ${short(v)}`, expanded: `${n(s.noun)} \\gets ${e(v)}` };
    }
    case "Eval": {
      const x = s.expr;
      if (x.node === "Call" && PRINTLN.test(x.callee)) return { glyph: "\\triangleright", compact: `\\triangleright\\, ${short(x.args[0]!)}`, expanded: `\\operatorname{out}(${e(x.args[0]!)})` };
      return { glyph: "f", compact: short(x), expanded: e(x) };
    }
    case "Branch": {
      const then = notate(s.then, nouns, planeName);
      return { glyph: "\\Diamond", compact: `\\Diamond\\; ${then.glyph}`, expanded: `${e(s.condition)} \\Rightarrow ${then.compact}` };
    }
    case "Move":
      return { glyph: "\\Delta p", compact: `\\Delta p`, expanded: `p \\gets ${MOVE[s.relative]}` };
    case "FloorMove":
      return { glyph: `\\Delta^{${s.delta > 0 ? "+" : "-"}} z`, compact: `\\Delta^{${s.delta > 0 ? "+" : "-"}} z`, expanded: `p \\gets p ${s.delta > 0 ? "+" : "-"} \\hat{\\mathbf{z}}` };
    case "Turn":
      if (s.compass) return { glyph: "R", compact: `d \\gets ${COMPASS[s.compass]}`, expanded: `(d, u) \\gets (${COMPASS[s.compass]}, \\hat{\\mathbf{z}})` };
      return { glyph: "R", compact: `R_{${s.turn === "up" || s.turn === "down" ? "d" : "u"}}`, expanded: TURN[s.turn!] };
    case "Anchor":
      return { glyph: "\\circlearrowright", compact: "\\circlearrowright_{i}", expanded: "i \\gets i + 1" };
    case "BackEdge":
      return { glyph: "\\circlearrowleft", compact: "p \\gets p(\\text{처음})", expanded: "p \\gets p(\\text{처음})" };
    case "End":
      return { glyph: "\\blacksquare", compact: "\\blacksquare", expanded: "\\operatorname{halt}" };
    case "TemporalDeclare":
      return { glyph: "\\alpha", compact: `${n(s.noun)} \\gets \\alpha`, expanded: `${n(s.noun)} \\gets \\alpha,\\ \\alpha \\in \\mathbb{Z}` };
    case "TemporalAssert": {
      const at = s.moment === "start" ? `${n(s.noun)}(\\text{처음})` : n(s.noun);
      return { glyph: IMPOSED, compact: `${at} ${IMPOSED} ${short(s.value)}`, expanded: `${at} ${IMPOSED} ${e(s.value)}` };
    }
    case "TemporalPromise":
      return { glyph: IMPOSED, compact: `${n(s.noun)}(t^{+}) ${IMPOSED} ${short(s.value)}`, expanded: `${n(s.noun)}(t^{+}) ${IMPOSED} ${e(s.value)}` };
    case "TemporalReceive":
      return { glyph: "\\beta", compact: `${n(s.noun)} \\gets \\beta`, expanded: `${n(s.noun)} \\gets \\beta_{\\leftarrow}` };
    case "TemporalSend":
      return { glyph: "\\beta", compact: `\\beta ${IMPOSED} ${n(s.noun)}`, expanded: `\\beta_{\\leftarrow} ${IMPOSED} ${n(s.noun)}` };
    case "TemporalFixedPoint":
      return { glyph: "s = F(s)", compact: "s = F(s)", expanded: `s(\\text{처음}) ${IMPOSED} s(\\text{끝})` };
    case "TemporalMark":
      return { glyph: "\\odot", compact: `\\odot_{${name(s.moment)}}`, expanded: `t_{${name(s.moment)}} \\gets t` };
    case "TemporalOrder": {
      const o = s.order;
      const op = { lt: "<", le: "\\le", gt: ">", ge: "\\ge" }[o.op];
      return { glyph: `\\overset{!}{${op}}`, compact: `${short(o.left)} \\mathrel{\\overset{!}{${op}}} ${short(o.right)}`, expanded: `${e(o.left)} \\mathrel{\\overset{!}{${op}}} ${e(o.right)}` };
    }
    case "CallPlane": {
      const f = fn(planeName(s.plane));
      const call = `${f}(${s.args.map(e).join(", ")})`;
      const out = s.results.map(n).join(", ");
      return { glyph: f, compact: call, expanded: out ? `${out} \\gets ${call}` : call };
    }
    case "Return":
      return { glyph: "\\hookleftarrow", compact: `\\hookleftarrow ${s.values.map(short).join(", ")}`, expanded: `\\operatorname{return}(${s.values.map(e).join(", ")})` };
  }
}

// What one execution did, from the runtime's own effects. `before` gives a noun's value
// before this step, in this frame, when it had one.
export function instance(effects: readonly Effect[], before: (name: string) => string | undefined): string[] {
  const out: string[] = [];
  for (const f of effects) {
    switch (f.kind) {
      case "set": {
        const was = before(f.name);
        out.push(was === undefined ? `${name(f.name)} = ${value(f.value)}` : `${name(f.name)}: ${was} \\mapsto ${value(f.value)}`);
        break;
      }
      case "test":
        out.push(`${value(f.left)} ${f.negated ? "\\ne" : "="} ${value(f.right)} \\;:\\; ${f.holds ? "\\top" : "\\bot"}`);
        break;
      case "order":
        out.push(`${value(f.left)} ${{ lt: "<", le: "\\le", gt: ">", ge: "\\ge" }[f.op as "lt"] ?? f.op} ${value(f.right)} \\;:\\; ${f.holds ? "\\top" : "\\bot"}`);
        break;
      case "condition":
        out.push(f.holds ? "\\top" : "\\bot");
        break;
      case "anchor":
        out.push(`i = ${f.iteration}`);
        break;
      case "say":
        out.push(`\\triangleright\\, ${words(f.line)}`);
        break;
      case "call":
        out.push(`${name(f.frame.replace(/#\d+$/u, ""))}(${f.args.map((a) => symbols(a.replace(/^(\S+) := /u, (_, p: string) => `${name(p)} := `))).join(", ")})`);
        break;
      case "return":
        out.push(`\\hookleftarrow ${f.values.map(symbols).join(", ")}`);
        break;
      case "declare":
      case "open":
        out.push(`${name(f.name)} = ${symbols(f.symbol)}`);
        break;
      case "bind":
        out.push(`${name(f.name)} = ${symbols(f.term)}`);
        break;
      case "close":
        out.push(`${symbols(f.sent)} \\to t_{${f.openedAt}}`);
        break;
      case "constrain":
        out.push(symbols(f.equation).replace(" = ", ` ${IMPOSED} `));
        break;
      case "resolve":
        out.push(`${symbols(f.symbol)} = ${value(f.value)}`);
        break;
      case "mark":
        out.push(`\\odot_{${name(f.name)}}`);
        break;
      case "contradiction":
        out.push("S = \\varnothing");
        break;
      case "hold":
        out.push(`\\triangleright\\, ${symbols(f.term)}\\ (\\text{held})`);
        break;
      default:
        break;
    }
  }
  return out;
}

// A linear equation as the store formats it ("10·α2 = -β1 + 9700") → coefficients by
// symbol and a constant, with everything moved to the left: Σ cᵢ sᵢ = k.
export function linear(equation: string): { readonly c: Map<string, number>; readonly k: number } | null {
  const sides = equation.split(" = ");
  if (sides.length !== 2) return null;
  const c = new Map<string, number>();
  let k = 0;
  for (const [i, side] of sides.entries()) {
    const sign = i === 0 ? 1 : -1;
    const terms = side.replace(/\s+/gu, "").match(/[+-]?[^+-]+/gu) ?? [];
    for (const t of terms) {
      const m = /^([+-]?)(?:(\d+)·)?([αβεπ]\d+)$/u.exec(t);
      if (m) c.set(m[3]!, (c.get(m[3]!) ?? 0) + sign * (m[1] === "-" ? -1 : 1) * Number(m[2] ?? 1));
      else if (/^[+-]?\d+$/u.test(t)) k -= sign * Number(t);
      else return null;
    }
  }
  return { c, k };
}

// The system a constraint belongs to: the constraints that share symbols with it,
// as the solver recorded them, set as A s = b, with what the runtime concluded.
export function system(graph: TemporalGraph, constraint: number, resolved: ReadonlyMap<string, string>): string | null {
  const touches = (id: number) => new Set(graph.edges.filter((e) => e.kind === "mentions" && e.constraint === id).map((e) => (e as { symbol: string }).symbol));
  const group = new Set([constraint]);
  const syms = new Set(touches(constraint));
  for (let grew = true; grew; ) {
    grew = false;
    for (const c of graph.constraints)
      if (!group.has(c.id) && [...touches(c.id)].some((s) => syms.has(s))) {
        group.add(c.id);
        touches(c.id).forEach((s) => syms.add(s));
        grew = true;
      }
  }
  const rows = graph.constraints.filter((c) => group.has(c.id));
  const forms = rows.map((r) => linear(r.equation));
  if (forms.some((f) => !f)) return null;
  const cols = [...syms];
  const s = (l: string) => symbols(l);
  const matrix = (cells: string[][]) => `\\begin{bmatrix}${cells.map((r) => r.join(" & ")).join("\\\\")}\\end{bmatrix}`;
  const lhs = cols.length === 1 && rows.length === 1 ? `${forms[0]!.c.get(cols[0]!)}\\,${s(cols[0]!)}` : `${matrix(forms.map((f) => cols.map((c) => String(f!.c.get(c) ?? 0))))}${matrix(cols.map((c) => [s(c)]))}`;
  const rhs = rows.length === 1 ? String(forms[0]!.k) : matrix(forms.map((f) => [String(f!.k)]));
  const broken = rows.some((r) => !r.holds);
  const known = cols.every((c) => resolved.has(c));
  const solution = broken ? "S = \\varnothing" : known ? `\\therefore\\ (${cols.map(s).join(", ")}) = (${cols.map((c) => resolved.get(c)).join(", ")}),\\ |S| = 1` : "|S| > 1";
  return `${lhs} = ${rhs} \\qquad ${solution}`;
}
