(* The WebAssembly backend (docs/internals/wasm.md). Verified Y3BC becomes one WebAssembly
   function, `step(block) → block`: the blocks of every step, dispatched by a br_table, with
   the registers as externref locals and branches inside a step as wasm control flow.
   Everything semantic is an import from the runtime core (one per kind of MIR operation,
   and the terminator tests): Y3 values are opaque references, never wasm numbers, so wasm
   arithmetic and traps cannot become Y3 semantics.

   A .wasm artifact carries its Y3BC in the custom section "y3bc". Loading verifies that
   bytecode, compiles it again and requires the same bytes: the code is never trusted on its
   own. *)

module W = Y3_binary.Wasm_binary
module C = Y3_runtime.Core
module X = Wasm

let section = "y3bc"

exception Error of string

(* ---- Compiling. *)

let local_get i = 0x20 :: W.lebi i
let local_set i = 0x21 :: W.lebi i
let i32 n = 0x41 :: W.lebi ~signed:true n
let call f = 0x10 :: W.lebi f
let br depth = 0x0c :: W.lebi depth

(* The kinds of operation a program uses, in import order. *)
let kinds_of (blocks : Mir.block array) =
  List.sort_uniq String.compare (List.concat_map (fun (b : Mir.block) -> List.map Bytecode.op_name b.ops) (Array.to_list blocks))

