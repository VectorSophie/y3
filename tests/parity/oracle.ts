// The TypeScript engine behind the engine protocol (engine/lib/api): the same requests
// by name, answered in the same JSON. The OCaml engine is checked against these answers.
import { parseDocument, normalizeCellText } from "../../src/language/document-parser";
import { parseSentence } from "../../src/language/sentence-parser";
import { DeclarationError, parseForeignDeclaration, parseSignature, parseType, parseTypeDeclaration } from "../../src/language/declarations";

type Request = { op: string } & Record<string, unknown>;

const handlers: Record<string, (r: Request) => unknown> = {
  parseDocument: (r) => parseDocument(r.source as string),
  parseSentence: (r) => parseSentence(r.text as string),
  normalizeCellText: (r) => normalizeCellText(r.raw as string),
  parseType: (r) => attempt(parseType, r.text),
  parseSignature: (r) => attempt(parseSignature, r.text),
  parseTypeDeclaration: (r) => attempt(parseTypeDeclaration, r.text),
  parseForeignDeclaration: (r) => attempt(parseForeignDeclaration, r.text),
};

// A parse that may refuse: { ok, value } or { ok: false, message }.
function attempt<T>(parse: (text: string) => T, text: unknown) {
  try {
    return { ok: true, value: parse(text as string) };
  } catch (e) {
    if (e instanceof DeclarationError) return { ok: false, message: e.message };
    throw e;
  }
}

export const ops = Object.keys(handlers);

export function handle(request: Request): { result: unknown } | { error: string } {
  const h = handlers[request.op];
  if (!h) return { error: `unknown op ${request.op}` };
  try {
    return { result: h(request) };
  } catch (e) {
    return { error: String(e) };
  }
}

// JSON as the protocol writes it: bigints and the floats JSON cannot carry are tagged.
export function encode(value: unknown): string {
  return JSON.stringify(value, (_key, v) => {
    if (typeof v === "bigint") return { $bigint: v.toString() };
    if (typeof v === "number" && (!Number.isFinite(v) || Object.is(v, -0))) return { $number: Object.is(v, -0) ? "-0" : String(v) };
    return v;
  });
}
