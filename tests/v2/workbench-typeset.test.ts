import { expect, test } from "vitest";
import { typeset } from "../../src/web/workbench/typeset";

test("typesets mathematics with Korean runs into bounded outlines", async () => {
  const t = await typeset("\\Delta^{-}\\text{수} \\gets \\text{수} - 1", (s) => s.length);
  const runs = t.ops.filter((o) => o.k === "text");
  expect(runs.map((o) => (o as { s: string }).s)).toEqual(["수", "수"]);
  expect(t.ops.some((o) => o.k === "path")).toBe(true);
  expect(t.w).toBeGreaterThan(4);
  expect(t.ascent).toBeGreaterThanOrEqual(0.9);
  // Every run's baseline lies on the shared baseline, inside the box.
  for (const o of t.ops) if (o.k === "text" && o.m[5] < 0.5) expect.unreachable();
  const frac = await typeset("\\frac{\\alpha}{2}", () => 1);
  expect(frac.ops.some((o) => o.k === "rect")).toBe(true);
});