let compile (loaded : Bytecode.loaded) artifact =
  let { Executable.blocks; registers; _ } = loaded.executable in
  let kinds = kinds_of blocks in
  let import name params results = ("y3", name, { W.params; results }) in
  let imports_ =
    [ import "arg" [ W.Externref ] [] (* 0: hand a register to the next operation *);
      import "bound" [ I32 ] [ Externref ] (* 1: a pattern binding of the last test *);
      import "test" [ I32 ] [ I32 ] (* 2: a block's terminator test *);
      import "truth" [] [ I32 ] (* 3: an `if` condition *) ]
    @ List.map (fun k -> import ("op_" ^ k) [ W.I32 ] [ W.Externref ]) kinds
  in
  let op_index = List.mapi (fun i k -> (k, 4 + i)) kinds in
  let reg r = r + 1 (* local 0 is the block to start at *) in
  let n = Array.length blocks in
  let code = Dynarray.create () in
  let put = Dynarray.append_list code in
  put [ 0x03; 0x40 ] (* loop $dispatch *);
  for _ = 0 to n do put [ 0x02; 0x40 ] done (* block $b(n-1) … $b0, $bad *);
  put (local_get 0);
  put (0x0e :: W.lebi n) (* br_table *);
  for k = 1 to n do put (W.lebi k) done;
  put (W.lebi 0);
  put [ 0x0b; 0x00 ] (* end $bad: no such block *);
  let instruction = ref 0 in
  Array.iteri
    (fun k (b : Mir.block) ->
      put [ 0x0b ] (* end $bk: block k's code follows *);
      let push = List.iter (fun r -> put (local_get (reg r)); put (call 0)) in
      List.iter
        (fun o ->
          push (Mir.reads o);
          put (i32 !instruction);
          put (call (List.assoc (Bytecode.op_name o) op_index));
          put (match Mir.dst o with Some d -> local_set (reg d) | None -> [ 0x1a ] (* drop *));
          (match o with Mir.Test { binds; _ } -> List.iteri (fun j (_, r) -> put (i32 j); put (call 1); put (local_set (reg r))) binds | _ -> ());
          incr instruction)
        b.ops;
      let dispatch () = put (local_set 0); put (br (n - 1 - k)) in
      let select then_ otherwise condition = put (i32 then_); put (i32 otherwise); put condition; put [ 0x1b ]; dispatch () in
      match b.terminator with
      | Branch t -> push (Mir.terminator_reads b.terminator); select t.then_ t.otherwise (i32 b.id @ call 2)
      | If t -> push [ t.cond ]; select t.then_ t.otherwise (call 3)
      | Goto target -> put (i32 target); dispatch ()
      | Unreachable _ -> put [ 0x00 ]
      | Edge _ | Back _ | Call _ | Return _ ->
          (* The step leaves its node: hand over what the terminator reads, return the block. *)
          push (Mir.terminator_reads b.terminator);
          put (i32 b.id);
          put [ 0x0f ])
    blocks;
  put [ 0x0b; 0x00 ] (* end loop; never reached *);
  let step = { W.type_ = { params = [ I32 ]; results = [ I32 ] }; locals = List.init registers (fun _ -> W.Externref); body = Dynarray.to_list code; export = Some "step" } in
  W.encode_module { W.empty_module with imports_; functions = [ step ]; custom = [ (section, artifact) ] }

(* ---- Artifacts. *)

type t = { loaded : Bytecode.loaded; artifact : string; bytes : string }

(* Reads a .wasm artifact: its bytecode is verified like any .y3b, and its code must be
   exactly the compilation of that bytecode. *)
let load bytes =
  let artifact =
    match W.read_custom_section bytes section with
    | Some a -> a
    | None -> raise (Error (Printf.sprintf "not a Y3 WebAssembly artifact: no '%s' section" section))
    | exception W.Format_error m -> raise (Error m)
  in
  let loaded = try Bytecode.load_text artifact with Bytecode.Error m -> raise (Error ("its bytecode is invalid: " ^ m)) in
  if compile loaded artifact <> bytes then raise (Error "its WebAssembly code is not the compilation of its bytecode: rebuild it with 'y3 build --target wasm'");
  { loaded; artifact; bytes }

(* ---- Running. The module holds only control flow and registers: each operation runs through
   [Vm.execute], and the run loop is the VM's own. *)

type X.Values.ref_ += Y3 of C.value

let () =
  let known = !X.Values.type_of_ref' and shown = !X.Values.string_of_ref' in
  (X.Values.type_of_ref' := function Y3 _ -> X.Types.ExternRefType | r -> known r);
  X.Values.string_of_ref' := function Y3 _ -> "y3" | r -> shown r

let null = X.Values.(Ref (NullRef X.Types.ExternRefType))
let reference = function Some v -> X.Values.Ref (Y3 v) | None -> null
let int n = X.Values.(Num (I32 (Int32.of_int n)))

let stepper bytes (exe : Executable.t) rt : Vm.stepper =
  let table = Array.of_list (List.concat_map (fun (b : Mir.block) -> b.ops) (Array.to_list exe.blocks)) in
  let handed = ref [] (* registers handed over by `arg` for the next operation; newest first *) and bindings = ref [] in
  (* The values handed over, by register: exactly the registers the operation reads. *)
  let take regs what =
    let values = List.rev !handed in
    handed := [];
    if List.length values <> List.length regs then Vm.error "%s was handed %d registers, not %d" what (List.length values) (List.length regs);
    let by_reg = List.combine regs values in
    fun r -> match List.assoc_opt r by_reg with Some v -> v | None -> Vm.error "%s reads r%d, which was not handed over" what r
  in
  let op kind ins =
    let o = if ins >= 0 && ins < Array.length table then table.(ins) else Vm.error "instruction %d does not exist" ins in
    if Bytecode.op_name o <> kind then Vm.error "instruction %d is not a '%s'" ins kind;
    let read = take (Mir.reads o) ("'" ^ kind ^ "'") in
    let written = Hashtbl.create 4 in
    Vm.execute rt { read; write = Hashtbl.replace written } o;
    (match o with Test { binds; _ } -> bindings := List.map (fun (_, r) -> Hashtbl.find_opt written r) binds | _ -> ());
    Option.bind (Mir.dst o) (Hashtbl.find_opt written)
  in
  let host name : X.Values.value list -> X.Values.value list =
   fun args ->
    match (name, args) with
    | "arg", [ Ref (Y3 v) ] -> handed := v :: !handed; []
    | "arg", _ -> Vm.error "a register is read before it is written"
    | "bound", [ Num (I32 j) ] -> [ reference (Option.join (List.nth_opt !bindings (Int32.to_int j))) ]
    | "test", [ Num (I32 id) ] -> (
        match (Vm.block exe (Int32.to_int id)).terminator with
        | Branch t as terminator -> [ int (Bool.to_int (Vm.test rt (take (Mir.terminator_reads terminator) "a test") t.test)) ]
        | _ -> Vm.error "block b%ld does not end in a test" id)
    | "truth", [] -> ( match !handed with [ v ] -> handed := []; [ int (Bool.to_int (Vm.truth v)) ] | _ -> Vm.error "a branch condition was not handed over")
    | _, [ Num (I32 ins) ] when String.starts_with ~prefix:"op_" name -> [ reference (op (String.sub name 3 (String.length name - 3)) (Int32.to_int ins)) ]
    | _ -> Vm.error "a malformed call to '%s'" name
  in
  let step =
    let m = X.Decode.decode "y3" bytes in
    X.Valid.check_module m;
    let extern im =
      match X.Ast.import_type m im with
      | X.Types.ExternFuncType ty -> X.Instance.ExternFunc (X.Func.alloc_host ty (host (X.Utf8.encode im.it.X.Ast.item_name)))
      | _ -> Vm.error "an import that is not a function"
    in
    let inst = X.Eval.init m (List.map extern m.it.imports) in
    match inst.exports with [ (_, X.Instance.ExternFunc f) ] -> f | _ -> Vm.error "the module has no step function"
  in
  fun first ->
    handed := [];
    match X.Eval.invoke step [ int first ] with
    | [ Num (I32 exit) ] -> let b = Vm.block exe (Int32.to_int exit) in (b, take (Mir.terminator_reads b.terminator) "a terminator")
    | _ -> Vm.error "the step did not say where it left"
    | exception X.Eval.Trap (_, m) -> Vm.error "the module trapped: %s" m

let run ?max_steps ?host ?replay t = Vm.run_with (stepper t.bytes) ?max_steps ?host ?replay t.loaded
