(* MIR: the spatial CFG with every step's work written out as explicit operations on
   registers (docs/internals/compiler-pipeline.md §4). Each operation is one call into the
   runtime core or one shared evaluation operation, in exactly the order the reference
   interpreter evaluates HIR. No Korean appears here; sentences live in the debug map.

   Registers are written once, and none outlives the step that writes it: values that cross
   steps are nouns, which the runtime keeps as semantic versions. *)

open Y3_semantics
module M = Y3_runtime.Machine
module Ops = Y3_runtime.Evaluate.Ops

type reg = int

(* Types are explicit where the operands alone do not determine them: a literal (3 could be
   any integer type), a construction (None's argument) and an array (an empty one).
   Everywhere else the bytecode verifier derives a register's type. *)
type op =
  | Const of { dst : reg; value : Value.t; ty : Types.t }
  | Load of { dst : reg; noun : int }  (** a noun's value, settled; records a use *)
  | Recorded of { dst : reg; noun : int }  (** the version itself, symbolic identity kept *)
  | Anchor_read of { dst : reg; noun : int; start : bool }
  | Moment_read of { dst : reg; noun : int; moment : string; next : bool }
  | Move of { dst : reg; src : reg }
  | Arith of { dst : reg; op : Numeric.arith; ty : string; a : reg; b : reg }
  | Now of { dst : reg; src : reg; purpose : string }  (** concrete now, or UNRESOLVED *)
  | Not of { dst : reg; a : reg }
  | Eq of { dst : reg; a : reg; b : reg }
  | Order of { dst : reg; order : Numeric.order; a : reg; b : reg }
  | Builtin of { dst : reg; callee : string; args : reg list; types : Callable.types }
  | Foreign of { dst : reg; callee : string; args : reg list }  (** an 외부 call; args are concrete *)
  | Construct of { dst : reg; type_ : string; variant : string option; fields : reg list; result : Types.t }
  | Field of { dst : reg; record : reg; index : int; name : string }
  | Check_field of { record : reg; index : int; name : string }
  | Set_field of { dst : reg; record : reg; index : int; value : reg }
  | Array of { dst : reg; elements : reg list; ty : Types.t }
  | Index of { dst : reg; base : reg; index : reg }
  | Check_writable of { base : reg }
  | Write_position of { dst : reg; base : reg; index : reg }
  | Set_index of { dst : reg; base : reg; at : reg; value : reg }
  | Slice_bound of { dst : reg; base : reg; bound : reg }
  | Slice of { dst : reg; base : reg; from : reg; to_ : reg }
  | Length of { dst : reg; base : reg }
  | Test of { dst : reg; scrutinee : reg; pattern : Hir.pattern; binds : (string * reg) list }
      (** a Bool; on a match [binds] receive the bound values, in the pattern's order *)
  | Assign of { noun : int; src : reg }
  | Declare of int
  | Receive of int
  | Send of int
  | Past_left of { dst : reg; noun : int; start : bool }
  | Past of { left : reg; right : reg; start : bool }
  | Promise of { noun : int; src : reg }
  | Fixed_point
  | Mark of string
  | Order_later of { order : Numeric.order; left : reg; right : reg }
  | Anchor of M.pose
  | Leave  (** a conditional back-edge not taken leaves the innermost loop *)
  | End

type test = Equal of { a : reg; b : reg; negated : bool } | Ordered of { order : Numeric.order; a : reg; b : reg } | Holds of reg

(* How a block ends. Edges lead to CFG targets; block numbers stay inside the step. *)
type terminator =
  | Edge of Cfg.edge  (** the step is over: leave the node by this edge *)
  | Back of Cfg.edge option  (** end the iteration, then the edge (None: FAULT) *)
  | Call of { plane : string; args : reg list; results : int list; edge : Cfg.edge }
  | Return of reg list
  | Branch of { test : test; then_ : int; otherwise : int }  (** a statement's condition: reports a test effect *)
  | If of { cond : reg; then_ : int; otherwise : int }  (** inside an expression: a pattern test *)
  | Goto of int
  | Unreachable of string

(* A block belongs to one CFG node; a node's first block is where its step begins. *)
type block = { id : int; node : int; start : bool; mutable ops : op list; mutable terminator : terminator }

type t = {
  cfg : Cfg.t;
  blocks : block array;
  node_block : int array;  (** CFG node → its first block *)
  registers : int;  (** per step, at most *)
}

exception Error of string

(* The register an operation writes, not counting a test's bindings. *)
let dst = function
  | Const { dst; _ } | Load { dst; _ } | Recorded { dst; _ } | Anchor_read { dst; _ } | Moment_read { dst; _ } | Move { dst; _ } | Arith { dst; _ } | Now { dst; _ }
  | Not { dst; _ } | Eq { dst; _ } | Order { dst; _ } | Builtin { dst; _ } | Foreign { dst; _ } | Construct { dst; _ } | Field { dst; _ } | Set_field { dst; _ }
  | Array { dst; _ } | Index { dst; _ } | Write_position { dst; _ } | Set_index { dst; _ } | Slice_bound { dst; _ } | Slice { dst; _ } | Length { dst; _ }
  | Test { dst; _ } | Past_left { dst; _ } ->
      Some dst
  | Check_field _ | Check_writable _ | Assign _ | Declare _ | Receive _ | Send _ | Past _ | Promise _ | Fixed_point | Mark _ | Order_later _ | Anchor _ | Leave | End -> None

(* The registers an operation reads. The order is part of the WebAssembly calling
   convention: registers are handed over in it. *)
let reads = function
  | Const _ | Load _ | Recorded _ | Anchor_read _ | Moment_read _ | Declare _ | Receive _ | Send _ | Past_left _ | Fixed_point | Mark _ | Anchor _ | Leave | End -> []
  | Move { src; _ } | Now { src; _ } | Assign { src; _ } | Promise { src; _ } -> [ src ]
  | Arith { a; b; _ } | Eq { a; b; _ } | Order { a; b; _ } -> [ a; b ]
  | Not { a; _ } -> [ a ]
  | Builtin { args; _ } | Foreign { args; _ } -> args
  | Construct { fields; _ } -> fields
  | Field { record; _ } | Check_field { record; _ } -> [ record ]
  | Set_field { record; value; _ } -> [ record; value ]
  | Array { elements; _ } -> elements
  | Index { base; index; _ } | Write_position { base; index; _ } -> [ base; index ]
  | Check_writable { base } | Length { base; _ } -> [ base ]
  | Set_index { base; at; value; _ } -> [ value; base; at ]
  | Slice_bound { base; bound; _ } -> [ base; bound ]
  | Slice { base; from; to_; _ } -> [ base; from; to_ ]
  | Test { scrutinee; _ } -> [ scrutinee ]
  | Past { left; right; _ } | Order_later { left; right; _ } -> [ left; right ]

let terminator_reads = function
  | Call { args; _ } -> args
  | Return values -> values
  | If { cond; _ } -> [ cond ]
  | Branch { test = Holds a; _ } -> [ a ]
  | Branch { test = Equal { a; b; _ } | Ordered { a; b; _ }; _ } -> [ a; b ]
  | Edge _ | Back _ | Goto _ | Unreachable _ -> []

(* Rewrites the registers an operation reads. *)
let map_reads f = function
  | (Const _ | Load _ | Recorded _ | Anchor_read _ | Moment_read _ | Declare _ | Receive _ | Send _ | Past_left _ | Fixed_point | Mark _ | Anchor _ | Leave | End) as o -> o
  | Move o -> Move { o with src = f o.src }
  | Now o -> Now { o with src = f o.src }
  | Assign o -> Assign { o with src = f o.src }
  | Promise o -> Promise { o with src = f o.src }
  | Arith o -> Arith { o with a = f o.a; b = f o.b }
  | Eq o -> Eq { o with a = f o.a; b = f o.b }
  | Order o -> Order { o with a = f o.a; b = f o.b }
  | Not o -> Not { o with a = f o.a }
  | Builtin o -> Builtin { o with args = List.map f o.args }
  | Foreign o -> Foreign { o with args = List.map f o.args }
  | Construct o -> Construct { o with fields = List.map f o.fields }
  | Field o -> Field { o with record = f o.record }
  | Check_field o -> Check_field { o with record = f o.record }
  | Set_field o -> Set_field { o with record = f o.record; value = f o.value }
  | Array o -> Array { o with elements = List.map f o.elements }
  | Index o -> Index { o with base = f o.base; index = f o.index }
  | Write_position o -> Write_position { o with base = f o.base; index = f o.index }
  | Check_writable o -> Check_writable { base = f o.base }
  | Length o -> Length { o with base = f o.base }
  | Set_index o -> Set_index { o with base = f o.base; at = f o.at; value = f o.value }
  | Slice_bound o -> Slice_bound { o with base = f o.base; bound = f o.bound }
  | Slice o -> Slice { o with base = f o.base; from = f o.from; to_ = f o.to_ }
  | Test o -> Test { o with scrutinee = f o.scrutinee }
  | Past o -> Past { o with left = f o.left; right = f o.right }
  | Order_later o -> Order_later { o with left = f o.left; right = f o.right }

let map_terminator_reads f = function
  | Call c -> Call { c with args = List.map f c.args }
  | Return values -> Return (List.map f values)
  | If t -> If { t with cond = f t.cond }
  | Branch t ->
      let test = match t.test with Holds a -> Holds (f a) | Equal c -> Equal { c with a = f c.a; b = f c.b } | Ordered c -> Ordered { c with a = f c.a; b = f c.b } in
      Branch { t with test }
  | (Edge _ | Back _ | Goto _ | Unreachable _) as t -> t

(* The locals a pattern binds, in the order the matcher binds them. *)
let rec binds_of : Hir.pattern -> string list = function
  | Bind l -> [ l ]
  | Variant { fields; _ } | Record { fields; _ } -> List.concat_map binds_of fields
  | Wildcard | Literal _ -> []

(* ---- Lowering. *)

let lower (cfg : Cfg.t) =
  let blocks = Dynarray.create () in
  let new_block ?(start = false) node =
    let b = { id = Dynarray.length blocks; node; start; ops = []; terminator = Unreachable "unfinished" } in
    Dynarray.add_last blocks b;
    b
  in
  let registers = ref 0 in
  let lower_node (node : Cfg.node) =
    let next = ref 0 (* registers, numbered per step *) in
    let reg () = let r = !next in incr next; r in
    let block = ref (new_block ~start:true node.id) in
    let first = !block.id in
    let emit op = !block.ops <- op :: !block.ops in
    let finish t = !block.terminator <- t in
    (* An operation whose result is a new register, numbered after its operands. *)
    let into make = let dst = reg () in emit (make dst); dst in
    let rec expr locals (e : Hir.expr) =
      let sub = expr locals in
      let needed x purpose = let src = sub x in into (fun dst -> Now { dst; src; purpose }) in
      match e.node with
      | Literal { value; _ } -> into (fun dst -> Const { dst; value = Ops.literal value e.ty; ty = e.ty })
      | Load_noun noun -> into (fun dst -> Load { dst; noun })
      | Load_local l -> ( match List.assoc_opt l locals with Some src -> into (fun dst -> Move { dst; src }) | None -> raise (Error (Printf.sprintf "'%s' is not bound" l)))
      | Anchor_read { noun; start } -> into (fun dst -> Anchor_read { dst; noun; start })
      | Moment_read { noun; moment; next } -> into (fun dst -> Moment_read { dst; noun; moment; next })
      | Arith (op, l, r) ->
          let a = sub l in
          let b = sub r in
          into (fun dst -> Arith { dst; op; ty = Numeric.numeric_type e.ty; a; b })
      | Compare (order, l, r) ->
          let a = needed l "this comparison" in
          let b = needed r "this comparison" in
          into (fun dst -> Order { dst; order; a; b })
      | Eq (l, r) ->
          let a = needed l "this comparison" in
          let b = needed r "this comparison" in
          into (fun dst -> Eq { dst; a; b })
      | Not o -> let a = needed o "this negation" in into (fun dst -> Not { dst; a })
      | Call { callee; args } ->
          let regs = List.map sub args in
          into (fun dst -> Builtin { dst; callee; args = regs; types = { args = List.map (fun (a : Hir.expr) -> a.ty) args; result_type = e.ty } })
      | Foreign_call { foreign; args } ->
          (* Foreign code takes concrete values only: each argument is needed now. *)
          let args = List.map (fun a -> needed a (Y3_runtime.Core.foreign_label foreign)) args in
          into (fun dst -> Foreign { dst; callee = foreign; args })
      | Construct { type_name; variant; args } ->
          let fields = List.map (fun a -> needed a "a data value") args in
          into (fun dst -> Construct { dst; type_ = type_name; variant; fields; result = e.ty })
      | Field { record; field; index } -> let record = needed record "a field" in into (fun dst -> Field { dst; record; index; name = field })
      | Set_field { record; field; index; value } ->
          let record = needed record "a field" in
          emit (Check_field { record; index; name = field });
          let value = needed value "a data value" in
          into (fun dst -> Set_field { dst; record; index; value })
      | Array_literal es -> let elements = List.map (fun x -> needed x "an array") es in into (fun dst -> Array { dst; elements; ty = e.ty })
      | Index { base; index } ->
          let base = needed base "an element" in
          let index = needed index "an index" in
          into (fun dst -> Index { dst; base; index })
      | Set_index { base; index; value } ->
          let base = needed base "an element" in
          emit (Check_writable { base });
          let index = needed index "an index" in
          let at = into (fun dst -> Write_position { dst; base; index }) in
          let value = needed value "an array" in
          into (fun dst -> Set_index { dst; base; at; value })
      | Slice { base; from; to_ } ->
          let base = needed base "a slice" in
          let bound = needed from "a slice" in
          let from = into (fun dst -> Slice_bound { dst; base; bound }) in
          let bound = needed to_ "a slice" in
          let to_ = into (fun dst -> Slice_bound { dst; base; bound }) in
          into (fun dst -> Slice { dst; base; from; to_ })
      | Length b -> let base = needed b "a length" in into (fun dst -> Length { dst; base })
      | Match { scrutinee; arms } ->
          (* Each arm: test the pattern, then either evaluate the body or try the next arm. *)
          let scrutinee = needed scrutinee "a match" in
          let result = reg () in
          let join = new_block node.id in
          List.iter
            (fun (pattern, body) ->
              let binds = List.map (fun l -> (l, reg ())) (binds_of pattern) in
              let cond = into (fun dst -> Test { dst; scrutinee; pattern; binds }) in
              let matched = new_block node.id in
              let rest = new_block node.id in
              finish (If { cond; then_ = matched.id; otherwise = rest.id });
              block := matched;
              let src = expr (List.rev_append binds locals) body in
              emit (Move { dst = result; src });
              finish (Goto join.id);
              block := rest)
            arms;
          finish (Unreachable "no arm matched; the type checker should have caught this");
          block := join;
          result
    in
    let expr = expr [] in
    let rec statement (stmt : Hir.stmt option) (edge : Cfg.edge option) =
      let leave () =
        match edge with
        | Some e -> finish (Edge e)
        | None -> raise (Error (Printf.sprintf "node #%d has no edge for %s" node.id (match stmt with Some s -> Hir.stmt_name s | None -> "a blank cell")))
      in
      match Option.map (fun (s : Hir.stmt) -> s.s) stmt with
      | None | Some (Move _ | Turn _ | Floor_move _) -> leave ()
      | Some (Store_noun { noun; value }) -> let src = expr value in emit (Assign { noun; src }); leave ()
      | Some (Eval e) -> ignore (expr e); leave ()
      | Some (Temporal_declare n) -> emit (Declare n); leave ()
      | Some (Temporal_receive n) -> emit (Receive n); leave ()
      | Some (Temporal_send n) -> emit (Send n); leave ()
      | Some (Temporal_assert { noun; start; value }) ->
          let left = into (fun dst -> Past_left { dst; noun; start }) in
          (* A noun on the right keeps its symbolic identity. *)
          let right = match value.node with Load_noun noun -> into (fun dst -> Recorded { dst; noun }) | _ -> expr value in
          emit (Past { left; right; start });
          leave ()
      | Some (Temporal_promise { noun; value }) -> let src = expr value in emit (Promise { noun; src }); leave ()
      | Some Temporal_fixed_point -> emit Fixed_point; leave ()
      | Some (Temporal_mark m) -> emit (Mark m); leave ()
      | Some (Temporal_order { node = Compare (order, l, r); _ }) ->
          let left = expr l in
          let right = expr r in
          emit (Order_later { order; left; right });
          leave ()
      | Some (Temporal_order _) -> raise (Error "an ordering is a comparison")
      | Some Anchor -> emit (Anchor node.pose); leave ()
      | Some Back_edge -> finish (Back edge)
      | Some (Call_plane { plane; args; results }) -> (
          let args = List.map expr args in
          match edge with Some edge -> finish (Call { plane; args; results; edge }) | None -> raise (Error (Printf.sprintf "node #%d: a call with no edge" node.id)))
      | Some (Return values) -> let values = List.map expr values in finish (Return values)
      | Some End -> emit End; leave ()
      | Some (Branch { condition = c; then_ }) ->
          let two l r = let a = expr l in let b = expr r in (a, b) in
          let test =
            match c.node with
            | Eq (l, r) -> let a, b = two l r in Equal { a; b; negated = false }
            | Not { node = Eq (l, r); _ } -> let a, b = two l r in Equal { a; b; negated = true }
            | Compare (order, l, r) -> let a, b = two l r in Ordered { order; a; b }
            | _ -> Holds (expr c)
          in
          let yes = new_block node.id in
          let no = new_block node.id in
          finish (Branch { test; then_ = yes.id; otherwise = no.id });
          let taken, otherwise =
            match node.exits with Branch b -> (b.then_, b.otherwise) | _ -> raise (Error (Printf.sprintf "node #%d: a branch with no fall-through edge" node.id))
          in
          block := yes;
          statement (Some then_) taken;
          block := no;
          if then_.s = Back_edge then emit Leave;
          finish (Edge otherwise)
    in
    statement node.stmt (match node.exits with Always e -> Some e | _ -> None);
    registers := max !registers !next;
    first
  in
  let node_block = Array.map lower_node cfg.nodes in
  Dynarray.iter (fun b -> b.ops <- List.rev b.ops) blocks;
  { cfg; blocks = Dynarray.to_array blocks; node_block; registers = !registers }

(* ---- A readable listing, for `y3 mir`. *)

let r = Printf.sprintf "r%d"
let rs regs = String.concat ", " (List.map r regs)
let moment start = if start then "start" else "now"

let format_op o =
  let p = Printf.sprintf in
  match o with
  | Const o -> p "%s = const %s" (r o.dst) (Value.show o.value)
  | Load o -> p "%s = load #%d" (r o.dst) o.noun
  | Recorded o -> p "%s = recorded #%d" (r o.dst) o.noun
  | Anchor_read o -> p "%s = anchorRead %s #%d" (r o.dst) (if o.start then "start" else "end") o.noun
  | Moment_read o -> p "%s = momentRead %s%s #%d" (r o.dst) (if o.next then "다음 " else "") o.moment o.noun
  | Mark m -> "mark " ^ m
  | Order_later o -> p "orderLater %s %s %s" (r o.left) (Numeric.order_name o.order) (r o.right)
  | Move o -> p "%s = %s" (r o.dst) (r o.src)
  | Arith o -> p "%s = %s %s %s, %s" (r o.dst) (Numeric.arith_name o.op) o.ty (r o.a) (r o.b)
  | Now o -> p "%s = now %s" (r o.dst) (r o.src)
  | Not o -> p "%s = not %s" (r o.dst) (r o.a)
  | Eq o -> p "%s = eq %s, %s" (r o.dst) (r o.a) (r o.b)
  | Order o -> p "%s = %s %s, %s" (r o.dst) (Numeric.order_name o.order) (r o.a) (r o.b)
  | Builtin o -> p "%s = builtin %s(%s) : %s" (r o.dst) o.callee (rs o.args) (Types.format o.types.result_type)
  | Foreign o -> p "%s = foreign %s(%s)" (r o.dst) o.callee (rs o.args)
  | Construct o -> p "%s = construct %s(%s)" (r o.dst) (Option.value o.variant ~default:o.type_) (rs o.fields)
  | Field o -> p "%s = field %s.%d" (r o.dst) (r o.record) o.index
  | Check_field o -> p "checkField %s.%d" (r o.record) o.index
  | Set_field o -> p "%s = setField %s.%d ← %s" (r o.dst) (r o.record) o.index (r o.value)
  | Array o -> p "%s = array [%s]" (r o.dst) (rs o.elements)
  | Index o -> p "%s = index %s[%s]" (r o.dst) (r o.base) (r o.index)
  | Check_writable o -> "checkWritable " ^ r o.base
  | Write_position o -> p "%s = writePosition %s[%s]" (r o.dst) (r o.base) (r o.index)
  | Set_index o -> p "%s = setIndex %s[%s] ← %s" (r o.dst) (r o.base) (r o.at) (r o.value)
  | Slice_bound o -> p "%s = sliceBound %s %s" (r o.dst) (r o.base) (r o.bound)
  | Slice o -> p "%s = slice %s[%s..%s]" (r o.dst) (r o.base) (r o.from) (r o.to_)
  | Length o -> p "%s = length %s" (r o.dst) (r o.base)
  | Test o ->
      p "%s = test %s pattern%s" (r o.dst) (r o.scrutinee)
        (if o.binds = [] then "" else " binds " ^ String.concat ", " (List.map (fun (l, b) -> p "%s→%s" l (r b)) o.binds))
  | Assign o -> p "assign #%d ← %s" o.noun (r o.src)
  | Declare n -> p "declare #%d" n
  | Receive n -> p "receive #%d" n
  | Send n -> p "send #%d" n
  | Past_left o -> p "%s = pastLeft %s #%d" (r o.dst) (moment o.start) o.noun
  | Past o -> p "past %s = %s (%s)" (r o.left) (r o.right) (moment o.start)
  | Promise o -> p "promise #%d = %s" o.noun (r o.src)
  | Anchor pose -> "anchor " ^ Cfg.at pose.position
  | Fixed_point -> "fixedPoint"
  | Leave -> "leave"
  | End -> "end"

let format ?(describe = fun (_ : Cfg.node) -> "") mir =
  let p = Printf.sprintf in
  let target = function
    | Cfg.Node n -> p "b%d" mir.node_block.(n)
    | Void at -> "VOID " ^ Cfg.at at
    | Halt -> "HALT"
    | Return -> "RETURN"
    | Call c -> "call " ^ c.plane
  in
  let edge (e : Cfg.edge) = p "%s → %s" (Cfg.edge_kind_name e.kind) (target e.target) in
  let terminator = function
    | Edge e -> edge e
    | Back (Some e) -> "back " ^ edge e
    | Back None -> "back (no loop: FAULT)"
    | Call c ->
        p "call %s(%s)%s then %s" c.plane (rs c.args)
          (if c.results = [] then "" else " → " ^ String.concat ", " (List.map (p "#%d") c.results))
          (match c.edge.target with Call t -> target t.continuation | _ -> "?")
    | Return [] -> "return"
    | Return values -> "return " ^ rs values
    | Branch { test; then_; otherwise } ->
        let condition =
          match test with
          | Equal c -> p "%s %s, %s" (if c.negated then "ne" else "eq") (r c.a) (r c.b)
          | Ordered c -> p "%s %s, %s" (Numeric.order_name c.order) (r c.a) (r c.b)
          | Holds a -> r a
        in
        p "test %s ? b%d : b%d" condition then_ otherwise
    | If t -> p "if %s ? b%d : b%d" (r t.cond) t.then_ t.otherwise
    | Goto b -> p "goto b%d" b
    | Unreachable reason -> "unreachable  # " ^ reason
  in
  let block b =
    let node = mir.cfg.nodes.(b.node) in
    (if b.start then [ p "b%d  node #%d %s  %s" b.id node.id node.body (describe node); "  step" ] else [ p "b%d" b.id ])
    @ List.map (fun o -> "  " ^ format_op o) b.ops
    @ [ "  " ^ terminator b.terminator ]
  in
  String.concat "\n" (List.concat_map block (Array.to_list mir.blocks)) ^ "\n"
