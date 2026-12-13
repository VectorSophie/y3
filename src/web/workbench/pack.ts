// Where each cell of a plane stands on the page: display coordinates only. Program
// coordinates (x, y) never change; `rects[y][x]` maps them to a tile, and `cellOf` maps a
// point back. Two cases, decided by how the plane was written:
//   linear verse (one sentence a row): the plane's stanzas, kept whole and in reading
//     order, are set in balanced columns, like a poem set in a narrow page;
//   spatial (more than one column): the authored arrangement, rows and columns as
//     written, only with each row as tall as its longest sentence needs.
// Stanzas come from the parser (blank lines in the source); a plane without breaks is
// one stanza and stays one column.

export type Rect = { readonly x: number; readonly z: number; readonly w: number; readonly d: number };

export type Metrics = {
  readonly measure: (text: string) => number; // a sentence set on one line, in world units
  readonly line: number; // line height
  readonly pad: number; // inside a tile, top and bottom together
  readonly gap: number; // between tiles
  readonly stanzaGap: number; // between stanzas
  readonly columnGap: number; // between columns of a wrapped plane
  readonly minW: number; // the tile measure, chosen per plane within these
  readonly maxW: number;
  readonly aspect: number; // the footprint's preferred width : depth
};

export type Packing = {
  readonly width: number;
  readonly depth: number;
  readonly cellW: number;
  readonly columns: number; // 1 unless a linear plane was set in columns
  readonly rects: readonly (readonly Rect[])[]; // [y][x]
  readonly lines: readonly (readonly (readonly string[])[])[]; // [y][x]: the sentence, broken into lines
};

type Plane = { readonly width: number; readonly height: number; readonly cells: readonly (readonly { readonly text: string | null }[])[]; readonly stanzas: readonly number[] };

// Greedy line breaking at spaces outside quoted text; a word longer than the measure
// stands on its own line.
export function breakLines(text: string, width: number, measure: (t: string) => number): string[] {
  const words: string[] = [];
  let quoted = false;
  for (const part of text.split(" ")) {
    if (quoted) words[words.length - 1] += ` ${part}`;
    else words.push(part);
    if ((part.split('"').length - 1) % 2 === 1) quoted = !quoted;
  }
  const out: string[] = [];
  let line = "";
  for (const word of words) {
    const next = line ? `${line} ${word}` : word;
    if (line && measure(next) > width) {
      out.push(line);
      line = word;
    } else line = next;
  }
  out.push(line);
  return out;
}

// Ordered partition of `sizes` into `k` consecutive groups minimising the largest group
// (the linear partition problem), each group's size being its parts plus `gap` between.
// Returns the index where each group starts.
export function partition(sizes: readonly number[], k: number, gap: number): number[] {
  const n = sizes.length;
  k = Math.max(1, Math.min(k, n));
  const prefix = [0];
  for (const s of sizes) prefix.push((prefix[prefix.length - 1] as number) + s);
  const span = (i: number, j: number) => (prefix[j] as number) - (prefix[i] as number) + gap * (j - i - 1); // groups i..j-1
  // best[c][j]: the smallest maximum for the first j sizes in c groups; cut[c][j]: where the last group starts.
  const best: number[][] = Array.from({ length: k + 1 }, () => Array<number>(n + 1).fill(Infinity));
  const cut: number[][] = Array.from({ length: k + 1 }, () => Array<number>(n + 1).fill(0));
  best[0]![0] = 0;
  for (let c = 1; c <= k; c++)
    for (let j = c; j <= n; j++)
      for (let i = c - 1; i < j; i++) {
        const v = Math.max(best[c - 1]![i]!, span(i, j));
        if (v < best[c]![j]!) {
          best[c]![j] = v;
          cut[c]![j] = i;
        }
      }
  const starts: number[] = [];
  for (let c = k, j = n; c > 0; c--) {
    starts.unshift(cut[c]![j]!);
    j = cut[c]![j]!;
  }
  return starts;
}

