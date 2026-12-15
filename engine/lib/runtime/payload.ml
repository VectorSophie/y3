(* Values as JSON, for the replay log: everything an effect can return, resource handles
   included (a replayed run reissues the same handle numbers in the same order). *)

open Y3_semantics

type t = Yojson.Safe.t

exception Error of string

let rec encode : Value.t -> t = function
  | Int z -> `Assoc [ ("int", `String (Z.to_string z)) ]
  | Float (f, w) ->
      let v = if Float.is_nan f then `String "NaN" else if f = 0. && 1. /. f < 0. then `String "-0" else if Float.is_finite f then `Float f else `String (if f > 0. then "+Inf" else "-Inf") in
      `Assoc [ ("float", v); ("width", `Int w) ]
  | Rune r -> `Assoc [ ("rune", `Int r) ]
  | Text s -> `Assoc [ ("text", `String s) ]
  | Bool b -> `Assoc [ ("bool", `Bool b) ]
  | Unit -> `Assoc [ ("unit", `Bool true) ]
  | Data d -> `Assoc [ ("data", `String d.type_); ("variant", match d.variant with Some v -> `String v | None -> `Null); ("fields", `List (List.map encode d.fields)) ]
  | Array a -> `Assoc [ ("array", `List (List.map encode (Array.to_list a))) ]
  | List l -> `Assoc [ ("list", `List (List.map encode l)) ]
  | Slice s -> `Assoc [ ("array", `List (List.init s.length (fun i -> encode s.storage.(s.start + i)))) ]
  | Map m -> `Assoc [ ("map", `List (List.map (fun (k, (key, v)) -> `List [ `String k; encode key; encode v ]) m)) ]
  | Set s -> `Assoc [ ("set", `List (List.map (fun (k, v) -> `List [ `String k; encode v ]) s)) ]
  | Resource r -> `Assoc [ ("resource", `String (Value.resource_name r.resource)); ("id", `Int r.id) ]

let number : t -> float option = function `Int i -> Some (float_of_int i) | `Float f -> Some f | `Intlit s -> Some (float_of_string s) | _ -> None
let is_integer s = s <> "" && s <> "-" && String.for_all (fun c -> c >= '0' && c <= '9') (if s.[0] = '-' then String.sub s 1 (String.length s - 1) else s)

let rec decode (p : t) : Value.t =
  let o = match p with `Assoc o -> o | _ -> raise (Error "a malformed value") in
  let get k = List.assoc_opt k o in
  let list k = match get k with Some (`List l) -> Some l | _ -> None in
  match get "int" with
  | Some (`String s) when is_integer s -> Int (Z.of_string s)
  | _ -> (
      if List.mem_assoc "float" o then
        let value = match get "float" with Some (`String "NaN") -> Some Float.nan | Some (`String "-0") -> Some (-0.) | Some (`String "+Inf") -> Some Float.infinity | Some (`String "-Inf") -> Some Float.neg_infinity | Some v -> number v | None -> None in
        match (value, get "width") with Some v, Some (`Int ((32 | 64) as w)) -> Float (v, w) | _ -> raise (Error "a malformed float")
      else
        match (get "rune", get "text", get "bool", get "unit", get "data", get "resource") with
        | Some (`Int r), _, _, _, _, _ -> Rune r
        | _, Some (`String s), _, _, _, _ -> Text s
        | _, _, Some (`Bool b), _, _, _ -> Bool b
        | _, _, _, Some (`Bool true), _, _ -> Unit
        | _, _, _, _, Some (`String type_), _ when list "fields" <> None ->
            Data { type_; variant = (match get "variant" with Some (`String v) -> Some v | _ -> None); fields = List.map decode (Option.get (list "fields")) }
        | _ -> (
            match (list "array", list "list", list "map", list "set") with
            | Some a, _, _, _ -> Array (Array.of_list (List.map decode a))
            | _, Some l, _, _ -> List (List.map decode l)
            | _, _, Some m, _ -> Map (List.map (function `List [ `String k; key; v ] -> (k, (decode key, decode v)) | _ -> raise (Error "a malformed map entry")) m)
            | _, _, _, Some s -> Set (List.map (function `List [ `String k; v ] -> (k, decode v) | _ -> raise (Error "a malformed set entry")) s)
            | _ -> (
                match (get "resource", get "id") with
                | Some (`String "file"), Some (`Int id) -> Resource { resource = File; id }
                | Some (`String "foreign"), Some (`Int id) -> Resource { resource = Foreign; id }
                | _ -> raise (Error ("a malformed value: " ^ Yojson.Safe.to_string p)))))

(* Whether a value has a type: what a replayed result must satisfy before the program sees
   it. A replay log is input, so its values are checked like any other input. *)
let rec conforms (v : Value.t) (t : Types.t) =
  match (t, v) with
  | Prim n, _ when Types.is_integer n -> ( match (v, Types.integer_range n) with Int z, Some (lo, hi) -> Z.geq z lo && Z.leq z hi | Int _, None -> true | _ -> false)
  | Prim "f32", Float (f, 32) -> Float.is_nan f || Y3_text.Number_text.fround f = f
  | Prim "f64", Float (_, 64) -> true
  | Prim "Rune", Rune r -> r >= 0 && r <= 0x10ffff && not (r >= 0xd800 && r <= 0xdfff)
  | Prim "Text", Text _ | Prim "Bool", Bool _ | Prim "Unit", Unit -> true
  | Prim _, _ -> false
  | Array (e, n), Array a -> Array.length a = n && Array.for_all (fun x -> conforms x e) a
  | Slice e, Array a -> Array.for_all (fun x -> conforms x e) a
  | (Array _ | Slice _), _ -> false
  | Named (name, args), _ -> (
      match List.find_opt (fun d -> Types.def_name d = name) Types.builtin_defs with
      | None -> false
      | Some (Opaque _) -> (
          match (name, v, args) with
          | "File", Resource { resource = File; _ }, _ | "Foreign", Resource { resource = Foreign; _ }, _ -> true
          | "List", List l, [ e ] -> List.for_all (fun x -> conforms x e) l
          | _ -> false (* no effect returns a map or a set *))
      | Some def -> (
          match v with
          | Data d when d.type_ = name -> (
              let subst = List.combine (Types.def_params def) args in
              let fields =
                match def with
                | Product p -> if d.variant = None then Some (List.map (fun (f : Types.field) -> f.ftype) p.fields) else None
                | Sum s -> Option.map (fun (x : Types.variant) -> x.vfields) (List.find_opt (fun (x : Types.variant) -> Some x.vname = d.variant) s.variants)
                | Opaque _ -> None
              in
              match fields with
              | Some fs when List.length fs = List.length d.fields -> List.for_all2 (fun f x -> conforms x (Types.substitute subst f)) fs d.fields
              | _ -> false)
          | _ -> false))
  | _ -> true (* an open type variable: the checker left it unconstrained *)
