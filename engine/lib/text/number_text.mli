(** Floats written as ECMAScript writes them, the language's reference for float text. *)

val to_string : float -> string
(** [Number.prototype.toString]: the shortest digits that read back exactly. *)

val fround : float -> float
(** [Math.fround]: the nearest single-precision value. *)

val to_precision : float -> int -> float
(** [Number(x.toPrecision p)]: [x] rounded to [p] significant digits. *)

val format_float : float -> int -> string
(** How Y3 writes a float of width 32 or 64: shortest text that reads back at that width,
    always with a point or an exponent; [NaN], [+Inf], [-Inf], [-0.0]. *)
