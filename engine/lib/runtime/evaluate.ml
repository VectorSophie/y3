(* Evaluation of typed HIR expressions. A value is concrete, or (bigint and Text only) a
   symbolic term the temporal store settles later. Everything that touches nouns, time or
   effects goes through the runtime core. *)

open Y3_semantics
module C = Core

let broken what = failwith (what ^ "; the type checker should have caught this")

(* ---- Operations: one step of evaluation on concrete values, shared by the interpreter and
   the bytecode VM, which call them in the same order. Checks that can FAULT happen inside
   them, at the same point for both. *)
module Ops = struct
  let sequence v = match Value.elements v with Some e -> Array.of_list e | None -> broken "an array or slice was expected"

  (* A checked position: an element index (below [length]), or a slice bound (up to it). *)
  let position v length what =
    match v with
    | Value.Int z ->
        let limit = if what = `Element then length - 1 else length in
        if Z.sign z < 0 || Z.gt z (Z.of_int limit) then
          Fault.fault "%s %s is out of range for %d element%s" (if what = `Element then "index" else "slice bound") (Z.to_string z) length (if length = 1 then "" else "s");
        Z.to_int z
    | _ -> broken "an Int index was expected"

  (* A literal at its type: a float literal is rounded to the type's width. *)
  let literal v (ty : Types.t) = match (v, ty) with Value.Float (f, _), Prim "f32" -> Value.float ~width:32 f | _ -> v
  let not_ v = Value.Bool (not (v = Value.Bool true))
  let eq a b = Value.Bool (Value.same a b)
  let order op a b = Value.Bool (Numeric.order op a b)
  let construct type_ variant fields = Value.Data { type_; variant; fields }

  let field record index name =
    match record with Value.Data d when index >= 0 && index < List.length d.fields -> List.nth d.fields index | _ -> broken (Printf.sprintf "no field '%s'" name)

  (* A record field write: the record is checked before the new value is evaluated. *)
  let check_field record index name = ignore (field record index name)
  let set_field record index value = match record with Value.Data d -> Value.Data { d with fields = List.mapi (fun i f -> if i = index then value else f) d.fields } | _ -> broken "a record was expected"
  let array elements = Value.Array (Array.of_list elements)

  (* An element read: the position is checked once both operands are known. *)
  let index base i = let e = sequence base in e.(position i (Array.length e) `Element)

  (* An element write: the base, then the position (before the new value is evaluated). *)
  let check_writable = function Value.Array _ | Value.List _ -> () | _ -> broken "only an array's or a list's element can be written"
  let write_position base i = Value.Int (Z.of_int (position i (Array.length (sequence base)) `Element))

  let set_index base at value =
    let at = match at with Value.Int z -> Z.to_int z | _ -> 0 in
    match base with
    | Value.Array a -> let a = Array.copy a in a.(at) <- value; Value.Array a
    | Value.List l -> Value.List (List.mapi (fun i x -> if i = at then value else x) l)
    | _ -> broken "only an array's or a list's element can be written"

  (* Slice bounds are checked one at a time, as each is evaluated. *)
  let slice_bound base bound = Value.Int (Z.of_int (position bound (Array.length (sequence base)) `Bound))

  let slice base from to_ =
    let n = function Value.Int z -> Z.to_int z | _ -> 0 in
    let a = n from and b = n to_ in
    if a > b then Fault.fault "a slice cannot start at %d and end at %d" a b;
    (* A view of the same storage: a slice of a slice still views the array. *)
    let storage, offset = match base with Value.Slice s -> (s.storage, s.start) | Value.Array e -> (e, 0) | _ -> ([||], 0) in
    Value.Slice { storage; start = offset + a; length = b - a }

  let length base = Value.Int (Z.of_int (Array.length (sequence base)))
end

(* Matches a value against a pattern, adding bound locals to [bound]; None when it does not
   match. *)
let match_pattern pattern value bound =
  let bound = ref bound in
  let rec go (p : Hir.pattern) (v : Value.t) =
    match p with
    | Wildcard -> true
    | Bind l -> bound := (l, v) :: List.remove_assoc l !bound; true
    | Literal x -> Value.same x v
    | Variant { type_; variant; fields } -> ( match v with Data d when d.type_ = type_ && d.variant = Some variant -> all fields d.fields | _ -> false)
    | Record { type_; fields } -> ( match v with Data d when d.type_ = type_ -> all fields d.fields | _ -> false)
  and all ps fs = List.length fs >= List.length ps && List.for_all2 go ps (List.filteri (fun i _ -> i < List.length ps) fs) in
  if go pattern value then Some !bound else None

(* A built-in call, once its arguments are evaluated: output takes its value as it is (it may
   be symbolic); everything else needs every argument now, in order. *)
let call_builtin rt callee args (types : Callable.types) =
  let target = Standard_library.find callee in
  match target.body with
  | Output newline -> C.output rt (List.hd args) newline; C.Concrete Value.Unit
  | Pure apply -> let values = List.map (fun a -> C.now_value rt a (Printf.sprintf "'%s %s'" target.namespace target.name)) args in C.Concrete (apply values types)
  | Effect _ -> let values = List.map (fun a -> C.now_value rt a (Printf.sprintf "'%s %s'" target.namespace target.name)) args in C.Concrete (C.call_effect rt target values types)

let rec evaluate rt ?(locals = []) (e : Hir.expr) : C.value =
  let sub x = evaluate rt ~locals x in
  let needed x purpose = C.now_value rt (sub x) purpose in
  let concrete v = C.Concrete v in
  match e.node with
  | Literal { value; _ } -> concrete (Ops.literal value e.ty)
  | Load_noun n -> C.bound rt n
  | Load_local l -> ( match List.assoc_opt l locals with Some v -> concrete v | None -> broken (Printf.sprintf "'%s' is not bound" l))
  | Anchor_read { noun; start } -> C.anchor_read rt noun start
  | Moment_read { noun; moment; next } -> C.moment_read rt noun moment next
  | Arith (op, l, r) -> let left = sub l in C.arithmetic rt op (Numeric.numeric_type e.ty) left (sub r)
  | Compare (op, l, r) -> let left = needed l "this comparison" in concrete (Ops.order op left (needed r "this comparison"))
  | Eq (l, r) -> let left = needed l "this comparison" in concrete (Ops.eq left (needed r "this comparison"))
  | Not o -> concrete (Ops.not_ (needed o "this negation"))
  | Call { callee; args } -> let values = List.map sub args in call_builtin rt callee values { args = List.map (fun (a : Hir.expr) -> a.ty) args; result_type = e.ty }
  | Foreign_call { foreign; args } -> let values = List.map (fun a -> needed a (C.foreign_label foreign)) args in concrete (C.foreign rt foreign values)
  | Construct { type_name; variant; args } -> concrete (Ops.construct type_name variant (List.map (fun a -> needed a "a data value") args))
  | Field { record; field; index } -> concrete (Ops.field (needed record "a field") index field)
  | Set_field { record; field; index; value } ->
      let r = needed record "a field" in
      Ops.check_field r index field;
      concrete (Ops.set_field r index (needed value "a data value"))
  | Array_literal es -> concrete (Ops.array (List.map (fun x -> needed x "an array") es))
  | Index { base; index } -> let b = needed base "an element" in concrete (Ops.index b (needed index "an index"))
  | Set_index { base; index; value } ->
      let b = needed base "an element" in
      Ops.check_writable b;
      let at = Ops.write_position b (needed index "an index") in
      concrete (Ops.set_index b at (needed value "an array"))
  | Slice { base; from; to_ } ->
      let b = needed base "a slice" in
      let a = Ops.slice_bound b (needed from "a slice") in
      let z = Ops.slice_bound b (needed to_ "a slice") in
      concrete (Ops.slice b a z)
  | Length b -> concrete (Ops.length (needed b "a length"))
  | Match { scrutinee; arms } -> (
      let s = needed scrutinee "a match" in
      match List.find_map (fun (p, body) -> Option.map (fun bound -> (bound, body)) (match_pattern p s locals)) arms with
      | Some (bound, body) -> evaluate rt ~locals:bound body
      | None -> broken "no arm matched")
