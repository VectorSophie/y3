type ending = Vowel | Rieul | Consonant
type pair = Topic | Subject | Object | Direction | And

let syllable_ending c =
  let code = Uchar.to_int c in
  if code < 0xac00 || code > 0xd7a3 then None
  else match (code - 0xac00) mod 28 with 0 -> Some Vowel | 8 -> Some Rieul | _ -> Some Consonant

let digit_readings = [| "영"; "일"; "이"; "삼"; "사"; "오"; "육"; "칠"; "팔"; "구" |]

(* The reading of an integer's last word: 3 → 삼, 20 → 이십 (ends in 십), 1000 → 천. *)
let last_reading digits =
  let s = if String.starts_with ~prefix:"-" digits then String.sub digits 1 (String.length digits - 1) else digits in
  let lead = ref 0 in
  while !lead < String.length s - 1 && s.[!lead] = '0' do incr lead done;
  let s = String.sub s !lead (String.length s - !lead) in
  if String.for_all (( = ) '0') s then "영"
  else
    let last = Char.code s.[String.length s - 1] - 48 in
    if last <> 0 then digit_readings.(last)
    else
      let zeros = ref 0 in
      while s.[String.length s - 1 - !zeros] = '0' do incr zeros done;
      match !zeros with
      | 1 -> "십" | 2 -> "백" | 3 -> "천"
      | z when z <= 7 -> "만" | z when z <= 11 -> "억" | z when z <= 15 -> "조" | _ -> "경"

let is_integer w =
  let s = if String.starts_with ~prefix:"-" w then String.sub w 1 (String.length w - 1) else w in
  Unicode.is_digits s

let last_scalar s = let a = Unicode.decode s in if Array.length a = 0 then None else Some a.(Array.length a - 1)

let ending_of word =
  if is_integer word then Option.bind (last_scalar (last_reading word)) syllable_ending
  else
    let n = String.length word in
    let unquoted = if n >= 2 && word.[0] = '"' && word.[n - 1] = '"' then String.sub word 1 (n - 2) else word in
    Option.bind (last_scalar unquoted) syllable_ending

let allomorphs = function
  | Topic -> ("은", "는") | Subject -> ("이", "가") | Object -> ("을", "를") | Direction -> ("으로", "로") | And -> ("과", "와")

let canonical_particle pair ending =
  let consonant, vowel = allomorphs pair in
  match ending with
  | Vowel -> vowel
  | Rieul when pair = Direction -> vowel (* 길로, 1로 *)
  | _ -> consonant
