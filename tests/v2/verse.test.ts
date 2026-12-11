import { describe, expect, it } from "vitest";
import { formatDocument, parseDocument, parseSentence } from "../../src/v2";
import { compileSource, observable, runHir } from "./compile-helpers";
import { ORIENTATIONS, prng, randomCallee, randomGrid, renderProgram } from "./program-generator";

// Verse notation (experimental): planes written as sentences, "·" for a blank cell. It is
// another way of writing the same space, so converting must never change a cell.

const parse = (source: string) => {
  const parsed = parseDocument(source);
  if (!parsed.ok) throw new Error(parsed.diagnostics.map((d) => `${d.span.start.line}: ${d.message}`).join("\n"));
  return parsed.ast;
};
const cells = (source: string) => {
  const ast = parse(source);
  const planes = [...ast.volume.map((s) => s.plane), ...(ast.appendix?.definitions.map((d) => d.plane) ?? [])];
  return JSON.stringify(
    planes.map((p) => (p.kind === "ref" ? p.name : p.rows.map((r) => r.cells.map((c) => (c.text === null ? null : parseSentence(c.text).sentence))))),
    (_, v) => (typeof v === "bigint" ? `${v}n` : v),
  );
};

describe("verse notation", () => {
  it("reads the sketch: labelled floor, head-line definition, calls without full stops, stanza breaks", () => {
    const source = [
      "⟦ 주체",
      "    수는 3이다.",
      "    결과는 누적: 수",
      "    결과를 말한다.",
      "    끝이다.",
      "⟧",
      "",
      "※",
      "",
      "누적 (수: i64) → i64",
      "⟦",
      "    수가 0이면 0을 돌려준다.",
      "",
      "    작은수는 수이다.",
      "    작은수에서 1을 뺀다.",
      "",
      "    결과는 누적: 작은수",
      "    결과에 수를 더한다.",
      "    결과를 돌려준다.",
      "⟧",
      "",
    ].join("\n");
    expect(formatDocument(parse(source))).toBe(source);
    const program = compileSource(source);
    expect(program).not.toBeNull();
    expect(observable(runHir(program!, 200)).output).toEqual(["6"]);
  });

  it("splits a row at full stops, keeps '1.5' and quoted stops whole, and reads '·' as a blank cell", () => {
    const ast = parse('⟦\n    x는 1.5이다.  "끝. 아님"을 말한다.  ·\n    ·  ·  끝이다.\n⟧\n');
    const plane = ast.volume[0]!.plane;
    if (plane.kind !== "inline") throw new Error("inline");
    expect(plane.rows.map((r) => r.cells.map((c) => c.text))).toEqual([
      ["x는 1.5이다.", '"끝. 아님"을 말한다.', null],
      [null, null, "끝이다."],
    ]);
  });

  it("refuses ragged rows: blank and VOID stay distinct", () => {
    expect(parseDocument("⟦\n    끝이다.  ·\n    끝이다.\n⟧\n").ok).toBe(false);
  });

  it("converts 300 seeded random programs to verse and back without changing a cell or a run (property)", () => {
    for (let seed = 1; seed <= 300; seed += 1) {
      const r = prng(seed * 7919);
      const opts = { temporal: seed % 2 === 0, calls: seed % 3 === 0 };
      const source = formatDocument(parse(renderProgram(randomGrid(r, { floors: 2, width: 3, height: 3 }, opts), opts.calls ? randomCallee(r) : null, r.pick(ORIENTATIONS))));
      const verse = formatDocument(parse(source), { notation: "verse" });
      expect(cells(verse), `seed ${seed}`).toBe(cells(source));
      expect(formatDocument(parse(verse)), `seed ${seed}: verse is canonical`).toBe(verse);
      expect(formatDocument(parse(verse), { notation: "cells" }), `seed ${seed}: back to cells`).toBe(source);
      const a = compileSource(source);
      const b = compileSource(verse);
      expect(b === null, `seed ${seed}`).toBe(a === null);
      if (a && b) {
        const [x, y] = [observable(runHir(a, 60)), observable(runHir(b, 60))];
        expect([y.outcome, y.output, y.trace.length], `seed ${seed}`).toEqual([x.outcome, x.output, x.trace.length]);
      }
    }
  }, 60_000);
});
