import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseSentence } from "../../src/v2";
import { column, compileSource, observable, runHir, runVm, runWasmEngine } from "./compile-helpers";

// Experimental temporal additions: named moments (이때가 갑이다, 갑 때의 N, 다음 갑 때의 N),
// orderings checked once known (N은 E보다 컸다), and products held until linear.
// Every run is compared across the interpreter, the VM and the WASM backend.

const runAll = (source: string, steps = 2000) => {
  const c = compileSource(source);
  if (!c) throw new Error("does not compile");
  const results = [runHir(c, steps), runVm(c, steps), runWasmEngine(c, steps)];
  const seen = results.map((r) => observable(r));
  expect(seen[1]).toEqual(seen[0]);
  expect(seen[2]).toEqual(seen[0]);
  return results[0]!;
};
const run = (cells: string[], appendix = "") => runAll(column(cells, appendix));
const example = (name: string) => runAll(readFileSync(`examples/v2/time/${name}.y3`, "utf8"));
const effects = (r: ReturnType<typeof runAll>) => r.trace.flatMap((t) => t.effects.map((e) => e.kind));

describe("named moments", () => {
  it("parse: a moment is marked like a place, and read like 처음의 N", () => {
    expect(parseSentence("이때가 갑이다.").sentence).toEqual({ kind: "mark", moment: "갑" });
    const s = parseSentence("합은 다음 마감 때의 누계 더하기 1이다.").sentence as { value: unknown };
    expect(s.value).toMatchObject({ kind: "arith", left: { kind: "moment", moment: "마감", next: true, name: "누계" } });
    expect((parseSentence("합은 마감 때의 누계이다.").sentence as { value: unknown }).value).toMatchObject({ kind: "moment", next: false });
    expect(parseSentence("이때는 3이다.").sentence).toBeNull(); // 이때 is a moment, not a noun
  });

  it("a past moment is a snapshot; one that has not come yet is a FAULT that names the fix", () => {
    expect(run(["수는 1이다.", "이때가 갑이다.", "수에 5를 더한다.", "옛수는 갑 때의 수이다.", "옛수를 말한다.", "끝이다."]).output).toEqual(["1"]);
    const early = run(["옛수는 갑 때의 수이다.", "끝이다."]);
    expect(early.outcome.status).toBe("FAULT");
    expect((early.outcome as { message?: string }).message).toContain("다음 갑 때의 수");
  });

  it("the next moment answers every read waiting for it, from any frame: the thirteen children", () => {
    const r = example("thirteen");
    expect(r.outcome.status).toBe("HALT");
    expect(r.output[0]).toBe("제1의아해가무섭다고그리오. 뒤에 12");
    expect(r.output[12]).toBe("제13의아해가무섭다고그리오. 뒤에 0");
    // Every child's count, the last child's too, was read before the dead end was marked.
    expect(r.symbols.filter((s) => s.mark === "RETRO")).toHaveLength(13);
  });

  it("two functions settle a circular reference: the bonus needs the tax, the tax needs the bonus", () => {
    expect(example("settlement").output).toEqual(["상여 700", "세금 2700"]);
    // A profit with no whole-won solution is a contradiction, never a rounding.
    const off = readFileSync("examples/v2/time/settlement.y3", "utf8").replace("600, 700", "601, 700");
    expect(runAll(off).outcome.status).toBe("PARADOX");
  });

  it("a moment never reached leaves its reads open", () => {
    const r = run(["합은 다음 마감 때의 수이다.", "합을 말한다.", "끝이다."]);
    expect(r.outcome.status).toBe("AMBIGUOUS");
    expect(effects(r)).toContain("unanswered");
  });
});

describe("orderings checked once known", () => {
  it("a market: every quantity is checked against a price no loop knew", () => {
    const r = example("market");
    expect(r.outcome.status).toBe("HALT");
    expect(r.output.slice(-2)).toEqual(["가격 8", "거래량 52"]);
    expect(effects(r).filter((k) => k === "claim")).toHaveLength(7);
  });

  it("a claim that turns out false is a PARADOX; one never decided is reported unchecked", () => {
    expect(run(["x는 미정이다.", "x는 0보다 컸다.", "x는 -2였다.", "끝이다."]).outcome.status).toBe("PARADOX");
    expect(run(["x는 미정이다.", "x는 0보다 크거나 같았다.", "x는 0이었다.", "끝이다."]).outcome.status).toBe("HALT");
    const open = run(["x는 미정이다.", "x는 0보다 작았다.", "끝이다."]);
    expect(open.outcome.status).toBe("HALT");
    expect(effects(open)).toContain("unchecked");
  });
});

describe("products held until linear", () => {
  it("x × y becomes a line once y is known", () => {
    expect(run(["x는 미정이다.", "y는 미정이다.", "p는 x 곱하기 y이다.", "y는 3이었다.", "p는 12였다.", "x를 말한다.", "끝이다."]).output).toEqual(["4"]);
  });

  it("x² = 9 settles the square, never x: there are two roots", () => {
    const r = run(["x는 미정이다.", "제곱은 x 곱하기 x이다.", "제곱은 9였다.", "제곱을 말한다.", "x를 말한다.", "끝이다."]);
    expect(r.output).toEqual(["9", "?"]);
    expect(r.outcome.status).toBe("AMBIGUOUS");
  });
});
