(* The editor-facing program model (docs/internals/editor-model.md). It owns documents and their
   identities, applies edits as transactions, keeps an exact undo history of immutable
   snapshots, and answers questions by asking the compiler and runtime. It never parses
   Korean, checks types or runs time itself. *)

open Y3_syntax
open Y3_semantics
module A = Ast
module S = Structure
module C = Commands
module B = Y3_compiler.Bytecode
module J = Y3_json.Json

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt
let refuse = C.refuse

(* ---- Positions → elements, and elements → spans, for one document at one revision. *)

type element =
  | Cell of string
  | Plane of string  (** a plane's brackets, or a named plane's head *)
  | Reference of { floor : int; plane : string option }  (** ⟦ :name: ⟧ *)
  | Declaration of string
  | Comment
  | Manifest

type source_map = { by_line : (int, (element * A.span) list) Hashtbl.t  (** in source order *); cells : (string, A.span) Hashtbl.t; planes : (string, A.span) Hashtbl.t }

type document = {
  id : string;
  module_ : string;
  path : string option;
  projection : Y3_format.Projection.t;
  text : string;  (** the current source text *)
  structure : S.t;  (** identities, aligned with [ast] *)
  ast : A.document;  (** the last text that parsed, with identities attached *)
  broken : Diagnostic.t list option;  (** the current text does not parse *)
  map : source_map Lazy.t;
}

