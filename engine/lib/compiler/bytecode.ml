(* Y3 bytecode: MIR in a portable, versioned, verified form (docs/internals/bytecode.md).
   One MIR operation is one instruction: [opcode, operands…]. Constants, patterns, types and
   edges live in pools and are referenced by index. The artifact is text: a header line
   "Y3BC <version>" and one JSON document, written deterministically, so the same program
   always builds to the same bytes. Those bytes are the program's identity for replay. *)

open Y3_syntax
open Y3_semantics
open Mir
module J = Y3_json.Json
module S = Y3_json.Semantics_json
module R = Y3_json.Runtime_json

let magic = "Y3BC"

(* Version 2 added foreign calls and pinned libraries, 3 stable identities in the debug map,
   4 named moments and deferred orderings. Older artifacts are refused, never reinterpreted. *)
let version = 4

exception Error = Verify.Error

let error where fmt = Printf.ksprintf (fun m -> raise (Error (where ^ ": " ^ m))) fmt

(* ---- The instruction table: opcodes are positions in it, so entries are only ever added. *)

type kind = Reg | Regs | Noun | Int | Str | Constant | Pattern | Type | Call_types | Pose | Moment | Binds | Str_or_null

let table =
  [| ("const", [ Reg; Constant; Type ]); ("load", [ Reg; Noun ]); ("recorded", [ Reg; Noun ]); ("anchorRead", [ Reg; Noun; Moment ]); ("move", [ Reg; Reg ]);
     ("arith", [ Reg; Str; Str; Reg; Reg ]); ("now", [ Reg; Reg; Str ]); ("not", [ Reg; Reg ]); ("eq", [ Reg; Reg; Reg ]); ("order", [ Reg; Str; Reg; Reg ]);
     ("builtin", [ Reg; Str; Regs; Call_types ]); ("construct", [ Reg; Str; Str_or_null; Regs; Type ]); ("field", [ Reg; Reg; Int; Str ]); ("checkField", [ Reg; Int; Str ]);
     ("setField", [ Reg; Reg; Int; Reg ]); ("array", [ Reg; Regs; Type ]); ("index", [ Reg; Reg; Reg ]); ("checkWritable", [ Reg ]); ("writePosition", [ Reg; Reg; Reg ]);
     ("setIndex", [ Reg; Reg; Reg; Reg ]); ("sliceBound", [ Reg; Reg; Reg ]); ("slice", [ Reg; Reg; Reg; Reg ]); ("length", [ Reg; Reg ]); ("test", [ Reg; Reg; Pattern; Binds ]);
     ("assign", [ Noun; Reg ]); ("declare", [ Noun ]); ("receive", [ Noun ]); ("send", [ Noun ]); ("pastLeft", [ Reg; Noun; Moment ]); ("past", [ Reg; Reg; Moment ]);
     ("promise", [ Noun; Reg ]); ("fixedPoint", []); ("anchor", [ Pose ]); ("leave", []); ("end", []);
     ("foreign", [ Reg; Str; Regs ]) (* version 2 *);
     ("momentRead", [ Reg; Noun; Str; Int ]); ("mark", [ Str ]); ("orderLater", [ Str; Reg; Reg ]) (* version 4 *) |]

(* An operand, and an operation as its name and operands: the one description both the
   encoder and the decoder read. *)
type operand =
  | N of int  (** a register, noun or plain integer *)
  | Ns of int list
  | T of string
  | T_opt of string option
  | Value of Value.t
  | Pat of Hir.pattern
  | Ty of Types.t
  | Call_ty of Callable.types
  | At of Y3_runtime.Machine.pose
  | Bound of (string * int) list

let moment start = T (if start then "start" else "now")

let operands = function
  | Const { dst; value; ty } -> ("const", [ N dst; Value value; Ty ty ])
  | Load { dst; noun } -> ("load", [ N dst; N noun ])
  | Recorded { dst; noun } -> ("recorded", [ N dst; N noun ])
  | Anchor_read { dst; noun; start } -> ("anchorRead", [ N dst; N noun; T (if start then "start" else "end") ])
  | Move { dst; src } -> ("move", [ N dst; N src ])
  | Arith { dst; op; ty; a; b } -> ("arith", [ N dst; T (Numeric.arith_name op); T ty; N a; N b ])
  | Now { dst; src; purpose } -> ("now", [ N dst; N src; T purpose ])
  | Not { dst; a } -> ("not", [ N dst; N a ])
  | Eq { dst; a; b } -> ("eq", [ N dst; N a; N b ])
  | Order { dst; order; a; b } -> ("order", [ N dst; T (Numeric.order_name order); N a; N b ])
  | Builtin { dst; callee; args; types } -> ("builtin", [ N dst; T callee; Ns args; Call_ty types ])
  | Construct { dst; type_; variant; fields; result } -> ("construct", [ N dst; T type_; T_opt variant; Ns fields; Ty result ])
  | Field { dst; record; index; name } -> ("field", [ N dst; N record; N index; T name ])
  | Check_field { record; index; name } -> ("checkField", [ N record; N index; T name ])
  | Set_field { dst; record; index; value } -> ("setField", [ N dst; N record; N index; N value ])
  | Array { dst; elements; ty } -> ("array", [ N dst; Ns elements; Ty ty ])
  | Index { dst; base; index } -> ("index", [ N dst; N base; N index ])
  | Check_writable { base } -> ("checkWritable", [ N base ])
  | Write_position { dst; base; index } -> ("writePosition", [ N dst; N base; N index ])
  | Set_index { dst; base; at; value } -> ("setIndex", [ N dst; N base; N at; N value ])
  | Slice_bound { dst; base; bound } -> ("sliceBound", [ N dst; N base; N bound ])
  | Slice { dst; base; from; to_ } -> ("slice", [ N dst; N base; N from; N to_ ])
  | Length { dst; base } -> ("length", [ N dst; N base ])
  | Test { dst; scrutinee; pattern; binds } -> ("test", [ N dst; N scrutinee; Pat pattern; Bound binds ])
  | Assign { noun; src } -> ("assign", [ N noun; N src ])
  | Declare n -> ("declare", [ N n ])
  | Receive n -> ("receive", [ N n ])
  | Send n -> ("send", [ N n ])
  | Past_left { dst; noun; start } -> ("pastLeft", [ N dst; N noun; moment start ])
  | Past { left; right; start } -> ("past", [ N left; N right; moment start ])
  | Promise { noun; src } -> ("promise", [ N noun; N src ])
  | Fixed_point -> ("fixedPoint", [])
  | Anchor pose -> ("anchor", [ At pose ])
  | Leave -> ("leave", [])
  | End -> ("end", [])
  | Foreign { dst; callee; args } -> ("foreign", [ N dst; T callee; Ns args ])
  | Moment_read { dst; noun; moment; next } -> ("momentRead", [ N dst; N noun; T moment; N (Bool.to_int next) ])
  | Mark m -> ("mark", [ T m ])
  | Order_later { order; left; right } -> ("orderLater", [ T (Numeric.order_name order); N left; N right ])

let op_name o = fst (operands o)
let named name all of_ = List.find_opt (fun x -> name x = of_) all
let order_of = named Numeric.order_name [ Numeric.Lt; Le; Gt; Ge ]
let arith_of = named Numeric.arith_name [ Numeric.Add; Sub; Mul; Div; Rem ]

(* The operation a decoded instruction is. The table has already fixed each operand's kind;
   [fail] refuses what the table cannot express. *)
let operation fail name ops =
  match (name, ops) with
  | "const", [ N dst; Value value; Ty ty ] -> Const { dst; value; ty }
  | "load", [ N dst; N noun ] -> Load { dst; noun }
  | "recorded", [ N dst; N noun ] -> Recorded { dst; noun }
  | "anchorRead", [ N _; N _; T "now" ] -> fail "an anchor read speaks of 처음 or 끝, never now"
  | "anchorRead", [ N dst; N noun; T m ] -> Anchor_read { dst; noun; start = m = "start" }
  | "move", [ N dst; N src ] -> Move { dst; src }
  | "arith", [ N dst; T op; T ty; N a; N b ] -> (
      match arith_of op with Some op when Types.is_numeric ty -> Arith { dst; op; ty; a; b } | _ -> fail "an arith instruction with a bad operation or type")
  | "now", [ N dst; N src; T purpose ] -> Now { dst; src; purpose }
  | "not", [ N dst; N a ] -> Not { dst; a }
  | "eq", [ N dst; N a; N b ] -> Eq { dst; a; b }
  | "order", [ N dst; T o; N a; N b ] -> ( match order_of o with Some order -> Order { dst; order; a; b } | None -> fail "a bad ordering")
  | "builtin", [ N dst; T callee; Ns args; Call_ty types ] -> Builtin { dst; callee; args; types }
  | "construct", [ N dst; T type_; T_opt variant; Ns fields; Ty result ] -> Construct { dst; type_; variant; fields; result }
  | "field", [ N dst; N record; N index; T name ] -> Field { dst; record; index; name }
  | "checkField", [ N record; N index; T name ] -> Check_field { record; index; name }
  | "setField", [ N dst; N record; N index; N value ] -> Set_field { dst; record; index; value }
  | "array", [ N dst; Ns elements; Ty ty ] -> Array { dst; elements; ty }
  | "index", [ N dst; N base; N index ] -> Index { dst; base; index }
  | "checkWritable", [ N base ] -> Check_writable { base }
  | "writePosition", [ N dst; N base; N index ] -> Write_position { dst; base; index }
  | "setIndex", [ N dst; N base; N at; N value ] -> Set_index { dst; base; at; value }
  | "sliceBound", [ N dst; N base; N bound ] -> Slice_bound { dst; base; bound }
  | "slice", [ N dst; N base; N from; N to_ ] -> Slice { dst; base; from; to_ }
  | "length", [ N dst; N base ] -> Length { dst; base }
  | "test", [ N dst; N scrutinee; Pat pattern; Bound binds ] -> Test { dst; scrutinee; pattern; binds }
  | "assign", [ N noun; N src ] -> Assign { noun; src }
  | "declare", [ N n ] -> Declare n
  | "receive", [ N n ] -> Receive n
  | "send", [ N n ] -> Send n
  | ("pastLeft" | "past"), [ _; _; T "end" ] -> fail "a past statement speaks of now or 처음, never 끝"
  | "pastLeft", [ N dst; N noun; T m ] -> Past_left { dst; noun; start = m = "start" }
  | "past", [ N left; N right; T m ] -> Past { left; right; start = m = "start" }
  | "promise", [ N noun; N src ] -> Promise { noun; src }
  | "fixedPoint", [] -> Fixed_point
  | "anchor", [ At pose ] -> Anchor pose
  | "leave", [] -> Leave
  | "end", [] -> End
  | "foreign", [ N dst; T callee; Ns args ] -> Foreign { dst; callee; args }
  | "momentRead", [ N dst; N noun; T moment; N ((0 | 1) as next) ] -> Moment_read { dst; noun; moment; next = next = 1 }
  | "momentRead", _ -> fail "a bad integer operand"
  | "mark", [ T m ] -> Mark m
  | "orderLater", [ T o; N left; N right ] -> ( match order_of o with Some order -> Order_later { order; left; right } | None -> fail "a bad ordering")
  | _ -> fail (Printf.sprintf "a malformed '%s'" name)

(* ---- Encoding. *)

let rec constant (v : Value.t) : J.t =
  match v with
  | Int _ | Float _ | Rune _ | Text _ | Bool _ | Unit -> Y3_runtime.Payload.encode v
  | Data d -> J.obj [ ("data", J.str d.type_); ("variant", J.opt J.str d.variant); ("fields", J.list constant d.fields) ]
  | _ -> raise (Error "a collection, array or handle cannot be a bytecode constant")

let rec pattern : Hir.pattern -> J.t = function
  | Literal v -> S.kind "literal" [ ("value", constant v) ]
  | Variant v -> S.kind "variant" [ ("type", J.str v.type_); ("variant", J.str v.variant); ("fields", J.list pattern v.fields) ]
  | Record r -> S.kind "record" [ ("type", J.str r.type_); ("fields", J.list pattern r.fields) ]
  | (Wildcard | Bind _) as p -> S.pattern p

let rec target : Cfg.target -> J.t = function
  | Node n -> S.kind "node" [ ("node", J.int n) ]
  | Void at -> S.kind "void" [ ("at", R.coordinate at) ]
  | Halt -> S.kind "halt" []
  | Return -> S.kind "return" []
  | Call c -> S.kind "call" [ ("plane", J.str c.plane); ("entry", target c.entry); ("continuation", target c.continuation) ]

let edge (e : Cfg.edge) = S.kind (Cfg.edge_kind_name e.kind) [ ("instruction", J.opt R.instruction e.instruction); ("next", J.opt R.pose e.next); ("target", target e.target) ]

let node (n : Executable.node) =
  J.obj
    ([ ("body", J.str n.body); ("pose", R.pose n.pose); ("sentence", J.opt J.str n.sentence); ("plane", J.opt J.str n.plane); ("span", J.opt Y3_json.Syntax_json.span n.span) ]
    @ J.some "ids" Y3_json.Syntax_json.ids n.ids)

(* Items in order of first use; equal items share an index. *)
let pool encode =
  let items = Dynarray.create () and index = Hashtbl.create 64 in
  let add x =
    let j = encode x in
    let key = J.to_text j in
    match Hashtbl.find_opt index key with
    | Some i -> i
    | None ->
        let i = Dynarray.length items in
        Dynarray.add_last items j;
        Hashtbl.replace index key i;
        i
  in
  (add, fun () : J.t -> `List (Dynarray.to_list items))

let opcode = let h = Hashtbl.create 64 in Array.iteri (fun i (name, _) -> Hashtbl.replace h name i) table; Hashtbl.find h

let encode ?revision (mir : Mir.t) nodes (program : Program.t) ~module_ ~max_steps ~(start : Y3_runtime.Machine.pose) : J.t =
  let add_constant, constants = pool constant in
  let add_pattern, patterns = pool pattern in
  let add_type, types = pool S.type_ in
  let add_call, call_types = pool (fun (t : Callable.types) -> J.obj [ ("args", J.list S.type_ t.args); ("result", S.type_ t.result_type) ]) in
  let add_edge, edges = pool edge in
  let ints = J.list J.int in
  let operand = function
    | N i -> J.int i
    | Ns l -> ints l
    | T s -> J.str s
    | T_opt s -> J.opt J.str s
    | Value v -> J.int (add_constant v)
    | Pat p -> J.int (add_pattern p)
    | Ty t -> J.int (add_type t)
    | Call_ty t -> J.int (add_call t)
    | At p -> R.pose p
    | Bound l -> J.list (fun (local, r) : J.t -> `List [ J.str local; J.int r ]) l
  in
  let op o : J.t = let name, ops = operands o in `List (J.int (opcode name) :: List.map operand ops) in
  let terminator t : J.t =
    let term name rest = `List (J.str name :: rest) in
    match t with
    | Edge e -> term "edge" [ J.int (add_edge e) ]
    | Back e -> term "back" [ J.opt (fun e -> J.int (add_edge e)) e ]
    | Call c -> term "call" [ J.str c.plane; ints c.args; ints c.results; J.int (add_edge c.edge) ]
    | Return values -> term "return" [ ints values ]
    | Branch { test; then_; otherwise } ->
        let test =
          match test with
          | Equal c -> term "eq" [ J.int c.a; J.int c.b; J.bool c.negated ]
          | Ordered c -> term "order" [ J.str (Numeric.order_name c.order); J.int c.a; J.int c.b ]
          | Holds a -> term "bool" [ J.int a ]
        in
        term "test" [ test; J.int then_; J.int otherwise ]
    | If t -> term "if" [ J.int t.cond; J.int t.then_; J.int t.otherwise ]
    | Goto b -> term "goto" [ J.int b ]
    | Unreachable reason -> term "unreachable" [ J.str reason ]
  in
  let block b =
    let code = J.list op b.ops in
    J.obj [ ("node", J.int b.node); ("start", J.bool b.start); ("code", code); ("end", terminator b.terminator) ]
  in
  (* The pools fill as the blocks are encoded. *)
  let blocks = J.list block (Array.to_list mir.blocks) in
  let body (id, (b : Program.body)) =
    J.obj [ ("id", J.str id); ("nouns", J.list (fun (n : Hir.noun) : J.t -> `List [ J.int n.id; J.str n.name; S.type_ n.ty ]) b.nouns) ]
  in
  let procedure (_, (p : Program.procedure)) =
    J.obj
      [ ("id", J.str p.id); ("name", J.str p.name); ("module", J.str p.module_);
        ("params", J.list (fun (n, name, t) -> J.obj [ ("noun", J.int n); ("name", J.str name); ("type", S.type_ t) ]) p.params); ("results", J.list S.type_ p.results) ]
  in
  J.obj
    [ ("magic", J.str magic); ("version", J.int version); ("module", J.str module_); ("maxSteps", J.int max_steps); ("start", R.pose start); ("registers", J.int mir.registers);
      ("bodies", J.list body ((Cfg.main, program.main) :: List.map (fun (id, (p : Program.procedure)) -> (id, p.body)) program.procedures));
      ("typedefs", J.list S.type_def program.types); ("procedures", J.list procedure program.procedures); ("constants", constants ()); ("patterns", patterns ());
      ("types", types ()); ("callTypes", call_types ()); ("edges", edges ()); ("entries", J.list (fun (id, t) : J.t -> `List [ J.str id; target t ]) mir.cfg.entries);
      ("nodes", J.list node (Array.to_list nodes)); ("blocks", blocks); ("libraries", J.list (fun (_, l) -> S.library l) program.libraries);
      ("foreign", J.list (fun (_, d) -> S.decl d) program.foreign); ("revision", J.opt J.str revision) ]

(* The artifact's bytes: a header line, then the module as JSON. *)
let write module_ = Printf.sprintf "%s %d\n%s\n" magic version (J.to_text module_)

(* ---- Decoding and verification. Nothing here trusts that a compiler wrote the module. *)

type loaded = { executable : Executable.t; program : Program.t; max_steps : int; module_ : string; revision : string option }

(* A JSON value as a message quotes it. *)
let rec quoted : J.t option -> string = function
  | None -> "undefined"
  | Some (`String s) -> s
  | Some (`List l) -> String.concat "," (List.map (fun x -> match x with `Null -> "" | x -> quoted (Some x)) l)
  | Some (`Assoc _) -> "[object Object]"
  | Some j -> J.to_text j

let int_in lo hi : J.t option -> int option = function
  | Some (`Int i) when i >= lo && i < hi -> Some i
  | Some (`Float f) when Float.is_integer f && f >= float lo && f < float hi -> Some (int_of_float f)
  | _ -> None

let any_int = int_in min_int max_int
let string_of : J.t option -> string option = function Some (`String s) -> Some s | _ -> None
let list_of : J.t option -> J.t list option = function Some (`List l) -> Some l | _ -> None
let get = J.field

let rec read_constant (j : J.t) : Value.t =
  let fail m = raise (Error m) in
  match j with
  | `Assoc o when List.mem_assoc "data" o && not (List.exists (fun k -> List.mem_assoc k o) [ "int"; "float"; "rune"; "text"; "bool"; "unit" ]) -> (
      match (string_of (get "data" j), list_of (get "fields" j)) with
      | Some type_, Some fields -> Data { type_; variant = string_of (get "variant" j); fields = List.map read_constant fields }
      | _ -> fail ("a malformed constant: " ^ J.to_text j))
  | `Assoc _ | `List _ -> (
      match (try Some (Y3_runtime.Payload.decode j) with Y3_runtime.Payload.Error m -> if m = "a malformed float" then fail "a malformed float constant" else None) with
      (* An f32 constant must be a binary32 value exactly: the compiler only writes those. *)
      | Some (Float (f, 32)) when (not (Float.is_nan f)) && Y3_text.Number_text.fround f <> f -> fail (quoted (get "float" j) ^ " is not a binary32 value, so it cannot be an f32 constant")
      | Some (Rune r) when r < 0 || r > 0x10ffff || (r >= 0xd800 && r <= 0xdfff) -> fail (Printf.sprintf "rune %d is not a Unicode scalar value" r)
      | Some ((Int _ | Float _ | Rune _ | Text _ | Bool _ | Unit) as v) -> v
      | _ -> ( match get "rune" j with Some r -> fail (Printf.sprintf "rune %s is not a Unicode scalar value" (J.to_text r)) | None -> fail ("a malformed constant: " ^ J.to_text j)))
  | _ -> fail "a constant must be an object"

let rec read_pattern (j : J.t) : Hir.pattern =
  let text k = string_of (get k j) and fields = list_of (get "fields" j) in
  match (text "kind", text "type", text "variant", fields) with
  | Some "wildcard", _, _, _ -> Wildcard
  | Some "bind", _, _, _ when text "local" <> None -> Bind (Option.get (text "local"))
  | Some "literal", _, _, _ -> Literal (read_constant (Option.value (get "value" j) ~default:`Null))
  | Some "variant", Some type_, Some variant, Some fields -> Variant { type_; variant; fields = List.map read_pattern fields }
  | Some "record", Some type_, _, Some fields -> Record { type_; fields = List.map read_pattern fields }
  | _ -> raise (Error ("a malformed pattern: " ^ J.to_text j))

(* A malformed type is refused where it is used, by the verifier. *)
let rec read_type (j : J.t) : Types.t =
  let text k = string_of (get k j) in
  let element () = Option.fold ~none:Verify.malformed ~some:read_type (get "element" j) in
  match (text "kind", text "name") with
  | Some "prim", Some n -> Prim n
  | Some "param", Some n -> Param n
  | Some "var", _ -> ( match any_int (get "id" j) with Some id -> Var id | None -> Verify.malformed)
  | Some "named", Some n -> ( match list_of (get "args" j) with Some args -> Named (n, List.map read_type args) | None -> Verify.malformed)
  | Some "array", _ -> Array (element (), Option.value (any_int (get "length" j)) ~default:(-1))
  | Some "slice", _ -> Slice (element ())
  | _ -> Verify.malformed

let read_typedef (j : J.t) : Types.def =
  let name = match string_of (get "name" j) with Some n -> n | None -> raise (Error "a malformed type declaration") in
  let fail () = raise (Error (Printf.sprintf "type '%s': a malformed declaration" name)) in
  let list k of_ = match list_of (get k j) with Some l -> List.map of_ l | None -> fail () in
  let text k j = match string_of (get k j) with Some s -> s | None -> fail () in
  let params = list "params" (fun p -> match p with `String s -> s | _ -> fail ()) in
  match string_of (get "kind" j) with
  | Some "product" -> Product { name; params; fields = list "fields" (fun f -> { Types.fname = text "name" f; ftype = Option.fold ~none:Verify.malformed ~some:read_type (get "type" f) }) }
  | Some "sum" -> Sum { name; params; variants = list "variants" (fun v -> { Types.vname = text "name" v; vfields = (match list_of (get "fields" v) with Some l -> List.map read_type l | None -> fail ()) }) }
  | _ -> Opaque { name; params }

let read_coordinate where j =
  match (any_int (get "x" j), any_int (get "y" j), any_int (get "z" j)) with Some x, Some y, Some z -> (x, y, z) | _ -> error where "a malformed position"

let read_pose where (j : J.t) : Y3_runtime.Machine.pose =
  let direction k o = Option.bind (string_of (get k o)) Y3_space.Orientation.of_name in
  match (get "position" j, get "orientation" j) with
  | Some p, Some o -> (
      match (direction "forward" o, direction "up" o) with Some forward, Some up -> { position = read_coordinate where p; orientation = { forward; up } } | _ -> error where "a malformed orientation")
  | _ -> error where "a malformed pose"

let read_instruction where (j : J.t) : Y3_runtime.Machine.instruction =
  let bad () = error where "a malformed machine instruction" in
  let choose k name all = match Option.bind (string_of (get k j)) (named name all) with Some x -> x | None -> bad () in
  match string_of (get "op" j) with
  | Some "nop" -> Nop
  | Some "end" -> End
  | Some "turn" -> Turn (choose "turn" Direction.turn_name Direction.turns)
  | Some "face" -> Face (choose "compass" Direction.compass_name Direction.compass)
  | Some "step" -> Step (choose "relative" Direction.relative_name Direction.relatives)
  | Some "floor" -> ( match any_int (get "delta" j) with Some ((1 | -1) as d) -> Floor d | _ -> bad ())
  | Some "jump" -> ( match get "to" j with Some p -> Jump (read_pose where p) | None -> bad ())
  | _ -> bad ()

let read_span (j : J.t) : Ast.span option =
  let position k = Option.bind (get k j) (fun p -> match (any_int (get "line" p), any_int (get "column" p)) with Some line, Some column -> Some { Ast.line; column } | _ -> None) in
  match (position "start", position "end") with Some start, Some end_ -> Some { start; end_ } | _ -> None

(* Identities are opaque strings: checked for shape, never interpreted. *)
let read_ids (j : J.t) : Ids.cell option =
  let id k = match string_of (get k j) with Some s when s <> "" && Y3_text.Unicode.utf16_length s < 256 -> Some s | _ -> None in
  match (id "document", id "module", id "plane", id "cell", get "node" j, id "node") with
  | Some document, Some module_, Some plane, Some cell, Some `Null, _ -> Some { document; module_; plane; cell; node = None }
  | Some document, Some module_, Some plane, Some cell, _, (Some _ as node) -> Some { document; module_; plane; cell; node }
  | _ -> None

(* The foreign tables, read as hostile input: every field is checked, every declaration obeys
   the FFI rules and names a pinned library inside the project. The library's real export
   types are checked against these declarations again when it loads. *)
let read_foreign m =
  let fail fmt = error "foreign table" fmt in
  let libs, decls = match (list_of (get "libraries" m), list_of (get "foreign" m)) with Some l, Some d -> (l, d) | _ -> fail "missing" in
  let hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
  let libraries =
    List.fold_left
      (fun known j ->
        match (string_of (get "alias" j), string_of (get "path" j), string_of (get "sha256" j)) with
        | Some alias, Some path, Some sha256 when String.length sha256 = 64 && String.for_all hex sha256 ->
            if not (Y3_space.Manifest.is_project_path path) then fail "library '%s' is at '%s', outside the project" alias path;
            if List.mem_assoc alias known then fail "library '%s' appears twice" alias;
            known @ [ (alias, { Ffi.alias; path; sha256 }) ]
        | _ -> fail "a malformed library entry")
      [] libs
  in
  let scalar j = match string_of (get "type" j) with Some s when List.mem s Ffi.scalars -> Some s | _ -> None in
  let length j = int_in 0 ((1 lsl 20) + 1) (get "length" j) in
  let param j : Ffi.param =
    match (string_of (get "kind" j), scalar j, get "length" j, length j) with
    | Some "scalar", Some s, _, _ -> Scalar s
    | Some "text", _, _, _ -> Text
    | Some "handle", _, _, _ -> Handle
    | Some "bytes", _, Some `Null, _ -> Bytes None
    | Some "bytes", _, _, Some n -> Bytes (Some n)
    | Some "out", _, _, Some n -> Out n
    | _ -> fail "a malformed FFI parameter %s" (J.to_text j)
  in
  let result j : Ffi.result =
    match (string_of (get "kind" j), scalar j, length j) with
    | Some "unit", _, _ -> Unit_result
    | Some "handle", _, _ -> Handle_result
    | Some "scalar", Some s, _ -> Scalar_result s
    | Some "out", _, Some n -> Out_result n
    | _ -> fail "a malformed FFI result %s" (J.to_text j)
  in
  let foreign =
    List.fold_left
      (fun known j ->
        let text k = string_of (get k j) in
        match (text "library", text "name", text "symbol", get "pure" j, get "frees" j, list_of (get "params" j)) with
        | Some library, Some name, Some symbol, Some (`Bool pure), Some (`Bool frees), Some params ->
            let params = List.map param params in
            let result = result (Option.value (get "result" j) ~default:`Null) in
            let decl : Ffi.decl = { id = library ^ "." ^ name; library; name; symbol; params; result; pure; frees } in
            if text "id" <> Some decl.id then fail "declaration '%s' is not named '%s'" (quoted (get "id" j)) decl.id;
            if not (List.mem_assoc library libraries) then fail "'%s' uses library '%s', which is not pinned" decl.id library;
            if List.mem_assoc decl.id known then fail "'%s' is declared twice" decl.id;
            (try Ffi.check_decl decl with Ffi.Error e -> fail "%s" e);
            known @ [ (decl.id, decl) ]
        | _ -> fail "a malformed declaration")
      [] decls
  in
  (libraries, foreign)

