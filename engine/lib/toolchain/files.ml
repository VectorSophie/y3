(* Files and paths, as the toolchain needs them. Paths keep the separator of the system they
   run on, because diagnostics show them. *)

let read path = In_channel.with_open_bin path In_channel.input_all
let write path text = Out_channel.with_open_bin path (fun c -> Out_channel.output_string c text)
let is_file path = Sys.file_exists path && not (Sys.is_directory path)
let separator = Filename.dir_sep.[0]
let is_separator c = c = '/' || c = separator

(* A path in parts: its root ("", "/", "C:\\") and the names after it, without "." or
   resolvable "..". *)
let split path =
  let n = String.length path in
  let root =
    if Sys.win32 && n >= 2 && path.[1] = ':' then String.sub path 0 2 ^ Filename.dir_sep
    else if n > 0 && is_separator path.[0] then if Sys.win32 && n > 1 && is_separator path.[1] then "\\\\" else Filename.dir_sep
    else ""
  in
  let rest = String.sub path (min n (String.length root)) (n - min n (String.length root)) in
  let names = String.split_on_char '/' (String.map (fun c -> if is_separator c then '/' else c) rest) in
  let step out = function
    | "" | "." -> out
    | ".." -> ( match out with ".." :: _ -> ".." :: out | _ :: up -> up | [] -> if root = "" then [ ".." ] else [])
    | name -> name :: out
  in
  (root, List.rev (List.fold_left step [] names))

(* A path tidied: one kind of separator, no "." or resolvable "..". *)
let clean path = let root, names = split path in match root ^ String.concat Filename.dir_sep names with "" -> "." | p -> p

let absolute path = let path = if fst (split path) = "" then Filename.concat (Sys.getcwd ()) path else path in clean path

(* A path from the working directory, as Node's path.relative gives it. *)
let relative path =
  let root, names = split (absolute path) and here, base = split (Sys.getcwd ()) in
  let same a b = if Sys.win32 then String.lowercase_ascii a = String.lowercase_ascii b else a = b in
  if not (same root here) then absolute path
  else
    let rec go names base = match (names, base) with n :: ns, b :: bs when same n b -> go ns bs | _ -> List.map (fun _ -> "..") base @ names in
    String.concat Filename.dir_sep (go names base)

let rec make_directory path = if not (Sys.file_exists path) then begin make_directory (Filename.dirname path); Sys.mkdir path 0o755 end

(* A file's name without its .y3 extension. *)
let stem path = let name = Filename.basename path in if Filename.check_suffix name ".y3" then Filename.chop_suffix name ".y3" else name
let entries dir = List.sort Y3_text.Unicode.compare_utf16 (Array.to_list (Sys.readdir dir))

(* Every .y3 file under a directory, skipping caches and dependencies. *)
let rec sources path =
  if not (Sys.is_directory path) then [ path ]
  else
    List.concat_map
      (fun name ->
        let full = Filename.concat path name in
        if name.[0] = '.' || name = "node_modules" || name = "_build" then [] else if Sys.is_directory full then sources full else if Filename.check_suffix name ".y3" then [ full ] else [])
      (entries path)

(* Every file under a directory, by its path from there with '/' between names. *)
let tree root =
  let rec walk dir prefix =
    List.concat_map
      (fun name -> let full = Filename.concat dir name in if Sys.is_directory full then walk full (prefix ^ name ^ "/") else [ (prefix ^ name, read full) ])
      (Array.to_list (Sys.readdir dir))
  in
  walk root ""
