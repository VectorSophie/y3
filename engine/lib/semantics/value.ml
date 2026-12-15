(* Runtime values. Present-tense execution only ever handles these; symbolic temporal terms
   live in the temporal layer and are never folded in. Values are plain data: no
   truthiness, no implicit conversion, no null. *)

module U = Y3_text.Unicode
module N = Y3_text.Number_text

type resource = File | Foreign

type t =
  | Int of Z.t  (** every integer type; the static type says which *)
  | Float of float * int  (** IEEE binary32 or binary64: the width *)
  | Rune of int  (** a Unicode scalar value *)
  | Text of string
  | Bool of bool
  | Unit
  | Data of { type_ : string; variant : string option; fields : t list }
      (** a sum type's variant, or a record (no variant); fields in declaration order *)
  | Array of t array  (** [T; N] owns its elements; never mutated *)
  | Slice of { storage : t array; start : int; length : int }  (** []T views part of an array *)
  | List of t list
  | Map of (string * (t * t)) list  (** by key identity, in insertion order *)
  | Set of (string * t) list
  | Resource of { resource : resource; id : int }  (** a handle on something outside *)

let float ?(width = 64) v = Float ((if width = 32 then N.fround v else v), width)
let resource_name = function File -> "file" | Foreign -> "foreign"
let format_float = N.format_float
let rune_text r = U.of_uchar (Uchar.of_int r)

(* The elements an array holds or a slice views, or [None] for any other value. *)
let elements = function
  | Array a -> Some (Array.to_list a)
  | List l -> Some l
  | Slice { storage; start; length } -> Some (Array.to_list (Array.sub storage start length))
  | _ -> None

(* How a value prints on an output line. *)
let rec render = function
  | Int z -> Z.to_string z
  | Float (v, w) -> format_float v w
  | Rune r -> rune_text r
  | Text s -> s
  | Bool b -> if b then "참" else "거짓"
  | Unit -> "()"
  | Data { type_; variant; fields } ->
      let head = Option.value variant ~default:type_ in
      if fields = [] then head else head ^ "(" ^ String.concat ", " (List.map show fields) ^ ")"
  | (Array _ | Slice _ | List _) as v -> "[" ^ String.concat ", " (List.map show (Option.get (elements v))) ^ "]"
  | Set entries -> "{" ^ String.concat ", " (List.map (fun (_, v) -> show v) entries) ^ "}"
  | Map entries -> "{" ^ String.concat ", " (List.map (fun (_, (k, v)) -> show k ^ ": " ^ show v) entries) ^ "}"
  | Resource { resource; id } -> Printf.sprintf "<%s #%d>" (resource_name resource) id

(* How a value reads in a trace or a diagnostic: text is quoted. *)
and show = function Text s -> U.json_quote s | Rune r -> "'" ^ rune_text r ^ "'" | v -> render v

(* The identity of a key value: equal keys have equal identities. Only integers, Bool, Text,
   Rune, Unit and data built from them are keys. *)
let rec key = function
  | Int z -> "i" ^ Z.to_string z
  | Bool b -> if b then "T" else "F"
  | Text s -> "t" ^ U.json_quote s
  | Rune r -> "r" ^ string_of_int r
  | Unit -> "u"
  | Data { type_; variant; fields } ->
      "d[" ^ U.json_quote type_ ^ "," ^ (match variant with Some v -> U.json_quote v | None -> "null") ^ ",["
      ^ String.concat "," (List.map (fun f -> U.json_quote (key f)) fields) ^ "]]"
  | v -> failwith (Printf.sprintf "a %s is not a key; the type checker should have caught this" (match v with Float _ -> "float" | Array _ -> "array" | Slice _ -> "slice" | List _ -> "list" | Map _ -> "map" | Set _ -> "set" | _ -> "resource"))

(* Structural equality. Values of different types never meet: the type checker sees to it. *)
let rec same a b =
  match (a, b) with
  | Unit, Unit -> true
  | Data x, Data y -> x.type_ = y.type_ && x.variant = y.variant && List.length x.fields = List.length y.fields && List.for_all2 same x.fields y.fields
  | (Array _ | Slice _ | List _), _ -> (
      let kind = function Array _ -> 0 | Slice _ -> 1 | List _ -> 2 | _ -> 3 in
      match (elements a, if kind a = kind b then elements b else None) with
      | Some x, Some y -> List.length x = List.length y && List.for_all2 same x y
      | _ -> false)
  | Float (x, _), Float (y, _) -> x = y (* IEEE: NaN <> NaN, -0 = 0 *)
  | Set x, Set y -> List.length x = List.length y && List.for_all (fun (k, _) -> List.mem_assoc k y) x
  | Map x, Map y -> List.length x = List.length y && List.for_all (fun (k, (_, v)) -> match List.assoc_opt k y with Some (_, w) -> same v w | None -> false) x
  | Resource x, Resource y -> x.id = y.id
  | Int x, Int y -> Z.equal x y
  | Rune x, Rune y -> x = y
  | Text x, Text y -> x = y
  | Bool x, Bool y -> x = y
  | _ -> false

(* Map and set updates keep the first position of a key, as JavaScript's Map does. *)
let assoc_set k v entries = if List.mem_assoc k entries then List.map (fun (k', v') -> if k' = k then (k, v) else (k', v')) entries else entries @ [ (k, v) ]
