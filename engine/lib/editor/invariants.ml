(* The model's invariants (docs/internals/editor-model.md), checked through its queries only.
   Returns the violations; the tests assert there are none after every edit, undo and redo. *)

module M = Model

let violations m =
  let out = ref [] and seen = Hashtbl.create 256 and cells = Hashtbl.create 256 in
  let report fmt = Printf.ksprintf (fun v -> out := v :: !out) fmt in
  let unique id what =
    Option.iter (report "%s %s is also %s" what id) (Hashtbl.find_opt seen id);
    Hashtbl.replace seen id what
  in
  let check_plane (d : M.document) (id, _) =
    unique id "plane";
    let p = M.plane m id in
    if p.document <> d.id then report "plane %s says it belongs to %s" id p.document;
    if p.kind = Floor && List.length p.floors <> 1 then report "inline plane %s is on %d floors" id (List.length p.floors);
    if p.kind = Callable && p.floors <> [] then report "callable plane %s is placed in the volume" id;
    if p.height = 0 || Array.exists (fun r -> Array.length r <> p.width) p.plane.grid then report "plane %s is not a non-empty rectangle" id;
    let check_cell y x (c : Structure.cell) =
      unique c.id "cell";
      Hashtbl.replace cells c.id ();
      let v = M.cell m c.id in
      if (v.ids.plane, v.x, v.y) <> (id, x, y) then report "cell %s says it is at %s (%d,%d), not %s (%d,%d)" c.id v.ids.plane v.x v.y id x y;
      if M.cell_at m id x y <> Some c.id then report "cellAt(%s, %d, %d) is not %s" id x y c.id;
      if (c.text = None) <> (c.node = None) then report "cell %s: a blank cell has no statement, and only a blank cell" c.id;
      Option.iter (fun n -> unique n "statement") c.node;
      if d.broken = None then
        match v.cspan with
        | None -> report "cell %s has no source span" c.id
        | Some s -> if M.cell_at_source m d.id s.start.line s.start.column <> Some c.id then report "the source map sends cell %s's span to another element" c.id
    in
    Array.iteri (fun y -> Array.iteri (check_cell y)) p.plane.grid;
    (* VOID has no cell: just outside the rectangle. *)
    if M.cell_at m id p.width 0 <> None || M.cell_at m id 0 p.height <> None then report "plane %s has a cell outside its rectangle" id
  in
  let check_document (d : M.document) =
    unique d.id "document";
    unique d.module_ "module";
    List.iter (check_plane d) d.structure.planes;
    (* HIR and MIR point at cells that exist, with their current statements. *)
    let same what cell node =
      if not (Hashtbl.mem cells cell) then report "%s names cell %s, which does not exist" what cell
      else
        let mine = (M.cell m cell).cell.node in
        if node <> mine then report "%s of cell %s has statement %s, the model %s" what cell (Option.value node ~default:"null") (Option.value mine ~default:"null")
    in
    if d.broken = None then begin
      List.iter (fun (cell, (s : Y3_semantics.Hir.stmt)) -> same "HIR" cell (Option.bind s.at.ids (fun ids -> ids.node))) (M.statements m d.id);
      List.iter (fun (i : M.instruction) -> same ("MIR " ^ i.iid) i.ids.cell i.ids.node) (M.instructions m d.id)
    end
  in
  List.iter check_document (M.docs m);
  List.rev !out
