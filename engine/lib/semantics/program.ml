(* A compiled program: every body of code (the main volume and each callable plane of every
   module it imports), parsed, elaborated into HIR and type checked once, before anything
   runs. Sentence and type errors are found here, with source positions.

     sentence AST → elaborate (names, calls) → HIR → check (types) → typed HIR

   Three things are kept apart:
     module          a .y3 file: a namespace for its types and callable planes
     named plane     a floor plan placed in the volume (same body, same nouns)
     callable plane  a named plane with a signature, run by a call in a frame of its own *)

open Y3_syntax
open Y3_space
module A = Ast
module D = Declarations
module E = Elaborate
module U = Y3_text.Unicode

let return_outside = "Y3C001"
let end_in_callable = "Y3C002"
let multiple_results = "Y3C003"
let bad_signature = "Y3C005"
let bad_declaration = "Y3C006"
let name_clash = "Y3C007"
let no_module = "Y3C008"
let import_cycle = "Y3C009"
let bad_alias = "Y3C010"
let bad_foreign = "Y3C012"

(* A body of code: the main volume, or a callable plane. Its nouns are its own, and a noun is
   visible everywhere in its body, wherever the cell sits in space. *)
type body = { space : Volume.t; cells : (string * Hir.stmt) list  (** "x,y,z", in plane order *); nouns : Hir.noun list; param_nouns : Hir.noun_id list }

type procedure = {
  body : body;
  id : string;  (** "<module>.<plane>" *)
  name : string;
  module_ : string;
  params : (Hir.noun_id * string * Types.t) list;
  results : Types.t list;  (** empty: Unit *)
}

type t = {
  main : body;
  procedures : (string * procedure) list;
  types : Types.def list;  (** the program's own declarations *)
  foreign : (string * Ffi.decl) list;
  libraries : (string * Ffi.library) list;
}

(* An imported module's source and canonical path (to load each module once and to detect
   cycles), or None. [ast]: already parsed, as an editor model passes it. *)
type resolved = { path : string; source : string; ast : A.document option }

