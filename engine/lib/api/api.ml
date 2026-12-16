(** Requests by name. Each takes and returns JSON, so
    that every front end, and the differential tests, see the same answers. *)

open Y3_syntax

open Y3_format
open Y3_json
module C = Y3_container

(* Errors that are part of a request's contract, as {thrown: {name, message}}. *)
let thrown name ?(diagnostics = []) message =
  `Assoc ([ ("thrown", `Assoc ([ ("name", `String name); ("message", `String message) ] @ if diagnostics = [] then [] else [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics) ])) ])

let guarded f =
  try f () with
  | Refactor.Refactor_error m -> thrown "Y3RefactorError" m
  | C.Pack.Document_error ds -> thrown "Y3DocumentError" ~diagnostics:ds (String.concat "\n" (List.map (fun d -> Diagnostic.format d) ds))

let with_document r f = match Document_parser.parse (Json.get_string "source" r) with Ok ast -> f ast | Error _ -> `Null
let get_int key r = match Json.field key r with Some (`Int i) -> i | _ -> invalid_arg ("expected an integer " ^ key)
let get_opt key r = match Json.field key r with Some (`String s) -> Some s | _ -> None

let get_float key r =
  match Json.field key r with
  | Some (`Int i) -> float_of_int i
  | Some (`Float f) -> f
  | Some (`Intlit s) -> float_of_string s
  | Some (`Assoc [ ("$number", `String s) ]) -> (match s with "NaN" -> Float.nan | "Infinity" -> Float.infinity | "-Infinity" -> Float.neg_infinity | _ -> -0.)
  | _ -> invalid_arg ("expected a number " ^ key)

(* POSIX path arithmetic, as Node's path.posix: imports and libraries resolve against the
   importing file's directory. *)
let normalize path =
  let absolute = String.starts_with ~prefix:"/" path in
  let parts =
    List.fold_left
      (fun acc seg ->
        match (seg, acc) with
        | ("" | "."), _ -> acc
        | "..", top :: rest when top <> ".." -> rest
        | "..", [] when absolute -> acc
        | _ -> seg :: acc)
      [] (String.split_on_char '/' path)
  in
  let body = String.concat "/" (List.rev parts) in
  if absolute then "/" ^ body else if body = "" then "." else body

let dirname path = match String.rindex_opt path '/' with Some 0 -> "/" | Some i -> String.sub path 0 i | None -> "."
let beside from path = normalize (dirname (Option.value from ~default:".") ^ "/" ^ path)
let table key r = match Json.field key r with Some (`Assoc l) -> List.filter_map (fun (k, v) -> match v with `String s -> Some (k, s) | _ -> None) l | _ -> []
let unhex h = String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))

(* compileSource: modules come from the request's [modules] (path → source), libraries from
   its [libraries] (path → hex bytes), both keyed by paths relative to the repository. *)
let compile_options r =
  let path = get_opt "path" r in
  let modules = table "modules" r and libraries = table "libraries" r in
  let resolve import from =
    let key = beside from import in
    Option.map (fun source -> { Y3_semantics.Program.path = key; source; ast = None }) (List.assoc_opt key modules)
  in
  let load lib = Option.map unhex (List.assoc_opt (beside path lib) libraries) in
  ({ Y3_semantics.Program.resolve = Some resolve; path; libraries = Some load } : Y3_semantics.Program.options)

let compile r = Semantics_json.compiled (Y3_semantics.Program.compile_source ~options:(compile_options r) (Json.get_string "source" r))

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

let manifest_of source =
  let front = match Document_parser.parse source with Ok ast -> ast.front_matter | Error _ -> None in
  let span = Option.map (fun (f : Ast.front_matter) -> f.span) front and text = Option.map (fun (f : Ast.front_matter) -> f.text) front in
  Option.value (fst (Y3_space.Manifest.interpret ?span text)) ~default:Y3_space.Manifest.default

(* Runs on an in-memory host: [stdin], [files] (path → text), [now] (milliseconds), [deny]
   (capabilities), [maxSteps]. With [replay], runs again from the recorded events on a host
   with nothing in it: "same", or with the nth event dropped ("drop:n") or its result
   forged ("forge:n"). *)
