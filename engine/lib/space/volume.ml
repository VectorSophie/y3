(* The semantic model of a Y3 program: a stack of planes, each a rectangle of cells. A cell
   holds a sentence (unparsed at this level) or is blank; positions outside the rectangle
   do not exist (VOID). Whether a plane was written inline or referenced by name is
   presentation only, kept apart from the semantics (inline ≡ referenced). *)

open Y3_syntax

type cell = { sentence : string option; ids : Ids.cell option  (** from the editor model *) }
type plane = { width : int; height : int; rows : cell array array  (** rows.(y).(x) *) }
type presentation = Inline | Named of string
type layer = { z : int; plane : plane; presentation : presentation }
type t = { manifest : string option  (** raw TOML, read by {!Manifest} *); layers : layer array }

let plane_of_ast (p : Ast.inline_plane) =
  let rows = Array.of_list (List.map (fun (r : Ast.row) -> Array.of_list (List.map (fun (c : Ast.cell) -> { sentence = c.text; ids = c.ids }) r.cells)) p.rows) in
  { width = (if rows = [||] then 0 else Array.length rows.(0)); height = Array.length rows; rows }

let cell_of plane x y = if y < 0 || y >= plane.height || x < 0 || x >= Array.length plane.rows.(y) then None else Some plane.rows.(y).(x)

(* The only way the runtime sees space: a position holds a cell or is VOID. *)
let lookup space x y z = if z < 0 || z >= Array.length space.layers then None else cell_of space.layers.(z).plane x y

let build (ast : Ast.document) : t option * Diagnostic.t list =
  let diagnostics = ref [] in
  let report d = diagnostics := d :: !diagnostics in
  let definitions = match ast.appendix with Some a -> a.definitions | None -> [] in
  let callable = List.filter_map (fun (d : Ast.definition) -> if d.signature <> None then Some d.name else None) definitions in
  let named = Hashtbl.create 8 in
  List.iter
    (fun (d : Ast.definition) ->
      if Hashtbl.mem named d.name then
        report (Diagnostic.error Diagnostic.duplicate_plane (Printf.sprintf "plane ':%s:' is defined more than once" d.name) d.span)
      else Hashtbl.add named d.name d.plane)
    definitions;
  let used = Hashtbl.create 8 in
  let layers =
    List.concat
      (List.mapi
         (fun z (slot : Ast.plane_slot) ->
           match slot.plane with
           | Ast.Inline p -> [ { z; plane = plane_of_ast p; presentation = Inline } ]
           | Ast.Ref r -> (
               Hashtbl.replace used r.name ();
               match Hashtbl.find_opt named r.name with
               | None -> report (Diagnostic.error Diagnostic.unknown_plane (Printf.sprintf "no plane named ':%s:' in the ※ section" r.name) r.span); []
               | Some _ when List.mem r.name callable ->
                   report
                     (Diagnostic.error Diagnostic.callable_placed
                        (Printf.sprintf "':%s:' has a signature: it is a callable plane, run by a call, not a floor of the volume" r.name)
                        r.span);
                   []
               | Some p -> [ { z; plane = plane_of_ast p; presentation = Named r.name } ]))
         ast.volume)
  in
  List.iter
    (fun (d : Ast.definition) ->
      if (not (Hashtbl.mem used d.name)) && d.signature = None then begin
        report { (Diagnostic.error Diagnostic.unused_plane (Printf.sprintf "plane ':%s:' is never placed in the volume" d.name) d.span) with severity = Warning };
        Hashtbl.replace used d.name () (* report each name once *)
      end)
    definitions;
  let diagnostics = List.rev !diagnostics in
  if Diagnostic.has_errors diagnostics then (None, diagnostics)
  else (Some { manifest = Option.map (fun (f : Ast.front_matter) -> f.text) ast.front_matter; layers = Array.of_list layers }, diagnostics)

(* What a program is, without presentation (names, inline or referenced, comments, layout). *)
let same a b =
  a.manifest = b.manifest
  && Array.length a.layers = Array.length b.layers
  && Array.for_all2 (fun x y -> Array.map (Array.map (fun c -> c.sentence)) x.plane.rows = Array.map (Array.map (fun c -> c.sentence)) y.plane.rows) a.layers b.layers
