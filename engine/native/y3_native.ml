(* The engine behind its C interface (y3_engine.h). *)

external is_cancelled : unit -> bool = "y3_is_cancelled" [@@noalloc]

let call request =
  try Y3_api.Api.handle_string request with
  | Y3_semantics.Cancel.Cancelled -> {|{"cancelled":true}|}
  | Stack_overflow -> {|{"error":"the engine ran out of stack"}|}
  | Out_of_memory -> {|{"error":"the engine ran out of memory"}|}
  | e -> Y3_json.Json.(to_text (obj [ ("error", str (Printexc.to_string e)) ]))

let () =
  Y3_semantics.Cancel.poll := is_cancelled;
  Callback.register "y3_call" call
