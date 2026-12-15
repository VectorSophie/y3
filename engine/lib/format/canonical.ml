(* Canonical text for what is written inside declarations and cells. Formatting must never
   change meaning, so every rewrite is checked: a cell's canonical text is used only if it
   parses to exactly the same sentence, and a declaration's or signature's only if it
   parses at all (otherwise the text is kept as written). *)

open Y3_syntax
module U = Y3_text.Unicode
module D = Declarations

(* [rename]: a type name spelled anew (a semantic rename, docs/internals/lsp-services.md). *)
let type_name ?rename path =
  match (rename, path) with Some (from, to_), [ p ] when p = from -> to_ | _ -> String.concat " " path

let rec type_text ?rename = function
  | D.Array (e, n) -> Printf.sprintf "[%s; %d]" (type_text ?rename e) n
  | D.Slice e -> "[]" ^ type_text ?rename e
  | D.Name (path, args) -> type_name ?rename path ^ if args = [] then "" else "<" ^ String.concat ", " (List.map (type_text ?rename) args) ^ ">"

let foreign_keyword = "외부"
let is_foreign text = String.starts_with ~prefix:(foreign_keyword ^ " ") text

(* "자료 점 = { 가로: i64, 세로: i64 }", "자료 모양<T> = 원(T) | 빈것". *)
let declaration ?rename text =
  try
    if is_foreign text then
      let f = D.parse_foreign_declaration text in
      let params = String.concat ", " (List.map (fun (p : D.foreign_param) -> Printf.sprintf "%s: %s%s" p.pname (if p.out then "출력 " else "") (type_text ?rename p.ptype)) f.fparams) in
      String.concat " "
        ((Printf.sprintf "%s %s %s (%s)%s = %s" foreign_keyword f.library f.fname params
            (match f.result with Some r -> " → " ^ type_text ?rename r | None -> "")
            f.symbol)
        :: ((if f.pure then [ "순수" ] else []) @ if f.frees then [ "해제" ] else []))
    else
      let d = D.parse_type_declaration text in
      let head = Printf.sprintf "자료 %s%s = " (type_name ?rename [ d.name ]) (if d.params = [] then "" else "<" ^ String.concat ", " d.params ^ ">") in
      match d.body with
      | D.Record [] -> head ^ "{}"
      | D.Record fields -> head ^ "{ " ^ String.concat ", " (List.map (fun (f : D.param) -> f.name ^ ": " ^ type_text ?rename f.type_) fields) ^ " }"
      | D.Sum vs ->
          head ^ String.concat " | " (List.map (fun (v : D.variant) -> if v.fields = [] then v.variant else v.variant ^ "(" ^ String.concat ", " (List.map (type_text ?rename) v.fields) ^ ")") vs)
  with D.Declaration_error _ -> text

(* "(수: i64, 밑: i64) → i64", "(가: i64) → (i64, i64)"; no arrow for Unit. *)
let signature ?rename text =
  try
    let s = D.parse_signature text in
    let params = "(" ^ String.concat ", " (List.map (fun (p : D.param) -> p.name ^ ": " ^ type_text ?rename p.type_) s.params) ^ ")" in
    match s.results with
    | [] -> params
    | [ r ] -> params ^ " → " ^ type_text ?rename r
    | rs -> params ^ " → (" ^ String.concat ", " (List.map (type_text ?rename) rs) ^ ")"
  with D.Declaration_error _ -> (
    (* text.replace(/\s*->\s*/u, " → "): the first arrow, with the spaces around it *)
    match U.index_of ~sub:"->" text with
    | None -> text
    | Some i ->
        let before = U.trim_end (String.sub text 0 i) and after = U.trim_start (String.sub text (i + 2) (String.length text - i - 2)) in
        before ^ " → " ^ after)

(* A declaration or signature with one type renamed, or [None] when it does not parse. *)
let rename_type_in text ~signature:is_signature ~from ~to_ =
  let rename = (from, to_) in
  try
    if is_signature then (ignore (D.parse_signature text); Some (signature ~rename text))
    else begin
      ignore (if is_foreign text then ignore (D.parse_foreign_declaration text) else ignore (D.parse_type_declaration text));
      Some (declaration ~rename text)
    end
  with D.Declaration_error _ -> None

(* A numeric literal written its one way: no leading zeros, floats as the shortest text that
   reads back at their width. Anything after it (a particle, 번) is kept.
     -?\d+(\.\d+([eE][+-]?\d+)?)?  suffix?  rest *)
