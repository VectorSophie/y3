(* The pointer's orientation: a forward and an up direction, both along the axes and
   perpendicular to each other. There are exactly 24 such pairs, the rotations of a cube.
   Right is derived: right = up × forward.

   World axes: east +x, south +y (rows go down the page), up +z (floors). *)

type direction = East | West | South | North | Up | Down
type t = { forward : direction; up : direction }

let directions = [ East; West; South; North; Up; Down ]

(* How directions are written in Y3 (manifest values and sentences). *)
let korean = function East -> "동" | West -> "서" | South -> "남" | North -> "북" | Up -> "위" | Down -> "아래"
let name = function East -> "east" | West -> "west" | South -> "south" | North -> "north" | Up -> "up" | Down -> "down"
let of_name s = List.find_opt (fun d -> name d = s) directions
let of_korean s = List.find_opt (fun d -> korean d = s) directions
let opposite = function East -> West | West -> East | South -> North | North -> South | Up -> Down | Down -> Up
let vector = function East -> (1, 0, 0) | West -> (-1, 0, 0) | South -> (0, 1, 0) | North -> (0, -1, 0) | Up -> (0, 0, 1) | Down -> (0, 0, -1)
let of_vector v = List.find (fun d -> vector d = v) directions
let cross (ax, ay, az) (bx, by, bz) = ((ay * bz) - (az * by), (az * bx) - (ax * bz), (ax * by) - (ay * bx))
let default = { forward = South; up = Up }
let is_valid { forward; up } = forward <> up && forward <> opposite up
let all = List.concat_map (fun forward -> List.filter_map (fun up -> if is_valid { forward; up } then Some { forward; up } else None) directions) directions
let right o = of_vector (cross (vector o.up) (vector o.forward))
let label o = korean o.forward ^ "/" ^ korean o.up

(* Turns, in the body frame. Yaw keeps up; pitch keeps right. *)
let turn o : Y3_syntax.Direction.turn -> t = function
  | Right -> { o with forward = right o }
  | Left -> { o with forward = opposite (right o) }
  | Around -> { o with forward = opposite o.forward }
  | Up -> { forward = o.up; up = opposite o.forward }
  | Down -> { forward = opposite o.up; up = o.forward }

(* Facing a compass direction levels the pointer: up becomes 위 again. *)
let face : Y3_syntax.Direction.compass -> t = function
  | East -> { forward = East; up = Up }
  | West -> { forward = West; up = Up }
  | South -> { forward = South; up = Up }
  | North -> { forward = North; up = Up }

let world o : Y3_syntax.Direction.relative -> direction = function
  | Forward -> o.forward
  | Back -> opposite o.forward
  | Rightward -> right o
  | Leftward -> opposite (right o)
  | Upward -> o.up
  | Downward -> opposite o.up
