// The command line, both engines: the same commands in two copies of a folder, compared by
// stdout, stderr, exit status and every file they leave.
//   npx tsx tests/parity/cli.ts [--show <n>]
import { spawnSync } from "node:child_process";
import { cpSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { BAD_ALLOC, BUFFERS, MATH } from "../ffi-libraries";

const root = join(import.meta.dirname, "../..");
const show = Number(process.argv[process.argv.indexOf("--show") + 1] || 5);
const native = join(root, "_build/default/engine/bin/y3.exe");
const node = ["--import", `file://${join(root, "node_modules/tsx/dist/loader.mjs").replace(/\\/gu, "/")}`, join(root, "src/cli.ts")];

const base = mkdtempSync(join(tmpdir(), "y3-cli-"));
const prepare = (name: string) => {
  const dir = join(base, name);
  mkdirSync(dir);
  cpSync(join(root, "examples"), join(dir, "examples"), { recursive: true });
  cpSync(join(root, "tests/conformance"), join(dir, "conformance"), { recursive: true });
  const put = (path: string, text: string | Uint8Array) => writeFileSync(join(dir, path), text);
  put("math.wasm", MATH); put("buf.wasm", BUFFERS); put("bad.wasm", BAD_ALLOC);
  put("effects.y3", '⟦\n[a는 표준 줄읽기:]\n[a를 말한다.]\n[b는 표준 낱말읽기:]\n[b를 말한다.]\n[w는 파일 쓰기: "out.txt", "가나다"]\n[w를 말한다.]\n[r은 파일 읽기: "out.txt"]\n[r을 말한다.]\n[n은 파일 읽기: "없음.txt"]\n[n을 말한다.]\n[d는 파일 읽기: "examples"]\n[d를 말한다.]\n[e는 파일 쓰기: "examples", "x"]\n[e를 말한다.]\n[i는 파일 정보: "examples"]\n[p는 파일 덧쓰기: 1i64, "x"]\n[끝이다.]\n⟧\n');
  put("files.y3", '⟦\n[w는 파일 만들기: "log.txt"]\n[f는 결과 꺼내기: w]\n[a는 파일 덧쓰기: f, "한 줄\\n"]\n[a를 말한다.]\n[b는 파일 내용: f]\n[b를 말한다.]\n[c는 파일 닫기: f]\n[s는 표준 줄읽기:]\n[s를 말한다.]\n[t는 표준 낱말읽기:]\n[t를 말한다.]\n[끝이다.]\n⟧\n');
  put("errors.y3", '⟦\n[n은 파일 읽기: "없음.txt"]\n[n을 말한다.]\n[d는 파일 읽기: "examples"]\n[d를 말한다.]\n[e는 파일 쓰기: "examples", "x"]\n[e를 말한다.]\n[i는 파일 정보: "없음"]\n[i를 말한다.]\n[끝이다.]\n⟧\n');
  put("broken.y3", "⟦\n[x는 1이다\n⟧\n"); put("wrong.y3", '⟦\n[x는 1이다.]\n[x에 "글"을 더한다.]\n[y를 말한다.]\n⟧\n');
  put("faults.y3", "⟦\n[x는 1i64이다.]\n[x를 0i64으로 나눈다.]\n[끝이다.]\n⟧\n"); put("void.y3", "⟦\n[x는 1이다.]\n⟧\n"); put("loop.y3", "⟦\n[여기가 처음이다.]\n[끝은 처음이다.]\n⟧\n");
  put("legacy-bad.y3", "@layer 0\n값은 하나이다\n"); put("legacy-under.y3", "@layer 0\n값을 더한다\n"); put("legacy-lanes.y3", "@topology wrap\n@macro two = 값은 2이다\n@layer 0 [a-b]\n@use two\n@repeat 3=값은 {i}이다\n값을 곱한다\n출력은 값이다\n조건이면 오른쪽으로\n아니다 왼쪽으로\n@lane 1\n출력은 \"x\"이다\n");
  put("missing-import.y3", '+++\n[imports]\n"기" = "nope.y3"\n"깃" = { git = "https://example.invalid/x", ref = "main", path = "a.y3" }\n+++\n⟦\n[끝이다.]\n⟧\n');
  return dir;
};
const folders = { ts: prepare("ts"), ocaml: prepare("ocaml") };

const sources = (dir: string): string[] => readdirSync(dir).flatMap((e) => { const p = join(dir, e); return statSync(p).isDirectory() ? sources(p) : e.endsWith(".y3") ? [p] : []; });
const programs = sources(folders.ts).map((p) => relative(folders.ts, p).replace(/\\/gu, "/"));
type Command = { args: string[]; stdin?: string };
const commands: Command[] = [];
const add = (...args: string[]) => commands.push({ args });
for (const p of programs) {
  if (/legacy/u.test(p)) { add("validate", p); add("run", p, "--input", "3, 4"); add("trace", p, "-i", "3 4"); add("run", p, "--max-steps", "3"); continue; }
  add("check", p);
  commands.push({ args: ["run", p, "--max-steps", "2000"], stdin: "첫 줄\n둘 셋\n" });
  if (/conformance\/(temporal|core)|examples\/(space|ffi)/u.test(p)) { add("trace", p, "--max-steps", "500"); add("run", p, "--engine", "wasm", "--max-steps", "500"); add("trace", p, "--engine", "hir", "--max-steps", "500"); add("fmt", p); add("doc", p); }
}
const one = "examples/ffi/ffi.y3";
for (const c of ["ir", "cfg", "mir", "bytecode"]) add(c, one);
add("mir", one, "--optimized"); add("doc"); add("doc", "--json"); add("doc", "--std"); add("doc", "conformance/core/lib/geometry.y3", "--json"); add("doc", one, "--json");
add("build", one); add("build", one, "--target", "wasm"); add("build", one, "-o", "named.y3b"); add("run", "examples/ffi/ffi.y3b"); add("run", "examples/ffi/ffi.wasm"); add("trace", "examples/ffi/ffi.wasm"); add("run", "examples/ffi/ffi.y3b", "--engine", "hir"); add("run", "examples/ffi/ffi.y3b", "--engine", "wasm"); add("run", "examples/ffi/ffi.wasm", "--engine", "hir");
add("build", "conformance/core/lib/geometry.y3"); add("run", "conformance/core/lib/geometry.y3"); add("build", "wrong.y3"); add("build", one, "--target", "elf");
commands.push({ args: ["run", "files.y3", "--record", "log.y3r"], stdin: "첫 줄\r\n둘 셋\n" }, { args: ["run", "files.y3", "--replay", "log.y3r"] }, { args: ["run", "void.y3", "--replay", "log.y3r"] }, { args: ["run", "void.y3", "--replay", "log.y3r", "--force"] }, { args: ["run", "files.y3", "--record", "a", "--replay", "b"] });
commands.push({ args: ["run", "files.y3"], stdin: "" }, { args: ["run", "files.y3", "-i", "입력\n"] }, { args: ["run", "files.y3"], stdin: "가".repeat(5000) });
add("fmt", one, "-p", "flat"); add("fmt", one, "-n", "verse"); add("fmt", "examples/stairwell.y3", "-n", "cells"); add("fmt", "examples/stairwell.y3", "--check"); add("fmt", "examples/stairwell.y3", "-p", "strong", "-w"); add("fmt", "examples/stairwell.y3", "-p", "strong", "--check"); add("fmt", "broken.y3"); add("fmt", one, "-p", "sideways");
add("unpack", "examples/stairwell-named.y3"); add("unpack", "examples/stairwell-named.y3"); add("unpack", "examples/stairwell-named.y3", "--force"); add("pack", "examples/stairwell-named"); add("pack", "examples/stairwell-named", "--force"); add("pack", "examples/stairwell-named/", "-o", "again.y3"); add("pack", "examples/legacy", "-o", "nope.y3");
add("test", "examples"); add("test", "examples", "--engine", "hir"); add("test", "conformance", "wrong.y3"); add("run", "nowhere.y3"); add("check", "broken.y3"); add("run", one, "--max-steps", "x"); add("run", "examples/legacy/minimal.y3", "-i", "a"); add("lock", "conformance/core/module.y3"); add("lock", "missing-import.y3"); add("check", "missing-import.y3");
// The tests themselves are checked for expectations that fail.
writeFileSync(join(folders.ts, "expects.y3"), '+++\n[test]\noutput = ["1", "둘"]\nstatus = "VOID"\n+++\n⟦\n[x는 1이다.]\n[x를 말한다.]\n[끝이다.]\n⟧\n'); cpSync(join(folders.ts, "expects.y3"), join(folders.ocaml, "expects.y3")); add("test", "expects.y3");

const invoke = (dir: string, file: string, args: string[], stdin = "") => {
  const r = spawnSync(file, args, { cwd: dir, input: stdin, encoding: "utf8", maxBuffer: 1 << 28 });
  return { stdout: r.stdout, stderr: r.stderr, status: r.status };
};
// Every file of a folder, by content.
const contents = (dir: string): Map<string, string> => {
  const out = new Map<string, string>();
  const walk = (d: string) => { for (const e of readdirSync(d)) { const p = join(d, e); if (statSync(p).isDirectory()) walk(p); else out.set(relative(dir, p), readFileSync(p).toString("latin1")); } };
  walk(dir);
  return out;
};
// Usage errors belong to each argument parser: only that they fail is compared. A missing
// file is worded by each runtime, and a git failure crashed the TypeScript CLI. Clock readings differ by nature.
const usage = (text: string) => (/unknown (target|projection)|invalid value|Usage:|ENOENT.*nowhere|No such file|invalid element|Command failed: git|cannot be cloned/u.test(text) ? "usage" : text);

// A file error's text is the host's: which path it quotes, and how, differs. Its kind does not.
const hostText = (text: string) => text.replace(/(E[A-Z]+): [^,]*, [a-z]+(?: '(?:[^'\\]|\\.)*')?/gu, "$1");

let failed = 0;
for (const { args, stdin } of commands) {
  const want = invoke(folders.ts, process.execPath, [...node, ...args], stdin);
  const got = invoke(folders.ocaml, native, args, stdin);
  const [a, b] = [contents(folders.ts), contents(folders.ocaml)];
  const files = [...new Set([...a.keys(), ...b.keys()])].filter((k) => a.get(k) !== b.get(k));
  const problems = [hostText(want.stdout) !== hostText(got.stdout) && "stdout", usage(want.stderr) !== usage(got.stderr) && "stderr", want.status !== got.status && `status ${want.status} ≠ ${got.status}`, files.length > 0 && `files ${files.join(", ")}`].filter(Boolean);
  if (problems.length === 0) continue;
  failed++;
  if (failed <= show) console.log(`✗ y3 ${args.join(" ")}: ${problems.join("; ")}\n  ts:    ${JSON.stringify(want.stdout.slice(0, 300))} ${JSON.stringify(want.stderr.slice(0, 400))}\n  ocaml: ${JSON.stringify(got.stdout.slice(0, 300))} ${JSON.stringify(got.stderr.slice(0, 400))}`);
  for (const f of files) if (a.has(f)) { mkdirSync(join(folders.ocaml, f, ".."), { recursive: true }); writeFileSync(join(folders.ocaml, f), Buffer.from(a.get(f) as string, "latin1")); } else rmSync(join(folders.ocaml, f)); // start the next command level
}
// --freeze: the commands, and the files they need, for the OCaml suite (tests/cli.ml).
if (process.argv.includes("--freeze") && failed === 0) {
  const fresh = prepare("fresh"), into = join(root, "tests/cli");
  cpSync(join(folders.ts, "expects.y3"), join(fresh, "expects.y3"));
  mkdirSync(into, { recursive: true });
  for (const e of readdirSync(fresh)) if (!statSync(join(fresh, e)).isDirectory()) cpSync(join(fresh, e), join(into, e));
  writeFileSync(join(root, "tests/cli.jsonl"), `${commands.map((c) => JSON.stringify(c)).join("\n")}\n`);
}
rmSync(base, { recursive: true, force: true });
console.log(`${commands.length} commands, ${failed} differ`);
process.exit(failed === 0 ? 0 : 1);
