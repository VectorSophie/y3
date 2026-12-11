import type { Comment, DeclarationAst, DefinitionAst, DocumentAst, InlinePlaneAst, PlaneRefAst } from "../language/ast";
import { APPENDIX_STYLE, planeStyle, type PlaneStyle, type Projection } from "./projection";
import { displayWidth } from "./width";
import { canonicalCell, canonicalDeclaration, canonicalSignature } from "./canonical";

export { canonicalSignature };

// Canonical text for a document. Formatting changes only what carries no meaning:
// whitespace, and the order of the ※ section. parse(format(parse(s))) equals
// canonicalizeDocument(parse(s)) for every projection, which is parse(s) itself
// whenever s is already canonical.

// `notation` rewrites every plane in one notation (experimental); omitted, each plane
// keeps the notation it was written in.
export type Notation = "verse" | "cells";
export type FormatOptions = { projection?: Projection; notation?: Notation };

function withNotation<P extends InlinePlaneAst | PlaneRefAst>(plane: P, notation: Notation | undefined): P {
  if (notation === undefined) return plane;
  if (notation === "verse") return { ...plane, notation: "verse" };
  const { notation: _n, label: _l, breaks: _b, ...rest } = plane as InlinePlaneAst;
  return rest as P;
}

function renderCell(text: string | null): string {
  return `[${text === null ? " " : canonicalCell(text)}]`;
}

function renderComments(comments: readonly Comment[], indent: string): string[] {
  return comments.map((comment) => `${indent}#${comment.text}`);
}

function renderRows(plane: InlinePlaneAst, style: PlaneStyle): string[] {
  const rows = plane.rows.map((row) => row.cells.map((cell) => renderCell(cell.text)));
  const widths: number[] = [];
  if (style.align) {
    for (const row of rows) {
      row.forEach((cell, x) => {
        widths[x] = Math.max(widths[x] ?? 0, displayWidth(cell));
      });
    }
  }
  const indent = " ".repeat(style.indent);
  const gap = " ".repeat(style.gap);
  return rows.map((row) => {
    let line = indent;
    row.forEach((cell, x) => {
      line += cell;
      if (x < row.length - 1) {
        const padding = style.align ? (widths[x] ?? 0) - displayWidth(cell) : 0;
        line += " ".repeat(padding) + gap;
      }
    });
    return line;
  });
}

// Verse notation: each cell is its sentence; a call that is not last on its row takes
// its (optional) full stop, so the row still splits where it did; "·" is a blank cell.
function renderVerseRows(plane: InlinePlaneAst, style: PlaneStyle): string[] {
  const rows = plane.rows.map((row) =>
    row.cells.map((cell, x) => {
      if (cell.text === null) return "·";
      const text = canonicalCell(cell.text);
      return x < row.cells.length - 1 && !text.endsWith(".") ? `${text}.` : text;
    }),
  );
  const widths: number[] = [];
  for (const row of rows) row.forEach((cell, x) => (widths[x] = Math.max(widths[x] ?? 0, displayWidth(cell))));
  const indent = " ".repeat(style.indent + 4);
  const breaks = new Set(plane.breaks ?? []);
  return rows.flatMap((row, y) => [...(breaks.has(y) ? [""] : []), indent + row.map((cell, x) => (x < row.length - 1 ? cell + " ".repeat((widths[x] ?? 0) - displayWidth(cell) + 2) : cell)).join("")]);
}

function renderPlane(plane: InlinePlaneAst | PlaneRefAst, style: PlaneStyle): string[] {
  const indent = " ".repeat(style.indent);
  if (plane.kind === "ref") {
    return [plane.notation === "verse" ? `${indent}⟦ ${plane.name} ⟧` : `${indent}⟦ :${plane.name}: ⟧`];
  }
  if (plane.notation === "verse") {
    return [plane.label ? `${indent}⟦ ${plane.label}` : `${indent}⟦`, ...renderVerseRows(plane, style), `${indent}⟧`];
  }
  return [`${indent}⟦`, ...renderRows(plane, style), `${indent}⟧`];
}

