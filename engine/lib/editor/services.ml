(* Language services (docs/internals/lsp-services.md): definition, references, rename, hover,
   completion and semantic tokens. Each reads the model and its current build: names are
   resolved by the compiler's own results (noun ids, callable ids, declared types), never by
   searching text. *)

open Y3_syntax
open Y3_semantics
module M = Model
module K = Y3_text.Korean
module U = Y3_text.Unicode
module S = Sentence_ast

type location = { document : string; span : Ast.span option; cell : string option; node : string option; plane : string option }

type symbol =
  | Noun of { document : string; body : string; noun : int; name : string }
  | Local of { document : string; cell : string; name : string }  (** a pattern binding, scoped to its arm *)
  | Named_plane of { plane : string; name : string }
  | Type of { document : string; name : string }
  | Variant of { document : string; type_ : string; name : string }
  | Field of { document : string; type_ : string; name : string }
  | Module of { document : string; alias : string }
  | Builtin of { id : string; name : string }

exception Rename_error of string

let refuse fmt = Printf.ksprintf (fun m -> raise (Rename_error m)) fmt

(* ---- Words in source text. Offsets are bytes; positions are lines and UTF-16 columns. *)

type word = { text : string; from : int; to_ : int }

let line_start text line =
  let rec go l at = if l <= 1 then at else match String.index_from_opt text at '\n' with Some i -> go (l - 1) (i + 1) | None -> String.length text in
  go line 0

let offset_of text line column =
  let rec go at left =
    if left <= 0 || at >= String.length text then at
    else
      let d = String.get_utf_8_uchar text at in
      go (at + Uchar.utf_decode_length d) (left - U.uchar_utf16 (Uchar.utf_decode_uchar d))
  in
  go (line_start text line) (column - 1)

let position_of text offset =
  let before = String.sub text 0 offset in
  let start = match String.rindex_opt before '\n' with Some i -> i + 1 | None -> 0 in
  (1 + String.fold_left (fun n c -> if c = '\n' then n + 1 else n) 0 before, 1 + U.utf16_length (String.sub before start (offset - start)))

let uchar_at text at = let d = String.get_utf_8_uchar text at in (Uchar.utf_decode_uchar d, Uchar.utf_decode_length d)
let in_word u = U.is_letter u || U.is_number u || Uchar.equal u (Uchar.of_char '_')

(* Words of a source range, outside string and rune literals. *)
let words_in text from to_ =
  let rec word at = if at < to_ then (let u, n = uchar_at text at in if in_word u then word (at + n) else at) else at in
  let rec go at quote acc =
    if at >= to_ then List.rev acc
    else
      let u, n = uchar_at text at in
      match (quote, text.[at]) with
      | Some _, '\\' -> go (if at + n < to_ then at + n + snd (uchar_at text (at + n)) else to_) quote acc
      | Some q, c when c = q -> go (at + 1) None acc
      | Some _, _ -> go (at + n) quote acc
      | None, (('"' | '\'') as c) -> go (at + 1) (Some c) acc
      | None, _ when in_word u -> let stop = word at in go stop None ({ text = String.sub text at (stop - at); from = at; to_ = stop } :: acc)
      | None, _ -> go (at + n) None acc
  in
  go from None []

let words_of_span text (s : Ast.span) = words_in text (offset_of text s.start.line s.start.column) (offset_of text s.end_.line s.end_.column)

(* The particles and endings that follow a name in a sentence, longest first. *)
let suffixes =
  List.stable_sort
    (fun a b -> compare (String.length b) (String.length a))
    [ "이었다"; "였다"; "이다"; "일"; "에서"; "으로"; "에게"; "보다"; "에"; "로"; "의"; "과"; "와"; "을"; "를"; "은"; "는"; "이"; "가"; "번"; "다"; "이면"; "면" ]

