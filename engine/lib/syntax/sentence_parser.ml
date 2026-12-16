(* Parses one cell's sentence. Tense is read from the sentence-final form: present tense
   is an act (it executes), past and future tense are relations (they constrain). Forms
   that are not supported yet are recognised and refused, never half-run. Particles
   assign roles, so word order is free. A colon marks an explicit call,
   [이름공간 이름: 인자, …], which is syntax rather than prose. *)

open Sentence_ast
module U = Y3_text.Unicode
module K = Y3_text.Korean

type issue = lint
type result = { sentence : sentence option; issues : issue list }

let no_full_stop = "Y3G001"
let unknown_sentence = "Y3G002"
let bad_phrase = "Y3G003"
let wrong_roles = "Y3G004"
let unknown_direction = "Y3G005"
let reserved_noun = "Y3G006"
let never_introduced = "Y3G007"
let verb_tense = "Y3G008"
let bad_conditional = "Y3G009"
let anchor_write = "Y3G010"
let anchor_tense = "Y3G011"
let bad_call = "Y3G012"
let bad_match = "Y3G013"
let bad_return = "Y3G014"
let temporal_later = "Y3T001"
let feature_later = "Y3T002"
let non_canonical = "Y3K001"

exception Sentence_error of string * string

let fail code message = raise (Sentence_error (code, message))
let sprintf = Printf.sprintf

type role = Subject | Object | Target | Source | Direction | And
type phrase = { stem : string; particle : string; role : role; pair : K.pair option }

let particles =
  [ ("에서", Source, None); ("으로", Direction, Some K.Direction); ("은", Subject, Some K.Topic); ("는", Subject, Some K.Topic);
    ("이", Subject, Some K.Subject); ("가", Subject, Some K.Subject); ("을", Object, Some K.Object); ("를", Object, Some K.Object);
    ("에", Target, None); ("로", Direction, Some K.Direction); ("과", And, Some K.And); ("와", And, Some K.And) ]

let turn_words = [ ("오른쪽", Direction.Right); ("왼쪽", Direction.Left); ("뒤", Direction.Around); ("위", Direction.Up); ("아래", Direction.Down) ]
let compass_words = [ ("동쪽", Direction.East); ("서쪽", Direction.West); ("남쪽", Direction.South); ("북쪽", Direction.North) ]

let step_words =
  [ ("앞", Direction.Forward); ("뒤", Direction.Back); ("오른쪽", Direction.Rightward); ("왼쪽", Direction.Leftward);
    ("위", Direction.Upward); ("아래", Direction.Downward) ]

let floor_words = [ ("위층", 1); ("아래층", -1) ]
let arith_words = [ ("더하기", Plus); ("빼기", Minus); ("곱하기", Times); ("나누기", Divided) ]

let reserved_words =
  [ "참"; "거짓"; "처음"; "끝"; "여기"; "미정"; "전"; "다음"; "이때" ]
  @ List.map fst turn_words @ List.map fst compass_words @ List.map fst step_words @ List.map fst floor_words @ List.map fst arith_words

let is_reserved w = List.mem w reserved_words
let present_verbs = [ "더한다"; "뺀다"; "곱한다"; "나눈다"; "말한다"; "본다"; "간다"; "온다"; "보낸다"; "돌려준다"; "돌아간다" ]
let later_verbs = [ ("듣는다", "input (use '표준 줄읽기')") ]
let time_words = [ "처음"; "끝"; "여기"; "전"; "다음" ]
let past_verb_endings = [ "했다"; "뺐다"; "갔다"; "봤다"; "보았다"; "들었다"; "왔다"; "냈다" ]
let is_noun = U.is_name ~dash:false
let ends = U.ends_with
let starts = U.starts_with

(* [s] ends with [suffix] and has something before it. *)
let ends_after ~suffix s = ends ~suffix s && String.length s > String.length suffix
let chop = U.chop_suffix
let last l = match List.rev l with x :: _ -> x | [] -> ""
let nth l i = if i < 0 then "" else match List.nth_opt l i with Some x -> x | None -> ""
let drop_last n l = List.filteri (fun i _ -> i < List.length l - n) l
let slice l a b = List.filteri (fun i _ -> i >= a && i < b) l

let numeric_suffix s = if s = "" then Some None else Option.map Option.some (Numeric_name.of_string s)

let digits_end s i =
  let j = ref i in
  while !j < String.length s && s.[!j] >= '0' && s.[!j] <= '9' do incr j done;
  !j

