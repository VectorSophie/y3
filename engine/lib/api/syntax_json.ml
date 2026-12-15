(** The syntax tree and diagnostics as JSON, in the shapes of the TypeScript AST. *)

open Y3_syntax
open Json
module A = Ast
module S = Sentence_ast

let position (p : A.position) = obj [ ("line", int p.line); ("column", int p.column) ]
let span (s : A.span) = obj [ ("start", position s.start); ("end", position s.end_) ]
let comment (c : A.comment) = obj [ ("text", str c.text); ("span", span c.span) ]

let ids (i : Ids.cell) =
  obj [ ("document", str i.document); ("module", str i.module_); ("plane", str i.plane); ("cell", str i.cell); ("node", opt str i.node) ]

let cell (c : A.cell) = obj ([ ("text", opt str c.text); ("span", span c.span) ] @ some "ids" ids c.ids)
let row (r : A.row) = obj [ ("cells", list cell r.cells); ("span", span r.span) ]

let inline_plane (p : A.inline_plane) =
  obj
    ([ ("kind", str "inline"); ("rows", list row p.rows); ("span", span p.span) ]
    @ (if p.notation = A.Verse then [ ("notation", str "verse") ] else [])
    @ some "label" str p.label
    @ if p.breaks = [] then [] else [ ("breaks", list int p.breaks) ])

let plane = function
  | A.Inline p -> inline_plane p
  | A.Ref r -> obj ([ ("kind", str "ref"); ("name", str r.name); ("span", span r.span) ] @ if r.ref_notation = A.Verse then [ ("notation", str "verse") ] else [])

let slot (s : A.plane_slot) = obj [ ("plane", plane s.plane); ("comments", list comment s.comments) ]

let definition (d : A.definition) =
  obj [ ("name", str d.name); ("signature", opt str d.signature); ("plane", inline_plane d.plane); ("comments", list comment d.comments); ("span", span d.span) ]

let declaration (d : A.declaration) =
  obj [ ("name", str d.name); ("text", str d.text); ("comments", list comment d.comments); ("span", span d.span) ]

let appendix (a : A.appendix) =
  obj [ ("comments", list comment a.comments); ("declarations", list declaration a.declarations); ("definitions", list definition a.definitions); ("span", span a.span) ]

let document (d : A.document) =
  obj
    [ ("frontMatter", opt (fun (f : A.front_matter) -> obj [ ("text", str f.text); ("span", span f.span) ]) d.front_matter);
      ("volume", list slot d.volume); ("appendix", opt appendix d.appendix); ("trailingComments", list comment d.trailing_comments) ]

let severity s = str (Diagnostic.severity_name s)

let diagnostic (d : Diagnostic.t) =
  obj (some "path" str d.path @ [ ("code", str d.code); ("severity", severity d.severity); ("message", str d.message); ("span", span d.span) ])

