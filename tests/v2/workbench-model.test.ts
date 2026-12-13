import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { buildModel } from "../../src/web/workbench/model";

// The workbench draws only what the run recorded. These pin the semantic choices the
// scene depends on: which temporal relations are an Ouroboros, a thread, or a break.
const model = (name: string) => buildModel(readFileSync(`examples/v2/verse/${name}.y3`, "utf8"));

describe("workbench model", () => {
  it("a channel the runtime closed on itself is an Ouroboros; one that carried a cause is a retro thread", () => {
    expect(model("ouroboros").threads).toEqual([expect.objectContaining({ kind: "self", from: 4, to: 1, settled: true })]);
    const ogamdo = model("ogamdo");
    expect(ogamdo.threads).toEqual([expect.objectContaining({ kind: "retro", from: 64, to: 2, settled: true })]);
    expect([...ogamdo.held.keys()]).toEqual([6, 14, 22, 34]); // spoken before the total was known
  });

  it("a contradiction is a broken thread, and each equation of a system reaches back to every unknown it mentions", () => {
    expect(model("paradox").threads).toEqual([expect.objectContaining({ kind: "paradox", settled: false })]);
    expect(model("simultaneous").threads.map((t) => `${t.from}→${t.to}`).sort()).toEqual(["3→1", "3→2", "4→1", "4→2"]);
  });

  it("recursion is depth, and revisits are counted per cell across frames", () => {
    const steps = model("ogamdo").steps;
    expect(Math.max(...steps.map((s) => s.depth))).toBe(5);
    expect(steps.filter((s) => s.jump === "call")).toHaveLength(5);
    const base = steps.find((s) => s.plane === "f:main.누적" && s.depth === 5);
    expect(base?.visit).toBe(4); // the fifth activation stands on the first cell's fifth visit
  });

  it("imported modules are buildings of their own; one constraint over several unknowns is mutual", () => {
    const read = (f: string) => readFileSync(`examples/v2/time/${f}`, "utf8");
    const market = buildModel(read("market/main.y3"), 4000, { "market/sellers.y3": read("market/sellers.y3"), "market/buyers.y3": read("market/buyers.y3") }, "market/main.y3");
    expect(market.modules).toEqual(["시장", "파는쪽", "사는쪽"]);
    expect(market.result?.outcome.status).toBe("HALT");
    const settlement = buildModel(read("settlement.y3"));
    expect(settlement.threads.filter((t) => t.kind === "mutual").length).toBeGreaterThanOrEqual(2);
    // A bone whose value was not yet known stays unossified until the step that settles it.
    expect(market.steps.some((s) => s.openUntil !== undefined && s.openUntil !== null)).toBe(true);
  });
});
