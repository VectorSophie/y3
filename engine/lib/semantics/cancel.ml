(* Giving up on work nobody waits for any more: the loops that can run long ask between
   steps. A host that can cancel says how ([poll]); without one nothing is ever cancelled. *)

exception Cancelled

let poll = ref (fun () -> false)
let check () = if !poll () then raise Cancelled
