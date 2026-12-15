(* Module resolution for the toolchain (docs/toolchain.md). The language only sees a resolver;
   where modules come from is decided here:

     "lib/geometry.y3"                         a local path, relative to the importing file
     { git = "url", ref = "main", path = … }   a file in a git repository, at the revision
                                               y3.lock pins for that url and ref

   A build never follows a moving branch: a git import without a lock entry is an error, and
   only `y3 lock` resolves refs to revisions and writes the lock. There is no registry. *)

open Y3_semantics
module J = Y3_json.Json
module U = Y3_text.Unicode

let lockfile = "y3.lock"

type entry = { git : string; ref_ : string; rev : string }

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

let read_lock dir =
  let file = Filename.concat dir lockfile in
  if not (Sys.file_exists file) then []
  else
    let bad () = error "%s is not a version 1 lock file" file in
    let j = try Yojson.Safe.from_string (Files.read file) with Yojson.Json_error _ | Failure _ -> bad () in
    let entry j = match (J.field "git" j, J.field "ref" j, J.field "rev" j) with Some (`String git), Some (`String ref_), Some (`String rev) -> { git; ref_; rev } | _ -> bad () in
    match (J.field "version" j, J.field "packages" j) with Some (`Int 1), Some (`List l) -> List.map entry l | _ -> bad ()

(* Deterministic: entries sorted, one per line, so the lock diffs cleanly. *)
let write_lock dir entries =
  let sorted = List.stable_sort (fun a b -> U.compare_utf16 (a.git ^ a.ref_) (b.git ^ b.ref_)) entries in
  let line e = "\n    " ^ J.to_text (J.obj [ ("git", J.str e.git); ("ref", J.str e.ref_); ("rev", J.str e.rev) ]) in
  Files.write (Filename.concat dir lockfile) (Printf.sprintf "{\n  \"version\": 1,\n  \"packages\": [%s%s]\n}\n" (String.concat "," (List.map line sorted)) (if sorted = [] then "" else "\n  "))

(* Runs git, without a shell; its output, or None when it fails. [explain]: git says why on
   stderr. *)
let git ?dir ?(explain = false) args =
  let argv = Array.of_list (("git" :: (match dir with Some d -> [ "-C"; d ] | None -> [])) @ args) in
  let null = Unix.openfile (if Sys.win32 then "NUL" else "/dev/null") [ O_RDWR; O_CLOEXEC ] 0 in
  let out, sink = Unix.pipe ~cloexec:true () in
  let pid = try Unix.create_process "git" argv null sink (if explain then Unix.stderr else null) with Unix.Unix_error _ -> error "git is needed to fetch a package, and it is not installed" in
  Unix.close sink;
  Unix.close null;
  let channel = Unix.in_channel_of_descr out in
  set_binary_mode_in channel true;
  let output = In_channel.input_all channel in
  close_in channel;
  match Unix.waitpid [] pid with _, WEXITED 0 -> Some output | _ -> None

let must what = function Some output -> output | None -> error "%s" what

(* A bare clone of a repository, shared by every build that uses it. *)
let cached url cache =
  let dir = Filename.concat cache (String.sub (Y3_binary.Sha256.hex url) 0 16) in
  if not (Sys.file_exists dir) then begin
    Files.make_directory cache;
    ignore (must (Printf.sprintf "%s cannot be cloned" url) (git ~explain:true [ "clone"; "--quiet"; "--bare"; "--"; url; dir ]))
  end;
  dir

let fetch url dir = ignore (must (Printf.sprintf "%s cannot be fetched" url) (git ~dir ~explain:true [ "fetch"; "--quiet"; "origin"; "+refs/heads/*:refs/heads/*"; "+refs/tags/*:refs/tags/*" ]))

(* Text after a prefix, split at the last place a separator allows. *)
let split_last sep s =
  let n = String.length sep in
  let rec go i = if i < 0 then None else if String.sub s i n = sep then Some (String.sub s 0 i, String.sub s (i + n) (String.length s - i - n)) else go (i - 1) in
  go (String.length s - n)

let split_first sep s = Option.map (fun i -> (String.sub s 0 i, String.sub s (i + String.length sep) (String.length s - i - String.length sep))) (U.index_of ~sub:sep s)
let percent_decode s =
  let b = Buffer.create (String.length s) in
  let rec go i =
    if i < String.length s then
      match if s.[i] = '%' && i + 2 < String.length s + 0 then int_of_string_opt ("0x" ^ String.sub s (i + 1) 2) else None with
      | Some c -> Buffer.add_char b (Char.chr c); go (i + 3)
      | None -> Buffer.add_char b s.[i]; go (i + 1)
  in
  go 0;
  Buffer.contents b

(* "git+<url>?ref=<ref>#<path>", as the manifest reader writes a git import. *)
let git_import spec =
  if not (String.starts_with ~prefix:"git+" spec) then None
  else Option.bind (split_last "?ref=" (U.chop_prefix ~prefix:"git+" spec)) (fun (url, rest) -> Option.map (fun (ref_, path) -> (url, percent_decode ref_, path)) (split_first "#" rest))

(* Inside a fetched repository: "git+<url>@<rev>#<path>", the module's canonical name. *)
let git_module name =
  if not (String.starts_with ~prefix:"git+" name) then None
  else
    Option.bind (split_first "#" (U.chop_prefix ~prefix:"git+" name)) (fun (source, path) ->
        match split_last "@" source with Some (url, rev) when String.length rev = 40 -> Some (url, rev, path) | _ -> None)

let posix_normalize path =
  let step out = function "" | "." -> out | ".." -> ( match out with ".." :: _ | [] -> ".." :: out | _ :: up -> up) | p -> p :: out in
  String.concat "/" (List.rev (List.fold_left step [] (String.split_on_char '/' path)))

type t = { resolve : string -> string option -> Program.resolved option; lock : unit -> entry list }

(* Resolves imports from [root]. In [`Locked] mode a git import must already be in the lock;
   in [`Update] mode (`y3 lock`) its ref is resolved now and recorded. *)
let resolver ?cache ~root mode =
  let entries = ref (read_lock root) in
  let cache = Option.value cache ~default:(Filename.concat (Filename.concat root ".y3") "cache") in
  let from_git url rev path =
    let dir = cached url cache in
    let has () = git ~dir [ "cat-file"; "-e"; rev ^ "^{commit}" ] <> None in
    if not (has ()) then fetch url dir;
    if not (has ()) then error "%s has no revision %s" url rev;
    Option.map (fun source -> { Program.path = Printf.sprintf "git+%s@%s#%s" url rev path; source; ast = None }) (git ~dir [ "show"; rev ^ ":" ^ path ])
  in
  let pin url ref_ =
    match List.find_opt (fun e -> e.git = url && e.ref_ = ref_) !entries with
    | Some e -> e.rev
    | None ->
        if mode = `Locked then error "%s (%s) is not in %s: run 'y3 lock' to pin it" url ref_ lockfile;
        if String.starts_with ~prefix:"-" ref_ then error "'%s' is not a git ref" ref_;
        let dir = cached url cache in
        fetch url dir;
        let rev = U.trim (must (Printf.sprintf "%s has no ref '%s'" url ref_) (git ~dir ~explain:true [ "rev-parse"; ref_ ^ "^{commit}" ])) in
        entries := !entries @ [ { git = url; ref_; rev } ];
        rev
  in
  let resolve spec from =
    match (git_import spec, Option.bind from git_module) with
    | Some (url, ref_, path), _ -> from_git url (pin url ref_) (posix_normalize path)
    (* A relative import inside a git module stays in that repository, at that revision. *)
    | None, Some (url, rev, file) -> let dir = match String.rindex_opt file '/' with Some i -> String.sub file 0 (i + 1) | None -> "" in from_git url rev (posix_normalize (dir ^ spec))
    | None, None ->
        let full = Filename.concat (match from with None -> root | Some f -> Filename.dirname f) spec in
        if Files.is_file full then Some { path = Files.relative full; source = Files.read full; ast = None } else None
  in
  { resolve; lock = (fun () -> !entries) }
