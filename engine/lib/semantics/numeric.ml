(* Y3 arithmetic: one definition of every numeric operation, by operation and operand type
   (docs/spec/runtime-model.md §1). Fixed-width integers are checked, never wrapped; floats
   are IEEE 754 at their width. Every backend agrees with this module. *)

open Value

type arith = Add | Sub | Mul | Div | Rem
type order = Lt | Le | Gt | Ge

let symbol = function Add -> "+" | Sub -> "-" | Mul -> "×" | Div -> "÷" | Rem -> "%"
let arith_name = function Add -> "add" | Sub -> "sub" | Mul -> "mul" | Div -> "div" | Rem -> "rem"
let order_name = function Lt -> "lt" | Le -> "le" | Gt -> "gt" | Ge -> "ge"

(* An integer rounded to [bits] significant bits, ties to even: exact, so the only rounding
   an int → f32 conversion does is this one. *)
let round_to_bits v bits =
  let m = Z.abs v in
  let shift = max 0 (Z.numbits m - bits) in
  if shift = 0 then v
  else
    let q = Z.shift_right m shift in
    let rest = Z.sub m (Z.shift_left q shift) in
    let half = Z.shift_left Z.one (shift - 1) in
    let up = Z.gt rest half || (Z.equal rest half && Z.is_odd q) in
    let r = Z.shift_left (if up then Z.succ q else q) shift in
    if Z.sign v < 0 then Z.neg r else r

(* The numeric type of a typed expression. *)
let numeric_type = function
  | Types.Prim n when Types.is_numeric n -> n
  | t -> failwith (Printf.sprintf "a numeric type was expected, not %s; the type checker should have caught this" (match t with Types.Prim n -> n | _ -> "a non-primitive"))

let range_text (lo, hi) = Z.to_string lo ^ " … " ^ Z.to_string hi

(* An integer of this type, or a fault: values never wrap. *)
let fit ty v what =
  if not (Types.is_integer ty) then failwith (ty ^ " is not an integer type");
  match Types.integer_range ty with
  | Some (lo, hi) when Z.lt v lo || Z.gt v hi -> Fault.fault ~numeric:true "%s overflow: %s = %s is outside %s" ty (what ()) (Z.to_string v) (range_text (lo, hi))
  | _ -> Int v

let arith op ty a b =
  if Types.is_float ty then
    match (a, b) with
    | Float (x, _), Float (y, _) ->
        let r = match op with Add -> x +. y | Sub -> x -. y | Mul -> x *. y | Div -> x /. y | Rem -> failwith "no remainder on floats; the type checker should have caught this" in
        float ~width:(if ty = "f32" then 32 else 64) r (* computed in binary64, rounded once to binary32 *)
    | _ -> failwith "float operands expected; the type checker should have caught this"
  else
    match (a, b) with
    | Int x, Int y ->
        let what () = Printf.sprintf "%s %s %s" (Z.to_string x) (symbol op) (Z.to_string y) in
        if (op = Div || op = Rem) && Z.equal y Z.zero then Fault.fault ~numeric:true "%s division by zero: %s" ty (what ());
        (* truncating division; a remainder takes the dividend's sign *)
        let r = match op with Add -> Z.add x y | Sub -> Z.sub x y | Mul -> Z.mul x y | Div -> Z.div x y | Rem -> Z.rem x y in
        fit ty r what
    | _ -> failwith "integer operands expected; the type checker should have caught this"

let order op a b =
  let cmp =
    match (a, b) with
    | Int x, Int y -> `Int (Z.compare x y)
    | Rune x, Rune y -> `Int (compare x y)
    | Float (x, _), Float (y, _) -> `Float (x, y)
    | Int x, Float (y, _) -> `Float (Z.to_float x, y)
    | Float (x, _), Int y -> `Float (x, Z.to_float y)
    | _ -> failwith "ordered values expected; the type checker should have caught this"
  in
  match cmp with
  | `Int c -> ( match op with Lt -> c < 0 | Le -> c <= 0 | Gt -> c > 0 | Ge -> c >= 0)
  | `Float (x, y) -> ( match op with Lt -> x < y | Le -> x <= y | Gt -> x > y | Ge -> x >= y) (* every comparison with NaN is false *)

(* An explicit conversion (docs/spec/runtime-model.md §1.3). *)
let convert target value =
  if Types.is_float target then
    let width = if target = "f32" then 32 else 64 in
    match value with
    | Float (v, _) -> float ~width v
    | Int z -> float ~width (Q.to_float (Q.of_bigint (if width = 32 then round_to_bits z 24 else z))) (* rounded once, ties to even *)
    | _ -> failwith "a number was expected; the type checker should have caught this"
  else
    let exact n shown =
      match Types.integer_range target with
      | Some (lo, hi) when Z.lt n lo || Z.gt n hi -> Fault.fault ~numeric:true "cannot convert %s to %s: outside %s" shown target (range_text (lo, hi))
      | _ -> Int n
    in
    match value with
    | Int z -> exact z (Z.to_string z)
    | Float (v, w) ->
        if not (Float.is_finite v) then Fault.fault ~numeric:true "cannot convert %s to %s" (format_float v w) target;
        exact (Z.of_float (Float.trunc v)) (format_float v w)
    | _ -> failwith "a number was expected; the type checker should have caught this"
