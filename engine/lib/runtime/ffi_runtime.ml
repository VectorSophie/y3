(* Calls into foreign libraries (docs/spec/ffi.md): wasm32 C ABI modules run by the
   WebAssembly reference interpreter, each in a memory of its own. Nothing but scalars and
   borrowed buffers crosses; a pointer the library returns stays here, and the program
   holds an opaque handle on it.

   ponytail: the reference interpreter is built for exactness, not speed; a JIT (wasmtime's C
   API, or the browser's own engine) can replace [instantiate] and [invoke] if libraries
   do heavy work. *)

open Y3_semantics
module X = Wasm
module V = Wasm.Values

type handle = { library : string; address : int; mutable freed : bool }
type instance = { bytes : string; exports : (string * X.Instance.extern) list }

type t = {
  libraries : (string * Ffi.library) list;
  decls : (string * Ffi.decl) list;
  load : (string -> string option) option;
  instances : (string, instance) Hashtbl.t;
  handles : handle Dynarray.t;
  live : (string * int, int) Hashtbl.t;  (** library and address → handle id, while live *)
}

(* Runs foreign code so that a host can give up on it. The interpreter has no step to ask at,
   but it allocates at every one: a sample of those asks. *)
let interruptible f =
  let ask _ = Cancel.check (); None in
  let watch = Gc.Memprof.start ~sampling_rate:1e-5 ~callstack_size:0 { Gc.Memprof.null_tracker with alloc_minor = ask; alloc_major = ask } in
  Fun.protect ~finally:(fun () -> Gc.Memprof.stop (); Gc.Memprof.discard watch) f

let invoke f args = interruptible (fun () -> Wasm.Eval.invoke f args)

(* How deep foreign calls nest before the stack is exhausted. The interpreter walks its whole
   stack on every step, so runaway recursion takes seconds at 2,000 and minutes at 10,000;
   JavaScript engines allow about ten times this. *)
let () = X.Flags.budget := 1_000

let fault fmt = Fault.fault fmt
let create ?load libraries decls = { libraries; decls; load; instances = Hashtbl.create 4; handles = Dynarray.create (); live = Hashtbl.create 8 }

(* A pointer returned twice while live is one resource; after a free, the same address is a
   new handle and the old one stays dead. *)
let issue t library address =
  match Hashtbl.find_opt t.live (library, address) with
  | Some id -> id
  | None ->
      let id = Dynarray.length t.handles in
      Dynarray.add_last t.handles { library; address; freed = false };
      Hashtbl.replace t.live (library, address) id;
      id

let release t h = h.freed <- true; Hashtbl.remove t.live (h.library, h.address)

let instance t alias =
  match Hashtbl.find_opt t.instances alias with
  | Some i -> i
  | None ->
      let lib = match List.assoc_opt alias t.libraries with Some l -> l | None -> fault "no foreign library '%s'" alias in
      let bytes = match Option.bind t.load (fun f -> f lib.path) with Some b -> b | None -> fault "foreign library '%s' (%s) cannot be loaded by this host" alias lib.path in
      (* The bytes must be the ones the program was built against, and still match its declarations. *)
      if Y3_binary.Sha256.hex bytes <> lib.sha256 then fault "foreign library '%s' (%s) is not the library this program was built with: its sha256 differs" alias lib.path;
      (try Ffi.check_library bytes alias (List.filter_map (fun (_, (d : Ffi.decl)) -> if d.library = alias then Some d else None) t.decls) with Ffi.Error m -> fault "%s" m);
      let refuse m = fault "foreign library '%s' cannot be instantiated: %s" alias m in
      let inst =
        try
          let m = X.Decode.decode alias bytes in
          X.Valid.check_module m;
          interruptible (fun () -> X.Eval.init m [])
        with X.Decode.Code (_, m) | X.Valid.Invalid (_, m) | X.Eval.Link (_, m) | X.Eval.Trap (_, m) | X.Eval.Exhaustion (_, m) -> refuse m
      in
      let i = { bytes; exports = List.map (fun (n, e) -> (X.Utf8.encode n, e)) inst.exports } in
      Hashtbl.replace t.instances alias i;
      i

(* A trap in the words the JavaScript engines use, which are part of a FAULT's message. The
   reference interpreter words division and remainder alike, so the opcode decides. *)
let trap_text i (at : X.Source.region) message =
  let opcode = if at.left.column >= 0 && at.left.column < String.length i.bytes then Char.code i.bytes.[at.left.column] else 0 in
  match message with
  | "unreachable executed" -> "unreachable"
  | "out of bounds memory access" -> "memory access out of bounds"
  | "integer divide by zero" -> if List.mem opcode [ 0x6f; 0x70; 0x81; 0x82 ] then "remainder by zero" else "divide by zero"
  | "integer overflow" -> if opcode = 0x6d || opcode = 0x7f then "divide result unrepresentable" else "float unrepresentable in integer range"
  | "invalid conversion to integer" -> "float unrepresentable in integer range"
  | "indirect call type mismatch" -> "null function or function signature mismatch"
  | "out of bounds table access" -> "table index is out of bounds"
  | m when String.starts_with ~prefix:"undefined element" m -> "table index is out of bounds"
  | m when String.starts_with ~prefix:"uninitialized element" m -> "null function or function signature mismatch"
  | m -> m

let i32 n = V.Num (V.I32 (Int32.of_int n))
let unsigned n = Int32.to_int n land 0xffffffff

let to_wasm ty (v : Value.t) =
  match v with
  | Int z when ty = "i64" || ty = "u64" -> V.Num (V.I64 (Z.to_int64 (Z.signed_extract z 0 64)))
  | Int z -> i32 (Z.to_int (Z.signed_extract z 0 32))
  | Float (f, _) when ty = "f32" -> V.Num (V.F32 (X.F32.of_float f))
  | Float (f, _) -> V.Num (V.F64 (X.F64.of_float f))
  | Bool b -> i32 (if b then 1 else 0)
  | _ -> fault "a %s was expected at the FFI boundary" ty

(* A foreign result, checked against its declared type: a value outside it is the foreign
   code breaking its contract, never a Y3 value outside its type. *)
let from_wasm label ty raw : Value.t =
  match (ty, raw) with
  | "f32", V.F32 f -> Value.float ~width:32 (X.F32.to_float f)
  | "f64", V.F64 f -> Value.float (X.F64.to_float f)
  | "i64", V.I64 n -> Int (Z.of_int64 n)
  | "u64", V.I64 n -> Int (Z.extract (Z.of_int64 n) 0 64)
  | "u32", V.I32 n -> Int (Z.of_int (unsigned n))
  | "i32", V.I32 n -> Int (Z.of_int32 n)
  | "Bool", V.I32 0l -> Bool false
  | "Bool", V.I32 1l -> Bool true
  | _, V.I32 n -> (
      let n = Int32.to_int n in
      match List.assoc_opt ty [ ("i8", (-128, 127)); ("u8", (0, 255)); ("i16", (-32768, 32767)); ("u16", (0, 65535)) ] with
      | Some (lo, hi) when n >= lo && n <= hi -> Int (Z.of_int n)
      | _ -> fault "%s broke its declared ABI: it returned %d, which is not a %s" label n ty)
  | _ -> fault "%s broke its declared ABI: it returned a value of another type" label

let call t id (args : Value.t list) : Value.t =
  let d = match List.assoc_opt id t.decls with Some d -> d | None -> fault "no foreign function '%s'" id in
  let label = Printf.sprintf "외부 %s %s" d.library d.name in
  let supplied = List.length (List.filter (function Ffi.Out _ -> false | _ -> true) d.params) in
  if List.length args <> supplied then fault "%s takes %d argument(s), not %d" label supplied (List.length args);
  (* Handles first: nothing is allocated or called for a dead, foreign or forged pointer. *)
  let handle (v : Value.t) =
    match v with
    | Resource { resource = Foreign; id } ->
        if id < 0 || id >= Dynarray.length t.handles then fault "%s: Foreign pointer #%d was never issued" d.name id;
        let h = Dynarray.get t.handles id in
        if h.library <> d.library then fault "%s: Foreign pointer #%d belongs to library '%s', not '%s'" d.name id h.library d.library;
        if h.freed then fault "%s: Foreign pointer #%d was already freed" d.name id;
        h
    | _ -> fault "%s: a Foreign pointer was expected" d.name
  in
  let rec plan params args =
    match (params, args) with
    | Ffi.Out n :: ps, _ -> let step = `Out n in step :: plan ps args
    | p :: ps, v :: vs ->
        let step = match p with Ffi.Scalar ty -> `Scalar (ty, v) | Handle -> `Handle (handle v) | _ -> `Buffer v in
        step :: plan ps vs
    | _ -> []
  in
  let plan = plan d.params args in
  let i = instance t d.library in
  let func name = match List.assoc_opt name i.exports with Some (X.Instance.ExternFunc f) -> f | _ -> fault "%s: the library has no function '%s'" label name in
  let memory () = match List.assoc_opt "memory" i.exports with Some (X.Instance.ExternMemory m) -> m | _ -> fault "%s: the library has no memory" label in
  let borrowed = ref [] in
  (* Lends bytes for the call: copied into memory the library's own allocator gives. *)
  let lend bytes =
    let n = String.length bytes in
    let ptr = match invoke (func "y3_alloc") [ i32 n ] with [ V.Num (V.I32 p) ] -> unsigned p | _ -> 0 in
    let mem = memory () in
    if ptr = 0 || ptr + n > Int64.to_int (X.Memory.bound mem) then fault "%s: y3_alloc(%d) returned an unusable address %d" label n ptr;
    X.Memory.store_bytes mem (Int64.of_int ptr) bytes;
    borrowed := (ptr, n) :: !borrowed;
    (ptr, n)
  in
  let out = ref None in
  let raw, written =
    (* Every buffer is freed, the out-buffer included, whether the call returned or trapped. *)
    Fun.protect ~finally:(fun () -> List.iter (fun (ptr, n) -> ignore (invoke (func "y3_free") [ i32 ptr; i32 n ])) (List.rev !borrowed)) @@ fun () ->
    try
      let values =
        List.concat_map
          (function
            | `Scalar (ty, v) -> [ to_wasm ty v ]
            | `Handle h -> [ i32 h.address ]
            | `Buffer (Value.Text s) -> let ptr, n = lend s in [ i32 ptr; i32 n ]
            | `Buffer v ->
                let bytes = List.map (function Value.Int z -> Char.chr (Z.to_int z land 0xff) | _ -> '\000') (Option.value (Value.elements v) ~default:[]) in
                let ptr, n = lend (String.of_seq (List.to_seq bytes)) in
                [ i32 ptr; i32 n ]
            | `Out n -> let ptr, n = lend (String.make n '\000') in out := Some (ptr, n); [ i32 ptr; i32 n ])
          plan
      in
      let raw = invoke (func d.symbol) values in
      (raw, Option.map (fun (ptr, n) -> X.Memory.load_bytes (memory ()) (Int64.of_int ptr) n) !out)
    with
    | X.Eval.Trap (at, m) -> fault "%s trapped in foreign code: %s" label (trap_text i at m)
    | X.Eval.Exhaustion _ | Stack_overflow -> fault "%s trapped in foreign code: Maximum call stack size exceeded" label
  in
  if d.frees then List.iter (function `Handle h -> release t h | _ -> ()) plan;
  match (d.result, raw, written) with
  | Unit_result, _, _ -> Unit
  | Scalar_result ty, [ V.Num n ], _ -> from_wasm label ty n
  | Handle_result, [ V.Num (V.I32 p) ], _ ->
      if p = 0l then fault "%s returned a null pointer where a Foreign pointer was declared" label;
      Resource { resource = Foreign; id = issue t d.library (unsigned p) }
  | Out_result _, _, Some bytes -> Array (Array.init (String.length bytes) (fun k -> Value.Int (Z.of_int (Char.code bytes.[k]))))
  | _ -> fault "%s broke its declared ABI: it returned a value of another type" label
