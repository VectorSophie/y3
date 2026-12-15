(** JSON as the engine writes it. Values JSON cannot carry exactly are tagged:
    [{"$bigint": "…"}] for integers, [{"$number": "NaN" | "Infinity" | "-Infinity" | "-0"}]
    for floats outside JSON. The TypeScript oracle encodes the same way. *)

type t = Yojson.Safe.t

let str s : t = `String s
let int i : t = `Int i
let bool b : t = `Bool b
let null : t = `Null
let list f l : t = `List (List.map f l)
let obj fields : t = `Assoc fields
let opt f = function Some x -> f x | None -> `Null
let bigint z : t = `Assoc [ ("$bigint", `String (Z.to_string z)) ]

let number x : t =
  if Float.is_nan x then `Assoc [ ("$number", `String "NaN") ]
  else if x = Float.infinity then `Assoc [ ("$number", `String "Infinity") ]
  else if x = Float.neg_infinity then `Assoc [ ("$number", `String "-Infinity") ]
  else if x = 0. && 1. /. x < 0. then `Assoc [ ("$number", `String "-0") ]
  else if Float.is_integer x && Float.abs x < 1e15 then `Int (int_of_float x)
  else `Float x

(* Optional keys: present only when set, as in the TypeScript objects. *)
let some key f = function Some x -> [ (key, f x) ] | None -> []
let field key (j : t) = match j with `Assoc l -> List.assoc_opt key l | _ -> None

let get_string key j =
  match field key j with Some (`String s) -> s | _ -> invalid_arg (Printf.sprintf "expected a string '%s'" key)

(* The bytes JSON.stringify writes: no spaces, keys in order, numbers as ECMAScript prints
   them. Artifacts and replay logs are hashed, so this text is part of their format. *)
let to_text (j : t) =
  let b = Buffer.create 1024 in
  let rec go : t -> unit = function
    | `Null -> Buffer.add_string b "null"
    | `Bool x -> Buffer.add_string b (string_of_bool x)
    | `Int i -> Buffer.add_string b (string_of_int i)
    | `Intlit s -> Buffer.add_string b (Y3_text.Number_text.to_string (float_of_string s))
    | `Float f -> Buffer.add_string b (if Float.is_finite f then Y3_text.Number_text.to_string f else "null")
    | `String s -> Buffer.add_string b (Y3_text.Unicode.json_quote s)
    | `List l -> Buffer.add_char b '['; List.iteri (fun i x -> if i > 0 then Buffer.add_char b ','; go x) l; Buffer.add_char b ']'
    | `Assoc l ->
        Buffer.add_char b '{';
        List.iteri (fun i (k, x) -> if i > 0 then Buffer.add_char b ','; Buffer.add_string b (Y3_text.Unicode.json_quote k); Buffer.add_char b ':'; go x) l;
        Buffer.add_char b '}'
  in
  go j;
  Buffer.contents b
