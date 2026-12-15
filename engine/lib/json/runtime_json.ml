(* Program runs (results, traces, effects, the temporal graph), as the TypeScript engine's objects. *)

open Y3_syntax
open Y3_runtime
open Json
module C = Core
module M = Machine
module V = Semantics_json

let coordinate (x, y, z) = obj [ ("x", int x); ("y", int y); ("z", int z) ]
let pose (p : M.pose) = obj [ ("position", coordinate p.position); ("orientation", Space_json.orientation p.orientation) ]
let op name rest = obj (("op", str name) :: rest)

let instruction = function
  | M.Nop -> op "nop" []
  | Turn t -> op "turn" [ ("turn", str (Direction.turn_name t)) ]
  | Face c -> op "face" [ ("compass", str (Direction.compass_name c)) ]
  | Step r -> op "step" [ ("relative", str (Direction.relative_name r)) ]
  | Floor d -> op "floor" [ ("delta", int d) ]
  | Jump p -> op "jump" [ ("to", pose p) ]
  | Call c -> op "call" [ ("space", Space_json.space c.space); ("to", pose c.to_); ("label", str c.label) ]
  | Return r -> op "return" [ ("space", Space_json.space r.space); ("to", pose r.to_); ("label", opt str r.label) ]
  | End -> op "end" []

let kind k rest = obj (("kind", str k) :: rest)
let strs = list str

let effect_ = function
  | C.Set (name, v) -> kind "set" [ ("name", str name); ("value", V.value v) ]
  | Say line -> kind "say" [ ("line", str line) ]
  | Test t -> kind "test" [ ("left", V.value t.left); ("right", V.value t.right); ("negated", bool t.negated); ("holds", bool t.holds) ]
  | Condition holds -> kind "condition" [ ("holds", bool holds) ]
  | Order o -> kind "order" [ ("op", str (V.order o.op)); ("left", V.value o.left); ("right", V.value o.right); ("holds", bool o.holds) ]
  | Anchor (at, iteration) -> kind "anchor" [ ("at", coordinate at); ("iteration", int iteration) ]
  | Back to_ -> kind "back" [ ("to", coordinate to_) ]
  | Leave a -> kind "leave" [ ("anchor", coordinate a) ]
  | End -> kind "end" []
  | Write text -> kind "write" [ ("text", str text) ]
  | Effect e -> kind "effect" [ ("source", str e.source); ("value", str e.value) ]
  | Call c -> kind "call" [ ("frame", str c.frame); ("args", strs c.args) ]
  | Return r -> kind "return" [ ("frame", str r.frame); ("values", strs r.values) ]
  | Declare d -> kind "declare" [ ("name", str d.name); ("symbol", str d.symbol) ]
  | Bind b -> kind "bind" [ ("name", str b.name); ("term", str b.term) ]
  | Hold term -> kind "hold" [ ("term", str term) ]
  | Open o -> kind "open" [ ("slot", str o.slot); ("name", str o.name); ("symbol", str o.symbol) ]
  | Close c -> kind "close" [ ("slot", str c.slot); ("sent", str c.sent); ("openedAt", int c.opened_at); ("selfLoop", bool c.self_loop) ]
  | Unanswered u -> kind "unanswered" [ ("slot", str u.slot); ("symbol", str u.symbol) ]
  | Endread e -> kind "endread" [ ("name", str e.name); ("symbol", str e.symbol); ("due", str e.due) ]
  | Fixed due -> kind "fixed" [ ("due", str due) ]
  | Constrain c -> kind "constrain" [ ("equation", str c.equation); ("source", str c.source) ]
  | Promise p -> kind "promise" [ ("name", str p.name); ("term", str p.term); ("due", str p.due) ]
  | Resolve r -> kind "resolve" [ ("symbol", str r.symbol); ("value", V.value r.value); ("born", int r.born); ("fills", list int r.fills); ("selfLoop", opt str r.self_loop) ]
  | Flush f -> kind "flush" [ ("line", str f.line); ("heldSince", int f.held_since) ]
  | Contradiction reason -> kind "contradiction" [ ("reason", str reason) ]
  | Unresolved symbols -> kind "unresolved" [ ("symbols", strs symbols) ]
  | Ambiguous symbols -> kind "ambiguous" [ ("symbols", strs symbols) ]
  | Mark m -> kind "mark" [ ("name", str m.name); ("answers", int m.answers) ]
  | Claim c -> kind "claim" [ ("claim", str c) ]
  | Unchecked c -> kind "unchecked" [ ("claim", str c) ]

let status = function C.Paradox -> "PARADOX" | Unresolved_status -> "UNRESOLVED" | Ambiguous_status -> "AMBIGUOUS"

let outcome (o, frame) =
  let fields =
    match o with
    | C.Machine (Halt h) -> [ ("status", str "HALT"); ("steps", int h.steps); ("at", coordinate h.at) ]
    | Machine (Void v) -> [ ("status", str "VOID"); ("steps", int v.steps); ("at", coordinate v.at); ("from", opt coordinate v.from) ]
    | Machine (Step_limit s) -> [ ("status", str "STEP_LIMIT"); ("steps", int s.steps); ("pose", pose s.pose) ]
    | Machine (Fault f) -> [ ("status", str "FAULT"); ("steps", int f.steps); ("at", coordinate f.at); ("message", str f.message) ]
    | Temporal t -> [ ("status", str (status t.status)); ("steps", int t.steps); ("at", coordinate t.at); ("message", str t.message) ]
  in
  obj (fields @ some "frame" str frame)

let event (e : C.event) =
  obj
    [ ("step", int e.step); ("at", coordinate e.at); ("frame", opt str e.frame); ("source", str e.source); ("kind", str e.kind); ("resource", opt str e.resource);
      ("args", strs e.args); ("value", str e.value); ("payload", e.payload) ]

let trace_entry (t : C.trace_entry) =
  obj
    ([ ("step", int t.entry.step); ("at", coordinate t.entry.at); ("orientation", Space_json.orientation t.entry.orientation); ("cell", opt str t.entry.cell);
       ("instruction", instruction t.entry.instruction); ("next", pose t.entry.next); ("effects", list effect_ t.effects); ("frame", opt str t.tframe) ]
    @ some "ids" Syntax_json.ids t.ids)

let symbol (s : C.symbol_summary) =
  obj
    [ ("label", str s.slabel); ("noun", str s.snoun); ("born", int s.sborn); ("state", str s.state); ("value", opt str s.svalue); ("resolvedAt", opt int s.resolved_at);
      ("loop", opt str s.loop); ("mark", opt str s.mark) ]

let version (v : C.version_summary) =
  obj (some "frame" str v.vframe @ [ ("noun", str v.vnoun); ("index", int v.vindex); ("definedAt", int v.vdefined_at); ("value", str (Lazy.force v.vvalue)); ("uses", list int v.vuses) ])

let graph (g : Y3_temporal.Graph.t) =
  let edge = function
    | Y3_temporal.Graph.Mentions m -> kind "mentions" [ ("constraint", int m.constraint_); ("symbol", str m.symbol) ]
    | Resolves r -> kind "resolves" [ ("constraint", int r.constraint_); ("symbol", str r.symbol); ("value", str r.value) ]
    | Fills f -> kind "fills" [ ("symbol", str f.symbol); ("step", int f.step) ]
    | Closes c -> kind "closes" [ ("symbol", str c.symbol); ("via", str c.via) ]
  in
  obj
    [ ("symbols", list (fun (s : Y3_temporal.Graph.symbol) -> obj [ ("label", str s.label); ("origin", str s.origin); ("noun", str s.noun); ("born", int s.born); ("frame", opt str s.frame) ]) (List.rev g.symbols));
      ("constraints", list (fun (c : Y3_temporal.Graph.constraint_) -> obj [ ("id", int c.id); ("step", int c.step); ("source", str c.source); ("equation", str c.equation); ("holds", bool c.holds) ]) (List.rev g.constraints));
      ("edges", list edge (List.rev g.edges)) ]

let result (r : C.result) =
  obj
    [ ("outcome", outcome r.outcome); ("output", strs r.output); ("events", list event r.events); ("values", V.map V.value r.values); ("symbols", list symbol r.symbols);
      ("versions", list version r.versions); ("trace", list trace_entry r.trace); ("temporal", graph r.temporal) ]
