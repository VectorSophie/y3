(* Structural edits (docs/internals/editor-model.md § structural commands). A command is data;
   a transaction applies a list of them to a draft and validates once, at the end, so a
   geometry change that needs several steps (planes are rectangles) is one edit. *)

open Y3_syntax
open Structure
module U = Y3_text.Unicode

type t =
  | Insert_cell of { plane : string; x : int; y : int; sentence : string option }
  | Delete_cell of { cell : string }
  | Make_blank of { cell : string }
  | Make_void of { cell : string }
  | Move_cell of { cell : string; plane : string; x : int; y : int }
  | Swap_cells of { a : string; b : string }
  | Copy_cell of { cell : string; plane : string; x : int; y : int }
  | Edit_sentence of { cell : string; sentence : string }
  | Insert_row of { plane : string; y : int }
  | Delete_row of { plane : string; y : int }
  | Insert_column of { plane : string; x : int }
  | Delete_column of { plane : string; x : int }
  | Insert_plane of { document : string; z : int; width : int; height : int }
  | Delete_plane of { plane : string }
  | Move_plane of { plane : string; z : int }
  | Move_layer of { document : string; from : int; to_ : int }
  | Rename_plane of { plane : string; name : string }
  | Extract_named_plane of { document : string; z : int; name : string }
  | Inline_named_plane of { document : string; z : int }
  | Edit_declaration of { node : string; text : string }
  | Edit_signature of { plane : string; signature : string }

let name = function
  | Insert_cell _ -> "InsertCell" | Delete_cell _ -> "DeleteCell" | Make_blank _ -> "MakeBlank" | Make_void _ -> "MakeVoid" | Move_cell _ -> "MoveCell"
  | Swap_cells _ -> "SwapCells" | Copy_cell _ -> "CopyCell" | Edit_sentence _ -> "EditSentence" | Insert_row _ -> "InsertRow" | Delete_row _ -> "DeleteRow"
  | Insert_column _ -> "InsertColumn" | Delete_column _ -> "DeleteColumn" | Insert_plane _ -> "InsertPlane" | Delete_plane _ -> "DeletePlane"
  | Move_plane _ -> "MovePlane" | Move_layer _ -> "MoveLayer" | Rename_plane _ -> "RenamePlane" | Extract_named_plane _ -> "ExtractNamedPlane"
  | Inline_named_plane _ -> "InlineNamedPlane" | Edit_declaration _ -> "EditDeclaration" | Edit_signature _ -> "EditSignature"

(* What a command is about, which says what document it edits. *)
type subject = Document of string | Cell of string | Declaration of string | In_plane of string

let subject = function
  | Insert_plane { document; _ } | Move_layer { document; _ } | Extract_named_plane { document; _ } | Inline_named_plane { document; _ } -> Document document
  | Delete_cell { cell } | Make_blank { cell } | Make_void { cell } | Move_cell { cell; _ } | Copy_cell { cell; _ } | Edit_sentence { cell; _ } -> Cell cell
  | Swap_cells { a; _ } -> Cell a
  | Edit_declaration { node; _ } -> Declaration node
  | Insert_cell { plane; _ } | Insert_row { plane; _ } | Delete_row { plane; _ } | Insert_column { plane; _ } | Delete_column { plane; _ } | Delete_plane { plane }
  | Move_plane { plane; _ } | Rename_plane { plane; _ } | Edit_signature { plane; _ } ->
      In_plane plane

exception Edit_error of string

let refuse fmt = Printf.ksprintf (fun m -> raise (Edit_error m)) fmt

(* A sentence for one cell, as the parsers read it (docs/internals/editor-model.md §
   EditSentence). The document parser decides whether the text is exactly one cell (a
   bracket or a line break inside a text literal is data; outside one it is structure), and
   its cell text is the sentence. The sentence parser must then accept it. *)
