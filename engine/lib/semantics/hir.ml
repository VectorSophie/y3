(* Y3's typed semantic IR (its HIR). Surface syntax ends at the sentence parser; this is
   what every later layer targets. Nouns are resolved to ids, every expression carries its
   type, and every node keeps the place it came from. Nothing here knows about particles
   or tense morphology: tense has become the choice between ordinary statements (present)
   and Temporal_* statements (past, future, cycles). *)

open Y3_syntax
module D = Direction

(* Where a node came from: source text, plane and cell. *)
type provenance = {
  span : Ast.span;
  slot : int;  (** floor index *)
  plane_name : string option;  (** named plane, if referenced *)
  cell : int * int * int;
  source : string;  (** the cell's sentence as written *)
  ids : Ids.cell option;  (** the cell's stable identities, from an editor model *)
}

type noun_id = int
type noun = { id : noun_id; name : string; mutable ty : Types.t }

type pattern =
  | Wildcard
  | Bind of string
  | Literal of Value.t
  | Variant of { type_ : string; variant : string; fields : pattern list }
  | Record of { type_ : string; fields : pattern list }  (** declaration order *)

type expr = { mutable ty : Types.t; at : provenance; node : node }

and node =
  | Literal of { value : Value.t; declared : string option  (** a numeric suffix: 255u8 *) }
  | Load_noun of noun_id
  | Load_local of string  (** a name bound by a pattern *)
  | Arith of Numeric.arith * expr * expr  (** Add, Sub, Mul, Div *)
  | Compare of Numeric.order * expr * expr
  | Eq of expr * expr
  | Not of expr
  | Call of { callee : string; args : expr list }
  | Foreign_call of { foreign : string; args : expr list }
  | Anchor_read of { noun : noun_id; start : bool }  (** 처음의 N (start), 끝의 N *)
  | Moment_read of { noun : noun_id; moment : string; next : bool }
  | Construct of { type_name : string; variant : string option; args : expr list }
  | Field of { record : expr; field : string; mutable index : int }
  | Match of { scrutinee : expr; arms : (pattern * expr) list }
  | Set_field of { record : expr; field : string; mutable index : int; value : expr }
  | Array_literal of expr list
  | Index of { base : expr; index : expr }
  | Set_index of { base : expr; index : expr; value : expr }
  | Slice of { base : expr; from : expr; to_ : expr }
  | Length of expr

type stmt = { at : provenance; s : stmt_node }

and stmt_node =
  | Store_noun of { noun : noun_id; value : expr }
  | Eval of expr
  | Branch of { condition : expr; then_ : stmt }  (** falls through when false *)
  | Move of D.relative
  | Turn of { turn : D.turn option; compass : D.compass option }
  | Floor_move of int
  | Anchor
  | Back_edge
  | End
  | Temporal_declare of noun_id
  | Temporal_assert of { noun : noun_id; start : bool; value : expr }  (** moment "start" or "now" *)
  | Temporal_promise of { noun : noun_id; value : expr }
  | Temporal_receive of noun_id
  | Temporal_send of noun_id
  | Temporal_fixed_point
  | Temporal_mark of string
  | Temporal_order of expr  (** a Compare, checked once both sides are known *)
  | Call_plane of { plane : string; args : expr list; results : noun_id list }
  | Return of expr list

let arith_node = function Numeric.Add -> "Add" | Sub -> "Sub" | Mul -> "Mul" | Div -> "Div" | Rem -> "Rem"

let stmt_name s =
  match s.s with
  | Store_noun _ -> "StoreNoun" | Eval _ -> "Eval" | Branch _ -> "Branch" | Move _ -> "Move" | Turn _ -> "Turn" | Floor_move _ -> "FloorMove"
  | Anchor -> "Anchor" | Back_edge -> "BackEdge" | End -> "End" | Temporal_declare _ -> "TemporalDeclare" | Temporal_assert _ -> "TemporalAssert"
  | Temporal_promise _ -> "TemporalPromise" | Temporal_receive _ -> "TemporalReceive" | Temporal_send _ -> "TemporalSend"
  | Temporal_fixed_point -> "TemporalFixedPoint" | Temporal_mark _ -> "TemporalMark" | Temporal_order _ -> "TemporalOrder"
  | Call_plane _ -> "CallPlane" | Return _ -> "Return"

let expr_name e =
  match e.node with
  | Literal _ -> "Literal" | Load_noun _ -> "LoadNoun" | Load_local _ -> "LoadLocal" | Arith (op, _, _) -> arith_node op | Compare _ -> "Compare" | Eq _ -> "Eq" | Not _ -> "Not"
  | Call _ -> "Call" | Foreign_call _ -> "ForeignCall" | Anchor_read _ -> "TemporalAnchorRead" | Moment_read _ -> "TemporalMomentRead" | Construct _ -> "Construct"
  | Field _ -> "Field" | Match _ -> "Match" | Set_field _ -> "SetField" | Array_literal _ -> "ArrayLiteral" | Index _ -> "Index" | Set_index _ -> "SetIndex"
  | Slice _ -> "Slice" | Length _ -> "Length"

(* Every expression directly inside a statement or expression. *)
let stmt_children s =
  match s.s with
  | Store_noun { value; _ } | Temporal_assert { value; _ } | Temporal_promise { value; _ } -> [ value ]
  | Eval e -> [ e ]
  | Call_plane { args; _ } -> args
  | Return vs -> vs
  | Branch { condition; _ } -> [ condition ]
  | Temporal_order o -> [ o ]
  | _ -> []

let expr_children e =
  match e.node with
  | Set_field { record; value; _ } -> [ record; value ]
  | Array_literal es -> es
  | Index { base; index } -> [ base; index ]
  | Set_index { base; index; value } -> [ base; index; value ]
  | Slice { base; from; to_ } -> [ base; from; to_ ]
  | Length b -> [ b ]
  | Arith (_, l, r) | Compare (_, l, r) | Eq (l, r) -> [ l; r ]
  | Not o -> [ o ]
  | Call { args; _ } | Foreign_call { args; _ } | Construct { args; _ } -> args
  | Field { record; _ } -> [ record ]
  | Match { scrutinee; arms } -> scrutinee :: List.map snd arms
  | _ -> []
