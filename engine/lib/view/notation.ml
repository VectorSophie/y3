(* The mathematics of a cell, as TeX: what its HIR does, at three lengths (a glyph, a compact
   form, the expanded statement), and what one execution of it did (docs/internals/notation.md).
   Pure data: any typesetter that reads TeX can set it. Names are the program's own nouns;
   symbols are the runtime's labels (α1, β2). *)

open Y3_syntax
open Y3_semantics
module C = Y3_runtime.Core
module U = Y3_text.Unicode

type t = { glyph : string; compact : string; expanded : string }

let p = Printf.sprintf
let same s = { glyph = s; compact = s; expanded = s }

let is_hangul u =
  let c = Uchar.to_int u in
  (c >= 0x1100 && c <= 0x11ff) || (c >= 0x3130 && c <= 0x318f) || (c >= 0xac00 && c <= 0xd7a3)

let has_hangul s = Array.exists is_hangul (U.decode s)

(* Words inside a formula: the characters that would end or escape the group are dropped. *)
let words s = p "\\text{%s}" (String.concat "" (String.split_on_char '\\' s |> List.concat_map (String.split_on_char '{') |> List.concat_map (String.split_on_char '}')))

let name s = if has_hangul s then p "\\text{%s}" s else if U.utf16_length s > 1 then p "\\mathit{%s}" s else s
let operator s = if has_hangul s then p "\\text{%s}" s else p "\\operatorname{%s}" s
let replace sub by s = String.concat by (U.split_on ~sep:sub s)

(* α1 → α_{1}; works inside any term or equation the runtime formats. Text in it is quoted,
   and stays text. *)
let symbols s =
  let b = Buffer.create (String.length s + 8) in
  let n = String.length s in
  let digit i = i < n && s.[i] >= '0' && s.[i] <= '9' in
  (* The end of the quoted text opened before [i], if it closes. *)
  let rec closing i = if i >= n then None else match s.[i] with '"' -> Some i | '\\' -> closing (i + 2) | _ -> closing (i + 1) in
  let has sub i = i + String.length sub <= n && String.sub s i (String.length sub) = sub in
  let rec go i =
    if i < n then
      match (if s.[i] = '"' then closing (i + 1) else None) with
      | Some stop ->
          Buffer.add_string b (words (p "“%s”" (String.sub s (i + 1) (stop - i - 1))));
          go (stop + 1)
      | None when has "·" i -> Buffer.add_string b "\\,"; go (i + String.length "·")
      | None when has "≠" i -> Buffer.add_string b "\\ne "; go (i + String.length "≠")
      | None ->
      match List.find_opt (fun g -> has g i) [ "α"; "β"; "ε"; "π" ] with
      | Some g when digit (i + String.length g) ->
          let from = i + String.length g in
          let rec stop j = if digit j then stop (j + 1) else j in
          let to_ = stop from in
          Buffer.add_string b (p "%s_{%s}" g (String.sub s from (to_ - from)));
          go to_
      | _ -> Buffer.add_char b s.[i]; go (i + 1)
  in
  go 0;
  Buffer.contents b

let value : Value.t -> string = function
  | Int z -> Z.to_string z
  | Float (f, _) -> Y3_text.Number_text.to_string f
  | Bool b -> if b then "\\top" else "\\bot"
  | Text s -> words (p "“%s”" s)
  | Unit -> "()"
  | v -> words (Value.show v) (* runes, data, collections, handles: as the trace shows them *)

let imposed = "\\mathrel{\\overset{!}{=}}"
let order = function Numeric.Lt -> "<" | Le -> "\\le" | Gt -> ">" | Ge -> "\\ge"
let last_part s = match String.rindex_opt s '.' with Some i -> String.sub s (i + 1) (String.length s - i - 1) | None -> s
let is_sum (e : Hir.expr) = match e.node with Arith ((Add | Sub), _, _) -> true | _ -> false

(* An expression; [depth] levels of it, then an ellipsis. *)
let rec expr ?(depth = 9) noun (e : Hir.expr) =
  if depth < 0 then "\\ldots"
  else
    let x = expr ~depth:(depth - 1) noun in
    let grouped a = if is_sum a then p "(%s)" (x a) else x a in
    let args l = String.concat ", " (List.map x l) in
    match e.node with
    | Literal { value = v; _ } -> value v
    | Load_noun n -> name (noun n)
    | Load_local l -> name l
    | Arith (Add, l, r) -> p "%s + %s" (x l) (x r)
    | Arith (Sub, l, r) -> p "%s - %s" (x l) (grouped r)
    | Arith (Mul, l, r) -> p "%s \\cdot %s" (grouped l) (grouped r)
    | Arith (Div, l, r) -> (
        (* Integers divide truncating toward zero. *)
        match e.ty with Prim n when Types.is_integer n -> p "\\operatorname{trunc}(%s / %s)" (x l) (x r) | _ -> p "%s / %s" (grouped l) (grouped r))
    | Arith (Rem, l, r) -> p "%s \\bmod %s" (grouped l) (grouped r)
    | Compare (op, l, r) -> p "%s %s %s" (x l) (order op) (x r)
    | Eq (l, r) -> p "%s = %s" (x l) (x r)
    | Not { node = Eq (l, r); _ } ->
        let inner = expr ~depth:(depth - 1) noun in
        p "%s \\ne %s" (inner l) (inner r)
    | Not o -> p "\\neg(%s)" (x o)
    | Call { callee; args = l } -> p "%s(%s)" (operator (last_part callee)) (args l)
    | Foreign_call { foreign; args = l } -> p "%s(%s)" (operator foreign) (args l)
    | Anchor_read { noun = n; start } -> p "%s(%s)" (name (noun n)) (if start then "\\text{처음}" else "\\text{끝}")
    | Moment_read { noun = n; moment; next } -> p "%s(t_{%s}%s)" (name (noun n)) (name moment) (if next then "^{+}" else "")
    | Construct { type_name; variant; args = l } -> p "%s(%s)" (name (Option.value variant ~default:type_name)) (args l)
    | Field { record; field; _ } -> p "%s.%s" (x record) (name field)
    | Match { scrutinee; _ } -> "\\operatorname{match} " ^ x scrutinee
    | Set_field { record; field; value; _ } -> p "%s[%s \\mapsto %s]" (x record) (name field) (x value)
    | Array_literal l -> p "[%s]" (args l)
    | Index { base; index } -> p "%s_{%s}" (x base) (x index)
    | Set_index { base; index; value } -> p "%s[%s \\mapsto %s]" (x base) (x index) (x value)
    | Slice { base; from; to_ } -> p "%s_{[%s, %s)}" (x base) (x from) (x to_)
    | Length b -> p "|%s|" (x b)

let compass : Direction.compass -> string = function
  | East -> "\\hat{\\mathbf{x}}"
  | West -> "-\\hat{\\mathbf{x}}"
  | South -> "\\hat{\\mathbf{y}}"
  | North -> "-\\hat{\\mathbf{y}}"

let turned : Direction.turn -> string = function
  | Right -> "d \\gets R_{u}^{-\\pi/2}\\, d"
  | Left -> "d \\gets R_{u}^{+\\pi/2}\\, d"
  | Around -> "d \\gets -d"
  | Up -> "(d, u) \\gets (u, -d)"
  | Down -> "(d, u) \\gets (-u, d)"

let moved : Direction.relative -> string = function
  | Forward -> "p + d"
  | Back -> "p - d"
  | Rightward -> "p + R_{u}^{-\\pi/2} d"
  | Leftward -> "p + R_{u}^{+\\pi/2} d"
  | Upward -> "p + u"
  | Downward -> "p - u"

let rec of_stmt noun (s : Hir.stmt) =
  let n id = name (noun id) and e = expr noun and short = expr ~depth:2 noun in
  let start = "(\\text{처음})" in
  match s.s with
  (* 더한다, 뺀다, 곱한다, 나눈다: a store of the noun's own value changed by an amount. *)
  | Store_noun { noun = id; value = { node = Arith (((Add | Sub | Mul | Div) as op), { node = Load_noun own; _ }, _); _ } as v } when own = id ->
      let sign = match op with Add -> "+" | Sub -> "-" | Mul -> "\\times" | _ -> "\\div" in
      { glyph = p "\\Delta^{%s}" sign; compact = p "\\Delta^{%s} %s" sign (n id); expanded = p "%s \\gets %s" (n id) (e v) }
  | Store_noun { noun = id; value = v } -> { glyph = "\\gets"; compact = p "%s \\gets %s" (n id) (short v); expanded = p "%s \\gets %s" (n id) (e v) }
  | Eval { node = Call { callee; args = x :: _ }; _ } when String.ends_with ~suffix:"println" callee ->
      { glyph = "\\triangleright"; compact = "\\triangleright\\, " ^ short x; expanded = p "\\operatorname{out}(%s)" (e x) }
  | Eval x -> { glyph = "f"; compact = short x; expanded = e x }
  | Branch { condition; then_ } ->
      let then_ = of_stmt noun then_ in
      { glyph = "\\Diamond"; compact = "\\Diamond\\; " ^ then_.glyph; expanded = p "%s \\Rightarrow %s" (e condition) then_.compact }
  | Move r -> { glyph = "\\Delta p"; compact = "\\Delta p"; expanded = "p \\gets " ^ moved r }
  | Floor_move d ->
      let sign = if d > 0 then "+" else "-" in
      { glyph = p "\\Delta^{%s} z" sign; compact = p "\\Delta^{%s} z" sign; expanded = p "p \\gets p %s \\hat{\\mathbf{z}}" sign }
  | Turn { turn = Some t; compass = None } -> { glyph = "R"; compact = p "R_{%s}" (match t with Up | Down -> "d" | _ -> "u"); expanded = turned t }
  | Turn { compass = c; _ } -> let c = compass (Option.get c) in { glyph = "R"; compact = "d \\gets " ^ c; expanded = p "(d, u) \\gets (%s, \\hat{\\mathbf{z}})" c }
  | Anchor -> { glyph = "\\circlearrowright"; compact = "\\circlearrowright_{i}"; expanded = "i \\gets i + 1" }
  | Back_edge -> { glyph = "\\circlearrowleft"; compact = "p \\gets p" ^ start; expanded = "p \\gets p" ^ start }
  | End -> { glyph = "\\blacksquare"; compact = "\\blacksquare"; expanded = "\\operatorname{halt}" }
  | Temporal_declare id -> { glyph = "\\alpha"; compact = n id ^ " \\gets \\alpha"; expanded = n id ^ " \\gets \\alpha,\\ \\alpha \\in \\mathbb{Z}" }
  | Temporal_assert { noun = id; start = first; value } ->
      let at = n id ^ if first then start else "" in
      { glyph = imposed; compact = p "%s %s %s" at imposed (short value); expanded = p "%s %s %s" at imposed (e value) }
  | Temporal_promise { noun = id; value } -> { glyph = imposed; compact = p "%s(t^{+}) %s %s" (n id) imposed (short value); expanded = p "%s(t^{+}) %s %s" (n id) imposed (e value) }
  | Temporal_receive id -> { glyph = "\\beta"; compact = n id ^ " \\gets \\beta"; expanded = n id ^ " \\gets \\beta_{\\leftarrow}" }
  | Temporal_send id -> { glyph = "\\beta"; compact = p "\\beta %s %s" imposed (n id); expanded = p "\\beta_{\\leftarrow} %s %s" imposed (n id) }
  | Temporal_fixed_point -> { (same "s = F(s)") with expanded = p "s%s %s s(\\text{끝})" start imposed }
  | Temporal_mark m -> { glyph = "\\odot"; compact = p "\\odot_{%s}" (name m); expanded = p "t_{%s} \\gets t" (name m) }
  | Temporal_order { node = Compare (op, l, r); _ } ->
      let stated f = p "%s \\mathrel{\\overset{!}{%s}} %s" (f l) (order op) (f r) in
      { glyph = p "\\overset{!}{%s}" (order op); compact = stated short; expanded = stated e }
  | Temporal_order x -> same (e x)
  | Call_plane { plane; args; results } ->
      let f = operator (last_part plane) in
      let call = p "%s(%s)" f (String.concat ", " (List.map e args)) in
      { glyph = f; compact = call; expanded = (if results = [] then call else p "%s \\gets %s" (String.concat ", " (List.map n results)) call) }
  | Return values ->
      { glyph = "\\hookleftarrow"; compact = "\\hookleftarrow " ^ String.concat ", " (List.map short values); expanded = p "\\operatorname{return}(%s)" (String.concat ", " (List.map e values)) }

(* A frame's plane: "제곱#2" is the second activation of 제곱. *)
let split_frame frame = match String.rindex_opt frame '#' with Some i -> (String.sub frame 0 i, String.sub frame (i + 1) (String.length frame - i - 1)) | None -> (frame, "")

(* A call's argument as the runtime shows it: "수 := 3". *)
let split_argument a = match U.index_of ~sub:" := " a with Some i -> (String.sub a 0 i, String.sub a (i + 4) (String.length a - i - 4)) | None -> ("", a)

(* What one execution did, from the runtime's own effects. [before] gives a noun's value
   before this step, in this frame, when it had one. *)
let instance before effects =
  let holds h = if h then "\\top" else "\\bot" in
  let of_effect : C.effect_ -> string option = function
    | Set (n, v) -> Some (match before n with None -> p "%s = %s" (name n) (value v) | Some was -> p "%s: %s \\mapsto %s" (name n) was (value v))
    | Test t -> Some (p "%s %s %s \\;:\\; %s" (value t.left) (if t.negated then "\\ne" else "=") (value t.right) (holds t.holds))
    | Order o -> Some (p "%s %s %s \\;:\\; %s" (value o.left) (order o.op) (value o.right) (holds o.holds))
    | Condition h -> Some (holds h)
    | Anchor (_, iteration) -> Some (p "i = %d" iteration)
    | Say line -> Some ("\\triangleright\\, " ^ words line)
    | Call c ->
        let argument a = let n, v = split_argument a in if n = "" then symbols v else symbols (p "%s := %s" (name n) v) in
        Some (p "%s(%s)" (name (fst (split_frame c.frame))) (String.concat ", " (List.map argument c.args)))
    | Return r -> Some ("\\hookleftarrow " ^ String.concat ", " (List.map symbols r.values))
    | Declare { name = n; symbol } | Open { name = n; symbol; _ } -> Some (p "%s = %s" (name n) (symbols symbol))
    | Bind b -> Some (p "%s = %s" (name b.name) (symbols b.term))
    | Close c -> Some (p "%s \\to t_{%d}" (symbols c.sent) c.opened_at)
    | Constrain c -> (
        let equation = symbols c.equation in
        match U.index_of ~sub:" = " equation with
        | Some i -> Some (p "%s %s %s" (String.sub equation 0 i) imposed (String.sub equation (i + 3) (String.length equation - i - 3)))
        | None -> Some equation)
    | Resolve r -> Some (p "%s = %s" (symbols r.symbol) (value r.value))
    | Mark m -> Some (p "\\odot_{%s}" (name m.name))
    | Contradiction _ -> Some "S = \\varnothing"
    | Hold term -> Some (p "\\triangleright\\, %s\\ (\\text{held})" (symbols term))
    | _ -> None
  in
  List.filter_map of_effect effects

(* ---- The solver's systems. *)

(* A linear equation as the store formats it ("10·α2 = -β1 + 9700") → coefficients by symbol
   and a constant, with everything moved to the left: Σ cᵢ sᵢ = k. *)
let linear equation =
  let term sign (coefficients, k) t =
    let negative = String.starts_with ~prefix:"-" t in
    let body = U.chop_prefix ~prefix:"+" (U.chop_prefix ~prefix:"-" t) in
    let sign = if negative then -sign else sign in
    if U.is_digits body then Some (coefficients, Z.sub k (Z.mul (Z.of_int sign) (Z.of_string body)))
    else
      let count, symbol = match U.index_of ~sub:"·" body with Some i -> (String.sub body 0 i, String.sub body (i + 2) (String.length body - i - 2)) | None -> ("1", body) in
      let named = List.exists (fun g -> String.starts_with ~prefix:g symbol && U.is_digits (U.chop_prefix ~prefix:g symbol)) [ "α"; "β"; "ε"; "π" ] in
      if not (named && U.is_digits count) then None
      else
        let c = Z.mul (Z.of_int sign) (Z.of_string count) in
        Some ((symbol, Z.add c (Option.value (List.assoc_opt symbol coefficients) ~default:Z.zero)) :: List.remove_assoc symbol coefficients, k)
  in
  (* "α1 - 2·β2" → ["α1"; "-2·β2"] *)
  let terms side = List.filter (( <> ) "") (String.split_on_char '\n' (replace "+" "\n+" (replace "-" "\n-" (replace " " "" side)))) in
  let side sign acc text = List.fold_left (fun acc t -> Option.bind acc (fun acc -> term sign acc t)) acc (terms text) in
  match U.split_on ~sep:" = " equation with [ l; r ] -> side (-1) (side 1 (Some ([], Z.zero)) l) r | _ -> None

(* The system a constraint belongs to: the constraints that share symbols with it, as the
   solver recorded them, set as A s = b, with what the runtime concluded. *)
let system (graph : Y3_temporal.Graph.t) id resolved =
  let module G = Y3_temporal.Graph in
  let constraints = List.rev graph.constraints in
  let mentions = List.filter_map (function G.Mentions m -> Some (m.constraint_, m.symbol) | _ -> None) (List.rev graph.edges) in
  let touches id = C.dedup (List.filter_map (fun (c, s) -> if c = id then Some s else None) mentions) in
  let rec grow group symbols =
    let group', symbols' =
      List.fold_left
        (fun (group, symbols) (c : G.constraint_) ->
          let here = touches c.id in
          if (not (List.mem c.id group)) && List.exists (fun s -> List.mem s symbols) here then (c.id :: group, C.dedup (symbols @ here)) else (group, symbols))
        (group, symbols) constraints
    in
    if List.length group' = List.length group then (group, symbols) else grow group' symbols'
  in
  let group, columns = grow [ id ] (touches id) in
  let rows = List.filter (fun (c : G.constraint_) -> List.mem c.id group) constraints in
  let forms = List.map (fun (c : G.constraint_) -> linear c.equation) rows in
  if List.mem None forms then None
  else
    let forms = List.map Option.get forms in
    let coefficient (cs, _) c = Z.to_string (Option.value (List.assoc_opt c cs) ~default:Z.zero) in
    let matrix rows = p "\\begin{bmatrix}%s\\end{bmatrix}" (String.concat "\\\\" (List.map (String.concat " & ") rows)) in
    let left =
      match (columns, forms) with
      | [ c ], [ f ] -> p "%s\\,%s" (coefficient f c) (symbols c)
      | _ -> matrix (List.map (fun f -> List.map (coefficient f) columns) forms) ^ matrix (List.map (fun c -> [ symbols c ]) columns)
    in
    let right = match forms with [ (_, k) ] -> Z.to_string k | _ -> matrix (List.map (fun (_, k) -> [ Z.to_string k ]) forms) in
    let known = List.filter_map (fun c -> List.assoc_opt c resolved) columns in
    let conclusion =
      if List.exists (fun (c : G.constraint_) -> not c.holds) rows then "S = \\varnothing"
      else if List.length known = List.length columns then
        p "\\therefore\\ (%s) = (%s),\\ |S| = 1" (String.concat ", " (List.map symbols columns)) (String.concat ", " known)
      else "|S| > 1"
    in
    Some (p "%s = %s \\qquad %s" left right conclusion)
