(* A document's structure with its identities (docs/internals/editor-model.md). It mirrors the
   layout AST one to one (volume slots, planes, rows, cells, declarations, comments) and
   adds the ids; it is not a second syntax tree. Text goes to and from it only through the
   existing parser and formatter. *)

open Y3_syntax
module A = Ast

type cell = { id : string; node : string option  (** the statement; None for a blank cell *); text : string option }
type grid = cell array array  (** rows.(y).(x): a rectangle, never mutated once built *)

type plane = {
  id : string;
  name : string option;  (** None: an inline floor of the volume *)
  signature : string option;
  comments : A.comment list;
  grid : grid;
}

(* A floor: an inline plane, a placement of a named plane, or a reference to a name no plane
   has (an error the compiler reports; the model keeps it as written). *)
type floor = Plane of string | Missing of string

type slot = { floor : floor; comments : A.comment list }
type declaration = { node : string; name : string; text : string; comments : A.comment list }

type t = {
  front_matter : string option;
  volume : slot list;  (** z order *)
  planes : (string * plane) list;  (** by id *)
  definitions : string list;  (** named planes, in ※ order *)
  appendix : A.comment list option;
  declarations : declaration list;
  trailing : A.comment list;
}

type id_kind = Cell_id | Plane_id | Node_id

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt
let plane_of slot = match slot.floor with Plane id -> Some id | Missing _ -> None
let no_span : A.span = { start = { line = 0; column = 0 }; end_ = { line = 0; column = 0 } }
let same_size (a : 'a array array) (b : 'b array array) = Array.length a = Array.length b && Array.for_all2 (fun r s -> Array.length r = Array.length s) a b

(* ---- Structure → AST, for the formatter. *)

let to_ast s : A.document =
  let plane_ast (grid : grid) : A.inline_plane =
    let row r : A.row = { cells = Array.to_list (Array.map (fun (c : cell) : A.cell -> { text = c.text; span = no_span; ids = None }) r); span = no_span } in
    { rows = Array.to_list (Array.map row grid); span = no_span; notation = Cells; label = None; breaks = [] }
  in
  let plane id = match List.assoc_opt id s.planes with Some p -> p | None -> error "plane %s does not exist" id in
  let reference name : A.plane = Ref { name; span = no_span; ref_notation = Cells } in
  let volume =
    List.map
      (fun slot : A.plane_slot ->
        let plane : A.plane =
          match slot.floor with Missing name -> reference name | Plane id -> let p = plane id in ( match p.name with None -> Inline (plane_ast p.grid) | Some name -> reference name)
        in
        { plane; comments = slot.comments })
      s.volume
  in
  let definition id : A.definition =
    let p = plane id in
    { name = Option.get p.name; signature = p.signature; plane = plane_ast p.grid; comments = p.comments; span = no_span }
  in
  let definitions = List.map definition s.definitions in
  let declarations = List.map (fun (d : declaration) : A.declaration -> { name = d.name; text = d.text; comments = d.comments; span = no_span }) s.declarations in
  let appendix : A.appendix option =
    if s.appendix = None && definitions = [] && declarations = [] then None else Some { comments = Option.value s.appendix ~default:[]; declarations; definitions; span = no_span }
  in
  { front_matter = Option.map (fun text : A.front_matter -> { text; span = no_span }) s.front_matter; volume; appendix; trailing_comments = s.trailing }

(* The formatter's order of the ※ section, applied to the structure, so that formatting
   never moves anything the structure does not know about. *)
let canonical_order s =
  match (to_ast s).appendix with
  | None -> s
  | Some a ->
      let volume = (to_ast s).volume in
      let matching originals ours x = List.assq x (List.combine originals ours) in
      { s with definitions = List.map (matching a.definitions s.definitions) (Y3_format.Formatter.definition_order volume a.definitions);
        declarations = List.map (matching a.declarations s.declarations) (Y3_format.Formatter.declaration_order a.declarations) }

(* ---- AST → structure. *)

let rows (p : A.inline_plane) = Array.of_list (List.map (fun (r : A.row) -> Array.of_list r.cells) p.rows)
let definitions (ast : A.document) = match ast.appendix with Some a -> a.definitions | None -> []
let declarations (ast : A.document) = match ast.appendix with Some a -> a.declarations | None -> []

