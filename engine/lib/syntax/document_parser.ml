(* Parses the text of a .y3 document into its AST. Only layout is read here: sentences
   inside cells stay text. Indentation and the gaps between cells are never read
   (indentation is projection, not syntax). *)

open Ast
module U = Y3_text.Unicode

exception Syntax of Diagnostic.t

let fail code message span = raise (Syntax (Diagnostic.error code message span))
let plane_open = 0x27e6 (* ⟦ *)
let plane_close = 0x27e7 (* ⟧ *)
let s_open = "⟦"
let s_close = "⟧"
let verse_blank = 0xb7 (* · *)

(* A line as scalar values, with the UTF-16 offset of every index for positions. *)
type line = { text : string; a : Uchar.t array; u : int array }

let make_line text =
  let a = U.decode text in
  let u = Array.make (Array.length a + 1) 0 in
  Array.iteri (fun i c -> u.(i + 1) <- u.(i) + U.uchar_utf16 c) a;
  { text; a; u }

let len l = Array.length l.a
let col l i = l.u.(max 0 (min i (len l))) + 1
let at l i = if i >= 0 && i < len l then Uchar.to_int l.a.(i) else -1
let is_ws l i = match at l i with 0x20 | 0x09 -> true | _ -> false
let sub l i j = U.encode l.a i j
let pos line column = { line; column }
let span_of l1 c1 l2 c2 = { start = pos l1 c1; end_ = pos l2 c2 }
let end_col l = col l (len l)
let line_span index l = span_of (index + 1) 1 (index + 1) (end_col l)

let leading l =
  let i = ref 0 in
  while !i < len l && U.is_space l.a.(!i) do incr i done;
  !i

let trim_end_col l =
  let j = ref (len l) in
  while !j > 0 && U.is_space l.a.(!j - 1) do decr j done;
  col l !j

let trimmed l = U.trim l.text
let is_name = U.is_name ~dash:true
let name_message name = Printf.sprintf "'%s' is not a valid plane name (letters, digits, '_' and '-', starting with a letter or '_')" name

(* Whitespace runs outside quotes become one space; the result is trimmed. *)
let normalize_cell_text raw =
  let a = U.decode raw in
  let b = Buffer.create (String.length raw) in
  let in_quote = ref false and pending = ref false and i = ref 0 in
  while !i < Array.length a do
    let c = a.(!i) in
    let k = Uchar.to_int c in
    if !in_quote then begin
      Buffer.add_utf_8_uchar b c;
      if k = 0x5c && !i + 1 < Array.length a then (Buffer.add_utf_8_uchar b a.(!i + 1); incr i)
      else if k = 0x22 then in_quote := false
    end
    else if k = 0x20 || k = 0x09 then pending := Buffer.length b > 0
    else begin
      if !pending then (Buffer.add_char b ' '; pending := false);
      Buffer.add_utf_8_uchar b c;
      if k = 0x22 then in_quote := true
    end;
    incr i
  done;
  if Buffer.length b = 0 then None else Some (Buffer.contents b)

let cell text span = { text; span; ids = None }

