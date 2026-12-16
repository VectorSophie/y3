(* The runtime core: everything executing a Y3 program does, as services. Two engines drive
   it: the HIR interpreter, which finds control flow by moving a pointer through space and
   evaluates HIR trees, and the bytecode VM. Neither has semantics of its own: noun versions,
   frames, loops and their iterations, the temporal store, channels, promises, fixed points,
   output holding, the effect barrier, trace effects and the result all live here.

   Present tense executes on concrete values. Past and future tense add constraints to the
   temporal store, which resolves a symbol only when the constraints leave exactly one
   value. A noun's history is a chain of versions (값₀, 값₁, …), SSA style. *)

open Y3_syntax
open Y3_semantics
open Y3_temporal
module U = Y3_text.Unicode
module M = Machine

(* A noun's binding: concrete, or a symbolic term (bigint and Text only). *)
type value = Concrete of Value.t | Symbolic of Term.t

type version = { noun : Hir.noun_id; index : int; binding : value; defined_at : int; mutable uses : int list  (** newest first *) }
type promise = { pnoun : Hir.noun_id; term : Term.t; made_at : int; psentence : string }
type end_read = { enoun : Hir.noun_id; symbol : Term.t; emade_at : int; esentence : string }

(* One iteration of a loop, or a whole activation (the run, or one call). *)
type scope = {
  anchor : M.pose option;  (** None for the run or a call *)
  mutable iteration : int;
  mutable start : (Hir.noun_id, version) Ordered.t;  (** 처음: the versions current when it began *)
  mutable written : Hir.noun_id list;
  mutable promises : promise list;  (** newest first *)
  mutable end_reads : end_read list;  (** newest first *)
  mutable fixed : (int * string) list;  (** 처음은 끝이었다: step, sentence; newest first *)
}

type slot = { slot_id : string; ssymbol : Term.t; opened_at : int }

(* One activation of a body: the main volume, or one call of a callable plane. *)
type frame = {
  label : string option;  (** "제곱#2"; None for the main volume *)
  body : Program.body;
  current : (Hir.noun_id, version) Ordered.t;
  root : scope;
  mutable cycles : scope list;  (** innermost first *)
  slots : (Hir.noun_id, slot list) Ordered.t;  (** per noun, most recent first *)
  return_to : M.pose option;
  results : Hir.noun_id list;
}

(* One write to standard output. A write whose value is still symbolic is held, and holds
   every write after it, until the value is determined. *)
type write = { mutable text : string option; wterm : Term.t option; held_since : int option; newline : bool }

type effect_ =
  | Set of string * Value.t
  | Say of string
  | Test of { left : Value.t; right : Value.t; negated : bool; holds : bool }
  | Condition of bool
  | Order of { op : Numeric.order; left : Value.t; right : Value.t; holds : bool }
  | Anchor of M.coordinate * int
  | Back of M.coordinate
  | Leave of M.coordinate
  | End
  | Write of string
  | Effect of { source : string; value : string }
  | Call of { frame : string; args : string list }
  | Return of { frame : string; values : string list }
  | Declare of { name : string; symbol : string }
  | Bind of { name : string; term : string }
  | Hold of string
  | Open of { slot : string; name : string; symbol : string }
  | Close of { slot : string; sent : string; opened_at : int; self_loop : bool }
  | Unanswered of { slot : string; symbol : string }
  | Endread of { name : string; symbol : string; due : string }
  | Fixed of string
  | Constrain of { equation : string; source : string }
  | Promise of { name : string; term : string; due : string }
  | Resolve of { symbol : string; value : Value.t; born : int; fills : int list; self_loop : string option }
  | Flush of { line : string; held_since : int }
  | Contradiction of string
  | Unresolved of string list
  | Ambiguous of string list
  | Mark of { name : string; answers : int }
  | Claim of string
  | Unchecked of string

type event = {
  step : int;
  at : M.coordinate;
  frame : string option;
  source : string;
  kind : string;  (** output, input, effect, foreign *)
  resource : string option;
  args : string list;
  value : string;
  payload : Payload.t;
}

type status = Paradox | Unresolved_status | Ambiguous_status
type outcome = Machine of M.outcome | Temporal of { status : status; steps : int; at : M.coordinate; message : string }
type trace_entry = { entry : M.entry; effects : effect_ list; tframe : string option; ids : Ids.cell option }

type symbol_summary = {
  slabel : string;
  snoun : string;
  sborn : int;
  state : string;
  svalue : string option;
  resolved_at : int option;
  loop : string option;
  mark : string option;  (** SELF_CAUSED, RETRO *)
}

type version_summary = {
  vframe : string option;
  vnoun : string;
  vindex : int;
  vdefined_at : int;
  vvalue : string Lazy.t;  (** written out only when it is read: a number can be very long *)
  vuses : int list;
}

type result = {
  outcome : outcome * string option;  (** and the activation it happened in *)
  output : string list;
  events : event list;
  values : (string * Value.t) list;
  symbols : symbol_summary list;
  versions : version_summary list;
  trace : trace_entry list;
  temporal : Graph.t;
}

(* A temporal stop in the middle of a statement: the step ends as if the cell moved forward. *)
exception Stopped

(* A replayed run did something the recording did not. *)
exception Replay_divergence of string

let call_entry : M.pose = { position = (0, 0, 0); orientation = { forward = South; up = Up } }
let changes_the_world = [ "std.fs.write"; "std.fs.append"; "std.fs.create"; "std.fs.close" ]
let at_text (x, y, z) = Printf.sprintf "(%d,%d,%d)" x y z
let order_sign = function Numeric.Lt -> "<" | Le -> "≤" | Gt -> ">" | Ge -> "≥"
let fault fmt = Fault.fault fmt
let term_fault f = try f () with Term.Error m -> raise (Fault.Fault { message = m; numeric = false })

type t = {
  program : Program.t;
  store : Store.t;
  names : (Hir.noun_id, string) Hashtbl.t;
  mutable history : (string option * version) list;  (** newest first *)
  writes : write Dynarray.t;
  mutable committed : int;
  host : Host.t;
  mutable events : event list;  (** newest first *)
  context : Callable.context;
  foreign : Ffi_runtime.t;
  main : frame;
  mutable frames : frame list;  (** innermost first *)
  mutable activations : int;
  mutable frame : frame;
  mutable slot_count : int;
  moments : (string, (Hir.noun_id, version) Ordered.t * int) Hashtbl.t;
  mutable awaiting : (string * Hir.noun_id * Term.t * int * string) list;  (** moment, noun, symbol, made at, sentence *)
  mutable claims : (Numeric.order * Term.t * Term.t * string * string) list;  (** op, left, right, sentence, text *)
  mutable products : (Term.t * [ `Mul | `Div ] * Term.t * Term.t * string) list;
  mutable effects : effect_ list;  (** this step's; newest first *)
  mutable now : int;
  mutable sentence : string;
  mutable stop : (status * string) option;
  graph : Graph.t;
  mutable constraint_count : int;
  replay : (event array * int ref) option;
  mutable last_at : M.coordinate;
  mutable last_frame : string option;
}

let name_of rt id = match Hashtbl.find_opt rt.names id with Some n -> n | None -> "#" ^ string_of_int id
let emit rt e = rt.effects <- e :: rt.effects
let new_scope () = { anchor = None; iteration = 1; start = Ordered.create (); written = []; promises = []; end_reads = []; fixed = [] }
let new_frame label body return_to results = { label; body; current = Ordered.create (); root = new_scope (); cycles = []; slots = Ordered.create (); return_to; results }

let create ?host ?replay (program : Program.t) =
  let names = Hashtbl.create 64 in
  List.iter (fun (n : Hir.noun) -> Hashtbl.replace names n.id n.name) (program.main.nouns @ List.concat_map (fun (_, (p : Program.procedure)) -> p.body.nouns) program.procedures);
  let host = match host with Some h -> h | None -> (Host.memory ()).host in
  let main = new_frame None program.main None [] in
  { program; store = Store.create (); names; history = []; writes = Dynarray.create (); committed = 0; host; events = []; context = { host; files = Hashtbl.create 4 };
    foreign = Ffi_runtime.create ?load:host.load_library program.libraries program.foreign; main; frames = [ main ]; activations = 0; frame = main; slot_count = 0; moments = Hashtbl.create 4; awaiting = []; claims = []; products = []; effects = [];
    now = 0; sentence = ""; stop = None; graph = Graph.create (); constraint_count = 0; replay = Option.map (fun e -> (Array.of_list e, ref 0)) replay; last_at = (0, 0, 0);
    last_frame = None }

let pending_labels rt term = List.map (fun (i : Store.info) -> i.label) (Store.pending rt.store term)
let dedup l = List.rev (List.fold_left (fun acc x -> if List.mem x acc then acc else x :: acc) [] l)
let halt rt status message = if rt.stop = None then rt.stop <- Some (status, message)
let held rt from = List.concat_map (fun w -> match (w.text, w.wterm) with None, Some t -> pending_labels rt t | _ -> []) (List.filteri (fun i _ -> i >= from) (Dynarray.to_list rt.writes))

(* Commits every write up to the first one whose value is not yet known. *)
let commit ?(all = false) rt =
  let rec go () =
    if rt.committed < Dynarray.length rt.writes then begin
      let w = Dynarray.get rt.writes rt.committed in
      if w.text <> None || all then begin
        let text = Option.value w.text ~default:"?" ^ if w.newline then "\n" else "" in
        let quoted = U.json_quote text in
        (match rt.replay with
        | Some (events, next) ->
            (* Replaying: stdout must be exactly what the recording saw, in the same place. *)
            let expected = if !next < Array.length events then Some events.(!next) else None in
            (match expected with
            | Some e when e.source = "std.io.stdout" && e.payload = `String quoted -> ()
            | _ ->
                raise
                  (Replay_divergence
                     (Printf.sprintf "replay diverged at step %d: the program wrote %s, but the recording has %s" rt.now quoted
                        (match expected with Some e -> e.source ^ " " ^ e.value | None -> "nothing more"))));
            incr next
        | None -> ());
        rt.host.write text;
        rt.events <- { step = rt.now; at = rt.last_at; frame = rt.frame.label; source = "std.io.stdout"; kind = "output"; resource = None; args = []; value = quoted; payload = `String quoted } :: rt.events;
        rt.committed <- rt.committed + 1;
        go ()
      end
    end
  in
  go ()

let born rt term noun =
  let info = Store.info rt.store (List.hd (Term.symbols term)) in
  rt.graph.symbols <- { label = info.label; origin = Store.origin_name info.origin; noun = name_of rt noun; born = rt.now; frame = rt.frame.label } :: rt.graph.symbols

(* ---- The one path every external effect takes, whichever engine runs the program:
   the effect barrier, the host's capabilities, record or replay, and the event. *)
let external_ rt ~source ~label ~capability ~kind ~args ~redact ~(result_type : Types.t) ?denied perform =
  if rt.committed < Dynarray.length rt.writes then begin
    let open_ = dedup (held rt rt.committed) in
    emit rt (Unresolved open_);
    halt rt Unresolved_status (Printf.sprintf "%s cannot run while earlier output is held on %s: an effect never overtakes held output" label (String.concat ", " open_));
    raise Stopped
  end;
  let shown_args = List.map Value.show args in
  let result =
    match rt.replay with
    | Some (events, next) -> (
        let expected = if !next < Array.length events then Some events.(!next) else None in
        match expected with
        | Some e when e.source = source && e.args = shown_args -> (
            incr next;
            (* The log is input: its value must be well formed and of the declared type. *)
            match (try Some (Payload.decode e.payload) with Payload.Error _ -> None) with
            | Some v when Payload.conforms v result_type -> v
            | _ -> raise (Replay_divergence (Printf.sprintf "replay diverged at step %d: the recording's result for %s is not a %s" rt.now source (Types.format result_type))))
        | _ ->
            raise
              (Replay_divergence
                 (Printf.sprintf "replay diverged at step %d: the program calls %s(%s), but the recording has %s" rt.now source (String.concat ", " shown_args)
                    (match expected with Some e -> Printf.sprintf "%s(%s)" e.source (String.concat ", " e.args) | None -> "nothing more"))))
    | None when not (Host.provides rt.host capability) -> (
        match denied with Some d -> d () | None -> fault "%s needs the '%s' capability, which the host denies" label (Host.capability_name capability))
    | None -> ( try perform () with Fault.Fault _ as e -> raise e | Failure m | Sys_error m | Invalid_argument m -> fault "%s failed in the host: %s" label m)
  in
  let shown =
    match result with
    | Value.Data { variant = Some "Ok"; fields = Value.Text t :: _; _ } when redact -> Printf.sprintf "Ok(<%d bytes>)" (String.length t)
    | v -> Value.show v
  in
  let resource = List.find_map (function Value.Resource r -> Some (Printf.sprintf "%s#%d" (Value.resource_name r.resource) r.id) | _ -> None) (args @ [ result ]) in
  rt.events <- { step = rt.now; at = rt.last_at; frame = rt.frame.label; source; kind; resource; args = shown_args; value = shown; payload = Payload.encode result } :: rt.events;
  emit rt (Effect { source; value = shown });
  result

let scope rt = match rt.frame.cycles with s :: _ -> s | [] -> rt.frame.root

let due_label rt (s : scope) =
  match s.anchor with
  | Some a -> Printf.sprintf "end of 처음 %s #%d" (at_text a.position) s.iteration
  | None -> ( match rt.frame.label with None -> "end of run" | Some l -> "end of call " ^ l)

(* A binding, made concrete whenever the store can justify it. *)
let settle rt = function Concrete _ as b -> b | Symbolic t as b -> ( match Store.resolve rt.store t with Some v -> Concrete v | None -> b)
let describe rt b = match settle rt b with Concrete v -> Value.render v | Symbolic t -> Store.format rt.store t
let show rt b = match settle rt b with Concrete v -> Value.show v | Symbolic t -> Store.format rt.store t
let term_of = function Concrete v -> Term.Literal v | Symbolic t -> t
let version rt noun = match Ordered.find rt.frame.current noun with Some v -> v | None -> fault "'%s' has no value or symbol yet" (name_of rt noun)

(* Every read of a version is a use, whether the present computes with it or a constraint
   speaks about it. *)
let use rt v = (match v.uses with u :: _ when u = rt.now -> () | _ -> v.uses <- rt.now :: v.uses); v
let recorded rt noun = (use rt (version rt noun)).binding
let bound rt noun = settle rt (recorded rt noun)
let add_written (s : scope) noun = if not (List.mem noun s.written) then s.written <- noun :: s.written

(* A new version of the noun. *)
let define rt noun binding =
  let index = match Ordered.find rt.frame.current noun with Some p -> p.index + 1 | None -> 0 in
  let next = { noun; index; binding; defined_at = rt.now; uses = [] } in
  Ordered.set rt.frame.current noun next;
  rt.history <- (rt.frame.label, next) :: rt.history;
  add_written rt.frame.root noun;
  List.iter (fun c -> add_written c noun) rt.frame.cycles

let at_start rt noun =
  let s = scope rt in
  match s.anchor with
  | None -> fault "'처음의 %s' needs an open '여기가 처음이다'" (name_of rt noun)
  | Some a -> ( match Ordered.find s.start noun with Some v -> (use rt v).binding | None -> fault "'%s' had no value at 처음 %s" (name_of rt noun) (at_text a.position))

(* 끝의 N: a value from the end of the iteration, carried back as a fresh symbol. *)
let from_end rt noun =
  let s = scope rt in
  let symbol = Store.declare ~origin:From_end rt.store (name_of rt noun) rt.now in
  born rt symbol noun;
  s.end_reads <- { enoun = noun; symbol; emade_at = rt.now; esentence = rt.sentence } :: s.end_reads;
  emit rt (Endread { name = name_of rt noun; symbol = Store.format rt.store symbol; due = due_label rt s });
  Symbolic symbol

let assign rt noun binding =
  let settled = settle rt binding in
  define rt noun settled;
  match settled with
  | Concrete v -> emit rt (Set (name_of rt noun, v))
  | Symbolic t -> Store.note_use rt.store t rt.now; emit rt (Bind { name = name_of rt noun; term = Store.format rt.store t })

let flush_held rt =
  Dynarray.iter
    (fun line ->
      match (line.text, line.wterm) with
      | None, Some t -> (
          match Store.resolve rt.store t with
          | Some v ->
              let text = Value.render v in
              line.text <- Some text;
              emit rt (Flush { line = text; held_since = Option.value line.held_since ~default:rt.now })
          | None -> ())
      | _ -> ())
    rt.writes;
  commit rt

let judge rt op l r statement =
  let holds = Numeric.order op l r in
  emit rt (Order { op; left = l; right = r; holds });
  if not holds then begin
    let reason = Printf.sprintf "%s %s %s is false" (Value.render l) (order_sign op) (Value.render r) in
    emit rt (Contradiction reason);
    halt rt Paradox (Printf.sprintf "[%s] cannot hold: %s" statement reason)
  end

let rec record_resolutions rt (resolutions : Store.resolution list) =
  List.iter (fun (r : Store.resolution) -> emit rt (Resolve { symbol = r.symbol.label; value = r.value; born = r.symbol.born; fills = r.fills; self_loop = r.symbol.self_loop })) resolutions;
  if resolutions <> [] then begin
    flush_held rt;
    settle_products rt;
    check_claims rt
  end

and check_claims rt =
  let rec go i =
    if i < List.length rt.claims && rt.stop = None then
      let op, left, right, statement, _ = List.nth rt.claims i in
      match (Store.resolve rt.store left, Store.resolve rt.store right) with
      | Some l, Some r ->
          rt.claims <- List.filteri (fun j _ -> j <> i) rt.claims;
          judge rt op l r statement;
          go i
      | _ -> go (i + 1)
  in
  go 0

(* A held product becomes linear once a factor is known (a quotient, once both are). *)
and settle_products rt =
  let rec go i =
    if i < List.length rt.products && rt.stop = None then
      let product, op, left, right, statement = List.nth rt.products i in
      let l = Store.resolve rt.store left and r = Store.resolve rt.store right in
      let value =
        term_fault (fun () ->
            match (op, l, r) with
            | `Mul, Some (Value.Int k), _ -> Some (Store.scale rt.store right k)
            | `Mul, _, Some (Value.Int k) -> Some (Store.scale rt.store left k)
            | `Div, Some l, Some r -> Some (Term.Literal (Numeric.arith Div "bigint" l r))
            | _ -> None)
      in
      match value with
      | None -> go (i + 1)
      | Some v ->
          rt.products <- List.filteri (fun j _ -> j <> i) rt.products;
          constrain rt product v "product, now linear" statement;
          go i
  in
  go 0

(* Adds left = right as a constraint and reports what it settles. *)
and constrain rt left right source statement =
  let equation = Printf.sprintf "%s = %s" (Store.format rt.store left) (Store.format rt.store right) in
  emit rt (Constrain { equation; source });
  let id = rt.constraint_count in
  rt.constraint_count <- id + 1;
  List.iter (fun s -> rt.graph.edges <- Mentions { constraint_ = id; symbol = (Store.info rt.store s).label } :: rt.graph.edges) (dedup (Term.symbols left @ Term.symbols right));
  let result = Store.equate rt.store left right rt.now in
  rt.graph.constraints <- { id; step = rt.now; source; equation; holds = Result.is_ok result } :: rt.graph.constraints;
  match result with
  | Error reason ->
      emit rt (Contradiction reason);
      halt rt Paradox (Printf.sprintf "[%s] cannot hold: %s" statement reason)
  | Ok resolutions ->
      List.iter
        (fun (r : Store.resolution) ->
          rt.graph.edges <- Resolves { constraint_ = id; symbol = r.symbol.label; value = Value.show r.value } :: rt.graph.edges;
          List.iter (fun step -> rt.graph.edges <- Fills { symbol = r.symbol.label; step } :: rt.graph.edges) r.fills)
        resolutions;
      record_resolutions rt resolutions

(* One rule for every cycle edge (channel, 끝의 N, fixed point): when neither side carries an
   external cause and what came back contains the origin's own symbols, the cycle closes on
   them. Whether it also determines them is left to the solver. *)
let note_loop rt origin returned via =
  if Term.carries_cause origin || Term.carries_cause returned then false
  else
    let back = Term.symbols returned in
    let closed = List.filter (fun id -> List.mem id back) (Term.symbols origin) in
    List.iter
      (fun id ->
        let info = Store.info rt.store id in
        if info.self_loop = None then begin
          rt.graph.edges <- Closes { symbol = info.label; via } :: rt.graph.edges;
          info.self_loop <- Some via
        end)
      closed;
    closed <> []

exception Done

(* Everything that falls due when an iteration (or the run) ends. *)
let end_iteration rt (ending : scope) =
  try
    let promises = List.rev ending.promises in
    ending.promises <- [];
    List.iter
      (fun p ->
        if rt.stop <> None then raise Done;
        match Ordered.find rt.frame.current p.pnoun with
        | None -> fault "'%s' was promised a value but has none when the promise falls due" (name_of rt p.pnoun)
        | Some v -> constrain rt (term_of (use rt v).binding) p.term (Printf.sprintf "promised at t%d" p.made_at) p.psentence)
      promises;
    let reads = List.rev ending.end_reads in
    ending.end_reads <- [];
    List.iter
      (fun r ->
        if rt.stop <> None then raise Done;
        match Ordered.find rt.frame.current r.enoun with
        | None -> fault "'끝의 %s' was read, but '%s' has no value at the end" (name_of rt r.enoun) (name_of rt r.enoun)
        | Some v ->
            ignore (note_loop rt r.symbol (term_of (use rt v).binding) ("끝의 " ^ name_of rt r.enoun));
            constrain rt r.symbol (term_of v.binding) (Printf.sprintf "끝의 %s from t%d" (name_of rt r.enoun) r.emade_at) r.esentence)
      reads;
    let fixed = List.rev ending.fixed in
    ending.fixed <- [];
    List.iter
      (fun (made_at, statement) ->
        let written = List.stable_sort (fun a b -> U.compare_utf16 (name_of rt a) (name_of rt b)) (List.rev ending.written) in
        List.iter
          (fun noun ->
            if rt.stop <> None then raise Done;
            match (Ordered.find ending.start noun, Ordered.find rt.frame.current noun) with
            | Some before, Some after when before != after ->
                ignore (use rt before);
                ignore (use rt after);
                ignore (note_loop rt (term_of before.binding) (term_of after.binding) (Printf.sprintf "fixed point at t%d" made_at));
                constrain rt (term_of before.binding) (term_of after.binding) (Printf.sprintf "처음은 끝이었다 at t%d" made_at) statement
            | _ -> () (* introduced during the iteration, or untouched *))
          written)
      fixed
  with Done -> ()

let begin_iteration rt (s : scope) = s.start <- Ordered.copy rt.frame.current; s.written <- []

let leave_innermost rt =
  match rt.frame.cycles with
  | [] -> ()
  | cycle :: _ ->
      end_iteration rt cycle;
      rt.frame.cycles <- List.tl rt.frame.cycles;
      emit rt (Leave (Option.get cycle.anchor).position)

(* A value the present needs now. Space never waits for time: an open symbol stops the run. *)
let need_now rt values purpose =
  let open_ = dedup (List.concat_map (function Symbolic t -> pending_labels rt t | Concrete _ -> []) values) in
  if open_ <> [] then begin
    emit rt (Unresolved open_);
    halt rt Unresolved_status (Printf.sprintf "%s needs %s, which only the future could decide" purpose (String.concat ", " open_));
    raise Stopped
  end;
  List.map (fun v -> match settle rt v with Concrete c -> c | Symbolic _ -> failwith "a settled value with no open symbols must be concrete") values

let now_value rt v purpose = List.hd (need_now rt [ v ] purpose)

(* ---- What expressions need from the runtime (the evaluation environment). *)

let anchor_read rt noun start = if start then settle rt (at_start rt noun) else from_end rt noun

(* A moment crosses frames, and each body has its own nouns: a moment's noun is found by name. *)
let value_at rt values noun =
  match Ordered.find values noun with
  | Some v -> Some v
  | None -> List.find_map (fun (id, v) -> if name_of rt id = name_of rt noun then Some v else None) (Ordered.bindings values)

let moment_read rt noun name next =
  if next then begin
    let symbol = Store.declare ~origin:Channel rt.store (name_of rt noun) rt.now in
    born rt symbol noun;
    rt.awaiting <- rt.awaiting @ [ (name, noun, symbol, rt.now, rt.sentence) ];
    emit rt (Open { slot = "다음 " ^ name; name = name_of rt noun; symbol = Store.format rt.store symbol });
    Symbolic symbol
  end
  else
    match Hashtbl.find_opt rt.moments name with
    | None -> fault "'%s' has not happened yet; for the next one write '다음 %s 때의 %s'" name name (name_of rt noun)
    | Some (values, at) -> ( match value_at rt values noun with Some v -> settle rt (use rt v).binding | None -> fault "'%s' had no value at %s (t%d)" (name_of rt noun) name at)

let arithmetic rt (op : Numeric.arith) ty left right =
  match (left, right) with
  | Concrete l, Concrete r -> Concrete (Numeric.arith op ty l r)
  | _ -> (
      (* Only bigint is temporal, and time solves straight lines: a symbol may be added,
         subtracted, or multiplied by a known integer, nothing more. *)
      if ty <> "bigint" then failwith (Printf.sprintf "a symbolic %s; the type checker should have caught this" ty);
      let known = match (left, right) with Concrete k, _ -> Some (k, right) | _, Concrete k -> Some (k, left) | _ -> None in
      match (op, known) with
      | Mul, Some (Value.Int k, other) -> Symbolic (term_fault (fun () -> Store.scale rt.store (term_of other) k))
      | (Mul | Div), _ ->
          (* Not a straight line yet: hold the product as its own symbol until it becomes one. *)
          let product = Store.declare ~origin:Product rt.store (Printf.sprintf "%s%s%s" (show rt left) (if op = Mul then "×" else "÷") (show rt right)) rt.now in
          rt.products <- rt.products @ [ (product, (if op = Mul then `Mul else `Div), term_of left, term_of right, rt.sentence) ];
          emit rt (Declare { name = (Store.info rt.store (List.hd (Term.symbols product))).noun; symbol = Store.format rt.store product });
          Symbolic product
      | (Add | Sub), _ -> Symbolic (term_fault (fun () -> Store.arithmetic rt.store (term_of left) (term_of right) (if op = Add then Z.one else Z.minus_one)))
      | Rem, _ -> ( match need_now rt [ left; right ] "this operation" with [ l; r ] -> Concrete (Numeric.arith op ty l r) | _ -> assert false))

let output rt arg newline =
  (match settle rt arg with
  | Concrete v ->
      let text = Value.render v in
      Dynarray.add_last rt.writes { text = Some text; wterm = None; held_since = None; newline };
      emit rt (if newline then Say text else Write text)
  | Symbolic t ->
      (* The write happens now, but only the future can say what it reads. *)
      Dynarray.add_last rt.writes { text = None; wterm = Some t; held_since = Some rt.now; newline };
      Store.note_use rt.store t rt.now;
      emit rt (Hold (Store.format rt.store t)));
  commit rt

let call_effect rt (target : Callable.t) args (types : Callable.types) =
  match target.body with
  | Effect e ->
      external_ rt ~source:target.id ~label:(Printf.sprintf "'%s %s'" target.namespace target.name) ~capability:e.capability
        ~kind:(if List.mem target.id changes_the_world then "effect" else "input")
        ~args ~redact:e.redact ~result_type:types.result_type ?denied:e.denied (fun () -> e.perform args rt.context types)
  | _ -> failwith "an effect was expected"

let foreign_label id = match String.index_opt id '.' with Some i -> "'" ^ String.sub id 0 i ^ " " ^ String.sub id (i + 1) (String.length id - i - 1) ^ "'" | None -> "'" ^ id ^ "'"

let foreign rt id args =
  match List.assoc_opt id rt.program.foreign with
  | None -> fault "no foreign function '%s'" id
  | Some decl ->
      let perform () = Ffi_runtime.call rt.foreign id args in
      (* 순수 (pure), by the programmer's word: no barrier, no event, nothing to replay. *)
      if decl.pure then if not (Host.provides rt.host Ffi) then fault "%s needs the 'ffi' capability, which the host denies" (foreign_label id) else perform ()
      else external_ rt ~source:("foreign." ^ id) ~label:(foreign_label id) ~capability:Ffi ~kind:"foreign" ~args ~redact:false ~result_type:(snd (Ffi.y3_signature decl)) perform

(* ---- Statement services, called with values in the order the reference interpreter
   evaluates them. *)

let declare rt noun =
  let term = Store.declare rt.store (name_of rt noun) rt.now in
  born rt term noun;
  define rt noun (Symbolic term);
  emit rt (Declare { name = name_of rt noun; symbol = Store.format rt.store term })

(* A channel opens: the noun takes a value that something later will send back. *)
let receive rt noun =
  let symbol = Store.declare ~origin:Channel rt.store (name_of rt noun) rt.now in
  born rt symbol noun;
  rt.slot_count <- rt.slot_count + 1;
  let slot = { slot_id = Printf.sprintf "S%d" rt.slot_count; ssymbol = symbol; opened_at = rt.now } in
  Ordered.set rt.frame.slots noun (slot :: Option.value (Ordered.find rt.frame.slots noun) ~default:[]);
  define rt noun (Symbolic symbol);
  emit rt (Open { slot = slot.slot_id; name = name_of rt noun; symbol = Store.format rt.store symbol })

let send rt noun =
  let slot = match Ordered.find rt.frame.slots noun with Some (s :: rest) -> Ordered.set rt.frame.slots noun rest; Some s | _ -> None in
  let sent = recorded rt noun in
  match slot with
  | None ->
      emit rt (Contradiction (Printf.sprintf "nothing earlier is waiting for '%s'" (name_of rt noun)));
      halt rt Paradox (Printf.sprintf "[%s] cannot hold: no past is listening for '%s'" rt.sentence (name_of rt noun))
  | Some slot ->
      let self_loop = note_loop rt slot.ssymbol (term_of sent) ("channel " ^ slot.slot_id) in
      emit rt (Close { slot = slot.slot_id; sent = Store.format rt.store (term_of sent); opened_at = slot.opened_at; self_loop });
      constrain rt slot.ssymbol (term_of sent) ("channel " ^ slot.slot_id) rt.sentence

(* A past statement: its left side is taken before its right side is evaluated. *)
let past_left rt noun start = if start then at_start rt noun else recorded rt noun
let past rt left right start = constrain rt (term_of left) (term_of right) (if start then "past, at 처음" else "past") rt.sentence

let promise rt noun value =
  let s = scope rt in
  let term = term_of value in
  emit rt (Promise { name = name_of rt noun; term = Store.format rt.store term; due = due_label rt s });
  s.promises <- { pnoun = noun; term; made_at = rt.now; psentence = rt.sentence } :: s.promises

(* 이때가 갑이다: remember this frame's values as 갑, and answer every read of the next 갑. *)
let mark rt name =
  Hashtbl.replace rt.moments name (Ordered.copy rt.frame.current, rt.now);
  let due = List.filter (fun (m, _, _, _, _) -> m = name) rt.awaiting in
  emit rt (Mark { name; answers = List.length due });
  try
    List.iter
      (fun ((_, noun, symbol, made_at, statement) as read) ->
        if rt.stop <> None then raise Done;
        rt.awaiting <- List.filter (fun r -> r != read) rt.awaiting;
        match value_at rt rt.frame.current noun with
        | None -> fault "'다음 %s 때의 %s' was read, but '%s' has no value at %s" name (name_of rt noun) (name_of rt noun) name
        | Some v ->
            let sent = term_of (use rt v).binding in
            let self_loop = note_loop rt symbol sent (name ^ " 때") in
            emit rt (Close { slot = "다음 " ^ name; sent = Store.format rt.store sent; opened_at = made_at; self_loop });
            constrain rt symbol sent (Printf.sprintf "다음 %s 때의 %s from t%d" name (name_of rt noun) made_at) statement)
      due
  with Done -> ()

(* N은 E보다 컸다: judged now if both sides are known, otherwise when they become known. *)
let order_later rt op left right =
  match (settle rt left, settle rt right) with
  | Concrete l, Concrete r -> judge rt op l r rt.sentence
  | l, r ->
      let text = Printf.sprintf "%s %s %s" (show rt l) (order_sign op) (show rt r) in
      rt.claims <- rt.claims @ [ (op, term_of l, term_of r, rt.sentence, text) ];
      emit rt (Claim text)

let fixed_point rt =
  let s = scope rt in
  if s.anchor = None then fault "'처음은 끝이었다' needs an open '여기가 처음이다' whose start it can compare with";
  s.fixed <- (rt.now, rt.sentence) :: s.fixed;
  emit rt (Fixed (due_label rt s))

let anchor rt (pose : M.pose) =
  (* Cycles are kept innermost first; the search runs from the outermost. *)
  let outer_first = List.rev rt.frame.cycles in
  match List.find_index (fun (c : scope) -> match c.anchor with Some a -> a.position = pose.position | None -> false) outer_first with
  | Some open_ ->
      while List.length rt.frame.cycles > open_ + 1 do leave_innermost rt done;
      let cycle = List.nth outer_first open_ in
      end_iteration rt cycle (* reached again without a back-edge: the iteration ended here *);
      cycle.iteration <- cycle.iteration + 1;
      begin_iteration rt cycle;
      emit rt (Anchor (pose.position, cycle.iteration))
  | None ->
      let cycle = { (new_scope ()) with anchor = Some pose } in
      begin_iteration rt cycle;
      rt.frame.cycles <- cycle :: rt.frame.cycles;
      emit rt (Anchor (pose.position, 1))

(* Ends the innermost iteration and says where its anchor is. *)
let back_edge rt =
  match rt.frame.cycles with
  | [] -> fault "'끝은 처음이다' with no open '여기가 처음이다' to return to"
  | cycle :: _ ->
      end_iteration rt cycle;
      let a = Option.get cycle.anchor in
      emit rt (Back a.position);
      a

let unanswered rt (f : frame) =
  List.iter (fun (_, open_) -> List.iter (fun s -> emit rt (Unanswered { slot = s.slot_id; symbol = Store.format rt.store s.ssymbol })) (List.rev open_)) (Ordered.bindings f.slots)

(* A call: arguments are values the caller evaluated (and may be symbolic). *)
let call_enter rt (procedure : Program.procedure) evaluated return_to results =
  let args = List.map (settle rt) evaluated in
  rt.activations <- rt.activations + 1;
  let label = Printf.sprintf "%s#%d" procedure.name rt.activations in
  let callee = new_frame (Some label) procedure.body (Some return_to) results in
  rt.frames <- callee :: rt.frames;
  rt.frame <- callee;
  List.iter2
    (fun (noun, _, _) arg ->
      (match arg with Symbolic t -> Store.note_use rt.store t rt.now | Concrete _ -> ());
      define rt noun arg)
    procedure.params args;
  emit rt (Call { frame = label; args = List.map2 (fun (_, name, _) a -> name ^ " := " ^ show rt a) procedure.params args });
  label

(* A return: closes the call's loops and obligations, pops its frame and writes the results
   into the caller. Says where the call was made from. *)
let call_return rt evaluated =
  let values = List.map (settle rt) evaluated in
  let returning = rt.frame in
  let return_to = match returning.return_to with Some p -> p | None -> fault "only a callable plane returns; the main volume ends with '끝이다'" in
  while rt.frame.cycles <> [] && rt.stop = None do leave_innermost rt done;
  end_iteration rt returning.root;
  unanswered rt returning;
  emit rt (Return { frame = Option.get returning.label; values = List.map (show rt) values });
  rt.frames <- List.tl rt.frames;
  let caller = List.hd rt.frames in
  rt.frame <- caller;
  (* A plane that returns nothing gives () to a single receiving noun. *)
  List.iteri (fun i noun -> assign rt noun (match List.nth_opt values i with Some v -> v | None -> Concrete Value.Unit)) returning.results;
  (return_to, caller)

let end_ rt =
  if List.length rt.frames > 1 then fault "'끝이다' ends the program; a callable plane returns with '돌려준다' or '돌아간다'";
  while rt.frame.cycles <> [] && rt.stop = None do leave_innermost rt done;
  end_iteration rt rt.main.root;
  emit rt End;
  List.iter (fun (m, _, symbol, _, _) -> emit rt (Unanswered { slot = "다음 " ^ m; symbol = Store.format rt.store symbol })) rt.awaiting;
  rt.awaiting <- [];
  List.iter (fun (_, _, _, _, text) -> emit rt (Unchecked text)) rt.claims;
  rt.claims <- [];
  unanswered rt rt.frame;
  let undetermined = held rt 0 in
  if rt.stop = None && undetermined <> [] then begin
    let symbols = dedup undetermined in
    emit rt (Ambiguous symbols);
    halt rt Ambiguous_status (Printf.sprintf "the output depends on %s, which the constraints leave open" (String.concat ", " symbols))
  end

(* Conditions. A comparison reports both sides; it needs both of them now. *)
let test_equality rt left right negated =
  match need_now rt [ left; right ] "this condition" with
  | [ l; r ] ->
      let holds = Value.same l r <> negated in
      emit rt (Test { left = l; right = r; negated; holds });
      holds
  | _ -> assert false

let test_order rt op left right =
  match need_now rt [ left; right ] "this condition" with
  | [ l; r ] ->
      let holds = Numeric.order op l r in
      emit rt (Order { op; left = l; right = r; holds });
      holds
  | _ -> assert false

let test_bool rt value =
  let holds = match need_now rt [ value ] "this condition" with [ Value.Bool b ] -> b | _ -> false in
  emit rt (Condition holds);
  holds

(* ---- Steps and the result. *)

let begin_step rt step at source =
  rt.effects <- [];
  rt.now <- step;
  rt.last_at <- at;
  rt.last_frame <- rt.frame.label;
  rt.sentence <- source

let effects rt = List.rev rt.effects

(* The run's result. [machine] is how space ended the run (None if time stopped it first);
   a temporal stop outranks it. *)
let finish rt (machine : M.outcome option) steps trace =
  let ended = match rt.stop with Some (status, message) -> Temporal { status; steps; at = rt.last_at; message } | None -> Machine (Option.get machine) in
  (* An outcome inside a call says which activation it happened in. *)
  let label = match ended with Machine (Void _ | Step_limit _) -> rt.frame.label | _ -> rt.last_frame in
  let values = List.filter_map (fun (noun, v) -> match settle rt v.binding with Concrete c -> Some (name_of rt noun, c) | Symbolic _ -> None) (Ordered.bindings rt.main.current) in
  let summarize (i : Store.info) =
    { slabel = i.label; snoun = i.noun; sborn = i.born; state = Store.state_name (Store.state rt.store i.id); svalue = Option.map Value.render i.value; resolved_at = i.resolved_at;
      loop = i.self_loop; mark = (if i.value <> None && i.self_loop <> None then Some "SELF_CAUSED" else if i.retroactive then Some "RETRO" else None) }
  in
  (* The run is over: whatever is still held is written as "?". *)
  commit ~all:true rt;
  (match rt.replay with
  | Some (events, next) when !next < Array.length events ->
      raise (Replay_divergence (Printf.sprintf "replay diverged: the run ended with %d recorded effect(s) still to come (next: %s)" (Array.length events - !next) events.(!next).source))
  | _ -> ());
  let stdout = String.concat "" (List.map (fun w -> Option.value w.text ~default:"?" ^ if w.newline then "\n" else "") (Dynarray.to_list rt.writes)) in
  let output = if stdout = "" then [] else String.split_on_char '\n' (if String.ends_with ~suffix:"\n" stdout then String.sub stdout 0 (String.length stdout - 1) else stdout) in
  { outcome = (ended, label); output; events = List.rev rt.events; values; symbols = List.map summarize (Store.all rt.store);
    versions = List.rev_map (fun (frame, v) -> { vframe = frame; vnoun = name_of rt v.noun; vindex = v.index; vdefined_at = v.defined_at; vvalue = lazy (describe rt v.binding); vuses = List.rev v.uses }) rt.history;
    trace; temporal = rt.graph }