type options = {
  resolve : (string -> string option -> resolved option) option;  (** import path, importing module's path *)
  path : string option;
  libraries : (string -> string option) option;  (** a foreign library's bytes by its [foreign] path *)
}

let no_options = { resolve = None; path = None; libraries = None }
let nowhere : A.span = { start = { line = 1; column = 1 }; end_ = { line = 1; column = 1 } }
let primitives = [ "Text"; "Bool"; "Unit"; "Rune" ] @ Types.integer_types @ Types.float_types
let builtin_types = primitives @ Types.builtin_names
let std_namespaces = [ "표준"; "수학"; E.array_namespace ]
let coordinate_key (x, y, z) = Printf.sprintf "%d,%d,%d" x y z
let cell_span (plane : A.inline_plane option) x y = match Option.bind plane (fun p -> List.nth_opt p.rows y) with Some r -> (match List.nth_opt r.cells x with Some c -> c.span | None -> nowhere) | None -> nowhere
let is_foreign text = text = "외부" || String.starts_with ~prefix:"외부 " text
let bad_alias_name a = (not (U.is_name a)) || Sentence_parser.is_reserved a || List.mem a std_namespaces

type module_ = { key : string; mpath : string option; ast : A.document; scope : E.scope; mutable types : (string * string) list  (** own name → internal *) }

type declared = { dname : string; dmodule : module_; definition : A.definition; dparams : (string * Types.t) list; dresults : Types.t list }

(* What an FFI type may be (docs/spec/ffi.md § types). *)
let ffi_param (t : D.type_ast) out : Ffi.param =
  let u8 = function D.Name ([ "u8" ], []) -> true | _ -> false in
  if out then match t with D.Array (e, n) when u8 e -> Out n | _ -> raise (Ffi.Error "an out-buffer (출력) is a [u8; N]")
  else
    match t with
    | D.Array (e, n) when u8 e -> Bytes (Some n)
    | D.Slice e when u8 e -> Bytes None
    | D.Name ([ name ], []) when List.mem name Ffi.scalars -> Scalar name
    | D.Name ([ "Text" ], []) -> Text
    | D.Name ([ "Foreign" ], []) -> Handle
    | D.Name ([ ("i128" | "u128") as name ], []) -> raise (Ffi.Error (name ^ " does not cross the FFI boundary: C compilers disagree on how to pass it"))
    | _ -> raise (Ffi.Error "this type does not cross the FFI boundary; foreign functions take i8…u64, f32, f64, Bool, Text, [u8; N], []u8 and Foreign")

let ffi_result (t : D.type_ast option) : Ffi.result =
  match t with
  | None | Some (D.Name ([ "Unit" ], _)) -> Unit_result
  | Some t -> (
      let out = match t with D.Array _ -> ( match ffi_param t false with Bytes (Some n) -> Some (Ffi.Out_result n) | _ -> None) | _ -> None in
      match out with
      | Some r -> r
      | None -> (
          match ffi_param t false with
          | Scalar s -> Scalar_result s
          | Handle -> Handle_result
          | _ -> raise (Ffi.Error "a foreign function returns a scalar, a Foreign pointer, a [u8; N] out-buffer or nothing; Text and []u8 cannot be returned")))

let in_source_order cells =
  let position (s : Hir.stmt) = let _, _, z = s.at.cell in (s.at.span.start.line, s.at.span.start.column, z) in
  List.stable_sort (fun a b -> compare (position a) (position b)) (List.map snd cells)

let basename path =
  let cut = max (try String.rindex path '/' + 1 with Not_found -> 0) (try String.rindex path '\\' + 1 with Not_found -> 0) in
  let b = String.sub path cut (String.length path - cut) in
  if String.ends_with ~suffix:".y3" b then String.sub b 0 (String.length b - 3) else b

let compile_program ?(options = no_options) (ast : A.document) (space : Volume.t) : t option * Diagnostic.t list =
  let diagnostics = ref [] (* newest first *) and reported = Hashtbl.create 64 in
  let report (d : Diagnostic.t) =
    let key = Printf.sprintf "%d:%d:%s:%s" d.span.start.line d.span.start.column d.code d.message in
    if not (Hashtbl.mem reported key) then (Hashtbl.add reported key (); diagnostics := d :: !diagnostics)
  in
  let errors () = List.length (List.filter (fun (d : Diagnostic.t) -> d.severity = Error) !diagnostics) in
  (* A module other than the program itself names its file in every message. *)
  let elsewhere (m : module_) = match m.mpath with Some p when m.key <> "main" -> Some p | _ -> None in
  let prefix m message = match elsewhere m with Some p -> p ^ ": " ^ message | None -> message in
  let error m code span message = report { path = elsewhere m; code; severity = Error; message = prefix m message; span } in
  let table = Types.Table.create () in
  let ids = ref 1 in
  let modules : (string * module_) list ref = ref [] (* by canonical path, "" for the program; in load order *) in
  let loading = ref [] in
  let signatures : (string * declared) list ref = ref [] in
  let foreign : (string * Ffi.decl) list ref = ref [] in
  let libraries : (string * Ffi.library) list ref = ref [] in
  let module_of_scope s = List.find_map (fun (_, m) -> if m.scope == s then Some m else None) !modules in
  let rec resolve_type m (t : D.type_ast) params =
    match t with
    | D.Array (e, n) -> Types.Array (resolve_type m e params, n)
    | D.Slice e -> Types.Slice (resolve_type m e params)
    | D.Name (path, targs) -> (
        let args = List.map (fun a -> resolve_type m a params) targs in
        let fail message = raise (D.Declaration_error message) in
        let internal =
          match path with
          | [ first; second ] -> (
              match Option.bind (Option.bind (List.assoc_opt first m.scope.imports) module_of_scope) (fun i -> List.assoc_opt second i.types) with
              | Some internal -> `Named internal
              | None -> fail (Printf.sprintf "'%s' is not a type: module '%s' is not imported or has no type '%s'" (String.concat " " path) first second))
          | name :: _ ->
              if List.mem name params then (if args <> [] then fail (Printf.sprintf "type parameter '%s' takes no arguments" name); `Done (Types.Param name))
              else if List.mem name primitives then (if args <> [] then fail (Printf.sprintf "'%s' takes no type arguments" name); `Done (Types.Prim name))
              else if List.mem name Types.builtin_names then `Named name
              else ( match List.assoc_opt name m.types with Some i -> `Named i | None -> fail (Printf.sprintf "unknown type '%s'" name))
          | [] -> fail "unknown type ''"
        in
        match internal with
        | `Done t -> t
        | `Named internal ->
            (match Types.Table.get table internal with
            | Some def when List.length (Types.def_params def) <> List.length args ->
                let n = List.length (Types.def_params def) in
                fail (Printf.sprintf "'%s' takes %d type argument%s, not %d" internal n (if n = 1 then "" else "s") (List.length args))
            | _ -> ());
            Types.named internal args)
  in
  let declarations m = match m.ast.appendix with Some a -> a.declarations | None -> [] in
  let declare_types m =
    let parsed =
      List.filter_map
        (fun (d : A.declaration) ->
          if is_foreign d.text then None
          else
            try Some (d, D.parse_type_declaration d.text)
            with D.Declaration_error e -> error m bad_declaration d.span (Printf.sprintf "[%s] %s" d.text e); None)
        (declarations m)
    in
    let qualify name = if m.key = "main" then name else m.key ^ "." ^ name in
    (* Names first, so declarations can refer to each other (and to themselves). *)
    List.iter
      (fun ((d : A.declaration), (decl : D.type_declaration)) ->
        if List.mem decl.name builtin_types || List.mem_assoc decl.name m.types then error m name_clash d.span (Printf.sprintf "type '%s' is already defined" decl.name)
        else begin
          m.types <- m.types @ [ (decl.name, qualify decl.name) ];
          Types.Table.define table (Types.Product { name = qualify decl.name; params = decl.params; fields = [] })
        end)
      parsed;
    List.iter
      (fun ((d : A.declaration), (decl : D.type_declaration)) ->
        let internal = qualify decl.name in
        let claim name (c : E.constructor) =
          if List.mem_assoc name E.builtin_constructors || List.mem_assoc name m.scope.constructors then error m name_clash d.span (Printf.sprintf "constructor '%s' is already defined" name)
          else m.scope.constructors <- m.scope.constructors @ [ (name, c) ]
        in
        try
          match decl.body with
          | D.Record fs ->
              let fields = List.map (fun (f : D.param) -> { Types.fname = f.name; ftype = resolve_type m f.type_ decl.params }) fs in
              let names = List.map (fun (f : Types.field) -> f.fname) fields in
              let rec dup = function [] -> () | n :: rest -> if List.mem n rest then raise (D.Declaration_error (Printf.sprintf "field '%s' appears twice" n)) else dup rest in
              dup names;
              claim decl.name { type_name = internal; variant = None; arity = List.length fields; fields = Some names };
              Types.Table.replace table (Types.Product { name = internal; params = decl.params; fields })
          | D.Sum vs ->
              let variants = List.map (fun (v : D.variant) -> { Types.vname = v.variant; vfields = List.map (fun f -> resolve_type m f decl.params) v.fields }) vs in
              List.iter (fun (v : Types.variant) -> claim v.vname { type_name = internal; variant = Some v.vname; arity = List.length v.vfields; fields = None }) variants;
              Types.Table.replace table (Types.Sum { name = internal; params = decl.params; variants })
        with D.Declaration_error e -> error m bad_declaration d.span (Printf.sprintf "[%s] %s" d.text e))
      parsed
  in
  let declare_planes m =
    List.iter
      (fun (definition : A.definition) ->
        match definition.signature with
        | None -> ()
        | Some signature -> (
            let span = definition.span in
            if List.mem_assoc definition.name m.scope.constructors || List.mem_assoc definition.name E.builtin_constructors || definition.name = E.array_namespace then
              error m name_clash span (Printf.sprintf "':%s:' has the name of a constructor; a call to it would be ambiguous" definition.name)
            else
              try
                let parsed = D.parse_signature signature in
                let params = List.map (fun (p : D.param) -> (p.name, resolve_type m p.type_ [])) parsed.params in
                let names = List.map fst params in
                let rec dup = function [] -> () | n :: rest -> if List.mem n rest then raise (D.Declaration_error (Printf.sprintf "parameter '%s' appears twice" n)) else dup rest in
                dup names;
                (match List.find_opt (fun n -> Sentence_parser.is_reserved n || List.mem_assoc n m.scope.constructors || List.mem_assoc n E.builtin_constructors) names with
                | Some bad -> raise (D.Declaration_error (Printf.sprintf "'%s' cannot name a parameter" bad))
                | None -> ());
                let id = m.key ^ "." ^ definition.name in
                (* The name is in scope before the results resolve, as the TypeScript engine has it. *)
                m.scope.planes <- m.scope.planes @ [ (definition.name, id) ];
                let dresults = List.map (fun r -> resolve_type m r []) parsed.results in
                signatures := !signatures @ [ (id, { dname = definition.name; dmodule = m; definition; dparams = params; dresults }) ]
              with D.Declaration_error e -> error m bad_signature span (Printf.sprintf ":%s: %s: %s" definition.name signature e)))
      (match m.ast.appendix with Some a -> a.definitions | None -> [])
  in
  (* 외부 declarations: the unsafe boundary (docs/spec/ffi.md). Each library is read now, so
     its hash is pinned in the program and every declaration is checked against the
     library's real exports before anything runs. *)
  let declare_foreign m (libs : (string * string) list) front_span =
    let decls = List.filter (fun (d : A.declaration) -> is_foreign d.text) (declarations m) in
    if m.key <> "main" then begin
      if decls <> [] || libs <> [] then
        error m bad_foreign (match decls with d :: _ -> d.span | [] -> front_span) "only the program's own module declares foreign libraries and 외부 functions"
    end
    else begin
      let by_library = ref [] in
      List.iter
        (fun (d : A.declaration) ->
          try
            let f = D.parse_foreign_declaration d.text in
            if not (List.mem_assoc f.library libs) then raise (Ffi.Error (Printf.sprintf "'%s' is not a foreign library: add it to the manifest's [foreign] table" f.library));
            let params = List.map (fun (p : D.foreign_param) -> ffi_param p.ptype p.out) f.fparams in
            let result = ffi_result f.result in
            let decl : Ffi.decl = { id = f.library ^ "." ^ f.fname; library = f.library; name = f.fname; symbol = f.symbol; params; result; pure = f.pure; frees = f.frees } in
            Ffi.check_decl decl;
            if List.mem_assoc decl.id !foreign then raise (Ffi.Error (Printf.sprintf "'%s %s' is declared twice" f.library f.fname));
            foreign := !foreign @ [ (decl.id, decl) ];
            let add l = l @ [ (f.fname, decl.id) ] in
            m.scope.foreign <-
              (if List.mem_assoc f.library m.scope.foreign then List.map (fun (a, l) -> if a = f.library then (a, add l) else (a, l)) m.scope.foreign
               else m.scope.foreign @ [ (f.library, add []) ]);
            by_library := if List.mem_assoc f.library !by_library then List.map (fun (a, x) -> if a = f.library then (a, x @ [ decl ]) else (a, x)) !by_library else !by_library @ [ (f.library, [ decl ]) ]
          with D.Declaration_error e | Ffi.Error e -> error m bad_foreign d.span (Printf.sprintf "[%s] %s" d.text e))
        decls;
      List.iter
        (fun (alias, path) ->
          if (not (U.is_name alias)) || Sentence_parser.is_reserved alias || List.mem alias std_namespaces || List.mem_assoc alias m.scope.imports
             || (match Standard_library.resolve alias "" with Standard_library.No_namespace _ -> false | _ -> true)
          then error m bad_alias front_span (Printf.sprintf "'%s' cannot name a foreign library: it is reserved, or already names a module or namespace" alias)
          else
            match Option.bind options.libraries (fun load -> load path) with
            | None -> error m bad_foreign front_span (Printf.sprintf "cannot load foreign library '%s' (%s)" alias path)
            | Some bytes -> (
                try
                  Ffi.check_library bytes alias (Option.value (List.assoc_opt alias !by_library) ~default:[]);
                  libraries := !libraries @ [ (alias, { Ffi.alias; path; sha256 = Y3_binary.Sha256.hex bytes }) ]
                with Ffi.Error e -> error m bad_foreign front_span e))
        libs
    end
  in
  (* Loads a module and everything it imports, depth first, and declares its types and the
     signatures of its callable planes. Bodies are compiled once every signature is known. *)
  let rec load (ast : A.document) path key =
    let m = { key; mpath = path; ast; scope = { key; planes = []; constructors = []; imports = []; foreign = [] }; types = [] } in
    let front_span = match ast.front_matter with Some f -> f.span | None -> nowhere in
    let manifest, _ = Manifest.interpret ~span:front_span (Option.map (fun (f : A.front_matter) -> f.text) ast.front_matter) in
    loading := !loading @ [ Option.value path ~default:"" ];
    List.iter
      (fun (alias, import_path) ->
        if bad_alias_name alias || String.ends_with ~suffix:"의" alias then
          error m bad_alias front_span (Printf.sprintf "'%s' cannot name a module: use a noun that is not reserved, not 표준/수학/배열, and does not end in 의" alias)
        else
          match Option.bind options.resolve (fun r -> r import_path path) with
          | None -> error m no_module front_span (Printf.sprintf "cannot find module '%s' (imported as '%s')" import_path alias)
          | Some found when List.mem found.path !loading ->
              let rec from = function x :: rest -> if x = found.path then x :: rest else from rest | [] -> [] in
              error m import_cycle front_span (Printf.sprintf "'%s' imports this module back: %s" import_path (String.concat " → " (from !loading @ [ found.path ])))
          | Some found -> (
              let imported =
                match List.assoc_opt found.path !modules with
                | Some i -> Some i
                | None -> (
                    let parsed = match found.ast with Some a -> Ok a | None -> Document_parser.parse found.source in
                    match parsed with
                    | Error d -> report { d with message = found.path ^ ": " ^ d.message; path = Some found.path }; None
                    | Ok parsed ->
                        let imported_manifest, _ = Manifest.interpret (Option.map (fun (f : A.front_matter) -> f.text) parsed.front_matter) in
                        let imported_key = match Option.bind imported_manifest (fun mf -> mf.name) with Some n -> n | None -> basename found.path in
                        if List.exists (fun (_, x) -> x.key = imported_key) !modules || imported_key = "main" then begin
                          error m name_clash front_span (Printf.sprintf "two modules are both called '%s'; give one a different manifest name" imported_key);
                          None
                        end
                        else Some (load parsed (Some found.path) imported_key))
              in
              match imported with Some i -> m.scope.imports <- m.scope.imports @ [ (alias, i.scope) ] | None -> ()))
      (match manifest with Some mf -> mf.imports | None -> []);
    loading := List.filteri (fun i _ -> i < List.length !loading - 1) !loading;
    declare_types m;
    declare_planes m;
    declare_foreign m (match manifest with Some mf -> mf.foreign | None -> []) front_span;
    modules := !modules @ [ (Option.value path ~default:"", m) ];
    m
  in
  let context results : Check.context =
    { foreign = !foreign; planes = List.map (fun (id, s) -> (id, { Check.pname = s.dname; params = List.map snd s.dparams; results = s.dresults })) !signatures; results }
  in
  (* Parses, elaborates and checks one body. None when it has errors. *)
  let compile_body m (body_space : Volume.t) span_of params results =
    let before = errors () in
    let nouns = E.Nouns.create ids in
    let param_nouns = List.map (fun (name, _) -> E.Nouns.id nouns name) params in
    let cells = ref [] and uses = ref [] and introduced = Hashtbl.create 32 and unparsed = ref 0 in
    List.iter (fun id -> Hashtbl.replace introduced id ()) param_nouns;
    let fail code span message = error m code span message in
    Array.iter
      (fun (layer : Volume.layer) ->
        Array.iteri
          (fun y row ->
            Array.iteri
              (fun x (cell : Volume.cell) ->
                match cell.sentence with
                | None -> ()
                | Some sentence -> (
                    let span, plane_name = span_of layer.z x y in
                    let parsed = Sentence_parser.parse sentence in
                    List.iter
                      (fun (issue : Sentence_parser.issue) ->
                        report { path = elsewhere m; code = issue.code; severity = issue.severity; message = prefix m (Printf.sprintf "[%s] %s" sentence issue.message); span })
                      parsed.issues;
                    match parsed.sentence with
                    | None -> incr unparsed
                    | Some s -> (
                        let at : Hir.provenance = { span; slot = layer.z; plane_name; cell = (x, y, layer.z); source = sentence; ids = cell.ids } in
                        let warn code message = report { path = elsewhere m; code; severity = Warning; message = prefix m (Printf.sprintf "[%s] %s" sentence message); span } in
                        match E.elaborate ~warn s at nouns m.scope with
                        | exception E.Error (code, message) ->
                            fail code span (Printf.sprintf "[%s] %s" sentence message);
                            incr unparsed
                        | stmt ->
                            let ends = match stmt.s with Hir.End | Hir.Branch { then_ = { s = Hir.End; _ }; _ } -> true | _ -> false in
                            if results <> None && ends then
                              fail end_in_callable span (Printf.sprintf "[%s] '끝이다' ends the program; a callable plane returns with '돌려준다' or '돌아간다'" sentence);
                            cells := (coordinate_key at.cell, stmt) :: !cells;
                            let used, introduces = E.nouns_in stmt in
                            List.iter (fun id -> Hashtbl.replace introduced id ()) introduces;
                            List.iter (fun id -> if not (List.mem_assoc id !uses) then uses := (id, span) :: !uses) used)))
              row)
          layer.plane.rows)
      body_space.layers;
    let cells = List.rev !cells in
    let all = E.Nouns.all nouns in
    (* A cell that did not parse might have given the name a value, so only judge names when
       every cell parsed; otherwise the report would be noise. *)
    if !unparsed = 0 then
      List.iter
        (fun (id, span) ->
          if not (Hashtbl.mem introduced id) then
            let name = match List.find_opt (fun (n : Hir.noun) -> n.id = id) all with Some n -> n.name | None -> "" in
            fail Sentence_parser.never_introduced span
              (Printf.sprintf "'%s' is used but never introduced: give it a value ('%s은 3이다') or declare it ('%s은 미정이다')" name name name))
        (List.rev !uses);
    (* Types are checked once every cell is in hand, in source order, so the first statement
       that pins a noun's type is the one reported against a later conflict. *)
    if !unparsed = 0 then begin
      let checker = Check.create ~context:(context results) all table in
      List.iter2 (fun (_, ty) id -> Check.param checker id ty) params param_nouns;
      List.iter (Check.stmt checker) (in_source_order cells);
      Check.finish checker;
      List.iter (fun (d : Diagnostic.t) -> report (match elsewhere m with Some p -> { d with message = p ^ ": " ^ d.message; path = Some p } | None -> d)) (Check.diagnostics checker)
    end;
    if errors () > before then None else Some { space = body_space; cells; nouns = all; param_nouns }
  in
  let root = load ast options.path "main" in
  let root_definitions = match root.ast.appendix with Some a -> a.definitions | None -> [] in
  let definition name = List.find_opt (fun (d : A.definition) -> d.name = name) root_definitions in
  let main =
    compile_body root space
      (fun z x y ->
        match List.nth_opt ast.volume z with
        | Some { plane = A.Inline p; _ } -> (cell_span (Some p) x y, None)
        | Some { plane = A.Ref r; _ } -> (cell_span (Option.map (fun (d : A.definition) -> d.plane) (definition r.name)) x y, Some r.name)
        | None -> (nowhere, None))
      [] None
  in
  let procedures =
    List.filter_map
      (fun (id, s) ->
        let body_space : Volume.t = { manifest = None; layers = [| { z = 0; plane = Volume.plane_of_ast s.definition.plane; presentation = Named s.dname } |] } in
        match compile_body s.dmodule body_space (fun _ x y -> (cell_span (Some s.definition.plane) x y, Some s.dname)) s.dparams (Some s.dresults) with
        | None -> None
        | Some body ->
            Some (id, { body; id; name = s.dname; module_ = s.dmodule.key; params = List.map2 (fun n (name, ty) -> (n, name, ty)) body.param_nouns s.dparams; results = s.dresults }))
      !signatures
  in
  let diagnostics = List.rev !diagnostics in
  match main with
  | Some main when not (List.exists (fun (d : Diagnostic.t) -> d.severity = Error) diagnostics) ->
      let types = List.filter_map (fun n -> if List.mem n Types.builtin_names then None else Types.Table.get table n) (Types.Table.names table) in
      (Some { main; procedures; types; foreign = !foreign; libraries = !libraries }, diagnostics)
  | _ -> (None, diagnostics)

(* Loads and compiles a program from source. *)
let compile_source ?options source =
  match Document_parser.parse source with
  | Error d -> (None, [ d ])
  | Ok ast -> (
      match Volume.build ast with
      | None, built -> (None, built)
      | Some space, built -> let program, compiled = compile_program ?options ast space in (program, built @ compiled))