(* Cells "[…]" from [start]; stops at the end of the line, or at "⟧" when [stop_at_close]. *)
let parse_cells l start line stop_at_close =
  let cells = ref [] and i = ref start and stopped = ref false in
  while (not !stopped) && !i < len l do
    let c = at l !i in
    if is_ws l !i then incr i
    else if c = plane_close && stop_at_close then stopped := true
    else begin
      if c <> 0x5b then
        fail Diagnostic.expected_cell (Printf.sprintf "expected a cell \"[…]\" but found '%s'" (sub l !i (!i + 1))) (span_of line (col l !i) line (col l (!i + 1)));
      let cell_start = !i in
      let raw = Buffer.create 32 and in_quote = ref false and quote_start = ref (-1) and closed = ref false in
      incr i;
      while (not !closed) && !i < len l do
        let ch = at l !i in
        if !in_quote then begin
          Buffer.add_utf_8_uchar raw l.a.(!i);
          if ch = 0x5c && !i + 1 < len l then (Buffer.add_utf_8_uchar raw l.a.(!i + 1); i := !i + 2)
          else (if ch = 0x22 then in_quote := false; incr i)
        end
        else if ch = 0x22 then (in_quote := true; quote_start := !i; Buffer.add_char raw '"'; incr i)
        else if ch = 0x5d then (closed := true; incr i)
        else begin
          if ch = 0x5b then
            fail Diagnostic.bracket_in_cell "'[' cannot appear inside a cell; put it inside a quoted text literal" (span_of line (col l !i) line (col l (!i + 1)));
          Buffer.add_utf_8_uchar raw l.a.(!i);
          incr i
        end
      done;
      if not !closed then begin
        if !in_quote then fail Diagnostic.unterminated_quote "unterminated text literal inside a cell" (span_of line (col l !quote_start) line (end_col l));
        fail Diagnostic.unterminated_cell "cell is missing its closing ']' (a cell must fit on one line)" (span_of line (col l cell_start) line (end_col l))
      end;
      cells := cell (normalize_cell_text (Buffer.contents raw)) (span_of line (col l cell_start) line (col l !i)) :: !cells
    end
  done;
  (List.rev !cells, !i)

(* Verse notation: a row written as its sentences. A cell ends at a full stop followed by
   whitespace or the end of the line, outside quotes, so "1.5" and "\"끝.\"" stay inside
   their sentence. A lone "·" is a blank cell; what is left at the end is the last cell. *)
let parse_verse_row l line =
  let cells = ref [] and i = ref 0 in
  let push from to_ raw = cells := cell (Option.bind raw normalize_cell_text) (span_of line (col l from) line (col l to_)) :: !cells in
  while !i < len l do
    if is_ws l !i then incr i
    else if at l !i = verse_blank && (!i + 1 >= len l || is_ws l (!i + 1)) then (push !i (!i + 1) None; incr i)
    else begin
      let start = !i and in_quote = ref false and quote_start = ref (-1) and stop = ref false in
      while (not !stop) && !i < len l do
        let c = at l !i in
        if !in_quote then begin
          if c = 0x5c then incr i else if c = 0x22 then in_quote := false;
          incr i
        end
        else begin
          if c = 0x22 then (in_quote := true; quote_start := !i)
          else if c = 0x5b || c = 0x5d then
            fail Diagnostic.bracket_in_cell (Printf.sprintf "'%s' cannot appear in a sentence; put it inside a quoted text literal" (sub l !i (!i + 1))) (span_of line (col l !i) line (col l (!i + 1)))
          else if c = 0x2e && (!i + 1 >= len l || is_ws l (!i + 1)) then stop := true;
          incr i
        end
      done;
      if !in_quote then fail Diagnostic.unterminated_quote "unterminated text literal in a sentence" (span_of line (col l !quote_start) line (end_col l));
      let stop_at = min !i (len l) in
      let e = ref stop_at in
      while !e > start && U.is_space l.a.(!e - 1) do decr e done;
      push start !e (Some (sub l start stop_at))
    end
  done;
  List.rev !cells

type cursor = { lines : line array; mutable index : int }

let line_at c i = if i >= 0 && i < Array.length c.lines then Some c.lines.(i) else None

let check_rectangular rows span =
  match rows with
  | [] -> fail Diagnostic.empty_plane "a plane needs at least one row of cells" span
  | first :: _ ->
      let width = List.length first.cells in
      List.iter
        (fun (r : row) ->
          if List.length r.cells <> width then
            fail Diagnostic.ragged_plane
              (Printf.sprintf "planes are rectangular: this row has %d cell(s) but the first row has %d. Use \"[ ]\" for empty cells" (List.length r.cells) width)
              r.span)
        rows

let unterminated open_line ol open_column =
  fail Diagnostic.unterminated_plane (Printf.sprintf "plane opened here is never closed with '%s'" s_close)
    (span_of open_line (col ol open_column) open_line (col ol (open_column + 1)))