let cell_sentence input =
  let structural = function ' ' | '\t' | '\r' | '\n' -> true | _ -> false in
  let n = String.length input in
  let rec first i = if i < n && structural input.[i] then first (i + 1) else i in
  let rec last i = if i > 0 && structural input.[i - 1] then last (i - 1) else i in
  let from = first 0 in
  let text = if from = n then "" else String.sub input from (last n - from) in
  if text = "" then refuse "a sentence is not empty: use MakeBlank";
  let parsed = Document_parser.parse (Printf.sprintf "⟦\n[%s]\n⟧\n" text) in
  let only = match parsed with Ok { volume = { plane = Inline { rows = [ { cells = [ c ]; _ } ]; _ }; _ } :: _; _ } -> c.text | _ -> None in
  match only with
  | None -> refuse "[%s] is not exactly one cell's sentence%s" text (match parsed with Error d -> ": " ^ d.message | Ok _ -> "")
  | Some t -> (
      match Sentence_parser.parse t with
      | { sentence = Some _; _ } -> t
      | { issues; _ } ->
          refuse "[%s] is not a sentence: %s" t
            (match List.find_opt (fun (i : Sentence_parser.issue) -> i.severity = Error) issues with Some i -> i.message | None -> "it does not parse"))

(* ---- One document's structure, being edited. A None in a grid is VOID inside the bounding
   rectangle: it exists only here, and [commit] refuses it. *)

type draft_plane = { pid : string; mutable pname : string option; mutable psignature : string option; pcomments : Ast.comment list; mutable cells : cell option array array }

type draft = {
  document : string;
  base : Structure.t;
  new_id : id_kind -> string;
  mutable planes : draft_plane list;
  mutable volume : slot list;
  mutable definitions : string list;
  mutable declarations : declaration list;
}

let draft document (base : Structure.t) new_id =
  let plane (_, (p : plane)) = { pid = p.id; pname = p.name; psignature = p.signature; pcomments = p.comments; cells = Array.map (Array.map Option.some) p.grid } in
  { document; base; new_id; planes = List.map plane base.planes; volume = base.volume; definitions = base.definitions; declarations = base.declarations }

let find_plane d id = List.find_opt (fun p -> p.pid = id) d.planes
let plane d id = match find_plane d id with Some p -> p | None -> refuse "plane %s does not exist" id

let find d id =
  let in_plane p =
    let found = ref None in
    Array.iteri (fun y -> Array.iteri (fun x c -> match c with Some (c : cell) when c.id = id && !found = None -> found := Some (p, x, y, c) | _ -> ())) p.cells;
    !found
  in
  List.find_map in_plane d.planes

let cell d id = match find d id with Some f -> f | None -> refuse "cell %s does not exist" id
let width p = if p.cells = [||] then 0 else Array.length p.cells.(0)
let occupied p x y = y >= 0 && y < Array.length p.cells && x >= 0 && x < Array.length p.cells.(y) && p.cells.(y).(x) <> None

(* Puts a cell at a position, growing the plane (with VOID) to reach it. *)
let put p x y c =
  if x < 0 || y < 0 || x > 4096 || y > 4096 then refuse "(%d,%d) is not a position in a plane" x y;
  let height = max (y + 1) (Array.length p.cells) and width = Array.fold_left (fun w r -> max w (Array.length r)) (max (x + 1) (width p)) p.cells in
  p.cells <- Array.init height (fun j -> Array.init width (fun i -> if j < Array.length p.cells && i < Array.length p.cells.(j) then p.cells.(j).(i) else None));
  p.cells.(y).(x) <- c

let floors_of d id = List.concat (List.mapi (fun z s -> if s.floor = Plane id then [ z ] else []) d.volume)
let insert_at i x l = List.filteri (fun j _ -> j < i) l @ (x :: List.filteri (fun j _ -> j >= i) l)
let remove_at i l = List.filteri (fun j _ -> j <> i) l

