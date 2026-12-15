(** The sentences Y3 understands, as parsed from Korean. Present-tense sentences are acts;
    past and future sentences are relations. Nothing here is executable: semantics turns
    these into typed IR. *)

type anchor = At_start  (** 처음 *) | At_end  (** 끝 *)
type spoken_op = Plus  (** 더하기 *) | Minus  (** 빼기 *) | Times  (** 곱하기 *) | Divided  (** 나누기 *)

type expr =
  | Int of Z.t * Numeric_name.t option  (** 255u8, -1i128, 10bigint *)
  | Float of float * Numeric_name.t option  (** 1.5, 1.5f32 *)
  | Rune of int  (** '가', '\n': a Unicode scalar value *)
  | Text of string
  | Bool of bool  (** 참, 거짓 *)
  | Noun of string  (** a noun, or a constructor with no fields *)
  | Anchored of anchor * string  (** 처음의 N, 끝의 N *)
  | Moment of { moment : string; next : bool; name : string }
      (** 갑 때의 N (N at the last 갑), 다음 갑 때의 N (at the next 갑) *)
  | Field of expr * string  (** 위치의 가로 *)
  | Index of expr * expr  (** 수들의 0번 *)
  | Arith of spoken_op * expr * expr
      (** 베타 더하기 1; 곱하기 and 나누기 bind tighter, each level left to right *)

type place_step = Step_field of string | Step_index of expr
type place = { noun : string; steps : place_step list }

type lint = { code : string; severity : Diagnostic.severity; message : string }

type call_reading = {
  targets : string list;  (** nouns that receive the results: 몫과 나머지는 … *)
  callee : string list;  (** [name] or [namespace; name] *)
  lint : lint list;  (** orthography for this reading's particles, reported if chosen *)
}
(** [나이 계산: 3] is namespace 나이 and callable 계산, or target 나(이) and callable 계산.
    Morphology cannot tell, so every well-formed reading is kept (two-word callee first)
    and name resolution takes the namespaced one only when that namespace exists. *)

type call = {
  readings : call_reading list;
  args : expr list;
  fields : string list option;  (** named arguments, in the order written *)
}

type pattern =
  | Wildcard
  | Literal of expr  (** an [Int], [Text], [Bool] or [Rune] *)
  | Name of string list * pattern list option

type arm = { pattern : pattern; body : expr }
type match_ = { scrutinee : expr; arms : arm list }

type act =
  | Assign of place * expr  (** N은 E이다, N의 F는 E이다 *)
  | Call of call  (** [f: …], [N은 f: …], [N과 M은 ns f: …] *)
  | Match of string * match_  (** [N은 E에 따라: …] *)
  | Return of expr list  (** E을 돌려준다, E와 F를 돌려준다, 돌아간다 *)
  | Declare of string  (** N은 미정이다 *)
  | Add of place * expr  (** N에 E을 더한다 *)
  | Subtract of place * expr  (** N에서 E을 뺀다 *)
  | Multiply of place * expr  (** N에 E을 곱한다 *)
  | Divide of place * expr  (** N을 E로 나눈다 *)
  | Say of expr  (** E을 말한다 *)
  | Receive of string  (** N이 다음에서 온다 *)
  | Send of string  (** N을 전으로 보낸다 *)
  | Turn of Direction.turn  (** 오른쪽을 본다 *)
  | Face of Direction.compass  (** 동쪽을 본다 *)
  | Step of Direction.relative  (** 앞으로 간다 *)
  | Floor of int  (** 위층으로 간다 (1), 아래층으로 간다 (-1) *)
  | Anchor  (** 여기가 처음이다 *)
  | Mark of string  (** 이때가 갑이다 *)
  | Back  (** 끝은 처음이다 *)
  | End  (** 끝이다 *)

type order = Gt | Lt | Ge | Le

type relation =
  | Assert of { noun : string; anchor : anchor option; value : expr }  (** (처음의) N은 E이었다 *)
  | Promise of { noun : string; anchor : anchor option; value : expr }  (** (끝의) N은 E일 것이다 *)
  | Fixed  (** 처음은 끝이었다 *)
  | Order of { noun : string; anchor : anchor option; op : order; value : expr }  (** N은 E보다 컸다 *)

type condition = { left : expr; right : expr; negated : bool; order : order option }
type sentence = Act of act | Relation of relation | When of condition * act

let anchor_word = function At_start -> "처음" | At_end -> "끝"
let spoken_word = function Plus -> "더하기" | Minus -> "빼기" | Times -> "곱하기" | Divided -> "나누기"
let order_name = function Gt -> "gt" | Lt -> "lt" | Ge -> "ge" | Le -> "le"

(* A sentence without the parser's remarks on its spelling: two sentences are the same when
   these are equal. *)
let without_lint sentence =
  let call c = { c with readings = List.map (fun r -> { r with lint = [] }) c.readings } in
  let act = function Call c -> Call (call c) | a -> a in
  match sentence with Act a -> Act (act a) | When (c, a) -> When (c, act a) | Relation _ as r -> r