export function pack(plane: Plane, m: Metrics): Packing {
  const W = Math.max(1, plane.width), H = Math.max(1, plane.height);
  const texts = plane.cells.flat().map((c) => c.text).filter((t): t is string => t !== null);
  // The measure: wide enough for most sentences of this plane on one or two lines.
  const natural = texts.map((t) => m.measure(t)).sort((a, b) => a - b);
  const typical = natural[Math.floor(natural.length * 0.7)] ?? m.minW;
  const cellW = Math.min(m.maxW, Math.max(m.minW, typical > m.maxW ? typical / 2 : typical));
  const inner = cellW - 0.16;
  const lines = plane.cells.map((row) => row.map((c) => (c.text === null ? [] : breakLines(c.text, inner, m.measure))));
  const tall = (n: number) => Math.max(1, n) * m.line + m.pad;
  const rowH = lines.map((row) => Math.max(...row.map((l) => tall(l.length))));
  const breaks = new Set(plane.stanzas.filter((s) => s > 0));

  if (W > 1) {
    // Spatial: as written.
    const rects: Rect[][] = [];
    let z = 0;
    for (let y = 0; y < H; y++) {
      if (breaks.has(y)) z += m.stanzaGap - m.gap;
      rects.push(Array.from({ length: W }, (_, x) => ({ x: x * (cellW + m.gap), z, w: cellW, d: rowH[y] ?? tall(1) })));
      z += (rowH[y] ?? tall(1)) + m.gap;
    }
    return { width: W * (cellW + m.gap) - m.gap, depth: z - m.gap, cellW, columns: 1, rects, lines };
  }

  // Linear: stanzas into balanced columns.
  const starts = [0, ...[...breaks].sort((a, b) => a - b)];
  const stanzas = starts.map((s, i) => ({ from: s, to: starts[i + 1] ?? H }));
  const height = (st: { from: number; to: number }) => {
    let h = 0;
    for (let y = st.from; y < st.to; y++) h += (rowH[y] ?? 0) + (y > st.from ? m.gap : 0);
    return h;
  };
  const sizes = stanzas.map(height);
  let choice = { k: 1, starts: [0], score: Infinity, depth: 0 };
  for (let k = 1; k <= stanzas.length; k++) {
    const groups = partition(sizes, k, m.stanzaGap);
    const depth = Math.max(...groups.map((g, i) => {
      const end = groups[i + 1] ?? sizes.length;
      return sizes.slice(g, end).reduce((a, b) => a + b, 0) + m.stanzaGap * (end - g - 1);
    }));
    const width = k * cellW + (k - 1) * m.columnGap;
    const score = Math.abs(Math.log(width / depth / m.aspect));
    if (score < choice.score - 1e-9) choice = { k, starts: groups, score, depth };
  }
  const rects: Rect[][] = Array.from({ length: H }, () => []);
  choice.starts.forEach((g, c) => {
    const end = choice.starts[c + 1] ?? stanzas.length;
    let z = 0;
    for (let s = g; s < end; s++) {
      const st = stanzas[s]!;
      for (let y = st.from; y < st.to; y++) {
        rects[y] = [{ x: c * (cellW + m.columnGap), z, w: cellW, d: rowH[y] ?? tall(1) }];
        z += (rowH[y] ?? tall(1)) + m.gap;
      }
      z += m.stanzaGap - m.gap;
    }
  });
  return { width: choice.k * cellW + (choice.k - 1) * m.columnGap, depth: choice.depth, cellW, columns: choice.k, rects, lines };
}

export function cellOf(p: Packing, px: number, pz: number): { x: number; y: number } | null {
  for (let y = 0; y < p.rects.length; y++)
    for (let x = 0; x < (p.rects[y]?.length ?? 0); x++) {
      const r = p.rects[y]![x]!;
      if (px >= r.x && px < r.x + r.w && pz >= r.z && pz < r.z + r.d) return { x, y };
    }
  return null;
}
