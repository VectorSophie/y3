(* Exact linear equalities over the integers. After each equation: is the system still
   consistent over the rationals (fraction-free elimination), does it still have an
   integer solution (all of them are kept, as below), and which symbols does it now
   determine. It never chooses among several values. *)

module IM = Term.IM

type row = { cs : Z.t IM.t; k : Z.t }
type contradiction = No_solution | No_integer_solution | No_integer_solution_together

let reason = function
  | No_solution -> "no solution"
  | No_integer_solution -> "no integer solution"
  | No_integer_solution_together -> "no integer solution together with the earlier constraints"

let pivot r = fst (IM.min_binding r.cs)
let coeff r id = Option.value (IM.find_opt id r.cs) ~default:Z.zero

(* Divides by the gcd of the coefficients and makes the pivot coefficient positive. *)
let normalize r =
  let g = IM.fold (fun _ c g -> Z.gcd g c) r.cs Z.zero in
  if Z.equal g Z.zero then r
  else
    let g = if Z.equal (Z.rem r.k g) Z.zero then g else Z.gcd g r.k in
    let sign = if Z.sign (coeff r (pivot r)) < 0 then Z.minus_one else Z.one in
    { cs = IM.map (fun c -> Z.div (Z.mul sign c) g) r.cs; k = Z.div (Z.mul sign r.k) g }

(* a·row − b·other, dropping zero coefficients. *)
let eliminate row other a b =
  let cs =
    IM.merge
      (fun _ x y ->
        let c = Z.sub (Z.mul a (Option.value x ~default:Z.zero)) (Z.mul b (Option.value y ~default:Z.zero)) in
        if Z.equal c Z.zero then None else Some c)
      row.cs other.cs
  in
  { cs; k = Z.sub (Z.mul a row.k) (Z.mul b other.k) }

(* Every integer solution so far, as each symbol in terms of free integers:
   αᵢ = cᵢ + Σ mᵢₚ·tₚ, where any integers t give a solution and every solution has its t.
   A symbol no equation has mentioned is its own t. An equation then only narrows the t it
   touches: unimodular steps on them (which keep both halves of that sentence true) leave
   it one of them, whose value it fixes. *)
module Solutions = struct
  module IS = Set.Make (Int)

  type t = {
    terms : (int, Term.linear) Hashtbl.t;  (** symbol → its constant and its share of each t *)
    mentions : (int, IS.t) Hashtbl.t;  (** t → the symbols it appears in *)
    mutable next : int;
  }

  let create () = { terms = Hashtbl.create 16; mentions = Hashtbl.create 16; next = 0 }

  let term s id =
    match Hashtbl.find_opt s.terms id with
    | Some l -> l
    | None ->
        let t = s.next in
        s.next <- t + 1;
        let l : Term.linear = { k = Z.zero; cs = IM.singleton t Z.one } in
        Hashtbl.replace s.terms id l;
        Hashtbl.replace s.mentions t (IS.singleton id);
        l

  (* `l = 0` in terms of the t. *)
  let equation s (l : Term.linear) : Term.linear =
    IM.fold
      (fun id a (acc : Term.linear) ->
        let x = term s id in
        let add _ m n = let c = Z.add m n in if Z.equal c Z.zero then None else Some c in
        ({ k = Z.add acc.k (Z.mul a x.k); cs = IM.union add acc.cs (if Z.equal a Z.zero then IM.empty else IM.map (Z.mul a) x.cs) } : Term.linear))
      l.cs { k = l.k; cs = IM.empty }

  (* Whether any integers t satisfy it. *)
  let solvable (e : Term.linear) =
    let g = IM.fold (fun _ c g -> Z.gcd g c) e.cs Z.zero in
    if Z.equal g Z.zero then Z.equal e.k Z.zero else Z.equal (Z.rem e.k g) Z.zero

  let symbols s t = Option.value (Hashtbl.find_opt s.mentions t) ~default:IS.empty

  (* t₁ := t₁ − q·t₂ everywhere: the share of t₂ in each symbol loses q times that of t₁. *)
  let shift s ~of_:t1 ~into:t2 q =
    let now = ref (symbols s t2) in
    IS.iter
      (fun id ->
        let x = Hashtbl.find s.terms id in
        let c = Z.sub (Option.value (IM.find_opt t2 x.cs) ~default:Z.zero) (Z.mul q (IM.find t1 x.cs)) in
        let cs = if Z.equal c Z.zero then (now := IS.remove id !now; IM.remove t2 x.cs) else (now := IS.add id !now; IM.add t2 c x.cs) in
        Hashtbl.replace s.terms id { x with cs })
      (symbols s t1);
    Hashtbl.replace s.mentions t2 !now

  let fix s t v =
    IS.iter
      (fun id ->
        let x = Hashtbl.find s.terms id in
        Hashtbl.replace s.terms id { Term.k = Z.add x.k (Z.mul v (IM.find t x.cs)); cs = IM.remove t x.cs })
      (symbols s t);
    Hashtbl.remove s.mentions t

  (* Keeps only the solutions of a solvable equation: Euclid on its coefficients, always by
     the smallest, until one t is left, and that one is −k over its coefficient. *)
  let rec narrow s (e : Term.linear) =
    Y3_semantics.Cancel.check ();
    match IM.bindings e.cs with
    | [] -> ()
    | [ (t, c) ] -> fix s t (Z.div (Z.neg e.k) c)
    | first :: rest ->
        let t, c = List.fold_left (fun (t, c) (u, d) -> if Z.lt (Z.abs d) (Z.abs c) then (u, d) else (t, c)) first rest in
        let cs =
          IM.filter_map
            (fun u d ->
              if u = t then Some d
              else begin
                let q = Z.div d c in
                if not (Z.equal q Z.zero) then shift s ~of_:t ~into:u q;
                let r = Z.sub d (Z.mul q c) in
                if Z.equal r Z.zero then None else Some r
              end)
            e.cs
        in
        narrow s { e with cs }