let close_column l =
  let rec go i = if at l i = plane_close then i else go (i + 1) in
  col l (go 0) + 1

(* The rows of a verse plane, from the line after "⟦" to a lone "⟧". Blank lines are
   stanza breaks: projection, never cells. *)
let parse_verse_rows cursor first open_start ol open_column =
  let rows = ref [] and breaks = ref [] and blank = ref false and index = ref first and result = ref None in
  while !result = None do
    match line_at cursor !index with
    | None -> unterminated open_start.line ol open_column
    | Some l ->
        let t = trimmed l in
        if t = s_close then begin
          let span = { start = open_start; end_ = pos (!index + 1) (close_column l) } in
          let rows = List.rev !rows in
          check_rectangular rows span;
          cursor.index <- !index + 1;
          result := Some { rows; span; notation = Verse; label = None; breaks = List.rev !breaks }
        end
        else if t = "" then (blank := !rows <> []; incr index)
        else begin
          if !blank then breaks := List.length !rows :: !breaks;
          blank := false;
          if String.starts_with ~prefix:"#" t then fail Diagnostic.comment_in_plane "comments are not allowed inside a plane" (line_span !index l);
          if U.contains ~sub:s_close t || U.contains ~sub:s_open t then
            fail Diagnostic.close_not_alone (Printf.sprintf "'%s' must be on its own line" s_close) (line_span !index l);
          let start = leading l in
          rows := { cells = parse_verse_row l (!index + 1); span = span_of (!index + 1) (col l start) (!index + 1) (trim_end_col l) } :: !rows;
          incr index
        end
  done;
  Option.get !result

(* [^:\s]* *)
let ref_name l i =
  let j = ref i in
  while !j < len l && at l !j <> 0x3a && not (U.is_space l.a.(!j)) do incr j done;
  !j

let skip_space l i =
  let j = ref i in
  while !j < len l && U.is_space l.a.(!j) do incr j done;
  !j

(* A plane whose "⟦" is at [open_column] of the cursor's line; leaves the cursor on the
   line after it. *)
