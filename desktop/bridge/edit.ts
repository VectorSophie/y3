// Spatial edits, as the editor model's own structural commands (src/editor): a host asks
// for an action on cells it picked in space, the model applies it as one transaction and
// re-renders the document, and the host replaces its text with the result, as a single
// edit its own undo can take back. Nothing here edits text by pattern; a refused action
// says why, and the source is not touched.
import { EditError, ProgramModel, type Command } from "../../src/editor";
import type { CellId, PlaneId } from "../../src/ir/identity";
import type { DocumentAst, InlinePlaneAst, PlaneRefAst } from "../../src/language/ast";
import { parseDocument } from "../../src/language/document-parser";
import { formatDocument } from "../../src/format/formatter";

export type Where = { plane: string; x: number; y: number }; // plane: "z0", "f:name"
export type Action =
  | { kind: "move"; from: Where; to: Where; swap?: boolean } // a sentence to another place
  | { kind: "sentence"; at: Where; sentence: string } // rewrite one cell
  | { kind: "blank"; at: Where } // the cell becomes · (still a cell)
  | { kind: "void"; at: Where } // no cell at all
  | { kind: "insert"; at: Where; sentence: string | null } // a new cell where there was none
  | { kind: "floor"; from: number; to: number }; // a whole floor to another height
export type EditRequest = { source: string; path?: string; action?: Action; apply?: boolean };

export function edit({ source, path, action }: EditRequest) {
  if (!action) return { refused: "no action" };
  const model = new ProgramModel();
  const doc = model.open({ text: source, path: path ?? "main.y3" });
  const view = model.getDocument(doc);
  if (view.broken) return { refused: "the source does not parse: fix the text first" };
  const plane = (key: string): PlaneId => {
    if (key.startsWith("z")) {
      const id = view.floors[Number(key.slice(1))];
      if (!id) throw new EditError(`there is no floor ${key}`);
      return id;
    }
    const name = key.replace(/^f:/u, "");
    const id = view.planes.find((p) => model.getPlane(p).name === name);
    if (!id) throw new EditError(`${key} is not a plane of this document (an imported one is read-only)`);
    return id;
  };
  const cell = (w: Where): CellId | null => {
    const p = model.getPlane(plane(w.plane));
    if (w.x < 0 || w.y < 0 || w.y >= p.height || w.x >= p.width) return null;
    return model.cellAt(plane(w.plane), w.x, w.y);
  };
  const sentence = (id: CellId | null) => (id ? model.getCell(id).sentence : null);
  const describe = (w: Where) => `(${w.x}, ${w.y}) ${w.plane}`;

  const commands: Command[] = [];
  let summary = "";
  try {
    switch (action.kind) {
      case "move": {
        const a = cell(action.from);
        if (!a || sentence(a) === null) return { refused: `${describe(action.from)} holds no sentence to move` };
        const id = plane(action.to.plane);
        const p = model.getPlane(id);
        const { x, y } = action.to;
        // Planes are rectangles: a place past the east or south edge grows the plane by
        // blank cells first. Growing west or north would renumber every cell of the
        // plane, which is a different edit; it is refused rather than done silently.
        if (x < 0 || y < 0) return { refused: `${describe(action.to)} is west or north of the plane: growing that way renumbers its cells` };
        for (let w = p.width; w <= x; w++) commands.push({ kind: "InsertColumn", plane: id, x: w });
        for (let h = p.height; h <= y; h++) commands.push({ kind: "InsertRow", plane: id, y: h });
        const b = x < p.width && y < p.height ? cell(action.to) : null;
        const there = sentence(b);
        if (there !== null && !action.swap) return { refused: `${describe(action.to)} holds 「${there}」: a move never overwrites (swap instead)`, occupied: there };
        if (b) commands.push({ kind: "SwapCells", a, b });
        summary = `「${sentence(a)}」 ${describe(action.from)} → ${describe(action.to)}${there !== null ? `, 「${there}」 back` : ""}${x >= p.width || y >= p.height ? " (the plane grows)" : ""}`;
        if (!b) {
          // The place is new: apply the growth, then swap with the blank it made.
          model.apply(commands);
          const c = model.cellAt(id, x, y);
          if (!c) return { refused: `${describe(action.to)} could not be made` };
          commands.length = 0;
          commands.push({ kind: "SwapCells", a, b: c });
          // One transaction for the host: the text it receives is the final one.
        }
        break;
      }
      case "sentence": {
        const a = cell(action.at);
        if (!a) return { refused: `${describe(action.at)} is not a cell (insert one)` };
        commands.push({ kind: "EditSentence", cell: a, sentence: action.sentence });
        summary = `${describe(action.at)}: 「${sentence(a) ?? "·"}」 → 「${action.sentence}」`;
        break;
      }
      case "blank":
      case "void": {
        const a = cell(action.at);
        if (!a) return { refused: `${describe(action.at)} is already VOID` };
        commands.push(action.kind === "blank" ? { kind: "MakeBlank", cell: a } : { kind: "MakeVoid", cell: a });
        summary = `${describe(action.at)} → ${action.kind === "blank" ? "·" : "VOID"}`;
        break;
      }
      case "insert": {
        if (cell(action.at)) return { refused: `${describe(action.at)} is already a cell` };
        commands.push({ kind: "InsertCell", plane: plane(action.at.plane), x: action.at.x, y: action.at.y, sentence: action.sentence });
        summary = `${describe(action.at)} ← 「${action.sentence ?? "·"}」`;
        break;
      }
      case "floor":
        commands.push({ kind: "MoveLayer", document: doc, from: action.from, to: action.to });
        summary = `z${action.from} → z${action.to}`;
        break;
    }
    model.apply(commands);
  } catch (e) {
    if (e instanceof EditError || (e as Error).name === "ModelError") return { refused: (e as Error).message };
    throw e;
  }
  return { source: keepPresentation(source, model.getDocument(doc).text, action), summary };
}

