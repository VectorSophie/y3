(* The outside world, as the runtime sees it. Every effect goes through a host: the runtime
   never touches stdout, stdin, files or clocks itself, so tests use an in-memory host and
   the browser build has no filesystem. *)

type fs_error = { kind : string  (** NotFound, PermissionDenied, AlreadyExists, IsDirectory, Other *); message : string }
type capability = Stdin | Filesystem | Clock | Ffi

let capability_name = function Stdin -> "stdin" | Filesystem -> "filesystem" | Clock -> "clock" | Ffi -> "ffi"
let capabilities = [ Stdin; Filesystem; Clock; Ffi ]

type t = {
  denied : capability list;
  write : string -> unit;  (** committed; never taken back *)
  read_line : unit -> string option;  (** without its line break; [None] at the end *)
  read_token : unit -> string option;  (** the next whitespace-separated token *)
  read_file : string -> (string, fs_error) result;  (** bytes *)
  write_file : string -> string -> (unit, fs_error) result;
  append_file : string -> string -> (unit, fs_error) result;
  stat : string -> (Z.t * bool, fs_error) result;  (** size, directory *)
  now_millis : unit -> Z.t;  (** since the Unix epoch *)
  monotonic_nanos : unit -> Z.t;
  load_library : (string -> string option) option;  (** a foreign library's bytes by path *)
}

let provides host c = not (List.mem c host.denied)

(* Reads lines and tokens from text that arrives in chunks; [pull] gives the next chunk, or
   [None] at the end. *)
let input_reader pull =
  let buffer = ref "" and ended = ref false in
  let fill until = while (not !ended) && not (until ()) do match pull () with None -> ended := true | Some c -> buffer := !buffer ^ c done in
  let space c = Y3_text.Unicode.is_space c in
  let read_line () =
    fill (fun () -> String.contains !buffer '\n');
    if !buffer = "" && !ended then None
    else
      let line, rest = match String.index_opt !buffer '\n' with Some i -> (String.sub !buffer 0 i, String.sub !buffer (i + 1) (String.length !buffer - i - 1)) | None -> (!buffer, "") in
      buffer := rest;
      Some (if String.ends_with ~suffix:"\r" line then String.sub line 0 (String.length line - 1) else line)
  in
  (* /\S\s/: a token that has ended *)
  let token_ended () =
    let a = Y3_text.Unicode.decode !buffer in
    let rec go i = i + 1 < Array.length a && ((not (space a.(i)) && space a.(i + 1)) || go (i + 1)) in
    go 0
  in
  let rec read_token () =
    fill token_ended;
    let a = Y3_text.Unicode.decode !buffer in
    let n = Array.length a in
    let i = ref 0 in
    while !i < n && space a.(!i) do incr i done;
    let j = ref !i in
    while !j < n && not (space a.(!j)) do incr j done;
    if !j > !i then (buffer := Y3_text.Unicode.encode a !j n; Some (Y3_text.Unicode.encode a !i !j)) else if !ended then None else read_token ()
  in
  (read_line, read_token)

(* A host with no outside world: stdin from a string, files in a table, a fixed clock. *)
type memory = { host : t; stdout : Buffer.t; files : (string, string) Hashtbl.t }

let memory ?(stdin = "") ?(files = []) ?(now = Z.zero) ?(deny = []) ?(libraries = []) () =
  let pending = ref (Some stdin) in
  let read_line, read_token = input_reader (fun () -> let c = !pending in pending := None; c) in
  let table = Hashtbl.create 8 in
  List.iter (fun (p, text) -> Hashtbl.replace table p text) files;
  let stdout = Buffer.create 256 in
  let ticks = ref Z.zero in
  let missing p = Error { kind = "NotFound"; message = "no such file: " ^ p } in
  let host =
    { denied = deny;
      write = Buffer.add_string stdout;
      read_line;
      read_token;
      read_file = (fun p -> match Hashtbl.find_opt table p with Some b -> Ok b | None -> missing p);
      write_file = (fun p b -> Hashtbl.replace table p b; Ok ());
      append_file = (fun p b -> match Hashtbl.find_opt table p with Some old -> Hashtbl.replace table p (old ^ b); Ok () | None -> missing p);
      stat = (fun p -> match Hashtbl.find_opt table p with Some b -> Ok (Z.of_int (String.length b), false) | None -> missing p);
      now_millis = (fun () -> now);
      monotonic_nanos = (fun () -> ticks := Z.add !ticks (Z.of_int 1000); !ticks);
      load_library = Some (fun p -> List.assoc_opt p libraries) }
  in
  { host; stdout; files = table }
