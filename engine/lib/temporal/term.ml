(* Symbolic terms: what a value is known to be in terms of symbols that only the future can
   determine. Kept apart from concrete values on purpose: present-tense execution handles
   values, and only the temporal layer handles these. *)

open Y3_semantics
module IM = Map.Make (Int)

(* Σ cᵢ·αᵢ + k with integer coefficients: at least one non-zero coefficient, and never just a
   bare symbol (that is [Symbol]). *)
type t = Literal of Value.t | Symbol of int | Linear of Z.t * Z.t IM.t  (** constant, coefficients *)

type linear = { k : Z.t; cs : Z.t IM.t }

exception Error of string

(* The normal form of Σ cᵢ·αᵢ + k. *)
let of_linear { k; cs } =
  let cs = IM.filter (fun _ c -> not (Z.equal c Z.zero)) cs in
  match IM.bindings cs with
  | [] -> Literal (Int k)
  | [ (id, c) ] when Z.equal c Z.one && Z.equal k Z.zero -> Symbol id
  | _ -> Linear (k, cs)

(* The linear form of a numeric term, or None for any other value. *)
let to_linear = function
  | Literal (Int k) -> Some { k; cs = IM.empty }
  | Literal _ -> None
  | Symbol id -> Some { k = Z.zero; cs = IM.singleton id Z.one }
  | Linear (k, cs) -> Some { k; cs }

let numeric t = match to_linear t with Some l -> l | None -> raise (Error "arithmetic needs integers, not text")

(* a + sign·b, for numeric terms. *)
let combine a b sign =
  let l = numeric a in
  let r = numeric b in
  of_linear { k = Z.add l.k (Z.mul sign r.k); cs = IM.union (fun _ x y -> Some (Z.add x y)) l.cs (IM.map (Z.mul sign) r.cs) }

(* k·a, for a numeric term and a known integer k: still a straight line. *)
let scale a k = let l = numeric a in of_linear { k = Z.mul k l.k; cs = IM.map (Z.mul k) l.cs }

(* Whether a term carries an operational cause of its own, judged on its normal form: a
   concrete value does, and so does a non-zero constant. Symbols alone do not, so a neutral
   step (x + 0, x + 3 - 3) leaves a value exactly as uncaused as before. *)
let carries_cause = function Literal _ -> true | Symbol _ -> false | Linear (k, _) -> not (Z.equal k Z.zero)

let symbols = function Literal _ -> [] | Symbol id -> [ id ] | Linear (_, cs) -> List.map fst (IM.bindings cs)

(* Replaces symbols that have values; the result may still be symbolic. *)
let substitute t value_of =
  match t with
  | Literal _ -> t
  | Symbol id -> ( match value_of id with Some v -> Literal v | None -> t)
  | Linear (k, cs) ->
      let k, cs =
        IM.fold
          (fun id c (k, cs) ->
            match value_of id with
            | None -> (k, IM.add id c cs)
            | Some (Value.Int v) -> (Z.add k (Z.mul c v), cs)
            | Some _ -> raise (Error "a symbol in arithmetic was resolved to text"))
          cs (k, IM.empty)
      in
      of_linear { k; cs }

let equal a b =
  match (a, b) with
  | Literal x, Literal y -> Value.same x y
  | Symbol x, Symbol y -> x = y
  | Linear (k, cs), Linear (k', cs') -> Z.equal k k' && IM.equal Z.equal cs cs'
  | _ -> false

let format t label =
  match t with
  | Literal v -> Value.show v
  | Symbol id -> label id
  | Linear (k, cs) ->
      let parts =
        List.mapi
          (fun i (id, c) ->
            let m = Z.abs c in
            let body = if Z.equal m Z.one then label id else Z.to_string m ^ "·" ^ label id in
            if i = 0 then if Z.sign c < 0 then "-" ^ body else body else (if Z.sign c < 0 then "- " else "+ ") ^ body)
          (IM.bindings cs)
      in
      String.concat " " (if Z.equal k Z.zero then parts else parts @ [ (if Z.sign k < 0 then "- " else "+ ") ^ Z.to_string (Z.abs k) ])
