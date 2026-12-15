(* Y3's static types: a small, predictable system in the ML family. Primitive types, named
   algebraic data types (sums and products, possibly with type parameters) and type
   variables solved by unification. No let-polymorphism: the only polymorphism is in
   built-in signatures and type definitions, instantiated afresh at each use.

   Type unknowns live here and only here. A temporal unknown is a value the future
   determines; its type is an ordinary type variable solved before the program runs. *)

let integer_types = [ "i8"; "i16"; "i32"; "i64"; "i128"; "u8"; "u16"; "u32"; "u64"; "u128"; "bigint" ]
let float_types = [ "f32"; "f64" ]
let is_integer n = List.mem n integer_types
let is_float n = List.mem n float_types
let is_numeric n = is_integer n || is_float n

(* The range of a fixed-width integer type; [None] for bigint. *)
let integer_range name =
  if name = "bigint" then None
  else
    let bits = int_of_string (String.sub name 1 (String.length name - 1)) in
    if name.[0] = 'u' then Some (Z.zero, Z.pred (Z.shift_left Z.one bits))
    else Some (Z.neg (Z.shift_left Z.one (bits - 1)), Z.pred (Z.shift_left Z.one (bits - 1)))

(* What a type variable may still become: any number, an integer, or a float. *)
type kind = Number | Integer | Float

let kind_name = function Number -> "number" | Integer -> "integer" | Float -> "float"

type t =
  | Prim of string  (** Bool, Text, Unit, Rune or a numeric name *)
  | Var of int
  | Named of string * t list  (** a definition applied to arguments *)
  | Param of string  (** only inside definitions and signatures *)
  | Array of t * int  (** [T; N] *)
  | Slice of t  (** []T *)

let bool = Prim "Bool"
let text = Prim "Text"
let unit = Prim "Unit"
let rune = Prim "Rune"
let i64 = Prim "i64"
let f64 = Prim "f64"
let bigint = Prim "bigint"
let named name args = Named (name, args)

let map_parts f = function Named (n, args) -> Named (n, List.map f args) | Array (e, n) -> Array (f e, n) | Slice e -> Slice (f e) | t -> t
let parts = function Named (_, args) -> args | Array (e, _) | Slice e -> [ e ] | _ -> []

type variant = { vname : string; vfields : t list }
type field = { fname : string; ftype : t }

type def =
  | Sum of { name : string; params : string list; variants : variant list }
  | Product of { name : string; params : string list; fields : field list }
  | Opaque of { name : string; params : string list }  (** List, Map, Set, File, Foreign *)

let def_name = function Sum d -> d.name | Product d -> d.name | Opaque d -> d.name
let def_params = function Sum d -> d.params | Product d -> d.params | Opaque d -> d.params
let sum name params variants = Sum { name; params; variants = List.map (fun (vname, vfields) -> { vname; vfields }) variants }

(* Option and Result: there is no null. Ordinary errors are values. *)
let builtin_defs =
  [ sum "Option" [ "T" ] [ ("Some", [ Param "T" ]); ("None", []) ];
    sum "Result" [ "T"; "E" ] [ ("Ok", [ Param "T" ]); ("Err", [ Param "E" ]) ];
    Opaque { name = "List"; params = [ "T" ] };
    Opaque { name = "Map"; params = [ "K"; "V" ] };
    Opaque { name = "Set"; params = [ "T" ] };
    Opaque { name = "File"; params = [] };
    Opaque { name = "Foreign"; params = [] };
    sum "FsError" [] (List.map (fun n -> (n, [ text ])) [ "NotFound"; "PermissionDenied"; "AlreadyExists"; "IsDirectory"; "Closed"; "Other" ]);
    sum "ParseError" [] [ ("Invalid", [ text ]); ("OutOfRange", [ text ]) ];
    Product { name = "FileInfo"; params = []; fields = [ { fname = "크기"; ftype = Prim "u64" }; { fname = "폴더"; ftype = bool } ] } ]

let builtin_names = List.map def_name builtin_defs

(* Type definitions by name, in definition order. *)
module Table = struct
  type nonrec t = { mutable defs : (string * def) list  (** newest first *) }

  let create () = { defs = List.rev_map (fun d -> (def_name d, d)) builtin_defs }
  let get t name = List.assoc_opt name t.defs
  let names t = List.rev_map fst t.defs
  let define t d = if List.mem_assoc (def_name d) t.defs then failwith ("type " ^ def_name d ^ " is already defined") else t.defs <- (def_name d, d) :: t.defs

  (* Completes a definition declared earlier by name (declarations may refer to each other). *)
  let replace t d = t.defs <- List.map (fun (n, old) -> if n = def_name d then (n, d) else (n, old)) t.defs
