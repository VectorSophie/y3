(* Open documents, for a host that edits: each is a live editor model, so that a cell keeps its
   identity, and the history its steps, from one edit to the next. Every change answers with
   the new text and what the program now looks like. *)

open Y3_json
open Y3_editor
module Program = Y3_semantics.Program

type entry = { model : Model.t; document : string; options : Program.options }

let entries : (int, entry) Hashtbl.t = Hashtbl.create 4
let next = ref 0
let text = Json.get_string
let optional k j = match Json.field k j with Some (`String s) -> Some s | _ -> None

(* ---- Actions, as a host sends them. *)

let action j : Spatial.action =
  let bad what = invalid_arg ("a malformed action: " ^ what) in
  let number k j = match Json.field k j with Some (`Int i) -> i | _ -> bad k in
  let where k : Spatial.where = match Json.field k j with Some w -> { plane = text "plane" w; x = number "x" w; y = number "y" w } | None -> bad k in
  match text "kind" j with
  | "move" -> Move { from = where "from"; to_ = where "to"; swap = Json.field "swap" j = Some (`Bool true) }
  | "sentence" -> Sentence { at = where "at"; sentence = text "sentence" j }
  | "blank" -> Blank (where "at")
  | "void" -> Void (where "at")
  | "insert" -> Insert { at = where "at"; sentence = optional "sentence" j }
  | "floor" -> Floor { from = number "from" j; to_ = number "to" j }
  | k -> bad k

let edited model document j =
  match Spatial.apply model document (action (match Json.field "action" j with Some a -> a | None -> invalid_arg "an edit needs an action")) with
  | summary -> Ok [ ("source", Json.str (Model.doc model document).text); ("summary", Json.str summary) ]
  | exception Spatial.Refused { reason; occupied } -> Error (Json.obj (("refused", Json.str reason) :: Json.some "occupied" Json.str occupied))

(* One edit of a text that is not open. *)
let edit j =
  let model = Model.create () in
  let document = Model.open_ model ?path:(optional "path" j) (text "source" j) in
  match edited model document j with Ok fields -> Json.obj fields | Error refusal -> refusal

(* ---- Open documents. *)

let set_text e source = if (Model.doc e.model e.document).text <> source then Model.set_text e.model e.document source

(* The document a request is about. A request may carry the host's own text, which is then
   what it acts on: typing the engine has not heard of yet is never lost. *)
let find j =
  match Json.field "workspace" j with
  | Some (`Int n) when Hashtbl.mem entries n ->
      let e = Hashtbl.find entries n in
      Option.iter (set_text e) (optional "source" j);
      e
  | _ -> invalid_arg "no such workspace"

let tokens e = ("tokens", Json.list Editor_json.token (Services.semantic_tokens e.model e.document))

(* Everything a host draws: the text and its tokens, the view (each cell with its identity),
   and whether there is something to undo. *)
let state e =
  let d = Model.doc e.model e.document in
  let view = Y3_view.View.of_document ~options:e.options (Model.loaded e.model e.document) in
  [ ("source", Json.str d.text); ("revision", Json.str (Model.revision e.model)); ("canUndo", Json.bool (Model.can_undo e.model)); ("canRedo", Json.bool (Model.can_redo e.model));
    tokens e; ("view", Y3_view.View_json.of_view view) ]

let open_ j =
  let path = optional "path" j in
  (* Beside the file: its modules, the packages y3.lock pins, and its foreign libraries. *)
  let folder = match path with Some p -> Filename.dirname p | None -> Sys.getcwd () in
  let packages = Y3_toolchain.Packages.resolver ~root:folder `Locked in
  let resolve spec from = try packages.resolve spec from with Y3_toolchain.Packages.Error _ | Sys_error _ -> None in
  let libraries = Y3_toolchain.Native_host.library_loader folder in
  let model = Model.create ~resolve ~libraries () in
  let document = Model.open_ model ?path (text "source" j) in
  let e = { model; document; options = { resolve = Some resolve; path; libraries = Some libraries } } in
  incr next;
  Hashtbl.replace entries !next e;
  Json.obj (("workspace", Json.int !next) :: state e)

let close j = ignore (find j); (match Json.field "workspace" j with Some (`Int n) -> Hashtbl.remove entries n | _ -> ()); `Null
let changed e = Json.obj (state e)

(* The host's own text editing: the same text again is no change. *)
let update j = changed (find j)

let act j =
  let e = find j in
  match edited e.model e.document j with Ok fields -> Json.obj (List.filter (fun (k, _) -> k = "summary") fields @ state e) | Error refusal -> refusal

(* For an editor of text: what is wrong with it and what its words are, without running it. *)
let check j =
  let e = find j in
  let diagnostic (d : Model.diagnostic) = Y3_view.View_json.diagnostic ~severity:d.severity ~code:d.code ~message:d.message ~span:d.span ~path:d.path in
  Json.obj [ ("diagnostics", Json.list diagnostic (Model.build e.model e.document).diagnostics); tokens e ]

let format j =
  let e = find j in
  match Model.format e.model e.document with
  | () -> Json.obj [ ("source", Json.str (Model.doc e.model e.document).text) ]
  | exception Commands.Edit_error message -> Json.obj [ ("refused", Json.str message) ]

let step how j = let e = find j in if how e.model then changed e else `Null

let query j =
  let e = find j in
  Session.query e.model (`Assoc [ ("document", `String e.document); ("line", `Int (Session.number "line" j)); ("column", `Int (Session.number "column" j)) ])

let rename j =
  let e = find j in
  match Services.symbol_at e.model e.document (Session.number "line" j) (Session.number "column" j) with
  | None -> Json.obj [ ("refused", Json.str "nothing here has a name to change") ]
  | Some s -> ( match Services.rename e.model s (text "to" j) with _ -> changed e | exception Services.Rename_error m -> Json.obj [ ("refused", Json.str m) ])
