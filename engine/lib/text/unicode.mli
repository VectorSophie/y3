(** Unicode as the language reads it. Classes follow ECMAScript regular expressions, so
    that names and spacing mean what they mean in the specification's patterns:
    [\p{L}], [\p{N}] and [\s]. Text is UTF-8 throughout; positions are reported in
    UTF-16 code units, as editors count them. *)

val is_letter : Uchar.t -> bool
(** General category L (Lu, Ll, Lt, Lm, Lo). *)

val is_number : Uchar.t -> bool
(** General category N (Nd, Nl, No). *)

val is_space : Uchar.t -> bool
(** ECMAScript [\s]: WhiteSpace and LineTerminator. *)

val decode : string -> Uchar.t array
(** The scalar values of a UTF-8 string; malformed bytes decode to U+FFFD. *)

val encode : Uchar.t array -> int -> int -> string
(** [encode a i j] is the UTF-8 text of [a.(i) .. a.(j-1)]. *)

val of_uchar : Uchar.t -> string
val utf16_length : string -> int
val uchar_utf16 : Uchar.t -> int
(** UTF-16 code units of one scalar: 1 or 2. *)

val length : string -> int
(** Scalar values in a UTF-8 string. *)

val trim : string -> string
val trim_start : string -> string
val trim_end : string -> string
(** ECMAScript [trim]: [\s] removed from either end. *)

val collapse_spaces : string -> string
(** Runs of [\s] become one space (ECMAScript [replace(/\s+/g, " ")]); not trimmed. *)

val starts_with : prefix:string -> string -> bool
val ends_with : suffix:string -> string -> bool
val chop_suffix : suffix:string -> string -> string
val chop_prefix : prefix:string -> string -> string
(** The string without the affix, or as it is when it does not have it. *)
val contains : sub:string -> string -> bool
val index_of : sub:string -> ?from:int -> string -> int option
(** Byte index of the first occurrence. *)

val split_on : sep:string -> string -> string list
(** ECMAScript [split(sep)] for a non-empty separator. *)

val is_name : ?dash:bool -> string -> bool
(** [^[\p{L}_][\p{L}\p{N}_]*$], with ['-'] allowed after the first character when
    [dash] is set. *)

val name_prefix : string -> int
(** Bytes of the longest prefix matching [^[\p{L}_][\p{L}\p{N}_]*], or 0. *)

val is_digits : string -> bool
(** [^\d+$] (ASCII digits). *)

val compare_utf16 : string -> string -> int
(** ECMAScript string order ([<]): by UTF-16 code units, which puts astral characters
    before U+E000–U+FFFF. *)

val lowercase : string -> string
(** ECMAScript [toLowerCase]: full Unicode lowercase mapping. *)

val json_quote : string -> string
(** ECMAScript [JSON.stringify] of a string: quotes, [\b \f \n \r \t], other controls as
    [\u00xx], everything else as is. *)
