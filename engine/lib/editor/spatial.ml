(* Spatial edits: what a host asks for on cells picked in space ("move this sentence there"),
   as the model's own structural commands. Each is applied as one transaction and the
   document is rendered again; nothing here edits text by pattern. A refused action says
   why, and leaves the program as it was. *)

open Y3_syntax
module M = Model
module C = Commands

(* A place: a plane ("z0" a floor, "f:name" a named or callable plane) and a position. *)
type where = { plane : string; x : int; y : int }

type action =
  | Move of { from : where; to_ : where; swap : bool }  (** a sentence to another place *)
  | Sentence of { at : where; sentence : string }  (** rewrite one cell *)
  | Blank of where  (** the cell becomes · (still a cell) *)
  | Void of where  (** no cell at all *)
  | Insert of { at : where; sentence : string option }  (** a new cell where there was none *)
  | Floor of { from : int; to_ : int }  (** a whole floor to another height *)

exception Refused of { reason : string; occupied : string option  (** the sentence in the way *) }

let refuse ?occupied fmt = Printf.ksprintf (fun reason -> raise (Refused { reason; occupied })) fmt

(* ---- How planes are written. The model renders an edited document in bracketed cells; verse,
   a floor's label and its stanza breaks are presentation the edit did not ask to change, so
   they are carried over, plane by plane, and the document is formatted once more. Only
   presentation moves: the cells are the model's. *)

type look = { notation : Ast.notation; label : string option; breaks : int list }

let look : Ast.plane -> look = function
  | Inline p -> { notation = p.notation; label = p.label; breaks = p.breaks }
  | Ref r -> { notation = r.ref_notation; label = None; breaks = [] }

let wear look (p : Ast.inline_plane) = { p with notation = look.notation; label = look.label; breaks = List.filter (fun y -> y < List.length p.rows) look.breaks }

let keep_presentation before after action =
  match (Document_parser.parse before, Document_parser.parse after) with
  | Ok a, Ok b ->
      let floors = List.map (fun (s : Ast.plane_slot) -> look s.plane) a.volume in
      let floors =
        match action with Floor { from; to_ } when from < List.length floors -> C.insert_at to_ (List.nth floors from) (C.remove_at from floors) | _ -> floors
      in
      let named = List.map (fun (d : Ast.definition) -> (d.name, look (Inline d.plane))) (Structure.definitions a) in
      let slot z (s : Ast.plane_slot) =
        match (List.nth_opt floors z, s.plane) with
        | None, _ -> s
        | Some l, Inline p -> { s with plane = Inline (wear l p) }
        | Some l, Ref r -> { s with plane = Ref { r with ref_notation = l.notation } }
      in
      let definition (d : Ast.definition) = match List.assoc_opt d.name named with Some l -> { d with plane = wear l d.plane } | None -> d in
      Y3_format.Formatter.format
        { b with volume = List.mapi slot b.volume; appendix = Option.map (fun (x : Ast.appendix) -> { x with definitions = List.map definition x.definitions }) b.appendix }
  | _ -> after

(* Applies an action to a document of the model, and says in a line what it did. *)
let apply m document action =
  let d = M.doc m document in
  if d.broken <> None then refuse "the source does not parse: fix the text first";
  let before = d.text in
  let plane key =
    match if String.starts_with ~prefix:"z" key then int_of_string_opt (Y3_text.Unicode.chop_prefix ~prefix:"z" key) else None with
    | Some z -> ( match if z < 0 then None else Option.bind (List.nth_opt d.structure.volume z) Structure.plane_of with Some id -> id | None -> refuse "there is no floor %s" key)
    | None -> (
        let name = Y3_text.Unicode.chop_prefix ~prefix:"f:" key in
        match List.find_opt (fun (_, (p : Structure.plane)) -> p.name = Some name) d.structure.planes with
        | Some (id, _) -> id
        | None -> refuse "%s is not a plane of this document (an imported one is read-only)" key)
  in
  let cell w = M.cell_at m (plane w.plane) w.x w.y in
  let sentence id = (M.cell m id).cell.text in
  let place w = Printf.sprintf "(%d, %d) %s" w.x w.y w.plane in
  let shown = Option.value ~default:"·" in
  let commands, summary =
    match action with
    | Move { from; to_; swap } -> (
        match Option.bind (cell from) (fun id -> Option.map (fun s -> (id, s)) (sentence id)) with
        | None -> refuse "%s holds no sentence to move" (place from)
        | Some (a, moving) ->
            let id = plane to_.plane in
            let p = M.plane m id in
            (* Planes are rectangles: a place past the east or south edge grows the plane by
               blank cells first. Growing west or north would renumber every cell of the
               plane, which is a different edit; it is refused rather than done silently. *)
            if to_.x < 0 || to_.y < 0 then refuse "%s is west or north of the plane: growing that way renumbers its cells" (place to_);
            let width = max p.width (to_.x + 1) and height = max p.height (to_.y + 1) in
            let new_places = List.concat (List.init height (fun y -> List.filter_map (fun x -> if x < p.width && y < p.height then None else Some (x, y)) (List.init width Fun.id))) in
            let grows = new_places <> [] in
            let there = Option.bind (cell to_) sentence in
            (match there with Some s when not swap -> refuse ~occupied:s "%s holds 「%s」: a move never overwrites (swap instead)" (place to_) s | _ -> ());
            let blank plane (x, y) = C.Insert_cell { plane; x; y; sentence = None } in
            let commands =
              match cell to_ with
              | Some b -> [ C.Swap_cells { a; b } ]
              | None ->
                  (* Past an edge: the sentence goes to the new place, blank cells fill the rest
                     of the larger rectangle, and one takes the place it left. *)
                  let home = M.cell m a in
                  (C.Move_cell { cell = a; plane = id; x = to_.x; y = to_.y } :: blank home.ids.plane (home.x, home.y) :: List.map (blank id) (List.filter (( <> ) (to_.x, to_.y)) new_places))
            in
            ( commands,
              Printf.sprintf "「%s」 %s → %s%s%s" moving (place from) (place to_) (match there with Some s -> Printf.sprintf ", 「%s」 back" s | None -> "") (if grows then " (the plane grows)" else "") ))
    | Sentence { at; sentence = s } -> (
        match cell at with
        | None -> refuse "%s is not a cell (insert one)" (place at)
        | Some id -> ([ C.Edit_sentence { cell = id; sentence = s } ], Printf.sprintf "%s: 「%s」 → 「%s」" (place at) (shown (sentence id)) s))
    | Blank at | Void at -> (
        match (cell at, action) with
        | None, _ -> refuse "%s is already VOID" (place at)
        | Some cell, Blank _ -> ([ C.Make_blank { cell } ], place at ^ " → ·")
        | Some cell, _ -> ([ C.Make_void { cell } ], place at ^ " → VOID"))
    | Insert { at; sentence = s } ->
        if cell at <> None then refuse "%s is already a cell" (place at);
        ([ C.Insert_cell { plane = plane at.plane; x = at.x; y = at.y; sentence = s } ], Printf.sprintf "%s ← 「%s」" (place at) (shown s))
    | Floor { from; to_ } -> ([ C.Move_layer { document; from; to_ } ], Printf.sprintf "z%d → z%d" from to_)
  in
  (try
     ignore (M.apply m commands);
     (* The same edit, in the notation the document was written in: no second undo step. *)
     M.restyle m document (keep_presentation before (M.doc m document).text action)
   with C.Edit_error reason | M.Error reason -> refuse "%s" reason);
  summary
