(* The temporal store: symbols, the constraints on them, and what has been determined. A
   symbol moves through declared → constrained → resolved (or stays open). It is resolved
   only when the equations admit exactly one value; nothing here ever picks one of several. *)

open Y3_semantics

(* Where a symbol came from: 미정 (declared), a channel from later (다음), a value read from
   the end of the iteration (끝의 N), or a product held until it is linear (곱). *)
type origin = Declared | Channel | From_end | Product

let origin_name = function Declared -> "미정" | Channel -> "다음" | From_end -> "끝" | Product -> "곱"
let prefix = function Declared -> "α" | Channel -> "β" | From_end -> "ε" | Product -> "π"

type sort = Unknown | Int | Text

type info = {
  id : int;
  label : string;  (** α1, β2, ε3 *)
  noun : string;  (** the noun that declared it *)
  origin : origin;
  mutable self_loop : string option;  (** the edge whose cycle closed on it with no external cause *)
  born : int;
  mutable sort : sort;  (** fixed by arithmetic or an equation; says nothing about the value *)
  mutable constrained : bool;
  mutable value : Value.t option;
  mutable resolved_at : int option;
  mutable retroactive : bool;
  mutable uses : int list;  (** steps after birth whose effects depended on it; newest first *)
}

type resolution = { symbol : info; value : Value.t; fills : int list }
type t = { mutable symbols : info list  (** newest first *); mutable count : int; table : (int, info) Hashtbl.t; system : Solver.t }

let create () = { symbols = []; count = 0; table = Hashtbl.create 32; system = Solver.create () }

let declare ?(origin = Declared) s noun step =
  let id = s.count + 1 in
  let i = { id; label = prefix origin ^ string_of_int id; noun; origin; self_loop = None; born = step; sort = Unknown; constrained = false; value = None; resolved_at = None; retroactive = false; uses = [] } in
  s.count <- id;
  s.symbols <- i :: s.symbols;
  Hashtbl.replace s.table id i;
  Term.Symbol id

let info s id = match Hashtbl.find_opt s.table id with Some i -> i | None -> failwith (Printf.sprintf "unknown symbol %d" id)
let all s = List.rev s.symbols
let state s id = let i = info s id in if i.value <> None then `Resolved else if i.constrained then `Constrained else `Declared
let state_name = function `Resolved -> "resolved" | `Constrained -> "constrained" | `Declared -> "declared"
let format s t = Term.format t (fun id -> (info s id).label)

(* Records that a step's result depended on these symbols (copied, computed, printed). *)
let note_use s t step =
  List.iter (fun id -> let i = info s id in if i.value = None && step <> i.born && not (List.mem step i.uses) then i.uses <- step :: i.uses) (Term.symbols t)

(* The term with every determined symbol replaced by its value. *)
let current s t = Term.substitute t (fun id -> (info s id).value)

(* A concrete value, if the term is fully determined. *)
let resolve s t = match current s t with Term.Literal v -> Some v | _ -> None

(* Undetermined symbols a term still depends on. *)
let pending s t = List.map (info s) (Term.symbols (current s t))

let numeric s ids =
  List.iter
    (fun id ->
      let i = info s id in
      if i.sort = Text then raise (Term.Error (i.label ^ " is text and cannot take part in arithmetic"));
      i.sort <- Int)
    ids

let arithmetic s a b sign = numeric s (Term.symbols a @ Term.symbols b); Term.combine (current s a) (current s b) sign

(* k·a: multiplying by a known integer keeps a term linear. *)
let scale s a k = numeric s (Term.symbols a); Term.scale (current s a) k

let settle (i : info) value step =
  i.value <- Some value;
  i.resolved_at <- Some step;
  let fills = List.sort compare (List.filter (fun u -> u < step) i.uses) in
  i.retroactive <- fills <> [];
  { symbol = i; value; fills }

(* Adds the constraint a = b, made at [step]. *)
let equate s a b step : (resolution list, string) result =
  List.iter (fun id -> (info s id).constrained <- true) (Term.symbols a @ Term.symbols b);
  let left = current s a in
  let right = current s b in
  match (left, right) with
  | Term.Literal l, Term.Literal r -> if Value.same l r then Ok [] else Error (Printf.sprintf "%s ≠ %s" (format s left) (format s right))
  | _ -> (
      let text = match (left, right) with Term.Literal (Value.Text _), _ -> Some (left, right) | _, Term.Literal (Value.Text _) -> Some (right, left) | _ -> None in
      match text with
      | Some (text, other) -> (
          match other with
          | Term.Symbol id ->
              let i = info s id in
              if i.sort = Int || List.mem id (Solver.constrained s.system) then Error (Printf.sprintf "%s is a number and cannot equal %s" i.label (format s text))
              else begin
                i.sort <- Text;
                Ok [ settle i (match text with Term.Literal v -> v | _ -> Value.Text "") step ]
              end
          | _ -> Error (Printf.sprintf "%s is a number and cannot equal %s" (format s other) (format s text)))
      | None -> (
          (* An identity (β = β) holds for any value of any sort; it constrains nothing. *)
          if Term.equal left right then Ok []
          else
            let ids = Term.symbols left @ Term.symbols right in
            match List.find_opt (fun id -> (info s id).sort = Text) ids with
            | Some id -> Error (Printf.sprintf "%s is text and cannot satisfy a numeric equation" (info s id).label)
            | None -> (
                let difference = Term.numeric (Term.combine left right Z.minus_one) in
                match Solver.add s.system difference with
                | Error reason -> Error (Printf.sprintf "%s = %s has %s" (format s left) (format s right) (Solver.reason reason))
                | Ok resolved ->
                    List.iter (fun id -> (info s id).sort <- Int) ids;
                    Ok (List.map (fun (id, v) -> settle (info s id) (Value.Int v) step) resolved))))
