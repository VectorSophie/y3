(* The temporal constraint graph: what values must relate across time
   (docs/internals/compiler-pipeline.md §3). A record kept beside the spatial CFG, never
   inside it: the runtime extends it as either engine runs. It solves nothing. *)

type symbol = { label : string; origin : string  (** 미정, 다음, 끝, 곱 *); noun : string; born : int; frame : string option }
type constraint_ = { id : int; step : int; source : string; equation : string; holds : bool  (** false: PARADOX *) }

type edge =
  | Mentions of { constraint_ : int; symbol : string }
  | Resolves of { constraint_ : int; symbol : string; value : string }
  | Fills of { symbol : string; step : int }  (** a retroactive dependency *)
  | Closes of { symbol : string; via : string }  (** a cycle closed on it *)

type t = { mutable symbols : symbol list; mutable constraints : constraint_ list; mutable edges : edge list }  (** newest first *)

let create () = { symbols = []; constraints = []; edges = [] }
