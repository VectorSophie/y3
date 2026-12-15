(* A small WebAssembly binary reader and writer (core 1.0 + reference types), shared by the
   FFI (a foreign library's real export signatures, docs/spec/ffi.md), the wasm backend
   (docs/internals/wasm.md) and tests that assemble tiny libraries by hand. *)

type valtype = I32 | I64 | F32 | F64 | Externref
type functype = { params : valtype list; results : valtype list }

let code = function I32 -> 0x7f | I64 -> 0x7e | F32 -> 0x7d | F64 -> 0x7c | Externref -> 0x6f
let valtype_of_code = function 0x7f -> Some I32 | 0x7e -> Some I64 | 0x7d -> Some F32 | 0x7c -> Some F64 | 0x6f -> Some Externref | _ -> None
let valtype_name = function I32 -> "i32" | I64 -> "i64" | F32 -> "f32" | F64 -> "f64" | Externref -> "externref"

exception Format_error of string

type export = Func of functype | Memory | Table | Global
type interface = { imports : (string * string * int) list  (** module, name, kind *); exports : (string * export) list  (** in order *) }

let fail m = raise (Format_error ("not a valid WebAssembly module: " ^ m))
let has_header b = String.length b >= 8 && String.sub b 0 4 = "\000asm"

(* Just what a foreign library's interface needs. *)
let read_interface (bytes : string) =
  let at = ref 0 and n = String.length bytes in
  let byte () = if !at < n then (let c = Char.code bytes.[!at] in incr at; c) else fail "unexpected end" in
  let u32 () =
    let rec go result shift = if shift >= 35 then fail "bad LEB128" else let b = byte () in let result = result lor ((b land 0x7f) lsl shift) in if b land 0x80 = 0 then result land 0xffffffff else go result (shift + 7) in
    go 0 0
  in
  let name () =
    let len = u32 () in
    if !at + len > n then fail "unexpected end";
    let s = String.sub bytes !at len in
    if not (String.is_valid_utf_8 s) then fail "a name is not valid UTF-8";
    at := !at + len;
    s
  in
  let valtype () = match valtype_of_code (byte ()) with Some v -> v | None -> fail "unknown value type" in
  let limits () = let flag = byte () in ignore (u32 ()); if flag land 1 <> 0 then ignore (u32 ()) in
  if not (has_header bytes) then fail "no \\0asm header";
  at := 8;
  let types = ref [||] and funcs = ref [] and imports = ref [] and exports = ref [] in
  let replace k v = exports := (k, v) :: List.remove_assoc k !exports in
  while !at < n do
    let id = byte () in
    let size = u32 () in
    let end_ = !at + size in
    if end_ > n then fail "a section runs past the end";
    (match id with
    | 1 ->
        for _ = 1 to u32 () do
          if byte () <> 0x60 then fail "a type is not a function type";
          let params = List.init (u32 ()) (fun _ -> valtype ()) in
          let results = List.init (u32 ()) (fun _ -> valtype ()) in
          types := Array.append !types [| { params; results } |]
        done
    | 2 ->
        for _ = 1 to u32 () do
          let m = name () in
          let field = name () in
          let kind = byte () in
          imports := (m, field, kind) :: !imports;
          match kind with
          | 0 -> funcs := !funcs @ [ u32 () ]
          | 1 -> ignore (byte ()); limits ()
          | 2 -> limits ()
          | 3 -> ignore (valtype ()); ignore (byte ())
          | _ -> fail "unknown import kind"
        done
    | 3 -> for _ = 1 to u32 () do funcs := !funcs @ [ u32 () ] done
    | 7 ->
        for _ = 1 to u32 () do
          let field = name () in
          let kind = byte () in
          let index = u32 () in
          if kind = 0 then
            match List.nth_opt !funcs index with
            | Some t when t < Array.length !types -> replace field (Func !types.(t))
            | _ -> fail (Printf.sprintf "export '%s' names no function" field)
          else replace field (match kind with 2 -> Memory | 1 -> Table | _ -> Global)
        done
    | _ -> ());
    at := end_
  done;
  { imports = List.rev !imports; exports = List.rev !exports }

let same_type a b = a = b
let format_functype t = Printf.sprintf "(%s) → (%s)" (String.concat ", " (List.map valtype_name t.params)) (String.concat ", " (List.map valtype_name t.results))

(* ---- Writing. *)

let leb ?(signed = false) (v : Z.t) =
  let rec go v acc =
    let b = Z.to_int (Z.logand v (Z.of_int 0x7f)) in
    let v = Z.shift_right v 7 in
    let finished = if signed then (Z.equal v Z.zero && b land 0x40 = 0) || (Z.equal v Z.minus_one && b land 0x40 <> 0) else Z.equal v Z.zero in
    if finished then List.rev (b :: acc) else go v ((b lor 0x80) :: acc)
  in
  go v []

let lebi ?signed n = leb ?signed (Z.of_int n)
let str s = lebi (String.length s) @ List.init (String.length s) (fun i -> Char.code s.[i])
let vec items = lebi (List.length items) @ List.concat items
let section id body = if body = [] then [] else (id :: lebi (List.length body)) @ body

type funcdef = { type_ : functype; locals : valtype list; body : int list  (** without the final end *); export : string option }

type moduledef = {
  imports_ : (string * string * functype) list;
  memory : (int * string option) option;  (** pages, export *)
  globals : (valtype * bool * int list) list;  (** type, mutable, init *)
  functions : funcdef list;
  data : (int * int list) list;
  custom : (string * string) list;
}

let empty_module = { imports_ = []; memory = None; globals = []; functions = []; data = []; custom = [] }

(* Function indices: imports first, then [functions] in order. *)
let encode_module def =
  let types = ref [] in
  let type_index t =
    match List.find_index (( = ) t) !types with Some i -> i | None -> types := !types @ [ t ]; List.length !types - 1
  in
  let imports = List.map (fun (m, n, t) -> str m @ str n @ (0 :: lebi (type_index t))) def.imports_ in
  let funcs = List.map (fun f -> lebi (type_index f.type_)) def.functions in
  let n_imports = List.length imports in
  let exports = List.concat (List.mapi (fun i f -> match f.export with Some e -> [ str e @ (0 :: lebi (n_imports + i)) ] | None -> []) def.functions) in
  let exports = match def.memory with Some (_, Some e) -> exports @ [ str e @ [ 2; 0 ] ] | _ -> exports in
  let code_ =
    List.map
      (fun f ->
        let runs = List.fold_left (fun runs l -> match runs with (n, t) :: rest when t = code l -> (n + 1, t) :: rest | _ -> (1, code l) :: runs) [] f.locals |> List.rev in
        let body = vec (List.map (fun (n, t) -> lebi n @ [ t ]) runs) @ f.body @ [ 0x0b ] in
        lebi (List.length body) @ body)
      def.functions
  in
  let type_sec = vec (List.map (fun t -> (0x60 :: vec (List.map (fun p -> [ code p ]) t.params)) @ vec (List.map (fun r -> [ code r ]) t.results)) !types) in
  let bytes =
    [ 0x00; 0x61; 0x73; 0x6d; 0x01; 0x00; 0x00; 0x00 ]
    @ section 1 (if !types <> [] then type_sec else [])
    @ section 2 (if imports <> [] then vec imports else [])
    @ section 3 (if funcs <> [] then vec funcs else [])
    @ section 5 (match def.memory with Some (pages, _) -> vec [ 0x00 :: lebi pages ] | None -> [])
    @ section 6 (if def.globals <> [] then vec (List.map (fun (t, m, init) -> (code t :: (if m then 1 else 0) :: init) @ [ 0x0b ]) def.globals) else [])
    @ section 7 (if exports <> [] then vec exports else [])
    @ section 10 (if code_ <> [] then vec code_ else [])
    @ section 11 (if def.data <> [] then vec (List.map (fun (off, b) -> ([ 0x00; 0x41 ] @ lebi ~signed:true off @ [ 0x0b ]) @ lebi (List.length b) @ b) def.data) else [])
    @ List.concat_map (fun (name, b) -> section 0 (str name @ List.init (String.length b) (fun i -> Char.code b.[i]))) def.custom
  in
  String.init (List.length bytes) (fun i -> Char.chr (List.nth bytes i))

(* The contents of a module's custom section, or [None]. *)
let read_custom_section (bytes : string) name =
  if not (has_header bytes) then None
  else begin
    let at = ref 8 and n = String.length bytes in
    let u32 () =
      let rec go result shift =
        if shift >= 35 then fail "bad LEB128"
        else if !at >= n then fail "unexpected end"
        else let b = Char.code bytes.[!at] in incr at; let result = result lor ((b land 0x7f) lsl shift) in if b land 0x80 = 0 then result else go result (shift + 7)
      in
      go 0 0
    in
    let found = ref None in
    while !found = None && !at < n do
      let id = Char.code bytes.[!at] in
      incr at;
      let size = u32 () in
      let end_ = !at + size in
      if end_ > n then fail "a section runs past the end";
      if id = 0 then begin
        let len = u32 () in
        if String.sub bytes !at (min len (n - !at)) = name then found := Some (String.sub bytes (!at + len) (end_ - !at - len))
      end;
      at := end_
    done;
    !found
  end