let parse_plane cursor open_column =
  let index = cursor.index in
  let line = index + 1 in
  let l = cursor.lines.(index) in
  let i = ref (open_column + 1) in
  while is_ws l !i do incr i done;
  let i = !i in
  let open_start = pos line (col l open_column) in
  let next = ref (index + 1) in
  while (match line_at cursor !next with Some n -> trimmed n = "" | None -> false) do incr next done;
  let next_trimmed = match line_at cursor !next with Some n -> trimmed n | None -> "[" in
  if i >= len l && (not (String.starts_with ~prefix:"[" next_trimmed)) && Option.fold ~none:"" ~some:trimmed (line_at cursor !next) <> s_close then
    Inline (parse_verse_rows cursor (index + 1) open_start l open_column)
  else if i < len l && at l i <> 0x3a && at l i <> 0x5b && at l i <> plane_close then begin
    (* "⟦ 이름 ⟧" places a named plane; "⟦ 이름" opens a labelled floor. *)
    let rest = U.trim_end (sub l i (len l)) in
    let closed = String.ends_with ~suffix:s_close rest in
    let name = if closed then U.trim (U.chop_suffix ~suffix:s_close rest) else rest in
    if not (is_name name) then fail Diagnostic.invalid_name (name_message name) (span_of line (col l i) line (end_col l));
    if closed then begin
      cursor.index <- index + 1;
      Ref { name; span = { start = open_start; end_ = pos line (trim_end_col l) }; ref_notation = Verse }
    end
    else Inline { (parse_verse_rows cursor (index + 1) open_start l open_column) with label = Some name }
  end
  else if i >= len l then begin
    let rows = ref [] and k = ref (index + 1) and result = ref None in
    while !result = None do
      match line_at cursor !k with
      | None -> unterminated line l open_column
      | Some r ->
          let t = trimmed r and row_line = !k + 1 in
          if t = s_close then begin
            let span = { start = open_start; end_ = pos row_line (close_column r) } in
            let rows = List.rev !rows in
            check_rectangular rows span;
            cursor.index <- !k + 1;
            result := Some (Inline { rows; span; notation = Cells; label = None; breaks = [] })
          end
          else begin
            if t = "" then fail Diagnostic.blank_line_in_plane "blank lines are not allowed inside a plane" (line_span !k r);
            if String.starts_with ~prefix:"#" t then fail Diagnostic.comment_in_plane "comments are not allowed inside a plane" (line_span !k r);
            let start = leading r in
            let cells, e = parse_cells r start row_line true in
            if e < len r then
              fail Diagnostic.close_not_alone (Printf.sprintf "'%s' must be on its own line in a multi-line plane" s_close) (span_of row_line (col r e) row_line (col r (e + 1)));
            rows := { cells; span = span_of row_line (col r start) row_line (trim_end_col r) } :: !rows;
            incr k
          end
    done;
    Option.get !result
  end
  else if at l i = 0x3a then begin
    (* "⟦ :name: ⟧" *)
    let j = ref_name l (i + 1) in
    let k = skip_space l (j + 1) in
    let ok = at l j = 0x3a && at l k = plane_close && skip_space l (k + 1) = len l in
    if not ok then
      fail Diagnostic.malformed_reference (Printf.sprintf "a plane reference is written \"%s :name: %s\" on one line" s_open s_close) (line_span index l);
    let name = sub l (i + 1) j in
    if not (is_name name) then fail Diagnostic.invalid_name (name_message name) (span_of line (col l i) line (col l (j + 1)));
    cursor.index <- index + 1;
    Ref { name; span = { start = open_start; end_ = pos line (trim_end_col l) }; ref_notation = Cells }
  end
  else if at l i = 0x5b then begin
    (* "⟦ [A] [B] ⟧" *)
    let cells, e = parse_cells l i line true in
    if at l e <> plane_close then
      fail Diagnostic.unterminated_plane (Printf.sprintf "a one-row plane must close with '%s' on the same line" s_close) (span_of line (col l open_column) line (end_col l));
    if U.trim (sub l (e + 1) (len l)) <> "" then
      fail Diagnostic.text_after_close (Printf.sprintf "unexpected text after '%s'" s_close) (span_of line (col l (e + 1)) line (end_col l));
    let span = { start = open_start; end_ = pos line (col l (e + 1)) } in
    let rows = [ { cells; span = span_of line (col l i) line (col l e) } ] in
    check_rectangular rows span;
    cursor.index <- index + 1;
    Inline { rows; span; notation = Cells; label = None; breaks = [] }
  end
  else if at l i = plane_close then fail Diagnostic.empty_plane "a plane needs at least one row of cells" (line_span index l)
  else
    fail Diagnostic.malformed_opening (Printf.sprintf "after '%s' expect a new line, a cell \"[…]\", or a reference \":name:\"" s_open)
      (span_of line (col l i) line (col l (i + 1)))

let to_comment index l : comment =
  let t = trimmed l in
  let body = U.trim_end (String.sub t 1 (String.length t - 1)) in
  { text = body; span = span_of (index + 1) (col l (leading l)) (index + 1) (trim_end_col l) }

let parse_front_matter (lines : line array) =
  if Array.length lines = 0 || trimmed lines.(0) <> "+++" then (None, 0)
  else begin
    let close = ref None and k = ref 1 in
    while !close = None && !k < Array.length lines do
      if trimmed lines.(!k) = "+++" then close := Some !k;
      incr k
    done;
    match !close with
    | None -> fail Diagnostic.unterminated_front_matter "front matter opened with '+++' is never closed" (line_span 0 lines.(0))
    | Some index ->
        let body = Array.to_list (Array.sub lines 1 (index - 1)) in
        let blank l = trimmed l = "" in
        let rec drop = function x :: r when blank x -> drop r | l -> l in
        let body = List.rev (drop (List.rev (drop body))) in
        let text = String.concat "\n" (List.map (fun l -> U.trim_end l.text) body) in
        (Some { text; span = span_of 1 1 (index + 1) (end_col lines.(index)) }, index + 1)
  end

