(* Exact linear equalities over the integers. After each equation: is the system still
   consistent over the rationals (fraction-free elimination), does it still have an
   integer solution (the column Hermite form of the whole system), and which symbols does
   it now determine. It never chooses among several values. *)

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

(* Whether every equation Σ cᵢ·αᵢ + k = 0 holds for some integers: unimodular column
   operations bring A to lower-triangular H = A·U, then forward substitution in integers. *)
let integer_solvable (equations : Term.linear list) =
  let ids = List.sort_uniq compare (List.concat_map (fun (e : Term.linear) -> List.map fst (IM.bindings e.cs)) equations) in
  let n = List.length ids in
  let a = Array.of_list (List.map (fun (e : Term.linear) -> Array.of_list (List.map (fun id -> Option.value (IM.find_opt id e.cs) ~default:Z.zero) ids)) equations) in
  let b = Array.of_list (List.map (fun (e : Term.linear) -> Z.neg e.k) equations) in
  let swap i j = Array.iter (fun row -> let t = row.(i) in row.(i) <- row.(j); row.(j) <- t) a in
  let subtract target source f = Array.iter (fun row -> row.(target) <- Z.sub row.(target) (Z.mul f row.(source))) a in
  let pivots = Array.make (Array.length a) None in
  let next = ref 0 in
  Array.iteri
    (fun i row ->
      Y3_semantics.Cancel.check ();
      let rec reduce () =
        let smallest = ref (-1) in
        for j = !next to n - 1 do
          if (not (Z.equal row.(j) Z.zero)) && (!smallest < 0 || Z.lt (Z.abs row.(j)) (Z.abs row.(!smallest))) then smallest := j
        done;
        if !smallest >= 0 then begin
          swap !next !smallest;
          let reduced = ref true in
          for j = !next + 1 to n - 1 do
            if not (Z.equal row.(j) Z.zero) then begin
              subtract j !next (Z.div row.(j) row.(!next));
              if not (Z.equal row.(j) Z.zero) then reduced := false
            end
          done;
          if !reduced then begin
            pivots.(i) <- Some !next;
            incr next
          end
          else reduce ()
        end
      in
      reduce ())
    a;
  let y = Array.make n Z.zero in
  let ok = ref true in
  Array.iteri
    (fun i row ->
      if !ok then begin
        let limit = match pivots.(i) with Some p -> p | None -> !next in
        let rest = ref b.(i) in
        for j = 0 to limit - 1 do
          rest := Z.sub !rest (Z.mul row.(j) y.(j))
        done;
        match pivots.(i) with
        | None -> if not (Z.equal !rest Z.zero) then ok := false
        | Some p -> if Z.equal (Z.rem !rest row.(p)) Z.zero then y.(p) <- Z.div !rest row.(p) else ok := false
      end)
    a;
  !ok

let row_solvable (l : Term.linear) =
  let g = IM.fold (fun _ c g -> Z.gcd g c) l.cs Z.zero in
  if Z.equal g Z.zero then Z.equal l.k Z.zero else Z.equal (Z.rem l.k g) Z.zero

type t = { mutable rows : row list; mutable equations : Term.linear list (* newest first *); values : (int, Z.t) Hashtbl.t }

let create () = { rows = []; equations = []; values = Hashtbl.create 16 }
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
  if IM.is_empty row.cs && not (Z.equal row.k Z.zero) then Error No_solution
  else if not (row_solvable l) then Error No_integer_solution
  else if not (integer_solvable (List.rev (l :: s.equations))) then Error No_integer_solution_together
  else begin
    s.equations <- l :: s.equations;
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
