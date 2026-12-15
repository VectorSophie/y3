(** Requests by name. Each takes and returns JSON in the shapes of the TypeScript API, so
    that every front end, and the differential tests, see the same answers. *)

open Y3_syntax

let handlers : (string * (Json.t -> Json.t)) list =
  [ ("parseDocument", fun r -> Syntax_json.parse_result (Document_parser.parse (Json.get_string "source" r)));
    ("parseSentence", fun r -> Syntax_json.sentence_result (Sentence_parser.parse (Json.get_string "text" r)));
    ("normalizeCellText", fun r -> Json.opt Json.str (Document_parser.normalize_cell_text (Json.get_string "raw" r)));
    ("parseType", fun r -> Syntax_json.(attempt type_ast Declarations.parse_type) (Json.get_string "text" r));
    ("parseSignature", fun r -> Syntax_json.(attempt signature Declarations.parse_signature) (Json.get_string "text" r));
    ("parseTypeDeclaration", fun r -> Syntax_json.(attempt type_declaration Declarations.parse_type_declaration) (Json.get_string "text" r));
    ("parseForeignDeclaration", fun r -> Syntax_json.(attempt foreign_declaration Declarations.parse_foreign_declaration) (Json.get_string "text" r)) ]

let ops () = List.map fst handlers

let handle (request : Json.t) : Json.t =
  match Json.field "op" request with
  | Some (`String op) -> (
      match List.assoc_opt op handlers with
      | Some h -> (try `Assoc [ ("result", h request) ] with e -> `Assoc [ ("error", `String (Printexc.to_string e)) ])
      | None -> `Assoc [ ("error", `String ("unknown op " ^ op)) ])
  | _ -> `Assoc [ ("error", `String "a request names its op") ]

let handle_string s = Yojson.Safe.to_string (handle (Yojson.Safe.from_string s))
