// Requests for the differential run, from everything the repository already has:
// every .y3 file, every string literal in the test suite, generated programs, and seeded
// mutations of all of them (malformed input).
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { prng, randomCallee, randomGrid, renderProgram, ORIENTATIONS } from "../program-generator";
import { parseDocument } from "../../src/language/document-parser";
import { unpackDocument } from "../../src/container/pack";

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

// What a document's imports and foreign libraries can reach: the files beside it.
function neighbours(name: string, source: string) {
  if (name.includes("#") || !/^\[(imports|foreign)\]/mu.test(source)) return {};
  const dir = join(root, name, "..");
  const key = (p: string) => relative(root, p).replace(/\\/gu, "/");
  return {
    modules: Object.fromEntries(files(dir, /\.y3$/u).map((p) => [key(p), readFileSync(p, "utf8")])),
    libraries: Object.fromEntries(files(dir, /\.wasm$/u).map((p) => [key(p), readFileSync(p).toString("hex")])),
  };
}

// Well-formed programs with a literal swapped for one of another type or range: the type
// checker's error paths (mismatches, ranges, kinds, coverage).
const SWAPS = ['"글"', "1.5", "255u8", "300u8", "-1u32", "참", "'가'", "2bigint", "0", "-7i8", "1e400", "None", "Some: 1"];
function retype(source: string, seed: number): string {
  const r = prng(seed);
  const spots = [...source.matchAll(/(?<![\p{L}\p{N}_.])-?\d+(?:\.\d+)?(?:[iuf]\d+|bigint)?(?![\p{L}\p{N}_])|"[^"\n]*"|참|거짓/gu)];
  if (spots.length === 0) return source;
  let out = source;
  for (let k = 0; k < 1 + r.int(2); k++) {
    const m = r.pick(spots);
    const at = m.index ?? 0;
    if (out.slice(at, at + m[0].length) !== m[0]) continue;
    out = out.slice(0, at) + r.pick(SWAPS) + out.slice(at + m[0].length);
  }
  return out;
}

export function semanticsCases({ docs }: Corpus): Case[] {
  const cases: Case[] = [];
  for (const d of docs) {
    const around = neighbours(d.name, d.source);
    const add = (suffix: string, source: string) => cases.push({ name: `${d.name}${suffix}`, request: { op: "compileSource", source, path: d.name, ...around } });
    add("", d.source);
    d.mutants.forEach((source, m) => add(`~${m}`, source));
    if (parseDocument(d.source).ok) for (let m = 0; m < 8; m++) add(`~type${m}`, retype(d.source, m * 104729 + d.name.length));
  }
  return cases;
}

// Every document and mutant that compiles, run: with stdin for programs that read it, and
// with a smaller step limit so runaway loops stay cheap.
export function runCases({ docs }: Corpus): Case[] {
  const cases: Case[] = [];
  for (const d of docs) {
    const around = neighbours(d.name, d.source);
    const add = (suffix: string, source: string) => cases.push({ name: `${d.name}${suffix}`, request: { op: "runSource", source, path: d.name, stdin: "3\n4\n가나다 라\n", maxSteps: 2000, ...around } });
    add("", d.source);
    d.mutants.forEach((source, m) => add(`~${m}`, source));
    if (parseDocument(d.source).ok) for (let m = 0; m < 8; m++) add(`~type${m}`, retype(d.source, m * 104729 + d.name.length));
  }
  return cases;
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

export type Corpus = { docs: { name: string; source: string; mutants: string[] }[]; sentences: string[]; declarations: string[] };

export function gather(): Corpus {
  const docs = documents().map((d) => ({ ...d, mutants: Array.from({ length: 6 }, (_, m) => mutate(d.source, m * 7919 + d.name.length)) }));
  const sentences = new Set<string>();
  for (const d of docs) {
    const parsed = parseDocument(d.source);
    if (parsed.ok) {
      const ast = parsed.ast;
      const planes = [...ast.volume.map((s) => s.plane), ...(ast.appendix?.definitions.map((x) => x.plane) ?? [])];
      for (const p of planes) if (p.kind === "inline") for (const row of p.rows) for (const c of row.cells) if (c.text) sentences.add(c.text);
    }
  }
  for (const t of files(join(root, "tests"), /\.ts$/u).filter((p) => !p.includes("parity"))) for (const s of literals(readFileSync(t, "utf8"))) if (s.length < 300 && !s.includes("\n")) sentences.add(s);
  // The ※ section: every declaration and signature written anywhere.
  const declarations = new Set<string>();
  for (const d of docs) {
    const parsed = parseDocument(d.source);
    if (!parsed.ok || !parsed.ast.appendix) continue;
    for (const x of parsed.ast.appendix.declarations) declarations.add(x.text);
    for (const x of parsed.ast.appendix.definitions) if (x.signature) declarations.add(x.signature);
  }
  for (const s of sentences) if (/^(자료|외부)\s|^\(|→|->|<|\[\s*\]/u.test(s)) declarations.add(s);
  return { docs, sentences: [...sentences], declarations: [...declarations] };
}

export { mutate };

export function syntaxCases({ docs, sentences, declarations }: Corpus): Case[] {
  const cases: Case[] = [];
  for (const d of docs) {
    cases.push({ name: d.name, request: { op: "parseDocument", source: d.source } });
    d.mutants.forEach((source, m) => cases.push({ name: `${d.name}~${m}`, request: { op: "parseDocument", source } }));
  }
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

// Manifests the documents do not cover: every key, type and shape the reader checks.
const MANIFESTS = [
  'name = "a"', "name = 1", '[y3]\nname = "b"', "plane = 1", "[start]\nplane = 1.0\ncell = [0, 0]", "[start]\nplane = 1.5", "[start]\nplane = -1",
  "[start]\ncell = [1]", "[start]\ncell = [1, -1]", "[start]\ncell = [1.0, 2]", '[start]\ncell = ["1", 2]', '[start]\nfacing = "동"\nup = "남"', '[start]\nfacing = "동"\nup = "서"',
  '[start]\nfacing = "east"', "[start]\nfacing = 1", "start = 1", '[start]\nwhere = "x"', "[limits]\nsteps = 0", "[limits]\nsteps = 5.0", "[limits]\nsteps = 2.5",
  "[limits]\nsteps = 99999999999999999999", "[limits]\nsteps = 9007199254740993", "[limits]\nsteps = inf", "[limits]\nsteps = nan", "limits = []", "[limits]\nfuture-forks = 2\nother = 1",
  '[imports]\na = "a.y3"\nb = { git = "https://example.org/r.git", ref = "v 1/2", path = "lib.y3" }', '[imports]\nb = { git = "u", path = "p" }', '[imports]\nb = { git = "u" }',
  '[imports]\nb = { git = "u", path = "p", ref = 1 }', "imports = 1", '[imports]\n1 = "x"\n0 = "y"\nz = "w"', '[foreign]\nm = "libs/m.wasm"', '[foreign]\nm = "../m.wasm"',
  '[foreign]\nm = "C:/m.wasm"', '[foreign]\nm = "/m.wasm"', '[foreign]\nm = "m.so"', "[foreign]\nm = 1", '[test]\noutput = ["1", "2"]\nstatus = "HALT"\nstdin = "x"', "[test]\noutput = [1]",
  "[test]\nstatus = 1", "[test]\nstdin = 1", "[test]", "test = 1", "[[test]]\noutput = []", "when = 1979-05-27", "[start]\nplane = 1979-05-27", '"2" = 1\n"10" = 2\n"01" = 3\nb = 4',
  "a = ", "[start", "x = 1\nx = 2",
  // TOML 1.0's rules for defining tables
  "[a.b.c]\nz=9\n[a]\nb.c.t=1", "[a.b.c]\nz=9\n[a]\nb.d=1", "[a]\nb.c=1\n[a.b]", "[a]\nb.c=1\n[a.b.d]", "a.b=1\n[a]", "a.b=1\n[a.c]", "a={b=1}\n[a.c]",
  "[[a]]\nb=1\n[a.c]\nd=1", "a=[]\n[[a]]", "[a]\n[a.b]\n[a]", "[a.b]\n[a]", "[a.b]\n[a]\nb.c=1", "a.b.c=1\na.b.d=2", "[a]\nb={c=1}\n[a.b.d]", "x=1\n[x.y]",
  "[[a]]\n[[a.b]]\n[a.b.c]", "[a]\n[[a]]", "[[a]]\n[a]", '"a".b=1\n[a]', "a={b=1, b.c=2}", "a={b.c=1, b.d=2}", "[[a]]\nb.c=1\n[a.b]", "a = [{b=1}]\n[a.c]",
  "a = 0xFFFFFFFFFFFFFFFF", "a = 0x1FFFFFFFFFFFFF", "a = 0b11", "a = 0o17", "a = +5", "a = -inf", "a = +nan", "a = 1_0.5_0", "a = 1e3", "a = 07", "a = 1__0", 'a = "\\u00e9"', "a = 0x10\nb = 1_000\nc = +inf", "a = [1, 'x']", "a = { b = 1 }\na.c = 2", "[a]\n[a]",
];

export function spaceCases({ docs, sentences, declarations }: Corpus): Case[] {
  const cases: Case[] = [{ name: "orientations", request: { op: "orientations" } }];
  const add = (name: string, request: Case["request"]) => cases.push({ name, request });
  MANIFESTS.forEach((m, i) => {
    add(`manifest#${i}`, { op: "loadDocument", source: `+++\n${m}\n+++\n⟦\n[끝이다.]\n⟧\n` });
    add(`manifest#${i}-start`, { op: "loadDocument", source: `+++\n${m}\n[start]\ncell = [3, 0]\n+++\n⟦\n[끝이다.]\n⟧\n` });
  });
  for (const d of docs) {
    for (const [tag, source] of [["", d.source], ...d.mutants.map((s, m) => [`~${m}`, s])] as [string, string][]) {
      add(`${d.name}${tag}`, { op: "loadDocument", source });
      add(`${d.name}${tag}`, { op: "unpackDocument", source });
      add(`${d.name}${tag}`, { op: "formatDocument", source });
    }
    const front = d.source.match(/^\+\+\+\n([\s\S]*?)\n\+\+\+/u);
    if (front) for (let m = 0; m < 4; m++) add(`${d.name}+manifest~${m}`, { op: "loadDocument", source: d.source.replace(front[1] as string, mutate(front[1] as string, m)) });
    const parsed = parseDocument(d.source);
    if (!parsed.ok) continue;
    for (const projection of ["flat", "perspective", "strong"]) for (const notation of [undefined, "verse", "cells"]) add(d.name, { op: "formatDocument", source: d.source, projection, notation });
    const layers = parsed.ast.volume.length;
    const existing = parsed.ast.appendix?.definitions[0]?.name ?? "판";
    for (let z = -1; z <= layers; z++) {
      for (const name of ["새판", "1x", existing]) add(`${d.name}@${z}`, { op: "extractPlane", source: d.source, z, name });
      add(`${d.name}@${z}`, { op: "inlinePlane", source: d.source, z });
    }
    try {
      const files = [...unpackDocument(d.source)];
      add(d.name, { op: "packDocument", files });
      add(`${d.name}+extra`, { op: "packDocument", files: [...files, ["notes.txt", "x"]] });
      add(`${d.name}-main`, { op: "packDocument", files: files.filter(([p]) => p !== "space/main.y3s") });
      files.forEach(([path, content], i) => add(`${d.name}~${path}`, { op: "packDocument", files: files.map((f, j) => (j === i ? [path, mutate(content, i)] : f)) }));
    } catch {
      // not unpackable: the unpackDocument cases cover it
    }
  }
  sentences.forEach((s, i) => {
    add(`cell#${i}`, { op: "canonicalCell", text: s });
    add(`cell#${i}~`, { op: "canonicalCell", text: mutate(s, i).replace(/\s+/gu, " ").trim() });
    add(`width#${i}`, { op: "displayWidth", text: s });
  });
  declarations.forEach((text, i) => {
    for (const t of [text, mutate(text, i)]) {
      add(`declaration#${i}`, { op: "canonicalDeclaration", text: t });
      add(`declaration#${i}`, { op: "canonicalSignature", text: t });
      for (const from of new Set(t.match(/[\p{L}_][\p{L}\p{N}_]*/gu) ?? [])) {
        for (const kind of ["declaration", "signature"]) add(`declaration#${i}/${from}`, { op: "renameTypeIn", text: t, kind, from, to: "새이름" });
      }
    }
  });
  const r = prng(42);
  const floats = [0, -0, 1, -1, 0.1, 0.5, 1 / 3, 2 / 3, 1e21, 1e-7, 123456789012345680000, 5e-324, 1.7976931348623157e308, Number.NaN, Infinity, -Infinity, 100, 1e6, 0.000001, 1.5e-6, 3.14159];
  for (let k = 0; k < 400; k++) floats.push((r.next() - 0.5) * 10 ** (r.int(60) - 30), new Float64Array(new BigUint64Array([BigInt(Math.floor(r.next() * 2 ** 32)) * 2n ** 32n + BigInt(Math.floor(r.next() * 2 ** 32))]).buffer)[0] as number);
  floats.forEach((value, i) => {
    add(`float#${i}`, { op: "formatFloat", value, width: 64 });
    add(`float#${i}`, { op: "formatFloat", value: Math.fround(value), width: 32 });
  });
  return cases;
}
