(* y3: run, trace, check, format and compile programs (docs/toolchain.md). *)

open Cmdliner
open Y3_syntax
open Y3_semantics
open Y3_toolchain
module B = Y3_compiler.Bytecode
module W = Y3_compiler.Wasm_backend
module J = Y3_json.Json
module Legacy = Y3_legacy.Legacy
module Trace = Y3_runtime.Trace_text

(* The command cannot go on: a message on stderr and exit status 1. *)
exception Fatal of string

let fatal fmt = Printf.ksprintf (fun m -> raise (Fatal m)) fmt
let say fmt = Printf.ksprintf (fun m -> print_string m; print_char '\n') fmt

(* ---- Loading and compiling. *)

let report file diagnostics = List.iter (fun d -> prerr_endline (Diagnostic.format ~file d)) diagnostics
let has_errors = List.exists (fun (d : Diagnostic.t) -> d.severity = Error)

exception Reported (* its diagnostics are already on stderr *)

let load file source =
  let loaded = Y3_container.Document.load source in
  report file loaded.diagnostics;
  match loaded.ast with Some ast when not (has_errors loaded.diagnostics) -> (ast, loaded) | _ -> raise Reported

let folder file = Filename.dirname (Files.absolute file)

(* Compiles a program, printing every diagnostic. Imports resolve through the package
   resolver: local paths, and git imports at the revision y3.lock pins. *)
