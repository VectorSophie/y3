(** Diagnostics: Y3S… the document's syntax, Y3V… resolving the volume, Y3P… pack and
    unpack. The sentence grammar's codes are in {!Sentence_parser}. *)

type severity = Error | Warning

type t = {
  path : string option;  (** the file it is about, when not the file being checked *)
  code : string;
  severity : severity;
  message : string;
  span : Ast.span;
}

let unterminated_front_matter = "Y3S001"
let text_outside_plane = "Y3S002"
let no_planes = "Y3S003"
let second_appendix = "Y3S010"
let definition_is_reference = "Y3S020"
let unnamed_definition = "Y3S021"
let invalid_name = "Y3S022"
let malformed_signature = "Y3S023"
let malformed_declaration = "Y3S024"
let blank_line_in_plane = "Y3S030"
let comment_in_plane = "Y3S031"
let close_not_alone = "Y3S032"
let unterminated_plane = "Y3S033"
let malformed_opening = "Y3S034"
let malformed_reference = "Y3S035"
let text_after_close = "Y3S036"
let ragged_plane = "Y3S040"
let empty_plane = "Y3S041"
let bracket_in_cell = "Y3S050"
let unterminated_cell = "Y3S051"
let unterminated_quote = "Y3S052"
let expected_cell = "Y3S053"
let unknown_plane = "Y3V001"
let duplicate_plane = "Y3V002"
let unused_plane = "Y3V003"
let callable_placed = "Y3V004"
let unknown_file = "Y3P001"
let missing_main = "Y3P002"
let bad_plane_file = "Y3P003"
let front_matter_in_main = "Y3P004"
let name_collision = "Y3P005"

let error ?path code message span = { path; code; severity = Error; message; span }
let has_errors = List.exists (fun d -> d.severity = Error)
let severity_name = function Error -> "error" | Warning -> "warning"

let format ?(file = "<input>") d =
  Printf.sprintf "%s:%d:%d: %s %s: %s" file d.span.start.line d.span.start.column (severity_name d.severity) d.code d.message
