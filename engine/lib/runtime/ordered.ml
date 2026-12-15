(* A table that remembers the order keys were first added, as a JavaScript Map does: what
   the runtime reports (final values, open channels) comes out in that order. *)

type ('k, 'v) t = { table : ('k, 'v) Hashtbl.t; mutable order : 'k list  (** newest first *) }

let create () = { table = Hashtbl.create 16; order = [] }
let find t k = Hashtbl.find_opt t.table k
let set t k v = if not (Hashtbl.mem t.table k) then t.order <- k :: t.order; Hashtbl.replace t.table k v
let copy t = { table = Hashtbl.copy t.table; order = t.order }
let bindings t = List.rev_map (fun k -> (k, Hashtbl.find t.table k)) t.order