let compile ?resolver file source =
  let ast, loaded = load file source in
  let resolver = match resolver with Some r -> r | None -> Packages.resolver ~root:(folder file) `Locked in
  let options : Program.options = { resolve = Some resolver.Packages.resolve; path = Some (Files.relative file); libraries = Some (Native_host.library_loader (folder file)) } in
  let space = match loaded.space with Some s -> s | None -> raise Reported in
  let program, diagnostics = try Program.compile_program ~options ast space with Packages.Error m -> fatal "%s: %s" file m in
  report file diagnostics;
  match (program, loaded.manifest) with Some p, Some m -> (p, m) | _ -> raise Reported

let module_name file (manifest : Y3_space.Manifest.t) = Option.value manifest.name ~default:(Files.stem file)
let is_library (p : Program.t) = Array.length p.main.space.layers = 0
let artifact_of file program manifest = B.build program manifest ~module_:(module_name file manifest)

(* ---- run and trace. *)

type engine = Vm | Hir | Wasm
type run = { max_steps : string option; input : string option; engine : engine; record : string option; replay : string option; force : bool }

let is_wasm bytes = String.starts_with ~prefix:"\000asm" bytes
let is_bytecode source = String.starts_with ~prefix:(B.magic ^ " ") source

(* What a file runs as: its bytecode (a program's identity for replay) and its engine. *)
let executable file source engine =
  let on_wasm (w : W.t) = fun ?max_steps ?host ?replay () -> W.run ?max_steps ?host ?replay w in
  let on_vm loaded = fun ?max_steps ?host ?replay () -> Y3_compiler.Vm.run ?max_steps ?host ?replay loaded in
  let of_bytecode artifact =
    let loaded = try B.load_text artifact with B.Error m -> fatal "%s: %s" file m in
    (artifact, if engine = Wasm then on_wasm (W.load (W.compile loaded artifact)) else on_vm loaded)
  in
  if is_wasm source then begin
    if engine = Hir then fatal "%s is a WebAssembly artifact: only the wasm engine runs it" file;
    let w = try W.load source with W.Error m -> fatal "%s: %s" file m in
    (w.artifact, on_wasm w)
  end
  else if is_bytecode source then begin
    if engine = Hir then fatal "%s is bytecode: only the VM runs it" file;
    of_bytecode source
  end
  else
    let program, manifest = compile file source in
    if is_library program then fatal "%s is a library module: it has callable planes and types but no volume to run" file;
    (* The interpreter runs what the CFG cannot hold, so it does not need an artifact. *)
    if engine = Hir then
      ((try artifact_of file program manifest with Y3_compiler.Cfg.Error _ -> ""), fun ?max_steps ?host ?replay () -> Y3_runtime.Interpreter.run ?max_steps ?host ?replay program manifest)
    else of_bytecode (artifact_of file program manifest)

let legacy_input text =
  let tokens = List.filter (( <> ) "") (String.split_on_char ' ' (String.map (function ',' | '\t' | '\n' | '\r' -> ' ' | c -> c) (Option.value text ~default:""))) in
  List.map
    (fun t -> if Y3_text.Unicode.is_digits (Y3_text.Unicode.chop_prefix ~prefix:"-" t) then float_of_string t else fatal "Invalid input token '%s'. Only integers are allowed." t)
    tokens

let legacy f =
  try f () with
  | Legacy.Parse_error { line; text; reason } -> fatal "ParseError(line=%d)\ntext: %s\nreason: %s" line text reason
  | Legacy.Runtime_error m -> fatal "RuntimeError: %s" m

let run ~trace file (o : run) =
  let source = Files.read file in
  let max_steps =
    Option.map
      (fun n -> match int_of_string_opt n with Some i when Y3_text.Unicode.is_digits n -> i | _ -> fatal "Invalid --max-steps value '%s'. Expected non-negative integer." n)
      (match o.max_steps with Some "" -> None | m -> m)
  in
  if not (is_wasm source || is_bytecode source || Y3_container.Document.is_planar source) then begin
    legacy (fun () ->
        let program = Legacy.parse source in
        let r = Legacy.run ?max_steps ~input:(legacy_input o.input) program in
        if trace then begin
          List.iter (fun s -> say "%s\n" (Legacy.format_step s)) r.trace;
          say "# halted after %d steps" r.steps
        end
        else print_string (if String.ends_with ~suffix:"\n" r.output then r.output else r.output ^ "\n"));
    0
  end
  else begin
    if o.record <> None && o.replay <> None then fatal "--record and --replay cannot be used together";
    (* Output is written as the program commits it; a trace prints the run instead. *)
    let host = Native_host.create ?stdin:o.input ?write:(if trace then Some ignore else None) ~root:(folder file) () in
    let artifact, execute = executable file source o.engine in
    let about f = match o.replay with Some path -> ( try f path with Replay.Error m | Y3_runtime.Core.Replay_divergence m -> fatal "%s: %s" path m) | None -> f "" in
    let replay = Option.map (fun path -> about (fun _ -> Replay.read ~force:o.force ~artifact (Files.read path))) o.replay in
    let result = about (fun _ -> execute ?max_steps ~host ?replay ()) in
    Option.iter (fun path -> Files.write path (Replay.write ~artifact host result.events)) o.record;
    let outcome, _ = result.outcome in
    if trace then print_string (Trace.program result) else if Trace.exit_code outcome <> 0 then prerr_endline (Trace.outcome result.outcome);
    Trace.exit_code outcome
  end

(* ---- The other commands. *)

let validate file =
  legacy (fun () -> say "valid (cells=%d)" (Hashtbl.length (Legacy.parse (Files.read file)).cells));
  0

let build file out target =
  let program, manifest = compile file (Files.read file) in
  if is_library program then fatal "%s is a library module: it has no volume to build into a program" file;
  let artifact = artifact_of file program manifest in
  let loaded = B.load_text artifact (* never write what the VM would refuse *) in
  let out = Option.value out ~default:(Files.clean (Filename.concat (Filename.dirname file) (Files.stem file ^ if target = `Wasm then ".wasm" else ".y3b"))) in
  Files.write out (if target = `Wasm then W.compile loaded artifact else artifact);
  say "built %s" out;
  0

let listing what file optimized =
  let program, manifest = compile file (Files.read file) in
  let mir, nodes = Y3_compiler.Executable.compile program manifest.start in
  let shown = if optimized then fst (Y3_compiler.Optimize.run mir) else mir in
  let describe (n : Y3_compiler.Cfg.node) = match nodes.(n.id).sentence with Some s when s <> "" -> "[" ^ s ^ "]" | _ -> "[ ]" in
  print_string (match what with `Cfg -> Y3_compiler.Cfg.format mir.cfg | `Mir -> Y3_compiler.Mir.format ~describe shown | `Bytecode -> artifact_of file program manifest);
  0

