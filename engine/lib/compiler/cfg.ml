(* The spatial CFG: where execution can go, compiled ahead of time
   (docs/internals/compiler-pipeline.md §2).

   A node is a cell executed in a state: the body, the full pose and the stack of open
   anchors, so the same cell can be several nodes. Edges follow from the cell's statement
   and that state, by the movement rules the machine uses. Cell existence is semantic: a
   blank cell is a node, and nothing here removes a node because its value is unused. *)

open Y3_semantics
open Y3_space
module M = Y3_runtime.Machine

(* The body of the main volume; every other body is a callable plane's id. *)
let main = "main"

(* Where an edge leads. *)
type target =
  | Node of int
  | Void of M.coordinate  (** no cell there: the run ends VOID *)
  | Halt
  | Return  (** to whatever call this activation came from *)
  | Call of { plane : string; entry : target; continuation : target }

type edge_kind = Forward | Turn | Face | Step | Floor | Back | Call_edge | Return_edge | End_edge

let edge_kinds =
  [ (Forward, "forward"); (Turn, "turn"); (Face, "face"); (Step, "step"); (Floor, "floor"); (Back, "back"); (Call_edge, "call"); (Return_edge, "return"); (End_edge, "end") ]

let edge_kind_name k = List.assoc k edge_kinds

(* One way out of a node. [instruction] and [next] are what the step reports in a trace: for
   a call, the callee's entry; for a return, decided by the frame at run time. *)
type edge = { kind : edge_kind; instruction : M.instruction option; next : M.pose option; target : target }

type exits =
  | Always of edge
  | Branch of { then_ : edge option; otherwise : edge }
  | Stuck  (** a back-edge with no open anchor can only FAULT *)

type node = {
  id : int;
  body : string;
  pose : M.pose;
  anchors : M.pose list;  (** open anchors, outermost first *)
  stmt : Hir.stmt option;  (** None: a blank cell *)
  exits : exits;
}

type t = { nodes : node array; entries : (string * target) list  (** where each body starts *) }

exception Error of string

let max_nodes = 200_000

let pose_key (p : M.pose) =
  let x, y, z = p.position in
  Printf.sprintf "%d,%d,%d:%s/%s" x y z (Orientation.name p.orientation.forward) (Orientation.name p.orientation.up)

let rec take n = function x :: rest when n > 0 -> x :: take (n - 1) rest | _ -> []

let build (program : Program.t) (start : M.pose) =
  let index = Hashtbl.create 256 and pending = Queue.create () and nodes = Dynarray.create () in
  let bodies = Hashtbl.create 8 in
  let add_body id (b : Program.body) =
    let cells = Hashtbl.create 64 in
    List.iter (fun (k, s) -> Hashtbl.replace cells k s) b.cells;
    Hashtbl.replace bodies id (b.space, cells)
  in
  add_body main program.main;
  List.iter (fun (id, (p : Program.procedure)) -> add_body id p.body) program.procedures;
  (* The node for a state, created on first sight; or VOID when no cell is there. *)
  let target body (pose : M.pose) anchors =
    let space, _ = Hashtbl.find bodies body in
    if M.void space pose.position then Void pose.position
    else
      let key = Printf.sprintf "%s|%s|%s" body (pose_key pose) (String.concat ";" (List.map pose_key anchors)) in
      match Hashtbl.find_opt index key with
      | Some id -> Node id
      | None ->
          let id = Hashtbl.length index in
          if id >= max_nodes then
            raise
              (Error
                 (Printf.sprintf
                    "the spatial CFG would exceed %d nodes: the program reaches too many (pose, open-loop) states, usually from many loop anchors reachable in many orders. This is a compiler resource limit, not a language rule; the HIR interpreter can still run it (--engine hir)"
                    max_nodes));
          Hashtbl.replace index key id;
          Queue.add (id, body, pose, anchors) pending;
          Node id
  in
  (* The edge a statement takes when it runs (for a branch: when its condition holds). *)
  let rec edge body (stmt : Hir.stmt option) (pose : M.pose) anchors =
    let move ?(after = anchors) kind instruction =
      let next = M.next_pose pose instruction in
      Some { kind; instruction = Some instruction; next = Some next; target = target body next after }
    in
    match Option.map (fun (s : Hir.stmt) -> s.s) stmt with
    | Some (Move r) -> move Step (M.Step r)
    | Some (Turn { turn = Some t; _ }) -> move Turn (M.Turn t)
    | Some (Turn { compass; _ }) -> move Face (M.Face (Option.get compass))
    | Some (Floor_move d) -> move Floor (M.Floor d)
    | Some Anchor ->
        (* An anchor already open is reached again (inner loops close); a new one opens. *)
        let after =
          match List.find_index (fun (a : M.pose) -> a.position = pose.position) anchors with
          | Some i -> take (i + 1) anchors
          | None -> anchors @ [ pose ]
        in
        move ~after Forward M.Nop
    | Some Back_edge -> (
        match List.rev anchors with
        | [] -> None (* FAULT: no loop to return to *)
        | innermost :: _ -> Some { kind = Back; instruction = Some (Jump innermost); next = Some innermost; target = target body innermost anchors })
    | Some End -> Some { kind = End_edge; instruction = Some M.End; next = Some pose; target = Halt }
    | Some (Return _) -> Some { kind = Return_edge; instruction = None; next = None; target = Return }
    | Some (Call_plane { plane; _ }) ->
        let after = M.next_pose pose M.Nop in
        let entry = target plane Y3_runtime.Core.call_entry [] in
        let continuation = target body after anchors in
        Some { kind = Call_edge; instruction = None; next = Some Y3_runtime.Core.call_entry; target = Call { plane; entry; continuation } }
    | Some (Branch { then_; _ }) -> edge body (Some then_) pose anchors
    | _ -> move Forward M.Nop
  in
  let main_entry = if program.main.space.layers = [||] then Void start.position else target main start [] in
  let entries = (main, main_entry) :: List.map (fun (id, _) -> (id, target id Y3_runtime.Core.call_entry [])) program.procedures in
  (* Nodes are numbered in discovery order, and built in that order too. *)
  while not (Queue.is_empty pending) do
    Cancel.check ();
    let id, body, pose, anchors = Queue.take pending in
    let _, cells = Hashtbl.find bodies body in
    let stmt = Hashtbl.find_opt cells (Program.coordinate_key pose.position) in
    let exits =
      match stmt with
      | Some { s = Branch { then_; _ }; _ } ->
          (* Not taken: on along forward; a conditional back-edge that fails leaves the loop. *)
          let left = if then_.s = Back_edge then take (List.length anchors - 1) anchors else anchors in
          let taken = edge body stmt pose anchors in
          let forward = M.next_pose pose M.Nop in
          Branch { then_ = taken; otherwise = { kind = Forward; instruction = Some M.Nop; next = Some forward; target = target body forward left } }
      | _ -> ( match edge body stmt pose anchors with Some e -> Always e | None -> Stuck)
    in
    Dynarray.add_last nodes { id; body; pose; anchors; stmt; exits }
  done;
  { nodes = Dynarray.to_array nodes; entries }

(* ---- A readable listing, for `y3 cfg`. *)

let at = Y3_runtime.Core.at_text

let format cfg =
  let p = Printf.sprintf in
  let rec to_ = function
    | Node n -> p "#%d" n
    | Void c -> "VOID " ^ at c
    | Halt -> "HALT"
    | Return -> "RETURN"
    | Call c -> p "CALL %s %s then %s" c.plane (to_ c.entry) (to_ c.continuation)
  in
  let line n =
    let anchors = if n.anchors = [] then "" else p "  anchors [%s]" (String.concat " " (List.map (fun (a : M.pose) -> at a.position) n.anchors)) in
    let out =
      match n.exits with
      | Always e -> p "%s → %s" (edge_kind_name e.kind) (to_ e.target)
      | Branch { then_ = Some e; otherwise } -> p "then %s → %s | else → %s" (edge_kind_name e.kind) (to_ e.target) (to_ otherwise.target)
      | Branch { then_ = None; _ } | Stuck -> "FAULT"
    in
    p "#%d %s %s %s/%s%s  %s  %s" n.id n.body (at n.pose.position)
      (Orientation.name n.pose.orientation.forward)
      (Orientation.name n.pose.orientation.up)
      anchors
      (match n.stmt with Some s -> Hir.stmt_name s | None -> "blank")
      out
  in
  String.concat "\n" (List.map (fun (body, t) -> p "entry %s: %s" body (to_ t)) cfg.entries @ List.map line (Array.to_list cfg.nodes)) ^ "\n"