let load (m : J.t) =
  let fail fmt = error "module" fmt in
  let items k = match list_of (get k m) with Some l -> Array.of_list l | None -> fail "a missing table '%s'" k in
  let registers = match int_in 0 (1 lsl 20) (get "registers" m) with Some n -> n | None -> fail "a bad register count" in
  if List.exists (fun k -> list_of (get k m) = None) [ "blocks"; "nodes"; "constants" ] then fail "missing tables";
  let constants = Array.map read_constant (items "constants") in
  let patterns = Array.map read_pattern (items "patterns") in
  let types = Array.map read_type (items "types") in
  let call_types =
    Array.map
      (fun j : Callable.types ->
        { args = List.map read_type (Option.value (list_of (get "args" j)) ~default:[]); result_type = Option.fold ~none:Verify.malformed ~some:read_type (get "result" j) })
      (items "callTypes")
  in
  let edges = items "edges" and raw_blocks = items "blocks" in
  let text k j = match string_of (get k j) with Some s -> s | None -> fail "a malformed '%s'" k in
  let noun : J.t -> Hir.noun = function
    | `List [ id; `String name; ty ] when any_int (Some id) <> None -> { id = Option.get (any_int (Some id)); name; ty = read_type ty }
    | _ -> fail "a malformed noun"
  in
  let bodies = Array.to_list (Array.map (fun b -> (text "id" b, List.map noun (Option.value (list_of (get "nouns" b)) ~default:[]))) (items "bodies")) in
  let procedures =
    Array.to_list
      (Array.map
         (fun p ->
           let list k of_ = match list_of (get k p) with Some l -> List.map of_ l | None -> fail "a malformed callable plane" in
           let param j = match any_int (get "noun" j) with Some n -> (n, text "name" j, Option.fold ~none:Verify.malformed ~some:read_type (get "type" j)) | None -> fail "a malformed parameter" in
           (text "id" p, (text "name" p, text "module" p, list "params" param, list "results" read_type)))
         (items "procedures"))
  in
  if not (List.mem_assoc Cfg.main bodies) then fail "no main body";
  let noun_ids = Hashtbl.create 64 in
  List.iter (fun (body, nouns) -> List.iter (fun (n : Hir.noun) -> Hashtbl.replace noun_ids (body, n.id) ()) nouns) bodies;
  let libraries, foreign = read_foreign m in
  (* Nodes and their first blocks. *)
  let raw_nodes = items "nodes" in
  let node_block = Array.make (Array.length raw_nodes) (-1) in
  let block_node =
    Array.mapi
      (fun i b ->
        let where = Verify.block_name i in
        match int_in 0 (Array.length raw_nodes) (get "node" b) with
        | None -> error where "node #%s does not exist" (quoted (get "node" b))
        | Some n ->
            let starts = match get "start" b with Some (`Bool s) -> s | _ -> error where "a malformed start" in
            if starts then begin
              if node_block.(n) >= 0 then error where "node #%d has two starting blocks" n;
              node_block.(n) <- i
            end;
            n)
      raw_blocks
  in
  let revision = match get "revision" m with Some `Null -> None | Some (`String s) -> Some s | _ -> fail "a revision must be a string or null" in
  let nodes =
    Array.mapi
      (fun i n : Executable.node ->
        let where = Printf.sprintf "node #%d" i in
        let body = quoted (get "body" n) in
        if not (List.mem_assoc body bodies) then error where "unknown body '%s'" body;
        let ids = Option.map (fun j -> match read_ids j with Some ids -> ids | None -> error where "malformed identities") (get "ids" n) in
        if node_block.(i) < 0 then error where "has no starting block";
        let or_null k read = match get k n with Some `Null -> None | Some j when read j <> None -> read j | _ -> error where "a malformed %s" k in
        let text j = string_of (Some j) in
        { body; pose = read_pose where (Option.value (get "pose" n) ~default:`Null); sentence = or_null "sentence" text; plane = or_null "plane" text; span = or_null "span" read_span; ids })
      raw_nodes
  in
  let rec read_target where (j : J.t) : Cfg.target =
    match string_of (get "kind" j) with
    | Some "node" -> (
        match int_in 0 (Array.length nodes) (get "node" j) with Some n -> Node n | None -> error where "jumps to node #%s, which does not exist" (quoted (get "node" j)))
    | Some "void" -> Void (read_coordinate where (Option.value (get "at" j) ~default:`Null))
    | Some "halt" -> Halt
    | Some "return" -> Return
    | Some "call" ->
        let plane = quoted (get "plane" j) in
        if not (List.mem_assoc plane procedures) then error where "calls '%s', which does not exist" plane;
        let part k = read_target where (Option.value (get k j) ~default:`Null) in
        let entry = part "entry" in
        Call { plane; entry; continuation = part "continuation" }
    | _ -> error where "a malformed jump target"
  in
  let read_edge where i : Cfg.edge =
    match int_in 0 (Array.length edges) i with
    | None -> error where "edge %s is not in the edge table" (quoted i)
    | Some i ->
        let e = edges.(i) in
        let target = read_target where (Option.value (get "target" e) ~default:`Null) in
        let optional k of_ = match get k e with None | Some `Null -> None | Some j -> Some (of_ where j) in
        let kind = match List.find_opt (fun (_, name) -> Some name = string_of (get "kind" e)) Cfg.edge_kinds with Some (k, _) -> k | None -> error where "a malformed edge" in
        { kind; instruction = optional "instruction" read_instruction; next = optional "next" read_pose; target }
  in
  let read_block i b : Mir.block =
    let where = Verify.block_name i in
    let fail m = error where "%s" m in
    let node = block_node.(i) in
    let body = nodes.(node).body in
    let is_noun n = Hashtbl.mem noun_ids (body, n) in
    let reg j = match int_in 0 registers j with Some r -> r | None -> error where "register %s does not exist" (quoted j) in
    let regs what j = match list_of j with Some l -> List.map (fun r -> reg (Some r)) l | None -> fail what in
    let block_ref j =
      match int_in 0 (Array.length raw_blocks) j with Some b when block_node.(b) = node -> b | _ -> error where "block %s is not a block of the same step" (quoted j)
    in
    let pooled items what verb j = match int_in 0 (Array.length items) j with Some i -> items.(i) | None -> error where "%s %s %s not in the pool" what (quoted j) verb in
    let operand kind (v : J.t) =
      let j = Some v in
      match kind with
      | Reg -> N (reg j)
      | Regs -> Ns (regs "expected a register list" j)
      | Noun -> ( match any_int j with Some n when is_noun n -> N n | _ -> error where "noun #%s is not a noun of body '%s'" (quoted j) body)
      | Int -> ( match int_in 0 (1 lsl 30) j with Some i -> N i | None -> fail "a bad integer operand")
      | Str -> ( match v with `String s -> T s | _ -> fail "expected a string operand")
      | Str_or_null -> ( match v with `Null -> T_opt None | `String s -> T_opt (Some s) | _ -> fail "expected a string or null")
      | Constant -> Value (pooled constants "constant" "is" j)
      | Pattern -> Pat (pooled patterns "pattern" "is" j)
      | Type -> Ty (pooled types "type" "is" j)
      | Call_types -> Call_ty (pooled call_types "call types" "are" j)
      | Pose -> At (read_pose where v)
      | Moment -> ( match v with `String (("now" | "start" | "end") as m) -> T m | _ -> error where "'%s' is not a moment" (quoted j))
      | Binds -> (
          match v with
          | `List l -> Bound (List.map (function `List (`String local :: rest) -> (local, reg (List.nth_opt rest 0)) | _ -> fail "a binding needs a name") l)
          | _ -> fail "expected bindings")
    in
    let instruction : J.t -> op = function
      | `List (code :: rest) ->
          let name, kinds = match int_in 0 (Array.length table) (Some code) with Some c -> table.(c) | None -> error where "unknown opcode %s" (quoted (Some code)) in
          if List.length rest <> List.length kinds then error where "'%s' takes %d operands, not %d" name (List.length kinds) (List.length rest);
          let o = operation fail name (List.map2 operand kinds rest) in
          (match o with
          | Builtin { callee; args; _ } -> (
              match Hashtbl.find_opt Standard_library.by_id callee with
              | None -> error where "no built-in '%s'" callee
              | Some c ->
                  let want = List.length c.signature.params and more = c.signature.rest <> None and n = List.length args in
                  if if more then n < want else n <> want then error where "'%s' takes %d%s arguments, not %d" callee want (if more then " or more" else "") n)
          | Foreign { callee; _ } when not (List.mem_assoc callee foreign) -> error where "calls foreign function '%s', which is not declared" callee
          | _ -> ());
          o
      | j -> error where "unknown opcode %s" (quoted (match j with `List [] -> None | j -> Some j))
    in
    let ops = match list_of (get "code" b) with Some code -> List.map instruction code | None -> fail "no code" in
    let end_ = match list_of (get "end" b) with Some l -> l | None -> fail "no terminator" in
    let at k = List.nth_opt end_ k in
    let terminator =
      match string_of (at 0) with
      | Some "edge" -> Edge (read_edge where (at 1))
      | Some "back" -> Back (if at 1 = Some `Null then None else Some (read_edge where (at 1)))
      | Some "call" ->
          let plane = quoted (at 1) in
          let params = match List.assoc_opt plane procedures with Some (_, _, params, _) -> params | None -> error where "calls '%s', which does not exist" plane in
          let args = regs "expected a register list" (at 2) in
          if List.length args <> List.length params then error where "'%s' takes %d arguments, not %d" plane (List.length params) (List.length args);
          let results =
            List.map (fun j -> match any_int (Some j) with Some n when is_noun n -> n | _ -> fail "a call's results must be nouns of the caller")
              (match list_of (at 3) with Some l -> l | None -> fail "a call's results must be nouns of the caller")
          in
          let edge = read_edge where (at 4) in
          (match edge.target with Call t when t.plane = plane -> () | _ -> fail "a call's edge must lead into the callee");
          Call { plane; args; results; edge }
      | Some "return" ->
          if body = Cfg.main then fail "a return with no call frame: the main body never returns";
          Return (regs "expected a register list" (at 1))
      | Some "test" ->
          let c = match list_of (at 1) with Some c -> c | None -> fail "a malformed test" in
          let arg k = reg (List.nth_opt c k) in
          let test =
            match (string_of (List.nth_opt c 0), Option.bind (string_of (List.nth_opt c 1)) order_of) with
            | Some "eq", _ -> let a = arg 1 in let b = arg 2 in Equal { a; b; negated = List.nth_opt c 3 = Some (`Bool true) }
            | Some "order", Some order -> let a = arg 2 in let b = arg 3 in Ordered { order; a; b }
            | Some "bool", _ -> Holds (arg 1)
            | _ -> fail "a malformed test"
          in
          let then_ = block_ref (at 2) in
          Branch { test; then_; otherwise = block_ref (at 3) }
      | Some "if" ->
          let cond = reg (at 1) in
          let then_ = block_ref (at 2) in
          If { cond; then_; otherwise = block_ref (at 3) }
      | Some "goto" -> Goto (block_ref (at 1))
      | Some "unreachable" -> Unreachable (quoted (at 1))
      | _ -> error where "unknown terminator '%s'" (quoted (at 0))
    in
    { id = i; node; start = get "start" b = Some (`Bool true); ops; terminator }
  in
  let blocks = Array.mapi read_block raw_blocks in
  (* Steps in the order their first blocks appear. *)
  let each_step f = Array.iter (fun (b : Mir.block) -> if b.start then f b.node b.id) blocks in
  each_step (fun _ first -> Verify.registers ~op_name blocks first);
  each_step
    (Verify.types
       { blocks; nodes; noun_types = List.map (fun (id, nouns) -> (id, List.map (fun (n : Hir.noun) -> (n.id, n.ty)) nouns)) bodies;
         procedures = List.map (fun (id, (_, _, params, results)) -> (id, (List.map (fun (_, _, t) -> t) params, results))) procedures;
         typedefs = Array.to_list (Array.map read_typedef (items "typedefs")); foreign });
  let entries =
    Array.to_list (Array.map (function `List [ `String id; t ] -> (id, read_target ("entry " ^ id) t) | _ -> fail "a malformed entry") (items "entries"))
  in
  if not (List.mem_assoc Cfg.main entries) then fail "no entry for main";
  (* What the runtime core needs to know about the program: nouns and callable planes. *)
  let body id param_nouns : Program.body =
    { space = { manifest = None; layers = [||] }; cells = []; nouns = Option.value (List.assoc_opt id bodies) ~default:[]; param_nouns }
  in
  let procedure (id, (name, module_, params, results)) : string * Program.procedure =
    (id, { id; name; module_; params; results; body = body id (List.map (fun (n, _, _) -> n) params) })
  in
  let program : Program.t =
    { main = body Cfg.main []; procedures = List.map procedure procedures; types = Array.to_list (Array.map read_typedef (items "typedefs")); foreign; libraries }
  in
  let max_steps = match any_int (get "maxSteps" m) with Some n -> n | None -> fail "a bad step limit" in
  { executable = { blocks; node_block; nodes; entries; registers }; program; max_steps; module_ = text "module" m; revision }

let read text =
  if not (String.is_valid_utf_8 text) then raise (Error "the artifact is not valid UTF-8");
  let header, body = match String.index_opt text '\n' with Some i -> (String.sub text 0 i, String.sub text (i + 1) (String.length text - i - 1)) | None -> (text, text) in
  let digits = if String.starts_with ~prefix:(magic ^ " ") header then String.sub header 5 (String.length header - 5) else "" in
  if not (Y3_text.Unicode.is_digits digits) then raise (Error "not a Y3 bytecode artifact (no 'Y3BC <version>' header)");
  if int_of_string_opt ("0u" ^ digits) <> Some version then raise (Error (Printf.sprintf "bytecode version %s is not supported: this toolchain reads version %d; rebuild from source" digits version));
  let module_ = try Y3_json.Json.read body with Y3_json.Json.Malformed -> raise (Error "the artifact's body is not valid JSON") in
  if get "magic" module_ <> Some (`String magic) || get "version" module_ <> Some (`Int version) then raise (Error "the artifact's header and body disagree");
  module_

let load_text text = load (read text)

(* A program as the artifact `y3 build` writes: optimised and encoded. *)
let build ?revision (program : Program.t) (manifest : Y3_space.Manifest.t) ~module_ =
  let mir, nodes = Executable.compile program manifest.start in
  let mir, _ = Optimize.run mir in
  write (encode ?revision mir nodes program ~module_ ~max_steps:manifest.max_steps ~start:manifest.start)
