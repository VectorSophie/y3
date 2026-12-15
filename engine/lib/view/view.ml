(* What a program looks like, as facts and formulas: its planes and cells, each cell's
   mathematics, what each execution did, the relations through time, and the systems the
   solver kept. Nothing here is invented for display: planes come from the documents, the
   path from the trace, and temporal threads from the effects and the graph the runtime
   recorded. Where anything stands in a drawing is a host's business. *)

open Y3_syntax
open Y3_semantics
module N = Notation
module C = Y3_runtime.Core
module G = Y3_temporal.Graph

let p = Printf.sprintf

type plane_kind = Floor | Callable_plane

type cell = {
  text : string option;  (** None: blank *)
  span : Ast.span option;  (** where the main document writes it; None for an imported module's, which is read-only here *)
  math : N.t option;
  ids : Ids.cell option;  (** when an editor model built the document *)
}

type plane = {
  key : string;  (** "z0", "z1", or "f:누적" for a callable plane *)
  kind : plane_kind;
  module_ : string;  (** the module that holds it *)
  title : string;  (** the label, the placed name, or "0층" *)
  signature : string option;
  z : int;  (** the floor; 0 for a callable plane, which is a space of its own *)
  width : int;
  height : int;
  cells : cell array array;
  verse : bool;  (** as written: a sentence a line, or bracketed cells *)
  stanzas : int list;  (** rows that begin after a blank line in the source; always 0 *)
  mutable anchors : (int * int * int) list;  (** loop starts that ran: x, y, how many iterations they began *)
}

type jump = Call | Return | Back | Change_floor

type step = {
  step : int;
  plane : string;
  x : int;
  y : int;
  frame : string option;
  depth : int;  (** of calls: 0 in the main volume *)
  jump : jump option;  (** how the pointer arrived, if not by a plain step *)
  sentence : string option;
  effects : string list;
  math : string list;
  mutable open_until : int option option;
      (** Some: it made a value only a later step could determine, and the step that did, or
          None if none ever did *)
}

(* A temporal relation between two moments of the run. *)
type thread_kind =
  | Self  (** a cycle closed on its own symbols with no external cause: the runtime's verdict *)
  | Retro  (** a later step determined an earlier value *)
  | Mutual  (** one constraint settled several earlier values at once *)
  | Paradox  (** a constraint that could not hold *)

type thread = { kind : thread_kind; from : int  (** the later step, where it was stated or closed *); to_ : int; label : string; settled : bool; group : int  (** threads one constraint settled share it *) }

type t = {
  modules : string list;  (** the main module first *)
  planes : plane list;
  steps : step array;
  threads : thread list;
  held : (int * int) list;  (** step an output was spoken → step it became known *)
  systems : (string * int list) list;  (** each system, with the steps that stated it *)
  result : C.result option;
  diagnostics : Diagnostic.t list;
}

let blank_run modules planes diagnostics = { modules; planes; steps = [||]; threads = []; held = []; systems = []; result = None; diagnostics }

(* ---- Planes. *)

let written_cells (plane : Ast.inline_plane) = Array.of_list (List.map (fun (r : Ast.row) -> Array.of_list (List.map (fun (c : Ast.cell) -> { text = c.text; span = Some c.span; math = None; ids = c.ids }) r.cells)) plane.rows)
let built_cells (plane : Y3_space.Volume.plane) = Array.map (Array.map (fun (c : Y3_space.Volume.cell) -> { text = c.sentence; span = None; math = None; ids = c.ids })) plane.rows
let writing (plane : Ast.inline_plane option) = match plane with Some p -> (p.notation = Verse, 0 :: p.breaks) | None -> (false, [ 0 ])

let floors (ast : Ast.document) (space : Y3_space.Volume.t) module_ definition =
  let floor (layer : Y3_space.Volume.layer) =
    let slot = Option.map (fun (s : Ast.plane_slot) -> s.plane) (List.nth_opt ast.volume layer.z) in
    let written = match slot with Some (Ref r) -> Option.map (fun (d : Ast.definition) -> d.plane) (definition r.name) | Some (Inline p) -> Some p | None -> None in
    let title = match slot with Some (Ref r) -> r.name | Some (Inline { label = Some l; _ }) -> l | _ -> p "%d층" layer.z in
    let verse, stanzas = writing written in
    { key = p "z%d" layer.z; kind = Floor; module_; title; signature = None; z = layer.z; width = layer.plane.width; height = layer.plane.height;
      cells = (match written with Some w -> written_cells w | None -> built_cells layer.plane); verse; stanzas; anchors = [] }
  in
  List.map floor (Array.to_list space.layers)

(* A callable plane, the imported ones too. The compiler keys the program's own module
   "main"; here it has its manifest's name. *)
let callable main definition (_, (q : Program.procedure)) =
  let own = q.module_ = "main" in
  let module_ = if own then main else q.module_ in
  let definition = if own then definition q.name else None in
  let plane = q.body.space.layers.(0).plane in
  let signature =
    match definition with
    | Some { Ast.signature = Some s; _ } -> Y3_text.Unicode.collapse_spaces s
    | _ -> p "(%s)" (String.concat ", " (List.map (fun (_, name, _) -> name) q.params))
  in
  let written = Option.map (fun (d : Ast.definition) -> d.plane) definition in
  let verse, stanzas = writing written in
  { key = (if own then "f:" ^ q.name else p "f:%s.%s" module_ q.name); kind = Callable_plane; module_; title = q.name; signature = Some signature; z = 0; width = plane.width; height = plane.height;
    cells = (match written with Some w -> written_cells w | None -> built_cells plane); verse; stanzas; anchors = [] }

(* Each cell's mathematics, from the HIR the compiler produced for it. *)
let notate (body : Program.body) plane_at =
  let names = List.map (fun (n : Hir.noun) -> (n.id, n.name)) body.nouns in
  let noun id = Option.value (List.assoc_opt id names) ~default:"?" in
  List.iter
    (fun (_, (s : Hir.stmt)) ->
      let x, y, z = s.at.cell in
      Option.iter (fun plane -> plane.cells.(y).(x) <- { (plane.cells.(y).(x)) with math = Some (N.of_stmt noun s) }) (plane_at z))
    body.cells

(* ---- The run. *)

let steps_of planes (result : C.result) =
  let by_name = List.fold_left (fun acc (q : plane) -> if q.kind = Callable_plane && not (List.mem_assoc q.title acc) then acc @ [ (q.title, q.key) ] else acc) [] planes in
  let depths = Hashtbl.create 8 and values = Hashtbl.create 8 (* by frame, for what each execution changed *) and anchors = Hashtbl.create 8 in
  let depth frame = Option.value (Hashtbl.find_opt depths frame) ~default:0 in
  let locals frame = match Hashtbl.find_opt values frame with Some t -> t | None -> let t = Hashtbl.create 16 in Hashtbl.replace values frame t; t in
  let previous = ref None and pending = ref None in
  let step (t : C.trace_entry) =
    let x, y, z = t.entry.at in
    let plane =
      match t.tframe with
      | None -> p "z%d" z
      | Some f -> let name = N.last_part (fst (N.split_frame f)) in Option.value (List.assoc_opt name by_name) ~default:("f:" ^ f)
    in
    let jump =
      match (!pending, !previous) with
      | (Some _ as j), _ -> j
      | None, Some s when s.plane = plane -> if abs (s.x - x) + abs (s.y - y) > 1 then Some Back else None
      | None, Some _ -> Some Change_floor
      | None, None -> None
    in
    let local = locals t.tframe in
    let math = N.instance (Hashtbl.find_opt local) t.effects in
    let s = { step = t.entry.step; plane; x; y; frame = t.tframe; depth = depth t.tframe; jump; sentence = t.entry.cell; effects = List.map Y3_runtime.Trace_text.describe_effect t.effects; math; open_until = None } in
    pending := None;
    List.iter
      (function
        | C.Set (n, v) -> Hashtbl.replace local n (N.value v)
        | Declare { name; symbol } | Open { name; symbol; _ } -> Hashtbl.replace local name (N.symbols symbol)
        | Call c ->
            let frame = Some c.frame in
            Hashtbl.replace values frame (Hashtbl.of_seq (List.to_seq (List.map (fun a -> let n, v = N.split_argument a in (n, N.symbols v)) c.args)));
            Hashtbl.replace depths frame (depth t.tframe + 1);
            pending := Some Call
        | Return _ -> pending := Some Return
        | Anchor (_, iteration) -> Hashtbl.replace anchors (plane, x, y) (max iteration (Option.value (Hashtbl.find_opt anchors (plane, x, y)) ~default:0))
        | _ -> ())
      t.effects;
    previous := Some s;
    s
  in
  let steps = Array.of_list (List.map step result.trace) in
  (* In the order the loops first ran. *)
  let first_run = C.dedup (List.map (fun s -> (s.plane, s.x, s.y)) (Array.to_list steps)) in
  List.iter (fun q -> q.anchors <- List.filter_map (fun ((plane, x, y) as at) -> if plane = q.key then Option.map (fun n -> (x, y, n)) (Hashtbl.find_opt anchors at) else None) first_run) planes;
  (* A step that made a value only the future could settle stays open until it is. *)
  List.iter
    (fun (s : C.symbol_summary) ->
      if s.sborn >= 1 && s.sborn <= Array.length steps then
        let step = steps.(s.sborn - 1) in
        match (s.resolved_at, step.open_until) with
        | Some at, _ when at <= s.sborn -> ()
        | Some at, Some (Some known) -> step.open_until <- Some (Some (max known at))
        | until, _ -> step.open_until <- Some until)
    result.symbols;
  steps

(* A channel or moment that closes reaches back to the step that opened it, and a constraint
   to where the symbols it speaks of were born. Whether a cycle caused itself is the
   runtime's verdict, never ours. *)
let threads_of (result : C.result) =
  let born = List.map (fun (s : G.symbol) -> (s.label, s)) (List.rev result.temporal.symbols) in
  let is_resolved label = List.exists (fun (s : C.symbol_summary) -> s.slabel = label && s.state = "resolved") result.symbols in
  let closed =
    List.concat_map
      (fun (t : C.trace_entry) ->
        List.filter_map
          (function
            | C.Close c ->
                let opened = List.find_opt (fun (_, (s : G.symbol)) -> s.born = c.opened_at && s.origin = "다음") born in
                let settled = match opened with Some (label, _) -> is_resolved label | None -> false in
                Some { kind = (if c.self_loop then Self else Retro); from = t.entry.step; to_ = c.opened_at; label = p "%s · %s" c.slot c.sent; settled; group = -1 }
            | _ -> None)
          t.effects)
      result.trace
  in
  let covered = Hashtbl.create 16 in
  List.iter (fun t -> Hashtbl.replace covered (t.from, t.to_) ()) closed;
  let of_constraint (c : G.constraint_) =
    let edges = List.rev result.temporal.edges in
    let settled_here = C.dedup (List.filter_map (function G.Resolves r when r.constraint_ = c.id -> Some r.symbol | _ -> None) edges) in
    let mentioned = C.dedup (List.filter_map (function (G.Mentions { constraint_; symbol } | Resolves { constraint_; symbol; _ }) when constraint_ = c.id -> Some symbol | _ -> None) edges) in
    let birth s = Option.map (fun (s : G.symbol) -> s.born) (List.assoc_opt s born) in
    let earlier = C.dedup (List.filter_map (fun s -> match birth s with Some b when b < c.step -> Some b | _ -> None) settled_here) in
    let mutual = List.length earlier >= 2 in
    List.filter_map
      (fun symbol ->
        match birth symbol with
        | Some to_ when to_ <> c.step && not (Hashtbl.mem covered (c.step, to_)) ->
            Hashtbl.replace covered (c.step, to_) ();
            let here = List.mem symbol settled_here in
            let kind = if not c.holds then Paradox else if mutual && here then Mutual else Retro in
            Some { kind; from = c.step; to_; label = c.equation; settled = c.holds && (here || is_resolved symbol); group = c.id }
        | _ -> None)
      mentioned
  in
  let stated = List.concat_map of_constraint (List.rev result.temporal.constraints) in
  (* A channel close that failed is a paradox, though the runtime records the equation on the
     constraint rather than on the close. *)
  let last = match (List.rev result.trace, result.outcome) with (t : C.trace_entry) :: _, (Temporal { status = Paradox; _ }, _) -> Some t.entry.step | _ -> None in
  List.map (fun t -> if Some t.from = last then { t with kind = Paradox; settled = false } else t) (closed @ stated)

let systems_of (result : C.result) =
  let resolved = List.filter_map (fun (s : C.symbol_summary) -> if s.state = "resolved" then Some (s.slabel, Option.value s.svalue ~default:"null") else None) result.symbols in
  List.fold_left
    (fun acc (c : G.constraint_) ->
      match N.system result.temporal c.id resolved with
      | None -> acc
      | Some tex -> if List.mem_assoc tex acc then List.map (fun (t, steps) -> (t, if t = tex then steps @ [ c.step ] else steps)) acc else acc @ [ (tex, [ c.step ]) ])
    [] (List.rev result.temporal.constraints)

let default_steps = 6000

let of_document ?(max_steps = default_steps) ?(options = Program.no_options) ?host (loaded : Y3_container.Document.t) =
  let path = Option.value options.path ~default:"main.y3" in
  match loaded with
  | { ast = Some ast; space = Some space; manifest = Some manifest; _ } ->
      let definitions = match ast.appendix with Some a -> List.map (fun (d : Ast.definition) -> (d.name, d)) a.definitions | None -> [] in
      let definition name = List.assoc_opt name (List.rev definitions) in
      let file = N.last_part (String.map (function '/' | '\\' -> '.' | c -> c) (Y3_text.Unicode.chop_suffix ~suffix:".y3" path)) in
      let main = Option.value manifest.name ~default:file in
      let program, compiled = Program.compile_program ~options:{ options with path = Some path } ast space in
      let procedures = match program with Some q -> q.procedures | None -> [] in
      let callables = List.map (callable main definition) procedures in
      let planes = floors ast space main definition @ callables in
      let modules = C.dedup (main :: List.map (fun q -> q.module_) callables) in
      Option.iter
        (fun (q : Program.t) ->
          notate q.main (fun z -> List.find_opt (fun plane -> plane.key = p "z%d" z) planes);
          List.iter2 (fun (_, (q : Program.procedure)) plane -> notate q.body (fun _ -> Some plane)) procedures callables)
        program;
      let diagnostics = loaded.diagnostics @ compiled in
      (match program with
      | Some q when not (List.exists (fun (d : Diagnostic.t) -> d.severity = Error) diagnostics) ->
          let result = Y3_runtime.Interpreter.run ~max_steps ?host q manifest in
          let held = List.concat_map (fun (t : C.trace_entry) -> List.filter_map (function C.Flush f -> Some (f.held_since, t.entry.step) | _ -> None) t.effects) result.trace in
          let steps = steps_of planes result in
          { modules; planes; steps; threads = threads_of result; held; systems = systems_of result; result = Some result; diagnostics }
      | _ -> blank_run modules planes diagnostics)
  | _ -> blank_run [] [] loaded.diagnostics

let build ?max_steps ?options ?host source = of_document ?max_steps ?options ?host (Y3_container.Document.load source)

(* ---- The inscriptions of a cell's other faces, and of an execution. *)

(* {3, 9, 15} or {3, 9, …, 45}: the moments, abbreviated past five. *)
let moments ts =
  match ts with
  | a :: b :: _ when List.length ts > 5 -> p "%d, %d, \\dots, %d" a b (List.nth ts (List.length ts - 1))
  | _ -> String.concat ", " (List.map string_of_int ts)

(* Whether a cell's mathematics speaks of time. *)
let is_temporal (m : N.t) = List.exists (fun sub -> Y3_text.Unicode.contains ~sub m.expanded) [ "α"; "β"; "ε"; "π"; "\\alpha"; "\\beta"; "overset{!}" ]

(* Where a cell stands, in which frame of space, and how often a loop it starts ran. *)
let space_face (plane : plane) x y =
  [ p "p = (%d, %d, %d)" x y plane.z; (if plane.kind = Floor then p "\\in \\pi_{%d}" plane.z else "\\in " ^ N.words plane.title) ]
  @ List.filter_map (fun (ax, ay, n) -> if (ax, ay) = (x, y) then Some (p "i_{\\max} = %d" n) else None) plane.anchors

(* When a cell ran, the values it left open and when they were settled, and the temporal
   relations through it: each distinction as the runtime keeps it. *)
let time_face v here =
  if here = [] then [ "t \\in \\varnothing" ]
  else
    let symbol_of step =
      match Option.bind v.result (fun (r : C.result) -> List.find_opt (fun (s : C.symbol_summary) -> s.sborn = step) r.symbols) with Some s -> N.symbols s.slabel | None -> N.symbols "α"
    in
    let opening =
      (* ponytail: the first opening only; the face has room for little more *)
      List.find_map
        (fun s ->
          Option.map (function None -> p "%s(t_{%d})\\ ?" (symbol_of s.step) s.step | Some until -> p "%s(t_{%d}) \\leftarrow t_{%d}" (symbol_of s.step) s.step until) s.open_until)
        here
    in
    let steps = List.map (fun s -> s.step) here in
    let through = List.filteri (fun i _ -> i < 2) (List.filter (fun t -> List.mem t.from steps || List.mem t.to_ steps) v.threads) in
    let relation t =
      let slot, sent = match Y3_text.Unicode.split_on ~sep:" · " t.label with slot :: sent :: _ -> (slot, Some sent) | _ -> (t.label, None) in
      let tex =
        match (t.kind, sent) with
        | Self, _ -> let s = N.symbols (Option.value sent ~default:"α") in p "%s = F(%s)" s s
        | Paradox, _ -> "S = \\varnothing"
        | _, Some sent -> p "%s(t_{%d}) = %s" (N.name slot) t.to_ (N.symbols sent)
        | _, None -> (
            let equation = N.symbols t.label in
            match Y3_text.Unicode.index_of ~sub:" = " equation with
            | Some i -> p "%s %s %s" (String.sub equation 0 i) N.imposed (String.sub equation (i + 3) (String.length equation - i - 3))
            | None -> equation)
      in
      if t.settled then tex else tex ^ "\\ ?"
    in
    (p "t \\in \\{%s\\}" (moments steps) :: Option.to_list opening) @ List.fold_left (fun told t -> let r = relation t in if List.mem r told then told else told @ [ r ]) [] through (* one equation settles several symbols *)

(* In which context an execution ran, and how the pointer arrived. [visit] of [visits] to
   its cell. *)
let context s visit visits =
  let frame = match s.frame with Some f -> let name, n = N.split_frame f in p "%s_{%s},\\ d = %d" (N.words name) n s.depth | None -> "d = 0" in
  let arrival = function Call -> "\\hookrightarrow\\ " | Return -> "\\hookleftarrow\\ " | Back -> "\\circlearrowleft\\ i" | Change_floor -> "\\updownarrow\\ " in
  [ p "t = t_{%d}" s.step; frame; p "k = %d / %d" visit visits ] @ List.map arrival (Option.to_list s.jump)

(* Where the pointer went next: Δp on the lattice, or how it jumped. *)
let heading s next =
  match next with
  | None -> "\\blacksquare"
  | Some ({ jump = Some Call; _ } as n) -> "\\hookrightarrow " ^ (match n.frame with Some f -> p "\\text{%s}" (fst (N.split_frame f)) | None -> "")
  | Some { jump = Some Return; _ } -> "\\hookleftarrow"
  | Some n when n.plane <> s.plane -> "\\Delta p \\to " ^ if String.starts_with ~prefix:"z" n.plane then p "\\pi_{%s}" (Y3_text.Unicode.chop_prefix ~prefix:"z" n.plane) else "f"
  | Some n -> p "\\Delta p = (%d, %d)%s" (n.x - s.x) (n.y - s.y) (if n.jump = Some Back then "\\ \\circlearrowleft" else "")

(* How the run ended, as notation, each outcome kept distinct as the runtime keeps it. *)
let outcome : C.outcome -> string option = function
  | Machine (Halt _) -> Some "\\blacksquare"
  | Temporal { status = Paradox; _ } -> Some "S = \\varnothing"
  | Temporal { status = Ambiguous_status; _ } -> Some "|S| > 1"
  | Temporal { status = Unresolved_status; _ } -> Some "\\alpha \\;?"
  | Machine _ -> None
