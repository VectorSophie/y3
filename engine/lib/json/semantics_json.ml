(* Types, values, HIR and compiled programs, as the TypeScript engine's objects. *)

open Y3_syntax
open Y3_semantics
open Json

let kind k rest = obj (("kind", str k) :: rest)
let map f pairs = obj [ ("$map", `List (List.map (fun (k, v) -> `List [ str k; f v ]) pairs)) ]

let rec type_ = function
  | Types.Prim n -> kind "prim" [ ("name", str n) ]
  | Var id -> kind "var" [ ("id", int id) ]
  | Named (n, args) -> kind "named" [ ("name", str n); ("args", list type_ args) ]
  | Param n -> kind "param" [ ("name", str n) ]
  | Array (e, n) -> kind "array" [ ("element", type_ e); ("length", int n) ]
  | Slice e -> kind "slice" [ ("element", type_ e) ]

let type_def = function
  | Types.Sum d ->
      kind "sum" [ ("name", str d.name); ("params", list str d.params); ("variants", list (fun (v : Types.variant) -> obj [ ("name", str v.vname); ("fields", list type_ v.vfields) ]) d.variants) ]
  | Product d -> kind "product" [ ("name", str d.name); ("params", list str d.params); ("fields", list (fun (f : Types.field) -> obj [ ("name", str f.fname); ("type", type_ f.ftype) ]) d.fields) ]
  | Opaque d -> kind "opaque" [ ("name", str d.name); ("params", list str d.params) ]

