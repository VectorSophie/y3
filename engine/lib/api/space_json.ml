(** Spaces, manifests, orientations and loaded documents as JSON, in the TypeScript shapes. *)

open Json
open Y3_space
module O = Orientation

let map pairs = obj [ ("$map", `List (List.map (fun (k, v) -> `List [ str k; str v ]) pairs)) ]
let orientation (o : O.t) = obj [ ("forward", str (O.name o.forward)); ("up", str (O.name o.up)) ]

let cell (c : Volume.cell) = obj ([ ("sentence", opt str c.sentence) ] @ some "ids" Syntax_json.ids c.ids)

let plane (p : Volume.plane) =
  obj [ ("width", int p.width); ("height", int p.height); ("rows", `List (Array.to_list (Array.map (fun r -> `List (Array.to_list (Array.map cell r))) p.rows))) ]

let space (s : Volume.t) =
  obj
    [ ("manifest", opt str s.manifest);
      ( "layers",
        `List
          (Array.to_list
             (Array.map
                (fun (l : Volume.layer) ->
                  obj
                    [ ("z", int l.z); ("plane", plane l.plane);
                      ("presentation", match l.presentation with Inline -> obj [ ("kind", str "inline") ] | Named n -> obj [ ("kind", str "named"); ("name", str n) ]) ])
                s.layers)) ) ]

let manifest (m : Manifest.t) =
  let x, y, z = m.start.position in
  obj
    [ ("name", opt str m.name);
      ("start", obj [ ("position", obj [ ("x", int x); ("y", int y); ("z", int z) ]); ("orientation", orientation m.start.orientation) ]);
      ("maxSteps", int m.max_steps); ("imports", map m.imports); ("foreign", map m.foreign);
      ("test", opt (fun (t : Manifest.test) -> obj [ ("output", opt (list str) t.output); ("status", str t.status); ("stdin", str t.stdin) ]) m.test) ]

let loaded (d : Y3_container.Document.t) =
  obj
    [ ("ast", opt Syntax_json.document d.ast); ("space", opt space d.space); ("manifest", opt manifest d.manifest);
      ("diagnostics", list Syntax_json.diagnostic d.diagnostics) ]

let orientations () =
  let turns = Y3_syntax.Direction.[ Right; Left; Around; Up; Down ] and relatives = Y3_syntax.Direction.[ Forward; Back; Rightward; Leftward; Upward; Downward ] in
  obj
    [ ( "orientations",
        list
          (fun o ->
            obj
              [ ("orientation", orientation o); ("label", str (O.label o)); ("right", str (O.name (O.right o)));
                ("turns", obj (List.map (fun t -> (Y3_syntax.Direction.turn_name t, orientation (O.turn o t))) turns));
                ("world", obj (List.map (fun r -> (Y3_syntax.Direction.relative_name r, str (O.name (O.world o r)))) relatives)) ])
          O.all );
      ("faces", obj (List.map (fun c -> (Y3_syntax.Direction.compass_name c, orientation (O.face c))) Y3_syntax.Direction.[ East; West; South; North ])) ]