let ir file = print_string (Hir_text.program (fst (compile file (Files.read file)))); 0

let check file =
  let program, _ = compile file (Files.read file) in
  let layers = Array.to_list program.main.space.layers in
  let sizes = String.concat ", " (List.map (fun (l : Y3_space.Volume.layer) -> Printf.sprintf "%d×%d" l.plane.width l.plane.height) layers) in
  let callables = match List.length program.procedures with 0 -> "" | n -> Printf.sprintf ", %d callable plane(s)" n in
  if layers = [] then say "ok: library module%s" callables else say "ok: %d layer(s) [%s]%s" (List.length layers) sizes callables;
  0

let test paths engine =
  let passed = ref 0 and failed = ref 0 in
  let lines l = J.to_text (J.list J.str l) in
  let one file =
    let source = Files.read file in
    match Option.bind (Y3_container.Document.load source).manifest (fun m -> m.test) with
    | None -> ()
    | Some expected ->
        let _, execute = executable file source engine in
        let result = execute ~host:(Native_host.create ~stdin:expected.stdin ~write:ignore ~root:(folder file) ()) () in
        let status, _, _ = Y3_editor.Events.status_of (fst result.outcome) in
        let problems =
          (if status <> expected.status then [ Printf.sprintf "outcome %s, expected %s" status expected.status ] else [])
          @ match expected.output with Some o when o <> result.output -> [ Printf.sprintf "output %s, expected %s" (lines result.output) (lines o) ] | _ -> []
        in
        if problems = [] then begin incr passed; say "ok   %s" file end else begin incr failed; say "FAIL %s: %s" file (String.concat "; " problems) end
  in
  List.iter one (List.concat_map Files.sources (if paths = [] then [ "." ] else paths));
  say "%d passed, %d failed" !passed !failed;
  if !failed > 0 then 1 else 0

let doc file json std =
  let print j = print_string (J.to_text ~indent:2 j ^ "\n") in
  (match if std then None else file with
  | None ->
      let entries = Documentation.standard_library in
      if json then
        print (J.list (fun (e : Documentation.entry) -> J.obj [ ("namespace", J.str e.namespace); ("name", J.str e.name); ("id", J.str e.id); ("kind", J.str e.kind); ("signature", J.str e.signature) ]) entries)
      else List.iter (fun (e : Documentation.entry) -> say "%s %s  %s  (%s, %s)" e.namespace e.name e.signature e.id e.kind) entries
  | Some file ->
      let ast, _ = load file (Files.read file) in
      let m = Documentation.of_module ast ~fallback:(Files.stem file) in
      if json then print (Y3_json.Semantics_json.documentation m) else print_string (Documentation.format m));
  0

