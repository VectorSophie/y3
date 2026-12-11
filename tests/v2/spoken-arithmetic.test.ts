import { describe, expect, it } from "vitest";
import { parseSentence } from "../../src/v2";
import { column, compileSource, observable, runHir, runVm, runWasmEngine } from "./compile-helpers";

// Spoken arithmetic in copula values (experimental): 1 더하기 1은 2이다 is how an equation
// is read aloud. 곱하기/나누기 bind tighter; a symbol times a known integer stays linear.

const value = (sentence: string) => {
  const s = parseSentence(sentence).sentence;
  if (!s || !("value" in s)) throw new Error(`no value in ${sentence}: ${JSON.stringify(parseSentence(sentence).issues)}`);
  const show = (e: unknown): string => {
    const x = e as { kind: string; op?: string; left?: unknown; right?: unknown; name?: string; anchor?: string; value?: bigint };
    if (x.kind === "anchored") return `${x.anchor}의 ${x.name}`;
    return x.kind === "arith" ? `(${show(x.left)} ${x.op} ${show(x.right)})` : x.kind === "noun" ? (x.name as string) : String(x.value);
  };
  return show(s.value);
};

const runAll = (source: string) => {
  const c = compileSource(source);
  if (!c) throw new Error("does not compile");
  const engines = [runHir(c, 200), runVm(c, 200), runWasmEngine(c, 200)].map((r) => observable(r));
  expect(engines[1]).toEqual(engines[0]);
  expect(engines[2]).toEqual(engines[0]);
  return engines[0]!;
};

describe("spoken arithmetic", () => {
  it("parses with 곱하기/나누기 before 더하기/빼기, left to right", () => {
    expect(value("알파는 베타 더하기 1이었다.")).toBe("(베타 더하기 1)");
    expect(value("베타는 알파 곱하기 2 빼기 4였다.")).toBe("((알파 곱하기 2) 빼기 4)");
    expect(value("x는 1 빼기 2 더하기 3 곱하기 4이다.")).toBe("((1 빼기 2) 더하기 (3 곱하기 4))");
    expect(value("x는 끝의 y 빼기 1일 것이다.")).toBe("(끝의 y 빼기 1)");
  });

  it("refuses a dangling operator and reserves the operator words", () => {
    expect(parseSentence("x는 1 더하기이다.").sentence).toBeNull();
    expect(parseSentence("더하기는 1이다.").sentence).toBeNull();
  });

  it("solves α = β + 1, β = 2α − 4 as written: neither line alone, both together", () => {
    const both = runAll(column(["알파는 미정이다.", "베타는 미정이다.", "알파는 베타 더하기 1이었다.", "베타는 알파 곱하기 2 빼기 4였다.", "알파를 말한다.", "베타를 말한다.", "끝이다."]));
    expect([both.outcome.status, both.output]).toEqual(["HALT", ["3", "2"]]);
    const one = runAll(column(["알파는 미정이다.", "베타는 미정이다.", "알파는 베타 더하기 1이었다.", "알파를 말한다.", "끝이다."]));
    expect(one.outcome.status).toBe("AMBIGUOUS");
    const never = runAll(column(["알파는 미정이다.", "베타는 미정이다.", "알파는 베타 더하기 1이었다.", "베타는 알파 더하기 1이었다.", "끝이다."]));
    expect(never.outcome.status).toBe("PARADOX");
  });

  it("keeps a symbol times a known integer linear, in present tense too; a symbol times a symbol is held as its own symbol", () => {
    const scaled = runAll(column(["수는 미정이다.", "세배는 수 곱하기 3이다.", "세배를 말한다.", "수에 5를 곱한다.", "수는 10이었다.", "끝이다."]));
    expect([scaled.outcome.status, scaled.output]).toEqual(["HALT", ["6"]]);
    const square = runAll(column(["수는 미정이다.", "제곱은 수 곱하기 수이다.", "제곱을 말한다.", "끝이다."]));
    expect(square.outcome.status).toBe("AMBIGUOUS");
  });
});
