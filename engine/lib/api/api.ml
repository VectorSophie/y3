(** Requests by name. Each takes and returns JSON in the shapes of the TypeScript API, so
    that every front end, and the differential tests, see the same answers. *)

open Y3_syntax

open Y3_format
module C = Y3_container

(* Errors the TypeScript API throws as part of its contract, as {thrown: {name, message}}. *)
let thrown name ?(diagnostics = []) message =
  `Assoc ([ ("thrown", `Assoc ([ ("name", `String name); ("message", `String message) ] @ if diagnostics = [] then [] else [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics) ])) ])

let guarded f =
  try f () with
  | Refactor.Refactor_error m -> thrown "Y3RefactorError" m
  | C.Pack.Document_error ds -> thrown "Y3DocumentError" ~diagnostics:ds (String.concat "\n" (List.map (fun d -> Diagnostic.format d) ds))

let with_document r f = match Document_parser.parse (Json.get_string "source" r) with Ok ast -> f ast | Error _ -> `Null
let get_int key r = match Json.field key r with Some (`Int i) -> i | _ -> invalid_arg ("expected an integer " ^ key)
let get_opt key r = match Json.field key r with Some (`String s) -> Some s | _ -> None

let get_float key r =
  match Json.field key r with
  | Some (`Int i) -> float_of_int i
  | Some (`Float f) -> f
  | Some (`Intlit s) -> float_of_string s
  | Some (`Assoc [ ("$number", `String s) ]) -> (match s with "NaN" -> Float.nan | "Infinity" -> Float.infinity | "-Infinity" -> Float.neg_infinity | _ -> -0.)
  | _ -> invalid_arg ("expected a number " ^ key)

let handlers : (string * (Json.t -> Json.t)) list =
  [ ("parseDocument", fun r -> Syntax_json.parse_result (Document_parser.parse (Json.get_string "source" r)));
    ("parseSentence", fun r -> Syntax_json.sentence_result (Sentence_parser.parse (Json.get_string "text" r)));
    ("normalizeCellText", fun r -> Json.opt Json.str (Document_parser.normalize_cell_text (Json.get_string "raw" r)));
    ("parseType", fun r -> Syntax_json.(attempt type_ast Declarations.parse_type) (Json.get_string "text" r));
    ("parseSignature", fun r -> Syntax_json.(attempt signature Declarations.parse_signature) (Json.get_string "text" r));
    ("parseTypeDeclaration", fun r -> Syntax_json.(attempt type_declaration Declarations.parse_type_declaration) (Json.get_string "text" r));
    ("parseForeignDeclaration", fun r -> Syntax_json.(attempt foreign_declaration Declarations.parse_foreign_declaration) (Json.get_string "text" r));
    ("loadDocument", fun r -> Space_json.loaded (C.Document.load (Json.get_string "source" r)));
    ("orientations", fun _ -> Space_json.orientations ());
    ("displayWidth", fun r -> Json.int (Width.display_width (Json.get_string "text" r)));
    ("formatFloat", fun r -> Json.str (Y3_text.Number_text.format_float (get_float "value" r) (get_int "width" r)));
    ("canonicalCell", fun r -> Json.str (Canonical.cell (Json.get_string "text" r)));
    ("canonicalDeclaration", fun r -> Json.str (Canonical.declaration (Json.get_string "text" r)));
    ("canonicalSignature", fun r -> Json.str (Canonical.signature (Json.get_string "text" r)));
    ( "renameTypeIn",
      fun r ->
        Json.opt Json.str
          (Canonical.rename_type_in (Json.get_string "text" r) ~signature:(Json.get_string "kind" r = "signature") ~from:(Json.get_string "from" r) ~to_:(Json.get_string "to" r)) );
    ( "formatDocument",
      fun r ->
        with_document r (fun ast ->
            let projection = Option.bind (get_opt "projection" r) Projection.of_string in
            let notation = match get_opt "notation" r with Some "verse" -> Some Ast.Verse | Some "cells" -> Some Ast.Cells | _ -> None in
            Json.str (Formatter.format ?projection ?notation ast)) );
    ("extractPlane", fun r -> with_document r (fun ast -> guarded (fun () -> Syntax_json.document (Refactor.extract ast (get_int "z" r) (Json.get_string "name" r)))));
    ("inlinePlane", fun r -> with_document r (fun ast -> guarded (fun () -> Syntax_json.document (Refactor.inline ast (get_int "z" r)))));
    ("unpackDocument", fun r -> guarded (fun () -> Space_json.map (C.Pack.unpack (Json.get_string "source" r))));
    ( "packDocument",
      fun r ->
        guarded (fun () ->
            let files = match Json.field "files" r with Some (`List l) -> List.map (function `List [ `String k; `String v ] -> (k, v) | _ -> invalid_arg "files") l | _ -> [] in
            Json.str (C.Pack.pack files)) ) ]

let ops () = List.map fst handlers

let handle (request : Json.t) : Json.t =
  match Json.field "op" request with
  | Some (`String op) -> (
      match List.assoc_opt op handlers with
      | Some h -> (try `Assoc [ ("result", h request) ] with e -> `Assoc [ ("error", `String (Printexc.to_string e)) ])
      | None -> `Assoc [ ("error", `String ("unknown op " ^ op)) ])
  | _ -> `Assoc [ ("error", `String "a request names its op") ]

let handle_string s = Yojson.Safe.to_string (handle (Yojson.Safe.from_string s))
