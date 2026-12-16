(* The HIR interpreter: the reference engine. It finds control flow the way the language
   defines it, by moving a pointer through space, and evaluates HIR expression trees.
   Everything executing a statement does is a runtime-core service, shared with the VM. *)

open Y3_semantics
open Y3_space
module C = Core
module M = Machine
module E = Evaluate

let run ?max_steps ?host ?replay (program : Program.t) (manifest : Manifest.t) =
  let rt = C.create ?host ?replay program in
  (* Each body's cells by coordinate key. *)
  let tables = ref [] in
  let cells (body : Program.body) =
    match List.assq_opt body !tables with
    | Some t -> t
    | None ->
        let t = Hashtbl.create 64 in
        List.iter (fun (k, s) -> Hashtbl.replace t k s) body.cells;
        tables := (body, t) :: !tables;
        t
  in
  let at_key (x, y, z) = Hashtbl.find_opt (cells rt.frame.body) (Program.coordinate_key (x, y, z)) in
  let ev e = E.evaluate rt e in
  let condition (e : Hir.expr) =
    match e.node with
    | Eq (l, r) -> let left = ev l in C.test_equality rt left (ev r) false
    | Not { node = Eq (l, r); _ } -> let left = ev l in C.test_equality rt left (ev r) true
    | Compare (op, l, r) -> let left = ev l in C.test_order rt op left (ev r)
    | _ -> C.test_bool rt (ev e)
  in
  let rec execute (stmt : Hir.stmt) (pose : M.pose) : M.instruction =
    match stmt.s with
    | Store_noun { noun; value } -> C.assign rt noun (ev value); Nop
    | Eval e -> ignore (ev e); Nop
    | Temporal_declare n -> C.declare rt n; Nop
    | Temporal_receive n -> C.receive rt n; Nop
    | Temporal_send n -> C.send rt n; Nop
    | Temporal_assert { noun; start; value } ->
        let left = C.past_left rt noun start in
        (* A noun on the right keeps its symbolic identity, so the constraint says what it is about. *)
        let right = match value.node with Load_noun n -> C.recorded rt n | _ -> ev value in
        C.past rt left right start;
        Nop
    | Temporal_promise { noun; value } -> C.promise rt noun (ev value); Nop
    | Temporal_fixed_point -> C.fixed_point rt; Nop
    | Temporal_mark m -> C.mark rt m; Nop
    | Temporal_order { node = Compare (op, l, r); _ } -> let left = ev l in C.order_later rt op left (ev r); Nop
    | Temporal_order _ -> failwith "an ordering is a comparison"
    | Move r -> Step r
    | Turn { turn = Some t; _ } -> Turn t
    | Turn { compass; _ } -> Face (Option.get compass)
    | Floor_move d -> Floor d
    | Anchor -> C.anchor rt pose; Nop
    | Back_edge -> Jump (C.back_edge rt)
    | Call_plane { plane; args; results } ->
        let procedure = match List.assoc_opt plane program.procedures with Some p -> p | None -> failwith ("no callable plane " ^ plane ^ "; the compiler should have caught this") in
        (* Arguments are evaluated in the caller, and may be symbolic: a call passes a value
           through, it does not need it now. *)
        let values = List.map ev args in
        let label = C.call_enter rt procedure values pose results in
        Call { space = procedure.body.space; to_ = C.call_entry; label }
    | Return values ->
        let evaluated = List.map ev values in
        let return_to, caller = C.call_return rt evaluated in
        (* Back to the call cell's pose, orientation and all, then on as from any cell. *)
        Return { space = caller.body.space; to_ = M.next_pose return_to Nop; label = caller.label }
    | End -> C.end_ rt; End
    | Branch { condition = c; then_ } ->
        if condition c then execute then_ pose
        else begin
          if then_.s = Back_edge then C.leave_innermost rt;
          Nop
        end
  in
  let decode _ (pose : M.pose) =
    match at_key pose.position with
    | None -> Error "this cell was not compiled"
    | Some stmt -> ( try Ok (execute stmt pose) with Fault.Fault { message; _ } -> Error message | C.Stopped -> Ok M.Nop)
  in
  let state = ref (M.create ?max_steps program.main.space manifest) in
  let trace = ref [] in
  while !state.outcome = None && rt.stop = None do
    Cancel.check ();
    let position = !state.pose.position in
    C.begin_step rt (!state.steps + 1) position (match at_key position with Some s -> s.at.source | None -> "");
    let frame = rt.frame.label in
    let space = rt.frame.body.space in
    (* The machine's space and the innermost frame's body move together (call, return). *)
    if !state.space != space then failwith "the machine and the frame stack disagree about the current space";
    let next, entry = M.step !state decode in
    state := next;
    let x, y, z = position in
    let ids = Option.bind (Volume.lookup space x y z) (fun (c : Volume.cell) -> c.ids) in
    Option.iter (fun entry -> trace := { C.entry; effects = C.effects rt; tframe = frame; ids } :: !trace) entry
  done;
  C.finish rt !state.outcome !state.steps (List.rev !trace)
