(* A readable listing of typed HIR, one statement per cell, with its provenance. `y3 ir`
   prints it; the shape is for people, not a serialisation format. *)

open Hir

let p = Printf.sprintf
let list f items = String.concat ", " (List.map f items)

let rec pattern = function
  | Wildcard -> "_"
  | Bind l -> l
  | Literal v -> Value.show v
  | Variant { variant; fields = []; _ } -> variant
  | Variant { variant; fields; _ } -> p "%s(%s)" variant (list pattern fields)
  | Record { type_; fields } -> p "%s(%s)" type_ (list pattern fields)

let noun names id = p "%s#%d" (Option.value (List.assoc_opt id names) ~default:"?") id

let rec expr names (e : expr) =
  let sub = expr names and noun = noun names in
  let body =
    match e.node with
    | Literal { value; _ } -> Value.show value
    | Load_noun n -> noun n
    | Load_local l -> l
    | Anchor_read a -> p "TemporalAnchorRead(%s, %s)" (if a.start then "start" else "end") (noun a.noun)
    | Moment_read m -> p "TemporalMomentRead(%s%s, %s)" (if m.next then "다음 " else "") m.moment (noun m.noun)
    | Arith (op, l, r) -> p "%s(%s, %s)" (arith_node op) (sub l) (sub r)
    | Eq (l, r) -> p "Eq(%s, %s)" (sub l) (sub r)
    | Compare (op, l, r) -> p "%s(%s, %s)" (String.capitalize_ascii (Numeric.order_name op)) (sub l) (sub r)
    | Not o -> p "Not(%s)" (sub o)
    | Call c -> p "Call %s(%s)" c.callee (list sub c.args)
    | Foreign_call c -> p "ForeignCall %s(%s)" c.foreign (list sub c.args)
    | Construct c -> p "%s(%s)" (Option.value c.variant ~default:c.type_name) (list sub c.args)
    | Field f -> p "Field(%s, %s)" (sub f.record) f.field
    | Match m -> p "Match %s { %s }" (sub m.scrutinee) (String.concat "; " (List.map (fun (q, b) -> p "%s => %s" (pattern q) (sub b)) m.arms))
    | Set_field f -> p "SetField(%s, %s, %s)" (sub f.record) f.field (sub f.value)
    | Array_literal es -> p "[%s]" (list sub es)
    | Index i -> p "Index(%s, %s)" (sub i.base) (sub i.index)
    | Set_index i -> p "SetIndex(%s, %s, %s)" (sub i.base) (sub i.index) (sub i.value)
    | Slice s -> p "Slice(%s, %s, %s)" (sub s.base) (sub s.from) (sub s.to_)
    | Length b -> p "Length(%s)" (sub b)
  in
  p "%s : %s" body (Types.format e.ty)

let rec stmt names (s : stmt) =
  let expr = expr names and noun = noun names in
  let name = stmt_name s in
  match s.s with
  | Store_noun x -> p "StoreNoun %s ← %s" (noun x.noun) (expr x.value)
  | Eval e -> "Eval " ^ expr e
  | Branch b -> p "Branch %s → %s" (expr b.condition) (stmt names b.then_)
  | Move r -> "Move " ^ D.relative_name r
  | Turn { turn = Some t; _ } -> "Turn " ^ D.turn_name t
  | Turn { compass; _ } -> "Turn " ^ (match compass with Some c -> D.compass_name c | None -> "null")
  | Floor_move d -> "FloorMove " ^ if d > 0 then "+1" else "-1"
  | Temporal_mark m -> "TemporalMark " ^ m
  | Temporal_order o -> "TemporalOrder " ^ expr o
  | Anchor | Back_edge | End | Temporal_fixed_point -> name
  | Temporal_declare n | Temporal_receive n | Temporal_send n -> p "%s %s" name (noun n)
  | Temporal_assert a -> p "TemporalAssert %s%s = %s" (if a.start then "처음:" else "") (noun a.noun) (expr a.value)
  | Temporal_promise x -> p "TemporalPromise %s = %s" (noun x.noun) (expr x.value)
  | Call_plane c -> p "CallPlane %s(%s)%s" c.plane (list expr c.args) (if c.results = [] then "" else " → " ^ list noun c.results)
  | Return [] -> "Return"
  | Return values -> "Return " ^ list expr values

let body (b : Program.body) =
  let names = List.map (fun (n : noun) -> (n.id, n.name)) b.nouns in
  let key (s : Hir.stmt) = let x, y, z = s.at.cell in (z, y, x) in
  let line (s : Hir.stmt) =
    let x, y, z = s.at.cell in
    p "(%d,%d,%d) %s%d:%d  %s" x y z (match s.at.plane_name with Some n -> p ":%s: " n | None -> "") s.at.span.start.line s.at.span.start.column (stmt names s)
  in
  let stmts = List.stable_sort (fun a b -> compare (key a) (key b)) (List.map snd b.cells) in
  String.concat "\n" (List.map line stmts @ ("nouns:" :: List.map (fun (n : noun) -> p "  %s#%d : %s" n.name n.id (Types.format n.ty)) b.nouns)) ^ "\n"

(* The main volume, then each callable plane under its signature. *)
let program (program : Program.t) =
  let procedure (_, (q : Program.procedure)) =
    let results = match q.results with [] -> "" | [ t ] -> " → " ^ Types.format t | ts -> p " → (%s)" (list (fun t -> Types.format t) ts) in
    p "%s(%s)%s\n%s" q.id (list (fun (n, name, ty) -> p "%s#%d: %s" name n (Types.format ty)) q.params) results (body q.body)
  in
  String.concat "\n" (body program.main :: List.map procedure program.procedures)
