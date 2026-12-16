(* The type checker. It walks the HIR once, in source order, unifying as it goes, then
   writes the solved type onto every expression and noun. Inference is local and
   first-order: a noun has one type for the whole program, fixed by whatever first pins it
   down, and every later use must agree. Nothing converts implicitly.

   Temporal unknowns are not its business, except for one rule: a temporal value must be
   bigint or Text, the two sorts the temporal solver understands. *)

open Y3_syntax
open Hir
module U = Types.Unifier

let mismatch = "Y3Y001"
let arity = "Y3Y003"
let not_temporal = "Y3Y004"
let not_exhaustive = "Y3Y005"
let unknown = "Y3Y006"
let duplicate_binding = "Y3Y007"
let unreachable_arm = "Y3Y008"
let return_outside = "Y3C001"
let literal_range = "Y3N001"
let not_a_key = "Y3N002"

(* What a body's checker knows beyond its own nouns: the callable planes it can call, what it
   returns itself (None for the main volume), and the 외부 declarations. *)
type plane_signature = { pname : string; params : Types.t list; results : Types.t list }
type context = { planes : (string * plane_signature) list; results : Types.t list option; foreign : (string * Ffi.decl) list }

let main_context = { planes = []; results = None; foreign = [] }

(* Pattern-matrix analysis (Maranget, "Warnings for pattern matching"). A constructor is a
   variant, a record, 참/거짓 or (); numbers and Text have infinitely many literals, so only a
   catch-all covers them. Binds count as wildcards. *)
type ctor = { key : string; label : string; fields : Types.t list }

let open_ = Types.Var (-1) (* a column whose type has no finite constructor set *)

let head_key = function
  | None | Some (Wildcard | Bind _) -> None
  | Some (Variant { variant; _ }) -> Some variant
  | Some (Record { type_; _ }) -> Some type_
  | Some (Literal (Bool b)) -> Some (if b then "참" else "거짓")
  | Some (Literal Unit) -> Some "()"
  | Some (Literal (Int z)) -> Some ("literal int " ^ Z.to_string z)
  | Some (Literal (Text t)) -> Some ("literal text " ^ Y3_text.Unicode.json_quote t)
  | Some (Literal (Rune r)) -> Some ("literal rune " ^ string_of_int r)
  | Some (Literal _) -> Some "literal ?"

let head_fields = function Variant { fields; _ } | Record { fields; _ } -> fields | _ -> []
let first = function x :: _ -> Some x | [] -> None
let wilds n = List.init n (fun _ -> Wildcard)

(* Rows that can still match once the first column is the constructor [key]. *)
let specialize rows key n =
  List.concat_map
    (fun row ->
      let head = first row and rest = match row with _ :: r -> r | [] -> [] in
      match head_key head with None -> [ wilds n @ rest ] | Some k when k = key -> [ head_fields (Option.get head) @ rest ] | Some _ -> [])
    rows

(* Rows that match whatever the first column holds, without it. *)
let default_rows rows = List.filter_map (fun row -> if head_key (first row) = None then Some (match row with _ :: r -> r | [] -> []) else None) rows
let heads rows = List.map (fun row -> head_key (first row)) rows
let render c args = if c.fields = [] then c.label else c.label ^ "(" ^ String.concat ", " args ^ ")"

type temporal_use = { tnoun : noun_id; tat : provenance; what : string }

