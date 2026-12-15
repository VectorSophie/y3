(* What the frozen corpus cannot hold: the conformance fixtures against their golden files,
   and behaviour that lives between requests (open documents, cancellation, packages). *)

module Json = Y3_json.Json
module Packages = Y3_toolchain.Packages

let json_text j = Json.to_text j

let failed = ref 0

let test name f =
  match f () with
  | () -> ()
  | exception e ->
      incr failed;
      Printf.printf "✗ %s: %s\n%!" name (match e with Failure m -> m | e -> Printexc.to_string e)

let check what ok = if not ok then failwith what
let equal what show want got = if want <> got then failwith (Printf.sprintf "%s: wanted %s, got %s" what (show want) (show got))
let read path = In_channel.with_open_bin path In_channel.input_all
let write path text = Out_channel.with_open_bin path (fun c -> Out_channel.output_string c text)
let unix text = String.concat "\n" (Y3_text.Unicode.split_on ~sep:"\r\n" text)

let ask op fields =
  match Y3_api.Api.handle (`Assoc (("op", `String op) :: fields)) with
  | `Assoc [ ("result", r) ] -> r
  | other -> failwith (op ^ ": " ^ Json.to_text other)

let rec at path (j : Json.t) =
  match (path, j) with
  | [], j -> j
  | `F k :: rest, _ -> ( match Json.field k j with Some v -> at rest v | None -> failwith ("no field " ^ k))
  | `N i :: rest, `List l -> at rest (List.nth l i)
  | `N _ :: _, _ -> failwith "not a list"

(* ---- The conformance fixtures (tests/conformance/expected.json). *)

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

(* What a fixture's imports can reach: the files beside it, as the engine is told of them. *)
let beside path =
  let rec under dir = List.concat_map (fun e -> let p = dir ^ "/" ^ e in if Sys.is_directory p then under p else [ p ]) (List.sort compare (Array.to_list (Sys.readdir dir))) in
  let files = under (Filename.dirname path) in
  let of_kind ext content = `Assoc (List.filter_map (fun p -> if Filename.check_suffix p ext then Some (p, `String (content (read p))) else None) files) in
  [ ("modules", of_kind ".y3" Fun.id); ("libraries", of_kind ".wasm" hex) ]

let fixture f =
  let text k = match Json.field k f with Some (`String s) -> Some s | _ -> None in
  let path = Option.get (text "path") in
  test path (fun () ->
      let request = ("source", `String (read path)) :: ("path", `String path) :: beside path in
      let r = ask "runSource" request in
      if text "status" = Some "REJECTED" then begin
        check "it ran" (at [ `F "result" ] r = `Null);
        let code d = if Json.field "severity" d = Some (`String "error") then Json.field "code" d else None in
        let codes = match at [ `F "diagnostics" ] r with `List l -> List.filter_map code l | _ -> [] in
        equal "codes" json_text (at [ `F "codes" ] f) (`List codes)
      end
      else begin
        equal "status" json_text (at [ `F "status" ] f) (at [ `F "result"; `F "outcome"; `F "status" ] r);
        equal "output" json_text (at [ `F "output" ] f) (at [ `F "result"; `F "output" ] r);
        equal "steps" json_text (at [ `F "steps" ] f) (at [ `F "result"; `F "outcome"; `F "steps" ] r);
        Option.iter (fun golden -> check "its trace changed" (at [ `F "trace" ] r = `String (unix (read golden)))) (text "trace");
        Option.iter (fun golden -> check "its IR changed" (at [ `F "ir" ] (ask "compileArtifact" request) = `String (unix (read golden)))) (text "ir")
      end)

(* ---- Open documents. *)

let source = "⟦\n[x는 1이다.]\n[x를 말한다.]\n⟧\n"
let cell v y x = at [ `F "view"; `F "planes"; `N 0; `F "cells"; `N y; `N x; `F "id" ] v
let place x y = `Assoc [ ("plane", `String "z0"); ("x", `Int x); ("y", `Int y) ]

let workspaces () =
  let opened = ask "workspace.open" [ ("source", `String source) ] in
  let workspace = ("workspace", at [ `F "workspace" ] opened) in
  let step op fields = ask ("workspace." ^ op) (workspace :: fields) in
  let act kind fields = step "act" [ ("action", `Assoc (("kind", `String kind) :: fields)) ] in
  let one = cell opened 0 0 and two = cell opened 1 0 in
  let text v = at [ `F "source" ] v in
  let same what a b = equal what json_text a b in

  let moved = act "move" [ ("from", place 0 0); ("to", place 1 1) ] in
  same "a moved cell is the same cell" one (cell moved 1 1);
  same "its neighbour too" two (cell moved 1 0);
  check "refused, not overwritten" (Json.field "refused" (act "move" [ ("from", place 1 1); ("to", place 0 1) ]) <> None);
  let swapped = act "move" [ ("from", place 1 1); ("to", place 0 1); ("swap", `Bool true) ] in
  same "swapped" one (cell swapped 1 0);
  same "with the other" two (cell swapped 1 1);

  ignore (step "undo" []);
  let back = step "undo" [] in
  same "undo is exact" (`String source) (text back);
  same "and keeps who is who" one (cell back 0 0);
  same "nothing more to undo" `Null (step "undo" []);
  same "redo" (text moved) (text (step "redo" []));

  (* Typing: a request carries the host's own text, and acts on that. *)
  let type_ text = step "text" [ ("source", `String text) ] in
  let typed = type_ source in
  let one = cell typed 0 0 and two = cell typed 1 0 in
  same "an edited sentence is the same cell" one (cell (type_ "⟦\n[x는 12이다.]\n[x를 말한다.]\n⟧\n") 0 0);
  same "a sentence put before others does not take their places" two (cell (type_ "⟦\n[x는 12이다.]\n[x에 1을 더한다.]\n[x를 말한다.]\n⟧\n") 2 0);
  let acted = step "act" [ ("source", `String source); ("action", `Assoc [ ("kind", `String "blank"); ("at", place 0 1) ]) ] in
  same "acted on what was sent" (`String "⟦\n[x는 1이다.]\n[ ]\n⟧\n") (text acted);

  let broken = step "check" [ ("source", `String "⟦\n[y를 말한다.]\n⟧\n") ] in
  same "what is wrong" (`String "Y3G007") (at [ `F "diagnostics"; `N 0; `F "code" ] broken);
  check "a text that does not parse is not formatted" (Json.field "refused" (step "format" [ ("source", `String "⟦\n[") ]) <> None);
  same "closed" `Null (step "close" []);
  check "and gone" (match Y3_api.Api.handle (`Assoc [ ("op", `String "workspace.undo"); workspace ]) with `Assoc [ ("error", _) ] -> true | _ -> false)

(* ---- The integer solver, against another method: for each equation, the Hermite form of the
   whole system. *)

module Solver = Y3_temporal.Solver
module Term = Y3_temporal.Term
module IM = Term.IM

let integer_solvable (equations : Term.linear list) =
  let ids = List.sort_uniq compare (List.concat_map (fun (e : Term.linear) -> List.map fst (IM.bindings e.cs)) equations) in
  let n = List.length ids in
  let a = Array.of_list (List.map (fun (e : Term.linear) -> Array.of_list (List.map (fun id -> Option.value (IM.find_opt id e.cs) ~default:Z.zero) ids)) equations) in
  let b = Array.of_list (List.map (fun (e : Term.linear) -> Z.neg e.k) equations) in
  let swap i j = Array.iter (fun row -> let t = row.(i) in row.(i) <- row.(j); row.(j) <- t) a in
  let subtract target source f = Array.iter (fun row -> row.(target) <- Z.sub row.(target) (Z.mul f row.(source))) a in
  let pivots = Array.make (Array.length a) None in
  let next = ref 0 in
  Array.iteri
    (fun i row ->
      let rec reduce () =
        let smallest = ref (-1) in
        for j = !next to n - 1 do
          if (not (Z.equal row.(j) Z.zero)) && (!smallest < 0 || Z.lt (Z.abs row.(j)) (Z.abs row.(!smallest))) then smallest := j
        done;
        if !smallest >= 0 then begin
          swap !next !smallest;
          let reduced = ref true in
          for j = !next + 1 to n - 1 do
            if not (Z.equal row.(j) Z.zero) then begin
              subtract j !next (Z.div row.(j) row.(!next));
              if not (Z.equal row.(j) Z.zero) then reduced := false
            end
          done;
          if !reduced then begin
            pivots.(i) <- Some !next;
            incr next
          end
          else reduce ()
        end
      in
      reduce ())
    a;
  let y = Array.make n Z.zero in
  let ok = ref true in
  Array.iteri
    (fun i row ->
      if !ok then begin
        let limit = match pivots.(i) with Some p -> p | None -> !next in
        let rest = ref b.(i) in
        for j = 0 to limit - 1 do
          rest := Z.sub !rest (Z.mul row.(j) y.(j))
        done;
        match pivots.(i) with
        | None -> if not (Z.equal !rest Z.zero) then ok := false
        | Some p -> if Z.equal (Z.rem !rest row.(p)) Z.zero then y.(p) <- Z.div !rest row.(p) else ok := false
      end)
    a;
  !ok

let solver () =
  Random.init 20261215;
  let some n = Random.int ((2 * n) + 1) - n in
  let counts = Array.make 4 0 in
  for _ = 1 to 6000 do
    let symbols = 1 + Random.int 7 and size = [| 2; 5; 40 |].(Random.int 3) in
    let s = Solver.create () and kept = ref [] in
    for _ = 1 to 1 + Random.int 9 do
      let cs = List.fold_left (fun m id -> match some size with 0 -> m | c -> IM.add id (Z.of_int c) m) IM.empty (List.init (1 + Random.int symbols) (fun _ -> Random.int symbols)) in
      let l : Term.linear = { k = Z.of_int (some (size * 3)); cs } in
      let possible = integer_solvable (List.rev (l :: !kept)) in
      match Solver.add s l with
      | Ok known ->
          check "accepted what has no solution" possible;
          counts.(0) <- counts.(0) + 1;
          kept := l :: !kept;
          (* What it says is known follows: no other value is possible, and that one is. *)
          let at v : Term.linear = { k = Z.neg v; cs = IM.singleton (fst (List.hd known)) Z.one } in
          if known <> [] then begin
            let v = snd (List.hd known) in
            check "a value that is not one" (integer_solvable (List.rev (at v :: !kept)));
            check "a value that is not the only one" (not (integer_solvable (List.rev (at (Z.succ v) :: !kept))))
          end
      | Error reason ->
          check "refused what has a solution" (not possible);
          let i = match reason with Solver.No_solution -> 1 | No_integer_solution -> 2 | No_integer_solution_together -> 3 in
          counts.(i) <- counts.(i) + 1
    done
  done;
  Array.iter (fun n -> check "every verdict was met" (n > 300)) counts

(* ---- Bringing a named plane inline loses nothing else of the ※ section. *)

let inlining () =
  let source = "⟦ :밑: ⟧\n\n※\n\n자료 점 = { x: i64 }\n\n:밑: ⟦\n[p는 점: 1]\n[끝이다.]\n⟧\n" in
  let document = ask "inlinePlane" [ ("source", `String source); ("z", `Int 0) ] in
  match at [ `F "appendix"; `F "declarations" ] document with `List [ _ ] -> () | j -> failwith (Json.to_text j)

(* ---- Giving up, and requests that are not ones. *)

let cancellation () =
  let polled = ref 0 in
  Y3_semantics.Cancel.poll := (fun () -> incr polled; !polled > 1000);
  let endless = "⟦\n[x는 0이다.]\n[여기가 처음이다.]\n[x에 1을 더한다.]\n[끝은 처음이다.]\n⟧\n" in
  let run engine = Y3_api.Api.handle (`Assoc [ ("op", `String "runSource"); ("source", `String endless); ("engine", `String engine); ("maxSteps", `Int 1_000_000_000) ]) in
  Fun.protect
    ~finally:(fun () -> Y3_semantics.Cancel.poll := fun () -> false)
    (fun () -> List.iter (fun engine -> polled := 0; check (engine ^ " goes on") (run engine = `Assoc [ ("cancelled", `Bool true) ])) [ "hir"; "vm" ]);
  (* Foreign code that never returns: (func (export "f") (loop (br 0))). *)
  let spin = "0061736d01000000010401600000030201000503010001070e02066d656d6f7279020001660000" ^ "0a0901070003400c000b0b" in
  let source = "+++\n[foreign]\n\"씨\" = \"spin.wasm\"\n+++\n⟦\n[씨 돌기:]\n[끝이다.]\n⟧\n※\n\n외부 씨 돌기 () = f\n" in
  polled := 0;
  Y3_semantics.Cancel.poll := (fun () -> incr polled; !polled > 1000);
  let foreign = Fun.protect ~finally:(fun () -> Y3_semantics.Cancel.poll := fun () -> false) (fun () -> Y3_api.Api.handle (`Assoc [ ("op", `String "runSource"); ("source", `String source); ("libraries", `Assoc [ ("spin.wasm", `String spin) ]) ])) in
  equal "foreign code too" json_text (`Assoc [ ("cancelled", `Bool true) ]) foreign;
  check "and the next request is answered" (at [ `F "result"; `F "outcome"; `F "status" ] (ask "runSource" [ ("source", `String "⟦\n[끝이다.]\n⟧\n") ]) = `String "HALT")

let faults () =
  let error s = String.starts_with ~prefix:{|{"error":|} (Y3_api.Api.handle_string s) in
  List.iter (fun s -> check s (error s)) [ ""; "nonsense"; "[]"; "{}"; {|{"op":"nothing"}|}; {|{"op":"view"}|}; {|{"op":"view","source":3}|} ];
  let nested = "⟦\n[x는 " ^ String.make 100_000 '(' ^ "1" ^ String.make 100_000 ')' ^ "이다.]\n⟧\n" in
  check "an answer to anything" (String.length (Y3_api.Api.handle_string (Yojson.Safe.to_string (`Assoc [ ("op", `String "view"); ("source", `String nested) ]))) > 0)

let json () =
  let read s = match Json.read s with _ -> true | exception Json.Malformed -> false in
  List.iter (fun s -> check ("refused " ^ s) (read s)) [ "0"; "-1.5e+3"; {| {"a" : [1, true, null, "\u00e9\n"]} |}; "[]"; "{}"; "\"가\"" ];
  List.iter (fun s -> check ("read " ^ s) (not (read s))) [ ""; "01"; "+1"; "1."; ".5"; "NaN"; "[1,]"; "{a:1}"; "/**/1"; "1 // x"; "'a'"; "\"\t\""; "\"\\x41\""; "\"\\u12\""; "[1] 2"; "{\"a\":1,}"; "\"" ]

(* ---- Foreign libraries come from inside the project, and only from there. *)

let libraries () =
  let folder = Filename.temp_dir "y3-libraries" "" in
  let ( / ) = Filename.concat in
  List.iter (fun d -> Sys.mkdir (folder / d) 0o755) [ "outside"; "project"; "project" / "libs" ];
  write (folder / "outside" / "evil.wasm") "evil";
  write (folder / "project" / "libs" / "good.wasm") "good";
  let load = Y3_toolchain.Native_host.library_loader (folder / "project") in
  let refused path = check ("loaded " ^ path) (load path = None) in
  check "its own" (load "libs/good.wasm" = Some "good");
  List.iter refused [ "../outside/evil.wasm"; "libs/../../outside/evil.wasm"; folder / "outside" / "evil.wasm"; "libs"; "libs/none.wasm"; "" ];
  (* Windows lets only some users make a link: what cannot be made cannot be checked. *)
  match
    Unix.symlink (folder / "outside" / "evil.wasm") (folder / "project" / "libs" / "link.wasm");
    Unix.symlink (folder / "project" / "libs" / "good.wasm") (folder / "project" / "inside.wasm")
  with
  | () -> refused "libs/link.wasm"; check "a link that stays inside" (load "inside.wasm" = Some "good")
  | exception Unix.Unix_error _ -> ()

(* ---- Packages: a git import is refused until it is locked, and keeps its pin after. *)

let packages () =
  let folder = Filename.temp_dir "y3-test" "" in
  let dir name = let d = Filename.concat folder name in Sys.mkdir d 0o755; d in
  let upstream = dir "upstream" and app = dir "app" and later = dir "later" in
  let git args = check ("git " ^ List.hd args) (Sys.command (Filename.quote_command "git" ~stdout:Filename.null ~stderr:Filename.null ([ "-C"; upstream; "-c"; "user.email=t@t"; "-c"; "user.name=t"; "-c"; "commit.gpgsign=false" ] @ args)) = 0) in
  let library body = write (Filename.concat upstream "lib.y3") ("+++\nname = \"원격\"\n+++\n\n※\n\n:둘배: (x: i64) → i64 ⟦\n" ^ body ^ "\n⟧\n") in
  git [ "init"; "-q"; "-b"; "main" ];
  library "[x에 x를 더한다.]\n[x를 돌려준다.]";
  git [ "add"; "." ];
  git [ "commit"; "-qm"; "v1" ];
  let url = "file:///" ^ String.concat "/" (List.filter (( <> ) "") (String.split_on_char '/' (String.map (fun c -> if c = '\\' then '/' else c) upstream))) in
  let source = "+++\n[imports]\n\"원\" = { git = \"" ^ url ^ "\", ref = \"main\", path = \"lib.y3\" }\n+++\n\n⟦\n[y는 원 둘배: 21]\n[y를 말한다.]\n[끝이다.]\n⟧\n" in
  let output (p : Packages.t) =
    let loaded = Y3_container.Document.load source in
    let options = { Y3_semantics.Program.no_options with resolve = Some p.resolve } in
    match Y3_semantics.Program.compile_program ~options (Option.get loaded.ast) (Option.get loaded.space) with
    | Some q, _ -> (Y3_runtime.Interpreter.run q (Option.get loaded.manifest)).output
    | None, d -> failwith (String.concat "; " (List.map (fun (d : Y3_syntax.Diagnostic.t) -> d.message) d))
  in
  let show = String.concat "," in
  let resolver root mode = Packages.resolver ~root mode in
  check "unlocked, and taken" (match output (resolver app `Locked) with _ -> false | exception Packages.Error _ -> true);
  let update = resolver app `Update in
  equal "first version" show [ "42" ] (output update);
  Packages.write_lock app (update.lock ());
  check "a whole revision" (match Packages.read_lock app with [ e ] -> String.length e.rev = 40 | _ -> false);
  library "[x를 돌려준다.]";
  git [ "commit"; "-qam"; "v2" ];
  equal "the pin holds" show [ "42" ] (output (resolver app `Locked));
  equal "a new lock moves" show [ "21" ] (output (resolver later `Update));
  let entry git rev : Packages.entry = { git; ref_ = "main"; rev = String.make 40 rev } in
  Packages.write_lock later [ entry "b" '2'; entry "a" '1' ];
  let once = read (Filename.concat later "y3.lock") in
  Packages.write_lock later (List.rev (Packages.read_lock later));
  check "one text for one lock" (read (Filename.concat later "y3.lock") = once);
  write (Filename.concat later "y3.lock") "{ version: 1 }";
  check "a damaged lock is refused" (match Packages.read_lock later with _ -> false | exception Packages.Error _ -> true)

let () =
  (match Json.read (read "tests/conformance/expected.json") |> Json.field "fixtures" with Some (`List l) -> List.iter fixture l | _ -> failwith "expected.json");
  List.iter (fun (name, f) -> test name f) [ ("open documents", workspaces); ("the integer solver", solver); ("inlining", inlining); ("cancellation", cancellation); ("faults", faults); ("JSON", json); ("libraries", libraries); ("packages", packages) ];
  Printf.printf "conformance and behaviour: %s\n" (if !failed = 0 then "as expected" else Printf.sprintf "%d failed" !failed);
  if !failed > 0 then exit 1