(* A word's possible name stems: itself, then with one suffix removed. *)
let stems word = word :: List.filter_map (fun s -> if String.length word > String.length s && String.ends_with ~suffix:s word then Some (String.sub word 0 (String.length word - String.length s)) else None) suffixes

(* ---- What the compiler knows. *)

let program m document = (M.build m document).program
let program_types m document = match program m document with Some p -> p.types | None -> []

(* The body a cell's statements run in: the main volume, or a callable plane. *)
let body_of m document cell =
  Option.map
    (fun (p : Program.t) ->
      let plane = (M.cell_ids m cell).plane in
      match List.find_opt (fun (id, _) -> M.callable_plane p id = Some plane) p.procedures with Some (id, q) -> (id, q.body) | None -> ("main", p.main))
    (program m document)

let body_named m document name =
  Option.bind (program m document) (fun (p : Program.t) -> if name = "main" then Some p.main else Option.map (fun (q : Program.procedure) -> q.body) (List.assoc_opt name p.procedures))

(* The statements of a body, one for each cell. *)
let body_cells m document name =
  match body_named m document name with
  | None -> []
  | Some b ->
      let seen = Hashtbl.create 32 in
      List.filter_map
        (fun (_, (s : Hir.stmt)) ->
          match s.at.ids with Some ids when not (Hashtbl.mem seen ids.cell) -> Hashtbl.replace seen ids.cell (); Some (ids.cell, s) | _ -> None)
        b.cells

let source_order (_, (a : Hir.stmt)) (_, (b : Hir.stmt)) =
  let key (s : Hir.stmt) = let _, _, z = s.at.cell in (s.at.span.start.line, s.at.span.start.column, z) in
  compare (key a) (key b)

(* A constructor the document declares, with its type. *)
let constructor m document name =
  let of_type (d : Types.def) =
    match d with Sum s when List.exists (fun (v : Types.variant) -> v.vname = name) s.variants -> Some d | Product p when p.name = name -> Some d | _ -> None
  in
  List.find_map of_type (List.rev (program_types m document))

let has_field name = function Types.Product p -> List.exists (fun (f : Types.field) -> f.fname = name) p.fields | _ -> false
let has_variant name = function Types.Sum s -> List.exists (fun (v : Types.variant) -> v.vname = name) s.variants | _ -> false
let has_type m document name = List.exists (fun d -> Types.def_name d = name) (program_types m document)
let noun_ids stmt = let uses, introduces = Elaborate.nouns_in stmt in introduces @ uses

(* The names a statement's match patterns bind. *)
let locals_of stmt =
  let rec binds : Hir.pattern -> string list = function Bind l -> [ l ] | Variant { fields; _ } | Record { fields; _ } -> List.concat_map binds fields | _ -> [] in
  List.concat_map (fun (n : M.hir_node) -> match n.item with Expr { node = Match { arms; _ }; _ } -> List.concat_map (fun (p, _) -> binds p) arms | _ -> []) (M.hir_nodes stmt "" "")

(* ---- What a word names. *)

let type_symbol m document name = if has_type m document name then Some (Type { document; name }) else None

(* A word of a cell's sentence. [previous]: the word before it, which may be a namespace. *)
let resolve_word m document cell word previous =
  let where = body_of m document cell and stmt = List.assoc_opt cell (M.statements m document) in
  let types = program_types m document in
  let imports = lazy (M.module_ m (M.doc m document).module_).imports in
  let of_stem stem =
    let first options = List.find_map (fun f -> f ()) options in
    first
      [ (fun () -> Option.bind previous (fun ns -> match Standard_library.resolve ns stem with Found c -> Some (Builtin { id = c.id; name = stem }) | _ -> None));
        (fun () -> Option.bind stmt (fun s -> if List.mem stem (locals_of s) then Some (Local { document; cell; name = stem }) else None));
        (fun () ->
          match (where, stmt) with
          | Some (key, (b : Program.body)), Some s ->
              Option.bind (List.find_opt (fun (n : Hir.noun) -> n.name = stem) b.nouns) (fun (n : Hir.noun) ->
                  if List.mem n.id (noun_ids s) then Some (Noun { document; body = key; noun = n.id; name = stem }) else None)
          | _ -> None);
        (fun () ->
          match (program m document, Option.bind stmt M.called_plane) with
          | Some p, Some callee -> (
              match List.assoc_opt callee p.procedures with
              | Some q when q.name = stem -> Option.map (fun plane -> Named_plane { plane; name = stem }) (M.callable_plane p callee)
              | _ -> None)
          | _ -> None);
        (fun () -> if List.exists (fun (alias, _, _) -> alias = stem) (Lazy.force imports) then Some (Module { document; alias = stem }) else None);
        (fun () ->
          Option.map
            (function Types.Product _ -> Type { document; name = stem } | d -> Variant { document; type_ = Types.def_name d; name = stem })
            (constructor m document stem));
        (fun () ->
          Option.map
            (fun (c : Elaborate.constructor) -> if c.variant <> None then Variant { document; type_ = c.type_name; name = stem } else Type { document; name = stem })
            (List.assoc_opt stem Elaborate.builtin_constructors));
        (fun () -> Option.map (fun d -> Field { document; type_ = Types.def_name d; name = stem }) (List.find_opt (has_field stem) types)) ]
  in
  List.find_map of_stem (stems word)

(* What the word at a position names. *)
let symbol_at m document line column =
  let d = M.doc m document in
  match M.element_at m document line column with
  | None -> None
  | Some (element, span) -> (
      let offset = offset_of d.text line column in
      let rec find previous = function [] -> None | w :: rest -> if offset >= w.from && offset < w.to_ then Some (w.text, previous) else find (Some w.text) rest in
      match find None (words_of_span d.text span) with
      | None -> None
      | Some (word, previous) -> (
          let named id = match (M.plane m id).plane.name with Some name when name = word -> Some (Named_plane { plane = id; name }) | _ -> None in
          match element with
          | Plane id -> ( match named id with Some s -> Some s | None -> type_symbol m document word)
          | Reference { plane; _ } -> Option.bind plane named
          | Declaration _ -> (
              let types = program_types m document in
              match type_symbol m document word with
              | Some s -> Some s
              | None ->
                  List.find_map
                    (fun d ->
                      if has_variant word d then Some (Variant { document; type_ = Types.def_name d; name = word })
                      else if has_field word d then Some (Field { document; type_ = Types.def_name d; name = word })
                      else None)
                    types)
          | Cell cell -> resolve_word m document cell word previous
          | Comment | Manifest -> None))

(* What a HIR node refers to. *)
let symbol_of_node m id =
  Option.bind (M.hir_node m id) (fun (n : M.hir_node) ->
      let document = (M.cell_ids m n.cell).document in
      let noun id =
        Option.bind (body_of m document n.cell) (fun (key, (b : Program.body)) ->
            Option.map (fun (x : Hir.noun) -> Noun { document; body = key; noun = x.id; name = x.name }) (List.find_opt (fun (x : Hir.noun) -> x.id = id) b.nouns))
      in
      match n.item with
      | Stmt { s = Store_noun { noun = n; _ } | Temporal_declare n | Temporal_receive n | Temporal_send n | Temporal_assert { noun = n; _ } | Temporal_promise { noun = n; _ }; _ } -> noun n
      | Stmt { s = Call_plane { plane; _ }; _ } ->
          Option.bind (program m document) (fun p -> Option.map (fun id -> Named_plane { plane = id; name = Option.get (M.plane m id).plane.name }) (M.callable_plane p plane))
      | Expr { node = Load_noun n | Anchor_read { noun = n; _ } | Moment_read { noun = n; _ }; _ } -> noun n
      | Expr { node = Call { callee; _ }; _ } -> Some (Builtin { id = callee; name = callee })
      | Expr { node = Construct { type_name; variant = Some name; _ }; _ } -> Some (Variant { document; type_ = type_name; name })
      | Expr { node = Construct { type_name; variant = None; _ }; _ } -> Some (Type { document; name = type_name })
      | Expr { node = Field { record; field; _ } | Set_field { record; field; _ }; _ } -> Some (Field { document; type_ = Types.format record.ty; name = field })
      | Expr { node = Load_local name; _ } -> Some (Local { document; cell = n.cell; name })
      | _ -> None)

(* ---- Definition and references. *)

let nowhere document span = { document; span; cell = None; node = None; plane = None }

let stmt_location m document (cell, (s : Hir.stmt)) =
  { (nowhere document (M.cell m cell).cspan) with cell = Some cell; node = Option.bind s.at.ids (fun ids -> ids.Ids.node) }

let cell_location m document cell = stmt_location m document (cell, List.assoc cell (M.statements m document))

(* The declarations of a document as its text has them: id, text, span. *)
let declarations m document =
  let d = M.doc m document in
  match d.ast.appendix with
  | Some a when d.broken = None ->
      List.map2 (fun (x : Structure.declaration) (w : Ast.declaration) -> (x.node, U.trim (List.nth (String.split_on_char '\n' d.text) (w.span.start.line - 1)), w.span)) d.structure.declarations a.declarations
  | _ -> []

let parse_declaration text = try Some (Declarations.parse_type_declaration text) with Declarations.Declaration_error _ -> None

let mentions text name =
  let rec in_type : Declarations.type_ast -> bool = function Name (path, args) -> List.mem name path || List.exists in_type args | Array (e, _) | Slice e -> in_type e in
  match parse_declaration text with
  | None -> false
  | Some d -> (
      d.name = name
      ||
      match d.body with
      | Record fields -> List.exists (fun (f : Declarations.param) -> f.name = name || in_type f.type_) fields
      | Sum variants -> List.exists (fun (v : Declarations.variant) -> v.variant = name || List.exists in_type v.fields) variants)

let definition m = function
  | Noun { document; body; noun; _ } ->
      (* The first statement, in source order, that gives the noun a value or declares it. *)
      let introduces (_, s) = List.mem noun (snd (Elaborate.nouns_in s)) in
      Option.map (stmt_location m document) (List.nth_opt (List.stable_sort source_order (List.filter introduces (body_cells m document body))) 0)
  | Local { document; cell; _ } -> Some (cell_location m document cell)
  | Named_plane { plane; _ } -> let v = M.plane m plane in Some { (nowhere v.document v.span) with plane = Some plane }
  | Type { document; name } | Variant { document; type_ = name; _ } | Field { document; type_ = name; _ } ->
      List.find_map
        (fun (node, text, span) -> match parse_declaration text with Some d when d.name = name -> Some { (nowhere document (Some span)) with node = Some node } | _ -> None)
        (declarations m document)
  | Module { document; alias } ->
      let imports = (M.module_ m (M.doc m document).module_).imports in
      Option.map
        (fun id -> let start : Ast.position = { line = 1; column = 1 } in nowhere (M.module_ m id).mdocument (Some { start; end_ = start }))
        (List.find_map (fun (a, _, open_) -> if a = alias then Some open_ else None) imports |> Option.join)
  | Builtin _ -> None (* the standard library has no source in the model *)

let rec pattern_mentions name : Hir.pattern -> bool = function
  | Variant { variant; fields; _ } -> variant = name || List.exists (pattern_mentions name) fields
  | Record { type_; fields } -> type_ = name || List.exists (pattern_mentions name) fields
  | _ -> false

let references m symbol =
  let anywhere test (cell, (s : Hir.stmt)) = List.exists (fun (n : M.hir_node) -> match n.item with Expr e -> test e.node | Stmt _ -> false) (M.hir_nodes s cell "") in
  let in_declarations_and document name test =
    List.filter_map (fun (node, text, span) -> if mentions text name then Some { (nowhere document (Some span)) with node = Some node } else None) (declarations m document)
    @ List.map (stmt_location m document) (List.filter (anywhere test) (M.statements m document))
  in
  match symbol with
  | Noun { document; body; noun; _ } ->
      List.map (stmt_location m document) (List.stable_sort source_order (List.filter (fun (_, s) -> List.mem noun (noun_ids s)) (body_cells m document body)))
  | Local { document; cell; _ } -> [ cell_location m document cell ]
  | Named_plane { plane; _ } ->
      let v = M.plane m plane in
      let call cell = let c = M.cell m cell in { (nowhere c.ids.document c.cspan) with cell = Some cell; node = c.cell.node } in
      List.map call (M.references_to_plane m plane) @ List.map (fun _ -> { (nowhere v.document None) with plane = Some plane }) v.floors
  | Field { document; name; _ } -> in_declarations_and document name (function Field { field; _ } | Set_field { field; _ } -> field = name | Match { arms; _ } -> List.exists (fun (p, _) -> pattern_mentions name p) arms | _ -> false)
  | Type { document; name } | Variant { document; name; _ } ->
      in_declarations_and document name (function
        | Construct { variant = Some v; _ } -> v = name
        | Construct { type_name; variant = None; _ } -> type_name = name
        | Match { arms; _ } -> List.exists (fun (p, _) -> pattern_mentions name p) arms
        | _ -> false)
  | Module { document; alias } ->
      let says (cell, _) = match (M.cell m cell).cell.text with Some t -> List.mem alias (String.split_on_char ' ' t) | None -> false in
      List.map (stmt_location m document) (List.filter says (M.statements m document))
  | Builtin { id; _ } ->
      List.concat_map
        (fun d -> List.map (stmt_location m d) (List.filter (anywhere (function Call { callee; _ } -> callee = id | _ -> false)) (M.statements m d)))
        (M.documents m)

(* ---- Hover. *)

(* How a noun takes part in time, as the statements say (no run needed). *)
let temporal_role m document body noun =
  let rec role (s : Hir.stmt) =
    match s.s with
    | Branch { then_; _ } -> role then_
    | Temporal_declare n when n = noun -> Some "temporal unknown (미정)"
    | Temporal_assert { noun = n; _ } when n = noun -> Some "stated in the past"
    | Temporal_promise { noun = n; _ } when n = noun -> Some "promised for the future"
    | Temporal_receive n when n = noun -> Some "receives a value from later"
    | Temporal_send n when n = noun -> Some "sends a value back"
    | _ -> None
  in
  match Y3_runtime.Core.dedup (List.filter_map (fun (_, s) -> role s) (body_cells m document body)) with [] -> None | roles -> Some (String.concat ", " roles)

let hover m document line column =
  let p = Printf.sprintf in
  Option.map
    (fun symbol ->
      let declared what name =
        let node = Option.bind (definition m symbol) (fun l -> l.node) in
        let text = Option.bind node (fun node -> List.find_map (fun (n, text, _) -> if n = node then Some text else None) (declarations m document)) in
        p "%s — %s%s" name what (match text with Some t -> "\n" ^ t | None -> "")
      in
      match symbol with
      | Noun { body; noun; name; _ } ->
          let found = Option.bind (body_named m document body) (fun (b : Program.body) -> List.find_opt (fun (n : Hir.noun) -> n.id = noun) b.nouns) in
          p "%s: %s%s%s" name
            (match found with Some n -> Types.format n.ty | None -> "?")
            (match temporal_role m document body noun with Some r -> " — " ^ r | None -> "")
            (if body = "main" then "" else p " (in %s)" body)
      | Local { name; _ } -> p "%s: a name bound by a match pattern in this cell" name
      | Named_plane { plane; name } ->
          let v = M.plane m plane in
          if v.kind = Callable then p ":%s: %s — callable plane" name (Option.value v.plane.signature ~default:"")
          else
            p ":%s: — named plane, %d×%d, on floor%s %s" name v.width v.height
              (if List.length v.floors = 1 then "" else "s")
              (if v.floors = [] then "none" else String.concat ", " (List.map string_of_int v.floors))
      | Type { name; _ } -> declared "type" name
      | Variant { type_; name; _ } -> declared ("variant of " ^ type_) name
      | Field { type_; name; _ } -> declared ("field of " ^ type_) name
      | Module { alias; _ } ->
          let spec, open_ = List.find_map (fun (a, spec, o) -> if a = alias then Some (spec, o) else None) (M.module_ m (M.doc m document).module_).imports |> Option.get in
          p "%s — module %s (%s)" alias (Option.value (Option.bind open_ (fun id -> (M.module_ m id).mname)) ~default:spec) spec
      | Builtin { id; _ } -> (
          match List.find_opt (fun (e : Documentation.entry) -> e.id = id) Documentation.standard_library with Some e -> p "%s %s: %s — %s" e.namespace e.name e.signature e.id | None -> id))
    (symbol_at m document line column)

(* ---- Completion. *)

type completion = { label : string; kind : string; detail : string }

let namespaces = Y3_runtime.Core.dedup (List.map (fun (c : Callable.t) -> c.namespace) Standard_library.all)

let completion m document line column =
  let d = M.doc m document in
  let element = match M.element_at m document line column with Some e -> Some e | None -> M.element_at m document line (max 1 (column - 1)) in
  let offset = offset_of d.text line column in
  let typing, previous =
    match List.rev (words_in d.text (line_start d.text line) offset) with
    | w :: before when w.to_ = offset -> (w.text, Option.map (fun w -> w.text) (List.nth_opt before 0))
    | before -> ("", Option.map (fun w -> w.text) (List.nth_opt before 0))
  in
  let item kind label detail = { label; kind; detail } in
  let finish items =
    let fits = List.filter (fun i -> String.starts_with ~prefix:typing i.label) items in
    let distinct = List.fold_left (fun acc i -> if List.exists (fun j -> j.label = i.label && j.kind = i.kind) acc then acc else i :: acc) [] fits in
    List.stable_sort (fun a b -> match U.compare_utf16 a.kind b.kind with 0 -> U.compare_utf16 a.label b.label | c -> c) (List.rev distinct)
  in
  (* After a namespace: its callables. *)
  match List.filter (fun (c : Callable.t) -> Some c.namespace = previous) Standard_library.all with
  | _ :: _ as inside -> finish (List.map (fun (c : Callable.t) -> item "callable" c.name c.id) inside)
  | [] -> (
      let types = program_types m document in
      match element with
      | Some (Declaration _, _) ->
          let builtin = Types.integer_types @ Types.float_types @ [ "Bool"; "Text"; "Rune"; "Unit"; "Option"; "Result"; "List"; "Map"; "Set" ] in
          finish (List.map (fun t -> item "type" (Types.def_name t) "declared type") types @ List.map (fun t -> item "type" t "built-in type") builtin)
      | _ ->
          let nouns =
            match element with
            | Some (Cell cell, _) -> ( match body_of m document cell with Some (_, b) -> List.map (fun (n : Hir.noun) -> item "noun" n.name (Types.format n.ty)) b.nouns | None -> [])
            | _ -> []
          in
          let planes =
            match program m document with
            | Some p -> List.filter_map (fun (_, (q : Program.procedure)) -> if q.module_ = "main" then Some (item "callable" q.name ("callable plane " ^ q.id)) else None) p.procedures
            | None -> []
          in
          let of_type = function
            | Types.Sum s -> List.map (fun (v : Types.variant) -> item "variant" v.vname s.name) s.variants
            | Product p -> item "type" p.name "record" :: List.map (fun (f : Types.field) -> item "field" f.fname p.name) p.fields
            | Opaque _ -> []
          in
          finish
            (nouns @ planes
            @ List.map (fun (alias, spec, _) -> item "module" alias spec) (M.module_ m d.module_).imports
            @ List.map (fun ns -> item "module" ns "standard library") namespaces
            @ List.map (fun (name, (c : Elaborate.constructor)) -> item "variant" name c.type_name) Elaborate.builtin_constructors
            @ List.concat_map of_type types))

(* ---- Semantic tokens. *)

type token = { line : int; column : int; length : int  (** UTF-16 *); type_ : string }

let keywords =
  [ "말한다"; "간다"; "본다"; "끝이다"; "돌려준다"; "돌아간다"; "더한다"; "뺀다"; "곱한다"; "나눈다"; "따라"; "이다"; "아니면"; "앞으로"; "뒤로"; "왼쪽으로"; "오른쪽으로"; "위로"; "아래로"; "위층으로"; "아래층으로";
    "동쪽을"; "서쪽을"; "남쪽을"; "북쪽을"; "왼쪽을"; "오른쪽을"; "위를"; "아래를"; "뒤를"; "앞을"; "참"; "거짓" ]

let temporal = [ "처음"; "끝"; "처음의"; "끝의"; "처음이다"; "처음은"; "끝은"; "끝이었다"; "미정이다"; "다음에서"; "온다"; "전으로"; "보낸다"; "것이다"; "일"; "여기가" ]

let token_type m document cell word previous =
  if List.mem word temporal then Some "temporal"
  else if List.mem word keywords then Some "keyword"
  else
    match resolve_word m document cell word previous with
    | Some (Noun _ | Local _) -> Some "noun"
    | Some (Named_plane _) -> Some "plane"
    | Some (Builtin _) -> Some "callable"
    | Some (Variant _) -> Some "variant"
    | Some (Field _) -> Some "field"
    | Some (Module _) -> Some "module"
    | Some (Type _) -> Some "type"
    | None ->
        if List.mem word namespaces then Some "module"
        else if List.exists (fun s -> List.mem s temporal) (stems word) || String.ends_with ~suffix:"였다" word || String.ends_with ~suffix:"이었다" word then Some "temporal"
        else None

(* Text and rune literals in a range, whole. *)
let literals text from to_ =
  let rec close q at = if at >= to_ then None else if text.[at] = q then Some (at + 1) else if text.[at] = '\\' && at + 1 < to_ && text.[at + 1] <> '\n' then close q (at + 2) else if text.[at] = '\\' then None else close q (at + 1) in
  let rec go at acc =
    if at >= to_ then List.rev acc
    else match text.[at] with ('"' | '\'') as q -> ( match close q (at + 1) with Some stop -> go stop ((at, stop) :: acc) | None -> go (at + 1) acc) | _ -> go (at + 1) acc
  in
  go from []

(* A comment is what the parser says is one: a '#' inside a cell is part of its sentence. *)
let comment_start line =
  let rec go i quoted = if i >= String.length line then None else match line.[i] with '"' -> go (i + 1) (not quoted) | '#' when not quoted -> Some i | _ -> go (i + 1) quoted in
  go 0 false

let semantic_tokens m document =
  let d = M.doc m document in
  if d.broken <> None then []
  else begin
    let token from to_ type_ = let line, column = position_of d.text from in { line; column; length = U.utf16_length (String.sub d.text from (to_ - from)); type_ } in
    let start = ref 0 in
    let comments =
      List.concat
        (List.mapi
           (fun i line ->
             let at = !start in
             start := at + String.length line + 1;
             match comment_start line with
             | Some hash -> (
                 match M.element_at m document (i + 1) (1 + U.utf16_length (String.sub line 0 hash)) with Some (Comment, _) -> [ token (at + hash) (at + String.length line) "comment" ] | _ -> [])
             | None -> [])
           (String.split_on_char '\n' d.text))
    in
    let of_cell (c : Structure.cell) =
      match ((M.cell m c.id).cspan, c.text) with
      | Some span, Some _ ->
          let from = offset_of d.text span.start.line span.start.column and to_ = offset_of d.text span.end_.line span.end_.column in
          let rec words previous = function
            | [] -> []
            | w :: rest ->
                let type_ = if w.text.[0] >= '0' && w.text.[0] <= '9' then Some "literal" else token_type m document c.id w.text previous in
                Option.to_list (Option.map (token w.from w.to_) type_) @ words (Some w.text) rest
          in
          List.map (fun (a, b) -> token a b "literal") (literals d.text from to_) @ words None (words_in d.text from to_)
      | _ -> []
    in
    let cells = List.concat_map (fun (_, (p : Structure.plane)) -> List.concat_map of_cell (Array.to_list (Array.concat (Array.to_list p.grid)))) d.structure.planes in
    List.stable_sort (fun a b -> compare (a.line, a.column) (b.line, b.column)) (comments @ cells)
  end

(* ---- Rewriting sentences: candidates checked against the sentence's syntax. *)

(* The particle after a new name, by its final sound. *)
let reparticle suffix name =
  match K.ending_of name with
  | None -> suffix
  | Some ending ->
      let forms = List.concat_map (fun pair -> let consonant, vowel = K.allomorphs pair in [ (pair, consonant); (pair, vowel) ]) [ K.Topic; Subject; Object; Direction; And ] in
      let fits (pair, form) = String.starts_with ~prefix:form suffix && (String.length suffix = String.length form || pair <> K.Subject) in
      (match List.find_opt fits forms with
      | Some (pair, form) -> K.canonical_particle pair ending ^ String.sub suffix (String.length form) (String.length suffix - String.length form)
      | None -> suffix)

(* Rewrites a sentence so that it parses to [transform] of its syntax: occurrences of [from]
   are replaced (with the particle re-chosen for the new name, or as written) in every
   combination until the parse matches exactly. Text is never trusted on its own. *)
let rewrite_sentence text transform ~from ~to_ =
  match Structure.meaning text with
  | None -> text
  | Some sentence ->
      let expected = transform sentence in
      if expected = sentence then text
      else
        let occurrences = List.filter (fun w -> String.starts_with ~prefix:from w.text) (words_in text 0 (String.length text)) in
        if List.length occurrences > 8 then refuse "[%s] mentions '%s' too often to rename safely" text from;
        let options =
          List.map
            (fun w ->
              let suffix = String.sub w.text (String.length from) (String.length w.text - String.length from) in
              Y3_runtime.Core.dedup [ w.text; to_ ^ reparticle suffix to_; to_ ^ suffix ])
            occurrences
        in
        (* The first occurrence varies fastest. *)
        let choices = List.fold_left (fun tails options -> List.concat_map (fun tail -> List.map (fun o -> o :: tail) options) tails) [ [] ] (List.rev options) in
        let render choice =
          let b = Buffer.create (String.length text) in
          let at = List.fold_left2 (fun at w replacement -> Buffer.add_string b (String.sub text at (w.from - at)); Buffer.add_string b replacement; w.to_) 0 occurrences choice in
          Buffer.add_string b (String.sub text at (String.length text - at));
          Buffer.contents b
        in
        (match List.find_map (fun c -> let candidate = render c in if Structure.meaning candidate = Some expected then Some candidate else None) choices with
        | Some t -> t
        | None -> refuse "[%s] cannot be rewritten for the rename safely" text)

(* Whether a name appears anywhere in an expression. *)
let rec expr_says name : S.expr -> bool = function
  | Noun n | Anchored (_, n) | Text n -> n = name
  | Moment { moment; name = n; _ } -> n = name || moment = name
  | Field (e, f) -> f = name || expr_says name e
  | Index (a, b) | Arith (_, a, b) -> expr_says name a || expr_says name b
  | Int _ | Float _ | Rune _ | Bool _ -> false

(* A sentence with a noun renamed wherever it means the noun (not a pattern-bound local, a
   field, a callee or a constructor). *)
let rename_noun ~from ~to_ is_constructor (sentence : S.sentence) : S.sentence =
  let name n = if n = from then to_ else n in
  let rec expr shadowed : S.expr -> S.expr = function
    | Noun n as e -> if List.mem n shadowed || is_constructor n then e else Noun (name n)
    | Anchored (a, n) -> Anchored (a, name n)
    | Field (e, f) -> Field (expr shadowed e, f)
    | Index (a, b) -> Index (expr shadowed a, expr shadowed b)
    | Arith (op, a, b) -> Arith (op, expr shadowed a, expr shadowed b)
    | e -> e
  in
  let plain = expr [] in
  let rec binds : S.pattern -> string list = function
    | Name ([ n ], None) when not (is_constructor n) -> [ n ]
    | Name (_, args) -> List.concat_map binds (Option.value args ~default:[])
    | _ -> []
  in
  let arm (a : S.arm) : S.arm =
    let bound = binds a.pattern in
    if List.mem to_ bound && (not (List.mem from bound)) && expr_says from a.body then refuse "'%s' is bound by a pattern where '%s' is used: the rename would capture it" to_ from;
    { a with body = expr bound a.body }
  in
  let place (p : S.place) : S.place = { noun = name p.noun; steps = List.map (function S.Step_index i -> S.Step_index (plain i) | s -> s) p.steps } in
  let act : S.act -> S.act = function
    | Assign (p, e) -> Assign (place p, plain e)
    | Call c -> Call { c with readings = List.map (fun (r : S.call_reading) -> { r with targets = List.map name r.targets }) c.readings; args = List.map plain c.args }
    | Match (target, mt) -> Match (name target, { scrutinee = plain mt.scrutinee; arms = List.map arm mt.arms })
    | Return values -> Return (List.map plain values)
    | Declare n -> Declare (name n)
    | Receive n -> Receive (name n)
    | Send n -> Send (name n)
    | Add (p, e) -> Add (place p, plain e)
    | Subtract (p, e) -> Subtract (place p, plain e)
    | Multiply (p, e) -> Multiply (place p, plain e)
    | Divide (p, e) -> Divide (place p, plain e)
    | Say e -> Say (plain e)
    | a -> a
  in
  match sentence with
  | Act a -> Act (act a)
  | When (c, a) -> When ({ c with left = plain c.left; right = plain c.right }, act a)
  | Relation (Assert r) -> Relation (Assert { r with noun = name r.noun; value = plain r.value })
  | Relation (Promise r) -> Relation (Promise { r with noun = name r.noun; value = plain r.value })
  | Relation r -> Relation r

(* A sentence with a callee (a callable plane, or a record's constructor) renamed: [from: …]
   in its own module, [alias from: …] from an importer. *)
let rename_callee ~alias ~from ~to_ (sentence : S.sentence) : S.sentence =
  let callee path = match (alias, path) with None, [ n ] when n = from -> [ to_ ] | Some a, [ b; n ] when a = b && n = from -> [ a; to_ ] | _ -> path in
  let rec pattern : S.pattern -> S.pattern = function Name (path, args) -> Name (callee path, Option.map (List.map pattern) args) | p -> p in
  let act : S.act -> S.act = function
    | Call c when List.exists (fun (r : S.call_reading) -> callee r.callee <> r.callee) c.readings ->
        (* The readings of a call head are alternative parses of the same words: when one of
           them means this callee, the word is renamed in all of them. *)
        let reading (r : S.call_reading) = match List.rev r.callee with last :: before when last = from -> { r with callee = List.rev (to_ :: before) } | _ -> r in
        Call { c with readings = List.map reading c.readings }
    | Match (target, mt) -> Match (target, { mt with arms = List.map (fun (a : S.arm) -> { a with S.pattern = pattern a.pattern }) mt.arms })
    | a -> a
  in
  match sentence with Act a -> Act (act a) | When (c, a) -> When (c, act a) | Relation _ as r -> r

(* ---- Rename. *)

(* A parameter's name in a signature: "(수: Int)". *)
let rename_parameter signature ~from ~to_ =
  let n = String.length signature and k = String.length from in
  let space i = i < n && (signature.[i] = ' ' || signature.[i] = '\t') in
  let rec skip i = if space i then skip (i + 1) else i in
  let rec back i = if i > 0 && space (i - 1) then back (i - 1) else i in
  let is_parameter i = String.sub signature i k = from && (let b = back i in b > 0 && (signature.[b - 1] = '(' || signature.[b - 1] = ',')) && (let a = skip (i + k) in a < n && signature.[a] = ':') in
  let rec go i = if i + k > n then signature else if is_parameter i then String.sub signature 0 i ^ to_ ^ String.sub signature (i + k) (n - i - k) else go (i + 1) in
  go 0

let rename_commands m symbol to_ =
  let sentence_of cell = (M.cell m cell).cell.text in
  let edit transform from cell =
    Option.bind (sentence_of cell) (fun text ->
        let next = rewrite_sentence text transform ~from ~to_ in
        if next = text then None else Some (Commands.Edit_sentence { cell; sentence = next }))
  in
  match symbol with
  | Noun { document; body; name; _ } ->
      (match body_named m document body with Some b when List.exists (fun (n : Hir.noun) -> n.name = to_) b.nouns -> refuse "'%s' is already a noun here" to_ | _ -> ());
      let is_constructor n = constructor m document n <> None || List.mem_assoc n Elaborate.builtin_constructors in
      let cells = List.filter_map (fun (cell, _) -> edit (rename_noun ~from:name ~to_ is_constructor) name cell) (body_cells m document body) in
      (* A callable plane's parameter is declared in its signature. *)
      let signature =
        match (body, program m document) with
        | "main", _ | _, None -> []
        | _, Some p -> (
            match Option.map (fun plane -> (plane, (M.plane m plane).plane.signature)) (M.callable_plane p body) with
            | Some (plane, Some signature) when List.exists (fun (x : Declarations.param) -> x.name = name) (Declarations.parse_signature signature).params ->
                [ Commands.Edit_signature { plane; signature = rename_parameter signature ~from:name ~to_ } ]
            | _ -> [])
      in
      cells @ signature
  | Named_plane { plane; name } ->
      let v = M.plane m plane in
      let call cell =
        let ids = M.cell_ids m cell in
        let home = (M.doc m v.document).module_ in
        let alias = if ids.document = v.document then None else List.find_map (fun (alias, _, open_) -> if open_ = Some home then Some alias else None) (M.module_ m ids.module_).imports in
        edit (rename_callee ~alias ~from:name ~to_) name cell
      in
      Commands.Rename_plane { plane; name = to_ } :: (if v.kind = Callable then List.filter_map call (M.references_to_plane m plane) else [])
  | Type { document; name } ->
      if has_type m document to_ then refuse "a type '%s' already exists" to_;
      let renamed ~signature text = match Y3_format.Canonical.rename_type_in text ~signature ~from:name ~to_ with Some next when next <> text -> Some next | _ -> None in
      let declared = List.filter_map (fun (node, text, _) -> Option.map (fun text -> Commands.Edit_declaration { node; text }) (renamed ~signature:false text)) (declarations m document) in
      let signatures =
        List.filter_map
          (fun (plane, (p : Structure.plane)) -> Option.map (fun signature -> Commands.Edit_signature { plane; signature }) (Option.bind p.signature (renamed ~signature:true)))
          (M.doc m document).structure.planes
      in
      (* A record's name is also its constructor. *)
      let is_record = List.exists (function Types.Product p -> p.name = name | _ -> false) (program_types m document) in
      declared @ signatures @ if is_record then List.filter_map (fun (cell, _) -> edit (rename_callee ~alias:None ~from:name ~to_) name cell) (M.statements m document) else []
  | Local _ -> refuse "renaming a local is not supported yet"
  | Variant _ -> refuse "renaming a variant is not supported yet"
  | Field _ -> refuse "renaming a field is not supported yet"
  | Module _ -> refuse "renaming a module is not supported yet"
  | Builtin _ -> refuse "renaming a builtin is not supported yet"

let symbol_name = function
  | Noun { name; _ } | Local { name; _ } | Named_plane { name; _ } | Type { name; _ } | Variant { name; _ } | Field { name; _ } | Module { alias = name; _ } | Builtin { id = name; _ } -> name

(* Renames a symbol everywhere it is meant, as one transaction, then checks that the program
   has no new errors (else the edit is undone). Returns the commands applied. *)
let rename m symbol to_ =
  if not (U.is_name to_) then refuse "'%s' is not a name" to_;
  let commands = rename_commands m symbol to_ in
  (* Errors by owner, not by count: one error fixed and another made would balance a count.
     Messages and spans change with the rename itself, so they are not part of it. *)
  let errors () =
    let owner (x : M.diagnostic) = (x.document, x.code, match (x.cell, x.plane, x.path) with Some c, _, _ -> c | _, Some p, _ -> p | _, _, Some p -> p | _ -> "-") in
    List.concat_map (fun d -> List.filter_map (fun (x : M.diagnostic) -> if x.severity = Error then Some (owner x) else None) (M.build m d).diagnostics) (M.documents m)
  in
  let before = errors () in
  if commands <> [] then begin
    (try ignore (M.apply m commands) with Commands.Edit_error e -> refuse "%s" e);
    let after = errors () in
    let count x l = List.length (List.filter (( = ) x) l) in
    if List.exists (fun x -> count x after > count x before) after then begin
      ignore (M.undo m);
      refuse "renaming '%s' to '%s' would break the program: the new name is taken or captured" (symbol_name symbol) to_
    end
  end;
  commands
