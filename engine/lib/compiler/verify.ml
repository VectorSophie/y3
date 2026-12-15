(* The bytecode verifier: proves, from the artifact alone, what the VM and the runtime rely
   on. Every register is written before it is read, and has one type on every path through a
   step; every instruction's operands and results have the types it demands. This is not the
   source type checker run again: it reads only the resolved types the artifact carries.
   A type variable (an open type the checker left) is rigid: it equals only itself. *)

open Y3_semantics
open Mir
module Regs = Map.Make (Int)
module Set_ = Set.Make (Int)

exception Error of string

let error where fmt = Printf.ksprintf (fun m -> raise (Error (where ^ ": " ^ m))) fmt
let block_name = Printf.sprintf "block b%d"

(* What a malformed type expression decodes to, for [well_formed] to refuse where it is used. *)
let malformed = Types.Named ("", [])

(* Every register a step reads must have been written earlier on every path through that
   step's blocks. A step's blocks only branch forward, so a pass in path order settles it. *)
let registers ~op_name blocks first =
  let seen = Hashtbl.create 16 (* block → registers written on entry, on every path so far *) in
  let rec visit id defined depth =
    let where = block_name id in
    if depth > Array.length blocks then error where "a step's blocks loop";
    let before = Hashtbl.find_opt seen id in
    let entry = match before with Some b -> Set_.inter b defined | None -> defined in
    if Option.fold ~none:true ~some:(fun b -> Set_.cardinal b <> Set_.cardinal entry) before then begin
      Hashtbl.replace seen id entry;
      let b = blocks.(id) in
      let written =
        List.fold_left
          (fun now o ->
            List.iter (fun r -> if not (Set_.mem r now) then error where "'%s' reads r%d before it is written" (op_name o) r) (reads o);
            match dst o with Some d -> Set_.add d now | None -> now)
          entry b.ops
      in
      List.iter (fun r -> if not (Set_.mem r written) then error where "the terminator reads r%d before it is written" r) (terminator_reads b.terminator);
      match b.terminator with
      | Goto next -> visit next written (depth + 1)
      | Branch { then_; otherwise; _ } -> visit then_ written (depth + 1); visit otherwise written (depth + 1)
      | If { cond; then_; otherwise } ->
          (* A pattern's bindings are written only on a match: in the arm, not after it. *)
          let binds = List.find_map (function Test { dst; binds; _ } when dst = cond -> Some (List.map snd binds) | _ -> None) (List.rev b.ops) in
          visit then_ (List.fold_left (fun s r -> Set_.add r s) written (Option.value binds ~default:[])) (depth + 1);
          visit otherwise written (depth + 1)
      | _ -> ()
    end
  in
  visit first Set_.empty 0

type context = {
  blocks : block array;
  nodes : Executable.node array;
  noun_types : (string * (int * Types.t) list) list;  (** by body *)
  procedures : (string * (Types.t list * Types.t list)) list;  (** parameters, results *)
  typedefs : Types.def list;
  foreign : (string * Ffi.decl) list;
}

let show t = Types.format t
let shows ts = String.concat ", " (List.map show ts)

(* A constant as a message quotes it. *)
let rec plain : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc [ ("$bigint", s) ] -> s
  | `Assoc [ ("$number", `String "-0") ] -> `Int 0
  | `Assoc [ ("$number", _) ] -> `Null
  | `Assoc l -> `Assoc (List.map (fun (k, v) -> (k, plain v)) l)
  | `List l -> `List (List.map plain l)
  | j -> j

(* Whether the types in the artifact hold together, and then a checker for one step. *)
let types ctx =
  List.iteri
    (fun i d ->
      let name = Types.def_name d in
      if List.mem name Types.builtin_names || List.exists (fun x -> Types.def_name x = name) (List.filteri (fun j _ -> j < i) ctx.typedefs) then
        raise (Error (Printf.sprintf "type '%s' is declared twice" name)))
    ctx.typedefs;
  let defs = Hashtbl.create 16 in
  List.iter (fun d -> Hashtbl.replace defs (Types.def_name d) d) (Types.builtin_defs @ ctx.typedefs);
  let def = Hashtbl.find_opt defs in
  (* Known names, right arities, no parameters outside a definition. *)
  let rec well_formed ?(params = []) where (t : Types.t) =
    match t with
    | Prim n -> if not (Types.is_numeric n || List.mem n [ "Bool"; "Text"; "Unit"; "Rune" ]) then error where "unknown type '%s'" n
    | Var _ -> ()
    | Param n -> if not (List.mem n params) then error where "type parameter '%s' outside its definition" n
    | Named ("", _) -> error where "a malformed type"
    | Named (n, args) -> (
        match def n with
        | None -> error where "unknown type '%s'" n
        | Some d ->
            let want = List.length (Types.def_params d) in
            if want <> List.length args then error where "'%s' takes %d type arguments, not %d" n want (List.length args);
            List.iter (well_formed ~params where) args)
    | Array (e, n) -> if n < 0 then error where "a malformed array length"; well_formed ~params where e
    | Slice e -> well_formed ~params where e
  in
  List.iter
    (fun (d : Types.def) ->
      let where = Printf.sprintf "type '%s'" (Types.def_name d) and params = Types.def_params d in
      match d with
      | Product p -> List.iter (fun (f : Types.field) -> well_formed ~params where f.ftype) p.fields
      | Sum s -> List.iter (fun (v : Types.variant) -> List.iter (well_formed ~params where) v.vfields) s.variants
      | Opaque _ -> error where "only built-in types are opaque")
    ctx.typedefs;
  List.iter (fun (body, nouns) -> List.iter (fun (id, t) -> well_formed (Printf.sprintf "noun #%d of %s" id body) t) nouns) ctx.noun_types;
  List.iter (fun (id, (params, results)) -> List.iter (well_formed (Printf.sprintf "callable plane '%s'" id)) (params @ results)) ctx.procedures;
  let arguments d args = List.combine (Types.def_params d) args in
  (* The fields of a data type, instantiated. *)
  let fields_of where (t : Types.t) variant =
    match t with
    | Named (n, args) -> (
        match def n with
        | None | Some (Opaque _) -> error where "'%s' is not built from fields" n
        | Some (Product p as d) ->
            if variant <> None then error where "'%s' is a record, not a sum" n;
            List.map (fun (f : Types.field) -> Types.substitute (arguments d args) f.ftype) p.fields
        | Some (Sum s as d) -> (
            match List.find_opt (fun (v : Types.variant) -> Some v.vname = variant) s.variants with
            | None -> error where "'%s' has no variant '%s'" n (Option.value variant ~default:"null")
            | Some v -> List.map (Types.substitute (arguments d args)) v.vfields))
    | t -> error where "%s is not a data type" (show t)
  in
  (* Whether a constant is a value of a type. *)
  let rec fits (v : Value.t) (t : Types.t) =
    match (v, t) with
    | Int z, Prim n when Types.is_integer n -> ( match Types.integer_range n with Some (lo, hi) -> Z.geq z lo && Z.leq z hi | None -> true)
    | Float (_, w), Prim "f32" -> w = 32
    | Float (_, w), Prim "f64" -> w = 64
    | Rune _, Prim "Rune" | Text _, Prim "Text" | Bool _, Prim "Bool" | Unit, Prim "Unit" -> true
    | Data d, Named (n, _) when d.type_ = n -> (
        match fields_of "a constant" t d.variant with
        | fs -> List.length fs = List.length d.fields && List.for_all2 fits d.fields fs
        | exception Error _ -> false)
    | _ -> false
  in
  (* Key types: reflexive, structural equality (runtime model §3). *)
  let rec is_key ?(seen = []) (t : Types.t) =
    match t with
    | Prim n -> not (Types.is_float n)
    | Var _ -> true
    | Named (n, args) -> (
        match def n with
        | None | Some (Opaque _) -> false
        | Some _ when List.mem n seen -> true
        | Some d ->
            let fields = match d with Product p -> List.map (fun (f : Types.field) -> f.ftype) p.fields | Sum s -> List.concat_map (fun (v : Types.variant) -> v.vfields) s.variants | Opaque _ -> [] in
            List.for_all (fun f -> is_key ~seen:(n :: seen) (Types.substitute (arguments d args) f)) fields)
    | _ -> false
  in
  let temporal = function Types.Var _ | Prim ("bigint" | "Text") -> true | _ -> false in
  let ordered = function Types.Prim n -> Types.is_numeric n || n = "Rune" | _ -> false in
  let element_of ~lists = function Types.Array (e, _) | Slice e -> Some e | Named ("List", [ e ]) when lists -> Some e | _ -> None in
  (* A built-in's signature against the instantiated call types: every type parameter is
     bound once, consistently, and satisfies its bound. *)
  let match_call where callee args (call : Callable.types) =
    let s = (Standard_library.find callee).signature in
    if call.args <> args then error where "'%s' is called with %s, but its call types say %s" callee (shows args) (shows call.args);
    let subst = Hashtbl.create 4 in
    let rec bind (s : Types.t) (a : Types.t) =
      match (s, a) with
      | Param n, _ -> ( match Hashtbl.find_opt subst n with Some known -> known = a | None -> Hashtbl.replace subst n a; true)
      | Named (n, xs), Named (m, ys) -> n = m && List.length xs = List.length ys && List.for_all2 bind xs ys
      | Array (x, n), Array (y, m) -> n = m && bind x y
      | Slice x, Slice y -> bind x y
      | _ -> s = a
    in
    let fixed = List.length s.params and given = List.length args in
    if (if s.rest <> None then given < fixed else given <> fixed) then error where "'%s' takes %d%s arguments, not %d" callee fixed (if s.rest <> None then " or more" else "") given;
    List.iteri
      (fun i a ->
        let expected = match List.nth_opt s.params i with Some p -> Some p | None -> if s.rest = Some `Same then Some (Types.Param "T") else None in
        if not (Option.fold ~none:true ~some:(fun p -> bind p a) expected) then error where "argument %d of '%s' cannot be %s" (i + 1) callee (show a))
      args;
    if not (bind s.result call.result_type) then error where "'%s' cannot return %s" callee (show call.result_type);
    List.iter
      (fun (name, bound) ->
        match Hashtbl.find_opt subst name with
        | None -> ()
        | Some t ->
            let ok, what =
              match (bound, t) with
              | Callable.Key, _ -> (is_key t, "a key type")
              | Kind k, Types.Prim n -> ((match k with Integer -> Types.is_integer n | Float -> Types.is_float n | Number -> Types.is_numeric n), "a " ^ Types.kind_name k)
              | Kind k, _ -> (false, "a " ^ Types.kind_name k)
            in
            if not ok then error where "'%s' needs %s for %s, not %s" callee what name (show t))
      s.bounds
  in
  (* The locals a pattern binds, with their types, in the order the matcher binds them. *)
  let rec pattern_binds where (p : Hir.pattern) (t : Types.t) =
    let inside type_ variant fields =
      (match t with Named (n, _) when n = type_ -> () | _ -> error where "a %s pattern cannot match %s" type_ (show t));
      let types = fields_of where t variant in
      if List.length types <> List.length fields then error where "the pattern has %d fields, not %d" (List.length fields) (List.length types);
      List.concat (List.map2 (pattern_binds where) fields types)
    in
    match p with
    | Wildcard -> []
    | Bind l -> [ (l, t) ]
    | Literal v -> if fits v t then [] else error where "a pattern literal is not a %s" (show t)
    | Variant { type_; variant; fields } -> inside type_ (Some variant) fields
    | Record { type_; fields } -> inside type_ None fields
  in
  let noun_types = Hashtbl.create 64 in
  List.iter (fun (body, nouns) -> List.iter (fun (id, t) -> if not (Hashtbl.mem noun_types (body, id)) then Hashtbl.add noun_types (body, id) t) nouns) ctx.noun_types;
  fun node first ->
    let body = ctx.nodes.(node).body in
    let noun where id = match Hashtbl.find_opt noun_types (body, id) with Some t -> t | None -> error where "noun #%d has no type" id in
    let seen = Hashtbl.create 16 in
    let pending = Hashtbl.create 4 (* a pattern test's bindings, for the `if` that follows it *) in
    let rec visit id entry =
      let where = block_name id in
      let error fmt = error where fmt in
      match Hashtbl.find_opt seen id with
      | Some before ->
          (* A join: every register both paths know must have one type. *)
          Regs.iter
            (fun r t ->
              match Regs.find_opt r before with
              | Some other when other <> t -> error "incompatible register types joining here: r%d is %s on one path and %s on another" r (show other) (show t)
              | _ -> ())
            entry
      | None -> (
          Hashtbl.replace seen id entry;
          let regs = ref entry in
          let ty r = match Regs.find_opt r !regs with Some t -> t | None -> error "r%d has no type here" r in
          let set r t =
            (match Regs.find_opt r !regs with Some old when old <> t -> error "r%d would be both %s and %s" r (show old) (show t) | _ -> ());
            regs := Regs.add r t !regs
          in
          let expect r t what = let found = ty r in if found <> t then error "%s must be %s, not %s" what (show t) (show found) in
          let elements ~lists r what = match element_of ~lists (ty r) with Some e -> e | None -> error "%s %s" (show (ty r)) what in
          let field_types r = fields_of where (ty r) None in
          let field r index = match List.nth_opt (field_types r) index with Some t -> t | None -> error "field %d does not exist" index in
          let noun = noun where in
          let each args types what = List.iteri (fun i (r, t) -> expect r t (what (i + 1))) (List.combine args types) in
          let instruction = function
            | Const { dst; value; ty } ->
                well_formed where ty;
                if not (fits value ty) then error "constant %s is not a %s" (Y3_json.Json.to_text (plain (Y3_json.Semantics_json.value value))) (show ty);
                set dst ty
            | Load { dst; noun = n } | Recorded { dst; noun = n } | Past_left { dst; noun = n; _ } -> set dst (noun n)
            | Anchor_read { dst; noun = n; start } ->
                let t = noun n in
                if (not start) && not (temporal t) then error "'끝의' reads a temporal value, and #%d is %s" n (show t);
                set dst t
            | Moment_read { dst; noun = n; moment; next } ->
                let t = noun n in
                if next && not (temporal t) then error "'다음 %s 때의' reads a temporal value, and #%d is %s" moment n (show t);
                set dst t
            | Move { dst; src } | Now { dst; src; _ } -> set dst (ty src)
            | Arith { dst; op; ty = n; a; b } ->
                let t = Types.Prim n in
                expect a t (Printf.sprintf "the left operand of %s %s" (Numeric.arith_name op) n);
                expect b t (Printf.sprintf "the right operand of %s %s" (Numeric.arith_name op) n);
                set dst t
            | Not { dst; a } -> expect a Types.bool "a negation's operand"; set dst Types.bool
            | Eq { dst; a; b } -> if ty a <> ty b then error "cannot compare %s with %s" (show (ty a)) (show (ty b)); set dst Types.bool
            | Order { dst; a; b; _ } -> if ty a <> ty b || not (ordered (ty a)) then error "cannot order %s against %s" (show (ty a)) (show (ty b)); set dst Types.bool
            | Builtin { dst; callee; args; types } ->
                List.iter (well_formed where) types.args;
                well_formed where types.result_type;
                match_call where callee (List.map ty args) types;
                set dst types.result_type
            | Foreign { dst; callee; args } ->
                (* Exactly the declared FFI types: the declaration, not the instruction, decides. *)
                let decl = match List.assoc_opt callee ctx.foreign with Some d -> d | None -> error "no foreign function '%s'" callee in
                let params, result = Ffi.y3_signature decl in
                if List.length params <> List.length args then error "'%s' takes %d arguments, not %d" callee (List.length params) (List.length args);
                each args params (fun i -> Printf.sprintf "argument %d of '%s'" i callee);
                set dst result
            | Construct { dst; type_; variant; fields; result } ->
                well_formed where result;
                (match result with Named (n, _) when n = type_ -> () | _ -> error "a construction of %s cannot be a %s" type_ (show result));
                let types = fields_of where result variant in
                let name = Option.value variant ~default:type_ in
                if List.length types <> List.length fields then error "'%s' has %d fields, not %d" name (List.length types) (List.length fields);
                each fields types (fun i -> Printf.sprintf "field %d of '%s'" i name);
                set dst result
            | Field { dst; record; index; _ } -> set dst (field record index)
            | Check_field { record; index; _ } -> ignore (field record index)
            | Set_field { dst; record; index; value } -> expect value (field record index) "the new field"; set dst (ty record)
            | Array { dst; elements; ty = t } ->
                well_formed where t;
                let element = match t with Array (e, n) when n = List.length elements -> e | _ -> error "an array of %d cannot be a %s" (List.length elements) (show t) in
                List.iter (fun r -> expect r element "an element") elements;
                set dst t
            | Index { dst; base; index } ->
                let e = elements ~lists:true base "has no elements" in
                expect index Types.i64 "an index";
                set dst e
            | Check_writable { base } -> ( match ty base with Array _ | Named ("List", _) -> () | t -> error "%s has no writable elements" (show t))
            | Write_position { dst; base; index } ->
                ignore (elements ~lists:true base "has no elements");
                expect index Types.i64 "an index";
                set dst Types.i64
            | Set_index { dst; base; at; value } ->
                let t = ty base in
                let e = match t with Array (e, _) | Named ("List", [ e ]) -> e | _ -> error "%s has no writable elements" (show t) in
                expect at Types.i64 "a position";
                expect value e "the new element";
                set dst t
            | Slice_bound { dst; base; bound } ->
                ignore (elements ~lists:false base "cannot be sliced");
                expect bound Types.i64 "a slice bound";
                set dst Types.i64
            | Slice { dst; base; from; to_ } ->
                let e = elements ~lists:false base "cannot be sliced" in
                expect from Types.i64 "a slice start";
                expect to_ Types.i64 "a slice end";
                set dst (Types.Slice e)
            | Length { dst; base } -> ignore (elements ~lists:false base "has no length"); set dst Types.i64
            | Test { dst; scrutinee; pattern; binds } ->
                let found = pattern_binds where pattern (ty scrutinee) in
                if List.map fst found <> List.map fst binds then error "a pattern's bindings do not match the test's registers";
                set dst Types.bool;
                (* Written only on a match: recorded for the `if` that follows. *)
                Hashtbl.replace pending dst (List.map2 (fun (_, r) (_, t) -> (r, t)) binds found)
            | Assign { noun = n; src } -> expect src (noun n) (Printf.sprintf "the value assigned to #%d" n)
            | Declare n | Receive n ->
                (* These make a temporal value. (A send only closes a channel a receive opened,
                   so it needs no check: with nothing listening it is a PARADOX.) *)
                let t = noun n in
                if not (temporal t) then error "a temporal value is bigint or Text, and #%d is %s" n (show t)
            | Send n -> ignore (noun n)
            | Past { left; right; _ } -> if ty left <> ty right then error "a past statement equates %s with %s" (show (ty left)) (show (ty right))
            | Promise { noun = n; src } -> expect src (noun n) (Printf.sprintf "the value promised for #%d" n)
            | Order_later { left; right; _ } -> if ty left <> ty right then error "an ordering compares %s with %s" (show (ty left)) (show (ty right))
            | Fixed_point | Mark _ | Anchor _ | Leave | End -> ()
          in
          let b = ctx.blocks.(id) in
          List.iter instruction b.ops;
          match b.terminator with
          | Call { plane; args; results; _ } ->
              let params, returned = match List.assoc_opt plane ctx.procedures with Some p -> p | None -> error "no callable plane '%s'" plane in
              if List.length params <> List.length args then error "'%s' takes %d arguments, not %d" plane (List.length params) (List.length args);
              each args params (fun i -> Printf.sprintf "argument %d of '%s'" i plane);
              let types = if returned = [] && List.length results = 1 then [ Types.unit ] else returned in
              if results <> [] && List.length results <> List.length types then error "'%s' returns %d values, not %d" plane (List.length returned) (List.length results);
              if results <> [] then
                List.iteri
                  (fun i (n, t) -> let nt = noun n in if nt <> t then error "result %d of '%s' is %s, but #%d is %s" (i + 1) plane (show t) n (show nt))
                  (List.combine results types)
          | Return values ->
              let _, results = match List.assoc_opt body ctx.procedures with Some p -> p | None -> error "a return outside a callable plane" in
              if List.length values <> List.length results then error "this plane returns %d values, not %d" (List.length results) (List.length values);
              each values results (Printf.sprintf "returned value %d")
          | Branch { test; then_; otherwise } ->
              let compare verb a b extra = if ty a <> ty b || not (extra (ty a)) then error "a condition cannot %s %s with %s" verb (show (ty a)) (show (ty b)) in
              (match test with Holds a -> expect a Types.bool "a condition" | Equal { a; b; _ } -> compare "compare" a b (fun _ -> true) | Ordered { a; b; _ } -> compare "order" a b ordered);
              visit then_ !regs;
              visit otherwise !regs
          | If { cond; then_; otherwise } ->
              expect cond Types.bool "a pattern test";
              let bound = Option.value (Hashtbl.find_opt pending cond) ~default:[] in
              visit then_ (List.fold_left (fun m (r, t) -> Regs.add r t m) !regs bound);
              visit otherwise !regs
          | Goto next -> visit next !regs
          | Edge _ | Back _ | Unreachable _ -> ())
    in
    visit first Regs.empty
