// Differential run: every case through the TypeScript oracle and the OCaml engine
// (`y3-engine serve`), compared as JSON values.
//   npx tsx tests/parity/run.ts [engine-binary] [--only <op>] [--show <n>]
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { join } from "node:path";
import { encode, handle } from "./oracle";
import { compilerCases, editCases, effectCases, ffiCases, gather, goldenFixtures, legacyCases, libraryCases, runCases, semanticsCases, sessionCases, spaceCases, syntaxCases, tamperCases, viewCases, type Case } from "./corpus";

const args = process.argv.slice(2);
const flag = (name: string) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const binary = args[0] && !args[0].startsWith("--") ? args[0] : join(import.meta.dirname, "../../_build/default/engine/bin/y3_engine.exe");
const only = flag("--only");
const show = Number(flag("--show") ?? 5);

const corpus = gather();
const match = flag("--match");
let cases: Case[] = [...syntaxCases(corpus), ...spaceCases(corpus), ...semanticsCases(corpus), ...runCases(corpus), ...ffiCases(), ...effectCases(), ...libraryCases(), ...compilerCases(corpus), ...sessionCases(corpus), ...legacyCases(), ...viewCases(corpus), ...editCases(corpus), ...tamperCases(corpus, (r) => { const a = (handle(r as never) as { result?: { artifact: string; wasm: string } }).result; return a?.artifact ? a : null; })];
if (only) cases = cases.filter((c) => c.request.op === only);
if (match) cases = cases.filter((c) => c.name.includes(match));

const engine = spawn(binary, ["serve"], { stdio: ["pipe", "pipe", "inherit"] });
const answers = createInterface({ input: engine.stdout });
const pending: ((line: string) => void)[] = [];
answers.on("line", (line) => pending.shift()?.(line));
const ask = (request: unknown) => new Promise<string>((resolve) => { pending.push(resolve); engine.stdin.write(`${encode(request)}\n`); });

// --freeze <file>: the corpus and the engine's answers (as digests), for the OCaml suite to
// hold the engine to after the oracle is gone. Written only when every case agrees.
const freeze = flag("--freeze");
const frozen: string[] = [], asked = new Set<string>();
const digest = (answer: string) => createHash("md5").update(answer.replace(/[cpnd]:[a-z0-9]{6}\.\d+/gu, "ID")).digest("hex").slice(0, 12);
const table = new Map<string, number>();
let previous = Buffer.alloc(0);
// A long string is an entry of its own, as what differs from the entry before: mutants of
// one document, and damaged copies of one artifact, follow one another.
const entry = (text: string): { $: number } => {
  const known = table.get(text);
  if (known !== undefined) return { $: known };
  const b = Buffer.from(text), inside = (i: number) => i < b.length && (b[i]! & 0xc0) === 0x80;
  let p = 0, q = 0;
  while (p < b.length && p < previous.length && b[p] === previous[p]) p++;
  while (inside(p)) p--;
  while (q < b.length - p && q < previous.length - p && b[b.length - 1 - q] === previous[previous.length - 1 - q]) q++;
  while (q > 0 && inside(b.length - q)) q--;
  frozen.push(JSON.stringify([p, q, b.subarray(p, b.length - q).toString()]));
  table.set(text, table.size);
  previous = b;
  return { $: table.size - 1 };
};
const compact = (v: unknown): unknown => (typeof v === "string" ? (v.length > 24 ? entry(v) : v) : Array.isArray(v) ? v.map(compact) : typeof v === "object" && v !== null ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, compact(x)])) : v);

const same = (a: unknown, b: unknown): boolean => {
  if (a === b) return true;
  if (typeof a !== "object" || typeof b !== "object" || a === null || b === null) return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  const ka = Object.keys(a), kb = Object.keys(b);
  return ka.length === kb.length && ka.every((k) => k in b && same((a as never)[k], (b as never)[k]));
};

// Documented differences (docs/internals/engine-migration.md): the TOML reader's own
// error text.
const normalize = (v: unknown): unknown => {
  if (Array.isArray(v)) return v.map(normalize);
  if (typeof v !== "object" || v === null) return v;
  const o = Object.fromEntries(Object.entries(v).map(([k, x]) => [k, normalize(x)]));
  // A view's diagnostics: TypeScript's are the errors as "line:column message".
  if ("executions" in o && Array.isArray(o.diagnostics)) o.diagnostics = o.diagnostics.flatMap((d: string | { severity: string; message: string; range: number[] }) => (typeof d === "string" ? [d] : d.severity === "error" ? [`${d.range[0]! + 1}:${d.range[1]! + 1} ${d.message}`] : [])).map((d: string) => (/TOML/u.test(d) ? "TOML" : d));
  // An edit's refusal can name a plane by its id, which is random outside a session.
  if (typeof o.refused === "string") o.refused = o.refused.replace(/[cpnd]:[a-z0-9]+\.\d+/gu, "ID");
  if (o.code === "Y3M001") o.message = "manifest is not valid TOML";
  return o;
};