let parse_result = function
  | Ok ast -> obj [ ("ok", bool true); ("ast", document ast); ("diagnostics", `List []) ]
  | Error d -> obj [ ("ok", bool false); ("ast", null); ("diagnostics", list diagnostic [ d ]) ]

let kind k rest = obj (("kind", str k) :: rest)
let suffix = some "suffix" (fun n -> str (Numeric_name.to_string n))

let rec expr = function
  | S.Int (v, s) -> kind "int" ([ ("value", bigint v) ] @ suffix s)
  | S.Float (v, s) -> kind "float" ([ ("value", number v) ] @ suffix s)
  | S.Rune r -> kind "rune" [ ("value", int r) ]
  | S.Text t -> kind "text" [ ("value", str t) ]
  | S.Bool b -> kind "bool" [ ("value", bool b) ]
  | S.Noun n -> kind "noun" [ ("name", str n) ]
  | S.Anchored (a, n) -> kind "anchored" [ ("anchor", str (S.anchor_word a)); ("name", str n) ]
  | S.Moment { moment; next; name } -> kind "moment" [ ("moment", str moment); ("next", bool next); ("name", str name) ]
  | S.Field (t, n) -> kind "field" [ ("target", expr t); ("name", str n) ]
  | S.Index (t, i) -> kind "index" [ ("target", expr t); ("index", expr i) ]
  | S.Arith (op, l, r) -> kind "arith" [ ("op", str (S.spoken_word op)); ("left", expr l); ("right", expr r) ]

let step = function S.Step_field n -> kind "field" [ ("name", str n) ] | S.Step_index i -> kind "index" [ ("index", expr i) ]
let place (p : S.place) = obj [ ("noun", str p.noun); ("steps", list step p.steps) ]
let lint (l : S.lint) = obj [ ("code", str l.code); ("severity", severity l.severity); ("message", str l.message) ]

let call (c : S.call) =
  kind "call"
    [ ("readings", list (fun (r : S.call_reading) -> obj [ ("targets", list str r.targets); ("callee", list str r.callee); ("lint", list lint r.lint) ]) c.readings);
      ("args", list expr c.args); ("fields", opt (list str) c.fields) ]

let rec pattern = function
  | S.Wildcard -> kind "wildcard" []
  | S.Literal v -> kind "literal" [ ("value", expr v) ]
  | S.Name (path, args) -> kind "name" [ ("path", list str path); ("args", opt (list pattern) args) ]

let match_ (m : S.match_) =
  kind "match" [ ("scrutinee", expr m.scrutinee); ("arms", list (fun (a : S.arm) -> obj [ ("pattern", pattern a.pattern); ("body", expr a.body) ]) m.arms) ]

let amount k p e = kind k [ ("place", place p); ("amount", expr e) ]

let act = function
  | S.Assign (p, v) -> kind "assign" [ ("place", place p); ("value", expr v) ]
  | S.Call c -> kind "call" [ ("call", call c) ]
  | S.Match (t, m) -> kind "match" [ ("target", str t); ("match", match_ m) ]
  | S.Return vs -> kind "return" [ ("values", list expr vs) ]
  | S.Declare n -> kind "declare" [ ("noun", str n) ]
  | S.Add (p, e) -> amount "add" p e
  | S.Subtract (p, e) -> amount "subtract" p e
  | S.Multiply (p, e) -> amount "multiply" p e
  | S.Divide (p, e) -> amount "divide" p e
  | S.Say v -> kind "say" [ ("value", expr v) ]
  | S.Receive n -> kind "receive" [ ("noun", str n) ]
  | S.Send n -> kind "send" [ ("noun", str n) ]
  | S.Turn t -> kind "turn" [ ("turn", str (Direction.turn_name t)) ]
  | S.Face c -> kind "face" [ ("compass", str (Direction.compass_name c)) ]
  | S.Step r -> kind "step" [ ("relative", str (Direction.relative_name r)) ]
  | S.Floor d -> kind "floor" [ ("delta", int d) ]
  | S.Anchor -> kind "anchor" []
  | S.Mark m -> kind "mark" [ ("moment", str m) ]
  | S.Back -> kind "back" []
  | S.End -> kind "end" []

let anchor = opt (fun a -> str (S.anchor_word a))

let relation = function
  | S.Assert { noun; anchor = a; value } -> kind "assert" [ ("noun", str noun); ("anchor", anchor a); ("value", expr value) ]
  | S.Promise { noun; anchor = a; value } -> kind "promise" [ ("noun", str noun); ("anchor", anchor a); ("value", expr value) ]
  | S.Fixed -> kind "fixed" []
  | S.Order { noun; anchor = a; op; value } -> kind "order" [ ("noun", str noun); ("anchor", anchor a); ("op", str (S.order_name op)); ("value", expr value) ]

let condition (c : S.condition) =
  obj ([ ("left", expr c.left); ("right", expr c.right); ("negated", bool c.negated) ] @ some "order" (fun o -> str (S.order_name o)) c.order)

let sentence = function
  | S.Act a -> act a
  | S.Relation r -> relation r
  | S.When (c, a) -> kind "when" [ ("condition", condition c); ("then", act a) ]

let sentence_result (r : Sentence_parser.result) = obj [ ("sentence", opt sentence r.sentence); ("issues", list lint r.issues) ]

module D = Declarations

let rec type_ast = function
  | D.Name (path, args) -> kind "name" [ ("path", list str path); ("args", list type_ast args) ]
  | D.Array (e, n) -> kind "array" [ ("element", type_ast e); ("length", int n) ]
  | D.Slice e -> kind "slice" [ ("element", type_ast e) ]

let param (p : D.param) = obj [ ("name", str p.name); ("type", type_ast p.type_) ]
let signature (s : D.signature) = obj [ ("params", list param s.params); ("results", list type_ast s.results) ]

let type_declaration (d : D.type_declaration) =
  obj
    [ ("name", str d.name); ("params", list str d.params);
      ("body",
        match d.body with
        | D.Record fields -> kind "record" [ ("fields", list param fields) ]
        | D.Sum vs -> kind "sum" [ ("variants", list (fun (v : D.variant) -> obj [ ("name", str v.variant); ("fields", list type_ast v.fields) ]) vs) ]) ]

let foreign_declaration (f : D.foreign_declaration) =
  obj
    [ ("library", str f.library); ("name", str f.fname);
      ("params", list (fun (p : D.foreign_param) -> obj [ ("name", str p.pname); ("out", bool p.out); ("type", type_ast p.ptype) ]) f.fparams);
      ("result", opt type_ast f.result); ("symbol", str f.symbol); ("pure", bool f.pure); ("frees", bool f.frees) ]

(* A parse that may refuse: {ok, value} or {ok: false, message}. *)
let attempt encode parse text =
  match parse text with
  | v -> obj [ ("ok", bool true); ("value", encode v) ]
  | exception D.Declaration_error m -> obj [ ("ok", bool false); ("message", str m) ]
