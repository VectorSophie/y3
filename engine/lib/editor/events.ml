(* Structured runtime events for an editor (docs/internals/source-mapping.md § events): a view
   of a run's trace, effects and host events, each tied to the authored cell that produced
   it. No editor ever parses a trace string. Every event is one the runtime already
   reported. *)

open Y3_syntax
open Y3_semantics
module C = Y3_runtime.Core
module M = Y3_runtime.Machine

type motion = Move | Turn | Face | Floor_transition | Jump
type io = Stdout | Stdin | File_read | File_write | Clock | Foreign_call | Other_effect

type what =
  | Enter_cell of Y3_space.Orientation.t
  | Leave_cell of M.pose
  | Moved of motion * M.pose
  | Define of { noun : string; symbol : string }  (** a temporal unknown *)
  | Assign of { noun : string; value : string; symbolic : bool }
  | Read of { noun : string; version : int }
  | Resolve of { symbol : string; value : string }
  | Call of { callee : string; values : string list }
  | Return of { callee : string; values : string list }
  | Constraint of { equation : string; source : string }
  | Promise of { noun : string; term : string; due : string }
  | Receive of { noun : string; symbol : string }
  | Send of { sent : string; opened_at : int }
  | Retro_resolve of { symbol : string; value : string; fills : int list }
  | Self_caused of { symbol : string; value : string; loop : string }
  | Paradox of string
  | Unresolved of string list
  | Io of { kind : io; source : string; resource : string option; args : string list; value : string  (** debug text, file contents redacted *) }
  | Ended of { status : string; message : string option }

type t = { step : int; frame : string option; at : M.coordinate; ids : Ids.cell option  (** None: the program was not built by an editor model *); what : what }

let io_kind (e : C.event) =
  let from = fun prefix -> String.starts_with ~prefix e.source in
  if e.kind = "output" then Stdout
  else if e.kind = "foreign" then Foreign_call
  else if from "std.io." then Stdin
  else if from "std.clock." then Clock
  else if from "std.fs." then if e.kind = "effect" then File_write else File_read
  else Other_effect

let host_event (e : C.event) = Io { kind = io_kind e; source = e.source; resource = e.resource; args = e.args; value = e.value }

let motion : M.instruction -> motion option = function
  | Turn _ -> Some Turn
  | Face _ -> Some Face
  | Step _ -> Some Move
  | Floor _ -> Some Floor_transition
  | Jump _ -> Some Jump
  | Nop | Call _ | Return _ | End -> None

(* What an effect says, for an editor. Tests, anchors, holds and flushes stay in the trace. *)
let of_effect step : C.effect_ -> what list = function
  | Set (noun, v) -> [ Assign { noun; value = Value.show v; symbolic = false } ]
  | Bind b -> [ Assign { noun = b.name; value = b.term; symbolic = true } ]
  | Declare d -> [ Define { noun = d.name; symbol = d.symbol } ]
  | Call c -> [ Call { callee = c.frame; values = c.args } ]
  | Return r -> [ Return { callee = r.frame; values = r.values } ]
  | Constrain c -> [ Constraint { equation = c.equation; source = c.source } ]
  | Promise p -> [ Promise { noun = p.name; term = p.term; due = p.due } ]
  | Open o -> [ Receive { noun = o.name; symbol = o.symbol } ]
  | Close c -> [ Send { sent = c.sent; opened_at = c.opened_at } ]
  | Resolve r -> (
      let value = Value.show r.value in
      Resolve { symbol = r.symbol; value }
      ::
      (match r.self_loop with
      | Some loop -> [ Self_caused { symbol = r.symbol; value; loop } ]
      | None -> if List.exists (fun s -> s < step) r.fills then [ Retro_resolve { symbol = r.symbol; value; fills = r.fills } ] else []))
  | Contradiction reason -> [ Paradox reason ]
  | Unresolved symbols -> [ Unresolved symbols ]
  | _ -> []

let status_of : C.outcome -> string * M.coordinate option * string option = function
  | Machine (Halt h) -> ("HALT", Some h.at, None)
  | Machine (Void v) -> ("VOID", Some v.at, None)
  | Machine (Step_limit _) -> ("STEP_LIMIT", None, None)
  | Machine (Fault f) -> ("FAULT", Some f.at, Some f.message)
  | Temporal t -> (Y3_json.Runtime_json.status t.status, Some t.at, Some t.message)

(* Every event of a run, in order. *)
let of_result (r : C.result) =
  let by_step pairs = let h = Hashtbl.create 64 in List.iter (fun (step, x) -> Hashtbl.add h step x) (List.rev pairs); Hashtbl.find_all h in
  let reads = by_step (List.concat_map (fun (v : C.version_summary) -> List.map (fun step -> (step, Read { noun = v.vnoun; version = v.vindex })) v.vuses) r.versions) in
  let hosted = by_step (List.map (fun (e : C.event) -> (e.step, host_event e)) r.events) in
  let of_entry (t : C.trace_entry) =
    let e = t.entry in
    let event what = { step = e.step; frame = t.tframe; at = e.at; ids = t.ids; what } in
    List.map event
      ((Enter_cell e.orientation :: reads e.step)
      @ List.concat_map (of_effect e.step) t.effects
      @ hosted e.step
      @ (match motion e.instruction with Some m -> [ Moved (m, e.next) ] | None -> [])
      @ [ Leave_cell e.next ])
  in
  let last = match List.rev r.trace with t :: _ -> Some t | [] -> None in
  let frame = Option.bind last (fun t -> t.tframe) and ids = Option.bind last (fun t -> t.C.ids) in
  let at = match last with Some t -> t.entry.at | None -> (0, 0, 0) in
  (* Output committed after the last step (held writes written as "?"). *)
  let traced = List.map (fun (t : C.trace_entry) -> t.entry.step) r.trace in
  let after = List.filter (fun (e : C.event) -> not (List.mem e.step traced)) r.events in
  let outcome, _ = r.outcome in
  let status, where, message = status_of outcome in
  let steps = match outcome with Machine (Halt { steps; _ } | Void { steps; _ } | Step_limit { steps; _ } | Fault { steps; _ }) | Temporal { steps; _ } -> steps in
  List.concat_map of_entry r.trace
  @ List.map (fun (e : C.event) -> { step = e.step; frame; at; ids; what = host_event e }) after
  @ [ { step = steps; frame; at = Option.value where ~default:at; ids; what = Ended { status; message } } ]
