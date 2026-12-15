(* The editor model's commands, views and events as JSON, in the shapes of the TypeScript API. *)

open Y3_json
open Y3_editor
open Json
module V = Syntax_json
module R = Runtime_json

let command (j : t) : Commands.t =
  let fail what = raise (Commands.Edit_error (Printf.sprintf "a malformed command: %s" what)) in
  let text k = match field k j with Some (`String s) -> s | _ -> fail k in
  let number k = match field k j with Some (`Int i) -> i | _ -> fail k in
  let sentence () = match field "sentence" j with Some (`String s) -> Some s | Some `Null | None -> None | _ -> fail "sentence" in
  match text "kind" with
  | "InsertCell" -> Insert_cell { plane = text "plane"; x = number "x"; y = number "y"; sentence = sentence () }
  | "DeleteCell" -> Delete_cell { cell = text "cell" }
  | "MakeBlank" -> Make_blank { cell = text "cell" }
  | "MakeVoid" -> Make_void { cell = text "cell" }
  | "MoveCell" -> Move_cell { cell = text "cell"; plane = text "plane"; x = number "x"; y = number "y" }
  | "SwapCells" -> Swap_cells { a = text "a"; b = text "b" }
  | "CopyCell" -> Copy_cell { cell = text "cell"; plane = text "plane"; x = number "x"; y = number "y" }
  | "EditSentence" -> Edit_sentence { cell = text "cell"; sentence = text "sentence" }
  | "InsertRow" -> Insert_row { plane = text "plane"; y = number "y" }
  | "DeleteRow" -> Delete_row { plane = text "plane"; y = number "y" }
  | "InsertColumn" -> Insert_column { plane = text "plane"; x = number "x" }
  | "DeleteColumn" -> Delete_column { plane = text "plane"; x = number "x" }
  | "InsertPlane" -> Insert_plane { document = text "document"; z = number "z"; width = number "width"; height = number "height" }
  | "DeletePlane" -> Delete_plane { plane = text "plane" }
  | "MovePlane" -> Move_plane { plane = text "plane"; z = number "z" }
  | "MoveLayer" -> Move_layer { document = text "document"; from = number "from"; to_ = number "to" }
  | "RenamePlane" -> Rename_plane { plane = text "plane"; name = text "name" }
  | "ExtractNamedPlane" -> Extract_named_plane { document = text "document"; z = number "z"; name = text "name" }
  | "InlineNamedPlane" -> Inline_named_plane { document = text "document"; z = number "z" }
  | "EditDeclaration" -> Edit_declaration { node = text "node"; text = text "text" }
  | "EditSignature" -> Edit_signature { plane = text "plane"; signature = text "signature" }
  | k -> fail k

let of_command (c : Commands.t) =
  let at plane x y = [ ("plane", str plane); ("x", int x); ("y", int y) ] in
  obj
    (("kind", str (Commands.name c))
    ::
    (match c with
    | Insert_cell c -> at c.plane c.x c.y @ [ ("sentence", opt str c.sentence) ]
    | Delete_cell { cell } | Make_blank { cell } | Make_void { cell } -> [ ("cell", str cell) ]
    | Move_cell c -> ("cell", str c.cell) :: at c.plane c.x c.y
    | Copy_cell c -> ("cell", str c.cell) :: at c.plane c.x c.y
    | Swap_cells { a; b } -> [ ("a", str a); ("b", str b) ]
    | Edit_sentence c -> [ ("cell", str c.cell); ("sentence", str c.sentence) ]
    | Insert_row { plane; y } | Delete_row { plane; y } -> [ ("plane", str plane); ("y", int y) ]
    | Insert_column { plane; x } | Delete_column { plane; x } -> [ ("plane", str plane); ("x", int x) ]
    | Insert_plane c -> [ ("document", str c.document); ("z", int c.z); ("width", int c.width); ("height", int c.height) ]
    | Delete_plane { plane } -> [ ("plane", str plane) ]
    | Move_plane c -> [ ("plane", str c.plane); ("z", int c.z) ]
    | Move_layer c -> [ ("document", str c.document); ("from", int c.from); ("to", int c.to_) ]
    | Rename_plane c -> [ ("plane", str c.plane); ("name", str c.name) ]
    | Extract_named_plane c -> [ ("document", str c.document); ("z", int c.z); ("name", str c.name) ]
    | Inline_named_plane c -> [ ("document", str c.document); ("z", int c.z) ]
    | Edit_declaration c -> [ ("node", str c.node); ("text", str c.text) ]
    | Edit_signature c -> [ ("plane", str c.plane); ("signature", str c.signature) ]))

let diagnostic (d : Model.diagnostic) =
  obj
    ([ ("code", str d.code); ("severity", V.severity d.severity); ("message", str d.message); ("revision", str d.revision); ("document", str d.document); ("span", V.span d.span) ]
    @ some "path" str d.path @ some "cell" str d.cell @ some "plane" str d.plane @ some "node" str d.node)

let hir_node (n : Model.hir_node) =
  let kind, item = match n.item with Stmt s -> (Y3_semantics.Hir.stmt_name s, Semantics_json.stmt s) | Expr e -> (Y3_semantics.Hir.expr_name e, Semantics_json.expr e) in
  obj [ ("id", str n.id); ("cell", str n.cell); ("parent", opt str n.parent); ("kind", str kind); ("item", item) ]

let instruction (i : Model.instruction) = obj [ ("id", str i.iid); ("op", str i.op); ("cell", str i.ids.cell); ("node", opt str i.ids.node); ("ids", V.ids i.ids) ]

let location (l : Services.location) =
  obj ([ ("document", str l.document); ("span", opt V.span l.span) ] @ some "cell" str l.cell @ some "node" str l.node @ some "plane" str l.plane)

let symbol (s : Services.symbol) =
  let kind k rest = obj (("kind", str k) :: rest) in
  match s with
  | Noun n -> kind "noun" [ ("document", str n.document); ("body", str n.body); ("noun", int n.noun); ("name", str n.name) ]
  | Local l -> kind "local" [ ("document", str l.document); ("cell", str l.cell); ("name", str l.name) ]
  | Named_plane p -> kind "plane" [ ("plane", str p.plane); ("name", str p.name) ]
  | Type t -> kind "type" [ ("document", str t.document); ("name", str t.name) ]
  | Variant v -> kind "variant" [ ("document", str v.document); ("type", str v.type_); ("name", str v.name) ]
  | Field f -> kind "field" [ ("document", str f.document); ("type", str f.type_); ("name", str f.name) ]
  | Module m -> kind "module" [ ("document", str m.document); ("alias", str m.alias) ]
  | Builtin b -> kind "builtin" [ ("id", str b.id); ("name", str b.name) ]

let completion (c : Services.completion) = obj [ ("label", str c.label); ("kind", str c.kind); ("detail", str c.detail) ]
let token (t : Services.token) = obj [ ("line", int t.line); ("column", int t.column); ("length", int t.length); ("type", str t.type_) ]

let element (e, span) =
  let kind k rest = obj ((("kind", str k) :: rest) @ [ ("span", V.span span) ]) in
  match (e : Model.element) with
  | Cell c -> kind "cell" [ ("cell", str c) ]
  | Plane p -> kind "plane" [ ("plane", str p) ]
  | Reference r -> kind "reference" [ ("floor", int r.floor); ("plane", opt str r.plane) ]
  | Declaration n -> kind "declaration" [ ("node", str n) ]
  | Comment -> kind "comment" []
  | Manifest -> kind "manifest" []

let event revision (e : Events.t) =
  let strs = list str in
  let kind, type_, rest =
    match e.what with
    | Enter_cell o -> ("spatial", "EnterCell", [ ("orientation", Space_json.orientation o) ])
    | Leave_cell next -> ("spatial", "LeaveCell", [ ("next", R.pose next) ])
    | Moved (m, next) -> ("spatial", (match m with Move -> "Move" | Turn -> "Turn" | Face -> "Face" | Floor_transition -> "FloorTransition" | Jump -> "Jump"), [ ("next", R.pose next) ])
    | Define d -> ("value", "Define", [ ("noun", str d.noun); ("symbol", str d.symbol) ])
    | Assign a -> ("value", "Assign", [ ("noun", str a.noun); ("value", str a.value); ("symbolic", bool a.symbolic) ])
    | Read r -> ("value", "Read", [ ("noun", str r.noun); ("version", int r.version) ])
    | Resolve r -> ("value", "Resolve", [ ("symbol", str r.symbol); ("value", str r.value) ])
    | Call c -> ("call", "Call", [ ("callee", str c.callee); ("values", strs c.values) ])
    | Return c -> ("call", "Return", [ ("callee", str c.callee); ("values", strs c.values) ])
    | Constraint c -> ("temporal", "Constraint", [ ("equation", str c.equation); ("source", str c.source) ])
    | Promise p -> ("temporal", "Promise", [ ("noun", str p.noun); ("term", str p.term); ("due", str p.due) ])
    | Receive r -> ("temporal", "Receive", [ ("noun", str r.noun); ("symbol", str r.symbol) ])
    | Send s -> ("temporal", "Send", [ ("sent", str s.sent); ("openedAt", int s.opened_at) ])
    | Retro_resolve r -> ("temporal", "RetroResolve", [ ("symbol", str r.symbol); ("value", str r.value); ("fills", list int r.fills) ])
    | Self_caused s -> ("temporal", "SelfCaused", [ ("symbol", str s.symbol); ("value", str s.value); ("loop", str s.loop) ])
    | Paradox reason -> ("temporal", "Paradox", [ ("reason", str reason) ])
    | Unresolved symbols -> ("temporal", "Unresolved", [ ("symbols", strs symbols) ])
    | Io i ->
        let type_ =
          match i.kind with
          | Stdout -> "Stdout" | Stdin -> "Stdin" | File_read -> "FileRead" | File_write -> "FileWrite" | Clock -> "Clock" | Foreign_call -> "ForeignCall" | Other_effect -> "Effect"
        in
        ("io", type_, [ ("source", str i.source); ("resource", opt str i.resource); ("args", strs i.args); ("value", str i.value) ])
    | Ended e -> ("diagnostic", "", [ ("status", str e.status); ("message", opt str e.message) ])
  in
  obj
    ([ ("revision", str revision); ("step", int e.step); ("frame", opt str e.frame); ("at", R.coordinate e.at); ("ids", opt V.ids e.ids); ("kind", str kind) ]
    @ (if type_ = "" then [] else [ ("type", str type_) ])
    @ rest)
