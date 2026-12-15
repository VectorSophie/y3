(* The replay artifact (docs/spec/replay.md): a recorded run's committed effects, bound to the
   exact program that made them.

     Y3REPLAY 1
     {"magic":"Y3REPLAY","version":1,"toolchain":…,"program":"<sha256 of the Y3BC artifact>",
      "capabilities":{…},"events":[…],"integrity":"<sha256 of the events>"}

   A program is identified by the hash of its bytecode artifact, never by a path. The
   integrity hash catches a truncated or edited log. *)

open Y3_semantics
module J = Y3_json.Json
module C = Y3_runtime.Core

let magic = "Y3REPLAY"
let version = 1
let toolchain = Printf.sprintf "y3 0.1.0 (Y3BC %d)" Y3_compiler.Bytecode.version

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt
let hash = Y3_binary.Sha256.hex

let write ~artifact (host : Host.t) events =
  let events = J.list Y3_json.Runtime_json.event events in
  Printf.sprintf "%s %d\n%s\n" magic version
    (J.to_text
       (J.obj
          [ ("magic", J.str magic); ("version", J.int version); ("toolchain", J.str toolchain); ("program", J.str (hash artifact));
            ("capabilities", J.obj (List.map (fun c -> (Host.capability_name c, J.bool (Host.provides host c))) Host.capabilities)); ("events", events);
            ("integrity", J.str (hash (J.to_text events))) ]))

(* A log is input: each event is checked for shape, and the runtime checks its value again. *)
let read_event (j : J.t) : C.event =
  let bad () = error "the replay has a malformed event" in
  let text k = match J.field k j with Some (`String s) -> s | _ -> bad () in
  let optional k = match J.field k j with Some `Null -> None | Some (`String s) -> Some s | _ -> bad () in
  let at = match J.field "at" j with Some p -> ( try Y3_compiler.Bytecode.read_coordinate "event" p with Y3_compiler.Bytecode.Error _ -> bad ()) | None -> bad () in
  { step = (match J.field "step" j with Some (`Int n) -> n | _ -> bad ()); at; frame = optional "frame"; source = text "source"; kind = text "kind"; resource = optional "resource";
    args = (match J.field "args" j with Some (`List l) -> List.map (function `String s -> s | _ -> bad ()) l | _ -> bad ()); value = text "value";
    payload = (match J.field "payload" j with Some p -> p | None -> bad ()) }

(* Reads a replay for this program, refusing anything that does not belong to it. *)
let read ?(force = false) ~artifact text =
  let header, body = match String.index_opt text '\n' with Some i -> (String.sub text 0 i, String.sub text (i + 1) (String.length text - i - 1)) | None -> (text, text) in
  let found = if String.starts_with ~prefix:(magic ^ " ") header then Y3_text.Unicode.chop_prefix ~prefix:(magic ^ " ") header else "" in
  if not (Y3_text.Unicode.is_digits found) then error "not a Y3 replay (no 'Y3REPLAY <version>' header)";
  if found <> string_of_int version then error "replay version %s is not supported: this toolchain reads version %d" found version;
  let j = try Yojson.Safe.from_string body with Yojson.Json_error _ | Failure _ -> error "the replay is truncated or not valid JSON" in
  match (J.field "magic" j, J.field "version" j, J.field "events" j, J.field "program" j) with
  | Some (`String m), Some (`Int v), Some (`List events as log), Some (`String program) when m = magic && v = version ->
      if J.field "integrity" j <> Some (`String (hash (J.to_text log))) then error "the replay's events do not match its integrity hash: it was truncated or edited";
      if program <> hash artifact && not force then
        error "this replay was recorded for program %s…, not for this one (%s…); use --force to replay it anyway" (String.sub program 0 (min 12 (String.length program))) (String.sub (hash artifact) 0 12);
      List.map read_event events
  | _ -> error "the replay's header and body disagree"
