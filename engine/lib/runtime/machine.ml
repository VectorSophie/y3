(* The spatial machine: instructions, movement, how a run ends, and one step. Deterministic:
   the same space, manifest and decoder always produce the same steps and outcome. *)

open Y3_syntax
open Y3_space
module O = Orientation

type coordinate = int * int * int
type pose = Manifest.pose

type instruction =
  | Nop  (** a blank cell, or a sentence with no spatial effect *)
  | Turn of Direction.turn  (** change orientation, then advance *)
  | Face of Direction.compass
  | Step of Direction.relative  (** move once; orientation unchanged *)
  | Floor of int  (** z ± 1 *)
  | Jump of pose  (** back to a loop anchor the program already stood on *)
  | Call of { space : Volume.t; to_ : pose; label : string }
  | Return of { space : Volume.t; to_ : pose; label : string option  (** None: the main volume *) }
  | End

type outcome =
  | Halt of { steps : int; at : coordinate }
  | Void of { steps : int; at : coordinate; from : coordinate option }
  | Step_limit of { steps : int; pose : pose }
  | Fault of { steps : int; at : coordinate; message : string }

let offset (x, y, z) direction = let dx, dy, dz = O.vector direction in (x + dx, y + dy, z + dz)

(* Where an instruction leaves the pointer. End leaves it where it is; every other
   instruction moves exactly one cell: forward by default, or as it says. *)
let next_pose (pose : pose) = function
  | End -> pose
  | Jump to_ | Call { to_; _ } | Return { to_; _ } -> to_
  | Nop -> { pose with position = offset pose.position pose.orientation.forward }
  | Turn t -> let o = O.turn pose.orientation t in { position = offset pose.position o.forward; orientation = o }
  | Face c -> let o = O.face c in { position = offset pose.position o.forward; orientation = o }
  | Step r -> { pose with position = offset pose.position (O.world pose.orientation r) }
  | Floor d -> let x, y, z = pose.position in { pose with position = (x, y, z + d) }

type entry = { step : int; at : coordinate; orientation : O.t; cell : string option; instruction : instruction; next : pose }
type state = { space : Volume.t; pose : pose; steps : int; max_steps : int; outcome : outcome option }

let void space (x, y, z) = Volume.lookup space x y z = None

let create ?max_steps space (manifest : Manifest.t) =
  let pose = manifest.start in
  { space; pose; steps = 0; max_steps = Option.value max_steps ~default:manifest.max_steps;
    outcome = (if void space pose.position then Some (Void { steps = 0; at = pose.position; from = None }) else None) }

(* How a completed step ends the run, if it does: the one rule for every engine. An end
   cell halts; otherwise moving into VOID is VOID; otherwise the step limit. *)
let step_outcome steps max_steps position (next : pose) is_end next_is_void =
  if is_end then Some (Halt { steps; at = position })
  else if next_is_void then Some (Void { steps; at = next.position; from = Some position })
  else if steps >= max_steps then Some (Step_limit { steps; pose = next })
  else None

(* One step. [decode] turns a cell's sentence into an instruction, or an error (FAULT). *)
let step state decode =
  match state.outcome with
  | Some _ -> (state, None)
  | None -> (
      let x, y, z = state.pose.position in
      match Volume.lookup state.space x y z with
      | None -> ({ state with outcome = Some (Void { steps = state.steps; at = state.pose.position; from = None }) }, None)
      | Some cell -> (
          let decoded = match cell.sentence with None -> Ok Nop | Some s -> decode s state.pose in
          match decoded with
          | Error message -> ({ state with outcome = Some (Fault { steps = state.steps; at = state.pose.position; message }) }, None)
          | Ok instruction ->
              let steps = state.steps + 1 in
              let next = next_pose state.pose instruction in
              let entry = { step = steps; at = state.pose.position; orientation = state.pose.orientation; cell = cell.sentence; instruction; next } in
              let space = match instruction with Call { space; _ } | Return { space; _ } -> space | _ -> state.space in
              let outcome = step_outcome steps state.max_steps state.pose.position next (instruction = End) (void space next.position) in
              ({ state with space; pose = next; steps; outcome }, Some entry)))
