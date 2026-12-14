import type { Span } from "../language/ast";
import type { CellIds } from "./identity";
import type { Compass, Relative, Turn } from "../space/orientation";
import type { Coordinate } from "../space/manifest";
import type { ConcreteValue } from "../semantics/values";
import type { NumericName, Type } from "../types/types";

// Y3's typed semantic IR (its HIR). Surface syntax ends at the sentence parser; this is
// what every later layer targets. Nouns are resolved to ids, every expression carries
// its type, and every node keeps the place it came from. Nothing here knows about
// Korean particles or tense morphology: tense has become the choice between ordinary
// statements (present) and Temporal* statements (past, future, cycles).

// Where a node came from: source text, plane and cell.
export type Provenance = {
  readonly span: Span;
  readonly plane: { readonly slot: number; readonly name: string | null }; // floor index; named plane, if referenced
  readonly cell: Coordinate;
  readonly source: string; // the cell's sentence as written
  readonly ids?: CellIds; // the cell's stable identities, when an editor model built the AST
};

export type NounId = number;
export type Noun = { readonly id: NounId; readonly name: string; type: Type };

export type Moment = "start" | "end"; // 처음, 끝 of the innermost iteration (or the run)

export type CallableId = string; // e.g. "std.io.println"
export type PlaneId = string; // a callable plane: "<module>.<plane>", e.g. "main.제곱"

export type Pattern =
  | { readonly kind: "wildcard" }
  | { readonly kind: "bind"; readonly local: string } // binds the matched value for the arm
  | { readonly kind: "literal"; readonly value: ConcreteValue }
  | { readonly kind: "variant"; readonly type: string; readonly variant: string; readonly fields: readonly Pattern[] }
  | { readonly kind: "record"; readonly type: string; readonly fields: readonly Pattern[] }; // declaration order

type Typed = { type: Type; readonly at: Provenance };

export type Expr = Typed &
  (
    // `declared`: the type a suffix gave a numeric literal (255u8); otherwise the
    // literal takes its type from context (an integer defaults to i64, a float to f64).
    | { readonly node: "Literal"; readonly value: ConcreteValue; readonly declared?: NumericName }
    | { readonly node: "LoadNoun"; readonly noun: NounId }
    | { readonly node: "LoadLocal"; readonly local: string } // a name bound by a pattern
    | { readonly node: "Add"; readonly left: Expr; readonly right: Expr }
    | { readonly node: "Sub"; readonly left: Expr; readonly right: Expr }
    | { readonly node: "Mul"; readonly left: Expr; readonly right: Expr }
    | { readonly node: "Div"; readonly left: Expr; readonly right: Expr }
    // Ordering of two numbers of one type, or two runes.
    | { readonly node: "Compare"; readonly op: "lt" | "le" | "gt" | "ge"; readonly left: Expr; readonly right: Expr }
    | { readonly node: "Eq"; readonly left: Expr; readonly right: Expr } // Eq<T>(T, T) -> Bool
    | { readonly node: "Not"; readonly operand: Expr }
    | { readonly node: "Call"; readonly callee: CallableId; readonly args: readonly Expr[] }
    // A call across the FFI boundary to an 외부 declaration (docs/spec/ffi.md).
    | { readonly node: "ForeignCall"; readonly foreign: string; readonly args: readonly Expr[] }
    | { readonly node: "TemporalAnchorRead"; readonly noun: NounId; readonly moment: Moment } // 처음의 N, 끝의 N
    // 갑 때의 N (next: false) and 다음 갑 때의 N (next: true): N at a named moment (experimental)
    | { readonly node: "TemporalMomentRead"; readonly noun: NounId; readonly moment: string; readonly next: boolean }
    // Algebraic data: build a variant (or a record, variant null), take a record field,
    // and match by pattern.
    | { readonly node: "Construct"; readonly typeName: string; readonly variant: string | null; readonly args: readonly Expr[] }
    | { readonly node: "Field"; readonly record: Expr; readonly field: string; index: number } // index: resolved by the checker
    | { readonly node: "Match"; readonly scrutinee: Expr; readonly arms: readonly { readonly pattern: Pattern; readonly body: Expr }[] }
    // A record with one field replaced: values are values, so this is a new record.
    | { readonly node: "SetField"; readonly record: Expr; readonly field: string; index: number; readonly value: Expr }
    // Arrays [T; N] and slices []T. An array literal owns new storage; a slice views it.
    | { readonly node: "ArrayLiteral"; readonly elements: readonly Expr[] }
    | { readonly node: "Index"; readonly base: Expr; readonly index: Expr } // an array's or a slice's element
    | { readonly node: "SetIndex"; readonly base: Expr; readonly index: Expr; readonly value: Expr } // a new array, one element replaced
    | { readonly node: "Slice"; readonly base: Expr; readonly from: Expr; readonly to: Expr } // elements [from, to) as a view
    | { readonly node: "Length"; readonly base: Expr }
  );

