(* y3-engine serve: one JSON request per line on stdin, one answer per line on stdout. *)
let () =
  set_binary_mode_in stdin true;
  set_binary_mode_out stdout true;
  match Sys.argv with
  | [| _; "serve" |] ->
      (try
         while true do
           print_string (Y3_api.Api.handle_string (input_line stdin));
           print_char '\n';
           flush stdout
         done
       with End_of_file -> ())
  | [| _; "ops" |] -> List.iter print_endline (Y3_api.Api.ops ())
  | _ -> prerr_endline "usage: y3-engine serve | ops"; exit 64
