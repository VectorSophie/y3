(* The folder form of a .y3 document, produced only on request:

     META-INF/manifest.toml   front matter, if any
     space/main.y3s           the volume (inline planes stay inline), plus the ※ section's
                              comments and type declarations (자료 …), when there are any
     planes/<name>.y2         one named plane per file; a callable plane's file opens with
                              its signature: "(수: Int) → Int ⟦"

   A folder has no order; the formatter puts the ※ section in its canonical order, so
   pack (unpack doc) is exactly the formatted doc. *)

open Y3_syntax
open Y3_format
module A = Ast
module U = Y3_text.Unicode

exception Document_error of Diagnostic.t list

let manifest_path = "META-INF/manifest.toml"
let main_path = "space/main.y3s"
let planes_dir = "planes/"
let plane_extension = ".y2"
let no_span : A.span = { start = { line = 1; column = 1 }; end_ = { line = 1; column = 1 } }
let fail code message = raise (Document_error [ Diagnostic.error code message no_span ])

let parse source path =
  match Document_parser.parse source with Ok ast -> ast | Error d -> raise (Document_error [ { d with message = path ^ ": " ^ d.message } ])

(* The files, in the order they are written. *)
let unpack source : (string * string) list =
  let ast = parse source "<document>" in
  let comments, declarations, definitions = match ast.appendix with Some a -> (a.comments, a.declarations, a.definitions) | None -> ([], [], []) in
  let main : A.document =
    { front_matter = None;
      volume = ast.volume;
      appendix = (if ast.volume = [] || comments <> [] || declarations <> [] then Some { comments; declarations; definitions = []; span = no_span } else None);
      trailing_comments = ast.trailing_comments }
  in
  let seen = Hashtbl.create 8 in
  let planes =
    List.map
      (fun (d : A.definition) ->
        let folded = U.lowercase d.name in
        (match Hashtbl.find_opt seen folded with
        | Some clash when clash = d.name -> fail Diagnostic.duplicate_plane (Printf.sprintf "plane ':%s:' is defined more than once" d.name)
        | Some clash -> fail Diagnostic.name_collision (Printf.sprintf "planes ':%s:' and ':%s:' would share a file name on case-insensitive file systems" clash d.name)
        | None -> Hashtbl.add seen folded d.name);
        let text = Formatter.format { front_matter = None; volume = [ { plane = A.Inline d.plane; comments = d.comments } ]; appendix = None; trailing_comments = [] } in
        (* The plane's own "⟦" line (after any comments) carries the signature. *)
        let text =
          match d.signature with
          | None -> text
          | Some s ->
              let replaced = ref false in
              String.concat "\n" (List.map (fun l -> if l = "⟦" && not !replaced then (replaced := true; Canonical.signature s ^ " ⟦") else l) (String.split_on_char '\n' text))
        in
        (planes_dir ^ d.name ^ plane_extension, text))
      definitions
  in
  (match ast.front_matter with Some f -> [ (manifest_path, if f.text = "" then "" else f.text ^ "\n") ] | None -> []) @ ((main_path, Formatter.format main) :: planes)

let read_plane_file path source : A.definition =
  let name = String.sub path (String.length planes_dir) (String.length path - String.length planes_dir - String.length plane_extension) in
  (* A callable plane's file opens with "(signature) ⟦"; the rest is an ordinary plane. *)
  let lines = Document_parser.split_lines source in
  let opening = Array.find_index (fun l -> let t = U.trim l in t <> "" && not (String.starts_with ~prefix:"#" t)) lines in
  let signature =
    match opening with
    | Some i ->
        let head = U.trim lines.(i) in
        (match U.index_of ~sub:"⟦" head with
        | Some k when String.starts_with ~prefix:"(" head ->
            lines.(i) <- String.sub head k (String.length head - k);
            Some (U.collapse_spaces (U.trim (String.sub head 0 k)))
        | _ -> None)
    | None -> None
  in
  let ast = parse (String.concat "\n" (Array.to_list lines)) path in
  match ast with
  | { volume = [ { plane = A.Inline plane; comments } ]; front_matter = None; appendix = None; trailing_comments = [] } -> { name; signature; plane; comments; span = no_span }
  | _ -> fail Diagnostic.bad_plane_file (path ^ ": a .y2 file holds exactly one written-out plane (comments may precede it)")

let pack (files : (string * string) list) =
  let main_source = match List.assoc_opt main_path files with Some s -> s | None -> fail Diagnostic.missing_main ("missing " ^ main_path) in
  let plane_files =
    List.filter_map
      (fun (path, content) ->
        if path = main_path || path = manifest_path then None
        else
          let rest = U.chop_prefix ~prefix:planes_dir path in
          if String.starts_with ~prefix:planes_dir path && String.ends_with ~suffix:plane_extension path && not (String.contains rest '/') then Some (read_plane_file path content)
          else fail Diagnostic.unknown_file (Printf.sprintf "unexpected file '%s' in an unpacked Y3 document" path))
      files
  in
  let main = parse main_source main_path in
  if main.front_matter <> None then fail Diagnostic.front_matter_in_main (Printf.sprintf "%s cannot have front matter; the manifest lives in %s" main_path manifest_path);
  let comments, declarations, definitions = match main.appendix with Some a -> (a.comments, a.declarations, a.definitions) | None -> ([], [], []) in
  let definitions = definitions @ plane_files in
  Formatter.format
    { front_matter = Option.map (fun m -> ({ text = U.trim_end m; span = no_span } : A.front_matter)) (List.assoc_opt manifest_path files);
      volume = main.volume;
      appendix = (if main.volume = [] || definitions <> [] || declarations <> [] || comments <> [] then Some { comments; declarations; definitions; span = no_span } else None);
      trailing_comments = main.trailing_comments }
