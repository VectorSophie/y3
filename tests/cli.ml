(* The command line: commands.jsonl, in order, in a folder with the examples, the fixtures
   and the files of tests/cli. What each wrote, how it ended and what it left in the folder
   are held to digests, frozen when both implementations did the same. Y3_BLESS=1 writes
   them anew after a change that is meant. *)

module Json = Y3_json.Json

let y3 = Unix.realpath Sys.argv.(1)
let commands = Sys.argv.(2)
let bless = Sys.getenv_opt "Y3_BLESS" <> None
let read path = In_channel.with_open_bin path In_channel.input_all
let write path text = Out_channel.with_open_bin path (fun c -> Out_channel.output_string c text)
let digest s = String.sub (Digest.to_hex (Digest.string s)) 0 12

let rec files dir = List.concat_map (fun e -> let p = Filename.concat dir e in if Sys.is_directory p then files p else [ p ]) (List.sort compare (Array.to_list (Sys.readdir dir)))

let rec copy from into =
  if Sys.is_directory from then begin
    if not (Sys.file_exists into) then Sys.mkdir into 0o755;
    Array.iter (fun e -> copy (Filename.concat from e) (Filename.concat into e)) (Sys.readdir from)
  end
  else write into (read from)

(* A file error's own words, and a path's slashes, are the system's. *)
let portable text = String.map (fun c -> if c = '\\' then '/' else c) text

let run args stdin =
  let temp = Filename.temp_file "y3" in
  let i = temp ".in" and o = temp ".out" and e = temp ".err" in
  write i stdin;
  let open_ p flags = Unix.openfile p flags 0o600 in
  let fds = [ open_ i [ O_RDONLY ]; open_ o [ O_WRONLY; O_TRUNC ]; open_ e [ O_WRONLY; O_TRUNC ] ] in
  let pid = match fds with [ i; o; e ] -> Unix.create_process y3 (Array.of_list ("y3" :: args)) i o e | _ -> assert false in
  List.iter Unix.close fds;
  let status = match snd (Unix.waitpid [] pid) with WEXITED n -> n | WSIGNALED n | WSTOPPED n -> 1000 + n in
  let out = read o and err = read e in
  List.iter Sys.remove [ i; o; e ];
  (status, out, err)

let () =
  (* cmdliner colours its messages where TERM is set, even in a file. *)
  Unix.putenv "NO_COLOR" "1";
  let lines = List.filter (( <> ) "") (String.split_on_char '\n' (read commands)) in
  let folder = Filename.temp_dir "y3-cli" "" in
  List.iter (fun (from, into) -> copy from (Filename.concat folder into)) [ ("examples", "examples"); ("tests/conformance", "conformance"); ("tests/cli", ".") ];
  let home = Unix.realpath commands in
  Sys.chdir folder;
  let contents () = List.map (fun p -> (portable p, Digest.file p)) (files ".") in
  let wrong = ref 0 and before = ref (contents ()) in
  let once line =
    let j = Json.read line in
    let args = match Json.field "args" j with Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l | _ -> failwith line in
    let stdin = match Json.field "stdin" j with Some (`String s) -> s | _ -> "" in
    let status, out, err = run args stdin in
    let after = contents () in
    let left = List.filter_map (fun (p, d) -> if List.assoc_opt p !before = Some d then None else Some (p, `String (digest (read p)))) after in
    before := after;
    let asked = List.filter (fun (k, _) -> k = "args" || k = "stdin") (match j with `Assoc l -> l | _ -> []) in
    let did = [ ("status", `Int status); ("out", `String (digest (portable out))); ("err", `String (digest (portable err))) ] @ if left = [] then [] else [ ("files", `Assoc left) ] in
    let now = Json.to_text (`Assoc (asked @ did)) in
    if now <> line then begin
      incr wrong;
      if !wrong <= 5 && not bless then Printf.printf "differs: y3 %s\n  was  %s\n  now  %s\n  %s%s\n" (String.concat " " args) line now (String.sub out 0 (min 400 (String.length out))) (String.sub err 0 (min 400 (String.length err)))
    end;
    now
  in
  let now = List.map once lines in
  if bless then write home (String.concat "\n" now ^ "\n");
  Printf.printf "%d commands, %d %s\n" (List.length lines) !wrong (if bless then "changed" else "differ");
  if !wrong > 0 && not bless then exit 1
