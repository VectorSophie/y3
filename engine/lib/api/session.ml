(* An editing session as data: steps applied to one editor model, each answered with what it
   returned and, after it, everything the model says. *)

open Y3_json
open Y3_editor
module E = Editor_json

let text k j = Json.get_string k j
let optional k j = match Json.field k j with Some (`String s) -> Some s | _ -> None
let number k j = match Json.field k j with Some (`Int i) -> i | _ -> invalid_arg ("expected an integer " ^ k)
let projection j = Option.bind (optional "projection" j) Y3_format.Projection.of_string

(* Everything observable about a model. *)
let state m =
  let document id =
    let d = Model.doc m id and b = Model.build m id in
    Json.obj
      [ ("id", Json.str id); ("text", Json.str d.text); ("broken", Json.bool (d.broken <> None)); ("sidecar", Json.str (Model.sidecar m id)); ("diagnostics", Json.list E.diagnostic b.diagnostics);
        ("artifact", Json.opt Json.str (Lazy.force b.artifact)); ("instructions", Json.list E.instruction (Model.instructions m id));
        ("nodes", Json.list (fun (cell, _) -> Json.list E.hir_node (Model.hir_nodes_for_cell m cell)) (Model.statements m id)); ("tokens", Json.list E.token (Services.semantic_tokens m id)) ]
  in
  Json.obj
    [ ("revision", Json.str (Model.revision m)); ("canUndo", Json.bool (Model.can_undo m)); ("canRedo", Json.bool (Model.can_redo m)); ("documents", Json.list document (Model.documents m));
      ("violations", Json.list Json.str (Invariants.violations m)) ]

let query m j =
  let document = text "document" j and line = number "line" j and column = number "column" j in
  let symbol = Services.symbol_at m document line column in
  let of_symbol f = Json.opt f symbol in
  Json.obj
    [ ("element", Json.opt E.element (Model.element_at m document line column)); ("symbol", of_symbol E.symbol); ("definition", of_symbol (fun s -> Json.opt E.location (Services.definition m s)));
      ("references", of_symbol (fun s -> Json.list E.location (Services.references m s))); ("hover", Json.opt Json.str (Services.hover m document line column));
      ("completion", Json.list E.completion (Services.completion m document line column)) ]

let nodes m id =
  let each (cell, _) = List.map (fun (n : Model.hir_node) -> Json.obj [ ("id", Json.str n.id); ("symbol", Json.opt E.symbol (Services.symbol_of_node m n.id)) ]) (Model.hir_nodes_for_cell m cell) in
  `List (List.concat_map each (Model.statements m id))

let step m j : Json.t =
  let document () = text "document" j in
  match text "do" j with
  | "open" -> Json.str (Model.open_ m ?path:(optional "path" j) ?sidecar:(optional "sidecar" j) ?projection:(projection j) (text "text" j))
  | "close" -> Model.close m (document ()); `Null
  | "reopen" ->
      (* Close, then open other text with the saved identities. *)
      let id = document () in
      let sidecar = Model.sidecar m id in
      Model.close m id;
      Json.str (Model.open_ m ~sidecar (text "text" j))
  | "apply" -> Json.list Json.str (Model.apply m (match Json.field "commands" j with Some (`List l) -> List.map E.command l | _ -> []))
  | "setText" -> Model.set_text m (document ()) (text "text" j); `Null
  | "format" -> Model.format ?projection:(projection j) m (document ()); `Null
  | "undo" -> Json.bool (Model.undo m)
  | "redo" -> Json.bool (Model.redo m)
  | "query" -> query m j
  | "nodes" -> nodes m (document ())
  | "rename" -> (
      match Services.symbol_at m (document ()) (number "line" j) (number "column" j) with
      | None -> `Null
      | Some s -> Json.list E.of_command (Services.rename m s (text "to" j)))
  | "run" ->
      let run = Model.run m (document ()) ~max_steps:300 in
      Json.obj [ ("result", Runtime_json.result run.result); ("events", Json.list (E.event run.revision) (Events.of_result run.result)) ]
  | other -> invalid_arg ("unknown step " ^ other)

let run r =
  let m = Model.create ?nonce:(optional "nonce" r) () in
  let refused name message = [ ("refused", Json.obj [ ("name", Json.str name); ("message", Json.str message) ]) ] in
  let answer j =
    let outcome =
      match step m j with
      | v -> [ ("value", v) ]
      | exception Commands.Edit_error e -> refused "EditError" e
      | exception Model.Error e -> refused "ModelError" e
      | exception Services.Rename_error e -> refused "RenameError" e
      | exception Structure.Error e -> refused "StructureError" e
    in
    Json.obj (outcome @ [ ("state", state m) ])
  in
  match Json.field "steps" r with Some (`List steps) -> `List (List.map answer steps) | _ -> invalid_arg "expected steps"