type t = {
  u : U.t;
  table : Types.Table.t;
  context : context;
  nouns : noun list;
  mutable diagnostics : Diagnostic.t list;  (** newest first *)
  noun_types : (noun_id, Types.t) Hashtbl.t;
  origins : (noun_id, provenance) Hashtbl.t;  (** where a noun's type was first pinned *)
  mutable exprs : expr list;
  mutable temporal : temporal_use list;  (** newest first *)
  mutable locals : (string * Types.t) list ref list;  (** innermost first *)
  reported : (string, unit) Hashtbl.t;
  mutable literals : (Z.t * Types.t * provenance) list;  (** range-checked at the end; newest first *)
  mutable keys : (Types.t * provenance * string) list;  (** must be key types; newest first *)
}

let create ?(context = main_context) nouns table =
  { u = U.create (); table; context; nouns; diagnostics = []; noun_types = Hashtbl.create 32; origins = Hashtbl.create 32; exprs = []; temporal = []; locals = [];
    reported = Hashtbl.create 32; literals = []; keys = [] }

let diagnostics c = List.rev c.diagnostics
let count c = List.length c.diagnostics

let report ?(severity = Diagnostic.Error) c code (at : provenance) message =
  let key = Printf.sprintf "%d:%d:%s:%s" at.span.start.line at.span.start.column code message in
  if not (Hashtbl.mem c.reported key) then begin
    Hashtbl.add c.reported key ();
    c.diagnostics <- { path = None; code; severity; message = Printf.sprintf "[%s] %s" at.source message; span = at.span } :: c.diagnostics
  end

let name c id = match List.find_opt (fun (n : noun) -> n.id = id) c.nouns with Some n -> n.name | None -> "#" ^ string_of_int id

let noun_type c id =
  match Hashtbl.find_opt c.noun_types id with
  | Some t -> t
  | None -> let t = U.fresh c.u in Hashtbl.replace c.noun_types id t; t

let show c t = U.describe c.u t
let plural n = if n = 1 then "" else "s"

(* The noun must have this type. *)
let noun c id found (at : provenance) =
  let expected = noun_type c id in
  let before = show c expected in
  match U.unify c.u expected found with
  | Some _ ->
      let since = match Hashtbl.find_opt c.origins id with Some (o : provenance) -> Printf.sprintf " since [%s] (line %d)" o.source o.span.start.line | None -> "" in
      report c mismatch at (Printf.sprintf "'%s' holds %s%s, not %s" (name c id) before since (show c found))
  | None ->
      if (not (Hashtbl.mem c.origins id)) && ((match U.resolve c.u expected with Types.Var _ -> false | _ -> true) || U.kind_of c.u expected <> None) then
        Hashtbl.replace c.origins id at

let expect c expected found at what =
  if U.unify c.u expected found <> None then report c mismatch at (Printf.sprintf "%s must be %s, not %s" what (show c expected) (show c found))

(* A callable plane's parameter: its type comes from the signature. *)
let param c id ty = Hashtbl.replace c.noun_types id ty

let literal_type ?declared c (value : Value.t) at =
  match value with
  | Int z ->
      (* An integer literal takes its type from context (i64 by default) and must fit it. *)
      let ty = match declared with Some d -> Types.Prim d | None -> U.fresh ~kind:Types.Integer c.u in
      c.literals <- (z, ty, at) :: c.literals;
      ty
  | Float _ -> ( match declared with Some d -> Types.Prim d | None -> U.fresh ~kind:Types.Float c.u)
  | Rune _ -> Types.rune
  | Text _ -> Types.text
  | Bool _ -> Types.bool
  | Unit -> Types.unit
  | _ -> report c unknown at "data values are built with Construct or ArrayLiteral, not written as literals"; U.fresh c.u

let rec expr c e =
  let ty = infer c e in
  e.ty <- ty;
  c.exprs <- e :: c.exprs;
  ty

and infer c e =
  match e.node with
  | Literal { value; declared } -> literal_type ?declared c value e.at
  | Load_noun n -> noun_type c n
  | Anchor_read { noun = n; start } ->
      if not start then c.temporal <- { tnoun = n; tat = e.at; what = "끝의" } :: c.temporal;
      noun_type c n
  | Moment_read { noun = n; moment; next } ->
      if next then c.temporal <- { tnoun = n; tat = e.at; what = Printf.sprintf "다음 %s 때의" moment } :: c.temporal;
      noun_type c n
  | Load_local l -> (
      match List.find_map (fun frame -> List.assoc_opt l !frame) c.locals with
      | Some t -> t
      | None -> report c unknown e.at (Printf.sprintf "'%s' is not bound here" l); U.fresh c.u)
  | Arith (_, l, r) ->
      (* Both sides one numeric type: no widening, no mixing of integers and floats. *)
      let left = expr c l in
      let right = expr c r in
      if U.unify c.u left right <> None then
        report c mismatch e.at (Printf.sprintf "arithmetic needs two values of one type, not %s and %s; convert one explicitly ('변환 …')" (show c left) (show c right))
      else if not (U.constrain c.u left Types.Number) then report c mismatch e.at (Printf.sprintf "arithmetic needs numbers, not %s" (show c left));
      left
  | Compare (_, l, r) ->
      let left = expr c l in
      let right = expr c r in
      if U.unify c.u left right <> None then
        report c mismatch e.at (Printf.sprintf "cannot order %s against %s; convert one explicitly ('변환 …')" (show c left) (show c right))
      else if Types.format (U.resolve c.u left) <> "Rune" && not (U.constrain c.u left Types.Number) then
        report c mismatch e.at (Printf.sprintf "only numbers and runes are ordered, not %s" (show c left));
      Types.bool
  | Eq (l, r) ->
      let left = expr c l in
      let right = expr c r in
      if U.unify c.u left right <> None then report c mismatch e.at (Printf.sprintf "cannot compare %s with %s" (show c left) (show c right));
      Types.bool
  | Not o -> expect c Types.bool (expr c o) e.at "a negation"; Types.bool
  | Call { callee; args } -> call c e callee args
  | Foreign_call { foreign; args } -> (
      (* A foreign signature is monomorphic: exactly the declared FFI types. *)
      let types = List.map (expr c) args in
      match List.assoc_opt foreign c.context.foreign with
      | None -> report c unknown e.at (Printf.sprintf "unknown foreign function '%s'" foreign); U.fresh c.u
      | Some d ->
          let params, result = Ffi.y3_signature d in
          let label = Printf.sprintf "'%s %s'" d.library d.name in
          let n = List.length params in
          if List.length types <> n then report c arity e.at (Printf.sprintf "%s takes %d argument%s, not %d" label n (plural n) (List.length types))
          else List.iteri (fun i (p, a) -> expect c p a e.at (Printf.sprintf "argument %d of %s" (i + 1) label)) (List.combine params types);
          result)
  | Construct { type_name; variant; args } -> construct c e type_name variant args
  | Field { record; field = f; _ } -> field c e record f
  | Match { scrutinee; arms } -> match_ c e scrutinee arms
  | Set_field { record; field = f; value; _ } ->
      let ft = field c e record f in
      expect c ft (expr c value) e.at (Printf.sprintf "the new '%s'" f);
      U.resolve c.u record.ty
  | Array_literal es ->
      let element = U.fresh c.u in
      List.iter (fun x -> expect c element (expr c x) e.at "every element of an array") es;
      Types.Array (element, List.length es)
  | Index { base; index } ->
      let b = sequence c base e.at "an element" ~lists:true in
      expect c Types.i64 (expr c index) e.at "an index";
      (match b with Some (_, el) -> el | None -> U.fresh c.u)
  | Set_index { base; index; value } ->
      let b = sequence c base e.at "an element" ~lists:true in
      expect c Types.i64 (expr c index) e.at "an index";
      let v = expr c value in
      (match b with
      | Some (`Slice, _) -> report c mismatch e.at (Printf.sprintf "a slice (%s) is a view of an array; write the element through the array" (show c base.ty))
      | _ -> ());
      (match b with Some (_, el) -> expect c el v e.at "the new element" | None -> ());
      U.resolve c.u base.ty
  | Slice { base; from; to_ } ->
      let b = sequence c base e.at "a slice" in
      expect c Types.i64 (expr c from) e.at "where a slice starts";
      expect c Types.i64 (expr c to_) e.at "where a slice ends";
      Types.Slice (match b with Some (_, el) -> el | None -> U.fresh c.u)
  | Length b -> ignore (sequence c b e.at "a length"); Types.i64

(* An array or slice operand (or, for an element, a List), whose type must be known here. *)
and sequence ?(lists = false) c e at what =
  match U.resolve c.u (expr c e) with
  | Types.Array (el, _) -> Some (`Array, el)
  | Types.Slice el -> Some (`Slice, el)
  | Types.Named ("List", el :: _) when lists -> Some (`List, el)
  | t ->
      report c mismatch at (Printf.sprintf "%s needs an array%s whose type is known here, not %s" what (if lists then ", a slice or a List" else " or a slice") (Types.format t));
      None

and call c e callee args =
  let target = Standard_library.find callee in
  let label = Printf.sprintf "'%s %s'" target.namespace target.name in
  let s = target.signature in
  let params = U.instantiate c.u s.type_params in
  List.iter
    (fun (n, bound) ->
      let t = List.assoc n params in
      match bound with
      | Callable.Key -> c.keys <- (t, e.at, label) :: c.keys
      | Callable.Kind k ->
          if not (U.constrain c.u t k) then report c mismatch e.at (Printf.sprintf "%s needs %s, not %s" label (if k = Types.Integer then "an integer" else "a " ^ Types.kind_name k) (show c t)))
    s.bounds;
  let fixed = List.map (Types.substitute params) s.params in
  let types = List.map (expr c) args in
  let nf = List.length fixed and na = List.length types in
  (* After the fixed parameters: any number of T ("same"), or of any types ("any"). *)
  let expected =
    match s.rest with
    | None -> fixed
    | Some rest -> fixed @ List.filteri (fun i _ -> i >= nf) types |> List.mapi (fun i t -> if i < nf then t else if rest = `Same then List.assoc "T" params else U.fresh c.u)
  in
  if na <> List.length expected || na < nf then
    report c arity e.at (Printf.sprintf "%s takes %s%d argument%s, not %d" label (if s.rest <> None then "at least " else "") nf (plural nf) na)
  else List.iteri (fun i (x, a) -> expect c x a e.at (Printf.sprintf "argument %d of %s" (i + 1) label)) (List.combine expected types);
  (* A literal template is checked here; any other when it runs. *)
  (match (callee, args) with
  | "std.io.format", { node = Literal { value = Text tpl; _ }; _ } :: _ -> (
      match Standard_library.template_parts tpl with
      | None -> report c arity e.at "a template's lone '{' or '}' must be doubled ('{{', '}}')"
      | Some parts ->
          if List.length parts - 1 <> na - 1 then
            report c arity e.at (Printf.sprintf "the template has %d '{}' for %d value%s" (List.length parts - 1) (na - 1) (if na = 2 then "" else "s")))
  | _ -> ());
  Types.substitute params s.result

and construct c e type_name variant args =
  let types = List.map (expr c) args in
  match Types.Table.get c.table type_name with
  | None -> report c unknown e.at (Printf.sprintf "unknown type '%s'" type_name); U.fresh c.u
  | Some def -> (
      let dparams = Types.def_params def in
      let params = U.instantiate c.u dparams in
      let result = Types.named (Types.def_name def) (List.map (fun p -> List.assoc p params) dparams) in
      let fields =
        match def with
        | Types.Sum d -> (
            match List.find_opt (fun (v : Types.variant) -> Some v.vname = variant) d.variants with
            | Some v -> Some v.vfields
            | None ->
                report c unknown e.at
                  (Printf.sprintf "'%s' has no variant '%s'; it has %s" d.name (Option.value variant ~default:"null") (String.concat ", " (List.map (fun (v : Types.variant) -> v.vname) d.variants)));
                None)
        | Types.Product d ->
            if variant <> None then report c unknown e.at (Printf.sprintf "'%s' is a record, not a sum; it has no variants" d.name);
            Some (List.map (fun (f : Types.field) -> f.ftype) d.fields)
        | Types.Opaque d -> report c unknown e.at (Printf.sprintf "'%s' values are made by the standard library, not constructed" d.name); None
      in
      match fields with
      | None -> result
      | Some fields ->
          let label = Option.value variant ~default:(Types.def_name def) in
          let n = List.length fields in
          if List.length types <> n then report c arity e.at (Printf.sprintf "'%s' has %d field%s, not %d" label n (plural n) (List.length types))
          else List.iteri (fun i (f, a) -> expect c (Types.substitute params f) a e.at (Printf.sprintf "field %d of '%s'" (i + 1) label)) (List.combine fields types);
          result)

and field c e record f =
  let rt = U.resolve c.u (expr c record) in
  match (rt, match rt with Types.Named (n, _) -> Types.Table.get c.table n | _ -> None) with
  | Types.Named (_, args), Some (Types.Product d) -> (
      match List.find_index (fun (x : Types.field) -> x.fname = f) d.fields with
      | None ->
          report c unknown e.at (Printf.sprintf "'%s' has no field '%s'; it has %s" d.name f (String.concat ", " (List.map (fun (x : Types.field) -> x.fname) d.fields)));
          U.fresh c.u
      | Some i ->
          (match e.node with Field r -> r.index <- i | Set_field r -> r.index <- i | _ -> ());
          Types.substitute (List.combine d.params args) (List.nth d.fields i).ftype)
  | _ -> report c unknown e.at (Printf.sprintf "a field needs a record whose type is known here, not %s" (Types.format rt)); U.fresh c.u

and match_ c e scrutinee arms =
  let st = expr c scrutinee in
  let result = U.fresh c.u in
  let well_typed = ref true in
  List.iter
    (fun (p, body) ->
      c.locals <- ref [] :: c.locals;
      let before = count c in
      pattern c p st e.at;
      well_typed := !well_typed && count c = before;
      expect c result (expr c body) body.at "every arm of a match";
      c.locals <- List.tl c.locals)
    arms;
  (* Coverage is only meaningful for well-typed patterns. *)
  if !well_typed then coverage c e arms st;
  result

and pattern c p ty at =
  match p with
  | Wildcard -> ()
  | Bind l ->
      (* Each arm has its own scope, so a name already in it was bound by this pattern. *)
      let scope = List.hd c.locals in
      if List.mem_assoc l !scope then report c duplicate_binding at (Printf.sprintf "'%s' is bound twice in one pattern; each name may be bound once" l)
      else scope := (l, ty) :: !scope
  | Literal v -> expect c ty (literal_type c v at) at "a pattern"
  | Variant { type_; fields = subs; _ } | Record { type_; fields = subs } -> (
      match Types.Table.get c.table type_ with
      | None -> report c unknown at (Printf.sprintf "unknown type '%s'" type_)
      | Some def -> (
          let dparams = Types.def_params def in
          let params = U.instantiate c.u dparams in
          expect c ty (Types.named (Types.def_name def) (List.map (fun x -> List.assoc x params) dparams)) at "a pattern";
          let fields =
            match (p, def) with
            | Variant { variant; _ }, _ -> (
                match def with
                | Types.Sum d -> ( match List.find_opt (fun (v : Types.variant) -> v.vname = variant) d.variants with Some v -> Ok v.vfields | None -> Error (Printf.sprintf "'%s' has no variant '%s'" d.name variant))
                | _ -> Error (Printf.sprintf "'%s' has no variant '%s'" (Types.def_name def) variant))
            | _, Types.Product d -> Ok (List.map (fun (f : Types.field) -> f.ftype) d.fields)
            | _ -> Error (Printf.sprintf "'%s' is a sum; match its variants" (Types.def_name def))
          in
          match fields with
          | Error m -> report c unknown at m
          | Ok fields ->
              let label = match p with Variant { variant; _ } -> variant | _ -> Types.def_name def in
              if List.length fields <> List.length subs then
                report c arity at (Printf.sprintf "a pattern for '%s' needs %d fields, not %d" label (List.length fields) (List.length subs))
              else List.iter2 (fun sub f -> pattern c sub (Types.substitute params f) at) subs fields))

(* The constructors of a type, or None when it has too many to list (Int, Text) or is not
   known here. *)
and ctors_of c ty =
  match U.resolve c.u ty with
  | Types.Prim "Bool" -> Some [ { key = "참"; label = "참"; fields = [] }; { key = "거짓"; label = "거짓"; fields = [] } ]
  | Types.Prim "Unit" -> Some [ { key = "()"; label = "()"; fields = [] } ]
  | Types.Named (n, targs) -> (
      match Types.Table.get c.table n with
      | None | Some (Types.Opaque _) -> None
      | Some def ->
          let args = List.mapi (fun i p -> (p, Option.value (List.nth_opt targs i) ~default:open_)) (Types.def_params def) in
          match def with
          | Types.Product d -> Some [ { key = d.name; label = d.name; fields = List.map (fun (f : Types.field) -> Types.substitute args f.ftype) d.fields } ]
          | Types.Sum d -> Some (List.map (fun (v : Types.variant) -> { key = v.vname; label = v.vname; fields = List.map (Types.substitute args) v.vfields }) d.variants)
          | Types.Opaque _ -> None)
  | _ -> None

(* Whether the pattern vector q matches some value that no row matches. *)
and useful c rows q types =
  match (q, types) with
  | [], _ | _, [] -> rows = []
  | p :: qs, t :: rest -> (
      let ctors = ctors_of c t in
      match head_key (Some p) with
      | Some key ->
          let fields = head_fields p in
          let field_types =
            match Option.bind ctors (List.find_opt (fun x -> x.key = key)) with Some x -> x.fields | None -> List.map (fun _ -> open_) fields
          in
          useful c (specialize rows key (List.length fields)) (fields @ qs) (field_types @ rest)
      | None -> (
          (* Split on constructors only when the rows name all of them; otherwise the rows
             that match anything here decide (this keeps wide records of Bools linear). *)
          match ctors with
          | Some cs when List.for_all (fun x -> List.mem (Some x.key) (heads rows)) cs ->
              List.exists (fun x -> useful c (specialize rows x.key (List.length x.fields)) (wilds (List.length x.fields) @ qs) (x.fields @ rest)) cs
          | _ -> useful c (default_rows rows) qs rest))

(* Values (as pattern vectors) that no row matches; empty when the rows are exhaustive. *)
and uncovered ?(limit = 3) c rows types =
  match types with
  | [] -> if rows = [] then [ [] ] else []
  | t :: rest -> (
      let ctors = ctors_of c t in
      let named = heads rows in
      match ctors with
      | Some cs when List.for_all (fun x -> List.mem (Some x.key) named) cs ->
          let found = ref [] in
          (try
             List.iter
               (fun x ->
                 List.iter
                   (fun w ->
                     let n = List.length x.fields in
                     found := !found @ [ render x (List.filteri (fun i _ -> i < n) w) :: List.filteri (fun i _ -> i >= n) w ];
                     if List.length !found >= limit then raise Exit)
                   (uncovered ~limit:(limit - List.length !found) c (specialize rows x.key (List.length x.fields)) (x.fields @ rest)))
               cs
           with Exit -> ());
          !found
      | _ ->
          (* Some constructor (or literal) is never named, so only the rows that match
             anything here can cover it. A column that names none at all misses "_". *)
          let listed = ctors <> None && List.exists (( <> ) None) named in
          let missing =
            match ctors with
            | Some cs when listed -> List.filter_map (fun x -> if List.mem (Some x.key) named then None else Some (render x (List.map (fun _ -> "_") x.fields))) cs
            | _ -> [ "_" ]
          in
          let tails = uncovered ~limit c (default_rows rows) rest in
          List.filteri (fun i _ -> i < limit) (List.concat_map (fun m -> List.map (fun w -> m :: w) tails) missing))

(* A match must cover every value of its scrutinee's type, and every arm must be reachable.
   Nested patterns count: Some(참), Some(거짓) and None cover Option<Bool>. *)
and coverage c e arms st =
  let rows = ref [] in
  List.iter
    (fun (p, (body : expr)) ->
      if not (useful c !rows [ p ] [ st ]) then
        report ~severity:Warning c unreachable_arm body.at "this arm can never match: the arms before it cover every value it matches";
      rows := !rows @ [ [ p ] ])
    arms;
  let missing = List.map (function w :: _ -> w | [] -> "_") (uncovered c !rows [ st ]) in
  if missing <> [] then report c not_exhaustive e.at (Printf.sprintf "this match does not cover %s" (String.concat ", " missing))

let call_plane c (s : stmt) plane args results =
  let types = List.map (expr c) args in
  match List.assoc_opt plane c.context.planes with
  | None -> report c unknown s.at (Printf.sprintf "no callable plane '%s'" plane)
  | Some target ->
      let label = Printf.sprintf "':%s:'" target.pname in
      let n = List.length target.params in
      if List.length types <> n then report c arity s.at (Printf.sprintf "%s takes %d argument%s, not %d" label n (plural n) (List.length types))
      else List.iteri (fun i (p, a) -> expect c p a s.at (Printf.sprintf "argument %d of %s" (i + 1) label)) (List.combine target.params types);
      (* Results may be discarded; one name for a plane that returns nothing receives (). *)
      let returned = if target.results = [] && List.length results = 1 then [ Types.unit ] else target.results in
      if results <> [] then
        if List.length results <> List.length returned then
          let m = List.length target.results in
          report c arity s.at
            (Printf.sprintf "%s returns %s, not %d" label (if m = 0 then "nothing" else Printf.sprintf "%d value%s" m (plural m)) (List.length results))
        else List.iter2 (fun n t -> noun c n t s.at) results returned

let return_ c (s : stmt) values =
  let types = List.map (expr c) values in
  match c.context.results with
  | None -> report c return_outside s.at "only a callable plane returns; the main volume ends with '끝이다'"
  | Some expected ->
      let m = List.length expected in
      if List.length types <> m then
        report c arity s.at
          (Printf.sprintf "this plane returns %s, not %d" (if m = 0 then "nothing ('돌아간다')" else Printf.sprintf "%d value%s" m (plural m)) (List.length types))
      else List.iteri (fun i (x, v) -> expect c x v s.at (Printf.sprintf "returned value %d" (i + 1))) (List.combine expected types)

let rec stmt c (s : stmt) =
  match s.s with
  | Store_noun { noun = n; value } -> noun c n (expr c value) s.at
  | Eval e -> ignore (expr c e)
  | Branch { condition; then_ } -> expect c Types.bool (expr c condition) s.at "a condition"; stmt c then_
  | Temporal_declare n -> ignore (noun_type c n); c.temporal <- { tnoun = n; tat = s.at; what = "미정" } :: c.temporal
  | Temporal_receive n -> ignore (noun_type c n); c.temporal <- { tnoun = n; tat = s.at; what = "다음에서 온다" } :: c.temporal
  | Temporal_send n -> ignore (noun_type c n)
  | Temporal_assert { noun = n; value; _ } | Temporal_promise { noun = n; value } -> noun c n (expr c value) s.at
  | Temporal_order o -> ignore (expr c o)
  | Call_plane { plane; args; results } -> call_plane c s plane args results
  | Return vs -> return_ c s vs
  | _ -> () (* movement, anchors, end, fixed point: nothing to type *)

(* Key types (map keys, set elements): equality is reflexive and structural. *)
let rec is_key c ?(seen = []) ty =
  match ty with
  | Types.Prim n -> n <> "f32" && n <> "f64"
  | Types.Var _ -> true (* nothing was ever put in it *)
  | Types.Named (n, targs) -> (
      match Types.Table.get c.table n with
      | None | Some (Types.Opaque _) -> false
      | Some _ when List.mem n seen -> true (* recursive types: the other fields decide *)
      | Some def ->
          let args = List.mapi (fun i p -> (p, Option.value (List.nth_opt targs i) ~default:(Types.Param p))) (Types.def_params def) in
          let fields = match def with Types.Product d -> List.map (fun (f : Types.field) -> f.ftype) d.fields | Types.Sum d -> List.concat_map (fun (v : Types.variant) -> v.vfields) d.variants | Types.Opaque _ -> [] in
          List.for_all (fun f -> is_key c ~seen:(n :: seen) (U.resolve c.u (Types.substitute args f))) fields)
  | _ -> false

(* Writes solved types onto the IR and checks what needed every constraint first. *)
let finish c =
  let temporal = List.rev c.temporal in
  (* A temporal noun that is some integer is a bigint: the solver's integers are unbounded. *)
  List.iter
    (fun use ->
      let ty = noun_type c use.tnoun in
      match U.kind_of c.u ty with Some (Types.Integer | Types.Number) -> ignore (U.unify c.u ty Types.bigint) | _ -> ())
    temporal;
  (* Every other open numeric variable takes its default: integers i64, floats f64. *)
  List.iter (fun (id, kind) -> ignore (U.unify c.u (Types.Var id) (if kind = Types.Float then Types.f64 else Types.i64))) (U.kinded_variables c.u);
  List.iter (fun e -> e.ty <- U.resolve c.u e.ty) c.exprs;
  List.iter (fun (n : noun) -> n.ty <- U.resolve c.u (noun_type c n.id)) c.nouns;
  List.iter
    (fun (value, ty, at) ->
      match U.resolve c.u ty with
      | Types.Prim n when Types.is_integer n -> (
          match Types.integer_range n with
          | Some (lo, hi) when Z.lt value lo || Z.gt value hi ->
              report c literal_range at (Printf.sprintf "%s does not fit in %s (%s … %s)" (Z.to_string value) n (Z.to_string lo) (Z.to_string hi))
          | _ -> ())
      | _ -> () (* a mismatch already reported *))
    (List.rev c.literals);
  List.iter
    (fun (ty, at, what) ->
      let ty = U.resolve c.u ty in
      if not (is_key c ty) then
        report c not_a_key at (Printf.sprintf "%s needs a key type (an integer, Bool, Text, Rune, or data made of them), not %s" what (Types.format ty)))
    (List.rev c.keys);
  List.iter
    (fun use ->
      let ty = U.resolve c.u (noun_type c use.tnoun) in
      match ty with
      | Types.Var _ | Types.Prim ("bigint" | "Text") -> ()
      | _ ->
          report c not_temporal use.tat
            (Printf.sprintf "'%s' is %s; a temporal value (%s) must be bigint or Text, the sorts the temporal solver knows" (name c use.tnoun) (Types.format ty) use.what))
    temporal
