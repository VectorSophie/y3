(* Canonical text for a document. Formatting changes only what carries no meaning:
   whitespace, and the order of the ※ section. parse(format(parse s)) equals
   canonicalize(parse s) for every projection, which is parse s itself whenever s is
   already canonical. *)

open Y3_syntax
module A = Ast

let spaces n = String.make (max 0 n) ' '
let width = Width.display_width

(* [notation] rewrites every plane in one notation (experimental); [None] keeps each. *)
let with_notation notation (plane : A.plane) =
  match (notation, plane) with
  | None, p -> p
  | Some A.Verse, A.Inline p -> A.Inline { p with notation = Verse }
  | Some A.Verse, A.Ref r -> A.Ref { r with ref_notation = Verse }
  | Some A.Cells, A.Inline p -> A.Inline { p with notation = Cells; label = None; breaks = [] }
  | Some A.Cells, A.Ref r -> A.Ref { r with ref_notation = Cells }

let render_cell text = "[" ^ (match text with None -> " " | Some t -> Canonical.cell t) ^ "]"
let render_comments (comments : A.comment list) indent = List.map (fun (c : A.comment) -> indent ^ "#" ^ c.text) comments

let column_widths rows =
  let widths = Hashtbl.create 8 in
  List.iter (List.iteri (fun x cell -> Hashtbl.replace widths x (max (Option.value (Hashtbl.find_opt widths x) ~default:0) (width cell)))) rows;
  fun x -> Option.value (Hashtbl.find_opt widths x) ~default:0

let render_rows (plane : A.inline_plane) (style : Projection.style) =
  let rows = List.map (fun (r : A.row) -> List.map (fun (c : A.cell) -> render_cell c.text) r.cells) plane.rows in
  let widths = if style.align then column_widths rows else fun _ -> 0 in
  List.map
    (fun row ->
      let last = List.length row - 1 in
      spaces style.indent
      ^ String.concat "" (List.mapi (fun x cell -> if x < last then cell ^ spaces (if style.align then widths x - width cell else 0) ^ spaces style.gap else cell) row))
    rows

(* Verse notation: each cell is its sentence; a call that is not last on its row takes its
   (optional) full stop, so the row still splits where it did; "·" is a blank cell. *)
let render_verse_rows (plane : A.inline_plane) (style : Projection.style) =
  let rows =
    List.map
      (fun (r : A.row) ->
        let last = List.length r.cells - 1 in
        List.mapi
          (fun x (c : A.cell) ->
            match c.text with
            | None -> "·"
            | Some t -> let t = Canonical.cell t in if x < last && not (String.ends_with ~suffix:"." t) then t ^ "." else t)
          r.cells)
      plane.rows
  in
  let widths = column_widths rows in
  let indent = spaces (style.indent + 4) in
  List.concat
    (List.mapi
       (fun y row ->
         let last = List.length row - 1 in
         (if List.mem y plane.breaks then [ "" ] else [])
         @ [ indent ^ String.concat "" (List.mapi (fun x cell -> if x < last then cell ^ spaces (widths x - width cell + 2) else cell) row) ])
       rows)

let render_plane (plane : A.plane) (style : Projection.style) =
  let indent = spaces style.indent in
  match plane with
  | A.Ref r -> [ (if r.ref_notation = Verse then indent ^ "⟦ " ^ r.name ^ " ⟧" else indent ^ "⟦ :" ^ r.name ^ ": ⟧") ]
  | A.Inline p when p.notation = Verse ->
      ((match p.label with Some l -> indent ^ "⟦ " ^ l | None -> indent ^ "⟦") :: render_verse_rows p style) @ [ indent ^ "⟧" ]
  | A.Inline p -> ((indent ^ "⟦") :: render_rows p style) @ [ indent ^ "⟧" ]

(* The one canonical order of the ※ section, shared by fmt and pack: named planes in order
   of first use in the volume, then never-used planes in code point order. Ties (duplicate
   names, an error caught later) keep their source order. *)
let definition_order (volume : A.plane_slot list) (definitions : A.definition list) =
  let first_use name = List.find_index (fun (s : A.plane_slot) -> match s.plane with A.Ref r -> r.name = name | A.Inline _ -> false) volume in
  let z (d : A.definition) = Option.value (first_use d.name) ~default:max_int in
  List.stable_sort (fun a b -> match compare (z a) (z b) with 0 -> Y3_text.Unicode.compare_utf16 a.name b.name | c -> c) definitions

(* Type declarations first, in code point order of their names: their order carries no
   meaning either. *)
let declaration_order (declarations : A.declaration list) = List.stable_sort (fun (a : A.declaration) b -> Y3_text.Unicode.compare_utf16 a.name b.name) declarations

let canonicalize (ast : A.document) =
  match ast.appendix with
  | None -> ast
  | Some a -> { ast with appendix = Some { a with declarations = declaration_order a.declarations; definitions = definition_order ast.volume a.definitions } }

(* The opening of a named plane: ":name:", or ":name: (signature)". *)
let definition_head name signature = match signature with None -> ":" ^ name ^ ":" | Some s -> ":" ^ name ^ ": " ^ Canonical.signature s

let format ?(projection = Projection.Perspective) ?notation (source : A.document) =
  let converted =
    match notation with
    | None -> source
    | Some _ ->
        { source with
          volume = List.map (fun (s : A.plane_slot) -> { s with plane = with_notation notation s.plane }) source.volume;
          appendix =
            Option.map
              (fun (a : A.appendix) ->
                { a with
                  definitions =
                    List.map
                      (fun (d : A.definition) -> { d with plane = (match with_notation notation (A.Inline d.plane) with A.Inline p -> p | A.Ref _ -> d.plane) })
                      a.definitions })
              source.appendix }
  in
  let ast = canonicalize converted in
  let front = match ast.front_matter with Some f -> [ ("+++" :: (if f.text = "" then [] else String.split_on_char '\n' f.text)) @ [ "+++" ] ] | None -> [] in
  let volume =
    List.mapi
      (fun z (slot : A.plane_slot) ->
        let style = Projection.style projection z in
        render_comments slot.comments (spaces style.indent) @ render_plane slot.plane style)
      ast.volume
  in
  let appendix =
    match ast.appendix with
    | None -> []
    | Some a ->
        (render_comments a.comments "" @ [ "※" ])
        :: (if a.declarations = [] then [] else [ List.concat_map (fun (d : A.declaration) -> render_comments d.comments "" @ [ Canonical.declaration d.text ]) a.declarations ])
        @ List.map
            (fun (d : A.definition) ->
              let lines = render_plane (A.Inline d.plane) Projection.appendix in
              let open_, rest = (List.hd lines, List.tl lines) in
              let head =
                if d.plane.notation = Verse then [ (match d.signature with None -> d.name | Some s -> d.name ^ " " ^ Canonical.signature s); open_ ]
                else [ definition_head d.name d.signature ^ " " ^ open_ ]
              in
              render_comments d.comments "" @ head @ rest)
            a.definitions
  in
  let trailing = if ast.trailing_comments = [] then [] else [ render_comments ast.trailing_comments "" ] in
  String.concat "\n\n" (List.map (String.concat "\n") (front @ volume @ appendix @ trailing)) ^ "\n"