let number word =
  let n = String.length word in
  let i = ref (if n > 0 && word.[0] = '-' then 1 else 0) in
  let digits () = let s = !i in while !i < n && word.[!i] >= '0' && word.[!i] <= '9' do incr i done; !i > s in
  if not (digits ()) then word
  else begin
    let whole = !i in
    (if !i < n && word.[!i] = '.' then (
       incr i;
       if not (digits ()) then i := whole
       else
         let frac = !i in
         if !i < n && (word.[!i] = 'e' || word.[!i] = 'E') then (
           incr i;
           if !i < n && (word.[!i] = '+' || word.[!i] = '-') then incr i;
           if not (digits ()) then i := frac)));
    let literal = String.sub word 0 !i in
    let rest = String.sub word !i (n - !i) in
    let suffix =
      List.find_opt (fun s -> String.starts_with ~prefix:s rest)
        [ "i128"; "i16"; "i32"; "i64"; "i8"; "u128"; "u16"; "u32"; "u64"; "u8"; "bigint"; "f32"; "f64" ]
      |> Option.value ~default:""
    in
    let rest = String.sub rest (String.length suffix) (String.length rest - String.length suffix) in
    if (not (String.contains literal '.')) && suffix <> "f32" && suffix <> "f64" then Z.to_string (Z.of_string literal) ^ suffix ^ rest
    else
      let width = if suffix = "f32" then 32 else 64 in
      let v = float_of_string literal in
      let v = if width = 32 then Y3_text.Number_text.fround v else v in
      if Float.is_finite v then Y3_text.Number_text.format_float v width ^ suffix ^ rest else word
  end

(* Splits on [sep] outside quotes and parentheses. *)
let split_top text sep =
  let parts = ref [] and current = Buffer.create 16 and quote = ref false and depth = ref 0 in
  let n = String.length text and i = ref 0 in
  while !i < n do
    let ch = text.[!i] in
    if !quote && ch = '\\' then (Buffer.add_char current ch; if !i + 1 < n then Buffer.add_char current text.[!i + 1]; i := !i + 2)
    else begin
      if ch = '"' then quote := not !quote;
      if (not !quote) && ch = '(' then incr depth;
      if (not !quote) && ch = ')' then decr depth;
      if (not !quote) && !depth = 0 && U.starts_with ~prefix:sep (String.sub text !i (n - !i)) then (
        parts := Buffer.contents current :: !parts;
        Buffer.clear current;
        i := !i + String.length sep)
      else (Buffer.add_char current ch; incr i)
    end
  done;
  List.rev (Buffer.contents current :: !parts)

let words text = List.filter (( <> ) "") (split_top text " ")
let canonical_words text = String.concat " " (List.map (fun w -> if w.[0] = '"' || w.[0] = '\'' then w else number w) (words text))

let line_terminator u = let c = Uchar.to_int u in c = 0x0a || c = 0x0d || c = 0x2028 || c = 0x2029

(* A name, "=" with optional spaces around it, and a value to the end of the text. *)
let named_argument a =
  let k = U.name_prefix a in
  if k = 0 then None
  else
    let after = U.decode (String.sub a k (String.length a - k)) in
    let n = Array.length after in
    let i = ref 0 in
    while !i < n && U.is_space after.(!i) do incr i done;
    if !i >= n || Uchar.to_int after.(!i) <> Char.code '=' then None
    else
      let start = !i + 1 in
      let j = ref start in
      while !j < n && U.is_space after.(!j) do incr j done;
      (* (.+)$ takes what the spaces leave, or backs into them: no line terminator in it *)
      let from = ref (if !j < n then !j else n - 1) in
      if !j >= n then (while !from >= start && not (line_terminator after.(!from)) do decr from done; incr from);
      if !from >= n || !from < start || Array.exists line_terminator (Array.sub after !from (n - !from)) then None
      else Some (String.sub a 0 k, U.encode after !from n)

let argument arg =
  let a = U.trim arg in
  let arm = match split_top a "→" with [ _; _ ] as l -> l | _ -> split_top a "->" in
  match arm with
  | [ pattern; value ] -> U.trim pattern ^ " → " ^ canonical_words (U.trim value)
  | _ -> (
      match named_argument a with
      | Some (name, value) when a.[0] <> '"' -> name ^ "=" ^ canonical_words value
      | _ -> canonical_words a)

let same a b = match (Sentence_parser.parse a).sentence with None -> false | Some s -> Some s = (Sentence_parser.parse b).sentence

(* The canonical text of a cell's sentence: one space after each comma in a call, named
   arguments as "이름=값", match arms as "패턴 → 값", canonical numeric literals. Kept as
   written if the rewrite would parse differently (or the sentence does not parse). *)
let cell text =
  let n = String.length text in
  let colon =
    let rec find i quote = if i >= n then None else match text.[i] with '\\' when quote -> find (i + 2) quote | '"' -> find (i + 1) (not quote) | ':' when not quote -> Some i | _ -> find (i + 1) quote in
    find 0 false
  in
  let candidate =
    match colon with
    | None -> if U.ends_with ~suffix:"." text then canonical_words (String.sub text 0 (n - 1)) ^ "." else canonical_words text
    | Some c ->
        let head = canonical_words (String.sub text 0 c) in
        let raw_tail = U.trim (String.sub text (c + 1) (n - c - 1)) in
        let tail = if U.ends_with ~suffix:"." raw_tail && not (U.ends_with ~suffix:".." raw_tail) then U.chop_suffix ~suffix:"." raw_tail else raw_tail in
        let args = if U.trim tail = "" then [] else List.map argument (split_top tail ",") in
        (* A call is syntax, not prose: its full stop is optional, and canonically absent. *)
        head ^ ":" ^ if args = [] then "" else " " ^ String.concat ", " args
  in
  if candidate <> text && same text candidate then candidate else text
