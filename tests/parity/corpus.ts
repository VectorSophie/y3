// Requests for the differential run, from everything the repository already has:
// every .y3 file, every string literal in the test suite, generated programs, and seeded
// mutations of all of them (malformed input).
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { prng, randomCallee, randomGrid, renderProgram, ORIENTATIONS } from "../program-generator";
import { parseDocument } from "../../src/language/document-parser";

const root = join(import.meta.dirname, "..", "..");

function files(dir: string, pattern: RegExp, out: string[] = []): string[] {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) files(p, pattern, out);
    else if (pattern.test(name)) out.push(p);
  }
  return out;
}

export type Case = { name: string; request: { op: string } & Record<string, unknown> };

// String literals of the test sources: "…", '…' and `…` without interpolation.
function literals(source: string): string[] {
  const out: string[] = [];
  const re = /"((?:[^"\\\n]|\\.)*)"|'((?:[^'\\\n]|\\.)*)'|`((?:[^`\\$]|\\.|\$(?!\{))*)`/gu;
  for (const m of source.matchAll(re)) {
    const raw = m[1] ?? m[2] ?? m[3] ?? "";
    try {
      out.push(m[3] !== undefined ? raw.replace(/\\(.)/gu, (_, c) => ({ n: "\n", t: "\t" })[c as "n"] ?? c) : JSON.parse(`"${raw.replace(/"/gu, '\\"').replace(/\\'/gu, "'")}"`));
    } catch {
      out.push(raw);
    }
  }
  return out;
}

function mutate(text: string, seed: number): string {
  const r = prng(seed);
  const chars = [...text];
  const pieces = ["[", "]", "⟦", "⟧", '"', "·", ".", " ", "\n", "※", "#", ":", "'", "\\", "이다", "을", "가", "의 "];
  for (let k = 0; k < 1 + r.int(3); k++) {
    const at = r.int(chars.length + 1);
    const kind = r.int(3);
    if (kind === 0) chars.splice(at, 1);
    else if (kind === 1) chars.splice(at, 0, r.pick(pieces));
    else chars.splice(at, 1, r.pick(pieces));
  }
  return chars.join("");
}

export function documents(): { name: string; source: string }[] {
  const docs = files(root, /\.y3$/u).filter((p) => !/node_modules|[\\/]dist|web-dist|desktop[\\/]target/u.test(p));
  const out = docs.map((p) => ({ name: relative(root, p).replace(/\\/gu, "/"), source: readFileSync(p, "utf8") }));
  for (const t of files(join(root, "tests"), /\.ts$/u).filter((p) => !p.includes("parity"))) {
    literals(readFileSync(t, "utf8")).forEach((s, i) => {
      if (s.includes("⟦")) out.push({ name: `${relative(root, t).replace(/\\/gu, "/")}#${i}`, source: s });
    });
  }
  for (let seed = 1; seed <= 200; seed++) {
    const r = prng(seed);
    const shape = { floors: 1 + r.int(3), width: 2 + r.int(3), height: 2 + r.int(3) }; // the generator needs room for its introductions
    const opts = { temporal: seed % 2 === 0, calls: seed % 3 === 0 };
    out.push({ name: `generated#${seed}`, source: renderProgram(randomGrid(r, shape, opts), opts.calls ? randomCallee(r) : null, r.pick(ORIENTATIONS)) });
  }
  return out;
}

export function syntaxCases(): Case[] {
  const docs = documents();
  const cases: Case[] = [];
  const sentences = new Set<string>();
  for (const d of docs) {
    cases.push({ name: d.name, request: { op: "parseDocument", source: d.source } });
    for (let m = 0; m < 6; m++) cases.push({ name: `${d.name}~${m}`, request: { op: "parseDocument", source: mutate(d.source, m * 7919 + d.name.length) } });
    const parsed = parseDocument(d.source);
    if (parsed.ok) {
      const ast = parsed.ast;
      const planes = [...ast.volume.map((s) => s.plane), ...(ast.appendix?.definitions.map((x) => x.plane) ?? [])];
      for (const p of planes) if (p.kind === "inline") for (const row of p.rows) for (const c of row.cells) if (c.text) sentences.add(c.text);
    }
  }
  for (const t of files(join(root, "tests"), /\.ts$/u).filter((p) => !p.includes("parity"))) for (const s of literals(readFileSync(t, "utf8"))) if (s.length < 300 && !s.includes("\n")) sentences.add(s);
  // The ※ section: every declaration and signature written anywhere, and mutations.
  const declarations = new Set<string>();
  for (const d of docs) {
    const parsed = parseDocument(d.source);
    if (!parsed.ok || !parsed.ast.appendix) continue;
    for (const x of parsed.ast.appendix.declarations) declarations.add(x.text);
    for (const x of parsed.ast.appendix.definitions) if (x.signature) declarations.add(x.signature);
  }
  for (const s of sentences) if (/^(자료|외부)\s|^\(|→|->|<|\[\s*\]/u.test(s)) declarations.add(s);
  let k = 0;
  for (const text of declarations) {
    for (let m = -1; m < 4; m++) {
      const t = m < 0 ? text : mutate(text, k * 13 + m);
      for (const op of ["parseType", "parseSignature", "parseTypeDeclaration", "parseForeignDeclaration"]) cases.push({ name: `declaration#${k}${m < 0 ? "" : `~${m}`}`, request: { op, text: t } });
      const sig = t.match(/^\(.*$/u)?.[0];
      if (sig) for (const typ of sig.split(/[(),:→]/u).map((x) => x.trim()).filter(Boolean)) cases.push({ name: `type#${k}`, request: { op: "parseType", text: typ } });
    }
    k++;
  }
  let i = 0;
  for (const s of sentences) {
    cases.push({ name: `sentence#${i}`, request: { op: "parseSentence", text: s } });
    for (let m = 0; m < 3; m++) cases.push({ name: `sentence#${i}~${m}`, request: { op: "parseSentence", text: mutate(s, i * 31 + m) } });
    cases.push({ name: `cell#${i}`, request: { op: "normalizeCellText", raw: `  ${s.replace(/ /gu, "  \t")} ` } });
    i++;
  }
  return cases;
}
