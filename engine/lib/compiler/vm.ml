(* The bytecode VM. It runs a verified executable and never sees Korean or space: control flow
   comes from the compiled spatial CFG. Every semantic action is a call into the runtime
   core or a shared evaluation operation, the same ones the HIR interpreter uses, so the VM
   has no semantics of its own (docs/internals/compiler-pipeline.md §5).

   The run loop is shared with the WebAssembly backend: only the blocks inside a step are
   executed differently. *)

open Y3_semantics
module C = Y3_runtime.Core
module M = Y3_runtime.Machine
module E = Y3_runtime.Evaluate
module Ops = E.Ops

(* An executable that breaks the VM's invariants. *)
exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

(* Registers, as one backend keeps them. *)
type registers = { read : int -> C.value; write : int -> C.value -> unit }

let execute rt regs (o : Mir.op) =
  let read = regs.read in
  let value r = match read r with C.Concrete v -> v | Symbolic _ -> error "register r%d must hold a concrete value here" r in
  let concrete dst v = regs.write dst (C.Concrete v) in
  match o with
  | Const { dst; value; _ } -> concrete dst value
  | Load { dst; noun } -> regs.write dst (C.bound rt noun)
  | Recorded { dst; noun } -> regs.write dst (C.recorded rt noun)
  | Anchor_read { dst; noun; start } -> regs.write dst (C.anchor_read rt noun start)
  | Moment_read { dst; noun; moment; next } -> regs.write dst (C.moment_read rt noun moment next)
  | Move { dst; src } -> regs.write dst (read src)
  | Arith { dst; op; ty; a; b } -> let left = read a in regs.write dst (C.arithmetic rt op ty left (read b))
  | Now { dst; src; purpose } -> concrete dst (C.now_value rt (read src) purpose)
  | Not { dst; a } -> concrete dst (Ops.not_ (value a))
  | Eq { dst; a; b } -> concrete dst (Ops.eq (value a) (value b))
  | Order { dst; order; a; b } -> concrete dst (Ops.order order (value a) (value b))
  | Builtin { dst; callee; args; types } -> regs.write dst (E.call_builtin rt callee (List.map read args) types)
  | Foreign { dst; callee; args } -> concrete dst (C.foreign rt callee (List.map value args))
  | Construct { dst; type_; variant; fields; _ } -> concrete dst (Ops.construct type_ variant (List.map value fields))
  | Field { dst; record; index; name } -> concrete dst (Ops.field (value record) index name)
  | Check_field { record; index; name } -> Ops.check_field (value record) index name
  | Set_field { dst; record; index; value = v } -> concrete dst (Ops.set_field (value record) index (value v))
  | Array { dst; elements; _ } -> concrete dst (Ops.array (List.map value elements))
  | Index { dst; base; index } -> concrete dst (Ops.index (value base) (value index))
  | Check_writable { base } -> Ops.check_writable (value base)
  | Write_position { dst; base; index } -> concrete dst (Ops.write_position (value base) (value index))
  | Set_index { dst; base; at; value = v } -> concrete dst (Ops.set_index (value base) (value at) (value v))
  | Slice_bound { dst; base; bound } -> concrete dst (Ops.slice_bound (value base) (value bound))
  | Slice { dst; base; from; to_ } -> concrete dst (Ops.slice (value base) (value from) (value to_))
  | Length { dst; base } -> concrete dst (Ops.length (value base))
  | Test { dst; scrutinee; pattern; binds } ->
      let bound = E.match_pattern pattern (value scrutinee) [] in
      Option.iter (fun bound -> List.iter (fun (local, r) -> concrete r (List.assoc local bound)) binds) bound;
      concrete dst (Bool (bound <> None))
  | Assign { noun; src } -> C.assign rt noun (read src)
  | Declare n -> C.declare rt n
  | Receive n -> C.receive rt n
  | Send n -> C.send rt n
  | Past_left { dst; noun; start } -> regs.write dst (C.past_left rt noun start)
  | Past { left; right; start } -> C.past rt (read left) (read right) start
  | Promise { noun; src } -> C.promise rt noun (read src)
  | Fixed_point -> C.fixed_point rt
  | Mark m -> C.mark rt m
  | Order_later { order; left; right } -> C.order_later rt order (read left) (read right)
  | Anchor pose -> C.anchor rt pose
  | Leave -> C.leave_innermost rt
  | End -> C.end_ rt

(* A statement's condition, through the runtime core (it reports the test effect). *)
let test rt read : Mir.test -> bool = function
  | Equal { a; b; negated } -> C.test_equality rt (read a) (read b) negated
  | Ordered { order; a; b } -> C.test_order rt order (read a) (read b)
  | Holds a -> C.test_bool rt (read a)

(* An `if` terminator's condition: a concrete Bool (a pattern test's result). *)
let truth = function C.Concrete (Value.Bool b) -> b | Concrete _ -> false | Symbolic _ -> error "a branch condition must be concrete"

let block (exe : Executable.t) id = if id >= 0 && id < Array.length exe.blocks then exe.blocks.(id) else error "block b%d does not exist" id

(* A backend runs the blocks of one step, from its first block to the block that leaves the
   node: that block, and the registers its terminator reads. *)
type stepper = int -> Mir.block * (int -> C.value)

(* The VM's blocks: registers in an array, branches inside the step taken here. *)
let stepper (exe : Executable.t) rt : stepper =
 fun first ->
  let regs = Array.make exe.registers None in
  let read r = match if r >= 0 && r < exe.registers then regs.(r) else None with Some v -> v | None -> error "register r%d is read before it is written" r in
  let write r v = if r >= 0 && r < exe.registers then regs.(r) <- Some v else error "register r%d does not exist" r in
  let rec go (b : Mir.block) =
    List.iter (execute rt { read; write }) b.ops;
    let next yes then_ otherwise = go (block exe (if yes then then_ else otherwise)) in
    match b.terminator with
    | Branch t -> next (test rt read t.test) t.then_ t.otherwise
    | If t -> next (truth (read t.cond)) t.then_ t.otherwise
    | Goto id -> go (block exe id)
    | Unreachable reason -> error "%s" reason
    | Edge _ | Back _ | Call _ | Return _ -> (b, read)
  in
  go (block exe first)

(* The trace's call and return instructions name a space for the machine; the VM has none. *)
let no_space : Y3_space.Volume.t = { manifest = None; layers = [||] }

(* The run: steps, the trace, faults, and how edges, back edges, calls and returns complete a
   step. *)
let run_with backend ?max_steps ?host ?replay (loaded : Bytecode.loaded) =
  let exe = loaded.executable and program = loaded.program in
  let max_steps = Option.value max_steps ~default:loaded.max_steps in
  let rt = C.create ?host ?replay program in
  let run_blocks : stepper = backend exe rt in
  let continuations = Stack.create () in
  (* One step: the node's blocks, then the terminator that leaves the node. *)
  let run_step id (node : Executable.node) =
    let follow (e : Cfg.edge) =
      match (e.instruction, e.next) with Some i, Some next -> (i, next, e.target) | _ -> error "an edge that does not say where it leads"
    in
    let b, read = run_blocks exe.node_block.(id) in
    if b.node <> id then error "block b%d is not a block of this step" b.id;
    match b.terminator with
    | Edge e -> follow e
    | Back e -> (
        let anchor = C.back_edge rt (* FAULT here when no loop is open *) in
        match e with Some e when e.next = Some anchor -> follow e | _ -> error "the runtime's open loop disagrees with the CFG")
    | Call { plane; args; results; edge } -> (
        match edge.target with
        | Call t ->
            let procedure = match List.assoc_opt plane program.procedures with Some p -> p | None -> error "no callable plane %s" plane in
            let label = C.call_enter rt procedure (List.map read args) node.pose results in
            Stack.push t.continuation continuations;
            (M.Call { space = no_space; to_ = C.call_entry; label }, C.call_entry, t.entry)
        | _ -> error "a call edge must lead to a call")
    | Return values ->
        let return_to, caller = C.call_return rt (List.map read values) in
        let next = M.next_pose return_to M.Nop in
        let target = match Stack.pop_opt continuations with Some t -> t | None -> error "a return with no call to return to" in
        (match target with Cfg.Node n when exe.nodes.(n).pose <> next -> error "the frame's return pose disagrees with the CFG" | _ -> ());
        (M.Return { space = no_space; to_ = next; label = caller.label }, next, target)
    | _ -> error "block b%d does not leave its step" b.id
  in
  let trace = ref [] in
  let rec go steps (target : Cfg.target) : M.outcome option * int =
    Cancel.check ();
    if rt.stop <> None then (None, steps)
    else
      match target with
      | Node id -> (
          let node = exe.nodes.(id) in
          let position = node.pose.position in
          C.begin_step rt (steps + 1) position (Option.value node.sentence ~default:"");
          let frame = rt.frame.label in
          match run_step id node with
          | exception Fault.Fault { message; _ } -> (Some (M.Fault { steps; at = position; message }), steps)
          | exception C.Stopped ->
              (* Time stopped the run mid-cell: the step ends as if the cell moved forward. *)
              record steps node frame (M.Nop, M.next_pose node.pose M.Nop, Cfg.Void position)
          | taken -> record steps node frame taken)
      | Void at when steps = 0 -> (Some (M.Void { steps = 0; at; from = None }), 0)
      | _ -> error "execution reached a target that is not a cell with the run still going"
  and record steps node frame (instruction, next, target) =
    let steps = steps + 1 in
    let position = node.pose.position in
    trace :=
      { C.entry = { step = steps; at = position; orientation = node.pose.orientation; cell = node.sentence; instruction; next }; effects = C.effects rt; tframe = frame; ids = node.ids }
      :: !trace;
    let is_void = match target with Cfg.Void _ -> true | _ -> false in
    match M.step_outcome steps max_steps position next (target = Cfg.Halt) is_void with Some o -> (Some o, steps) | None -> go steps target
  in
  let outcome, steps = go 0 (List.assoc Cfg.main exe.entries) in
  C.finish rt outcome steps (List.rev !trace)

let run ?max_steps ?host ?replay loaded = run_with stepper ?max_steps ?host ?replay loaded
