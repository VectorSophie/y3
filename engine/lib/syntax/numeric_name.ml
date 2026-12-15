(** The numeric types a literal can name: 255u8, -1i128, 10bigint, 1.5f32. *)

type t = I8 | I16 | I32 | I64 | I128 | U8 | U16 | U32 | U64 | U128 | Bigint | F32 | F64

let all = [ I8; I16; I32; I64; I128; U8; U16; U32; U64; U128; Bigint; F32; F64 ]

let to_string = function
  | I8 -> "i8" | I16 -> "i16" | I32 -> "i32" | I64 -> "i64" | I128 -> "i128"
  | U8 -> "u8" | U16 -> "u16" | U32 -> "u32" | U64 -> "u64" | U128 -> "u128"
  | Bigint -> "bigint" | F32 -> "f32" | F64 -> "f64"

let of_string s = List.find_opt (fun n -> to_string n = s) all
let is_float = function F32 | F64 -> true | _ -> false