let source_map (ast : A.document) (structure : S.t) =
  let elements = ref [] and cells = Hashtbl.create 64 and planes = Hashtbl.create 8 in
  let add e span = elements := (e, span) :: !elements in
  let comments = List.iter (fun (c : A.comment) -> add Comment c.span) in
  let plane id (p : A.inline_plane) =
    List.iter
      (fun (r : A.row) ->
        List.iter (fun (c : A.cell) -> Option.iter (fun (ids : Ids.cell) -> Hashtbl.replace cells ids.cell c.span; add (Cell ids.cell) c.span) c.ids) r.cells)
      p.rows;
    add (Plane id) p.span
  in
  Option.iter (fun (f : A.front_matter) -> add Manifest f.span) ast.front_matter;
  List.iteri
    (fun z (slot : A.plane_slot) ->
      comments slot.comments;
      let id = Option.bind (List.nth_opt structure.volume z) S.plane_of in
      match (slot.plane, id) with
      | Ref r, _ -> add (Reference { floor = z; plane = id }) r.span
      | Inline p, Some id -> plane id p; Hashtbl.replace planes id p.span
      | Inline _, None -> ())
    ast.volume;
  Option.iter
    (fun (a : A.appendix) ->
      comments a.comments;
      List.iteri
        (fun i (d : A.declaration) -> comments d.comments; Option.iter (fun (x : S.declaration) -> add (Declaration x.node) d.span) (List.nth_opt structure.declarations i))
        a.declarations;
      List.iteri
        (fun i (d : A.definition) ->
          comments d.comments;
          Option.iter (fun id -> plane id d.plane; Hashtbl.replace planes id d.span; add (Plane id) d.span) (List.nth_opt structure.definitions i))
        a.definitions)
    ast.appendix;
  comments ast.trailing_comments;
  let by_line = Hashtbl.create 64 in
  (* Newest first, so that each line's list comes out in source order. *)
  List.iter
    (fun ((_, (span : A.span)) as e) -> for l = span.start.line to span.end_.line do Hashtbl.replace by_line l (e :: Option.value (Hashtbl.find_opt by_line l) ~default:[]) done)
    !elements;
  { by_line; cells; planes }

let contains (s : A.span) line column = compare (line, column) (s.start.line, s.start.column) >= 0 && compare (line, column) (s.end_.line, s.end_.column) < 0

(* The innermost element containing a position: a cell before its plane. *)
let element_in map line column =
  let here = List.filter (fun (_, span) -> contains span line column) (Option.value (Hashtbl.find_opt map.by_line line) ~default:[]) in
  match List.find_opt (fun (e, _) -> match e with Plane _ | Manifest -> false | _ -> true) here with Some e -> Some e | None -> List.nth_opt here 0

(* ---- State. *)

type snapshot = { revision : string; docs : (string * document) list }

(* A diagnostic, tied to the model: which document, revision and element it is about. *)
type diagnostic = {
  code : string;
  severity : Diagnostic.severity;
  message : string;
  revision : string;
  document : string;
  span : A.span;
  path : string option;  (** another file it is about: a module outside the model *)
  cell : string option;
  plane : string option;
  node : string option;
}

(* One build of one document at one revision: the pipeline's products. *)
type build = {
  revision : string;
  document : string;
  diagnostics : diagnostic list;
  program : Program.t option;
  manifest : Y3_space.Manifest.t option;
  artifact : string option Lazy.t;  (** bytecode stamped with the revision *)
  loaded : B.loaded option Lazy.t;
}

type run = { revision : string; document : string; result : Y3_runtime.Core.result }

type t = {
  mutable snapshot : snapshot;
  mutable past : snapshot list;
  mutable future : snapshot list;
  mutable counter : int;
  nonce : string;  (** makes ids distinct between sessions; fixed in tests *)
  reserved : (string, unit) Hashtbl.t;
  resolve : (string -> string option -> Program.resolved option) option;  (** modules that are not open in the model *)
  libraries : (string -> string option) option;
  mutable builds : build list;  (** newest first *)
  mutable index : (string * (string, document * S.plane * int * int * S.cell) Hashtbl.t) option;  (** cells by id, for one revision *)
}

(* How many builds are kept: an undo or redo finds its build again. *)
let kept_builds = 16

let next m prefix =
  let rec go () =
    m.counter <- m.counter + 1;
    let id = Printf.sprintf "%s%s.%d" prefix m.nonce m.counter in
    if Hashtbl.mem m.reserved id then go () else id
  in
  go ()

let new_id m = function S.Cell_id -> next m "c:" | Plane_id -> next m "p:" | Node_id -> next m "n:"

let create ?nonce ?resolve ?libraries () =
  let nonce = match nonce with Some n -> n | None -> let state = Random.State.make_self_init () in String.init 6 (fun _ -> "0123456789abcdefghijklmnopqrstuvwxyz".[Random.State.int state 36]) in
  let m = { snapshot = { revision = ""; docs = [] }; past = []; future = []; counter = 0; nonce; reserved = Hashtbl.create 64; resolve; libraries; builds = []; index = None } in
  m.snapshot <- { revision = next m "r:"; docs = [] };
  m

let revision m = m.snapshot.revision
let docs m = List.map snd m.snapshot.docs
let documents m = List.map fst m.snapshot.docs
let doc m id = match List.assoc_opt id m.snapshot.docs with Some d -> d | None -> error "document %s is not open" id
let is_current m revision = revision = m.snapshot.revision
let can_undo m = m.past <> []
let can_redo m = m.future <> []

let commit m docs ~history =
  if history then begin
    m.past <- m.snapshot :: m.past;
    m.future <- [] (* a new edit after undo discards the redo branch *)
  end
  else begin
    (* Opening or closing starts a new edit history. *)
    m.past <- [];
    m.future <- []
  end;
  m.snapshot <- { revision = next m "r:"; docs }

let replace m (d : document) = List.map (fun (id, old) -> (id, if id = d.id then d else old)) m.snapshot.docs
let with_source d text structure ast broken = { d with text; structure; ast; broken; map = lazy (source_map ast structure) }

let attached d text structure ast =
  let structure, ast = S.attach structure ast ~document:d.id ~module_:d.module_ in
  with_source d text structure ast None

(* ---- The identity sidecar: internal JSON, versioned, so ids survive between sessions. *)

let sidecar_magic = "Y3MODEL"

let sidecar m id =
  let d = doc m id in
  let comments = J.list Y3_json.Syntax_json.comment in
  let cell (c : S.cell) = J.obj [ ("id", J.str c.id); ("node", J.opt J.str c.node); ("text", J.opt J.str c.text) ] in
  let plane (_, (p : S.plane)) =
    J.obj
      [ ("id", J.str p.id); ("name", J.opt J.str p.name); ("signature", J.opt J.str p.signature); ("comments", comments p.comments);
        ("grid", J.list (fun r -> J.list cell (Array.to_list r)) (Array.to_list p.grid)) ]
  in
  let slot (s : S.slot) = J.obj [ (match s.floor with Plane id -> ("plane", J.str id) | Missing name -> ("missing", J.str name)); ("comments", comments s.comments) ] in
  let declaration (x : S.declaration) = J.obj [ ("node", J.str x.node); ("name", J.str x.name); ("text", J.str x.text); ("comments", comments x.comments) ] in
  let s = d.structure in
  let structure =
    J.obj
      [ ("frontMatter", J.opt J.str s.front_matter); ("volume", J.list slot s.volume); ("planes", J.obj [ ("map", J.list plane s.planes) ]); ("definitions", J.list J.str s.definitions);
        ("appendix", J.opt (fun c -> J.obj [ ("comments", comments c) ]) s.appendix); ("declarations", J.list declaration s.declarations); ("trailing", comments s.trailing) ]
  in
  let data = J.obj [ ("magic", J.str sidecar_magic); ("version", J.int 1); ("document", J.str d.id); ("module", J.str d.module_); ("path", J.opt J.str d.path); ("structure", structure) ] in
  Printf.sprintf "%s 1\n%s\n" sidecar_magic (J.to_text data)

(* A sidecar is input: its structure is checked for shape before any id is trusted. *)
let read_sidecar text =
  let header, body = match String.index_opt text '\n' with Some i -> (String.sub text 0 i, String.sub text (i + 1) (String.length text - i - 1)) | None -> ("", text) in
  if header <> sidecar_magic ^ " 1" then error "not a version 1 identity sidecar";
  let raw = try Y3_json.Json.read body with Y3_json.Json.Malformed -> error "the identity sidecar is not valid JSON" in
  let bad () = error "a malformed identity sidecar" in
  let get k j = match J.field k j with Some v -> v | None -> bad () in
  let text k j = match get k j with `String s -> s | _ -> bad () in
  let id k j = match text k j with "" -> bad () | s -> s in
  let optional k j = match get k j with `Null -> None | `String s -> Some s | _ -> bad () in
  let list read : J.t -> _ list = function `List l -> List.map read l | _ -> bad () in
  let comment j : A.comment = { text = text "text" j; span = Option.value (Option.bind (J.field "span" j) B.read_span) ~default:S.no_span } in
  let comments j = list comment (get "comments" j) in
  let cell j : S.cell =
    let c : S.cell = { id = id "id" j; node = optional "node" j; text = optional "text" j } in
    if (c.node = None) <> (c.text = None) || c.node = Some "" then bad ();
    c
  in
  let plane j : string * S.plane =
    let p : S.plane =
      { id = id "id" j; name = optional "name" j; signature = optional "signature" j; comments = comments j; grid = Array.of_list (list (fun r -> Array.of_list (list cell r)) (get "grid" j)) }
    in
    if p.name = Some "" then bad ();
    (p.id, p)
  in
  if J.field "magic" raw <> Some (`String sidecar_magic) || J.field "version" raw <> Some (`Int 1) then bad ();
  let document = text "document" raw and module_ = text "module" raw in
  let s = get "structure" raw in
  let planes = list plane (get "map" (get "planes" s)) in
  let known id = if List.mem_assoc id planes then id else bad () in
  let slot j : S.slot = { floor = (match J.field "plane" j with Some (`String p) -> Plane (known p) | Some _ -> bad () | None -> Missing (id "missing" j)); comments = comments j } in
  let structure : S.t =
    { front_matter = optional "frontMatter" s; volume = list slot (get "volume" s); planes; definitions = list (function `String d -> known d | _ -> bad ()) (get "definitions" s);
      appendix = (match get "appendix" s with `Null -> None | j -> Some (comments j));
      declarations = list (fun j : S.declaration -> { node = id "node" j; name = text "name" j; text = text "text" j; comments = comments j }) (get "declarations" s);
      trailing = list comment (get "trailing" s) }
  in
  (document, module_, (match J.field "path" raw with Some (`String p) -> Some p | _ -> None), structure)

let reserve_ids m (document, module_, _, (s : S.t)) =
  let keep id = Hashtbl.replace m.reserved id () in
  keep document;
  keep module_;
  List.iter (fun (id, (p : S.plane)) -> keep id; Array.iter (Array.iter (fun (c : S.cell) -> keep c.id; Option.iter keep c.node)) p.grid) s.planes;
  List.iter (fun (d : S.declaration) -> keep d.node) s.declarations

(* ---- Lifecycle. *)

(* Opens a document: a new document and module id, unless a sidecar brings them back (its
   identities are then reconciled with the text, as for a raw edit). *)
let open_ m ?path ?sidecar ?(projection = Y3_format.Projection.Perspective) text =
  let saved = Option.map read_sidecar sidecar in
  Option.iter (reserve_ids m) saved;
  let id = match saved with Some (d, _, _, _) -> d | None -> next m "d:" in
  if List.mem_assoc id m.snapshot.docs then error "document %s is already open" id;
  let module_ = match saved with Some (_, x, _, _) -> x | None -> next m "m:" in
  let path = match (path, saved) with Some p, _ -> Some p | None, Some (_, _, p, _) -> p | None, None -> None in
  let empty : A.document = { front_matter = None; volume = []; appendix = None; trailing_comments = [] } in
  let nothing = S.of_ast empty (new_id m) in
  let blank = { id; module_; path; projection; text; structure = nothing; ast = empty; broken = None; map = lazy (source_map empty nothing) } in
  let d =
    match Document_parser.parse text with
    | Error d -> { blank with broken = Some [ d ] }
    | Ok ast -> attached blank text (match saved with Some (_, _, _, old) -> S.reconcile old ast (new_id m) | None -> S.of_ast ast (new_id m)) ast
  in
  commit m (m.snapshot.docs @ [ (id, d) ]) ~history:false;
  id

let close m id = ignore (doc m id); commit m (List.remove_assoc id m.snapshot.docs) ~history:false

(* ---- Source maps and places. *)

let element_at m id line column = let d = doc m id in if d.broken <> None then None else element_in (Lazy.force d.map) line column

let locate m id =
  let index =
    match m.index with
    | Some (revision, index) when revision = m.snapshot.revision -> index
    | _ ->
        let index = Hashtbl.create 256 in
        List.iter (fun d -> List.iter (fun (_, (p : S.plane)) -> Array.iteri (fun y -> Array.iteri (fun x (c : S.cell) -> Hashtbl.replace index c.id (d, p, x, y, c))) p.grid) d.structure.planes) (docs m);
        m.index <- Some (m.snapshot.revision, index);
        index
  in
  Hashtbl.find_opt index id

let has_cell m id = locate m id <> None
let find_plane m id = List.find_map (fun d -> Option.map (fun p -> (d, p)) (List.assoc_opt id d.structure.planes)) (docs m)
let floors_of (d : document) id = List.concat (List.mapi (fun z s -> if S.plane_of s = Some id then [ z ] else []) d.structure.volume)

(* ---- Builds and runs. *)

let posix_dir p = match String.rindex_opt p '/' with Some i -> String.sub p 0 i | None -> ""

let normalize p =
  let step out = function "" | "." -> out | ".." -> ( match out with [] -> [] | _ :: rest -> rest) | part -> part :: out in
  String.concat "/" (List.rev (List.fold_left step [] (String.split_on_char '/' p)))

(* The open document a path names, from another document. *)
let open_at m from spec = let target = normalize (posix_dir from ^ "/" ^ spec) in List.find_opt (fun (d : document) -> Option.map normalize d.path = Some target) (docs m)

(* Imports resolve against the documents open in the model (with their identities), then the
   model's own resolver. *)
let resolver m spec from =
  match open_at m (Option.value from ~default:"") spec with
  | Some ({ broken = None; path = Some path; _ } as d) -> Some { Program.path; source = d.text; ast = Some d.ast }
  | _ -> Option.bind m.resolve (fun r -> r spec from)

let cell_ids m id : Ids.cell =
  match locate m id with Some (d, p, _, _, c) -> { document = d.id; module_ = d.module_; plane = p.id; cell = id; node = c.node } | None -> error "cell %s does not exist" id

let adapt m (d : document) (x : Diagnostic.t) =
  let base = { code = x.code; severity = x.severity; message = x.message; revision = revision m; document = d.id; span = x.span; path = None; cell = None; plane = None; node = None } in
  if x.path <> None && x.path <> d.path then { base with path = x.path }
  else if d.broken <> None then base
  else
    match Option.map fst (element_in (Lazy.force d.map) x.span.start.line x.span.start.column) with
    | Some (Cell id) -> let ids = cell_ids m id in { base with cell = Some id; plane = Some ids.plane; node = ids.node }
    | Some (Plane id) -> { base with plane = Some id }
    | Some (Reference r) -> { base with plane = r.plane }
    | Some (Declaration node) -> { base with node = Some node }
    | Some (Comment | Manifest) | None -> base

(* A document as the compiler reads it, with the identities of its cells. *)
let loaded m id : Y3_container.Document.t =
  let d = doc m id in
  match d.broken with Some diagnostics -> { ast = None; space = None; manifest = None; diagnostics } | None -> Y3_container.Document.load_parsed d.ast

let build m id =
  match List.find_opt (fun (b : build) -> b.revision = revision m && b.document = id) m.builds with
  | Some b -> b
  | None ->
      let d = doc m id in
      let finish raw program manifest artifact =
        let artifact = lazy (artifact ()) in
        let loaded = lazy (Option.map B.load_text (Lazy.force artifact)) in
        let b = { revision = revision m; document = id; diagnostics = List.map (adapt m d) raw; program; manifest; artifact; loaded } in
        m.builds <- b :: List.filteri (fun i _ -> i < kept_builds) m.builds;
        b
      in
      let nothing () = None in
      match d.broken with
      | Some raw -> finish raw None None nothing
      | None -> (
          let l = Y3_container.Document.load_parsed d.ast in
          match (l.space, l.manifest) with
          | Some space, Some manifest ->
              let program, diagnostics = Program.compile_program ~options:{ path = d.path; resolve = Some (resolver m); libraries = m.libraries } d.ast space in
              let raw = l.diagnostics @ diagnostics in
              let errors = List.exists (fun (x : Diagnostic.t) -> x.severity = Error) raw in
              let revision = revision m in
              let artifact () =
                match program with
                | Some p when Array.length p.main.space.layers > 0 && not errors -> Some (B.build ~revision p manifest ~module_:(Option.value manifest.name ~default:"main"))
                | _ -> None
              in
              finish raw program (Some manifest) artifact
          | _, manifest -> finish l.diagnostics None manifest nothing)

(* Runs the current build on the VM, or with the reference interpreter ([`Hir]). *)
let run ?(engine = `Vm) ?max_steps ?host ?replay m id =
  let b = build m id in
  match (b.program, b.manifest) with
  | Some program, Some manifest ->
      let result =
        match if engine = `Vm then Lazy.force b.loaded else None with
        | Some loaded -> Y3_compiler.Vm.run ?max_steps ?host ?replay loaded
        | None -> Y3_runtime.Interpreter.run ?max_steps ?host ?replay program manifest
      in
      { revision = b.revision; document = id; result }
  | _ -> error "document %s does not compile" id

(* ---- HIR and MIR, by cell. *)

(* A statement or expression and everything inside it, with ids: the statement's own, then
   "<statement>/<i>/<j>…" by child position. *)
type item = Stmt of Hir.stmt | Expr of Hir.expr
type hir_node = { id : string; cell : string; parent : string option; item : item }

let hir_nodes stmt cell id =
  let rec go item id parent =
    let children =
      match item with
      | Stmt ({ s = Branch { then_; _ }; _ } as s) -> Stmt then_ :: List.map (fun e -> Expr e) (Hir.stmt_children s)
      | Stmt s -> List.map (fun e -> Expr e) (Hir.stmt_children s)
      | Expr e -> List.map (fun e -> Expr e) (Hir.expr_children e)
    in
    { id; cell; parent; item } :: List.concat (List.mapi (fun i c -> go c (Printf.sprintf "%s/%d" id i) (Some id)) children)
  in
  go (Stmt stmt) id None

let bodies (p : Program.t) = p.main :: List.map (fun (_, (q : Program.procedure)) -> q.body) p.procedures

(* Every statement of a document's current build, with its cell. A plane placed on several
   floors compiles once for each; the last one stands for the cell. *)
let statements m id =
  match (build m id).program with
  | None -> []
  | Some p ->
      let last = Hashtbl.create 64 in
      let own = List.concat_map (fun (b : Program.body) -> List.filter_map (fun (_, (s : Hir.stmt)) -> match s.at.ids with Some ids when ids.document = id -> Some (ids.cell, s) | _ -> None) b.cells) (bodies p) in
      List.iter (fun (cell, s) -> Hashtbl.replace last cell s) own;
      List.filter_map (fun (cell, _) -> match Hashtbl.find_opt last cell with Some s -> Hashtbl.remove last cell; Some (cell, s) | None -> None) own

let hir_nodes_for_cell m cell =
  let ids = cell_ids m cell in
  match (List.assoc_opt cell (statements m ids.document), ids.node) with Some stmt, Some node -> hir_nodes stmt cell node | _ -> []

let hir_node m id =
  let root = List.hd (String.split_on_char '/' id) in
  let of_document d =
    List.find_map
      (fun (cell, (s : Hir.stmt)) -> if Option.bind s.at.ids (fun ids -> ids.Ids.node) = Some root then List.find_opt (fun n -> n.id = id) (hir_nodes s cell root) else None)
      (statements m d)
  in
  List.find_map of_document (documents m)

(* MIR instructions ("<block>:<index>") with the cell each was compiled from. *)
type instruction = { iid : string; op : string; ids : Ids.cell }

let instructions m id =
  match Lazy.force (build m id).loaded with
  | None -> []
  | Some { executable = exe; _ } ->
      let of_block (b : Y3_compiler.Mir.block) =
        match exe.nodes.(b.node).ids with Some ids -> List.mapi (fun i o -> { iid = Printf.sprintf "%d:%d" b.id i; op = B.op_name o; ids }) b.ops | None -> []
      in
      List.concat_map of_block (Array.to_list exe.blocks)

(* The editor's id of a compiled callable plane ("main.제곱", "기하.넓이"): read from its
   cells' identities, never guessed from names. *)
let callable_plane (p : Program.t) callee =
  match List.assoc_opt callee p.procedures with
  | None -> None
  | Some q -> Option.bind (Option.bind (Y3_space.Volume.lookup q.body.space 0 0 0) (fun c -> c.ids)) (fun ids -> Some ids.Ids.plane)

let rec called_plane (s : Hir.stmt) = match s.s with Call_plane { plane; _ } -> Some plane | Branch { then_; _ } -> called_plane then_ | _ -> None

(* Cells whose statement calls this callable plane, in every open document's build. *)
let references_to_plane m plane =
  let of_document id =
    match (build m id).program with
    | None -> []
    | Some p ->
        List.concat_map
          (fun (b : Program.body) ->
            List.filter_map
              (fun (_, (s : Hir.stmt)) -> match called_plane s with Some callee when callable_plane p callee = Some plane -> Option.map (fun (ids : Ids.cell) -> ids.cell) s.at.ids | _ -> None)
              b.cells)
          (bodies p)
  in
  Y3_runtime.Core.dedup (List.concat_map of_document (documents m))

(* ---- Edits. Each is a transaction: it applies completely or not at all. *)

(* A structure as text, and that text's parse with the identities attached. *)
let serialize (d : document) structure =
  try
    let structure = S.canonical_order structure in
    let text = Y3_format.Formatter.format ~projection:d.projection (S.to_ast structure) in
    match Document_parser.parse text with Ok ast -> attached d text structure ast | Error e -> refuse "the edit does not produce a valid document: %s" e.message
  with S.Error m -> refuse "%s" m

(* The document a command edits: one already being edited in this transaction, or an open
   one. *)
let owner m drafts command =
  let missing id = refuse "%s: %s does not exist" (C.name command) id in
  let opened id holds = match List.find_opt holds (docs m) with Some d -> d.id | None -> missing id in
  match C.subject command with
  | Document id -> id
  | Cell id -> (
      match List.find_opt (fun (d : C.draft) -> C.find d id <> None) drafts with Some d -> d.document | None -> opened id (fun d -> S.find_cell d.structure id <> None))
  | Declaration node -> opened node (fun d -> List.exists (fun (x : S.declaration) -> x.node = node) d.structure.declarations)
  | In_plane id -> opened id (fun d -> List.mem_assoc id d.structure.planes)

let apply m commands =
  let drafts = ref [] in
  let draft_for id =
    match List.find_opt (fun (d : C.draft) -> d.document = id) !drafts with
    | Some d -> d
    | None ->
        let d = doc m id in
        if d.broken <> None then refuse "document %s does not parse: fix its text before a structural edit" id;
        let draft = C.draft id d.structure (new_id m) in
        drafts := !drafts @ [ draft ];
        draft
  in
  let one command =
    let d = draft_for (owner m !drafts command) in
    (match command with
    | (Move_cell { plane; _ } | Copy_cell { plane; _ }) when C.find_plane d plane = None -> refuse "%s: plane %s is not in the same document" (C.name command) plane
    | Swap_cells { b; _ } when C.find d b = None -> refuse "SwapCells: both cells must be in the same document"
    | Delete_plane { plane } -> (
        (* A callable plane that something still calls cannot be deleted. *)
        match List.assoc_opt plane (doc m d.document).structure.planes with
        | Some { signature = Some _; name = Some name; _ } ->
            let callers = List.length (references_to_plane m plane) in
            if callers > 0 then refuse "':%s:' is still called from %d cell(s): remove the calls first" name callers
        | _ -> ())
    | _ -> ());
    C.apply d command
  in
  let created = List.concat_map one commands in
  let edited = List.map (fun (d : C.draft) -> (d.document, serialize (doc m d.document) (C.commit d))) !drafts in
  commit m (List.map (fun (id, d) -> (id, Option.value (List.assoc_opt id edited) ~default:d)) m.snapshot.docs) ~history:true;
  created

(* A raw text edit: the text is parsed and its identities reconciled with the old ones. *)
let set_text m id text =
  let old = doc m id in
  let d =
    match Document_parser.parse text with
    | Error e -> { old with text; broken = Some [ e ] }
    | Ok ast -> attached old text (S.reconcile old.structure ast (new_id m)) ast
  in
  commit m (replace m d) ~history:true

(* Canonical formatting. Identity is the model's: formatting re-renders the same cells. *)
let format ?projection m id =
  let old = doc m id in
  if old.broken <> None then refuse "document %s does not parse: it cannot be formatted" id;
  commit m (replace m (serialize { old with projection = Option.value projection ~default:old.projection } old.structure)) ~history:true

(* Writes the current state in another notation: the same cells, so the same revision, and no
   step of its own in the history. *)
let restyle m id text =
  let d = doc m id in
  match Document_parser.parse text with
  | Error e -> refuse "the document cannot be written that way: %s" e.message
  | Ok ast ->
      let d = try attached d text d.structure ast with S.Error reason -> refuse "%s" reason in
      m.snapshot <- { m.snapshot with docs = replace m d };
      m.index <- None;
      m.builds <- List.filter (fun (b : build) -> b.revision <> revision m) m.builds

let undo m =
  match m.past with
  | [] -> false
  | previous :: past -> m.future <- m.snapshot :: m.future; m.past <- past; m.snapshot <- previous; true

let redo m =
  match m.future with
  | [] -> false
  | next :: future -> m.past <- m.snapshot :: m.past; m.future <- future; m.snapshot <- next; true

(* ---- Queries. *)

type plane_kind = Floor | Named | Callable

let plane_kind (p : S.plane) = match (p.name, p.signature) with None, _ -> Floor | Some _, None -> Named | Some _, Some _ -> Callable

type plane_view = { plane : S.plane; document : string; kind : plane_kind; width : int; height : int; floors : int list  (** where it is placed *); span : A.span option }

let plane m id =
  match find_plane m id with
  | None -> error "plane %s does not exist" id
  | Some (d, p) ->
      { plane = p; document = d.id; kind = plane_kind p; width = (if p.grid = [||] then 0 else Array.length p.grid.(0)); height = Array.length p.grid; floors = floors_of d id;
        span = (if d.broken <> None then None else Hashtbl.find_opt (Lazy.force d.map).planes id) }

type cell_view = { cell : S.cell; ids : Ids.cell; x : int; y : int; cfloors : int list; cspan : A.span option }

let cell m id =
  match locate m id with
  | None -> error "cell %s does not exist" id
  | Some (d, p, x, y, c) ->
      { cell = c; ids = cell_ids m id; x; y; cfloors = floors_of d p.id; cspan = (if d.broken <> None then None else Hashtbl.find_opt (Lazy.force d.map).cells id) }

(* The cell at a position of a plane; None for VOID. *)
let cell_at m id x y =
  match find_plane m id with
  | None -> error "plane %s does not exist" id
  | Some (_, p) -> if y >= 0 && y < Array.length p.grid && x >= 0 && x < Array.length p.grid.(y) then Some p.grid.(y).(x).id else None

let cell_at_source m id line column = match element_at m id line column with Some (Cell c, _) -> Some c | _ -> None

type module_view = { mid : string; mdocument : string; mname : string option; imports : (string * string * string option) list  (** alias, spec, the open module *) }

let module_ m id =
  match List.find_opt (fun d -> d.module_ = id) (docs m) with
  | None -> error "module %s is not open" id
  | Some d ->
      let manifest = if d.broken <> None then None else (Y3_container.Document.load_parsed d.ast).manifest in
      let import (alias, spec) = (alias, spec, Option.map (fun d -> d.module_) (open_at m (Option.value d.path ~default:"") spec)) in
      { mid = id; mdocument = d.id; mname = Option.bind manifest (fun x -> x.name); imports = (match manifest with Some x -> List.map import x.imports | None -> []) }
