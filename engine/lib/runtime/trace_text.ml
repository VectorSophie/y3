(* A run as text: one header line for each executed cell (where it ran, how the pointer faced,
   what the cell said, where the pointer went next), then the cell's effects, indented.
   `y3 trace` prints this and the conformance golden files hold it. *)

open Y3_semantics
module C = Core
module M = Machine
module O = Y3_space.Orientation

let at = C.at_text
let quote = Y3_text.Unicode.json_quote
let list = String.concat ", "
let yes b = if b then "yes" else "no"

let describe_effect = function
  | C.Set (name, v) -> Printf.sprintf "%s := %s" name (Value.show v)
  | Say line -> "out " ^ quote line
  | Write text -> Printf.sprintf "out %s  [no line break]" (quote text)
  | Effect e -> Printf.sprintf "effect %s → %s" e.source e.value
  | Test t -> Printf.sprintf "test %s %s %s: %s" (Value.show t.left) (if t.negated then "≠" else "=") (Value.show t.right) (yes t.holds)
  | Order o -> Printf.sprintf "test %s %s %s: %s" (Value.show o.left) (C.order_sign o.op) (Value.show o.right) (yes o.holds)
  | Condition holds -> "condition: " ^ yes holds
  | Anchor (p, iteration) -> Printf.sprintf "처음 %s #%d" (at p) iteration
  | Back p -> "back to 처음 " ^ at p
  | Leave p -> "leave 처음 " ^ at p
  | End -> "end"
  | Call c -> Printf.sprintf "call %s(%s)" c.frame (list c.args)
  | Return r -> Printf.sprintf "return from %s%s" r.frame (if r.values = [] then "" else ": " ^ list r.values)
  | Declare d -> Printf.sprintf "%s := %s  [미정]" d.name d.symbol
  | Bind b -> Printf.sprintf "%s := %s" b.name b.term
  | Hold term -> Printf.sprintf "out %s  [held]" term
  | Constrain c -> Printf.sprintf "constraint %s  [%s]" c.equation c.source
  | Open o -> Printf.sprintf "channel %s opens: %s := %s  [다음에서 온다]" o.slot o.name o.symbol
  | Close c -> Printf.sprintf "channel %s closes: %s back to t%d%s" c.slot c.sent c.opened_at (if c.self_loop then "  [closes on itself]" else "")
  | Unanswered u -> Printf.sprintf "channel %s never answered: %s has no sender" u.slot u.symbol
  | Endread e -> Printf.sprintf "끝의 %s = %s  [due %s]" e.name e.symbol e.due
  | Mark m -> Printf.sprintf "이때가 %s%s" m.name (if m.answers > 0 then Printf.sprintf "  [answers %d read(s) from earlier]" m.answers else "")
  | Claim c -> Printf.sprintf "claim %s  [checked when known]" c
  | Unchecked c -> Printf.sprintf "claim %s never checked: its values stayed open" c
  | Fixed due -> Printf.sprintf "처음은 끝이었다  [due %s]" due
  | Promise p -> Printf.sprintf "promise %s = %s  [due %s]" p.name p.term p.due
  | Resolve r -> (
      let settled = Printf.sprintf "%s = %s" r.symbol (Value.show r.value) in
      match (r.self_loop, r.fills) with
      | Some via, _ -> Printf.sprintf "self-caused %s  [via %s; closed on itself, no external cause]" settled via
      | None, [] -> "resolved " ^ settled
      | None, fills -> Printf.sprintf "retro %s  [born t%d; fills %s]" settled r.born (list (List.map (Printf.sprintf "t%d") fills)))
  | Flush f -> Printf.sprintf "out %s  [held since t%d]" (quote f.line) f.held_since
  | Contradiction reason -> "contradiction: " ^ reason
  | Unresolved symbols -> "unresolved: needs " ^ list symbols
  | Ambiguous symbols -> Printf.sprintf "ambiguous: %s %s no unique value" (list symbols) (if List.length symbols = 1 then "has" else "have")

(* A position, named by the activation it is in when that is not the main volume. *)
let where frame p = Option.value frame ~default:"" ^ at p

let entry (t : C.trace_entry) =
  let e = t.entry in
  let to_ = match e.instruction with Call c -> Some c.label | Return r -> r.label | _ -> t.tframe in
  let head =
    Printf.sprintf "%d %s %s %s → %s %s" e.step (where t.tframe e.at) (O.label e.orientation)
      (match e.cell with None -> "[ ]" | Some c -> "[" ^ c ^ "]")
      (where to_ e.next.position) (O.label e.next.orientation)
  in
  String.concat "\n" (head :: List.map (fun x -> "  " ^ describe_effect x) t.effects)

(* How a run ended, in one line: the diagnosis (진단) every front end prints. *)
let outcome (o, frame) =
  let head label status steps = Printf.sprintf "진단: %s (%s) · %d보 · " label status steps in
  (match o with
  | C.Machine (Halt h) -> head "정지" "HALT" h.steps ^ "ended at " ^ at h.at
  | Machine (Void { steps; at = p; from = Some f }) -> Printf.sprintf "%smoved from %s to %s, where there is no cell" (head "허공" "VOID" steps) (at f) (at p)
  | Machine (Void { steps; at = p; from = None }) -> Printf.sprintf "%sstarted at %s, where there is no cell" (head "허공" "VOID" steps) (at p)
  | Machine (Step_limit s) -> head "한계" "STEP_LIMIT" s.steps ^ "still running at " ^ at s.pose.position
  | Machine (Fault f) -> Printf.sprintf "%s%s: %s" (head "고장" "FAULT" f.steps) (at f.at) f.message
  | Temporal t ->
      let label, status = match t.status with Paradox -> ("역설", "PARADOX") | Unresolved_status -> ("미결", "UNRESOLVED") | Ambiguous_status -> ("중의", "AMBIGUOUS") in
      Printf.sprintf "%s%s: %s" (head label status t.steps) (at t.at) t.message)
  ^ match frame with Some f -> " · in " ^ f | None -> ""

let exit_code = function
  | C.Machine (Halt _) -> 0
  | Machine (Fault _) -> 1
  | Machine (Void _) -> 2
  | Machine (Step_limit _) -> 3
  | Temporal { status = Paradox; _ } -> 4
  | Temporal { status = Unresolved_status; _ } -> 5
  | Temporal { status = Ambiguous_status; _ } -> 6

let symbol (s : C.symbol_summary) =
  let head = Printf.sprintf "%s (%s, born t%d)" s.slabel s.snoun s.sborn in
  match (s.svalue, s.loop) with
  | None, Some loop -> Printf.sprintf "%s closed on itself via %s, open" head loop
  | None, None -> Printf.sprintf "%s %s, open" head s.state
  | Some v, _ ->
      let mark = match s.mark with Some "SELF_CAUSED" -> Printf.sprintf " [self-caused via %s]" (Option.value s.loop ~default:"null") | Some "RETRO" -> " [retro]" | _ -> "" in
      Printf.sprintf "%s = %s at t%s%s" head v (match s.resolved_at with Some t -> string_of_int t | None -> "null") mark

let program (r : C.result) =
  let symbols = if r.symbols = [] then [] else "symbols:" :: List.map (fun s -> "  " ^ symbol s) r.symbols in
  String.concat "\n" (List.map entry r.trace @ [ outcome r.outcome ] @ symbols) ^ "\n"