let split_lines source =
  let source = if String.starts_with ~prefix:"\xef\xbb\xbf" source then String.sub source 3 (String.length source - 3) else source in
  let out = ref [] and b = Buffer.create 80 and i = ref 0 and n = String.length source in
  while !i < n do
    (match source.[!i] with
    | '\r' -> out := Buffer.contents b :: !out; Buffer.clear b; if !i + 1 < n && source.[!i + 1] = '\n' then incr i
    | '\n' -> out := Buffer.contents b :: !out; Buffer.clear b
    | c -> Buffer.add_char b c);
    incr i
  done;
  Array.of_list (List.rev (Buffer.contents b :: !out))

(* [\p{L}_][\p{L}\p{N}_-]* then \s* then nothing or "(…" *)
let verse_head t =
  let a = U.decode t in
  let ok c = U.is_letter c || U.is_number c || c = Uchar.of_char '_' || c = Uchar.of_char '-' in
  if Array.length a = 0 || not (U.is_letter a.(0) || a.(0) = Uchar.of_char '_') then None
  else begin
    let k = ref 1 in
    while !k < Array.length a && ok a.(!k) do incr k done;
    let name = U.encode a 0 !k in
    let j = ref !k in
    while !j < Array.length a && U.is_space a.(!j) do incr j done;
    if !j = Array.length a then Some (name, "")
    else if a.(!j) = Uchar.of_char '(' then Some (name, U.encode a !j (Array.length a))
    else None
  end

(* ":" name ":" spaces rest, the name without colons or spaces *)
let definition_head t =
  let l = make_line t in
  if at l 0 <> 0x3a then None
  else
    let j = ref_name l 1 in
    if at l j <> 0x3a then None else Some (sub l 1 j, sub l (skip_space l (j + 1)) (len l))

(* After the keyword: \s+ then a name (and for 외부, \s+ and a second name). *)
let declaration_name keyword t =
  let rest = U.chop_prefix ~prefix:keyword t in
  let after_space s = let s' = U.trim_start s in if s' <> s then Some s' else None in
  match after_space rest with
  | None -> None
  | Some r ->
      let n = U.name_prefix r in
      if n = 0 then None
      else if keyword = "자료" then Some (String.sub r 0 n)
      else
        let first = String.sub r 0 n in
        match after_space (String.sub r n (String.length r - n)) with
        | None -> None
        | Some r2 ->
            let m = U.name_prefix r2 in
            if m = 0 then None else Some (first ^ " " ^ String.sub r2 0 m)