// The TypeScript loader trusts the shape of an artifact's JSON: a broken one crashes it, or
// runs with nonsense in its trace. The OCaml loader refuses it. Only a refusal for shape
// counts, and only in that direction: accepting what TypeScript refuses is a failure.
const SHAPE = /malformed|not valid UTF-8|missing table|no code|a bad step limit|a bad integer operand|a bad ordering|is not a noun|unknown opcode|unknown body|expected |header and body disagree|call types say|never now/u;
type Answer = { error?: string; result?: { refused?: string; broken?: string } };
const hardened = (want: Answer, got: Answer): string | null => {
  const refused = got.result?.refused;
  if (refused !== undefined && refused !== want.result?.refused && SHAPE.test(refused)) return refused;
  return want.error !== undefined && got.result?.broken !== undefined ? got.result.broken : null;
};

// Where two answers first differ, for the report.
const difference = (a: unknown, b: unknown, path = ""): string => {
  if (typeof a === "object" && typeof b === "object" && a !== null && b !== null) for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) if (!same((a as never)[k], (b as never)[k])) return difference((a as never)[k], (b as never)[k], `${path}.${k}`);
  return `${path}: ${JSON.stringify(a)?.slice(0, 200)} ≠ ${JSON.stringify(b)?.slice(0, 200)}`;
};

const byOp = new Map<string, { total: number; failed: number }>();
const stricter = new Map<string, string>();
const failures: { c: Case; want: string; got: string }[] = [];
const t0 = performance.now();
let tsMs = 0;
for (const c of cases) {
  const s = performance.now();
  const want = encode(handle(c.request as never));
  tsMs += performance.now() - s;
  const got = await ask(c.request);
  const stat = byOp.get(c.request.op) ?? { total: 0, failed: 0 };
  stat.total++;
  const refusal = hardened(JSON.parse(want), JSON.parse(got));
  if (refusal !== null) stricter.set(refusal.replace(/\d+/gu, "N"), c.name);
  else if (!same(normalize(JSON.parse(want)), normalize(JSON.parse(got)))) {
    stat.failed++;
    failures.push({ c, want, got });
  }
  byOp.set(c.request.op, stat);
  if (freeze) {
    const line = JSON.stringify([digest(got), compact(JSON.parse(encode(c.request)))]);
    if (!asked.has(line)) frozen.push(line);
    asked.add(line);
  }
}
// The conformance fixtures, checked against their golden files.
let golden = 0;
const wrong: string[] = [];
for (const { fixture, request, trace, ir } of only ? [] : goldenFixtures()) {
  const { result: r } = JSON.parse(await ask(request));
  golden++;
  const errors = r.diagnostics.filter((d: { severity: string }) => d.severity === "error").map((d: { code: string }) => d.code);
  const right = fixture.status === "REJECTED"
    ? r.result === null && same(errors, fixture.codes)
    : r.result !== null && r.result.outcome.status === fixture.status && same(r.result.output, fixture.output) && r.result.outcome.steps === fixture.steps && (trace === null || r.trace === trace);
  const built = ir === null ? null : JSON.parse(await ask({ ...request, op: "compileArtifact" })).result.ir;
  if (!right || built !== ir) wrong.push(fixture.path);
}
engine.stdin.end();
for (const f of failures.slice(0, show)) {
  console.log(`\n✗ ${f.c.name}\n  request: ${encode(f.c.request).slice(0, 400)}\n  ts:    ${f.want.slice(0, 1200)}\n  ocaml: ${f.got.slice(0, 1200)}\n  first: ${difference(normalize(JSON.parse(f.want)), normalize(JSON.parse(f.got)))}`);
}
console.log("");
for (const [op, s] of byOp) console.log(`${s.failed === 0 ? "ok  " : "FAIL"} ${op.padEnd(22)} ${String(s.total - s.failed).padStart(6)}/${s.total}`);
if (stricter.size > 0) console.log(`${stricter.size} kinds of malformed artifact that TypeScript crashes on or runs are refused here`);
if (args.includes("--stricter")) for (const [m, name] of stricter) console.log(`  ${m}  (${name})`);
console.log(`${cases.length} cases, ${failures.length} differ · ${Math.round(performance.now() - t0)} ms (oracle ${Math.round(tsMs)} ms)`);
if (golden > 0) console.log(`${golden} conformance fixtures against their golden files, ${wrong.length} wrong${wrong.map((p) => `\n  ${p}`).join("")}`);
if (freeze && failures.length + wrong.length === 0) writeFileSync(freeze, `${frozen.join("\n")}\n`);
process.exit(failures.length + wrong.length === 0 ? 0 : 1);
