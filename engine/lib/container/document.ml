(* A .y3 file is one plain-text document holding the whole space: front matter (manifest),
   the volume, and the ※ section of named planes. *)

open Y3_syntax
open Y3_space

type t = { ast : Ast.document option; space : Volume.t option; manifest : Manifest.t option; diagnostics : Diagnostic.t list }

let extension = ".y3"

(* The space and manifest of a parsed document (the editor model parses, attaches
   identities, then loads). *)
let load_parsed (ast : Ast.document) =
  let space, built = Volume.build ast in
  let span = Option.map (fun (f : Ast.front_matter) -> f.span) ast.front_matter in
  let manifest, interpreted = Manifest.interpret ?span (Option.map (fun (f : Ast.front_matter) -> f.text) ast.front_matter) in
  let start =
    match (space, manifest) with
    | Some s, Some m when Array.length s.layers > 0 -> Manifest.check_start ?span s m (* a library module has nowhere to start *)
    | _ -> []
  in
  { ast = Some ast; space; manifest; diagnostics = built @ interpreted @ start }

let load source =
  match Document_parser.parse source with Ok ast -> load_parsed ast | Error d -> { ast = None; space = None; manifest = None; diagnostics = [ d ] }

(* First-language files never contain "⟦". *)
let is_planar source = Y3_text.Unicode.contains ~sub:"⟦" source