(* A cell with new identities. *)
let fresh new_id text = let id = new_id Cell_id in { id; node = Option.map (fun _ -> new_id Node_id) text; text }

(* What [volume] refers to by name: the first plane defined with it. *)
let slots ast named inline =
  List.mapi
    (fun z (slot : A.plane_slot) ->
      let floor =
        match slot.plane with
        | Inline p -> Plane (inline z p)
        | Ref r -> ( match List.assoc_opt r.name named with Some id -> Plane id | None -> Missing r.name)
      in
      { floor; comments = slot.comments })
    ast.A.volume

(* A freshly opened document: every element gets a new id. *)
let of_ast (ast : A.document) new_id =
  let planes = ref [] in
  let add name signature comments p =
    let id = new_id Plane_id in
    let grid = Array.map (Array.map (fun (c : A.cell) -> fresh new_id c.text)) (rows p) in
    planes := (id, { id; name; signature; comments; grid }) :: !planes;
    id
  in
  let named = List.map (fun (d : A.definition) -> (d.name, add (Some d.name) d.signature d.comments d.plane)) (definitions ast) in
  let volume = slots ast named (fun _ p -> add None None [] p) in
  { front_matter = Option.map (fun (f : A.front_matter) -> f.text) ast.front_matter; volume; planes = List.rev !planes; definitions = List.map snd named;
    appendix = Option.map (fun (a : A.appendix) -> a.comments) ast.appendix;
    declarations = List.map (fun (d : A.declaration) -> { node = new_id Node_id; name = d.name; text = d.text; comments = d.comments }) (declarations ast); trailing = ast.trailing_comments }

(* ---- Attaching identities to parsed text. *)

