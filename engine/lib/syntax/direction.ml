(** The words for direction: compass headings, body turns and relative steps. *)

type compass = East | West | South | North
type turn = Right | Left | Around | Up | Down
type relative = Forward | Back | Rightward | Leftward | Upward | Downward

let compass_name = function East -> "east" | West -> "west" | South -> "south" | North -> "north"
let turn_name = function Right -> "right" | Left -> "left" | Around -> "around" | Up -> "up" | Down -> "down"

let relative_name = function
  | Forward -> "forward" | Back -> "back" | Rightward -> "right" | Leftward -> "left" | Upward -> "up" | Downward -> "down"