// The one canonical order of the ※ section, shared by fmt and pack: named planes in
// order of first use in the volume, then never-used planes in lexical (code point)
// order. Ties (duplicate names, an error caught later) keep their source order.
export function canonicalDefinitionOrder(volume: DocumentAst["volume"], definitions: readonly DefinitionAst[]): DefinitionAst[] {
  const firstUse = new Map<string, number>();
  volume.forEach((slot, z) => {
    if (slot.plane.kind === "ref" && !firstUse.has(slot.plane.name)) {
      firstUse.set(slot.plane.name, z);
    }
  });
  return [...definitions].sort((a, b) => {
    const za = firstUse.get(a.name) ?? Number.POSITIVE_INFINITY;
    const zb = firstUse.get(b.name) ?? Number.POSITIVE_INFINITY;
    if (za !== zb) return za - zb;
    return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
  });
}

// Type declarations come first, in lexical order of their names: like definitions,
// their order carries no meaning.
export function canonicalDeclarationOrder(declarations: readonly DeclarationAst[]): DeclarationAst[] {
  return [...declarations].sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
}

export function canonicalizeDocument(ast: DocumentAst): DocumentAst {
  if (!ast.appendix) {
    return ast;
  }
  return {
    ...ast,
    appendix: {
      ...ast.appendix,
      declarations: canonicalDeclarationOrder(ast.appendix.declarations),
      definitions: canonicalDefinitionOrder(ast.volume, ast.appendix.definitions),
    },
  };
}

// The opening line of a named plane: ':name: ⟦', or ':name: (signature) ⟦'.
export function definitionHead(definition: Pick<DefinitionAst, "name" | "signature">): string {
  return definition.signature === null ? `:${definition.name}:` : `:${definition.name}: ${canonicalSignature(definition.signature)}`;
}

export function formatDocument(source: DocumentAst, options: FormatOptions = {}): string {
  const n = options.notation;
  const converted: DocumentAst = n === undefined ? source : {
    ...source,
    volume: source.volume.map((slot) => ({ ...slot, plane: withNotation(slot.plane, n) })),
    appendix: source.appendix && { ...source.appendix, definitions: source.appendix.definitions.map((d) => ({ ...d, plane: withNotation(d.plane, n) })) },
  };
  const ast = canonicalizeDocument(converted);
  const projection = options.projection ?? "perspective";
  const blocks: string[][] = [];

  if (ast.frontMatter) {
    blocks.push(["+++", ...(ast.frontMatter.text.length > 0 ? ast.frontMatter.text.split("\n") : []), "+++"]);
  }

  ast.volume.forEach((slot, z) => {
    const style = planeStyle(projection, z);
    blocks.push([...renderComments(slot.comments, " ".repeat(style.indent)), ...renderPlane(slot.plane, style)]);
  });

  if (ast.appendix) {
    blocks.push([...renderComments(ast.appendix.comments, ""), "※"]);
    if (ast.appendix.declarations.length > 0) {
      blocks.push(ast.appendix.declarations.flatMap((declaration) => [...renderComments(declaration.comments, ""), canonicalDeclaration(declaration.text)]));
    }
    for (const definition of ast.appendix.definitions) {
      const [open, ...rest] = renderPlane(definition.plane, APPENDIX_STYLE);
      const head =
        definition.plane.notation === "verse"
          ? [definition.signature === null ? definition.name : `${definition.name} ${canonicalSignature(definition.signature)}`, open ?? "⟦"]
          : [`${definitionHead(definition)} ${open}`];
      blocks.push([...renderComments(definition.comments, ""), ...head, ...rest]);
    }
  }

  if (ast.trailingComments.length > 0) {
    blocks.push(renderComments(ast.trailingComments, ""));
  }

  return `${blocks.map((block) => block.join("\n")).join("\n\n")}\n`;
}