end

let rec substitute args = function Param n -> (match List.assoc_opt n args with Some t -> t | None -> Param n) | t -> map_parts (substitute args) t

let rec format ?(variable = fun id -> "?T" ^ string_of_int id) t =
  let f = format ~variable in
  match t with
  | Prim n | Param n -> n
  | Var id -> variable id
  | Named (n, []) -> n
  | Named (n, args) -> n ^ "<" ^ String.concat ", " (List.map f args) ^ ">"
  | Array (e, n) -> Printf.sprintf "[%s; %d]" (f e) n
  | Slice e -> "[]" ^ f e

let satisfies t kind = match t with Prim n -> ( match kind with Integer -> is_integer n | Float -> is_float n | Number -> is_numeric n) | _ -> false

(* The meet of two kinds: [Ok None] when there was none to meet, [Error] when they clash. *)
let meet a b = match (a, b) with None, b -> Ok (Some b) | Some a, b when a = b -> Ok (Some b) | Some Number, b -> Ok (Some b) | Some a, Number -> Ok (Some a) | _ -> Error ()

(* Type variables and their solutions: first-order unification with an occurs check;
   nothing is generalised. *)
module Unifier = struct
  type nonrec t = { solutions : (int, t) Hashtbl.t; kinds : (int, kind) Hashtbl.t; mutable kind_order : int list; mutable next : int }

  let create () = { solutions = Hashtbl.create 64; kinds = Hashtbl.create 64; kind_order = []; next = 1 }
  let set_kind u id k = if not (Hashtbl.mem u.kinds id) then u.kind_order <- id :: u.kind_order; Hashtbl.replace u.kinds id k

  let fresh ?kind u =
    let id = u.next in
    u.next <- id + 1;
    Option.iter (set_kind u id) kind;
    Var id

  let rec resolve u = function Var id as t -> (match Hashtbl.find_opt u.solutions id with Some s -> resolve u s | None -> t) | t -> map_parts (resolve u) t
  let kind_of u t = match resolve u t with Var id -> Hashtbl.find_opt u.kinds id | _ -> None

  (* Requires the type to be of this kind: narrows a variable, or checks a known type. *)
  let constrain u t kind =
    match resolve u t with
    | Var id -> ( match meet (Hashtbl.find_opt u.kinds id) kind with Error () -> false | Ok met -> Option.iter (set_kind u id) met; true)
    | t -> satisfies t kind

  (* Every unsolved variable with a kind, for defaulting. *)
  let kinded_variables u = List.filter_map (fun id -> if Hashtbl.mem u.solutions id then None else Some (id, Hashtbl.find u.kinds id)) (List.rev u.kind_order)

  (* As [format], but an unsolved kinded variable reads as {integer}, {float} or {number}. *)
  let describe u t = format ~variable:(fun id -> match Hashtbl.find_opt u.kinds id with Some k -> "{" ^ kind_name k ^ "}" | None -> "?T" ^ string_of_int id) (resolve u t)

  let rec occurs u id t = match resolve u t with Var v -> v = id | t -> List.exists (occurs u id) (parts t)

  (* Makes the two types equal, or reports them as they stand. *)
  let rec unify u expected found =
    let a = resolve u expected and b = resolve u found in
    match (a, b) with
    | Var x, Var y when x = y -> None
    | Var x, _ -> bind u x b a b
    | _, Var y -> bind u y a a b
    | Prim x, Prim y -> if x = y then None else Some (a, b)
    | Named (x, xs), Named (y, ys) when x = y && List.length xs = List.length ys -> unify_parts u a b xs ys
    | Array (_, n), Array (_, m) when n = m -> unify_parts u a b (parts a) (parts b)
    | Slice _, Slice _ -> unify_parts u a b (parts a) (parts b)
    | _ -> Some (a, b)

  and unify_parts u a b xs ys =
    if List.exists2 (fun x y -> unify u x y <> None) xs ys then Some (resolve u a, resolve u b) else None

  and bind u id t expected found =
    if occurs u id t then Some (expected, found)
    else
      match Hashtbl.find_opt u.kinds id with
      | Some k when not (constrain u t k) -> Some (expected, found)
      | _ -> Hashtbl.replace u.solutions id t; None

  (* A definition's or signature's parameters as fresh variables. *)
  let instantiate u params = List.map (fun p -> (p, fresh u)) params
end
