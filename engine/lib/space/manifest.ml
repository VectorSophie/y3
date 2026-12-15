(* The interpreted manifest (the document's +++ front matter): the name, the start pose,
   the step limit, imports, foreign libraries and the test expectation. *)

open Y3_syntax
module T = Otoml
module O = Orientation

type pose = { position : int * int * int  (** x, y, z *); orientation : O.t }
type test = { output : string list option; status : string; stdin : string }

type t = {
  name : string option;
  start : pose;
  max_steps : int;
  imports : (string * string) list;
      (** [imports] alias = "path.y3", by the namespace a module calls them; paths live here
          so that sentences never contain one *)
  foreign : (string * string) list;  (** [foreign] alias = "libs/math.wasm" (docs/spec/ffi.md) *)
  test : test option;  (** what `y3 test` expects; [None] when it is not a test *)
}

let default_max_steps = 10_000
let default = { name = None; start = { position = (0, 0, 0); orientation = O.default }; max_steps = default_max_steps; imports = []; foreign = []; test = None }
let invalid_toml = "Y3M001"
let invalid_value = "Y3M002"
let unknown_key = "Y3M003"
let start_in_void = "Y3M004"
let whole_file : Ast.span = { start = { line = 1; column = 1 }; end_ = { line = 1; column = 1 } }

(* A relative path that stays inside the project: not absolute, no drive letter, no "..". *)
let is_project_path p =
  p <> ""
  && (not (p.[0] = '/' || p.[0] = '\\' || (String.length p > 1 && p.[1] = ':' && Char.lowercase_ascii p.[0] >= 'a' && Char.lowercase_ascii p.[0] <= 'z')))
  && (not (List.mem ".." (String.split_on_char '/' p |> List.concat_map (String.split_on_char '\\'))))
  && not (String.contains p '\000')

(* A git import as the string the package resolver reads: "git+<url>?ref=<ref>#<path>". *)
let git_import url ref_ path =
  let encode s =
    String.concat ""
      (List.map
         (fun c ->
           match c with
           | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '!' | '~' | '*' | '\'' | '(' | ')' -> String.make 1 c
           | c -> Printf.sprintf "%%%02X" (Char.code c))
         (List.init (String.length s) (String.get s)))
  in
  Printf.sprintf "git+%s?ref=%s#%s" url (encode ref_) path

(* TOML values as the manifest reads them: JavaScript numbers (so 5.0 is an integer), and
   tables with their keys in JavaScript's property order (integer keys first). *)
let js_keys pairs =
  let index k = String.length k > 0 && String.for_all (fun c -> c >= '0' && c <= '9') k && (k = "0" || k.[0] <> '0') && String.length k < 10 in
  let ints = List.filter (fun (k, _) -> index k) pairs |> List.sort (fun (a, _) (b, _) -> compare (int_of_string a) (int_of_string b)) in
  ints @ List.filter (fun (k, _) -> not (index k)) pairs

let table = function T.TomlTable l | T.TomlInlineTable l -> Some (js_keys l) | _ -> None
let integer = function T.TomlInteger i -> Some i | T.TomlFloat f when Float.is_integer f && Float.abs f < 4.6e18 -> Some (int_of_float f) | _ -> None
let string = function T.TomlString s -> Some s | _ -> None

let parse_toml raw = Toml.parse_result raw

let interpret ?(span = whole_file) (raw : string option) : t option * Diagnostic.t list =
  match raw with
  | None -> (Some default, [])
  | Some raw -> (
      match parse_toml raw with
      | Error m -> (None, [ Diagnostic.error invalid_toml ("manifest is not valid TOML: " ^ m) span ])
      | Ok toml ->
          let diagnostics = ref [] in
          let error m = diagnostics := Diagnostic.error invalid_value m span :: !diagnostics in
          let unknown k = diagnostics := { (Diagnostic.error unknown_key (Printf.sprintf "unknown manifest key '%s'" k) span) with severity = Warning } :: !diagnostics in
          let top = Option.value (table toml) ~default:[] in
          let get k = List.assoc_opt k top in
          List.iter (fun (k, _) -> if not (List.mem k [ "name"; "y3"; "start"; "limits"; "experimental"; "imports"; "foreign"; "test" ]) then unknown k) top;
          let name =
            let raw_name = match get "name" with Some n -> Some n | None -> Option.bind (Option.bind (get "y3") table) (List.assoc_opt "name") in
            match raw_name with None -> None | Some (T.TomlString s) -> Some s | Some _ -> error "name must be a string"; None
          in
          let position = ref default.start.position and forward = ref O.default.forward and up = ref O.default.up in
          (match get "start" with
          | None -> ()
          | Some start -> (
              match table start with
              | None -> error "[start] must be a table"
              | Some start ->
                  List.iter (fun (k, _) -> if not (List.mem k [ "plane"; "cell"; "facing"; "up" ]) then unknown ("start." ^ k)) start;
                  let plane = match List.assoc_opt "plane" start with None -> Some 0 | Some v -> Option.bind (integer v) (fun p -> if p >= 0 then Some p else None) in
                  if plane = None then error "start.plane must be a non-negative integer (the layer's z)";
                  let cell =
                    match List.assoc_opt "cell" start with
                    | None -> Some (0, 0)
                    | Some (T.TomlArray [ x; y ]) -> (match (integer x, integer y) with Some x, Some y when x >= 0 && y >= 0 -> Some (x, y) | _ -> None)
                    | Some _ -> None
                  in
                  if cell = None then error "start.cell must be [x, y] with non-negative integers";
                  (match (plane, cell) with Some z, Some (x, y) -> position := (x, y, z) | _ -> ());
                  List.iter
                    (fun (key, assign) ->
                      match List.assoc_opt key start with
                      | None -> ()
                      | Some v -> (
                          match Option.bind (string v) O.of_korean with
                          | Some d -> assign d
                          | None -> error (Printf.sprintf "start.%s must be one of %s" key (String.concat ", " (List.map (fun d -> "\"" ^ O.korean d ^ "\"") O.directions)))))
                    [ ("facing", fun d -> forward := d); ("up", fun d -> up := d) ];
                  if not (O.is_valid { forward = !forward; up = !up }) then
                    error (Printf.sprintf "start.facing \"%s\" and start.up \"%s\" must be perpendicular" (O.korean !forward) (O.korean !up))));
          let max_steps = ref default_max_steps in
          (match get "limits" with
          | None -> ()
          | Some limits -> (
              match table limits with
              | None -> error "[limits] must be a table"
              | Some limits -> (
                  List.iter (fun (k, _) -> if not (List.mem k [ "steps"; "future-forks" ]) then unknown ("limits." ^ k)) limits;
                  match List.assoc_opt "steps" limits with
                  | None -> ()
                  | Some v -> ( match integer v with Some s when s >= 1 -> max_steps := s | _ -> error "limits.steps must be a positive integer"))));
          let imports =
            match get "imports" with
            | None -> []
            | Some v -> (
                match table v with
                | None -> error "[imports] must be a table of alias = \"path\""; []
                | Some entries ->
                    List.filter_map
                      (fun (alias, spec) ->
                        match spec with
                        | T.TomlString s -> Some (alias, s)
                        | _ -> (
                            let field k = Option.bind (table spec) (List.assoc_opt k) in
                            match (Option.bind (field "git") string, Option.bind (field "path") string, field "ref") with
                            | Some git, Some path, (None | Some (T.TomlString _)) ->
                                Some (alias, git_import git (Option.value (Option.bind (field "ref") string) ~default:"HEAD") path)
                            | _ ->
                                error (Printf.sprintf "imports.%s must be a path string, or { git = \"url\", ref = \"branch or tag\", path = \"file.y3\" }" alias);
                                None))
                      entries)
          in
          let foreign =
            match get "foreign" with
            | None -> []
            | Some v -> (
                match table v with
                | None -> error "[foreign] must be a table of alias = \"library.wasm\""; []
                | Some entries ->
                    List.filter_map
                      (fun (alias, path) ->
                        match path with
                        | T.TomlString p when Filename.check_suffix p ".wasm" ->
                            if is_project_path p then Some (alias, p)
                            else (
                              error (Printf.sprintf "foreign.%s = \"%s\" leaves the project: a foreign library is a relative path inside it, without '..'" alias p);
                              None)
                        | _ -> error (Printf.sprintf "foreign.%s must be the relative path of a .wasm library" alias); None)
                      entries)
          in
          let test =
            match get "test" with
            | None -> None
            | Some v -> (
                match table v with
                | None -> error "[test] must be a table"; None
                | Some t -> (
                    let lines = match List.assoc_opt "output" t with None -> Some None | Some (T.TomlArray l) when List.for_all (fun v -> string v <> None) l -> Some (Some (List.filter_map string l)) | Some _ -> None in
                    let status = Option.value (List.assoc_opt "status" t) ~default:(T.TomlString "HALT") in
                    let stdin = Option.value (List.assoc_opt "stdin" t) ~default:(T.TomlString "") in
                    match (lines, string status, string stdin) with
                    | None, _, _ -> error "test.output must be a list of lines"; None
                    | _, None, _ -> error "test.status must be an outcome such as \"HALT\""; None
                    | _, _, None -> error "test.stdin must be text"; None
                    | Some output, Some status, Some stdin -> Some { output; status; stdin }))
          in
          let diagnostics = List.rev !diagnostics in
          if Diagnostic.has_errors diagnostics then (None, diagnostics)
          else
            ( Some { name; start = { position = !position; orientation = { forward = !forward; up = !up } }; max_steps = !max_steps; imports; foreign; test },
              diagnostics ))

(* The start pose must be on an authored cell; starting in VOID is a document error. *)
let check_start ?(span = whole_file) (space : Volume.t) manifest =
  let x, y, z = manifest.start.position in
  match Volume.lookup space x y z with
  | Some _ -> []
  | None -> [ Diagnostic.error start_in_void (Printf.sprintf "the start position (%d,%d,%d) is not a cell of the space" x y z) span ]
