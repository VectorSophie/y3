(* How deep a plane looks in text. Projection only ever changes whitespace the parser
   ignores: indentation, the gap between cells, and column-alignment padding. *)

type t = Flat | Perspective | Strong
type style = { indent : int; gap : int; align : bool }

let all = [ ("flat", Flat); ("perspective", Perspective); ("strong", Strong) ]
let of_string s = List.assoc_opt s all

(* Definitions in the ※ section are drawn flat, whatever the projection. *)
let appendix = { indent = 0; gap = 1; align = true }

let style projection z =
  match projection with
  | Flat -> { indent = 0; gap = 1; align = true }
  | Perspective -> { indent = 4 * z; gap = 1; align = true }
  | Strong -> { indent = 5 * z; gap = max 0 (2 - z); align = z <= 1 } (* deeper planes are drawn narrower *)
