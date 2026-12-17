(* The first Y3 language (branch archive/docs-history, docs/history/first-language): one fixed sentence a line, placed on
   layers and lanes, moving a pointer over a stack and a tape. Kept so that its programs
   still run; it shares nothing with the language that replaced it. Numbers are binary64. *)

module U = Y3_text.Unicode

type vector = int * int * int

type instruction =
  | Push of float
  | Input
  | Add
  | Sub
  | Pop
  | Mul
  | Div
  | Mod
  | Cond of vector
  | Else of vector
  | Cond_gt of vector
  | Cond_eq of vector
  | Rotate of [ `Right | `Left | `Up | `Down ]
  | Portal of vector
  | Memory_move of int
  | Memory_inc
  | Memory_dec
  | Memory_get
  | Memory_set
  | Memory_cond_zero of vector
  | Output_char of string
  | Output_stack

type cell = { instruction : instruction; raw : string }
type program = { cells : (vector, cell) Hashtbl.t; wrap : bool; low : vector; high : vector }

exception Parse_error of { line : int; text : string; reason : string }
exception Runtime_error of string

(* ---- Parsing. *)

let directions =
  [ ("위로", (0, 0, 1)); ("아래로", (0, 0, -1)); ("오른쪽으로", (1, 0, 0)); ("왼쪽으로", (-1, 0, 0)); ("앞으로", (0, -1, 0)); ("뒤로", (0, 1, 0)) ]

(* What follows some words, each separated by white space: None when the text does not start
   with them, nothing follows, or a line terminator does (a carriage return inside a line). *)
let after words text =
  let rest_of word text = if String.starts_with ~prefix:word text then Some (String.sub text (String.length word) (String.length text - String.length word)) else None in
  let gap text = let t = U.trim_start text in if t <> text && t <> "" then Some t else None in
  let one_line t = not (String.contains t '\r' || U.contains ~sub:"\u{2028}" t || U.contains ~sub:"\u{2029}" t) in
  match List.fold_left (fun text word -> Option.bind (Option.bind text (rest_of word)) gap) (Some text) words with Some t when one_line t -> Some t | _ -> None

let fixed =
  [ ("입력은 값이다", Input); ("값을 더한다", Add); ("값을 뺀다", Sub); ("값을 버린다", Pop); ("값을 곱한다", Mul); ("값을 나눈다", Div); ("값의 나머지를 구한다", Mod);
    ("방향을 오른쪽으로 회전한다", Rotate `Right); ("방향을 왼쪽으로 회전한다", Rotate `Left); ("방향을 위로 회전한다", Rotate `Up); ("방향을 아래로 회전한다", Rotate `Down);
    ("칸을 오른쪽으로 이동한다", Memory_move 1); ("칸을 왼쪽으로 이동한다", Memory_move (-1)); ("칸 값을 하나 늘린다", Memory_inc); ("칸 값을 하나 줄인다", Memory_dec);
    ("칸 값을 가져온다", Memory_get); ("칸 값으로 넣는다", Memory_set); ("출력은 값이다", Output_stack) ]

let directed =
  [ ([ "조건이면" ], fun d -> Cond d); ([ "아니다" ], fun d -> Else d); ([ "값이"; "크면" ], fun d -> Cond_gt d); ([ "값이"; "같으면" ], fun d -> Cond_eq d);
    ([ "칸"; "값이"; "0이면" ], fun d -> Memory_cond_zero d) ]

let is_integer s = U.is_digits (U.chop_prefix ~prefix:"-" s)
let coordinate s = match int_of_string_opt s with Some i -> i | None -> if String.starts_with ~prefix:"-" s then min_int else max_int

let instruction line text =
  let fail reason = raise (Parse_error { line; text; reason }) in
  let malformed = "malformed number in PUSH. Expected: 값은 <non-negative integer>이다" in
  match List.assoc_opt (U.collapse_spaces text) fixed with
  | Some i -> i
  | None -> (
      let ending suffix s = if String.ends_with ~suffix s && String.length s > String.length suffix then Some (U.chop_suffix ~suffix s) else None in
      match Option.bind (after [ "값은" ] text) (ending "이다") with
      | Some n when U.is_digits n -> Push (float_of_string n)
      | Some _ -> fail malformed
      | None when after [ "값은" ] text = Some "이다" && not (String.equal text "값은 이다") -> fail malformed (* two spaces: the number is white space *)
      | None -> (
          match List.find_map (fun (words, make) -> Option.map (fun d -> (make, d)) (after words text)) directed with
          | Some (make, d) -> (
              match List.assoc_opt d directions with
              | Some v -> make v
              | None -> fail (Printf.sprintf "invalid direction '%s'. Expected one of: %s" d (String.concat ", " (List.map fst directions))))
          | None -> (
              let portal = Option.bind (after [ "이동은" ] text) (fun t -> if String.starts_with ~prefix:"(" t then ending ")로" (U.chop_prefix ~prefix:"(" t) else None) in
              match Option.map (String.split_on_char ',') portal with
              | Some ([ x; y; z ] as parts) when List.for_all is_integer parts -> Portal (coordinate x, coordinate y, coordinate z)
              | _ -> (
                  let quoted = Option.bind (after [ "출력은" ] text) (fun t -> if String.starts_with ~prefix:"\"" t then ending "\"이다" (U.chop_prefix ~prefix:"\"" t) else None) in
                  match quoted with Some c when U.utf16_length c = 1 -> Output_char c | _ -> fail "unknown sentence for strict grammar"))))

