(* The engine against its own past: corpus.txt holds 75,000 requests and a digest of each
   answer, frozen when a second, independent implementation gave the same ones
   (docs/internals/engine-migration.md). A difference is a change in what Y3 does.

   One case in [every] runs by default; Y3_TEST=all runs them all. After a change that is
   meant, Y3_BLESS=1 writes the file anew: read its diff.

   The file has a line for each long string, as what differs from the one before (bytes kept
   from its start, bytes kept from its end, and the middle), and a line for each case: the
   digest, and the request with {"$": n} for the nth string. *)

module Json = Y3_json.Json

let file = Sys.argv.(1)
let every = if Sys.getenv_opt "Y3_TEST" = Some "all" then 1 else 10
let bless = Sys.getenv_opt "Y3_BLESS" <> None

(* Identities begin with a part made up for each session: it is not compared. *)
let without_ids s =
  let b = Buffer.create (String.length s) and n = String.length s in
  let word c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') in
  let rec all p i stop = i >= stop || (p s.[i] && all p (i + 1) stop) in
  let rec digits i = if i < n && s.[i] >= '0' && s.[i] <= '9' then digits (i + 1) else i in
  let rec go i =
    if i < n then
      if i + 10 <= n && s.[i + 1] = ':' && s.[i + 8] = '.' && String.contains "cpnd" s.[i] && all word (i + 2) (i + 8) && digits (i + 9) > i + 9 then (
        Buffer.add_string b "ID";
        go (digits (i + 9)))
      else (
        Buffer.add_char b s.[i];
        go (i + 1))
  in
  go 0;
  Buffer.contents b

let digest answer = String.sub (Digest.to_hex (Digest.string (without_ids answer))) 0 12

let () =
  let strings = ref (Array.make 1024 "") and known = ref 0 in
  let remember s =
    if !known = Array.length !strings then strings := Array.append !strings (Array.make !known "");
    !strings.(!known) <- s;
    incr known
  in
  let rec whole : Json.t -> Json.t = function
    | `Assoc [ ("$", `Int n) ] -> `String !strings.(n)
    | `Assoc fields -> `Assoc (List.map (fun (k, v) -> (k, whole v)) fields)
    | `List l -> `List (List.map whole l)
    | v -> v
  in
  let ran = ref 0 and cases = ref 0 and wrong = ref 0 in
  let out = Buffer.create 1024 in
  let check line wanted request =
    let asked = whole request in
    let answer = Y3_api.Api.handle_string (Yojson.Safe.to_string asked) in
    incr ran;
    let got = digest answer in
    if got = wanted then line
    else begin
      incr wrong;
      let cut s = if String.length s > 1500 then String.sub s 0 1500 ^ " …" else s in
      if !wrong <= 5 && not bless then Printf.printf "differs: %s\n  now: %s\n\n" (cut (Yojson.Safe.to_string asked)) (cut answer);
      Json.to_text (`List [ `String got; request ])
    end
  in
  In_channel.with_open_bin file (fun channel ->
      let rec go () =
        match In_channel.input_line channel with
        | None -> ()
        | Some line ->
            let kept =
              match Json.read line with
              | `List [ `Int first; `Int last; `String middle ] ->
                  let before = if !known = 0 then "" else !strings.(!known - 1) in
                  remember (String.sub before 0 first ^ middle ^ String.sub before (String.length before - last) last);
                  line
              | `List [ `String wanted; request ] ->
                  incr cases;
                  if bless || !cases mod every = 0 then check line wanted request else line
              | _ -> failwith ("not a line of the corpus: " ^ line)
            in
            if bless then Buffer.add_string out (kept ^ "\n");
            go ()
      in
      go ());
  if bless then Out_channel.with_open_bin file (fun c -> Out_channel.output_string c (Buffer.contents out));
  Printf.printf "%d of %d requests answered, %d %s\n" !ran !cases !wrong (if bless then "answers changed" else "differ");
  if !wrong > 0 && not bless then exit 1
