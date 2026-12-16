(* How long things take: dune exec tests/bench.exe [name…]. Each is run for at least a
   second and nine times; the median, and the middle half of the runs, in milliseconds. *)

let ask op fields =
  match Y3_api.Api.handle (`Assoc (("op", `String op) :: fields)) with
  | `Assoc [ ("result", r) ] -> r
  | other -> failwith (Yojson.Safe.to_string other)

let lines l = "⟦\n" ^ String.concat "" (List.map (fun s -> "[" ^ s ^ "]\n") l) ^ "⟧\n"
let p = Printf.sprintf
let range n f = List.init n f

(* Counts to [n] in a loop of three sentences. *)
let count n = lines [ "x는 0i64이다."; "여기가 처음이다."; "x에 1i64를 더한다."; p "x가 %di64가 아니면 끝은 처음이다." n; "끝이다." ]
let powers n = lines [ "x는 1bigint이다."; "i는 0i64이다."; "여기가 처음이다."; "x는 x 곱하기 1234567bigint이다."; "i에 1i64를 더한다."; p "i가 %di64가 아니면 끝은 처음이다." n; "끝이다." ]

(* [n] unknowns, each tied to the next, and only the last known. *)
let chain n =
  lines
    (range n (p "x%d는 미정이다.")
    @ range (n - 1) (fun i -> p "x%d는 x%d 더하기 1이었다." i (i + 1))
    @ [ p "x%d는 5였다." (n - 1); "x0을 말한다."; "끝이다." ])

(* [n] unknowns in equations of three terms: nothing is known until the last. *)
let woven n =
  lines
    (range n (p "x%d는 미정이다.")
    @ range (n - 2) (fun i -> p "x%d는 x%d 더하기 x%d 곱하기 2였다." i (i + 1) (i + 2))
    @ [ p "x%d는 7이었다." (n - 1); p "x%d는 7이었다." (n - 2); "x0을 말한다."; "끝이다." ])

let wide n = lines (range n (fun i -> p "x%d는 %d 더하기 %d이다." i i (i * 7)) @ [ "끝이다." ])

let compile source =
  let loaded = Y3_container.Document.load source in
  match Y3_semantics.Program.compile_program (Option.get loaded.ast) (Option.get loaded.space) with
  | Some q, _ -> (q, Option.get loaded.manifest)
  | None, d -> failwith (String.concat "; " (List.map (fun (d : Y3_syntax.Diagnostic.t) -> d.message) d))

let halted (r : Y3_runtime.Core.result) = match fst r.outcome with Machine (Halt _) -> () | _ -> failwith "it did not halt"
let max_steps = 100_000_000
let interpret source = let q, m = compile source in fun () -> halted (Y3_runtime.Interpreter.run ~max_steps q m)
let machine source = let q, m = compile source in let b = Y3_compiler.Bytecode.load_text (Y3_compiler.Bytecode.build q m ~module_:"bench") in fun () -> halted (Y3_compiler.Vm.run ~max_steps b)

let read path = In_channel.with_open_bin path In_channel.input_all

let benches =
  [ ("compile 1,000 sentences", fun () -> let s = wide 1000 in fun () -> ignore (ask "compileArtifact" [ ("source", `String s) ]));
    ("view the lighthouse", fun () -> let s = read "examples/space/lighthouse.y3" in fun () -> ignore (ask "view" [ ("source", `String s) ]));
    ("view 1,000 sentences", fun () -> let s = wide 1000 in fun () -> ignore (ask "view" [ ("source", `String s) ]));
    ("interpreter, 150,000 steps", fun () -> interpret (count 50_000));
    ("VM, 150,000 steps", fun () -> machine (count 50_000));
    ("integers up to 100,000 bits", fun () -> interpret (powers 5_000));
    ("solver, a chain of 50", fun () -> interpret (chain 50));
    ("solver, a chain of 200", fun () -> interpret (chain 200));
    ("solver, a weave of 50", fun () -> interpret (woven 50));
    ("solver, a weave of 100", fun () -> interpret (woven 100)) ]

let () =
  let wanted = List.tl (Array.to_list Sys.argv) in
  let chosen (name, _) = wanted = [] || List.exists (fun w -> Y3_text.Unicode.index_of ~sub:w name <> None) wanted in
  List.iter
    (fun (name, make) ->
      let f = make () in
      let time () = let t = Unix.gettimeofday () in f (); (Unix.gettimeofday () -. t) *. 1000. in
      ignore (time ());
      let start = Unix.gettimeofday () in
      let rec sample n acc = if n >= 9 && Unix.gettimeofday () -. start > 1. then acc else sample (n + 1) (time () :: acc) in
      let runs = Array.of_list (List.sort compare (sample 0 [])) in
      let n = Array.length runs in
      Printf.printf "%-28s %9.2f   %.2f – %.2f   (%d runs)\n%!" name runs.(n / 2) runs.(n / 4) runs.(3 * n / 4) n)
    (List.filter chosen benches)
