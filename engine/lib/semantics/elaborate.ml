(* Sentence AST → HIR. Resolves nouns to ids and names to what they name (a callable plane, a
   built-in callable, a constructor, a local bound by a pattern), and spells every surface
   form as a language-neutral node: 더한다 is a store of an Add, 말한다 a call to the output
   callable, 이 아니면 a Not of an Eq, 위치의 가로는 3이다 a store of a Set_field. Types are
   left open (pending) for the type checker. *)

open Y3_syntax
module S = Sentence_ast
open Hir

let pending = Types.Var 0

exception Error of string * string  (** code, message *)

let unknown_callable = "Y3Y002"
let unknown_name = "Y3Y006"
let multiple_results = "Y3C003"
let ambiguous_call = "Y3C011"

(* The nouns of one body. Ids are unique across the program, so two bodies' 값 differ. *)
module Nouns = struct
  type t = { counter : int ref; mutable all : noun list  (** newest first *) }

  let create counter = { counter; all = [] }

  let id t name =
    match List.find_opt (fun (n : noun) -> n.name = name) t.all with
    | Some n -> n.id
    | None ->
        let id = !(t.counter) in
        incr t.counter;
        t.all <- { id; name; ty = pending } :: t.all;
        id

  let all t = List.rev t.all
end

(* A constructor: a variant of a sum type, or a record type (no variant), which also knows
   its field names for construction by name. *)
type constructor = { type_name : string; variant : string option; arity : int; fields : string list option }

(* What a module's code can name. Built-in names are visible everywhere; a module's own
   planes, types and constructors unqualified in that module; an imported module's through
   its alias. Lists keep their order: messages name what is known. *)
type scope = {
  key : string;  (** "main" for the program itself *)
  mutable planes : (string * string) list;  (** name → plane id *)
  mutable constructors : (string * constructor) list;
  mutable imports : (string * scope) list;
  mutable foreign : (string * (string * string) list) list;  (** library alias → name → foreign id *)
}

let builtin_constructors =
  List.concat_map
    (function
      | Types.Sum d -> List.map (fun (v : Types.variant) -> (v.vname, { type_name = d.name; variant = Some v.vname; arity = List.length v.vfields; fields = None })) d.variants
      | Types.Product d -> [ (d.name, { type_name = d.name; variant = None; arity = List.length d.fields; fields = Some (List.map (fun (f : Types.field) -> f.fname) d.fields) }) ]
      | Types.Opaque _ -> [])
    Types.builtin_defs

(* 배열 (arrays): [xs는 배열: 1, 2, 3], [n은 배열 길이: xs], [ys는 배열 자르기: xs, 1, 3]. *)
let array_namespace = "배열"

let constructor_in scope name = match List.assoc_opt name scope.constructors with Some c -> Some c | None -> List.assoc_opt name builtin_constructors

let elaborate ?(warn = fun (_ : string) (_ : string) -> ()) (sentence : S.sentence) (at : provenance) (nouns : Nouns.t) (scope : scope) : stmt =
  let stmt_ s = { at; s } in
  let typed node = { ty = pending; at; node } in
  let unknown m = raise (Error (unknown_name, m)) in
  let construct (c : constructor) args = typed (Construct { type_name = c.type_name; variant = c.variant; args }) in
  (* A constructor's name never names a noun, so 'None' means the same thing everywhere. *)
  let noun name = if constructor_in scope name <> None then unknown (Printf.sprintf "'%s' is a constructor and cannot name a value" name) else Nouns.id nouns name in
  let locals : string list ref list ref = ref [] in
  let rec expr (e : S.expr) =
    match e with
    | S.Int (v, suffix) -> typed (Literal { value = Int v; declared = Option.map Numeric_name.to_string suffix })
    | S.Float (v, suffix) -> typed (Literal { value = Value.float v; declared = Option.map Numeric_name.to_string suffix })
    | S.Rune r -> typed (Literal { value = Rune r; declared = None })
    | S.Text t -> typed (Literal { value = Text t; declared = None })
    | S.Bool b -> typed (Literal { value = Bool b; declared = None })
    | S.Noun name -> (
        if List.exists (fun frame -> List.mem name !frame) !locals then typed (Load_local name)
        else
          match constructor_in scope name with
          | Some c -> if c.arity > 0 then unknown (Printf.sprintf "'%s' needs its fields: write '[N은 %s: …]'" name name) else construct c []
          | None -> typed (Load_noun (noun name)))
    | S.Anchored (a, name) -> typed (Anchor_read { noun = noun name; start = a = S.At_start })
    | S.Moment { moment; next; name } -> typed (Moment_read { noun = noun name; moment; next })
    | S.Field (target, name) -> typed (Field { record = expr target; field = name; index = -1 })
    | S.Index (target, index) -> let base = expr target in typed (Index { base; index = expr index })
    | S.Arith (op, l, r) ->
        let left = expr l in
        let right = expr r in
        typed (Arith ((match op with S.Plus -> Add | Minus -> Sub | Times -> Mul | Divided -> Div), left, right))
  in
  (* Arguments in declaration order. Named arguments ([점: 세로=4, 가로=3]) are matched to the
     record's fields by name: every field once, no others, in any order. *)
  let ordered (c : constructor) (call : S.call) =
    let args = List.map expr call.args in
    match call.fields with
    | None -> args
    | Some given ->
        let label = Option.value c.variant ~default:c.type_name in
        let fields = match c.fields with Some f -> f | None -> unknown (Printf.sprintf "'%s' takes its fields in order; only a record's fields have names" label) in
        let rec twice seen = function [] -> None | f :: rest -> if List.mem f seen then Some f else twice (f :: seen) rest in
        (match twice [] given with Some f -> unknown (Printf.sprintf "field '%s' is given twice" f) | None -> ());
        (match List.find_opt (fun f -> not (List.mem f fields)) given with
        | Some f -> unknown (Printf.sprintf "'%s' has no field '%s'; it has %s" label f (String.concat ", " fields))
        | None -> ());
        let missing = List.filter (fun f -> not (List.mem f given)) fields in
        if missing <> [] then unknown (Printf.sprintf "'%s' needs %s too" label (String.concat ", " (List.map (fun f -> "'" ^ f ^ "'") missing)));
        List.map (fun f -> List.nth args (Option.get (List.find_index (( = ) f) given))) fields
  in
  (* Whether a callee names something here, under its namespace if it has one. *)
  let known namespace =
    namespace = array_namespace || List.mem_assoc namespace scope.imports || List.mem_assoc namespace scope.foreign
    || (match Standard_library.resolve namespace "" with Standard_library.No_namespace _ -> false | _ -> true)
  in
  let resolves = function
    | [ name ] -> List.mem_assoc name scope.planes || constructor_in scope name <> None || name = array_namespace
    | [ name; second ] -> (
        if name = array_namespace then second = "길이" || second = "자르기"
        else
          match List.assoc_opt name scope.imports with
          | Some imported -> List.mem_assoc second imported.planes || List.mem_assoc second imported.constructors
          | None -> (
              match List.assoc_opt name scope.foreign with
              | Some library -> List.mem_assoc second library
              | None -> ( match Standard_library.resolve name second with Standard_library.Found _ -> true | _ -> false)))
    | _ -> false
  in
  (* Which reading of a call head to take. The namespaced reading wins when it resolves; when
     both resolve, the meaning hangs on which names exist, so say so. *)
  let choose (c : S.call) =
    let namespaced = List.find_opt (fun (r : S.call_reading) -> List.length r.callee = 2) c.readings in
    let plain = List.find_opt (fun (r : S.call_reading) -> List.length r.callee = 1) c.readings in
    let namespaced_ok = match namespaced with Some r -> resolves r.callee | None -> false in
    let plain_ok = match plain with Some r -> resolves r.callee | None -> false in
    (match (namespaced, plain) with
    | Some n, Some p when namespaced_ok && plain_ok ->
        let ns, name = (List.nth n.callee 0, List.nth n.callee 1) in
        let receiver = match List.rev p.targets with r :: _ -> r | [] -> "" in
        warn ambiguous_call
          (Printf.sprintf "ambiguous call head '%s': it can mean module '%s', callable '%s', or noun '%s' receiving callable '%s'; read as the module call"
             (String.concat " " n.callee) ns name receiver (List.hd p.callee))
    | _ -> ());
    match (namespaced, plain) with
    | Some n, _ when namespaced_ok -> n
    | _, Some p when plain_ok -> p
    | Some n, _ when known (List.hd n.callee) -> n (* neither resolves: the reading most likely meant *)
    | _, Some p -> p
    | Some n, None -> n
    | None, None -> failwith "a call without a reading"
  in
  let reading c =
    let chosen = choose c in
    List.iter (fun (l : S.lint) -> warn l.code l.message) chosen.lint;
    chosen
  in
  (* A call that yields one value (a built-in, a constructor, an array form), or a callable
     plane, which is a statement of its own. *)
  let value_call (c : S.call) callee =
    let args () = List.map expr c.args in
    match callee with
    | [ name ] -> (
        match List.assoc_opt name scope.planes with
        | Some plane -> `Plane plane
        | None -> (
            match constructor_in scope name with
            | Some ctor -> `Expr (construct ctor (ordered ctor c))
            | None ->
                if c.fields <> None then unknown "only a record is built from named fields";
                if name = array_namespace then `Expr (typed (Array_literal (args ())))
                else unknown (Printf.sprintf "'%s' is not a callable plane or a constructor here" name)))
    | [ namespace; second ] -> (
        (if c.fields <> None then
           match List.assoc_opt namespace scope.imports with
           | Some i when List.mem_assoc second i.constructors -> ()
           | _ -> unknown "only a record is built from named fields");
        if namespace = array_namespace then (
          match (second, args ()) with
          | "길이", [ a ] -> `Expr (typed (Length a))
          | "자르기", [ base; from; to_ ] -> `Expr (typed (Slice { base; from; to_ }))
          | _ -> unknown (Printf.sprintf "'%s' has '길이: 배열' and '자르기: 배열, 처음, 끝'" array_namespace))
        else
          match List.assoc_opt namespace scope.imports with
          | Some imported -> (
              match List.assoc_opt second imported.planes with
              | Some plane -> `Plane plane
              | None -> (
                  match List.assoc_opt second imported.constructors with
                  | Some ctor -> `Expr (construct ctor (ordered ctor c))
                  | None -> unknown (Printf.sprintf "module '%s' has no callable plane or constructor '%s'" namespace second)))
          | None -> (
              match List.assoc_opt namespace scope.foreign with
              | Some library -> (
                  match List.assoc_opt second library with
                  | Some id -> `Expr (typed (Foreign_call { foreign = id; args = args () }))
                  | None ->
                      unknown (Printf.sprintf "foreign library '%s' has no 외부 declaration '%s'; it has %s" namespace second (String.concat ", " (List.map fst library))))
              | None -> (
                  match Standard_library.resolve namespace second with
                  | Standard_library.No_namespace known ->
                      raise
                        (Error
                           ( unknown_callable,
                             Printf.sprintf "unknown namespace '%s'; known namespaces: %s" namespace
                               (String.concat ", " (known @ [ array_namespace ] @ List.map fst scope.imports)) ))
                  | Standard_library.No_name known -> raise (Error (unknown_callable, Printf.sprintf "'%s' has no callable '%s'; it has %s" namespace second (String.concat ", " known)))
                  | Standard_library.Found callable -> `Expr (typed (Call { callee = callable.id; args = args () })))))
    | _ -> failwith "a callee is one or two words"
  in
  let rec pattern (p : S.pattern) bound : pattern =
    match p with
    | S.Wildcard -> Wildcard
    | S.Literal v -> Literal (match v with S.Int (z, _) -> Int z | S.Text t -> Text t | S.Rune r -> Rune r | S.Bool b -> Bool b | _ -> Bool false)
    | S.Name (path, args) -> (
        let first = List.hd path in
        let ctor =
          match path with
          | [ _; second ] -> (
              match Option.bind (List.assoc_opt first scope.imports) (fun i -> List.assoc_opt second i.constructors) with
              | Some c -> Some c
              | None -> unknown (Printf.sprintf "'%s' is not a constructor: module '%s' is not imported or has no such constructor" (String.concat " " path) first))
          | _ -> constructor_in scope first
        in
        match ctor with
        | None ->
            if args <> None then unknown (Printf.sprintf "'%s' is not a constructor" first);
            bound := first :: !bound;
            Bind first
        | Some ctor ->
            let fields = List.map (fun sub -> pattern sub bound) (Option.value args ~default:[]) in
            (match ctor.variant with None -> Record { type_ = ctor.type_name; fields } | Some variant -> Variant { type_ = ctor.type_name; variant; fields }))
  in
  let match_ (m : S.match_) =
    let scrutinee = expr m.scrutinee in
    let arms =
      List.map
        (fun (arm : S.arm) ->
          let bound = ref [] in
          let p = pattern arm.pattern bound in
          locals := !locals @ [ bound ];
          let body = expr arm.body in
          locals := List.filteri (fun i _ -> i < List.length !locals - 1) !locals;
          (p, body))
        m.arms
    in
    typed (Match { scrutinee; arms })
  in
  let load name = typed (Load_noun (noun name)) in
  (* A store into a place: the noun itself, or a field or element inside it, which rebuilds
     the noun's value around the new part. *)
  let store (place : S.place) value =
    let rec rebuild base = function
      | [] -> value base
      | S.Step_field name :: rest ->
          let inner = typed (Field { record = base; field = name; index = -1 }) in
          typed (Set_field { record = base; field = name; index = -1; value = rebuild inner rest })
      | S.Step_index i :: rest ->
          let index = expr i in
          let inner = typed (Index { base; index }) in
          typed (Set_index { base; index; value = rebuild inner rest })
    in
    let target = noun place.noun in
    stmt_ (Store_noun { noun = target; value = (if place.steps = [] then value (load place.noun) else rebuild (load place.noun) place.steps) })
  in
  let act (a : S.act) =
    match a with
    | S.Assign (place, v) -> let value = expr v in store place (fun _ -> value)
    | S.Call c -> (
        let r = reading c in
        match value_call c r.callee with
        | `Plane plane ->
            let args = List.map expr c.args in
            stmt_ (Call_plane { plane; args; results = List.map noun r.targets })
        | `Expr call -> (
            if List.length r.targets > 1 then raise (Error (multiple_results, Printf.sprintf "only a callable plane returns several values; '%s' returns one" (String.concat " " r.callee)));
            match r.targets with [] -> stmt_ (Eval call) | target :: _ -> stmt_ (Store_noun { noun = noun target; value = call })))
    | S.Match (target, m) -> let n = noun target in stmt_ (Store_noun { noun = n; value = match_ m })
    | S.Return vs -> stmt_ (Return (List.map expr vs))
    | S.Declare n -> stmt_ (Temporal_declare (noun n))
    | S.Add (p, e) | S.Subtract (p, e) | S.Multiply (p, e) | S.Divide (p, e) ->
        let amount = expr e in
        let op = match a with S.Add _ -> Numeric.Add | S.Subtract _ -> Sub | S.Multiply _ -> Mul | _ -> Div in
        store p (fun current -> typed (Arith (op, current, amount)))
    | S.Say v -> stmt_ (Eval (typed (Call { callee = Standard_library.println; args = [ expr v ] })))
    | S.Receive n -> stmt_ (Temporal_receive (noun n))
    | S.Send n -> stmt_ (Temporal_send (noun n))
    | S.Turn t -> stmt_ (Turn { turn = Some t; compass = None })
    | S.Face c -> stmt_ (Turn { turn = None; compass = Some c })
    | S.Step r -> stmt_ (Move r)
    | S.Floor d -> stmt_ (Floor_move d)
    | S.Anchor -> stmt_ Anchor
    | S.Mark m -> stmt_ (Temporal_mark m)
    | S.Back -> stmt_ Back_edge
    | S.End -> stmt_ End
  in
  let order = function S.Gt -> Numeric.Gt | Lt -> Lt | Ge -> Ge | Le -> Le in
  match sentence with
  | S.Act a -> act a
  | S.Relation (S.Assert { noun = n; anchor; value }) -> let id = noun n in stmt_ (Temporal_assert { noun = id; start = anchor = Some S.At_start; value = expr value })
  | S.Relation (S.Promise { noun = n; value; _ }) -> let id = noun n in stmt_ (Temporal_promise { noun = id; value = expr value })
  | S.Relation S.Fixed -> stmt_ Temporal_fixed_point
  | S.Relation (S.Order { noun = n; anchor; op; value }) ->
      let left = if anchor = Some S.At_start then typed (Anchor_read { noun = noun n; start = true }) else typed (Load_noun (noun n)) in
      let right = expr value in
      stmt_ (Temporal_order (typed (Compare (order op, left, right))))
  | S.When ({ left; right; negated; order = o }, then_) -> (
      match o with
      | Some o ->
          let l = expr left in
          let r = expr right in
          let condition = typed (Compare (order o, l, r)) in
          stmt_ (Branch { condition; then_ = act then_ })
      | None ->
          let l = expr left in
          let r = expr right in
          let eq = typed (Eq (l, r)) in
          let condition = if negated then typed (Not eq) else eq in
          stmt_ (Branch { condition; then_ = act then_ }))

(* How a statement touches nouns, for the never-introduced check. A noun is introduced by a
   present-tense store, a 미정 declaration, a receive or a call's results; anything else
   that names it needs it introduced somewhere. *)
let nouns_in stmt =
  let uses = ref [] and introduces = ref [] in
  let rec visit_expr e =
    (match e.node with Load_noun n | Anchor_read { noun = n; _ } -> uses := n :: !uses | _ -> ());
    List.iter visit_expr (expr_children e)
  in
  let rec visit s =
    List.iter visit_expr (stmt_children s);
    match s.s with
    | Store_noun { noun; _ } -> introduces := noun :: !introduces
    | Call_plane { results; _ } -> introduces := List.rev_append results !introduces
    | Temporal_declare n | Temporal_receive n -> introduces := n :: !introduces
    | Temporal_send n | Temporal_assert { noun = n; _ } | Temporal_promise { noun = n; _ } -> uses := n :: !uses
    | Branch { then_; _ } -> visit then_
    | _ -> ()
  in
  visit stmt;
  (List.rev !uses, List.rev !introduces)
