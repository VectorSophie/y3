(* The engine behind its C interface (y3_engine.h). *)

external is_cancelled : unit -> bool = "y3_is_cancelled" [@@noalloc]

let () =
  Y3_semantics.Cancel.poll := is_cancelled;
  Callback.register "y3_call" Y3_api.Api.handle_string
