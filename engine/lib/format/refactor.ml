(* Moving a plane between the volume and the ※ section changes how a document is written,
   never what it means. *)

open Y3_syntax
module A = Ast

exception Refactor_error of string

let error fmt = Printf.ksprintf (fun m -> raise (Refactor_error m)) fmt
let no_span : A.span = { start = { line = 0; column = 0 }; end_ = { line = 0; column = 0 } }
let slot (ast : A.document) z = match if z < 0 then None else List.nth_opt ast.volume z with Some s -> s | None -> error "there is no layer z=%d" z
let definitions (ast : A.document) = match ast.appendix with Some a -> a.definitions | None -> []

(* The inline plane at layer z becomes "⟦ :name: ⟧" plus a named definition. *)
let extract (ast : A.document) z name =
  let s = slot ast z in
  let plane = match s.plane with A.Inline p -> p | A.Ref r -> error "layer z=%d is already the named plane ':%s:'" z r.name in
  if not (Y3_text.Unicode.is_name ~dash:true name) then error "'%s' is not a valid plane name" name;
  if List.exists (fun (d : A.definition) -> d.name = name) (definitions ast) then error "a plane named ':%s:' already exists" name;
  let appendix = Option.value ast.appendix ~default:{ comments = []; declarations = []; definitions = []; span = no_span } in
  let definition : A.definition = { name; signature = None; plane; comments = []; span = no_span } in
  { ast with
    volume = List.mapi (fun i (other : A.plane_slot) -> if i = z then { other with plane = A.Ref { name; span = no_span; ref_notation = Cells } } else other) ast.volume;
    appendix = Some { appendix with definitions = appendix.definitions @ [ definition ] } }

(* The reference at layer z becomes a copy of the named plane. A definition no longer
   referenced is removed, and its comments move to the layer. *)
let inline (ast : A.document) z =
  let s = slot ast z in
  let name = match s.plane with A.Ref r -> r.name | A.Inline _ -> error "layer z=%d is already inline" z in
  let definition =
    match List.find_opt (fun (d : A.definition) -> d.name = name) (definitions ast) with Some d -> d | None -> error "no plane named ':%s:' in the ※ section" name
  in
  let still_used = List.exists (fun x -> x) (List.mapi (fun i (o : A.plane_slot) -> i <> z && match o.plane with A.Ref r -> r.name = name | _ -> false) ast.volume) in
  let volume =
    List.mapi
      (fun i (o : A.plane_slot) ->
        if i <> z then o else { plane = A.Inline definition.plane; comments = (if still_used then o.comments else o.comments @ definition.comments) })
      ast.volume
  in
  let appendix =
    match ast.appendix with
    | Some a when not still_used ->
        let a = { a with definitions = List.filter (fun (d : A.definition) -> d.name <> name) a.definitions } in
        (* ponytail: as in the TypeScript engine, this drops 자료 declarations along with the
           last definition; recorded in docs/internals/engine-migration.md, fixed after parity *)
        if a.definitions = [] && a.comments = [] then None else Some a
    | a -> a
  in
  { ast with volume; appendix }
