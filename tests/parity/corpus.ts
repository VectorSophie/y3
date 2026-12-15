// Requests for the differential run, from everything the repository already has:
// every .y3 file, every string literal in the test suite, generated programs, and seeded
// mutations of all of them (malformed input).
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { prng, randomCallee, randomGrid, renderProgram, ORIENTATIONS } from "../program-generator";
import { parseDocument } from "../../src/language/document-parser";
import { unpackDocument } from "../../src/container/pack";
import { ProgramModel, type Command } from "../../src/editor";
import { handle, sessionStep } from "./oracle";
import { CALLABLES } from "../../src/ir/callables";
import { formatType, type Type } from "../../src/types/types";
import { encodeModule, I } from "../../src/v2";
import { BAD_ALLOC, BUFFERS, COUNTING, IMPORTS, MATH, SAME } from "../ffi-libraries";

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

// The conformance fixtures against their committed expectations, not the oracle: these hold
// after the TypeScript engine is gone.
type Fixture = { path: string; status: string; output: string[]; steps: number; trace?: string; ir?: string; codes?: string[] };
export function goldenFixtures(): { fixture: Fixture; request: Case["request"]; trace: string | null; ir: string | null }[] {
  const read = (p: string) => readFileSync(join(root, p), "utf8");
  const { fixtures } = JSON.parse(read("tests/conformance/expected.json")) as { fixtures: Fixture[] };
  return fixtures.map((fixture) => {
    const source = read(fixture.path);
    return { fixture, request: { op: "runSource", source, path: fixture.path, ...neighbours(fixture.path, source) }, trace: fixture.trace ? read(fixture.trace).replace(/\r\n/gu, "\n") : null, ir: fixture.ir ? read(fixture.ir).replace(/\r\n/gu, "\n") : null };
  });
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

// A library that traps in each way foreign code can: the words are part of the FAULT.
const trapping = (name: string, body: readonly number[]) => ({ export: name, type: { params: ["i32" as const], results: ["i32" as const] }, body });
const f32 = (...bits: number[]) => [0x43, ...bits];
const TRAPS = encodeModule({
  functions: [
    trapping("div", [...I.i32(1), ...I.localGet(0), 0x6d]),
    trapping("rem", [...I.i32(1), ...I.localGet(0), 0x6f]),
    trapping("overflow", [...I.i32(-2147483648), ...I.localGet(0), 0x6d]),
    trapping("nan", [...f32(0, 0, 0xc0, 0x7f), 0xa8]),
    trapping("big", [...f32(0, 0, 0x80, 0x7f), 0xa8]),
    trapping("recurse", [...I.localGet(0), ...I.call(5)]),
  ],
});
const TRAP_DECLS = ["div", "rem", "overflow", "nan", "big", "recurse"].map((name) => `외부 덫 ${name} (n: i32) → i32 = ${name}`);

// Foreign calls: every program and declaration of tests/ffi.test.ts, and the traps.
export function ffiCases(): Case[] {
  const test = readFileSync(join(root, "tests", "ffi.test.ts"), "utf8");
  const strings = (text: string) => JSON.parse(text.replace(/'([^'\n]*)'/gu, (_, x) => JSON.stringify(x))) as string[];
  const decls = strings((test.match(/const DECLS = (\[[\s\S]*?\n\]);/u)?.[1] ?? "[]").replace(/,\n\]$/u, "]"));
  const hex = (b: Uint8Array) => Buffer.from(b).toString("hex");
  const libraries = { "math.wasm": hex(MATH), "buf.wasm": hex(BUFFERS), "imports.wasm": hex(IMPORTS), "bad.wasm": hex(BAD_ALLOC), "same.wasm": hex(SAME), "counting.wasm": hex(COUNTING), "traps.wasm": hex(TRAPS) };
  const table = '"씨" = "math.wasm"\n"버" = "buf.wasm"\n"같" = "same.wasm"\n"임" = "imports.wasm"\n"나쁜" = "bad.wasm"\n"수" = "counting.wasm"\n"덫" = "traps.wasm"';
  const used = (ds: string[]) => table.split("\n").filter((l) => ds.some((d) => d.startsWith(`외부 ${l.slice(1, l.indexOf('"', 1))} `))).join("\n");
  const source = (cells: string[], ds: string[]) => `+++\n[foreign]\n${used(ds)}\n+++\n⟦\n${cells.map((c) => `[${c}]`).join("\n")}\n⟧\n\n※\n\n${ds.join("\n")}\n`;
  const programs: [string[], string[]][] = [...test.matchAll(/\b(?:run|out|fault|errors|ok|compile)\((\[(?:"[^"\n]*"|'[^'\n]*'|, )+\])/gu)].map((m) => {
    const cells = strings(m[1] as string);
    return [cells.includes("끝이다.") ? cells : [...cells, "끝이다."], decls];
  });
  for (const m of test.matchAll(/\bone\("([^"]+)"/gu)) programs.push([["끝이다."], [m[1] as string]]);
  programs.push([['n은 나쁜 세기: "가나다"', "끝이다."], ["외부 나쁜 세기 (s: Text) → u32 = count"]]);
  const counting = ["외부 수 덫채우기 (버퍼: 출력 [u8; 4]) → [u8; 4] = fill_trap", "외부 수 채우기 (버퍼: 출력 [u8; 4]) → [u8; 4] = fill_ok", "외부 수 남은 () → i32 = outstanding"];
  programs.push([["b는 수 채우기:", "n은 수 남은:", "n을 말한다.", "끝이다."], counting], [["b는 수 덫채우기:", "끝이다."], counting]);
  for (const [name, n] of [["div", 0], ["rem", 0], ["overflow", -1], ["nan", 0], ["big", 0], ["recurse", 1], ["div", 1]] as const) programs.push([[`x는 덫 ${name}: ${n}i32`, "x를 말한다.", "끝이다."], TRAP_DECLS]);
  const cases: Case[] = [];
  programs.forEach(([cells, ds], i) => {
    const request = { op: "runSource", source: source(cells, ds), libraries };
    cases.push({ name: `ffi#${i}`, request });
    cases.push({ name: `ffi#${i}:denied`, request: { ...request, deny: ["ffi"] } });
    for (const replay of ["same", "drop:0", "drop:1", "forge:0", "forge:1"]) cases.push({ name: `ffi#${i}:replay ${replay}`, request: { ...request, replay } });
  });
  return cases;
}

// Every effect of the standard library, with a filesystem, clocks and input, then replayed.
export function effectCases(): Case[] {
  const programs = [
    ["r은 파일 읽기: \"a.txt\"", "r을 말한다.", "q는 파일 읽기: \"없다\"", "q를 말한다.", "끝이다."],
    ["r은 파일 쓰기: \"b.txt\", \"하나\"", "s는 파일 읽기: \"b.txt\"", "s를 말한다.", "e는 파일 존재: \"b.txt\"", "e를 말한다.", "i는 파일 정보: \"b.txt\"", "i를 말한다.", "끝이다."],
    ["r은 파일 만들기: \"c.txt\"", "f는 결과 꺼내기: r", "w는 파일 덧쓰기: f, \"둘\"", "w를 말한다.", "t는 파일 내용: f", "t를 말한다.", "c는 파일 닫기: f", "d는 파일 닫기: f", "d를 말한다.", "끝이다."],
    ["r은 파일 열기: \"a.txt\"", "r을 말한다.", "q는 파일 열기: \"없다\"", "q를 말한다.", "끝이다."],
    ["t는 시계 지금:", "t를 말한다.", "m은 시계 단조:", "n은 시계 단조:", "m을 말한다.", "n을 말한다.", "끝이다."],
    ["a는 표준 줄읽기:", "a를 말한다.", "b는 표준 낱말읽기:", "b를 말한다.", "c는 표준 낱말읽기:", "c를 말한다.", "d는 표준 줄읽기:", "d를 말한다.", "e는 표준 줄읽기:", "e를 말한다.", "끝이다."],
    ["x는 미정이다.", "x를 말한다.", "t는 시계 지금:", "x는 5였다.", "끝이다."],
  ];
  const cases: Case[] = [];
  programs.forEach((cells, i) => {
    const request = { op: "runSource", source: `⟦\n${cells.map((c) => `[${c}]`).join("\n")}\n⟧\n`, stdin: "첫 줄\n둘 셋\n넷", now: "1765843200123", files: { "a.txt": "가나다\n라" } };
    cases.push({ name: `effects#${i}`, request });
    for (const c of ["stdin", "filesystem", "clock"]) cases.push({ name: `effects#${i}:no ${c}`, request: { ...request, deny: [c] } });
    for (const replay of ["same", "drop:0", "drop:1", "forge:0", "forge:1", "forge:2"]) cases.push({ name: `effects#${i}:replay ${replay}`, request: { ...request, replay } });
  });
  return cases;
}

// Every pure function of the standard library, called from its own signature with arguments
// at the edges of each type. One call to a program, so one fault hides nothing.
const TEXTS = ['""', '"가나다"', '"a,b,,c"', '","', '"👨‍👩‍👧‍👦e\u0301각🇰🇷"', '"나"', '" 12 "'];
const NUMERALS = ["12", "-12", "+12", "", "-", "+", "1_000", "１２", "9223372036854775807", "9223372036854775808", "-9223372036854775809", "00012", "1.5", ".5", "5.", "1e400", "1e-400", "-0", "0x10", "NaN", "Inf", "+Inf", "-Inf", "nan", "1e", "4.9e-324", "0.1", "1.7976931348623157e308"].map((x) => `"${x}"`);
const INTEGERS: Record<string, string[]> = {
  i64: ["0i64", "1i64", "-1i64", "2i64", "9223372036854775807i64", "-9223372036854775808i64"],
  u8: ["0u8", "7u8", "255u8"],
  i8: ["-128i8", "127i8", "3i8"],
  u32: ["0u32", "65u32", "55296u32", "57343u32", "57344u32", "1114111u32", "1114112u32"],
  u128: ["340282366920938463463374607431768211455u128", "2u128"],
  bigint: ["123456789012345678901234567890bigint", "-9007199254740993bigint", "0bigint"],
};
const FLOATS: Record<string, string[]> = {
  f64: ["0.0", "-0.0", "0.5", "-0.5", "1.5", "2.5", "-2.5", "0.49999999999999994", "4503599627370497.5", "1e300", "-7.0", "nan", "inf"],
  f32: ["0.1f32", "-2.5f32", "16777217.0f32", "3.4e38f32"],
};
// Values with no literal, or too long to write in place, are nouns defined first.
const SETUP: Record<string, string> = {
  nan: "nan은 0.0 나누기 0.0이다.", inf: "inf는 1.0 나누기 0.0이다.",
  빈목록: "빈목록은 목록 새:", 목록하나: "목록하나는 목록 만들기: 3i64, 1i64, 2i64", 글목록: '글목록은 목록 만들기: "가", "", "나"', 문자목록: "문자목록은 목록 만들기: '가', 'x', '😀'",
  사전하나: '사전영은 사전 새:\n사전일은 사전 넣기: 사전영, "가", 1i64\n사전이는 사전 넣기: 사전일, "나", 2i64\n사전하나는 사전 넣기: 사전이, "가", 3i64',
  집합하나: '집합영은 집합 새:\n집합일은 집합 넣기: 집합영, "가"\n집합하나는 집합 넣기: 집합일, "나"',
  있음: "있음은 Some: 3i64", 없음: "있다는 Some: 3i64\n목은 목록 만들기: 1i64\n없음은 목록 가져오기: 목, 9i64", 성공: '성공은 글 정수로: "12"', 실패: '실패는 글 정수로: "열둘"',
};
export function libraryCases(): Case[] {
  const cases: Case[] = [];
  for (const f of CALLABLES) {
    if (f.kind !== "pure") continue;
    const numeric = f.signature.params.some((p) => p.kind === "param") && /^(수학|변환)$/u.test(f.namespace);
    const pool = (t: Type, numbers: string[]): string[] => {
      const name = formatType(t);
      if (name === "Text") return /정수로|실수로/u.test(f.name) ? NUMERALS : f.id === "std.io.format" ? ['"{} {}"', '"{{}}"', '"{"', '"{}"', '"}"'] : f.id === "std.fs.join" ? ['""', '"a"', '"a/"', '"a//"', '"/"', '"/b"', '"../c"'] : TEXTS;
      if (name === "i64") return INTEGERS.i64!;
      if (name === "u32") return INTEGERS.u32!;
      if (name.startsWith("List<")) return name === "List<Text>" ? ["글목록"] : name === "List<Rune>" ? ["문자목록"] : ["목록하나"];
      if (name.startsWith("Map<")) return ["사전하나"];
      if (name.startsWith("Set<")) return ["집합하나"];
      if (name.startsWith("Option<")) return ["있음", "없음"];
      if (name.startsWith("Result<")) return ["성공", "실패"];
      if (numeric) return numbers;
      return /사전|집합/u.test(f.namespace) ? ['"가"', '"다"'] : f.id === "std.text.show" ? ["3i64", "nan", "'가'", '"글"', "참", "목록하나", "사전하나", "집합하나", "실패"] : ["7i64", "0i64"];
    };
    const groups = numeric ? [...Object.values(INTEGERS), ...Object.values(FLOATS)] : [[]];
    let k = 0;
    for (const numbers of groups) {
      let argLists: string[][] = [[]];
      for (const p of f.signature.params) argLists = argLists.flatMap((a) => pool(p, numbers).map((x) => [...a, x]));
      if (f.signature.rest) argLists = argLists.flatMap((a) => [a, [...a, "7i64"], [...a, "7i64", "1i64"]]);
      if (f.id === "std.collections.map.insert") argLists = argLists.map((a) => [a[0]!, a[1]!, "9i64"]);
      const step = Math.max(1, Math.floor(argLists.length / 60)); // at most about 60 for each numeric type
      for (const args of argLists.filter((_, i) => i % step === 0)) {
        const setup = args.flatMap((a) => (SETUP[a] ? SETUP[a].split("\n") : []));
        const call = `값은 ${f.namespace} ${f.name}:${args.length ? ` ${args.join(", ")}` : ""}`;
        const cells = [...setup, call, "값을 말한다.", "끝이다."];
        cases.push({ name: `${f.id}#${k++}`, request: { op: "runSource", source: `⟦\n${cells.map((c) => `[${c}]`).join("\n")}\n⟧\n` } });
      }
    }
  }
  return cases;
}

// Every stage of a build, then the same programs on the VM and the WebAssembly backend.
export function compilerCases(corpus: Corpus): Case[] {
  const cases: Case[] = [];
  for (const c of runCases(corpus)) {
    if (/~\d$/u.test(c.name)) continue; // mostly unparsable: runSource covers them
    cases.push({ name: `${c.name}:build`, request: { ...c.request, op: "compileArtifact" } });
    cases.push({ name: `${c.name}:vm`, request: { ...c.request, engine: "vm" } });
    if (!/~type[1-7]$/u.test(c.name)) cases.push({ name: `${c.name}:wasm`, request: { ...c.request, engine: "wasm", maxSteps: 300 } });
  }
  for (const c of [...ffiCases(), ...effectCases()]) for (const engine of ["vm", "wasm"]) cases.push({ name: `${c.name}:${engine}`, request: { ...c.request, engine } });
  for (const c of libraryCases()) cases.push({ name: `${c.name}:vm`, request: { ...c.request, engine: "vm" } });
  return cases;
}

// One random change somewhere in a JSON document.
function tamper(json: unknown, r: ReturnType<typeof prng>): unknown {
  const copy = JSON.parse(JSON.stringify(json));
  const spots: { parent: Record<string, unknown>; key: string }[] = [];
  const walk = (v: unknown) => {
    if (typeof v !== "object" || v === null) return;
    for (const key of Object.keys(v)) {
      spots.push({ parent: v as Record<string, unknown>, key });
      walk((v as Record<string, unknown>)[key]);
    }
  };
  walk(copy);
  // Tables differ in size by orders of magnitude, so a table is chosen first, then a spot.
  const table = r.pick(Object.keys(copy));
  const inside = spots.filter((s) => s.parent !== copy).filter((s) => { let found = false; const look = (v: unknown): void => { if (v === s.parent) found = true; else if (typeof v === "object" && v !== null && !found) Object.values(v).forEach(look); }; look(copy[table]); return found; });
  const { parent, key } = inside.length > 0 && r.int(8) > 0 ? r.pick(inside) : { parent: copy, key: table };
  const old = parent[key];
  const change = r.int(7);
  if (change === 0 && Array.isArray(parent)) parent.splice(Number(key), 1);
  else if (change === 0) delete parent[key];
  else if (change === 1 && Array.isArray(parent)) parent.splice(Number(key), 0, old);
  else if (change <= 3 && typeof old === "number") parent[key] = old + r.pick([-1, 1, 2, -1000, 1000000]);
  else if (change <= 3 && typeof old === "string") parent[key] = r.pick(["", "main", "i64", "Text", "bigint", "end", "start", "now", "lt", "node", "void", "halt", "return", "call", "std.io.println", "std.math.abs", `${old}x`]);
  else if (change <= 3 && typeof old === "boolean") parent[key] = !old;
  else { const other = r.pick(inside.length > 0 ? inside : spots); parent[key] = change === 4 ? r.pick([null, 0, -1, 1.5, "x", true, [], {}]) : JSON.parse(JSON.stringify(other.parent[other.key] ?? null)); }
  return copy;
}

// Artifacts nobody's compiler wrote: each must be refused, or run, exactly alike.
export function tamperCases(corpus: Corpus, artifact: (request: Case["request"]) => { artifact: string; wasm: string } | null): Case[] {
  const cases: Case[] = [];
  const sources = [...corpus.docs.filter((d) => !d.name.startsWith("generated#") || /[05]$/u.test(d.name)).map((d) => ({ name: d.name, op: "compileArtifact", source: d.source, path: d.name, ...neighbours(d.name, d.source) })), ...ffiCases().filter((c) => /^ffi#(0|10|12|14)$/u.test(c.name)).map((c) => ({ ...c.request, name: c.name, op: "compileArtifact" }))];
  sources.forEach(({ name, ...request }, i) => {
    const built = artifact(request as Case["request"]);
    if (!built) return;
    const around = "libraries" in request ? { libraries: request.libraries } : {};
    const [header, body] = built.artifact.split("\n") as [string, string];
    const module = JSON.parse(body);
    for (let k = 0; k < 14; k++) cases.push({ name: `${name}:tamper ${k}`, request: { op: "runArtifact", maxSteps: 200, artifact: `${header}\n${JSON.stringify(tamper(module, prng(i * 1009 + k)))}\n`, ...around } });
    // Damaged text: one place in the body, with what a reader laxer than JSON would take.
    const damage = prng(i * 31 + 7);
    for (let k = 0; k < 6; k++) {
      const at = damage.int(body.length), cut = damage.int(2);
      const put = damage.pick(["/* */", "//", "NaN", "-Infinity", "0", "00", "+", ".", "e", "'", '"', "\\", "\\x41", "\\u12", "\t", "\n", "\u0001", ",", ":", "{", "]", " ", "a", "\u00a0", "\ufeff"]);
      cases.push({ name: `${name}:damage ${k}`, request: { op: "runArtifact", maxSteps: 200, artifact: `${header}\n${body.slice(0, at)}${put}${body.slice(at + cut)}\n`, ...around } });
    }
    if (i % 6 !== 0) return;
    for (const text of ["", header, `${header}\n`, `Y3BC 3\n${body}`, `Y3BC x\n${body}`, `${header}\n${body.slice(0, -2)}`, `${header}\nnull`, built.artifact]) cases.push({ name: `${name}:text`, request: { op: "runArtifact", maxSteps: 200, artifact: text, ...around } });
    const r = prng(i);
    for (let k = 0; k < 4; k++) {
      const at = 2 * r.int(built.wasm.length / 2);
      cases.push({ name: `${name}:wasm ${k}`, request: { op: "runArtifact", maxSteps: 200, wasm: k === 0 ? built.wasm : `${built.wasm.slice(0, at)}${r.int(256).toString(16).padStart(2, "0")}${built.wasm.slice(at + 2)}`, ...around } });
    }
  });
  return cases;
}

// Editing sessions: random steps on real documents. The steps are chosen against a live
// TypeScript model, so that they name real cells and planes; both engines then replay them.
const EDIT_SENTENCES = ["x는 1이다.", "x에 2를 더한다.", "x를 말한다.", "y는 x이다.", "끝이다.", "앞으로 간다.", "동쪽을 본다.", "z는 미정이다.", "z는 3이었다.", "x가 3이면 끝이다.", '"a]b"를 말한다.', "말이 안 된다", "", "x를 말한다.\ny를 말한다.", " x를   말한다. "];
const NAMES = ["층", "새층", "바닥", "y", "새이름", "값", "Some", "끝", "a b", "1x", "물", "x"];

type Session = { model: ProgramModel; steps: Record<string, unknown>[] };
function randomStep(r: ReturnType<typeof prng>, m: ProgramModel, sources: string[], asking: boolean): Record<string, unknown> {
  const document = r.pick(m.documents());
  const doc = m.getDocument(document);
  const lines = doc.text.split("\n");
  const at = () => { const line = 1 + r.int(lines.length); return { line, column: 1 + r.int((lines[line - 1] as string).length + 1) }; };
  // A word of the document, so that queries and renames usually find something.
  const word = () => { const words = [...doc.text.matchAll(/[\p{L}\p{N}_]+/gu)]; if (words.length === 0) return at(); const w = r.pick(words); const before = doc.text.slice(0, (w.index ?? 0) + r.int(w[0].length)); return { line: before.split("\n").length, column: before.length - before.lastIndexOf("\n") }; };
  const kind = asking ? r.int(6) : r.int(20);
  if (kind < 4) return { do: "query", document, ...(r.int(5) === 0 ? at() : word()) };
  if (kind < 6) return { do: "rename", document, ...word(), to: r.pick(NAMES) };
  if (kind === 6) return { do: r.int(3) === 0 ? "redo" : "undo" };
  if (kind === 7) return { do: "redo" };
  if (kind === 8) return { do: "run", document };
  if (kind === 9) return { do: "nodes", document };
  if (kind === 10) return { do: "format", document, projection: r.pick(["flat", "perspective", "strong"]) };
  if (kind < 14) {
    // A raw text edit: lines swapped, dropped, doubled, or characters changed.
    const next = [...lines];
    const [a, b] = [r.int(next.length), r.int(next.length)];
    const how = r.int(5);
    if (how === 0) [next[a], next[b]] = [next[b] as string, next[a] as string];
    else if (how === 1) next.splice(a, 1);
    else if (how === 2) next.splice(a, 0, next[b] as string);
    else if (how === 3) return { do: r.int(3) === 0 ? "reopen" : "setText", document, text: mutate(doc.text, r.int(1e6)) };
    else return { do: "setText", document, text: r.pick(sources) };
    return { do: r.int(4) === 0 ? "reopen" : "setText", document, text: next.join("\n") };
  }
  const planes = doc.planes;
  const cells = planes.flatMap((p) => m.getPlane(p).cells.flat());
  if (cells.length === 0) return { do: "undo" };
  const [cell, other, plane] = [r.pick(cells), r.pick(cells), r.pick(planes)];
  const v = m.getPlane(plane);
  const c = m.getCell(cell);
  const home = m.getPlane(c.plane);
  const z = r.int(doc.floors.length + 2) - (r.int(8) === 0 ? 1 : 0);
  const named = doc.floors.findIndex((p) => p !== null && m.getPlane(p).name !== null);
  const declaration = /"node":"(n:[^"]*)","name":/u.exec(m.sidecar(document).split('"declarations":')[1] ?? "")?.[1] ?? "n:none";
  const options: Command[][] = [
    [{ kind: "EditSentence", cell, sentence: r.pick(EDIT_SENTENCES) }], [{ kind: "MakeBlank", cell }], [{ kind: "SwapCells", a: cell, b: other }], [{ kind: "InsertRow", plane, y: r.int(v.height + 2) }],
    [{ kind: "DeleteRow", plane, y: r.int(v.height + 1) }], [{ kind: "InsertColumn", plane, x: r.int(v.width + 2) }], [{ kind: "DeleteColumn", plane, x: r.int(v.width + 1) }],
    [{ kind: "InsertColumn", plane: c.plane, x: home.width }, { kind: "DeleteCell", cell: home.cells[0]![0]! }, { kind: "MoveCell", cell: home.cells[home.height - 1]![home.width - 1]!, plane: c.plane, x: 0, y: 0 }, { kind: "InsertCell", plane: c.plane, x: home.width - 1, y: home.height - 1, sentence: r.pick([null, "x를 말한다."]) }],
    [{ kind: "InsertPlane", document, z, width: r.int(3), height: 1 + r.int(2) }], [{ kind: "MoveLayer", document, from: r.int(doc.floors.length + 1), to: z }], [{ kind: "RenamePlane", plane, name: r.pick(NAMES) }],
    [{ kind: "ExtractNamedPlane", document, z, name: r.pick(NAMES) }], [{ kind: "InlineNamedPlane", document, z: named >= 0 && r.int(4) > 0 ? named : z }], [{ kind: "DeleteCell", cell }], [{ kind: "MakeVoid", cell }], [{ kind: "DeletePlane", plane }],
    [{ kind: "MovePlane", plane, z }], [{ kind: "CopyCell", cell, plane, x: v.width - r.int(2), y: r.int(v.height + 1) }], [{ kind: "EditSignature", plane, signature: r.pick(["(수: i64)  → i64", "()", "수", "(수: Text) → Text"]) }],
    [{ kind: "EditDeclaration", node: declaration as never, text: r.pick(["자료 점 = { 가로: i64 }", "자료 새것 = 하나 | 둘(i64)", "외부 씨 더하기 (a: i32) → i32 = add", "x"]) }],
    [{ kind: "MakeBlank", cell }, { kind: "MakeVoid", cell }, { kind: "InsertCell", plane: c.plane, x: c.x, y: c.y, sentence: r.pick(EDIT_SENTENCES) }],
    [{ kind: "ExtractNamedPlane", document, z: r.int(doc.floors.length), name: "꺼낸층" }, { kind: "InlineNamedPlane", document, z: r.int(doc.floors.length) }], [{ kind: "ExtractNamedPlane", document, z: 0, name: "바닥층" }],
    [{ kind: "DeleteCell", cell: "c:nowhere" as never }], [{ kind: "SwapCells", a: cell, b: "c:nowhere" as never }],
  ];
  return { do: "apply", commands: r.pick(options) };
}

export function sessionCases({ docs }: Corpus): Case[] {
  const small = docs.filter((d) => d.source.length < 1600 && (handle({ op: "compileSource", source: d.source }) as { result: { program: unknown } }).result.program !== null);
  const sources = small.slice(0, 60).map((d) => d.source);
  const library = '+++\nname = "기하"\n+++\n\n※\n\n자료 점 = { 가로: i64, 세로: i64 }\n\n:넓이: (가로: i64, 세로: i64) → i64 ⟦\n[r은 가로이다.]\n[r에 세로를 곱한다.]\n[r을 돌려준다.]\n⟧\n';
  const importer = '+++\n[imports]\n"기" = "lib/geo.y3"\n+++\n⟦\n[a는 기 넓이: 3, 4]\n[p는 기 점: 1, 2]\n[a를 말한다.]\n[끝이다.]\n⟧\n';
  return [...small, ...small, ...small].flatMap((d, i) => {
    const r = prng(i * 31 + 7);
    const session: Session = { model: new ProgramModel({ nonce: "t" }), steps: [] };
    const take = (step: Record<string, unknown>) => {
      session.steps.push(step);
      try { sessionStep(session.model, step as never); } catch { /* a refusal is an answer too */ }
    };
    if (i % 5 === 0) { take({ do: "open", text: library, path: "lib/geo.y3" }); take({ do: "open", text: importer, path: "main.y3" }); }
    else take({ do: "open", text: d.source, path: d.name });
    const n = 10 + r.int(8);
    for (let k = 0; k < n && session.model.documents().length > 0; k++) {
      let step: Record<string, unknown>;
      try { step = randomStep(r, session.model, sources, k < 4); } catch { break; }
      take(step);
    }
    return [{ name: `session ${i} ${d.name}`, request: { op: "session", nonce: "t", steps: session.steps } }, { name: `doc ${d.name}`, request: { op: "documentModule", source: d.source } }];
  });
}

// Programs of the first language: the examples, its tests' programs, random ones, mutations.
export function legacyCases(): Case[] {
  const directions = ["위로", "아래로", "왼쪽으로", "오른쪽으로", "앞으로", "뒤로"];
  const lines = ["값은 0이다", "값은 1이다", "값은 7이다", "값은 9007199254740993이다", "입력은 값이다", "값을 더한다", "값을 뺀다", "값을 버린다", "값을 곱한다", "값을 나눈다", "값의 나머지를 구한다", "방향을 오른쪽으로 회전한다", "방향을  왼쪽으로 회전한다", "방향을 위로 회전한다", "방향을 아래로 회전한다", "이동은 (0,1,0)로", "이동은 (-1,0,0)로", "칸을 오른쪽으로 이동한다", "칸을 왼쪽으로 이동한다", "칸 값을 하나 늘린다", "칸 값을 하나 줄인다", "칸 값을 가져온다", "칸 값으로 넣는다", '출력은 "가"이다', '출력은 "😀"이다', "출력은 값이다", "@use two", "@use three", "@lane 1", "@lane 0", "@layer 1", "@layer 0 [a-b]", "@layer x", "@topology wrap", "@topology halt", "@topology x", "@repeat 3=값은 {i}이다", "@repeat 0=값은 1이다", "@macro two =  값은 2이다", "@macro 1x=값은 1이다", "", "값은 하나이다", "조건이면 하늘로"];
  const sources = [...files(join(root, "examples/legacy"), /\.y3$/u).map((p) => readFileSync(p, "utf8")), ...files(join(root, "tests/legacy"), /\.ts$/u).flatMap((p) => literals(readFileSync(p, "utf8"))).filter((x) => x.includes("@layer"))];
  for (let seed = 1; seed <= 1200; seed++) {
    const r = prng(seed);
    const line = () => (r.int(4) === 0 ? `${r.pick(["조건이면", "아니다", "값이 크면", "값이 같으면", "칸 값이 0이면"])} ${r.pick(directions)}` : r.int(3) > 0 ? lines[r.int(10)]! : r.pick(lines));
    sources.push(["@macro two=값은 2이다", r.int(3) === 0 ? "@topology wrap" : "", "@layer 0", ...Array.from({ length: 2 + r.int(14) }, line)].join(r.int(9) === 0 ? "\r\n" : "\n"));
  }
  return sources.flatMap((source, i) => [source, mutate(source, i), mutate(source, i + 5000)].map((text, m) => ({ name: `legacy#${i}~${m}`, request: { op: "runLegacy", source: text, input: [3, -4, 5], maxSteps: 60 } })));
}

// What the native scene draws: every document, its retyped forms, and the library calls.
export function viewCases(corpus: Corpus): Case[] {
  return [...runCases(corpus).filter((c) => !/~\d$/u.test(c.name)), ...libraryCases()].map((c) => ({ name: `${c.name}:view`, request: { op: "view", source: c.request.source, path: c.name.includes("#") ? "main.y3" : (c.request.path as string | undefined) ?? "main.y3" } }));
}

// Edits made in space: every kind, in and around the planes of every document.
export function editCases({ docs }: Corpus): Case[] {
  return docs.filter((d) => parseDocument(d.source).ok).flatMap((d, i) => {
    const r = prng(i * 17 + 3), ast = parseDocument(d.source).ast!;
    const planes = [...ast.volume.map((s, z) => ({ key: `z${z}`, plane: s.plane })), ...(ast.appendix?.definitions ?? []).map((x) => ({ key: `f:${x.name}`, plane: x.plane as typeof x.plane | (typeof ast.volume)[number]["plane"] }))];
    const where = () => {
      const p = planes.length ? r.pick(planes) : { key: "z0", plane: null };
      const rows = p.plane?.kind === "inline" ? p.plane.rows : [];
      return { plane: r.int(20) === 0 ? r.pick(["z9", "f:없음", "z-1"]) : p.key, x: r.int((rows[0]?.cells.length ?? 1) + 2) - (r.int(12) === 0 ? 1 : 0), y: r.int(rows.length + 2) };
    };
    const sentence = () => r.pick(EDIT_SENTENCES);
    const actions = [{ kind: "move", from: where(), to: where() }, { kind: "move", from: where(), to: where(), swap: true }, { kind: "move", from: where(), to: where(), swap: true }, { kind: "sentence", at: where(), sentence: sentence() }, { kind: "blank", at: where() }, { kind: "void", at: where() }, { kind: "insert", at: where(), sentence: r.pick([null, sentence()]) }, { kind: "floor", from: r.int(3), to: r.int(3) }];
    return actions.map((action) => ({ name: `edit ${action.kind} ${d.name}`, request: { op: "edit", source: d.source, path: "main.y3", action } }));
  });
}

export function documents(): { name: string; source: string }[] {
  const docs = files(root, /\.y3$/u).filter((p) => !/node_modules|_build|[\\/]dist|web-dist|desktop[\\/]target/u.test(p));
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
