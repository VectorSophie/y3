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
