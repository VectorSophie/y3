(** Facts about Korean that the grammar needs: whether a word ends in a final consonant
    (받침), and which particle allomorph is canonical after it. *)

type ending = Vowel | Rieul | Consonant
type pair = Topic | Subject | Object | Direction | And

val ending_of : string -> ending option
(** How a written word ends when read aloud: an integer by its Sino-Korean reading
    (3 → 삼, 10 → 십), a quoted text by its last character; [None] for anything else,
    such as Latin text. *)

val allomorphs : pair -> string * string
(** (after a consonant, after a vowel): 은/는, 이/가, 을/를, 으로/로, 과/와. *)

val canonical_particle : pair -> ending -> string