let parse_or_raise source =
  let lines = Array.map make_line (split_lines source) in
  let front_matter, next = parse_front_matter lines in
  let cursor = { lines; index = next } in
  let volume = ref [] and appendix = ref None and pending = ref [] in
  let declarations = ref [] and definitions = ref [] in
  let take () = let c = List.rev !pending in pending := []; c in
  while cursor.index < Array.length lines do
    let index = cursor.index in
    let l = lines.(index) in
    let t = trimmed l in
    if t = "" then cursor.index <- index + 1
    else if String.starts_with ~prefix:"#" t then (pending := to_comment index l :: !pending; cursor.index <- index + 1)
    else if t = "※" then begin
      if !appendix <> None then fail Diagnostic.second_appendix "a document has at most one '※' section" (line_span index l);
      appendix := Some (take (), line_span index l);
      cursor.index <- index + 1
    end
    else begin
      let indent = leading l in
      match !appendix with
      | None ->
          if not (String.starts_with ~prefix:s_open t) then
            fail Diagnostic.text_outside_plane (Printf.sprintf "unexpected text outside a plane; planes are written \"%s … %s\"" s_open s_close) (line_span index l);
          let plane = parse_plane cursor indent in
          volume := { plane; comments = take () } :: !volume
      | Some _ ->
          let keyword = List.find_opt (fun k -> t = k || String.starts_with ~prefix:(k ^ " ") t || String.starts_with ~prefix:(k ^ "\t") t) [ "자료"; "외부" ] in
          match keyword with
          | Some k ->
              let name = declaration_name k t in
              let name = match name with
                | Some n -> n
                | None ->
                    fail Diagnostic.malformed_declaration
                      (if k = "자료" then "a type declaration is written \"자료 이름 = …\"" else "a foreign declaration is written \"외부 라이브러리 이름 (…) → 타입 = symbol\"")
                      (line_span index l)
              in
              declarations := { name; text = U.collapse_spaces t; comments = take (); span = span_of (index + 1) (col l indent) (index + 1) (trim_end_col l) } :: !declarations;
              cursor.index <- index + 1
          | None -> (
              let open_line = ref (index + 1) in
              while !open_line < Array.length lines && trimmed lines.(!open_line) = "" do incr open_line done;
              match verse_head t with
              | Some (name, signature) when !open_line < Array.length lines && trimmed lines.(!open_line) = s_open ->
                  cursor.index <- !open_line;
                  (match parse_plane cursor (leading lines.(!open_line)) with
                  | Ref _ -> assert false (* "⟦" alone never opens a reference *)
                  | Inline plane ->
                      let signature = let s = U.trim signature in if s = "" then None else Some (U.collapse_spaces s) in
                      definitions := { name; signature; plane = { plane with notation = Verse }; comments = take (); span = { start = pos (index + 1) (col l indent); end_ = plane.span.end_ } } :: !definitions)
              | _ ->
                  match definition_head t with
                  | None ->
                      if String.starts_with ~prefix:s_open t then
                        fail Diagnostic.unnamed_definition (Printf.sprintf "planes in the '※' section are named: \":name: %s\"" s_open) (line_span index l);
                      fail Diagnostic.text_outside_plane (Printf.sprintf "expected a named plane \":name: %s … %s\"" s_open s_close) (line_span index l)
                  | Some (name, after) ->
                      let opening = U.index_of ~sub:s_open after in
                      let signature = U.trim (match opening with None -> after | Some o -> String.sub after 0 o) in
                      let rest = match opening with None -> after | Some o -> String.sub after o (String.length after - o) in
                      if signature <> "" && ((not (String.starts_with ~prefix:"(" signature)) || opening = None) then
                        fail Diagnostic.malformed_signature
                          (Printf.sprintf "after ':%s:' expect '%s', or a signature \"(이름: 타입, …) → 타입\" and then '%s'" name s_open s_open)
                          (line_span index l);
                      if not (is_name name) then
                        fail Diagnostic.invalid_name (name_message name) (span_of (index + 1) (col l indent) (index + 1) (col l indent + U.utf16_length name + 2));
                      if not (String.starts_with ~prefix:s_open rest) then
                        fail Diagnostic.unnamed_definition (Printf.sprintf "expected '%s' after ':%s:'" s_open name) (line_span index l);
                      let open_column = indent + (U.length t - U.length rest) in
                      match parse_plane cursor open_column with
                      | Ref r ->
                          fail Diagnostic.definition_is_reference
                            (Printf.sprintf "':%s:' must be written out as cells; a named plane cannot refer to another plane" name) r.span
                      | Inline plane ->
                          let signature = if signature = "" then None else Some (U.collapse_spaces signature) in
                          definitions := { name; signature; plane; comments = take (); span = { start = pos (index + 1) (col l indent); end_ = plane.span.end_ } } :: !definitions)
    end
  done;
  let volume = List.rev !volume in
  if volume = [] && !appendix = None then
    fail Diagnostic.no_planes "a Y3 document needs at least one plane (or, for a library module, a ※ section)" (span_of 1 1 1 1);
  let appendix =
    match !appendix with
    | None -> None
    | Some (comments, span) ->
        let declarations = List.rev !declarations and definitions = List.rev !definitions in
        if volume = [] || definitions <> [] || declarations <> [] || comments <> [] then Some { comments; declarations; definitions; span } else None
  in
  { front_matter; volume; appendix; trailing_comments = List.rev !pending }

let parse source = try Ok (parse_or_raise source) with Syntax d -> Error d
