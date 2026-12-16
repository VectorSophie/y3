(* Digits come from exact rationals, never from printf: the C runtime's printf on Windows
   rounds long expansions wrongly. *)

let pow10 n = Q.of_bigint (Z.pow (Z.of_int 10) (abs n)) |> fun p -> if n >= 0 then p else Q.inv p

(* The decimal exponent n with 10^(n-1) <= q < 10^n, for q > 0. *)
let exponent q =
  let n = ref (int_of_float (Float.ceil (Float.log10 (Q.to_float q)))) in
  while Q.geq q (pow10 !n) do incr n done;
  while Q.lt q (pow10 (!n - 1)) do decr n done;
  !n

(* Ties to even, or upward (toPrecision: "pick the larger"). *)
let round ?(ties_up = false) q =
  let f = Z.fdiv (Q.num q) (Q.den q) in
  let c = Q.compare (Q.sub q (Q.of_bigint f)) (Q.of_ints 1 2) in
  if c > 0 || (c = 0 && (ties_up || Z.is_odd f)) then Z.succ f else f

(* x > 0 rounded to p significant digits: the digits, and n with value 0.d1…dp × 10^n. *)
let digits ?ties_up q p =
  let n = exponent q in
  let d = round ?ties_up (Q.mul q (pow10 (p - n))) in
  if Z.equal d (Z.pow (Z.of_int 10) p) then (Z.pow (Z.of_int 10) (p - 1), n + 1) else (d, n)

let to_precision x p =
  if x = 0. || not (Float.is_finite x) then x
  else
    let d, n = digits ~ties_up:true (Q.of_float (Float.abs x)) p in
    Float.copy_sign (Q.to_float (Q.mul (Q.of_bigint d) (pow10 (n - p)))) x

(* Shortest digits d1…dk and n with x = 0.d1…dk × 10^n: the first precision whose correctly
   rounded decimal reads back as x, which is also the closest such decimal (ECMAScript's
   choice). Reading back is decided exactly: inside x's rounding interval, whose ends
   belong to x when its significand is even. *)
let shortest x =
  let q = Q.of_float x in
  let below = Q.of_float (Float.pred x) and above = if Float.succ x = Float.infinity then Q.add q (Q.sub q (Q.of_float (Float.pred x))) else Q.of_float (Float.succ x) in
  let low = Q.div (Q.add below q) (Q.of_int 2) and high = Q.div (Q.add q above) (Q.of_int 2) in
  let even = Int64.logand (Int64.bits_of_float x) 1L = 0L in
  let inside c = if even then Q.geq c low && Q.leq c high else Q.gt c low && Q.lt c high in
  let rec go p =
    let d, n = digits q p in
    if p >= 17 || inside (Q.mul (Q.of_bigint d) (pow10 (n - p))) then (d, n) else go (p + 1)
  in
  let d, n = go 1 in
  let s = Z.to_string d in
  let k = ref (String.length s) in
  while !k > 1 && s.[!k - 1] = '0' do decr k done;
  (String.sub s 0 !k, n)

let to_string x =
  if Float.is_nan x then "NaN"
  else if x = Float.infinity then "Infinity"
  else if x = Float.neg_infinity then "-Infinity"
  else if x = 0. then "0"
  else
    let digits, n = shortest (Float.abs x) in
    let k = String.length digits in
    let sign = if x < 0. then "-" else "" in
    let body =
      if k <= n && n <= 21 then digits ^ String.make (n - k) '0'
      else if 0 < n && n <= 21 then String.sub digits 0 n ^ "." ^ String.sub digits n (k - n)
      else if -6 < n && n <= 0 then "0." ^ String.make (-n) '0' ^ digits
      else
        let e = n - 1 in
        let exp = (if e >= 0 then "e+" else "e-") ^ string_of_int (abs e) in
        if k = 1 then digits ^ exp else String.sub digits 0 1 ^ "." ^ String.sub digits 1 (k - 1) ^ exp
    in
    sign ^ body

let fround x = Int32.float_of_bits (Int32.bits_of_float x)

let format_float x width =
  if Float.is_nan x then "NaN"
  else if x = Float.infinity then "+Inf"
  else if x = Float.neg_infinity then "-Inf"
  else if x = 0. && 1. /. x < 0. then "-0.0"
  else
    let digits =
      if width <> 32 then to_string x
      else
        let rec go p = if p > 9 then to_string x else let c = to_precision x p in if fround c = x then to_string c else go (p + 1) in
        go 1
    in
    if String.exists (fun c -> c = '.' || c = 'e' || c = 'E') digits then digits else digits ^ ".0"
