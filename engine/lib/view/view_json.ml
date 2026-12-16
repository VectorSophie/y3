(* A view as JSON: what the native scene library reads. *)

open Y3_syntax
open Y3_json.Json
open View

(* Executions keep their inscriptions up to this many steps; past it, each cell's last one. *)
let full_detail = 3000

(* [line, column, endLine, endColumn], 0-based, UTF-16 columns, as editors count. *)
let range (s : Ast.span) : Y3_json.Json.t = `List (List.map int [ s.start.line - 1; s.start.column - 1; s.end_.line - 1; s.end_.column - 1 ])

let jump = function Call -> str "call" | Return -> str "return" | Back -> str "back" | Change_floor -> str "floor"
let strs = list str
let math (m : Notation.t) = obj [ ("glyph", str m.glyph); ("compact", str m.compact); ("expanded", str m.expanded) ]

let diagnostic ~severity ~code ~message ~span ~path =
  obj [ ("severity", Y3_json.Syntax_json.severity severity); ("code", str code); ("message", str message); ("range", range span); ("path", opt str path) ]

let of_view v =
  let visits = Hashtbl.create 64 in
  Array.iter (fun s -> let at = (s.plane, s.x, s.y) in Hashtbl.replace visits at (s :: Option.value (Hashtbl.find_opt visits at) ~default:[])) v.steps;
  let visits_to at = List.rev (Option.value (Hashtbl.find_opt visits at) ~default:[]) in
  let cell (plane : plane) y x (c : cell) =
    let id = some "id" (fun (ids : Ids.cell) -> str ids.cell) c.ids in
    match c.text with
    | None -> obj ([ ("text", null); ("range", opt range c.span) ] @ id)
    | Some text ->
        let here = visits_to (plane.key, x, y) in
        obj
          ([ ("text", str text); ("range", opt range c.span); ("visits", list (fun s -> int s.step) here); ("math", opt math c.math);
            ("temporal", bool (Option.fold ~none:false ~some:is_temporal c.math)); ("space", strs (space_face plane x y)); ("time", strs (time_face v here)) ] @ id)
  in
  let plane (q : plane) =
    obj
      [ ("key", str q.key); ("kind", str (if q.kind = Floor then "floor" else "callable")); ("module", str q.module_); ("title", str q.title); ("signature", opt str q.signature); ("z", int q.z);
        ("width", int q.width); ("height", int q.height); ("verse", bool q.verse); ("stanzas", list int q.stanzas);
        ("anchors", list (fun (x, y, n) -> obj [ ("x", int x); ("y", int y); ("iterations", int n) ]) q.anchors);
        ("label", str (if q.kind = Floor then p "\\pi_{%d}" q.z else Notation.words q.title));
        ("cells", `List (List.mapi (fun y row : Y3_json.Json.t -> `List (List.mapi (cell q y) (Array.to_list row))) (Array.to_list q.cells))) ]
  in
  let execution i (s : step) =
    let here = visits_to (s.plane, s.x, s.y) in
    let visit = Option.get (List.find_index (fun x -> x == s) here) + 1 and count = List.length here in
    if Array.length v.steps > full_detail && visit < count then None
    else
      Some
        (obj
           ([ ("step", int s.step); ("sentence", opt str s.sentence); ("effects", strs s.effects) ]
           @ some "openUntil" (opt int) s.open_until
           @ [ ("instance", strs (List.filteri (fun i _ -> i < 4) s.math)); ("context", strs (context s visit count));
               ("heading", str (heading s (if i + 1 < Array.length v.steps then Some v.steps.(i + 1) else None))) ]))
  in
  let step (s : step) = obj [ ("step", int s.step); ("plane", str s.plane); ("x", int s.x); ("y", int s.y); ("frame", opt str s.frame); ("depth", int s.depth); ("jump", opt jump s.jump) ] in
  let thread (t : thread) =
    let kind = match t.kind with Self -> "self" | Retro -> "retro" | Mutual -> "mutual" | Paradox -> "paradox" in
    obj [ ("kind", str kind); ("from", int t.from); ("to", int t.to_); ("label", str t.label); ("settled", bool t.settled); ("group", int t.group) ]
  in
  let steps = Array.to_list v.steps in
  obj
    [ ("modules", strs v.modules); ("planes", list plane v.planes); ("path", list step steps); ("executions", `List (List.filter_map Fun.id (List.mapi execution steps)));
      ("threads", list thread v.threads); ("held", `List (List.map (fun (a, b) : Y3_json.Json.t -> `List [ int a; int b ]) v.held));
      ("systems", list (fun (tex, steps) -> obj [ ("steps", list int steps); ("tex", str tex) ]) v.systems); ("output", strs (match v.result with Some r -> r.output | None -> []));
      ("status", opt (fun (r : C.result) -> let status, _, _ = Y3_editor.Events.status_of (fst r.outcome) in str status) v.result);
      ("outcome", opt str (Option.bind v.result (fun (r : C.result) -> outcome (fst r.outcome)))); ("diagnostics", list (fun (d : Diagnostic.t) -> diagnostic ~severity:d.severity ~code:d.code ~message:d.message ~span:d.span ~path:d.path) v.diagnostics) ]