end

let row_solvable (l : Term.linear) =
  let g = IM.fold (fun _ c g -> Z.gcd g c) l.cs Z.zero in
  if Z.equal g Z.zero then Z.equal l.k Z.zero else Z.equal (Z.rem l.k g) Z.zero

type t = { mutable rows : row list; solutions : Solutions.t; values : (int, Z.t) Hashtbl.t }

let create () = { rows = []; solutions = Solutions.create (); values = Hashtbl.create 16 }
let constrained s = List.concat_map (fun r -> List.map fst (IM.bindings r.cs)) s.rows

(* Adds `l = 0`. On contradiction the system is unchanged; otherwise the symbols it now
   determines, in row order. *)
let add s (l : Term.linear) : ((int * Z.t) list, contradiction) result =
  let k, cs =
    IM.fold
      (fun id c (k, cs) ->
        match Hashtbl.find_opt s.values id with
        | Some v -> (Z.add k (Z.mul c v), cs)
        | None -> (k, IM.update id (fun x -> Some (Z.add c (Option.value x ~default:Z.zero))) cs))
      l.cs (l.k, IM.empty)
  in
  let row = { k; cs = IM.filter (fun _ c -> not (Z.equal c Z.zero)) cs } in
  let row =
    List.fold_left
      (fun row existing ->
        let p = pivot existing in
        match IM.find_opt p row.cs with Some b -> eliminate row existing (coeff existing p) b | None -> row)
      row s.rows
  in
  let equation = Solutions.equation s.solutions l in
  if IM.is_empty row.cs && not (Z.equal row.k Z.zero) then Error No_solution
  else if not (row_solvable l) then Error No_integer_solution
  else if not (Solutions.solvable equation) then Error No_integer_solution_together
  else begin
    Solutions.narrow s.solutions equation;
    if IM.is_empty row.cs then Ok []
    else
      let added = normalize row in
      let p = pivot added in
      let a = coeff added p in
      let rows =
        List.map (fun r -> match IM.find_opt p r.cs with None -> r | Some b -> normalize (eliminate r added a b)) s.rows @ [ added ]
      in
      let resolved, rows =
        List.partition_map
          (fun r ->
            match IM.bindings r.cs with
            | [ (id, c) ] -> Left (id, Z.div (Z.neg r.k) c)
            | _ -> Right r)
          rows
      in
      s.rows <- rows;
      List.iter (fun (id, v) -> Hashtbl.replace s.values id v) resolved;
      Ok resolved
  end