type Located = { readonly at: Provenance };

export type Stmt = Located &
  (
    | { readonly node: "StoreNoun"; readonly noun: NounId; readonly value: Expr }
    | { readonly node: "Eval"; readonly expr: Expr } // an expression for its effect (a call)
    | { readonly node: "Branch"; readonly condition: Expr; readonly then: Stmt } // falls through when false
    | { readonly node: "Move"; readonly relative: Relative }
    | { readonly node: "Turn"; readonly turn: Turn | null; readonly compass: Compass | null }
    | { readonly node: "FloorMove"; readonly delta: 1 | -1 }
    | { readonly node: "Anchor" }
    | { readonly node: "BackEdge" }
    | { readonly node: "End" }
    | { readonly node: "TemporalDeclare"; readonly noun: NounId } // N은 미정이다
    | { readonly node: "TemporalAssert"; readonly noun: NounId; readonly moment: "now" | "start"; readonly value: Expr } // past
    | { readonly node: "TemporalPromise"; readonly noun: NounId; readonly value: Expr } // future: due at the end of the iteration
    | { readonly node: "TemporalReceive"; readonly noun: NounId } // a value from later
    | { readonly node: "TemporalSend"; readonly noun: NounId } // back to the most recent receive
    | { readonly node: "TemporalFixedPoint" } // 처음은 끝이었다
    | { readonly node: "TemporalMark"; readonly moment: string } // 이때가 갑이다 (experimental)
    // N은 E보다 컸다 (experimental): `order` is the Compare it states; checked once both sides are known
    | { readonly node: "TemporalOrder"; readonly order: Expr & { readonly node: "Compare" } }
    // Calls to callable planes. A call allocates a frame: the caller's pose (position
    // and full orientation), the arguments as the callee's parameter nouns, and the
    // callee's locals. Returning restores the pose and writes the results to `results`
    // in the caller (fewer results than values: the rest are discarded).
    | { readonly node: "CallPlane"; readonly plane: PlaneId; readonly args: readonly Expr[]; readonly results: readonly NounId[] }
    | { readonly node: "Return"; readonly values: readonly Expr[] }
  );

export type ExprNode = Expr["node"];
export type StmtNode = Stmt["node"];

// Every expression directly inside a statement or expression.
export function childExprs(item: Stmt | Expr): Expr[] {
  switch (item.node) {
    case "StoreNoun":
    case "TemporalAssert":
    case "TemporalPromise":
      return [item.value];
    case "Eval":
      return [item.expr];
    case "CallPlane":
      return [...item.args];
    case "Return":
      return [...item.values];
    case "SetField":
      return [item.record, item.value];
    case "ArrayLiteral":
      return [...item.elements];
    case "Index":
      return [item.base, item.index];
    case "SetIndex":
      return [item.base, item.index, item.value];
    case "Slice":
      return [item.base, item.from, item.to];
    case "Length":
      return [item.base];
    case "Branch":
      return [item.condition];
    case "TemporalOrder":
      return [item.order];
    case "Add":
    case "Sub":
    case "Mul":
    case "Div":
    case "Compare":
    case "Eq":
      return [item.left, item.right];
    case "Not":
      return [item.operand];
    case "Call":
    case "ForeignCall":
    case "Construct":
      return [...item.args];
    case "Field":
      return [item.record];
    case "Match":
      return [item.scrutinee, ...item.arms.map((arm) => arm.body)];
    default:
      return [];
  }
}

// Visits a statement and everything inside it, depth first.
export function walk(stmt: Stmt, visit: (item: Stmt | Expr) => void): void {
  const go = (item: Stmt | Expr) => {
    visit(item);
    if (item.node === "Branch") go(item.then);
    for (const child of childExprs(item)) go(child);
  };
  go(stmt);
}