(* ^(-?\d+)SUFFIX$ and ^(-?\d+\.\d+([eE][+-]?\d+)?)SUFFIX$ *)
let number_literal stem =
  let n = String.length stem in
  let i0 = if n > 0 && stem.[0] = '-' then 1 else 0 in
  let i1 = digits_end stem i0 in
  if i1 = i0 then None
  else
    let rest k = String.sub stem k (n - k) in
    match numeric_suffix (rest i1) with
    | Some suffix -> Some (`Int (String.sub stem 0 i1, suffix))
    | None ->
        if i1 < n && stem.[i1] = '.' then
          let i2 = digits_end stem (i1 + 1) in
          if i2 = i1 + 1 then None
          else
            let exp_end =
              if i2 < n && (stem.[i2] = 'e' || stem.[i2] = 'E') then
                let k = if i2 + 1 < n && (stem.[i2 + 1] = '+' || stem.[i2 + 1] = '-') then i2 + 2 else i2 + 1 in
                let e = digits_end stem k in
                if e = k then i2 else e
              else i2
            in
            match numeric_suffix (rest exp_end) with
            | Some suffix -> Some (`Float (String.sub stem 0 exp_end, suffix))
            | None -> (
                (* the exponent may belong to nothing: "1.5e" then a suffix is no literal *)
                match numeric_suffix (rest i2) with Some suffix when exp_end = i2 -> Some (`Float (String.sub stem 0 i2, suffix)) | _ -> None)
        else None

let rune_escapes = [ ("n", "\n"); ("t", "\t"); ("\\", "\\"); ("'", "'") ]

(* A numeric or rune literal. *)
let literal stem =
  match number_literal stem with
  | Some (`Int (digits, Some s)) when Numeric_name.is_float s -> Some (Float (float_of_string digits, Some s))
  | Some (`Int (digits, suffix)) -> Some (Int (Z.of_string digits, suffix))
  | Some (`Float (text, suffix)) ->
      (match suffix with
      | Some s when not (Numeric_name.is_float s) -> fail bad_phrase (sprintf "'%s' is a float literal; it cannot be %s" stem (Numeric_name.to_string s))
      | _ -> ());
      Some (Float (float_of_string text, suffix))
  | None ->
      let n = String.length stem in
      if n >= 3 && stem.[0] = '\'' && stem.[n - 1] = '\'' then
        let body = String.sub stem 1 (n - 2) in
        let char = if starts ~prefix:"\\" body then List.assoc_opt (String.sub body 1 (String.length body - 1)) rune_escapes else Some body in
        match Option.map U.decode char with
        | Some [| c |] -> Some (Rune (Uchar.to_int c))
        | _ -> fail bad_phrase (sprintf "'%s' is not a rune: write one character, or \\n \\t \\\\ \\'" stem)
      else None

(* Where the rune literal opening at [i] closes, or -1: one scalar or one escape. *)
let rune_end (a : Uchar.t array) i =
  let at k = if k < Array.length a then Uchar.to_int a.(k) else -1 in
  let width = if at (i + 1) = 0x5c then 2 else 1 in
  if at (i + 1) <> -1 && at (i + 1 + width) = 0x27 then i + 1 + width else -1

(* Eojeols: a quoted literal, with the spaces inside it, stays inside one. *)
let eojeols text =
  let a = U.decode text in
  let words = ref [] and current = Buffer.create 16 and in_quote = ref false and i = ref 0 in
  let flush () = if Buffer.length current > 0 then words := Buffer.contents current :: !words; Buffer.clear current in
  while !i < Array.length a do
    let c = Uchar.to_int a.(!i) in
    if !in_quote then begin
      Buffer.add_utf_8_uchar current a.(!i);
      if c = 0x5c && !i + 1 < Array.length a then (Buffer.add_utf_8_uchar current a.(!i + 1); incr i) else if c = 0x22 then in_quote := false
    end
    else if c = 0x20 then flush ()
    else if c = 0x27 && rune_end a !i > 0 then begin
      let e = rune_end a !i in
      Buffer.add_string current (U.encode a !i (e + 1));
      i := e
    end
    else begin
      Buffer.add_utf_8_uchar current a.(!i);
      if c = 0x22 then in_quote := true
    end;
    incr i
  done;
  if !in_quote then fail bad_phrase "a text literal is missing its closing quote";
  flush ();
  List.rev !words

let split_quoted word =
  if not (starts ~prefix:"\"" word) then None
  else
    let n = String.length word in
    let rec go i = if i >= n then None else if word.[i] = '\\' then go (i + 2) else if word.[i] = '"' then Some (String.sub word 0 (i + 1), String.sub word (i + 1) (n - i - 1)) else go (i + 1) in
    go 1

let lint_particle stem particle pair issues =
  match pair, K.ending_of stem with
  | Some pair, Some ending ->
      let canonical = K.canonical_particle pair ending in
      if canonical <> particle then
        issues := { code = non_canonical; severity = Diagnostic.Warning; message = sprintf "non-canonical Korean: write '%s%s' instead of '%s%s'" stem canonical stem particle } :: !issues
  | _ -> ()

let phrase word issues =
  let quoted = split_quoted word in
  let found =
    List.find_map
      (fun (form, role, pair) ->
        match quoted with
        | Some (stem, rest) -> if rest = form then Some { stem; particle = form; role; pair } else None
        | None -> if ends_after ~suffix:form word then Some { stem = chop ~suffix:form word; particle = form; role; pair } else None)
      particles
  in
  match found with
  | None -> fail bad_phrase (sprintf "'%s' needs a particle (은/는, 이/가, 을/를, 에, 에서, 으로/로, 과/와)" word)
  | Some p -> lint_particle p.stem p.particle p.pair issues; p

let text_escapes = [ ('n', "\n"); ('t', "\t"); ('\\', "\\"); ('"', "\"") ]

let unquote lit =
  let a = U.decode (String.sub lit 1 (String.length lit - 2)) in
  let b = Buffer.create (Array.length a) and i = ref 0 in
  let line_terminator c = match Uchar.to_int c with 0x0a | 0x0d | 0x2028 | 0x2029 -> true | _ -> false in
  while !i < Array.length a do
    if Uchar.to_int a.(!i) = 0x5c && !i + 1 < Array.length a && not (line_terminator a.(!i + 1)) then begin
      let c = a.(!i + 1) in
      let escaped = if Uchar.to_int c < 0x80 then List.assoc_opt (Char.chr (Uchar.to_int c)) text_escapes else None in
      match escaped with
      | Some e -> Buffer.add_string b e; i := !i + 2
      | None -> fail bad_phrase (sprintf "'\\%s' is not an escape: use \\n, \\t, \\\\ or \\\"" (U.of_uchar c))
    end
    else (Buffer.add_utf_8_uchar b a.(!i); incr i)
  done;
  Buffer.contents b

let genitive = "의 "

(* ^(처음|끝)의 (.+)$ *)
let anchored s =
  List.find_map
    (fun (w, a) -> let p = w ^ genitive in if starts ~prefix:p s && String.length s > String.length p then Some (a, U.chop_prefix ~prefix:p s) else None)
    [ ("처음", At_start); ("끝", At_end) ]

(* ^(?:(다음) )?NAME 때의 (.+)$ *)
let moment s =
  let attempt next s =
    let n = U.name_prefix s in
    if n = 0 then None
    else
      let name = String.sub s 0 n and rest = String.sub s n (String.length s - n) in
      let sep = " 때의 " in
      if starts ~prefix:sep rest && String.length rest > String.length sep then Some (next, name, U.chop_prefix ~prefix:sep rest) else None
  in
  let with_next = if starts ~prefix:"다음 " s then attempt true (U.chop_prefix ~prefix:"다음 " s) else None in
  match with_next with Some m -> Some m | None -> attempt false s

let noun stem =
  if anchored stem <> None then fail anchor_write (sprintf "'%s' names a value at a moment in time; it can be read or constrained, never written" stem);
  if U.contains ~sub:genitive stem then fail bad_phrase (sprintf "'%s' is part of a value; this sentence speaks about a whole noun" stem);
  if is_reserved stem then fail reserved_noun (sprintf "'%s' is a reserved word and cannot name a value" stem);
  if not (is_noun stem) then fail bad_phrase (sprintf "'%s' is not a noun, a number or a quoted text" stem);
  stem

let rec step part =
  if ends_after ~suffix:"번" part then Step_index (expr (chop ~suffix:"번" part))
  else begin
    if (not (is_noun part)) || is_reserved part then fail bad_phrase (sprintf "'%s' is not a field name or an element ('2번')" part);
    Step_field part
  end

and apply_steps target parts =
  List.fold_left (fun t part -> match step part with Step_field name -> Field (t, name) | Step_index i -> Index (t, i)) target parts

and expr stem =
  match moment stem with
  | Some (next, m, rest) ->
      let parts = U.split_on ~sep:genitive rest in
      let moment = noun m in
      let name = noun (List.hd parts) in
      let target = Moment { moment; next; name } in
      apply_steps target (List.tl parts)
  | None ->
      if U.contains ~sub:genitive stem && not (starts ~prefix:"\"" stem) then
        match U.split_on ~sep:genitive stem with
        | base :: rest when base = "처음" || base = "끝" ->
            let a = if base = "처음" then At_start else At_end in
            let name, rest = match rest with n :: r -> (n, r) | [] -> ("", []) in
            apply_steps (Anchored (a, noun name)) rest
        | base :: rest -> apply_steps (expr base) rest
        | [] -> assert false
      else
        match literal stem with
        | Some l -> l
        | None ->
            if stem = "참" || stem = "거짓" then Bool (stem = "참")
            else if String.length stem >= 2 && starts ~prefix:"\"" stem && ends ~suffix:"\"" stem then Text (unquote stem)
            else Noun (noun stem)

let place stem =
  match U.split_on ~sep:genitive stem with
  | base :: rest ->
      if base = "처음" || base = "끝" then ignore (noun stem);
      let noun = noun base in
      { noun; steps = List.map step rest }
  | [] -> assert false

(* A copula's value, possibly spoken arithmetic: operand (operator operand)*. *)
let value_expr tokens =
  if List.length tokens mod 2 = 0 then fail bad_phrase (sprintf "'%s' is not a value: write '가 더하기 1', '가 곱하기 2 빼기 4'" (String.concat " " tokens));
  let operands = ref [] and ops = ref [] in
  List.iteri
    (fun i token ->
      if i mod 2 = 1 then
        match List.assoc_opt token arith_words with
        | Some op -> ops := op :: !ops
        | None -> fail bad_phrase (sprintf "'%s' is not 더하기, 빼기, 곱하기 or 나누기" token)
      else begin
        if List.mem_assoc token arith_words then fail bad_phrase (sprintf "'%s' needs a value on each side" token);
        operands := expr token :: !operands
      end)
    tokens;
  let operands = List.rev !operands and ops = List.rev !ops in
  (* 곱하기/나누기 first, then 더하기/빼기, each left to right. *)
  let terms, add_ops =
    List.fold_left2
      (fun (terms, adds) op right ->
        match op with
        | Times | Divided -> (match terms with t :: r -> (Arith (op, t, right) :: r, adds) | [] -> assert false)
        | _ -> (right :: terms, op :: adds))
      ([ List.hd operands ], []) ops (List.tl operands)
  in
  let terms = List.rev terms and add_ops = List.rev add_ops in
  List.fold_left2 (fun left op right -> Arith (op, left, right)) (List.hd terms) add_ops (List.tl terms)

let roles words issues =
  List.fold_left
    (fun found word ->
      let p = phrase word issues in
      (match List.assoc_opt p.role found with
      | Some q -> fail wrong_roles (sprintf "two phrases take the same role ('%s%s' and '%s')" q.stem q.particle word)
      | None -> ());
      found @ [ (p.role, p) ])
    [] words

let expect_roles verb found expected usage =
  if not (List.length found = List.length expected && List.for_all (fun r -> List.mem_assoc r found) expected) then
    fail wrong_roles (sprintf "'%s' is written '%s'" verb usage)

let stem_of role found = match List.assoc_opt role found with Some p -> p.stem | None -> ""

(* The subject of a relation; its tense must agree with its anchor. *)
let relation_subject word tense issues =
  let subject = phrase word issues in
  if subject.role <> Subject then fail wrong_roles "a relation is written 'N은 E이었다' or 'N은 E일 것이다'";
  if List.mem subject.stem time_words then
    fail unknown_sentence (sprintf "'%s' is not a value; the only relation between 처음 and 끝 is '처음은 끝이었다'" subject.stem);
  match anchored subject.stem with
  | None -> (noun subject.stem, None)
  | Some (a, name) ->
      if (a = At_start && tense = `Future) || (a = At_end && tense = `Past) then
        fail anchor_tense (if a = At_start then "처음 is in the past: write '처음의 N은 E이었다'" else "끝 is in the future: write '끝의 N은 E일 것이다'");
      (noun name, Some a)

let parse_relation words issues =
  let l = last words and before = nth words (List.length words - 2) in
  let order_words = if l = "컸다" || l = "작았다" then 1 else if l = "같았다" && (before = "크거나" || before = "작거나") then 2 else 0 in
  if order_words > 0 then begin
    let op = if l = "컸다" then Gt else if l = "작았다" then Lt else if before = "크거나" then Ge else Le in
    let value = slice words 1 (List.length words - order_words) in
    let tail = last value in
    if value = [] || not (ends_after ~suffix:"보다" tail) then fail wrong_roles "an ordering is written 'N은 E보다 컸다' (작았다, 크거나 같았다, 작거나 같았다)";
    let noun, anchor = relation_subject (nth words 0) `Past issues in
    Some (Order { noun; anchor; op; value = value_expr (drop_last 1 value @ [ chop ~suffix:"보다" tail ]) })
  end
  else if l = "것이다" then begin
    if not (ends_after ~suffix:"일" before) then fail verb_tense "verbs are present tense only (더한다, not 더할 것이다); only states take tense";
    if List.length words < 3 then fail wrong_roles "a promise is written 'N은 E일 것이다'";
    let noun, anchor = relation_subject (nth words 0) `Future issues in
    Some (Promise { noun; anchor; value = value_expr (slice words 1 (List.length words - 2) @ [ chop ~suffix:"일" before ]) })
  end
  else
    let past = if ends ~suffix:"이었다" l then Some "이었다" else if ends ~suffix:"였다" l then Some "였다" else None in
    match past with
    | Some past when String.length l > String.length past ->
        if List.length words < 2 then fail wrong_roles "a past statement is written 'N은 E이었다'";
        let value = chop ~suffix:past l in
        let first = phrase (nth words 0) (ref []) in
        if List.length words = 2 && first.stem = "처음" && first.role = Subject && value = "끝" then Some Fixed
        else begin
          (match K.ending_of value with
          | Some ending ->
              let canonical = if ending = K.Vowel then "였다" else "이었다" in
              if canonical <> past then
                issues := { code = non_canonical; severity = Diagnostic.Warning; message = sprintf "non-canonical Korean: write '%s%s' instead of '%s%s'" value canonical value past } :: !issues
          | None -> ());
          let noun, anchor = relation_subject (nth words 0) `Past issues in
          Some (Assert { noun; anchor; value = value_expr (slice words 1 (List.length words - 1) @ [ value ]) })
        end
    | _ -> None

(* The byte index of the first ':' outside a quoted text. *)
let colon_at text =
  let n = String.length text in
  let rec go i in_quote =
    if i >= n then None
    else
      let c = text.[i] in
      if in_quote && c = '\\' then go (i + 2) in_quote
      else if c = '"' then go (i + 1) (not in_quote)
      else if (not in_quote) && c = ':' then Some i
      else go (i + 1) in_quote
  in
  go 0 false

(* Splits on [sep] outside quoted texts and parentheses; parts are trimmed. *)
let split_top text sep =
  let n = String.length text and m = String.length sep in
  let parts = ref [] and current = Buffer.create 16 and in_quote = ref false and depth = ref 0 and i = ref 0 in
  while !i < n do
    let c = text.[!i] in
    if !in_quote && c = '\\' then begin
      Buffer.add_char current c;
      if !i + 1 < n then Buffer.add_char current text.[!i + 1];
      i := !i + 2
    end
    else begin
      if c = '"' then in_quote := not !in_quote;
      if (not !in_quote) && c = '(' then incr depth;
      if (not !in_quote) && c = ')' then decr depth;
      if (not !in_quote) && !depth = 0 && !i + m <= n && String.sub text !i m = sep then begin
        parts := U.trim (Buffer.contents current) :: !parts;
        Buffer.clear current;
        i := !i + m
      end
      else (Buffer.add_char current c; incr i)
    end
  done;
  List.rev (U.trim (Buffer.contents current) :: !parts)

(* "X의" joins the word after it; 갑 때의 N and 다음 갑 때의 N are one phrase too. *)
let merge_genitives words =
  let merged =
    List.fold_left
      (fun acc w ->
        match acc with
        | prev :: rest when ends_after ~suffix:"의" prev && not (ends ~suffix:"\"의" prev) -> (prev ^ " " ^ w) :: rest
        | _ -> w :: acc)
      [] words
  in
  let a = ref (Array.of_list (List.rev merged)) in
  let i = ref (Array.length !a - 1) in
  while !i > 0 do
    if starts ~prefix:"때의 " !a.(!i) then begin
      let from = ref (!i - 1) in
      if !from > 0 && !a.(!from - 1) = "다음" then decr from;
      let joined = String.concat " " (Array.to_list (Array.sub !a !from (!i - !from + 1))) in
      a := Array.concat [ Array.sub !a 0 !from; [| joined |]; Array.sub !a (!i + 1) (Array.length !a - !i - 1) ];
      i := !from
    end;
    decr i
  done;
  Array.to_list !a

let rec pattern text =
  let usage = "a pattern is '_', a literal, a name, or a constructor with patterns: 'Some(x)'" in
  if text = "_" then Wildcard
  else
    let opening = String.index_opt text '(' in
    let head = U.trim (match opening with None -> text | Some o -> String.sub text 0 o) in
    let number = if opening = None then literal head else None in
    (match number with
    | Some (Float _) -> fail bad_match (sprintf "'%s': floats are never patterns (NaN is not equal to itself); compare with 보다 instead" head)
    | Some (Int (_, Some _)) -> fail bad_match (sprintf "'%s': a pattern literal takes the matched value's type; drop the suffix" head)
    | _ -> ());
    if opening = None && (number <> None || starts ~prefix:"\"" head || head = "참" || head = "거짓") then
      match expr head with
      | (Int _ | Text _ | Bool _ | Rune _) as v -> Literal v
      | _ -> fail bad_match usage
    else
      let path = List.filter (fun w -> w <> "") (String.split_on_char ' ' head) in
      if path = [] || List.length path > 2 || not (List.for_all is_noun path) then fail bad_match usage;
      match opening with
      | None -> Name (path, None)
      | Some o ->
          if not (ends ~suffix:")" text) then fail bad_match (sprintf "'%s' is missing its closing ')'" text);
          let inner = U.trim (String.sub text (o + 1) (String.length text - o - 2)) in
          Name (path, Some (if inner = "" then [] else List.map pattern (split_top inner ",")))

let parse_match head tail issues =
  let usage = "a match is written '[N은 E에 따라: 패턴 → 값, …]'" in
  let target = phrase (nth head 0) issues in
  let scrutinee = phrase (nth head 1) issues in
  if target.role <> Subject || scrutinee.role <> Target then fail bad_match usage;
  let arms = if tail = "" then [] else split_top tail "," in
  let scrutinee = expr scrutinee.stem in
  let arms =
    List.map
      (fun arm ->
        let arrow = if List.length (split_top arm "→") = 2 then split_top arm "→" else split_top arm "->" in
        match arrow with
        | [ p; b ] when p <> "" && b <> "" -> let pattern = pattern p in { pattern; body = expr b }
        | _ -> fail bad_match (sprintf "an arm is written '패턴 → 값', not '%s'" arm))
      arms
  in
  if arms = [] then fail bad_match (sprintf "a match needs at least one arm: %s" usage);
  Match (noun target.stem, { scrutinee; arms })

(* ^NAME\s*=\s*(.+)$ *)
let named_arg arg =
  let n = U.name_prefix arg in
  if n = 0 then None
  else
    let rest = U.trim_start (String.sub arg n (String.length arg - n)) in
    if not (starts ~prefix:"=" rest) then None
    else
      let after = String.sub rest 1 (String.length rest - 1) in
      let value = U.trim_start after in
      if value <> "" then Some (String.sub arg 0 n, value) else if after <> "" then Some (String.sub arg 0 n, after) else None

let parse_call words issues =
  let usage = "a call is written '[이름: 인자, …]', '[이름공간 이름: 인자, …]' or '[N은 이름: 인자, …]'" in
  let text = String.concat " " words in
  let colon = Option.get (colon_at text) in
  let head = merge_genitives (List.filter (fun w -> w <> "") (String.split_on_char ' ' (U.trim (String.sub text 0 colon)))) in
  let tail = U.trim (String.sub text (colon + 1) (String.length text - colon - 1)) in
  if List.length head = 3 && nth head 2 = "따라" && ends ~suffix:"에" (nth head 1) then parse_match head tail issues
  else begin
    let args = if tail = "" then [] else split_top tail "," in
    if List.exists (( = ) "") args then fail bad_call (sprintf "an argument is missing: %s" usage);
    (* Targets: phrases in 과/와, then one in 은/는/이/가; or none. Lint belongs to a reading. *)
    let targets_of ws lint =
      let count = List.length ws in
      let rec go i = function
        | [] -> Some []
        | w :: rest -> (
            let p = List.find_opt (fun (form, _, _) -> ends_after ~suffix:form w) particles in
            let role = if i = count - 1 then Subject else And in
            match p with
            | Some (_, r, _) when r = role ->
                let stem = (phrase w lint).stem in
                if (not (is_noun stem)) || is_reserved stem then None else Option.map (fun r -> stem :: r) (go (i + 1) rest)
            | _ -> None)
      in
      go 0 ws
    in
    let readings = ref [] and twice = ref None in
    List.iter
      (fun size ->
        let count = List.length head in
        let callee = if count >= size then slice head (count - size) count else [] in
        if List.length callee = size && List.for_all is_noun callee then begin
          let lint = ref [] in
          match targets_of (slice head 0 (count - size)) lint with
          | None -> ()
          | Some targets -> (
              let rec repeated seen = function [] -> None | t :: r -> if List.mem t seen then Some t else repeated (t :: seen) r in
              match repeated [] targets with
              | Some t -> if !twice = None then twice := Some t
              | None -> readings := { targets; callee; lint = List.rev !lint } :: !readings)
        end)
      [ 2; 1 ];
    let readings = List.rev !readings in
    (match readings, !twice with
    | [], Some t -> fail bad_call (sprintf "'%s' would receive two results; each result needs its own noun" t)
    | [], None -> fail bad_call usage
    | _ -> ());
    let named = List.map (fun arg -> if starts ~prefix:"\"" arg then None else named_arg arg) args in
    if List.exists Option.is_some named && not (List.for_all Option.is_some named) then fail bad_call "write every argument by name ('가로=3') or none";
    let all_named = named <> [] && List.for_all Option.is_some named in
    let fields = if all_named then Some (List.map (fun m -> fst (Option.get m)) named) else None in
    let args = if all_named then List.map (fun m -> expr (U.trim (snd (Option.get m)))) named else List.map expr args in
    Call { readings; args; fields }
  end

let parse_act words issues =
  if colon_at (String.concat " " words) <> None then parse_call words issues
  else begin
    let l = last words and rest = drop_last 1 words in
    if List.exists (fun e -> ends ~suffix:e l) past_verb_endings then fail verb_tense "verbs are present tense only (더한다, not 더했다); only states take tense";
    if List.length words = 1 && l = "끝이다" then End
    else if l = "이다" then fail wrong_roles "write the value and 이다 as one word: 'N은 3이다'"
    else if ends_after ~suffix:"이다" l then begin
      let value = chop ~suffix:"이다" l in
      if rest = [] then fail wrong_roles "a statement is written 'N은 E이다' (one subject, one value)";
      let spoken = List.tl rest in
      let subject = phrase (List.hd rest) issues in
      if subject.role <> Subject then fail wrong_roles "a statement is written 'N은 E이다' (one subject, one value)";
      if spoken <> [] then let p = place subject.stem in Assign (p, value_expr (spoken @ [ value ]))
      else if subject.stem = "여기" && value = "처음" then Anchor
      else if subject.stem = "이때" then Mark (noun value)
      else if subject.stem = "끝" && value = "처음" then Back
      else if value = "미정" then Declare (noun subject.stem)
      else let p = place subject.stem in Assign (p, expr value)
    end
    else begin
      (match List.assoc_opt l later_verbs with
      | Some later -> fail feature_later (sprintf "'%s' (%s) is not part of the present-tense core yet" l later)
      | None -> ());
      if not (List.mem l present_verbs) then fail unknown_sentence (sprintf "unknown sentence: no known predicate '%s'" l);
      if l = "돌아간다" then begin
        if rest <> [] then fail bad_return "'돌아간다' returns nothing and takes no phrases; to return values write 'E을 돌려준다'";
        Return []
      end
      else if l = "돌려준다" then begin
        let usage = "values are returned as 'E을 돌려준다' or 'E와 F를 돌려준다'" in
        if rest = [] then fail bad_return (sprintf "%s; '돌아간다' returns nothing" usage);
        let phrases = List.map (fun w -> phrase w issues) rest in
        let count = List.length phrases in
        List.iteri (fun i p -> if p.role <> (if i = count - 1 then Object else And) then fail bad_return usage) phrases;
        Return (List.map (fun p -> expr p.stem) phrases)
      end
      else
        let found = roles rest issues in
        let get r = stem_of r found in
        match l with
        | "더한다" -> expect_roles l found [ Target; Object ] "N에 E을 더한다"; let p = place (get Target) in Add (p, expr (get Object))
        | "뺀다" -> expect_roles l found [ Source; Object ] "N에서 E을 뺀다"; let p = place (get Source) in Subtract (p, expr (get Object))
        | "곱한다" -> expect_roles l found [ Target; Object ] "N에 E을 곱한다"; let p = place (get Target) in Multiply (p, expr (get Object))
        | "나눈다" -> expect_roles l found [ Object; Direction ] "N을 E로 나눈다"; let p = place (get Object) in Divide (p, expr (get Direction))
        | "온다" ->
            expect_roles l found [ Subject; Source ] "N이 다음에서 온다";
            if get Source <> "다음" then fail wrong_roles "a value comes from the future: 'N이 다음에서 온다'";
            Receive (noun (get Subject))
        | "보낸다" ->
            expect_roles l found [ Object; Direction ] "N을 전으로 보낸다";
            if get Direction <> "전" then fail wrong_roles "a value is sent to the past: 'N을 전으로 보낸다'";
            Send (noun (get Object))
        | "말한다" -> expect_roles l found [ Object ] "E을 말한다"; Say (expr (get Object))
        | "본다" -> (
            expect_roles l found [ Object ] "방향을 본다";
            let word = get Object in
            match List.assoc_opt word turn_words, List.assoc_opt word compass_words with
            | Some t, _ -> Turn t
            | None, Some c -> Face c
            | None, None ->
                fail unknown_direction (sprintf "'%s' is not a direction to look: %s" word (String.concat ", " (List.map fst turn_words @ List.map fst compass_words))))
        | _ -> (
            expect_roles l found [ Direction ] "방향으로 간다";
            let word = get Direction in
            match List.assoc_opt word step_words, List.assoc_opt word floor_words with
            | Some r, _ -> Step r
            | None, Some d -> Floor d
            | None, None ->
                fail unknown_direction (sprintf "'%s' is not a direction to go: %s" word (String.concat ", " (List.map fst step_words @ List.map fst floor_words))))
    end
  end

let orders = [ ("크면", Gt); ("작으면", Lt); ("크거나 같으면", Ge); ("작거나 같으면", Le) ]

let parse_condition words issues =
  let usage = "a condition is written 'N이 E이면', 'N이 E이 아니면' or 'N이 E보다 크면' (작으면, 크거나 같으면, 작거나 같으면)" in
  let l = last words in
  let ordering = if l = "같으면" then nth words (List.length words - 2) ^ " 같으면" else l in
  match List.assoc_opt ordering orders with
  | Some op ->
      let head = drop_last (if ordering = l then 1 else 2) words in
      if List.length head <> 2 || not (ends_after ~suffix:"보다" (nth head 1)) then fail bad_conditional usage;
      let left = phrase (nth head 0) issues in
      if left.role <> Subject then fail bad_conditional usage;
      let left = expr left.stem in
      { left; right = expr (chop ~suffix:"보다" (nth head 1)); negated = false; order = Some op }
  | None ->
      if l = "아니면" then begin
        if List.length words <> 3 then fail bad_conditional usage;
        let left = phrase (nth words 0) issues in
        let right = phrase (nth words 1) issues in
        if left.role <> Subject || right.role <> Subject then fail bad_conditional usage;
        let left = expr left.stem in
        { left; right = expr right.stem; negated = true; order = None }
      end
      else begin
        if List.length words <> 2 then fail bad_conditional usage;
        let left = phrase (nth words 0) issues in
        if left.role <> Subject then fail bad_conditional usage;
        let left = expr left.stem in
        { left; right = expr (chop ~suffix:"이면" l); negated = false; order = None }
      end

let is_condition_end w =
  w = "아니면" || w = "크면" || w = "작으면" || w = "같으면" || ends_after ~suffix:"이면" w || ends ~suffix:"것이라면" w || ends ~suffix:"었다면" w

let find_index p l =
  let rec go i = function [] -> None | x :: r -> if p i x then Some i else go (i + 1) r in
  go 0 l

let parse text =
  let issues = ref [] in
  try
    let trimmed = U.trim text in
    let is_call = colon_at trimmed <> None in
    if (not (ends ~suffix:"." trimmed)) && not is_call then fail no_full_stop "a sentence ends with '.'";
    let body = if ends ~suffix:"." trimmed then chop ~suffix:"." trimmed else trimmed in
    let words = merge_genitives (eojeols body) in
    if words = [] then fail unknown_sentence "empty sentence";
    let call_word = find_index (fun _ w -> colon_at w <> None) words in
    let condition_end = find_index (fun i w -> (match call_word with None -> true | Some c -> i < c) && is_condition_end w) words in
    match condition_end with
    | None ->
        let relation = if is_call then None else parse_relation words issues in
        let sentence = match relation with Some r -> Relation r | None -> Act (parse_act words issues) in
        { sentence = Some sentence; issues = List.rev !issues }
    | Some k ->
        let e = nth words k in
        if ends ~suffix:"것이라면" e then fail temporal_later "future conditionals (일 것이라면) are experimental and not part of the core";
        if ends ~suffix:"었다면" e then fail temporal_later "past conditionals (이었다면) are experimental and not part of the core";
        let condition = parse_condition (slice words 0 (k + 1)) issues in
        let consequence = slice words (k + 1) (List.length words) in
        if consequence = [] then fail bad_conditional "a condition needs a consequence: 'N이 E이면 ⟨act⟩'";
        if List.exists is_condition_end consequence then fail bad_conditional "a consequence cannot itself be conditional";
        if colon_at (String.concat " " consequence) = None && parse_relation consequence (ref []) <> None then
          fail bad_conditional "a consequence must be present tense; a relation cannot depend on a condition";
        let then_ = parse_act consequence issues in
        if then_ = Anchor then fail bad_conditional "'여기가 처음이다' cannot be conditional; an anchor is a place";
        { sentence = Some (When (condition, then_)); issues = List.rev !issues }
  with Sentence_error (code, message) -> { sentence = None; issues = List.rev ({ code; severity = Diagnostic.Error; message } :: !issues) }