let execute r diagnostics (engine : ?max_steps:int -> ?host:Y3_semantics.Host.t -> ?replay:Y3_runtime.Core.event list -> unit -> Y3_runtime.Core.result) =
  let deny = match Json.field "deny" r with Some (`List l) -> List.filter_map (function `String c -> List.find_opt (fun x -> Y3_semantics.Host.capability_name x = c) Y3_semantics.Host.capabilities | _ -> None) l | _ -> [] in
  let now = match get_opt "now" r with Some n -> Z.of_string n | None -> Z.zero in
  let max_steps = match Json.field "maxSteps" r with Some (`Int n) -> Some n | _ -> None in
  let attempt ?replay (memory : Y3_semantics.Host.memory) host =
    let result = engine ?max_steps ~host ?replay () in
    ( result,
      `Assoc
        [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics); ("result", Runtime_json.result result); ("stdout", `String (Buffer.contents memory.stdout));
          ("trace", `String (Y3_runtime.Trace_text.program result)); ("exitCode", `Int (Y3_runtime.Trace_text.exit_code (fst result.outcome))) ] )
  in
  let memory = Y3_semantics.Host.memory ?stdin:(get_opt "stdin" r) ~files:(table "files" r) ~now ~deny () in
  let recorded, answer = attempt memory { memory.host with load_library = (compile_options r).libraries } in
  match get_opt "replay" r with
  | None -> answer
  | Some how -> (
      let how, n = match String.split_on_char ':' how with [ h; n ] -> (h, int_of_string n) | _ -> (how, -1) in
      let edit i (e : Y3_runtime.Core.event) = if i <> n then [ e ] else if how = "drop" then [] else [ { e with payload = `Assoc [ ("text", `String "forged") ] } ] in
      let events = List.concat (List.mapi edit recorded.events) in
      let empty = Y3_semantics.Host.memory () in
      try snd (attempt ~replay:events empty { empty.host with load_library = None }) with Y3_runtime.Core.Replay_divergence m -> `Assoc [ ("diverged", `String m) ])

module B = Y3_compiler.Bytecode
module Wasm_backend = Y3_compiler.Wasm_backend

let module_name (manifest : Y3_space.Manifest.t) = Option.value manifest.name ~default:"main"

(* A program too large for the compiler is a resource limit, not an error in the program. *)
let within_limits f = try f () with Y3_compiler.Cfg.Error m -> `Assoc [ ("limit", `String m) ]

(* runSource: compiles, then runs with [engine]: "hir" (the reference interpreter), "vm" or
   "wasm". *)
let run r =
  let source = Json.get_string "source" r in
  match Y3_semantics.Program.compile_source ~options:(compile_options r) source with
  | None, diagnostics -> `Assoc [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics); ("result", `Null); ("stdout", `String "") ]
  | Some program, diagnostics ->
      let manifest = manifest_of source in
      within_limits (fun () ->
          execute r diagnostics
            (match get_opt "engine" r with
            | None | Some "hir" -> fun ?max_steps ?host ?replay () -> Y3_runtime.Interpreter.run ?max_steps ?host ?replay program manifest
            | Some engine ->
                let artifact = B.build program manifest ~module_:(module_name manifest) in
                let loaded = B.load_text artifact in
                if engine = "vm" then fun ?max_steps ?host ?replay () -> Y3_compiler.Vm.run ?max_steps ?host ?replay loaded
                else
                  let wasm = Wasm_backend.load (Wasm_backend.compile loaded artifact) in
                  fun ?max_steps ?host ?replay () -> Wasm_backend.run ?max_steps ?host ?replay wasm))

(* compileArtifact: every stage of a build, as text, and the artifacts' exact bytes. *)
let compile_artifact r =
  let source = Json.get_string "source" r in
  match Y3_semantics.Program.compile_source ~options:(compile_options r) source with
  | None, diagnostics -> `Assoc [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics) ]
  | Some program, diagnostics ->
      let manifest = manifest_of source in
      within_limits (fun () ->
          let mir, nodes = Y3_compiler.Executable.compile program manifest.start in
          let describe (n : Y3_compiler.Cfg.node) = match nodes.(n.id).sentence with Some s when s <> "" -> "[" ^ s ^ "]" | _ -> "[ ]" in
          let optimized, stats = Y3_compiler.Optimize.run mir in
          let artifact = B.build program manifest ~module_:(module_name manifest) in
          let text m = `String (Y3_compiler.Mir.format ~describe m) in
          `Assoc
            [ ("diagnostics", Json.list Syntax_json.diagnostic diagnostics); ("ir", `String (Y3_semantics.Hir_text.program program)); ("cfg", `String (Y3_compiler.Cfg.format mir.cfg));
              ("mir", text mir); ("optimized", text optimized); ("stats", `List [ `Int stats.folded; `Int stats.neutral; `Int stats.copies; `Int stats.dead ]);
              ("artifact", `String artifact); ("wasm", `String (hex (Wasm_backend.compile (B.load_text artifact) artifact))) ])

(* runArtifact: loads bytecode ([artifact], text) or WebAssembly ([wasm], hex) and runs it, or
   says why it is refused. An executable that breaks the VM's own invariants is [broken]. *)
let run_artifact r =
  try
    execute r []
      (match get_opt "wasm" r with
      | Some w -> let wasm = Wasm_backend.load (unhex w) in fun ?max_steps ?host ?replay () -> Wasm_backend.run ?max_steps ?host ?replay wasm
      | None -> let loaded = B.load_text (Json.get_string "artifact" r) in fun ?max_steps ?host ?replay () -> Y3_compiler.Vm.run ?max_steps ?host ?replay loaded)
  with
  | B.Error m | Wasm_backend.Error m -> `Assoc [ ("refused", `String m) ]
  | Y3_compiler.Vm.Error m -> `Assoc [ ("broken", `String m) ]

(* runLegacy: a program of the first language, with its trace. *)
let run_legacy r =
  let module L = Y3_legacy.Legacy in
  let input = match Json.field "input" r with Some (`List l) -> List.map (function `Int i -> float_of_int i | `Float f -> f | _ -> 0.) l | _ -> [] in
  match L.parse (Json.get_string "source" r) with
  | exception L.Parse_error e -> `Assoc [ ("parseError", `Assoc [ ("line", `Int e.line); ("text", `String e.text); ("reason", `String e.reason) ]) ]
  | program -> (
      match L.run ~max_steps:(get_int "maxSteps" r) ~input program with
      | exception L.Runtime_error m -> `Assoc [ ("runtimeError", `String m) ]
      | done_ ->
          `Assoc [ ("cells", `Int (Hashtbl.length program.cells)); ("output", `String done_.output); ("steps", `Int done_.steps); ("trace", `List (List.map (fun s -> `String (L.format_step s)) done_.trace)) ])