let rec value = function
  | Value.Int z -> kind "int" [ ("value", bigint z) ]
  | Float (f, w) -> kind "float" [ ("value", number f); ("width", int w) ]
  | Rune r -> kind "rune" [ ("value", int r) ]
  | Text s -> kind "text" [ ("value", str s) ]
  | Bool b -> kind "bool" [ ("value", bool b) ]
  | Unit -> kind "unit" []
  | Data d -> kind "data" [ ("type", str d.type_); ("variant", opt str d.variant); ("fields", list value d.fields) ]
  | Array a -> kind "array" [ ("elements", list value (Array.to_list a)) ]
  | Slice s -> kind "slice" [ ("storage", list value (Array.to_list s.storage)); ("start", int s.start); ("length", int s.length) ]
  | List l -> kind "list" [ ("elements", list value l) ]
  | Map m -> kind "map" [ ("entries", map (fun (k, v) -> `List [ value k; value v ]) m) ]
  | Set s -> kind "set" [ ("entries", map value s) ]
  | Resource r -> kind "resource" [ ("resource", str (Value.resource_name r.resource)); ("id", int r.id) ]

let provenance (p : Hir.provenance) =
  let x, y, z = p.cell in
  obj
    ([ ("span", Syntax_json.span p.span); ("plane", obj [ ("slot", int p.slot); ("name", opt str p.plane_name) ]); ("cell", obj [ ("x", int x); ("y", int y); ("z", int z) ]); ("source", str p.source) ]
    @ some "ids" Syntax_json.ids p.ids)

let rec pattern = function
  | Hir.Wildcard -> kind "wildcard" []
  | Bind l -> kind "bind" [ ("local", str l) ]
  | Literal v -> kind "literal" [ ("value", value v) ]
  | Variant v -> kind "variant" [ ("type", str v.type_); ("variant", str v.variant); ("fields", list pattern v.fields) ]
  | Record r -> kind "record" [ ("type", str r.type_); ("fields", list pattern r.fields) ]

let order = function Numeric.Lt -> "lt" | Le -> "le" | Gt -> "gt" | Ge -> "ge"

let rec expr (e : Hir.expr) =
  let node n rest = obj ([ ("type", type_ e.ty); ("at", provenance e.at); ("node", str n) ] @ rest) in
  let two l r = [ ("left", expr l); ("right", expr r) ] in
  match e.node with
  | Literal { value = v; declared } -> node "Literal" (("value", value v) :: some "declared" str declared)
  | Load_noun n -> node "LoadNoun" [ ("noun", int n) ]
  | Load_local l -> node "LoadLocal" [ ("local", str l) ]
  | Arith (op, l, r) -> node (Hir.arith_node op) (two l r)
  | Compare (op, l, r) -> node "Compare" (("op", str (order op)) :: two l r)
  | Eq (l, r) -> node "Eq" (two l r)
  | Not o -> node "Not" [ ("operand", expr o) ]
  | Call c -> node "Call" [ ("callee", str c.callee); ("args", list expr c.args) ]
  | Foreign_call c -> node "ForeignCall" [ ("foreign", str c.foreign); ("args", list expr c.args) ]
  | Anchor_read a -> node "TemporalAnchorRead" [ ("noun", int a.noun); ("moment", str (if a.start then "start" else "end")) ]
  | Moment_read m -> node "TemporalMomentRead" [ ("noun", int m.noun); ("moment", str m.moment); ("next", bool m.next) ]
  | Construct c -> node "Construct" [ ("typeName", str c.type_name); ("variant", opt str c.variant); ("args", list expr c.args) ]
  | Field f -> node "Field" [ ("record", expr f.record); ("field", str f.field); ("index", int f.index) ]
  | Match m -> node "Match" [ ("scrutinee", expr m.scrutinee); ("arms", list (fun (p, b) -> obj [ ("pattern", pattern p); ("body", expr b) ]) m.arms) ]
  | Set_field f -> node "SetField" [ ("record", expr f.record); ("field", str f.field); ("index", int f.index); ("value", expr f.value) ]
  | Array_literal es -> node "ArrayLiteral" [ ("elements", list expr es) ]
  | Index i -> node "Index" [ ("base", expr i.base); ("index", expr i.index) ]
  | Set_index i -> node "SetIndex" [ ("base", expr i.base); ("index", expr i.index); ("value", expr i.value) ]
  | Slice s -> node "Slice" [ ("base", expr s.base); ("from", expr s.from); ("to", expr s.to_) ]
  | Length b -> node "Length" [ ("base", expr b) ]

let rec stmt (s : Hir.stmt) =
  let node n rest = obj ([ ("at", provenance s.at); ("node", str n) ] @ rest) in
  match s.s with
  | Store_noun x -> node "StoreNoun" [ ("noun", int x.noun); ("value", expr x.value) ]
  | Eval e -> node "Eval" [ ("expr", expr e) ]
  | Branch b -> node "Branch" [ ("condition", expr b.condition); ("then", stmt b.then_) ]
  | Move r -> node "Move" [ ("relative", str (Direction.relative_name r)) ]
  | Turn t -> node "Turn" [ ("turn", opt (fun x -> str (Direction.turn_name x)) t.turn); ("compass", opt (fun x -> str (Direction.compass_name x)) t.compass) ]
  | Floor_move d -> node "FloorMove" [ ("delta", int d) ]
  | Anchor -> node "Anchor" []
  | Back_edge -> node "BackEdge" []
  | End -> node "End" []
  | Temporal_declare n -> node "TemporalDeclare" [ ("noun", int n) ]
  | Temporal_assert a -> node "TemporalAssert" [ ("noun", int a.noun); ("moment", str (if a.start then "start" else "now")); ("value", expr a.value) ]
  | Temporal_promise p -> node "TemporalPromise" [ ("noun", int p.noun); ("value", expr p.value) ]
  | Temporal_receive n -> node "TemporalReceive" [ ("noun", int n) ]
  | Temporal_send n -> node "TemporalSend" [ ("noun", int n) ]
  | Temporal_fixed_point -> node "TemporalFixedPoint" []
  | Temporal_mark m -> node "TemporalMark" [ ("moment", str m) ]
  | Temporal_order o -> node "TemporalOrder" [ ("order", expr o) ]
  | Call_plane c -> node "CallPlane" [ ("plane", str c.plane); ("args", list expr c.args); ("results", list int c.results) ]
  | Return vs -> node "Return" [ ("values", list expr vs) ]

let noun (n : Hir.noun) = obj [ ("id", int n.id); ("name", str n.name); ("type", type_ n.ty) ]

let ffi_param = function
  | Ffi.Scalar t -> kind "scalar" [ ("type", str t) ]
  | Text -> kind "text" []
  | Bytes n -> kind "bytes" [ ("length", opt int n) ]
  | Handle -> kind "handle" []
  | Out n -> kind "out" [ ("length", int n) ]

let ffi_result = function
  | Ffi.Unit_result -> kind "unit" []
  | Scalar_result t -> kind "scalar" [ ("type", str t) ]
  | Handle_result -> kind "handle" []
  | Out_result n -> kind "out" [ ("length", int n) ]

let decl (d : Ffi.decl) =
  obj
    [ ("id", str d.id); ("library", str d.library); ("name", str d.name); ("symbol", str d.symbol); ("params", list ffi_param d.params); ("result", ffi_result d.result);
      ("pure", bool d.pure); ("frees", bool d.frees) ]

let library (l : Ffi.library) = obj [ ("alias", str l.alias); ("path", str l.path); ("sha256", str l.sha256) ]
let body (b : Program.body) = [ ("space", Space_json.space b.space); ("cells", map stmt b.cells); ("nouns", list noun b.nouns) ]

let procedure (p : Program.procedure) =
  obj
    (body p.body
    @ [ ("paramNouns", list int p.body.param_nouns); ("id", str p.id); ("name", str p.name); ("module", str p.module_);
        ("params", list (fun (n, name, t) -> obj [ ("noun", int n); ("name", str name); ("type", type_ t) ]) p.params); ("results", list type_ p.results) ])

let program (p : Program.t) =
  obj (body p.main @ [ ("procedures", map procedure p.procedures); ("types", list type_def p.types); ("foreign", map decl p.foreign); ("libraries", map library p.libraries) ])

let compiled (p, diagnostics) = obj [ ("program", opt program p); ("diagnostics", list Syntax_json.diagnostic diagnostics) ]

(* A module's documentation, as `y3 doc --json` prints it. *)
let documentation (m : Documentation.t) =
  let pair first second (a, b) = obj [ (first, str a); (second, str b) ] in
  let type_ (t : Documentation.type_) =
    let kind, fields, variants = match t.shape with Record fields -> ("record", fields, []) | Sum variants -> ("sum", [], variants) | Unparsed -> ("unparsed", [], []) in
    obj
      [ ("name", str t.tname); ("params", list str t.tparams); ("kind", str kind); ("fields", list (pair "name" "type") fields);
        ("variants", list (fun (name, fields) -> obj [ ("name", str name); ("fields", list str fields) ]) variants); ("doc", str t.tdoc); ("source", str t.source) ]
  in
  let callable (c : Documentation.callable) =
    obj [ ("name", str c.cname); ("signature", str c.signature); ("params", list (pair "name" "type") c.params); ("results", list str c.results); ("doc", str c.cdoc) ]
  in
  obj
    [ ("module", str m.module_); ("imports", list (pair "alias" "from") m.imports); ("types", list type_ m.types); ("callables", list callable m.callables);
      ("foreign", list (fun (name, source, doc) -> obj [ ("name", str name); ("source", str source); ("doc", str doc) ]) m.foreign); ("planes", list (pair "name" "doc") m.planes); ("volume", int m.floors) ]