(* A sentence's meaning: its syntax without the remarks on how it is spelled. *)
let meaning text = Option.map Sentence_ast.without_lint (Sentence_parser.parse text).sentence

(* After the model serialized a structure, the parse of that text must have exactly its shape.
   The structure takes the parsed texts (the formatter's canonical spellings); the AST
   takes the ids. Anything else is a bug, reported, never patched over. *)
let attach s (ast : A.document) ~document ~module_ =
  let fail fmt = Printf.ksprintf (fun m -> error "the parsed text does not have the model's structure: %s" m) fmt in
  if List.length ast.volume <> List.length s.volume then fail "volume";
  if List.length (definitions ast) <> List.length s.definitions then fail "definitions";
  if List.length (declarations ast) <> List.length s.declarations then fail "declarations";
  let plane id = match List.assoc_opt id s.planes with Some p -> p | None -> fail "plane %s" id in
  let annotated = Hashtbl.create 8 in
  let annotate id (p : A.inline_plane) : A.inline_plane =
    let ours = (plane id).grid in
    if List.length p.rows <> Array.length ours then fail "rows of %s" id;
    let grid = Array.map Array.copy ours in
    let cell y x (c : A.cell) : A.cell =
      let e = ours.(y).(x) in
      (match (c.text, e.text) with
      | None, None -> ()
      | Some a, Some b ->
          (* The formatter may respell a sentence, never change it: the parse must be the same. *)
          if a <> b && meaning a <> meaning b then fail "the sentence at %s (%d,%d) changed meaning in serialization" id x y
      | _ -> fail "blank/non-blank at %s (%d,%d)" id x y);
      (* A canonical respelling keeps the statement's id; it is the same sentence. *)
      grid.(y).(x) <- { e with text = c.text };
      { c with ids = Some { document; module_; plane = id; cell = e.id; node = e.node } }
    in
    let row y (r : A.row) : A.row = if List.length r.cells <> Array.length ours.(y) then fail "cells of %s" id; { r with cells = List.mapi (cell y) r.cells } in
    let rows = List.mapi row p.rows in
    Hashtbl.replace annotated id grid;
    { p with rows }
  in
  let slot z ours (slot : A.plane_slot) : A.plane_slot =
    match (ours.floor, slot.plane) with
    | Missing name, Ref r when r.name = name -> slot
    | Missing _, _ -> fail "reference at z=%d" z
    | Plane id, Ref r -> if (plane id).name <> Some r.name then fail "reference at z=%d" z; slot
    | Plane id, Inline p -> if (plane id).name <> None then fail "inline plane at z=%d" z; { slot with plane = Inline (annotate id p) }
  in
  let volume = List.mapi (fun z (ours, theirs) -> slot z ours theirs) (List.combine s.volume ast.volume) in
  let named =
    List.mapi
      (fun i (id, (d : A.definition)) : A.definition -> if (plane id).name <> Some d.name then fail "definition %d" i; { d with plane = annotate id d.plane })
      (List.combine s.definitions (definitions ast))
  in
  let declared =
    List.mapi (fun i ((d : declaration), (parsed : A.declaration)) -> if parsed.name <> d.name then fail "declaration %d" i; { d with text = parsed.text }) (List.combine s.declarations (declarations ast))
  in
  let planes = List.map (fun (id, (p : plane)) -> (id, match Hashtbl.find_opt annotated id with Some grid -> { p with grid } | None -> p)) s.planes in
  ({ s with planes; declarations = declared }, { ast with volume; appendix = Option.map (fun (a : A.appendix) -> { a with definitions = named }) ast.appendix })

(* ---- Reconciliation after a raw text edit (docs/internals/editor-model.md § raw text). *)

type incoming = { key : string; iname : string option; parsed : A.cell array array; isignature : string option; icomments : A.comment list }

(* Old structure, new parsed text → a structure for the new text, keeping old ids only where
   the match is certain. Deterministic: nothing depends on anything but the two inputs. *)
let reconcile old (ast : A.document) new_id =
  (* 1. Planes. *)
  let incoming =
    List.mapi (fun i (d : A.definition) -> { key = Printf.sprintf "d%d" i; iname = Some d.name; parsed = rows d.plane; isignature = d.signature; icomments = d.comments }) (definitions ast)
    @ List.concat
        (List.mapi
           (fun z (slot : A.plane_slot) ->
             match slot.plane with Inline p -> [ { key = Printf.sprintf "v%d" z; iname = None; parsed = rows p; isignature = None; icomments = [] } ] | Ref _ -> [])
           ast.volume)
  in
  let matched = Hashtbl.create 8 (* new key → old plane *) and used = Hashtbl.create 8 in
  let pair n (p : plane) = Hashtbl.replace matched n.key p; Hashtbl.replace used p.id () in
  let free (p : plane) = not (Hashtbl.mem used p.id) in
  let old_planes = List.map snd old.planes in
  List.iter
    (fun n ->
      if n.iname <> None then
        match List.find_opt (fun (p : plane) -> p.name = n.iname) old_planes with Some p when free p -> pair n p | _ -> ())
    incoming;
  let old_inline =
    List.filter_map (fun s -> match s.floor with Plane id -> ( match List.assoc_opt id old.planes with Some p when p.name = None -> Some p | _ -> None) | Missing _ -> None) old.volume
  in
  let new_inline = List.filter (fun n -> n.iname = None) incoming in
  let old_texts (p : plane) = Array.map (Array.map (fun (c : cell) -> c.text)) p.grid and new_texts n = Array.map (Array.map (fun (c : A.cell) -> c.text)) n.parsed in
  let count f x l = List.length (List.filter (fun y -> f y = x) l) in
  (* Identical contents, when unique on both sides. *)
  List.iter
    (fun n ->
      let texts = new_texts n in
      if count new_texts texts new_inline = 1 && count old_texts texts old_inline = 1 then
        match List.find_opt (fun p -> old_texts p = texts && free p) old_inline with Some p -> pair n p | None -> ())
    new_inline;
  (* In volume order: same size and at least half the cells unchanged in place. *)
  let similar n (p : plane) =
    same_size n.parsed p.grid
    &&
    let same = ref 0 and total = ref 0 in
    Array.iteri (fun y -> Array.iteri (fun x (c : A.cell) -> incr total; if p.grid.(y).(x).text = c.text then incr same)) n.parsed;
    !total > 0 && !same * 2 >= !total
  in
  let rec in_order news olds =
    match news with
    | [] -> ()
    | n :: rest ->
        let rec search = function p :: later when not (similar n p) -> search later | p :: later -> pair n p; Some later | [] -> None in
        in_order rest (Option.value (search olds) ~default:olds)
  in
  in_order (List.filter (fun n -> not (Hashtbl.mem matched n.key)) new_inline) (List.filter free old_inline);
  (* 2. Cells: candidates from every old plane, consumed as they match. *)
  let unmatched = Hashtbl.create 64 in
  List.iter (fun p -> Array.iter (Array.iter (fun (c : cell) -> Hashtbl.replace unmatched c.id c)) p.grid) old_planes;
  let take (c : cell) text =
    Hashtbl.remove unmatched c.id;
    { c with node = (match text with None -> None | Some _ when c.text = text && c.node <> None -> c.node | Some _ -> Some (new_id Node_id)); text }
  in
  let available (c : cell) = Hashtbl.mem unmatched c.id in
  let grids = List.map (fun n -> (n, Array.map (Array.map (fun _ -> None)) n.parsed)) incoming in
  let each f = List.iter (fun (n, grid) -> Array.iteri (fun y -> Array.iteri (fun x (c : A.cell) -> if grid.(y).(x) = None then f n grid x y c.text)) n.parsed) grids in
  (* Same position, same sentence. *)
  let counterpart n x y =
    match Hashtbl.find_opt matched n.key with
    | Some (p : plane) when y < Array.length p.grid && x < Array.length p.grid.(y) && available p.grid.(y).(x) -> Some p.grid.(y).(x)
    | _ -> None
  in
  each (fun n grid x y text -> match counterpart n x y with Some c when c.text = text -> grid.(y).(x) <- Some (take c text) | _ -> ());
  (* A sentence unique among the unmatched on both sides: the same cell, moved (within a plane
     or between planes). *)
  let old_by_text = Hashtbl.create 64 and new_by_text = Hashtbl.create 64 in
  Hashtbl.iter (fun _ (c : cell) -> Option.iter (fun t -> Hashtbl.add old_by_text t c) c.text) unmatched;
  each (fun _ _ _ _ text -> Option.iter (fun t -> Hashtbl.add new_by_text t ()) text);
  each (fun _ grid x y text ->
      Option.iter
        (fun t -> match (Hashtbl.find_all old_by_text t, Hashtbl.find_all new_by_text t) with [ c ], [ () ] -> grid.(y).(x) <- Some (take c text) | _ -> ())
        text);
  (* Same position in a plane that kept its size: the sentence was edited (or blanked). *)
  each (fun n grid x y text ->
      let kept = match Hashtbl.find_opt matched n.key with Some p when same_size p.grid n.parsed -> counterpart n x y | _ -> None in
      grid.(y).(x) <- Some (match kept with Some c -> take c text | None -> fresh new_id text));
  (* 3. Assemble, in the new text's order. *)
  let ids = List.map (fun n -> (n.key, match Hashtbl.find_opt matched n.key with Some p -> p.id | None -> new_id Plane_id)) incoming in
  let id n = List.assoc n.key ids in
  let planes =
    List.map
      (fun (n, grid) -> (id n, { id = id n; name = n.iname; signature = n.isignature; comments = n.icomments; grid = Array.map (Array.map Option.get) grid }))
      grids
  in
  let named = List.filter_map (fun n -> Option.map (fun name -> (name, id n)) n.iname) incoming in
  let volume = slots ast named (fun z _ -> List.assoc (Printf.sprintf "v%d" z) ids) in
  (* 4. Declarations: identical text keeps its node. *)
  let left = ref old.declarations in
  let declaration (d : A.declaration) =
    let node =
      match List.find_opt (fun (o : declaration) -> o.text = d.text) !left with
      | Some o -> left := List.filter (fun x -> x != o) !left; o.node
      | None -> new_id Node_id
    in
    { node; name = d.name; text = d.text; comments = d.comments }
  in
  let declarations = List.map declaration (declarations ast) in
  { front_matter = Option.map (fun (f : A.front_matter) -> f.text) ast.front_matter; volume; planes; definitions = List.map snd named;
    appendix = Option.map (fun (a : A.appendix) -> a.comments) ast.appendix; declarations; trailing = ast.trailing_comments }

(* Where a cell is. ponytail: a scan; the model indexes cells by id for repeated queries. *)
let find_cell s id =
  let found = ref None in
  List.iter (fun (_, p) -> Array.iteri (fun y -> Array.iteri (fun x (c : cell) -> if c.id = id && !found = None then found := Some (p, x, y, c))) p.grid) s.planes;
  !found
