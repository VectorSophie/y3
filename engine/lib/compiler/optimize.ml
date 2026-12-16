(* MIR optimisations (docs/internals/compiler-pipeline.md §6). They rewrite registers inside
   one step and nothing else: no node, edge, cell, orientation, noun, temporal operation,
   built-in call or branch test is ever removed, moved or merged.

     fold     arithmetic on constants (never an operation that would FAULT: a fault must
              happen at its own step); `now` of a constant
     neutral  x+0, x-0, x×1, x÷1 on fixed-width integers; x-(+0.0), x×1.0, x÷1.0 on floats
              (not x+0.0, which turns -0.0 into +0.0). Never on bigint, the one type that
              can be symbolic: temporal classification stays untouched.
     copy     uses of a register copied from another read the original
     dead     constants and copies nobody reads are dropped *)

open Y3_semantics
open Mir

type stats = { mutable folded : int; mutable neutral : int; mutable copies : int; mutable dead : int }

let is_zero = function Value.Int z -> Z.equal z Z.zero | Float (f, _) -> f = 0. && not (Float.sign_bit f) | _ -> false
let is_one = function Value.Int z -> Z.equal z Z.one | Float (f, _) -> f = 1. | _ -> false

let optimize_step stats step =
  (* Registers written exactly once in this step: only those are safe to reason about. *)
  let writes = Hashtbl.create 32 in
  let wrote r = Hashtbl.replace writes r (1 + Option.value (Hashtbl.find_opt writes r) ~default:0) in
  List.iter (fun b -> List.iter (fun o -> Option.iter wrote (dst o); match o with Test { binds; _ } -> List.iter (fun (_, r) -> wrote r) binds | _ -> ()) b.ops) step;
  let once r = Hashtbl.find_opt writes r = Some 1 in
  let constants = Hashtbl.create 16 (* a folded value keeps its static type *) and alias = Hashtbl.create 16 in
  let rec resolve r = match Hashtbl.find_opt alias r with Some x -> resolve x | None -> r in
  let constant = Hashtbl.find_opt constants in
  let fold dst value ty =
    stats.folded <- stats.folded + 1;
    Hashtbl.replace constants dst (value, ty);
    Const { dst; value; ty }
  in
  (* Blocks of a step are visited in id order; a register is only folded or aliased when its
     single definition dominates its uses, which holds for every register the lowering
     writes once (a step's blocks are a tree joined only through match results, and those
     are written in several arms, so they are never written once). *)
  let rewrite o =
    match map_reads resolve o with
    | Const { dst; value; ty } as o -> if once dst then Hashtbl.replace constants dst (value, ty); o
    | Move { dst; src } as o when once dst && once src ->
        Hashtbl.replace alias dst src;
        stats.copies <- stats.copies + 1;
        Option.iter (Hashtbl.replace constants dst) (constant src);
        o
    | Now { dst; src; _ } as o when once dst -> ( match constant src with Some (v, ty) -> fold dst v ty | None -> o)
    | Arith { dst; op; ty; a; b } as o when ty <> "bigint" && once dst -> (
        match (constant a, constant b) with
        | Some (x, _), Some (y, _) -> (
            (* One that faults is left to fault at its own step. *)
            match Numeric.arith op ty x y with v -> fold dst v (Types.Prim ty) | exception Fault.Fault { numeric = true; _ } -> o)
        | None, Some (y, _) when once a && (match op with Add -> (not (Types.is_float ty)) && is_zero y | Sub -> is_zero y | Mul | Div -> is_one y | Rem -> false) ->
            stats.neutral <- stats.neutral + 1;
            Hashtbl.replace alias dst a;
            Move { dst; src = a }
        | _ -> o)
    | o -> o
  in
  List.iter
    (fun b ->
      b.ops <- List.map rewrite b.ops;
      b.terminator <- map_terminator_reads resolve b.terminator)
    step;
  (* Dead temporaries: constants and copies whose register nobody reads. *)
  let rec sweep () =
    let read = Hashtbl.create 32 in
    let note r = Hashtbl.replace read r () in
    List.iter (fun b -> List.iter (fun o -> List.iter note (reads o)) b.ops; List.iter note (terminator_reads b.terminator)) step;
    let before = stats.dead in
    let live = function (Const { dst; _ } | Move { dst; _ }) when once dst && not (Hashtbl.mem read dst) -> stats.dead <- stats.dead + 1; false | _ -> true in
    List.iter (fun b -> b.ops <- List.filter live b.ops) step;
    if stats.dead > before then sweep ()
  in
  sweep ()

let run mir =
  let stats = { folded = 0; neutral = 0; copies = 0; dead = 0 } in
  let blocks = Array.map (fun b -> { b with ops = b.ops }) mir.blocks in
  let steps = Array.make (Array.length mir.cfg.nodes) [] in
  Array.iter (fun b -> steps.(b.node) <- b :: steps.(b.node)) blocks;
  Array.iter (fun step -> optimize_step stats (List.rev step)) steps;
  ({ mir with blocks }, stats)
