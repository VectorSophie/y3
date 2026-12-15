// Differential run: every case through the TypeScript oracle and the OCaml engine
// (`y3-engine serve`), compared as JSON values.
//   npx tsx tests/parity/run.ts [engine-binary] [--only <op>] [--show <n>]
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { join } from "node:path";
import { encode, handle } from "./oracle";
import { effectCases, ffiCases, gather, goldenFixtures, libraryCases, runCases, semanticsCases, spaceCases, syntaxCases, type Case } from "./corpus";

const args = process.argv.slice(2);
const flag = (name: string) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const binary = args[0] && !args[0].startsWith("--") ? args[0] : join(import.meta.dirname, "../../engine/_build/default/bin/y3_engine.exe");
const only = flag("--only");
const show = Number(flag("--show") ?? 5);

const corpus = gather();
let cases: Case[] = [...syntaxCases(corpus), ...spaceCases(corpus), ...semanticsCases(corpus), ...runCases(corpus), ...ffiCases(), ...effectCases(), ...libraryCases()];
if (only) cases = cases.filter((c) => c.request.op === only);

const engine = spawn(binary, ["serve"], { stdio: ["pipe", "pipe", "inherit"] });
const answers = createInterface({ input: engine.stdout });
const pending: ((line: string) => void)[] = [];
answers.on("line", (line) => pending.shift()?.(line));
const ask = (request: unknown) => new Promise<string>((resolve) => { pending.push(resolve); engine.stdin.write(`${encode(request)}\n`); });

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
  if (o.code === "Y3M001") o.message = "manifest is not valid TOML";
  return o;
};

const byOp = new Map<string, { total: number; failed: number }>();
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
  if (!same(normalize(JSON.parse(want)), normalize(JSON.parse(got)))) {
    stat.failed++;
    failures.push({ c, want, got });
  }
  byOp.set(c.request.op, stat);
}
// The conformance fixtures, checked against their golden files.
let golden = 0;
const wrong: string[] = [];
for (const { fixture, request, trace } of only ? [] : goldenFixtures()) {
  const { result: r } = JSON.parse(await ask(request));
  golden++;
  const errors = r.diagnostics.filter((d: { severity: string }) => d.severity === "error").map((d: { code: string }) => d.code);
  const right = fixture.status === "REJECTED"
    ? r.result === null && same(errors, fixture.codes)
    : r.result !== null && r.result.outcome.status === fixture.status && same(r.result.output, fixture.output) && r.result.outcome.steps === fixture.steps && (trace === null || r.trace === trace);
  if (!right) wrong.push(fixture.path);
}
engine.stdin.end();
for (const f of failures.slice(0, show)) {
  console.log(`\n✗ ${f.c.name}\n  request: ${encode(f.c.request).slice(0, 400)}\n  ts:    ${f.want.slice(0, 1200)}\n  ocaml: ${f.got.slice(0, 1200)}`);
}
console.log("");
for (const [op, s] of byOp) console.log(`${s.failed === 0 ? "ok  " : "FAIL"} ${op.padEnd(22)} ${String(s.total - s.failed).padStart(6)}/${s.total}`);
console.log(`${cases.length} cases, ${failures.length} differ · ${Math.round(performance.now() - t0)} ms (oracle ${Math.round(tsMs)} ms)`);
if (golden > 0) console.log(`${golden} conformance fixtures against their golden files, ${wrong.length} wrong${wrong.map((p) => `\n  ${p}`).join("")}`);
process.exit(failures.length + wrong.length === 0 ? 0 : 1);