(* "@name  rest" → what follows the directive and white space. *)
let argument directive text = after [ directive ] text

let parse source =
  let cells = Hashtbl.create 64 and macros = Hashtbl.create 8 in
  let next_row = Hashtbl.create 8 (* by layer and lane *) and last = Hashtbl.create 8 in
  let wrap = ref false and place = ref None (* the layer and lane *) in
  let one line raw =
    let text = U.trim raw in
    let fail reason = raise (Parse_error { line; text = raw; reason }) in
    let here () = match !place with Some p -> p | None -> fail "instruction before first @layer declaration" in
    let append i resolved =
      let layer, lane = here () in
      (match (i, Hashtbl.find_opt last (layer, lane)) with
      | Else _, Some (Cond _ | Memory_cond_zero _ | Cond_gt _ | Cond_eq _) -> ()
      | Else _, _ -> fail "misplaced 아니다. It must immediately follow 조건이면 in same layer"
      | _ -> ());
      let y = Option.value (Hashtbl.find_opt next_row (layer, lane)) ~default:0 in
      let at = (lane, y, layer) in
      if Hashtbl.mem cells at then fail (Printf.sprintf "duplicate cell coordinate detected at %d,%d,%d" lane y layer);
      Hashtbl.replace cells at { instruction = i; raw = resolved };
      Hashtbl.replace next_row (layer, lane) (y + 1);
      Hashtbl.replace last (layer, lane) i
    in
    (* Moving to a layer or lane forgets the conditional last seen there, so 아니다 never
       pairs with one left over from an earlier visit. *)
    let go_to p = place := Some p; Hashtbl.remove last p in
    let ascii_name s = s <> "" && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) s && not (s.[0] >= '0' && s.[0] <= '9') in
    let definition directive = Option.bind (argument directive text) (fun t -> Option.map (fun i -> (U.trim_end (String.sub t 0 i), U.trim (String.sub t (i + 1) (String.length t - i - 1)))) (String.index_opt t '=')) in
    let starts = fun prefix -> String.starts_with ~prefix text in
    if text = "" then ()
    else if starts "@macro" then
      match definition "@macro" with
      | Some (name, body) when ascii_name name && body <> "" -> ignore (instruction line body); Hashtbl.replace macros name body
      | _ -> fail "invalid macro format. Expected: @macro <name>=<instruction>"
    else if starts "@repeat" then
      match definition "@repeat" with
      | Some (count, template) when U.is_digits count && template <> "" ->
          let count = coordinate count in
          if count < 1 || count > 10000 then fail "repeat count must be between 1 and 10000";
          for i = 1 to count do
            let text = String.concat (string_of_int i) (U.split_on ~sep:"{i}" template) in
            append (instruction line text) text
          done
      | _ -> fail "invalid repeat format. Expected: @repeat <count>=<instruction with {i}>"
    else if starts "@topology" then
      match argument "@topology" text with Some "halt" -> wrap := false | Some "wrap" -> wrap := true | _ -> fail "invalid topology. Expected: @topology <halt|wrap>"
    else if starts "@layer" then begin
      let label s = let n = String.length s in n > 2 && s.[0] = '[' && s.[n - 1] = ']' && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true | _ -> false) (String.sub s 1 (n - 2)) in
      match Option.map (fun t -> String.split_on_char ' ' (U.collapse_spaces t)) (argument "@layer" text) with
      | Some (n :: rest) when is_integer n && (match rest with [] -> true | [ l ] -> label l | _ -> false) -> go_to (coordinate n, 0)
      | _ -> fail "invalid layer format. Expected: @layer <integer> [label]"
    end
    else if starts "@lane" then begin
      let layer = match !place with Some (layer, _) -> layer | None -> fail "lane declared before first @layer" in
      match argument "@lane" text with Some n when is_integer n -> go_to (layer, coordinate n) | _ -> fail "invalid lane format. Expected: @lane <integer>"
    end
    else begin
      ignore (here ());
      let resolved =
        if not (starts "@") then text
        else
          match argument "@use" text with
          | Some name when ascii_name name -> ( match Hashtbl.find_opt macros name with Some body -> body | None -> fail (Printf.sprintf "unknown macro '%s'" name))
          | _ -> fail "unknown directive. Expected @use <macroName>"
      in
      append (instruction line resolved) resolved
    end
  in
  List.iteri (fun i line -> one (i + 1) (U.chop_suffix ~suffix:"\r" line)) (String.split_on_char '\n' source);
  let bounds pick (ax, ay, az) (bx, by, bz) = (pick ax bx, pick ay by, pick az bz) in
  let low, high =
    Hashtbl.fold (fun at _ acc -> match acc with None -> Some (at, at) | Some (low, high) -> Some (bounds min low at, bounds max high at)) cells None |> Option.value ~default:((0, 0, 0), (0, 0, 0))
  in
  { cells; wrap = !wrap; low; high }