let check_name d name ~except =
  if not (U.is_name ~dash:true name) then refuse "'%s' is not a valid plane name" name;
  if List.exists (fun p -> p.pname = Some name && Some p.pid <> except) d.planes then refuse "a plane named ':%s:' already exists" name

let ids_of cells = List.concat_map (fun row -> List.filter_map (Option.map (fun (c : cell) -> c.id)) (Array.to_list row)) (Array.to_list cells)
let one_line text = U.collapse_spaces (U.trim text)

(* The name a declaration line declares: "자료 이름" or "외부 라이브러리 이름". *)
let declared_name text =
  let words = List.filter (( <> ) "") (String.split_on_char ' ' text) in
  let prefix w = let n = U.name_prefix w in if n = 0 then None else Some (String.sub w 0 n) in
  match words with
  | "자료" :: w :: _ -> prefix w
  | "외부" :: library :: w :: _ when prefix library = Some library -> Option.map (fun n -> library ^ " " ^ n) (prefix w)
  | _ -> None

(* Applies a command; the ids it created. *)
let rec apply d = function
  | Insert_cell { plane = id; x; y; sentence } ->
      let p = plane d id in
      if occupied p x y then refuse "(%d,%d) in plane %s already has a cell" x y id;
      let c = fresh d.new_id sentence in
      put p x y (Some c);
      [ c.id ]
  | Delete_cell { cell = id } -> let p, x, y, _ = cell d id in p.cells.(y).(x) <- None; []
  | Make_void { cell = id } ->
      let p, x, y, c = cell d id in
      if c.text <> None then refuse "cell %s has a sentence: only a blank cell becomes VOID (make it blank first, or delete it)" id;
      p.cells.(y).(x) <- None;
      []
  | Make_blank { cell = id } -> let p, x, y, _ = cell d id in p.cells.(y).(x) <- Some { id; node = None; text = None }; []
  | Edit_sentence { cell = id; sentence } ->
      let p, x, y, c = cell d id in
      let text = Some (cell_sentence sentence) in
      (* The same sentence keeps its statement's id; a changed one is a new statement. *)
      p.cells.(y).(x) <- Some { id; node = (if c.text = text && c.node <> None then c.node else Some (d.new_id Node_id)); text };
      []
  | Move_cell { cell = id; plane = target; x; y } ->
      let p, from_x, from_y, c = cell d id in
      let to_ = plane d target in
      if occupied to_ x y then refuse "(%d,%d) in plane %s is occupied: a move never overwrites a cell (swap with it instead)" x y target;
      p.cells.(from_y).(from_x) <- None;
      put to_ x y (Some c);
      []
  | Swap_cells { a; b } ->
      let pa, xa, ya, ca = cell d a in
      let pb, xb, yb, cb = cell d b in
      pa.cells.(ya).(xa) <- Some cb;
      pb.cells.(yb).(xb) <- Some ca;
      []
  | Copy_cell { cell = id; plane = target; x; y } ->
      let _, _, _, c = cell d id in
      let to_ = plane d target in
      if occupied to_ x y then refuse "(%d,%d) in plane %s is occupied" x y target;
      let copy = fresh d.new_id c.text (* a copy is a new cell *) in
      put to_ x y (Some copy);
      [ copy.id ]
  | Insert_row { plane = id; y } ->
      let p = plane d id in
      if y < 0 || y > Array.length p.cells then refuse "row %d is outside the plane" y;
      let row = Array.init (if p.cells = [||] then 1 else width p) (fun _ -> Some (fresh d.new_id None)) in
      p.cells <- Array.of_list (insert_at y row (Array.to_list p.cells));
      ids_of [| row |]
  | Delete_row { plane = id; y } ->
      let p = plane d id in
      if y < 0 || y >= Array.length p.cells then refuse "row %d is outside the plane" y;
      p.cells <- Array.of_list (remove_at y (Array.to_list p.cells));
      []
  | Insert_column { plane = id; x } ->
      let p = plane d id in
      if x < 0 || x > width p then refuse "column %d is outside the plane" x;
      let column = Array.map (fun _ -> Some (fresh d.new_id None)) p.cells in
      p.cells <- Array.mapi (fun y row -> Array.of_list (insert_at x column.(y) (Array.to_list row))) p.cells;
      ids_of [| column |]
  | Delete_column { plane = id; x } ->
      let p = plane d id in
      if x < 0 || x >= width p then refuse "column %d is outside the plane" x;
      p.cells <- Array.map (fun row -> Array.of_list (remove_at x (Array.to_list row))) p.cells;
      []
  | Insert_plane { z; width; height; _ } ->
      if z < 0 || z > List.length d.volume then refuse "z=%d is outside the volume" z;
      if width < 1 || height < 1 || width > 256 || height > 256 then refuse "a plane is at least 1×1";
      let id = d.new_id Plane_id in
      let cells = Array.init height (fun _ -> Array.init width (fun _ -> Some (fresh d.new_id None))) in
      d.planes <- d.planes @ [ { pid = id; pname = None; psignature = None; pcomments = []; cells } ];
      d.volume <- insert_at z { floor = Plane id; comments = [] } d.volume;
      id :: ids_of cells
  | Delete_plane { plane = id } ->
      let p = plane d id in
      (match p.pname with
      | None -> d.volume <- List.filter (fun s -> s.floor <> Plane id) d.volume
      | Some name ->
          let placed = floors_of d id in
          if placed <> [] then
            refuse "':%s:' is placed on floor%s %s: remove the placements first" name (if List.length placed > 1 then "s" else "") (String.concat ", " (List.map string_of_int placed));
          d.definitions <- List.filter (( <> ) id) d.definitions);
      d.planes <- List.filter (fun q -> q.pid <> id) d.planes;
      []
  | Move_plane { plane = id; z } -> (
      match floors_of d id with
      | [ from ] -> apply d (Move_layer { document = d.document; from; to_ = z })
      | floors -> refuse "plane %s is on %d floors: move a floor with MoveLayer" id (List.length floors))
  | Move_layer { from; to_; _ } ->
      let n = List.length d.volume in
      if from < 0 || from >= n || to_ < 0 || to_ >= n then refuse "a floor index is outside the volume";
      let slot = List.nth d.volume from in
      d.volume <- insert_at to_ slot (remove_at from d.volume);
      []
  | Rename_plane { plane = id; name } ->
      let p = plane d id in
      if p.pname = None then refuse "plane %s is an inline floor: it has no name (extract it first)" id;
      check_name d name ~except:(Some id);
      p.pname <- Some name (* its placements follow: they refer to the plane, not to the name *);
      []
  | Extract_named_plane { z; name; _ } ->
      let p = plane d (placed d z) in
      Option.iter (refuse "floor z=%d is already the named plane ':%s:'" z) p.pname;
      check_name d name ~except:None;
      (* The same plane and the same cells, now named; the floor becomes a placement. *)
      p.pname <- Some name;
      d.definitions <- d.definitions @ [ p.pid ];
      []
  | Inline_named_plane { z; _ } ->
      let named = plane d (placed d z) in
      if named.pname = None then refuse "floor z=%d is already inline" z;
      (* Copies: the named plane may be placed on other floors too. *)
      let id = d.new_id Plane_id in
      let cells = Array.map (Array.map (fun c -> Some (fresh d.new_id (Option.bind c (fun (c : cell) -> c.text))))) named.cells in
      d.planes <- d.planes @ [ { pid = id; pname = None; psignature = None; pcomments = []; cells } ];
      let slot = List.nth d.volume z in
      let place comments = d.volume <- List.mapi (fun i s -> if i = z then { floor = Plane id; comments } else s) d.volume in
      place slot.comments;
      if named.psignature = None && floors_of d named.pid = [] then begin
        (* Its last placement: the definition goes, and its comments stay with the floor. *)
        place (slot.comments @ named.pcomments);
        d.definitions <- List.filter (( <> ) named.pid) d.definitions;
        d.planes <- List.filter (fun q -> q.pid <> named.pid) d.planes
      end;
      id :: ids_of cells
  | Edit_signature { plane = id; signature } ->
      let p = plane d id in
      if p.psignature = None then refuse "plane %s is not callable: it has no signature" id;
      let signature = one_line signature in
      if (not (String.starts_with ~prefix:"(" signature)) || U.contains ~sub:"⟦" signature || U.contains ~sub:"⟧" signature then
        refuse "a signature is written '(이름: 타입, …) → 타입'";
      p.psignature <- Some signature;
      []
  | Edit_declaration { node; text } ->
      let old = match List.find_opt (fun (x : declaration) -> x.node = node) d.declarations with Some x -> x | None -> refuse "declaration %s does not exist" node in
      let text = one_line text in
      let name = match declared_name text with Some n -> n | None -> refuse "a declaration is one line: '자료 이름 = …' or '외부 라이브러리 이름 …'" in
      let node = if text = old.text then old.node else d.new_id Node_id in
      d.declarations <- List.map (fun x -> if x == old then { old with name; text; node } else x) d.declarations;
      []

(* The plane on a floor. *)
and placed d z = match if z < 0 then None else List.nth_opt d.volume z with Some { floor = Plane id; _ } -> id | _ -> refuse "there is no floor z=%d" z

(* The structure, if it is one: rows and columns emptied by the edit are removed, and every
   plane must then be a non-empty rectangle with no hole. *)
let commit d : Structure.t =
  let finish p =
    let rows = List.filter (Array.exists (( <> ) None)) (Array.to_list p.cells) in
    let width = List.fold_left (fun w r -> max w (Array.length r)) 0 rows in
    let at r x = if x < Array.length r then r.(x) else None in
    let keep = List.filter (fun x -> List.exists (fun r -> at r x <> None) rows) (List.init width Fun.id) in
    match (rows, p.pname) with
    | [], None ->
        if floors_of d p.pid <> [] then refuse "the edit leaves floor %s with no cells: delete the plane instead" p.pid;
        None
    | [], Some name -> refuse "the edit leaves ':%s:' with no cells" name
    | _ ->
        let solid = function
          | Some c -> c
          | None -> refuse "the edit leaves a hole in plane %s: planes are rectangles (use MakeBlank, or fill the gap)" (match p.pname with Some n -> ":" ^ n ^ ":" | None -> p.pid)
        in
        let grid = Array.of_list (List.map (fun r -> Array.of_list (List.map (fun x -> solid (at r x)) keep)) rows) in
        Some (p.pid, { id = p.pid; name = p.pname; signature = p.psignature; comments = p.pcomments; grid })
  in
  let planes = List.filter_map finish d.planes in
  (* Inline planes are on exactly one floor; named planes are definitions. *)
  let placed =
    List.fold_left
      (fun seen s ->
        match s.floor with
        | Missing _ -> seen
        | Plane id ->
            let p = match List.assoc_opt id planes with Some p -> p | None -> refuse "a floor refers to plane %s, which no longer exists" id in
            if p.name = None && List.mem id seen then refuse "inline plane %s is on two floors" id;
            id :: seen)
      [] d.volume
  in
  let definitions = List.filter (fun id -> List.mem_assoc id planes) d.definitions in
  List.iter
    (fun (id, (p : plane)) ->
      match p.name with
      | Some name -> if not (List.mem id definitions) then refuse "named plane ':%s:' is not in the ※ section" name
      | None -> if not (List.mem id placed) then refuse "inline plane %s is not on any floor" id)
    planes;
  let rec twice = function [] -> () | n :: rest -> if List.mem n rest then refuse "two planes are named ':%s:'" n else twice rest in
  twice (List.filter_map (fun (_, (p : plane)) -> p.name) planes);
  { d.base with volume = d.volume; planes; definitions; declarations = d.declarations }
