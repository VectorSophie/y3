(* What an engine runs: blocks of MIR, where each step and body starts, and the debug map
   that ties a CFG node back to the cell it came from. *)

open Y3_syntax
open Y3_semantics

(* What the debug map says about a CFG node: enough to run it and to report it. *)
type node = {
  body : string;
  pose : Y3_runtime.Machine.pose;
  sentence : string option;  (** None: a blank cell *)
  plane : string option;
  span : Ast.span option;
  ids : Ids.cell option;  (** the cell's stable identities, from an editor model *)
}

type t = {
  blocks : Mir.block array;
  node_block : int array;  (** node → the block its step starts with *)
  nodes : node array;
  entries : (string * Cfg.target) list;
  registers : int;
}

(* HIR → spatial CFG → MIR, with the debug map. *)
let compile (program : Program.t) start =
  let cfg = Cfg.build program start in
  let node (n : Cfg.node) =
    let body, name =
      if n.body = Cfg.main then (program.main, None) else let p = List.assoc n.body program.procedures in (p.body, Some p.name)
    in
    let at = Option.map (fun (s : Hir.stmt) -> s.at) n.stmt in
    let x, y, z = n.pose.position in
    let cell = Y3_space.Volume.lookup body.space x y z in
    { body = n.body; pose = n.pose; sentence = Option.bind cell (fun c -> c.sentence);
      plane = (match Option.bind at (fun (a : Hir.provenance) -> a.plane_name) with Some p -> Some p | None -> name);
      span = Option.map (fun (a : Hir.provenance) -> a.span) at; ids = Option.bind cell (fun c -> c.ids) }
  in
  (Mir.lower cfg, Array.map node cfg.nodes)

let of_mir (mir : Mir.t) nodes = { blocks = mir.blocks; node_block = mir.node_block; nodes; entries = mir.cfg.entries; registers = mir.registers }