(* ---- Running. *)

type step = { step : int; position : vector; direction : vector; cell : string; stack : float list  (** top first *); pointer : int; memory : float; output : string }
type result = { output : string; steps : int; trace : step list }

let run ?(max_steps = 10000) ?(input = []) program =
  let position = ref (0, 0, 0) and direction = ref (0, 1, 0) and stack = ref [] and input = ref input in
  let tape = Hashtbl.create 16 and pointer = ref 0 and output = Buffer.create 64 and steps = ref 0 and condition = ref None and trace = ref [] in
  let pop () = match !stack with v :: rest -> stack := rest; v | [] -> raise (Runtime_error "stack underflow") in
  let push v = stack := v :: !stack in
  let binary f = let a = pop () in let b = pop () in push (f b a) in
  let read () = Option.value (Hashtbl.find_opt tape !pointer) ~default:0. in
  let write v = if v = 0. then Hashtbl.remove tape !pointer else Hashtbl.replace tape !pointer v in
  let running = ref true in
  while !running do
    match Hashtbl.find_opt program.cells !position with
    | None -> running := false (* outside, or a gap *)
    | Some cell ->
        (* A conditional turns this step's move; a rotation only the steps after it. *)
        let decided = ref None and advance = ref true and move = ref !direction in
        let turn d = direction := d; move := d in
        let choose d holds = if holds then turn d; decided := Some holds in
        (match cell.instruction with
        | Push v -> push v
        | Input -> ( match !input with v :: rest -> input := rest; push v | [] -> push 0.)
        | Add -> binary ( +. )
        | Sub -> binary ( -. )
        | Mul -> binary ( *. )
        | Pop -> ignore (pop ())
        | Div -> binary (fun b a -> if a = 0. then raise (Runtime_error "division by zero") else Float.trunc (b /. a))
        | Mod -> binary (fun b a -> if a = 0. then raise (Runtime_error "modulo by zero") else Float.rem b a)
        | Cond d -> choose d (pop () <> 0.)
        | Cond_gt d -> let a = pop () in choose d (pop () > a)
        | Cond_eq d -> let a = pop () in choose d (pop () = a)
        | Memory_cond_zero d -> choose d (read () = 0.)
        | Else d -> if !condition = Some false then turn d
        | Rotate way ->
            let x, y, z = !direction in
            direction := (match way with `Right -> (y, -x, z) | `Left -> (-y, x, z) | `Up -> (x, -z, y) | `Down -> (x, z, -y))
        | Portal _ -> advance := false
        | Memory_move n -> pointer := !pointer + n
        | Memory_inc -> write (read () +. 1.)
        | Memory_dec -> write (let v = read () in if v > 0. then v -. 1. else 0.)
        | Memory_get -> push (read ())
        | Memory_set -> write (pop ())
        | Output_char c -> Buffer.add_string output c
        | Output_stack -> Buffer.add_string output (Y3_text.Number_text.to_string (pop ())));
        (match cell.instruction with Portal target -> position := target | _ -> ());
        condition := !decided;
        trace := { step = !steps + 1; position = !position; direction = !direction; cell = cell.raw; stack = !stack; pointer = !pointer; memory = read (); output = Buffer.contents output } :: !trace;
        if !advance then begin
          let x, y, z = !position and dx, dy, dz = !move in
          let wrapped v low high = if program.wrap then let range = high - low + 1 in low + ((((v - low) mod range) + range) mod range) else v in
          let lx, ly, lz = program.low and hx, hy, hz = program.high in
          position := (wrapped (x + dx) lx hx, wrapped (y + dy) ly hy, wrapped (z + dz) lz hz)
        end;
        incr steps;
        if !steps >= max_steps then running := false
  done;
  { output = Buffer.contents output; steps = !steps; trace = List.rev !trace }

let format_step s =
  let number = Y3_text.Number_text.to_string and triple (x, y, z) = Printf.sprintf "(%d,%d,%d)" x y z in
  String.concat "\n"
    [ Printf.sprintf "step=%d" s.step; "pos=" ^ triple s.position; "dir=" ^ triple s.direction; Printf.sprintf "cell=\"%s\"" s.cell;
      Printf.sprintf "stack=[%s]" (String.concat "," (List.rev_map number s.stack)); Printf.sprintf "mem=(%d:%s)" s.pointer (number s.memory); Printf.sprintf "output=\"%s\"" s.output ]
