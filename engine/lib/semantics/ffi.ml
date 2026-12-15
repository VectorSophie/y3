(* Foreign declarations (docs/spec/ffi.md). A foreign library is a WebAssembly module
   following the wasm32 C ABI, instantiated with no imports. An 외부 declaration states one
   exported function's signature in FFI types; this maps them to Y3 types and wasm types
   and checks them against the library. Calls run in the runtime. *)

module W = Y3_binary.Wasm_binary

let scalars = [ "i8"; "i16"; "i32"; "u8"; "u16"; "u32"; "i64"; "u64"; "f32"; "f64"; "Bool" ]

type param =
  | Scalar of string
  | Text  (** UTF-8, borrowed for the call: (pointer, byte length) *)
  | Bytes of int option  (** [u8; N] or []u8, borrowed *)
  | Handle  (** a Foreign pointer the library returned earlier *)
  | Out of int  (** a zeroed N-byte buffer whose bytes are the result *)

type result = Unit_result | Scalar_result of string | Handle_result | Out_result of int

type decl = {
  id : string;  (** "<library alias>.<name>" *)
  library : string;
  name : string;
  symbol : string;
  params : param list;  (** in C order, out-buffers included *)
  result : result;
  pure : bool;  (** 순수: no effect barrier, no event *)
  frees : bool;  (** 해제: frees its handle argument *)
}

type library = { alias : string; path : string; sha256 : string }

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt
let foreign_type = Types.named "Foreign" []
let scalar_type s = if s = "Bool" then Types.bool else Types.Prim s
let u8 = Types.Prim "u8"

(* The Y3 parameter types a call supplies (out-buffers are not supplied) and its result. *)
let y3_signature d =
  let params =
    List.filter_map
      (function
        | Scalar s -> Some (scalar_type s)
        | Text -> Some Types.text
        | Bytes None -> Some (Types.Slice u8)
        | Bytes (Some n) -> Some (Types.Array (u8, n))
        | Handle -> Some foreign_type
        | Out _ -> None)
      d.params
  in
  let result = match d.result with Unit_result -> Types.unit | Scalar_result s -> scalar_type s | Handle_result -> foreign_type | Out_result n -> Types.Array (u8, n) in
  (params, result)

let val_of s = match s with "i64" | "u64" -> W.I64 | "f32" -> W.F32 | "f64" -> W.F64 | _ -> W.I32

(* The export's wasm32 C ABI type: what the library must actually export. *)
let wasm_signature d : W.functype =
  { params = List.concat_map (function Scalar s -> [ val_of s ] | Handle -> [ W.I32 ] | _ -> [ W.I32; W.I32 ]) d.params;
    results = (match d.result with Scalar_result s -> [ val_of s ] | Handle_result -> [ W.I32 ] | _ -> []) }

let borrows d = List.exists (function Text | Bytes _ | Out _ -> true | _ -> false) d.params

let is_c_symbol s =
  s <> "" && (match s.[0] with 'A' .. 'Z' | 'a' .. 'z' | '_' -> true | _ -> false) && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) s

(* A declaration's own rules, independent of any library. The compiler checks them, and so
   does the bytecode loader: an artifact is not trusted to have been compiled. *)
let check_decl d =
  let fail m = error "외부 %s %s: %s" d.library d.name m in
  let outs = List.filter_map (function Out n -> Some n | _ -> None) d.params in
  if List.length outs > 1 then fail "at most one parameter is an out-buffer";
  (match (outs, d.result) with
  | n :: _, Out_result m when n = m -> ()
  | n :: _, _ -> fail (Printf.sprintf "an out-buffer [u8; %d] is the call's result: declare '→ [u8; %d]'" n n)
  | [], Out_result _ -> fail "a [u8; N] result needs an out-buffer parameter ('이름: 출력 [u8; N]')"
  | [], _ -> ());
  List.iter
    (function
      | Bytes (Some n) | Out n when n < 0 || n > 1 lsl 20 -> fail "a buffer is at most 1 MiB"
      | Scalar s when not (List.mem s scalars) -> fail (Printf.sprintf "'%s' does not cross the FFI boundary" s)
      | _ -> ())
    d.params;
  (match d.result with Scalar_result s when not (List.mem s scalars) -> fail (Printf.sprintf "'%s' does not cross the FFI boundary" s) | _ -> ());
  let handles = List.length (List.filter (( = ) Handle) d.params) in
  if d.pure && (d.frees || d.result = Handle_result || handles > 0) then fail "a 순수 (pure) function cannot take, return or free a Foreign pointer: pointers are state";
  if d.frees && handles = 0 then fail "a 해제 (free) function takes the Foreign pointer it frees";
  if d.frees && handles > 1 then fail (Printf.sprintf "a 해제 (free) function takes exactly one Foreign pointer, not %d: which one it frees would be ambiguous" handles);
  if d.frees && d.result = Handle_result then fail "a 해제 (free) function cannot return a pointer";
  if not (is_c_symbol d.symbol) then fail (Printf.sprintf "'%s' is not a C symbol" d.symbol)

let alloc : W.functype = { params = [ I32 ]; results = [ I32 ] }
let free : W.functype = { params = [ I32; I32 ]; results = [] }

(* A library's bytes against the declarations that use it: no imports, every symbol exported
   with exactly the declared wasm type, and the allocator when buffers cross. *)
let check_library bytes alias decls =
  let iface = try W.read_interface bytes with W.Format_error m -> error "foreign library '%s' is %s" alias m in
  (match iface.imports with (m, n, _) :: _ -> error "foreign library '%s' imports '%s.%s': a foreign library is instantiated with no imports" alias m n | [] -> ());
  let fn name = match List.assoc_opt name iface.exports with Some (W.Func t) -> Some t | _ -> None in
  List.iter
    (fun d ->
      match fn d.symbol with
      | None -> error "foreign library '%s' has no exported function '%s' (외부 %s %s)" alias d.symbol alias d.name
      | Some actual ->
          let want = wasm_signature d in
          if actual <> want then error "외부 %s %s: '%s' has type %s in the library, but the declaration needs %s" alias d.name d.symbol (W.format_functype actual) (W.format_functype want))
    decls;
  if List.exists borrows decls && not (fn "y3_alloc" = Some alloc && fn "y3_free" = Some free && List.assoc_opt "memory" iface.exports = Some W.Memory) then
    error "foreign library '%s' takes buffers, so it must export 'memory', 'y3_alloc(i32) → i32' and 'y3_free(i32, i32)'" alias
