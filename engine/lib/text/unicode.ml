(* sedlex carries the Unicode tables; one buffer per scalar keeps the interface small. *)
let classify c =
  let buf = Sedlexing.Utf8.from_string (let b = Buffer.create 4 in Buffer.add_utf_8_uchar b c; Buffer.contents b) in
  match%sedlex buf with
  | lu | ll | lt | lm | lo -> `L
  | nd | nl | no -> `N
  | _ -> `Other

let is_letter c =
  let i = Uchar.to_int c in
  if i < 0x80 then (i >= 0x41 && i <= 0x5a) || (i >= 0x61 && i <= 0x7a) else classify c = `L

let is_number c =
  let i = Uchar.to_int c in
  if i < 0x80 then i >= 0x30 && i <= 0x39 else classify c = `N

let is_space c =
  match Uchar.to_int c with
  | 0x09 | 0x0a | 0x0b | 0x0c | 0x0d | 0x20 | 0xa0 | 0x1680 | 0x2028 | 0x2029 | 0x202f | 0x205f | 0x3000 | 0xfeff -> true
  | i -> i >= 0x2000 && i <= 0x200a

let decode s =
  let out = ref [] and i = ref 0 in
  while !i < String.length s do
    let d = String.get_utf_8_uchar s !i in
    out := Uchar.utf_decode_uchar d :: !out;
    i := !i + Uchar.utf_decode_length d
  done;
  Array.of_list (List.rev !out)

let encode a i j =
  let b = Buffer.create (j - i) in
  for k = i to j - 1 do Buffer.add_utf_8_uchar b a.(k) done;
  Buffer.contents b

let of_uchar c = encode [| c |] 0 1
let uchar_utf16 c = if Uchar.to_int c > 0xffff then 2 else 1
let fold f acc s = Array.fold_left f acc (decode s)
let utf16_length s = fold (fun n c -> n + uchar_utf16 c) 0 s
let length s = Array.length (decode s)

let trim_bounds s =
  let a = decode s in
  let i = ref 0 and j = ref (Array.length a) in
  while !i < !j && is_space a.(!i) do incr i done;
  while !j > !i && is_space a.(!j - 1) do decr j done;
  (a, !i, !j)

let trim s = let a, i, j = trim_bounds s in encode a i j
let trim_start s = let a, i, _ = trim_bounds s in encode a i (Array.length a)
let trim_end s = let a = decode s in let j = ref (Array.length a) in while !j > 0 && is_space a.(!j - 1) do decr j done; encode a 0 !j

let collapse_spaces s =
  let b = Buffer.create (String.length s) and space = ref false in
  Array.iter (fun c -> if is_space c then space := true else (if !space then Buffer.add_char b ' '; space := false; Buffer.add_utf_8_uchar b c)) (decode s);
  if !space then Buffer.add_char b ' ';
  Buffer.contents b

let starts_with ~prefix s = String.starts_with ~prefix s
let ends_with ~suffix s = String.ends_with ~suffix s
let chop_suffix ~suffix s = if ends_with ~suffix s then String.sub s 0 (String.length s - String.length suffix) else s
let chop_prefix ~prefix s = if starts_with ~prefix s then String.sub s (String.length prefix) (String.length s - String.length prefix) else s

let index_of ~sub ?(from = 0) s =
  let n = String.length sub and m = String.length s in
  let rec go i = if i + n > m then None else if String.sub s i n = sub then Some i else go (i + 1) in
  go from

let contains ~sub s = index_of ~sub s <> None

let split_on ~sep s =
  let n = String.length sep in
  let rec go from acc =
    match index_of ~sub:sep ~from s with
    | Some i -> go (i + n) (String.sub s from (i - from) :: acc)
    | None -> List.rev (String.sub s from (String.length s - from) :: acc)
  in
  go 0 []

let is_name ?(dash = false) s =
  let a = decode s in
  Array.length a > 0
  && (is_letter a.(0) || a.(0) = Uchar.of_char '_')
  && Array.for_all (fun c -> is_letter c || is_number c || c = Uchar.of_char '_' || (dash && c = Uchar.of_char '-')) a

let name_prefix s =
  let a = decode s in
  if Array.length a = 0 || not (is_letter a.(0) || a.(0) = Uchar.of_char '_') then 0
  else begin
    let k = ref 1 in
    while !k < Array.length a && (is_letter a.(!k) || is_number a.(!k) || a.(!k) = Uchar.of_char '_') do incr k done;
    String.length (encode a 0 !k)
  end

let is_digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

let compare_utf16 a b =
  (* Code point order, except that a surrogate pair (astral) sorts below U+E000–U+FFFF. *)
  let key u = let c = Uchar.to_int u in if c >= 0x10000 then 0xD800 + ((c - 0x10000) lsr 10) else c in
  let a = decode a and b = decode b in
  let rec go i =
    if i >= Array.length a || i >= Array.length b then compare (Array.length a) (Array.length b)
    else
      let c = compare (key a.(i)) (key b.(i)) in
      if c <> 0 then c else let c = compare a.(i) b.(i) in if c <> 0 then c else go (i + 1)
  in
  go 0

(* ponytail: no Final_Sigma context (a word-final Σ lowers to σ, not ς as in ECMAScript);
   add it if Greek plane names ever need to fold exactly *)
let lowercase s =
  let b = Buffer.create (String.length s) in
  Array.iter (fun u -> match Uucp.Case.Map.to_lower u with `Self -> Buffer.add_utf_8_uchar b u | `Uchars us -> List.iter (Buffer.add_utf_8_uchar b) us) (decode s);
  Buffer.contents b

let json_quote s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (function
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\b' -> Buffer.add_string b "\\b"
      | '\012' -> Buffer.add_string b "\\f"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | c when Char.code c < 0x20 -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b