// The editor model re-renders an edited document in bracketed cells. How a plane is
// written (verse, its label, its stanza breaks) is presentation the edit did not ask to
// change, so it is carried over from the original, plane by plane, and the document is
// formatted once more. Only presentation moves; the cells are the model's.
function keepPresentation(before: string, after: string, action: Action): string {
  const a = parseDocument(before), b = parseDocument(after);
  if (!a.ok || !b.ok) return after;
  const look = (p: InlinePlaneAst | PlaneRefAst) => ({ notation: p.notation, ...(p.kind === "inline" ? { label: p.label, breaks: p.breaks } : {}) });
  const floors = a.ast.volume.map((s) => look(s.plane));
  if (action.kind === "floor") floors.splice(action.to, 0, ...floors.splice(action.from, 1));
  const named = new Map((a.ast.appendix?.definitions ?? []).map((d) => [d.name, look(d.plane)]));
  const apply = <P extends InlinePlaneAst | PlaneRefAst>(p: P, l: ReturnType<typeof look> | undefined): P => {
    if (!l) return p;
    const out = { ...p } as P & { label?: string; breaks?: number[] };
    for (const [k, v] of Object.entries(l)) if (v === undefined) delete (out as Record<string, unknown>)[k]; else (out as Record<string, unknown>)[k] = v;
    if (p.kind === "inline" && out.breaks) out.breaks = out.breaks.filter((y) => y < (p as InlinePlaneAst).rows.length);
    return out;
  };
  const ast: DocumentAst = {
    ...b.ast,
    volume: b.ast.volume.map((s, z) => ({ ...s, plane: apply(s.plane, floors[z]) })),
    appendix: b.ast.appendix && { ...b.ast.appendix, definitions: b.ast.appendix.definitions.map((d) => ({ ...d, plane: apply(d.plane, named.get(d.name)) })) },
  };
  return formatDocument(ast);
}
