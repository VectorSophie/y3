(* Built-in callables, reached through the colon-call syntax [이름공간 이름: 인자, …]. They go
   through the same stages as a callable plane: name resolution, signature instantiation,
   type checking, execution. Each has a stable id (std.io.println) and a Korean spelling
   (표준 줄출력). Three kinds:
   - pure: a function of concrete values (and their types, which checked arithmetic needs);
   - output: stdout, the one effect whose argument may still be symbolic;
   - effect: everything else outside the program (stdin, files, clocks), run through the
     host with concrete arguments, committed when it runs. *)

type bound = Kind of Types.kind | Key

type signature = {
  type_params : string list;
  bounds : (string * bound) list;
  params : Types.t list;
  rest : [ `Same | `Any ] option;  (** further arguments: all T, or of any types *)
  result : Types.t;
}

(* The resolved types of one call. *)
type types = { args : Types.t list; result_type : Types.t }
type file = { path : string; mutable open_ : bool }
type context = { host : Host.t; files : (int, file) Hashtbl.t }

type body =
  | Pure of (Value.t list -> types -> Value.t)
  | Output of bool  (** with a newline *)
  | Effect of {
      perform : Value.t list -> context -> types -> Value.t;
      capability : Host.capability;
      denied : (unit -> Value.t) option;  (** the ordinary error when the host denies it (else FAULT) *)
      redact : bool;  (** keep the result out of the event's debug text *)
    }

type t = { id : string; namespace : string; name : string; signature : signature; body : body }
