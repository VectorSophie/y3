import { describe, expect, it } from "vitest";
import { breakLines, cellOf, pack, partition } from "../../src/web/workbench/pack";
import { buildModel } from "../../src/web/workbench/model";
import { readFileSync } from "node:fs";

const metrics = { measure: (t: string) => t.length * 0.12, line: 0.2, pad: 0.1, gap: 0.04, stanzaGap: 0.25, columnGap: 0.2, minW: 1.2, maxW: 2.4, aspect: 1.4 };
const verse = (rows: string[], stanzas: number[]) => ({ width: 1, height: rows.length, cells: rows.map((text) => [{ text }]), stanzas });

describe("workbench packing", () => {
  it("partitions in order, minimising the tallest group", () => {
    expect(partition([3, 3, 3, 3], 2, 0)).toEqual([0, 2]);
    expect(partition([5, 1, 1, 1, 1, 1], 2, 0)).toEqual([0, 1]);
    expect(partition([1, 2], 5, 0)).toEqual([0, 1]);
  });

  it("keeps stanzas whole and in reading order, and never wraps a plane without breaks", () => {
    const rows = Array.from({ length: 12 }, (_, i) => `문장 ${i}이다.`);
    const one = pack(verse(rows, [0]), metrics);
    expect(one.columns).toBe(1);
    const p = pack(verse(rows, [0, 3, 6, 9]), metrics);
    expect(p.columns).toBeGreaterThan(1);
    // Within a stanza, rows share a column and descend; reading order runs column by column.
    const key = (y: number) => [p.rects[y]![0]!.x, p.rects[y]![0]!.z] as const;
    for (const [a, b] of [[0, 1], [1, 2], [3, 4], [9, 10]]) {
      expect(key(a!)[0]).toBe(key(b!)[0]);
      expect(key(a!)[1]).toBeLessThan(key(b!)[1]);
    }
    for (let y = 1; y < rows.length; y++) {
      const [x0, z0] = key(y - 1), [x1, z1] = key(y);
      expect(x1 > x0 || (x1 === x0 && z1 > z0)).toBe(true);
    }
    // The display mapping inverts.
    for (let y = 0; y < rows.length; y++) {
      const r = p.rects[y]![0]!;
      expect(cellOf(p, r.x + r.w / 2, r.z + r.d / 2)).toEqual({ x: 0, y });
    }
  });

  it("never breaks inside quoted text", () => {
    expect(breakLines('표준 출력: "상여 세금 " 끝', 0.5, (t) => t.length * 0.12)).toContain('"상여 세금 "');
  });

  it("keeps a spatial plane as written, blanks included", () => {
    const p = pack({ width: 2, height: 2, cells: [[{ text: "동쪽을 본다." }, { text: null }], [{ text: null }, { text: "아래층으로 간다." }]], stanzas: [0] }, metrics);
    expect(p.rects[0]![1]!.x).toBeGreaterThan(p.rects[0]![0]!.x);
    expect(p.rects[1]![0]!.z).toBeGreaterThan(p.rects[0]![0]!.z);
    expect(cellOf(p, p.rects[0]![1]!.x + 0.01, p.rects[0]![1]!.z + 0.01)).toEqual({ x: 1, y: 0 });
  });

  it("takes stanzas from the parser, imported modules included", () => {
    const dir = "examples/v2/time/market/";
    const files = { "sellers.y3": readFileSync(`${dir}sellers.y3`, "utf8"), "buyers.y3": readFileSync(`${dir}buyers.y3`, "utf8") };
    const m = buildModel(readFileSync(`${dir}main.y3`, "utf8"), 4000, files, "main.y3");
    expect(m.planes.find((p) => p.key === "z0")).toMatchObject({ verse: true, stanzas: [0, 4] });
    expect(m.planes.find((p) => p.title === "판매")).toMatchObject({ verse: true, stanzas: [0, 4] });
    // The program's own callables belong to its module, and can be edited in place.
    const year = buildModel(readFileSync(`${dir}year.y3`, "utf8"), 4000, files, "year.y3");
    expect(year.modules).toEqual(["한해", "파는쪽", "사는쪽"]);
    expect(year.planes.find((p) => p.title === "아해")).toMatchObject({ key: "f:아해", module: "한해", verse: true, stanzas: [0, 5] });
    expect(year.planes.find((p) => p.title === "아해")?.cells[0]?.[0]?.at).not.toBeNull();
  });
});
