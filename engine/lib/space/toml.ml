(* TOML 1.0 as the manifest reads it. otoml's lexer and grammar read the text (its own table
   builder is laxer than TOML 1.0, so it is not used); the tables are built here, with the
   specification's rules for defining tables:

   - a [header] may pass through any table but an inline one, and defines a table that is
     new or was only implied by an earlier header;
   - dotted keys extend only tables that dotted keys created;
   - inline tables and arrays written as values are closed;
   - integers are JavaScript numbers, exact only up to 2^53.

   ponytail: reaches into otoml 2.0.0's parser modules (pinned in dune-project); a TOML
   reader of our own replaces them if otoml's internals change. *)

module P = Otoml__Parser_utils
module MI = Otoml__Toml_parser.MenhirInterpreter

exception Invalid of string

let invalid fmt = Printf.ksprintf (fun m -> raise (Invalid m)) fmt

type kind = Implied | Header | Dotted | Closed
type table = { mutable kind : kind; mutable entries : (string * value) list  (** newest first *) }
and value = Leaf of Otoml.t | Table of table | Tables of table list ref  (** [[array]], newest first *)

let statements text =
  let lexbuf = Lexing.from_string text in
  let rec go state checkpoint =
    match checkpoint with
    | MI.InputNeeded _ ->
        let state, token = Otoml__Toml_lexer.token state lexbuf in
        go state (MI.offer checkpoint (token, lexbuf.lex_start_p, lexbuf.lex_curr_p))
    | MI.Shifting _ | MI.AboutToReduce _ -> go state (MI.resume checkpoint)
    | MI.HandlingError _ | MI.Rejected ->
        let p = lexbuf.lex_start_p in
        invalid "syntax error at line %d, column %d" p.pos_lnum (p.pos_cnum - p.pos_bol + 1)
    | MI.Accepted v -> v
  in
  go [] (Otoml__Toml_parser.Incremental.toml_ast lexbuf.lex_curr_p)

let integer s =
  let s = String.concat "" (String.split_on_char '_' s) in
  let z = Z.of_string (if String.starts_with ~prefix:"+" s then String.sub s 1 (String.length s - 1) else s) in
  if Z.gt (Z.abs z) (Z.of_string "9007199254740991") then invalid "integer value cannot be represented losslessly";
  Otoml.TomlInteger (Z.to_int z)

let float s =
  let s = String.concat "" (String.split_on_char '_' s) in
  let unsigned = if s <> "" && (s.[0] = '+' || s.[0] = '-') then String.sub s 1 (String.length s - 1) else s in
  let sign = if String.starts_with ~prefix:"-" s then -1. else 1. in
  Otoml.TomlFloat (match unsigned with "inf" -> sign *. Float.infinity | "nan" -> Float.nan | _ -> float_of_string s)

let find t k = List.assoc_opt k t.entries
let add t k v = t.entries <- (k, v) :: t.entries

let rec value (n : P.node) =
  match n with
  | NodeString s -> Leaf (TomlString s)
  | NodeInteger s -> Leaf (integer s)
  | NodeFloat s -> Leaf (float s)
  | NodeBoolean b -> Leaf (TomlBoolean (b = "true"))
  | NodeOffsetDateTime d -> Leaf (TomlOffsetDateTime d)
  | NodeLocalDateTime d -> Leaf (TomlLocalDateTime d)
  | NodeLocalDate d -> Leaf (TomlLocalDate d)
  | NodeLocalTime d -> Leaf (TomlLocalTime d)
  | NodeArray ns -> Leaf (TomlArray (List.map (fun n -> export (value n)) ns))
  | NodeInlineTable pairs ->
      let t = { kind = Dotted; entries = [] } in
      List.iter (fun (keys, v) -> pair t keys v) pairs;
      t.kind <- Closed;
      Table t
  | _ -> invalid "a table header inside a value"

(* keys = v in table t: dotted keys pass only through tables dotted keys made. *)
and pair t keys v =
  match keys with
  | [] -> invalid "an empty key"
  | [ k ] -> if find t k <> None then invalid "key '%s' is defined more than once" k else add t k (value v)
  | k :: rest -> (
      match find t k with
      | None -> let sub = { kind = Dotted; entries = [] } in add t k (Table sub); pair sub rest v
      | Some (Table ({ kind = Dotted; _ } as sub)) -> pair sub rest v
      | Some _ -> invalid "dotted key '%s' extends a table defined elsewhere" k)

and export = function
  | Leaf v -> v
  | Table t -> TomlTable (List.rev_map (fun (k, v) -> (k, export v)) t.entries)
  | Tables ts -> TomlTableArray (List.rev_map (fun t -> export (Table t)) !ts)

(* The table a header's leading keys lead to. *)
let rec walk t = function
  | [] -> t
  | k :: rest -> (
      match find t k with
      | None -> let sub = { kind = Implied; entries = [] } in add t k (Table sub); walk sub rest
      | Some (Table sub) when sub.kind <> Closed -> walk sub rest
      | Some (Tables ts) -> walk (List.hd !ts) rest
      | Some _ -> invalid "table '%s' cannot be extended" k)

let split keys = match List.rev keys with last :: rest -> (List.rev rest, last) | [] -> invalid "an empty table header"

let parse text =
  let root = { kind = Header; entries = [] } in
  let current = ref root in
  List.iter
    (fun (s : P.node) ->
      match s with
      | Pair (keys, v) -> pair !current keys v
      | TableHeader keys -> (
          let path, k = split keys in
          let parent = walk root path in
          match find parent k with
          | None -> let t = { kind = Header; entries = [] } in add parent k (Table t); current := t
          | Some (Table ({ kind = Implied; _ } as t)) -> t.kind <- Header; current := t
          | Some _ -> invalid "table [%s] is defined more than once" (String.concat "." keys))
      | TableArrayHeader keys -> (
          let path, k = split keys in
          let parent = walk root path in
          let t = { kind = Header; entries = [] } in
          match find parent k with
          | None -> add parent k (Tables (ref [ t ])); current := t
          | Some (Tables ts) -> ts := t :: !ts; current := t
          | Some _ -> invalid "[[%s]] redefines a value" (String.concat "." keys))
      | _ -> invalid "a value outside a key")
    (statements text);
  export (Table root)

let parse_result text = match parse text with t -> Ok t | exception Invalid m -> Error m | exception e -> Error (Printexc.to_string e)
