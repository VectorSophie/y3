(* `y3 doc`: a module's documentation, extracted from its source (go doc, rustdoc in
   miniature). Comments written just before a declaration or a named plane are its doc
   comment. Output is plain text or JSON; there is no site generator. *)

open Y3_syntax
module A = Ast
module D = Declarations

type shape = Record of (string * string) list  (** field, type *) | Sum of (string * string list) list | Unparsed
type type_ = { tname : string; tparams : string list; shape : shape; tdoc : string; source : string }
type callable = { cname : string; signature : string; params : (string * string) list; results : string list; cdoc : string }

type t = {
  module_ : string;
  imports : (string * string) list;
  types : type_ list;
  callables : callable list;
  foreign : (string * string * string) list;  (** 외부 declarations: name, source, doc *)
  planes : (string * string) list;  (** floor plans for the volume: name, doc *)
  floors : int;  (** in the volume; 0 for a library *)
}

let rec type_text : D.type_ast -> string = function
  | Array (e, n) -> Printf.sprintf "[%s; %d]" (type_text e) n
  | Slice e -> "[]" ^ type_text e
  | Name (path, []) -> String.concat " " path
  | Name (path, args) -> Printf.sprintf "%s<%s>" (String.concat " " path) (String.concat ", " (List.map type_text args))

let of_module (ast : A.document) ~fallback =
  let manifest, _ = Y3_space.Manifest.interpret (Option.map (fun (f : A.front_matter) -> f.text) ast.front_matter) in
  let doc comments = String.concat "\n" (List.map (fun (c : A.comment) -> Y3_text.Unicode.trim c.text) comments) in
  let declarations, definitions = match ast.appendix with Some a -> (a.declarations, a.definitions) | None -> ([], []) in
  let foreign, types = List.partition (fun (d : A.declaration) -> String.starts_with ~prefix:"외부 " d.text) declarations in
  let type_ (d : A.declaration) =
    match D.parse_type_declaration d.text with
    | exception D.Declaration_error _ -> { tname = d.name; tparams = []; shape = Unparsed; tdoc = doc d.comments; source = d.text }
    | t ->
        let shape =
          match t.body with
          | D.Record fields -> Record (List.map (fun (f : D.param) -> (f.name, type_text f.type_)) fields)
          | D.Sum variants -> Sum (List.map (fun (v : D.variant) -> (v.variant, List.map type_text v.fields)) variants)
        in
        { tname = t.name; tparams = t.params; shape; tdoc = doc d.comments; source = d.text }
  in
  let callable (d : A.definition) =
    Option.map
      (fun signature ->
        let params, results =
          match D.parse_signature signature with
          | exception D.Declaration_error _ -> ([], [])
          | s -> (List.map (fun (p : D.param) -> (p.name, type_text p.type_)) s.params, List.map type_text s.results)
        in
        { cname = d.name; signature; params; results; cdoc = doc d.comments })
      d.signature
  in
  { module_ = Option.value (Option.bind manifest (fun m -> m.name)) ~default:fallback; imports = (match manifest with Some m -> m.imports | None -> []);
    types = List.map type_ types; callables = List.filter_map callable definitions; foreign = List.map (fun (d : A.declaration) -> (d.name, d.text, doc d.comments)) foreign;
    planes = List.filter_map (fun (d : A.definition) -> if d.signature = None then Some (d.name, doc d.comments) else None) definitions; floors = List.length ast.volume }

let format m =
  let doc text = if text = "" then [] else List.map (( ^ ) "    ") (String.split_on_char '\n' text) in
  let section title lines = if lines = [] then [] else "" :: title :: lines in
  let head = if m.floors = 0 then " (library)" else Printf.sprintf " (%d floor%s)" m.floors (if m.floors = 1 then "" else "s") in
  String.concat "\n"
    ((("module " ^ m.module_ ^ head) :: section "imports" (List.map (fun (alias, from) -> Printf.sprintf "  %s = %s" alias from) m.imports))
    @ section "types" (List.concat_map (fun t -> ("  " ^ t.source) :: doc t.tdoc) m.types)
    @ section "callable planes" (List.concat_map (fun c -> Printf.sprintf "  :%s: %s" c.cname c.signature :: doc c.cdoc) m.callables)
    @ section "foreign functions (unsafe boundary)" (List.concat_map (fun (_, source, d) -> ("  " ^ source) :: doc d) m.foreign)
    @ section "named planes" (List.concat_map (fun (name, d) -> Printf.sprintf "  :%s:" name :: doc d) m.planes))
  ^ "\n"

(* The standard library, from its registry: the source the type checker uses. *)
type entry = { namespace : string; name : string; id : string; kind : string; signature : string }

let standard_library =
  let entry (c : Callable.t) =
    let s = c.signature in
    let param t = match List.assoc_opt t s.bounds with Some Callable.Key -> t ^ ": key" | Some (Kind k) -> Printf.sprintf "%s: %s" t (Types.kind_name k) | None -> t in
    let generic = if s.type_params = [] then "" else Printf.sprintf "<%s>" (String.concat ", " (List.map param s.type_params)) in
    let params = List.map (fun t -> Types.format t) s.params @ match s.rest with Some `Same -> [ "T…" ] | Some `Any -> [ "…" ] | None -> [] in
    { namespace = c.namespace; name = c.name; id = c.id; kind = (match c.body with Pure _ -> "pure" | Output _ -> "output" | Effect _ -> "effect");
      signature = Printf.sprintf "%s(%s) → %s" generic (String.concat ", " params) (Types.format s.result) }
  in
  List.map entry Standard_library.all
