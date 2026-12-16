(* An ordinary run-time error the program itself caused (an overflow, an index out of range,
   a division by zero): the run ends with FAULT. Distinct from [Failure]/[Invalid_argument],
   which mean an internal invariant broke (the type checker let something through).
   [numeric]: an arithmetic fault, which constant folding leaves for run time. *)

exception Fault of { message : string; numeric : bool }

let fault ?(numeric = false) fmt = Printf.ksprintf (fun message -> raise (Fault { message; numeric })) fmt
let broken what = failwith (what ^ " was expected; the type checker should have caught this")