let lock file =
  let packages = Packages.resolver ~root:(folder file) `Update in
  ignore (compile ~resolver:packages file (Files.read file));
  Packages.write_lock (folder file) (packages.lock ());
  say "locked %d package(s)" (List.length (packages.lock ()));
  0

(* Every cell of every plane, in order: what a notation rewrite must keep. *)
let cells_of (ast : Ast.document) =
  let definitions = match ast.appendix with Some a -> List.map (fun (d : Ast.definition) -> Ast.Inline d.plane) a.definitions | None -> [] in
  let of_plane = function Ast.Ref r -> [ [ Some r.name ] ] | Inline p -> List.map (fun (r : Ast.row) -> List.map (fun (c : Ast.cell) -> c.text) r.cells) p.rows in
  List.map of_plane (List.map (fun (s : Ast.plane_slot) -> s.plane) ast.volume @ definitions)

let fmt file projection notation write check_only =
  let source = Files.read file in
  let ast, _ = load file source in
  let formatted = Y3_format.Formatter.format ~projection ?notation ast in
  (* A sentence that is not well formed could split differently as verse: refuse any rewrite
     that changes the space. *)
  (match notation with
  | None -> ()
  | Some n -> (
      let cells text = Result.map cells_of (Document_parser.parse text) in
      match (cells formatted, cells (Y3_format.Formatter.format ~projection ast)) with
      | Ok a, Ok b when a = b -> ()
      | _ -> fatal "%s: cannot rewrite as %s without changing its cells" file (match n with Ast.Verse -> "verse" | Cells -> "cells")));
  if check_only then begin if source <> formatted then fatal "%s: not formatted" file end else if write then Files.write file formatted else print_string formatted;
  0

let documents f = try f () with Y3_container.Pack.Document_error ds -> fatal "%s" (String.concat "\n" (List.map (fun d -> Diagnostic.format d) ds))

let unpack file out force =
  let out = Option.value out ~default:(Files.clean (Filename.concat (Filename.dirname file) (Files.stem file))) in
  if Sys.file_exists out && Sys.readdir out <> [||] && not force then fatal "%s already exists and is not empty (use --force)" out;
  documents (fun () ->
      List.iter
        (fun (path, text) ->
          let target = List.fold_left Filename.concat out (String.split_on_char '/' path) in
          Files.make_directory (Filename.dirname target);
          Files.write target text)
        (Y3_container.Pack.unpack (Files.read file)));
  say "unpacked to %s" out;
  0

let pack dir out force =
  let rec trim d = if d <> "" && Files.is_separator d.[String.length d - 1] then trim (String.sub d 0 (String.length d - 1)) else d in
  let out = Option.value out ~default:(trim dir ^ ".y3") in
  if Sys.file_exists out && not force then fatal "%s already exists (use --force)" out;
  documents (fun () -> Files.write out (Y3_container.Pack.pack (Files.tree dir)));
  say "packed to %s" out;
  0

(* The engine protocol, for tools that keep one process: a JSON request a line on stdin, an
   answer a line on stdout. *)
let serve () =
  set_binary_mode_in stdin true;
  (try
     while true do
       print_string (Y3_api.Api.handle_string (input_line stdin));
       print_char '\n';
       flush stdout
     done
   with End_of_file -> ());
  0

(* ---- The command line. *)

let file = Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc:"Path to a .y3 document.")
let out doc = Arg.(value & opt (some string) None & info [ "o"; "out" ] ~docv:"PATH" ~doc)
let force doc = Arg.(value & flag & info [ "f"; "force" ] ~doc)

let engine =
  Arg.(value & opt (enum [ ("vm", Vm); ("hir", Hir); ("wasm", Wasm) ]) Vm & info [ "engine" ] ~docv:"ENGINE" ~doc:"$(b,vm) (the bytecode VM), $(b,hir) (the reference interpreter) or $(b,wasm) (the WebAssembly backend).")

let running =
  let optional names docv doc = Arg.(value & opt (some string) None & info names ~docv ~doc) in
  let input = optional [ "i"; "input" ] "TEXT" "Standard input for the program." and max_steps = optional [ "max-steps" ] "COUNT" "Execution step limit (default: the manifest's, or 10000)." in
  (input, max_steps, optional)

let run_term =
  let input, max_steps, optional = running in
  let make file input max_steps engine record replay force = run ~trace:false file { max_steps; input; engine; record; replay; force } in
  Term.(
    const make $ file $ input $ max_steps $ engine
    $ optional [ "record" ] "FILE" "Record the run's effects to a replay file."
    $ optional [ "replay" ] "FILE" "Replay a recorded run: effects return their recorded results."
    $ Arg.(value & flag & info [ "force" ] ~doc:"Replay a recording made for a different program."))

let trace_term =
  let input, max_steps, _ = running in
  let make file input max_steps engine = run ~trace:true file { max_steps; input; engine; record = None; replay = None; force = false } in
  Term.(const make $ file $ input $ max_steps $ engine)

let optimized = Arg.(value & flag & info [ "optimized" ] ~doc:"After optimization, as the VM runs it.")

let commands =
  let command name doc term = Cmd.v (Cmd.info name ~doc) term in
  let folder_argument = Arg.(required & pos 0 (some string) None & info [] ~docv:"DIR" ~doc:"Folder produced by $(b,y3 unpack).") in
  [ command "run" "run a program" run_term; command "trace" "trace a program step by step" trace_term;
    command "check" "check a document: structure, manifest, every sentence, and types" Term.(const check $ file);
    command "fmt" "print a document in canonical form"
      Term.(
        const fmt $ file
        $ Arg.(value & opt (enum Y3_format.Projection.all) Y3_format.Projection.Perspective & info [ "p"; "projection" ] ~docv:"STYLE" ~doc:"Depth projection: $(docv) is $(b,flat), $(b,perspective) or $(b,strong).")
        $ Arg.(value & opt (some (enum [ ("verse", Ast.Verse); ("cells", Ast.Cells) ])) None & info [ "n"; "notation" ] ~docv:"NOTATION" ~doc:"Rewrite every plane as $(b,verse) or $(b,cells).")
        $ Arg.(value & flag & info [ "w"; "write" ] ~doc:"Rewrite the file in place.")
        $ Arg.(value & flag & info [ "check" ] ~doc:"Exit with status 1 if the file is not already formatted."));
    command "build" "compile a program to bytecode (.y3b) or to WebAssembly (.wasm)"
      Term.(
        const build $ file $ out "Output file (default: the file name with .y3b or .wasm)."
        $ Arg.(value & opt (enum [ ("y3bc", `Y3bc); ("wasm", `Wasm) ]) `Y3bc & info [ "target" ] ~docv:"TARGET" ~doc:"$(b,y3bc) or $(b,wasm)."));
    command "test" "run every program with a [test] table in its manifest and check its output and outcome"
      Term.(const test $ Arg.(value & pos_all string [] & info [] ~docv:"PATH" ~doc:"Files or directories (default: the current one).") $ engine);
    command "doc" "print a module's documentation, or the standard library's"
      Term.(
        const doc
        $ Arg.(value & pos 0 (some string) None & info [] ~docv:"FILE" ~doc:"Path to a .y3 document; the standard library without one.")
        $ Arg.(value & flag & info [ "json" ] ~doc:"Machine-readable output.")
        $ Arg.(value & flag & info [ "std" ] ~doc:"The standard library instead."));
    command "lock" "resolve git imports to revisions and write y3.lock" Term.(const lock $ file);
    command "ir" "print a program's typed IR: one statement per cell, with its types and source position" Term.(const ir $ file);
    command "cfg" "print a program's spatial control-flow graph" Term.(const (fun f o -> listing `Cfg f o) $ file $ optimized);
    command "mir" "print a program's MIR" Term.(const (fun f o -> listing `Mir f o) $ file $ optimized);
    command "bytecode" "print a program's bytecode artifact" Term.(const (fun f o -> listing `Bytecode f o) $ file $ optimized);
    command "unpack" "write a document's internal representation to a folder" Term.(const unpack $ file $ out "Output folder (default: the file name without .y3)." $ force "Write into an existing, non-empty folder.");
    command "pack" "assemble an unpacked folder back into one .y3 document" Term.(const pack $ folder_argument $ out "Output file (default: the folder's name with .y3)." $ force "Overwrite an existing file.");
    command "validate" "validate a program of the first language" Term.(const validate $ file);
    command "serve" "answer engine requests, one JSON object a line, for editors and other tools" Term.(const serve $ const ()) ]

let () =
  Native_host.use_unicode_console ();
  set_binary_mode_out stdout true;
  set_binary_mode_out stderr true;
  let info = Cmd.info "y3" ~version:"0.1.0" ~doc:"Y3 (이삼): run, trace, check, format and compile programs" in
  let status =
    try Cmd.eval' ~catch:false ~term_err:1 (Cmd.group info commands) with
    | Fatal m | Sys_error m | Packages.Error m | Y3_compiler.Cfg.Error m -> prerr_endline m; 1
    | Reported -> 1
  in
  exit (if status = Cmd.Exit.cli_error then 1 else status)
