(* The real outside world for `y3 run`: stdout as the program writes it, stdin read as the user
   types (a line at a time), the file system, and the system's clocks. *)

open Y3_semantics

(* Unicode on a Windows console (console_stubs.c); elsewhere these do nothing. *)
external use_unicode_console : unit -> unit = "y3_use_unicode_console"
external read_console : unit -> string option = "y3_read_console"
external monotonic_nanos : unit -> int64 = "y3_monotonic_nanos"

(* A system error as a Y3 FsError. The text keeps the form Y3 programs have always seen:
   "ENOENT: no such file or directory, open 'x'". *)
let fs_error operation path code : Host.fs_error =
  let kind, name, text =
    match (code : Unix.error) with
    | ENOENT -> ("NotFound", "ENOENT", "no such file or directory")
    | EACCES -> ("PermissionDenied", "EACCES", "permission denied")
    | EPERM -> ("PermissionDenied", "EPERM", "operation not permitted")
    | EEXIST -> ("AlreadyExists", "EEXIST", "file already exists")
    | EISDIR -> ("IsDirectory", "EISDIR", "illegal operation on a directory")
    | ENOTDIR -> ("Other", "ENOTDIR", "not a directory")
    | ENOSPC -> ("Other", "ENOSPC", "no space left on device")
    | code -> ("Other", "EIO", Unix.error_message code)
  in
  { kind; message = Printf.sprintf "%s: %s, %s '%s'" name text operation path }

let attempt operation path f = try Ok (f ()) with Unix.Unix_error (code, _, _) -> Error (fs_error operation path code)

(* Opening a directory as a file fails differently on every system: ask first. *)
let refuse_directory path = if Sys.file_exists path && Sys.is_directory path then raise (Unix.Unix_error (EISDIR, "open", path))

let write_with flags path bytes =
  attempt "open" path (fun () ->
      refuse_directory path;
      let fd = Unix.openfile path flags 0o666 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> ignore (Unix.write_substring fd bytes 0 (String.length bytes))))

let read_file path =
  attempt "open" path (fun () ->
      refuse_directory path;
      let channel = Unix.in_channel_of_descr (Unix.openfile path [ O_RDONLY; O_SHARE_DELETE; O_CLOEXEC ] 0) in
      set_binary_mode_in channel true;
      Fun.protect ~finally:(fun () -> close_in channel) (fun () -> In_channel.input_all channel))

(* Foreign libraries, read only from inside the project directory: a [foreign] path is
   relative, has no '..', and must not leave the directory through a symbolic link either. *)
let library_loader root path =
  if not (Y3_space.Manifest.is_project_path path) then None
  else
    try
      let base = Unix.realpath root in
      let real = Unix.realpath (Filename.concat base path) in
      if String.starts_with ~prefix:(base ^ Filename.dir_sep) real && Files.is_file real then Some (Files.read real) else None
    with Unix.Unix_error _ | Sys_error _ -> None

(* Splits bytes before a character that has not arrived whole. *)
let whole_characters bytes =
  let n = String.length bytes in
  let expected c = if c >= '\xf0' then 4 else if c >= '\xe0' then 3 else if c >= '\xc0' then 2 else 1 in
  let rec cut k = if k > 3 || k > n then n else if bytes.[n - k] >= '\xc0' then if expected bytes.[n - k] > k then n - k else n else if bytes.[n - k] >= '\x80' then cut (k + 1) else n in
  let at = cut 1 in
  (String.sub bytes 0 at, String.sub bytes at (n - at))

let create ?stdin ?write ?(root = ".") () : Host.t =
  let given = ref stdin in
  let chunk = Bytes.create 4096 and partial = ref "" in
  let pull () =
    match stdin with
    | Some _ -> let text = !given in given := None; if text = Some "" then None else text
    | None when Sys.win32 && Unix.isatty Unix.stdin -> read_console ()
    | None -> (
        match Unix.read Unix.stdin chunk 0 (Bytes.length chunk) with
        | 0 | (exception Unix.Unix_error (EPIPE, _, _)) -> None
        | n ->
            let text, rest = whole_characters (!partial ^ Bytes.sub_string chunk 0 n) in
            partial := rest;
            Some text)
  in
  let read_line, read_token = Host.input_reader pull in
  { denied = []; write = Option.value write ~default:(fun text -> print_string text; flush stdout); read_line; read_token; read_file;
    write_file = write_with [ O_WRONLY; O_CREAT; O_TRUNC; O_CLOEXEC ];
    append_file = (fun path bytes -> if not (Sys.file_exists path) then Error { kind = "NotFound"; message = "no such file: " ^ path } else write_with [ O_WRONLY; O_APPEND; O_CLOEXEC ] path bytes);
    stat = (fun path -> attempt "stat" path (fun () -> let s = Unix.LargeFile.stat path in (Z.of_int64 s.st_size, s.st_kind = S_DIR)));
    now_millis = (fun () -> Z.of_float (Float.floor (Unix.gettimeofday () *. 1000.))); monotonic_nanos = (fun () -> Z.of_int64 (monotonic_nanos ())); load_library = Some (library_loader root) }