let handlers : (string * (Json.t -> Json.t)) list =
  [ ("compileSource", compile);
    ("runSource", run);
    ("session", Session.run);
    ("edit", Workspace.edit);
    ("workspace.open", Workspace.open_);
    ("workspace.close", Workspace.close);
    ("workspace.text", Workspace.update);
    ("workspace.check", Workspace.check);
    ("workspace.format", Workspace.format);
    ("workspace.act", Workspace.act);
    ("workspace.undo", Workspace.step Y3_editor.Model.undo);
    ("workspace.redo", Workspace.step Y3_editor.Model.redo);
    ("workspace.query", Workspace.query);
    ("workspace.rename", Workspace.rename);
    ("view", fun r -> Y3_view.View_json.of_view (Y3_view.View.build ~options:(compile_options r) (Json.get_string "source" r)));
    ("runLegacy", run_legacy);
    ("documentModule", fun r -> with_document r (fun ast -> `String (Y3_semantics.Documentation.format (Y3_semantics.Documentation.of_module ast ~fallback:"main"))));
    ("compileArtifact", compile_artifact);
    ("runArtifact", run_artifact);
    ("parseDocument", fun r -> Syntax_json.parse_result (Document_parser.parse (Json.get_string "source" r)));
    ("parseSentence", fun r -> Syntax_json.sentence_result (Sentence_parser.parse (Json.get_string "text" r)));
    ("normalizeCellText", fun r -> Json.opt Json.str (Document_parser.normalize_cell_text (Json.get_string "raw" r)));
    ("parseType", fun r -> Syntax_json.(attempt type_ast Declarations.parse_type) (Json.get_string "text" r));
    ("parseSignature", fun r -> Syntax_json.(attempt signature Declarations.parse_signature) (Json.get_string "text" r));
    ("parseTypeDeclaration", fun r -> Syntax_json.(attempt type_declaration Declarations.parse_type_declaration) (Json.get_string "text" r));
    ("parseForeignDeclaration", fun r -> Syntax_json.(attempt foreign_declaration Declarations.parse_foreign_declaration) (Json.get_string "text" r));
    ("loadDocument", fun r -> Space_json.loaded (C.Document.load (Json.get_string "source" r)));
    ("orientations", fun _ -> Space_json.orientations ());
    ("displayWidth", fun r -> Json.int (Width.display_width (Json.get_string "text" r)));
    ("formatFloat", fun r -> Json.str (Y3_text.Number_text.format_float (get_float "value" r) (get_int "width" r)));
    ("canonicalCell", fun r -> Json.str (Canonical.cell (Json.get_string "text" r)));
    ("canonicalDeclaration", fun r -> Json.str (Canonical.declaration (Json.get_string "text" r)));
    ("canonicalSignature", fun r -> Json.str (Canonical.signature (Json.get_string "text" r)));
    ( "renameTypeIn",
      fun r ->
        Json.opt Json.str
          (Canonical.rename_type_in (Json.get_string "text" r) ~signature:(Json.get_string "kind" r = "signature") ~from:(Json.get_string "from" r) ~to_:(Json.get_string "to" r)) );
    ( "formatDocument",
      fun r ->
        with_document r (fun ast ->
            let projection = Option.bind (get_opt "projection" r) Projection.of_string in
            let notation = match get_opt "notation" r with Some "verse" -> Some Ast.Verse | Some "cells" -> Some Ast.Cells | _ -> None in
            Json.str (Formatter.format ?projection ?notation ast)) );
    ("extractPlane", fun r -> with_document r (fun ast -> guarded (fun () -> Syntax_json.document (Refactor.extract ast (get_int "z" r) (Json.get_string "name" r)))));
    ("inlinePlane", fun r -> with_document r (fun ast -> guarded (fun () -> Syntax_json.document (Refactor.inline ast (get_int "z" r)))));
    ("unpackDocument", fun r -> guarded (fun () -> Space_json.map (C.Pack.unpack (Json.get_string "source" r))));
    ( "packDocument",
      fun r ->
        guarded (fun () ->
            let files = match Json.field "files" r with Some (`List l) -> List.map (function `List [ `String k; `String v ] -> (k, v) | _ -> invalid_arg "files") l | _ -> [] in
            Json.str (C.Pack.pack files)) ) ]

let ops () = List.map fst handlers

let handle (request : Json.t) : Json.t =
  match Json.field "op" request with
  | Some (`String op) -> (
      match List.assoc_opt op handlers with
      | Some h -> (
          (* An exception that gets this far is a fault in the engine, not in the request: with
             OCAMLRUNPARAM=b its origin goes to stderr. *)
          try `Assoc [ ("result", h request) ] with
          | Y3_semantics.Cancel.Cancelled | Fun.Finally_raised Y3_semantics.Cancel.Cancelled -> `Assoc [ ("cancelled", `Bool true) ]
          | e ->
              if Printexc.backtrace_status () then prerr_string (Printexc.get_backtrace ());
              `Assoc [ ("error", `String (Printexc.to_string e)) ])
      | None -> `Assoc [ ("error", `String ("unknown op " ^ op)) ])
  | _ -> `Assoc [ ("error", `String "a request names its op") ]

(* A request as a line of JSON, and its answer: there is always one. Yojson would write a
   float as the C library does, which is not the same on every system. *)
let handle_string s =
  let answer = match Yojson.Safe.from_string s with request -> handle request | exception Yojson.Json_error _ -> `Assoc [ ("error", `String "a request is a JSON object") ] in
  Json.to_text answer
