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

(* The bytes JSON.stringify writes: keys in order, numbers as ECMAScript prints them, and no
   spaces unless [indent] asks for lines. Artifacts and replay logs are hashed, so this text
   is part of their format. *)
let to_text ?indent (j : t) =
  let b = Buffer.create 1024 in
  let add = Buffer.add_string b in
  let quote s = add (Y3_text.Unicode.json_quote s) in
  let line depth = Option.iter (fun n -> add "\n"; add (String.make (n * depth) ' ')) indent in
  let rec go depth : t -> unit = function
    | `Null -> add "null"
    | `Bool x -> add (string_of_bool x)
    | `Int i -> add (string_of_int i)
    | `Intlit s -> add (Y3_text.Number_text.to_string (float_of_string s))
    | `Float f -> add (if Float.is_finite f then Y3_text.Number_text.to_string f else "null")
    | `String s -> quote s
    | `List [] -> add "[]"
    | `Assoc [] -> add "{}"
    | `List l -> inside depth '[' ']' (go (depth + 1)) l
    | `Assoc l -> inside depth '{' '}' (fun (k, x) -> quote k; add (if indent = None then ":" else ": "); go (depth + 1) x) l
  and inside : 'a. int -> char -> char -> ('a -> unit) -> 'a list -> unit =
   fun depth opening closing item l ->
    Buffer.add_char b opening;
    List.iteri (fun i x -> if i > 0 then Buffer.add_char b ','; line (depth + 1); item x) l;
    line depth;
    Buffer.add_char b closing
  in
  go 0 j;
  Buffer.contents b

exception Malformed

(* Reads exactly JSON (RFC 8259, as JSON.parse does). Yojson takes more: comments, bare
   field names, NaN, control characters in strings. What comes from a file is checked
   against the grammar first, so a damaged one is refused and not reinterpreted. *)
let read text : t =
  let n = String.length text and i = ref 0 in
  let peek () = if !i < n then text.[!i] else '\000' in
  let take c = if !i < n && text.[!i] = c then incr i else raise Malformed in
  let skip p = while !i < n && p text.[!i] do incr i done in
  let space () = skip (function ' ' | '\t' | '\n' | '\r' -> true | _ -> false) in
  let digits () =
    let from = !i in
    skip (function '0' .. '9' -> true | _ -> false);
    if !i = from then raise Malformed in
  let string () =
    take '"';
    while !i < n && text.[!i] <> '"' do
      if text.[!i] < ' ' then raise Malformed;
      if text.[!i] = '\\' then begin
        incr i;
        match peek () with
        | '"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't' -> incr i
        | 'u' -> incr i; for _ = 1 to 4 do (match peek () with '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> incr i | _ -> raise Malformed) done
        | _ -> raise Malformed
      end
      else incr i
    done;
    take '"' in
  let rec value () =
    space ();
    (match peek () with
     | '{' -> items '}' (fun () -> space (); string (); space (); take ':'; value ())
     | '[' -> items ']' value
     | '"' -> string ()
     | 't' -> String.iter take "true"
     | 'f' -> String.iter take "false"
     | 'n' -> String.iter take "null"
     | _ ->
       if peek () = '-' then incr i;
       if peek () = '0' then incr i else digits ();
       if peek () = '.' then (incr i; digits ());
       if peek () = 'e' || peek () = 'E' then (incr i; (match peek () with '+' | '-' -> incr i | _ -> ()); digits ()));
    space ()
  and items close item =
    incr i;
    space ();
    if peek () = close then incr i
    else begin
      item ();
      while peek () = ',' do incr i; item () done;
      take close
    end in
  value ();
  if !i <> n then raise Malformed;
  try Yojson.Safe.from_string text with Yojson.Json_error _ | Failure _ -> raise Malformed
