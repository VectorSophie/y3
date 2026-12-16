(** The syntax tree of a Y3 document: what was written, including comments and whether a
    plane was inline or referenced, but nothing about how a program runs. *)

type position = { line : int; column : int }
(** 1-based; the column counts UTF-16 code units, as editors do. *)

type span = { start : position; end_ : position }
type comment = { text : string; span : span }  (** after "#", trailing spaces removed *)

type cell = {
  text : string option;
      (** [None] for an empty cell "[ ]"; otherwise the sentence, whitespace outside quotes
          collapsed to single spaces and trimmed *)
  span : span;
  ids : Ids.cell option;  (** attached by the editor model, never by the parser *)
}

type row = { cells : cell list; span : span }
type notation = Cells | Verse

type inline_plane = {
  rows : row list;
  span : span;
  notation : notation;  (** presentation only, like indentation *)
  label : string option;  (** names an inline floor ("⟦ 주체"); carries no meaning *)
  breaks : int list;  (** rows preceded by a blank line, kept for the formatter *)
}

type plane_ref = { name : string; span : span; ref_notation : notation }
type plane = Inline of inline_plane | Ref of plane_ref
type plane_slot = { plane : plane; comments : comment list }

type definition = {
  name : string;
  signature : string option;
      (** a callable plane's signature as written, e.g. "(수: Int) → Int" *)
  plane : inline_plane;
  comments : comment list;
  span : span;
}

type declaration = { name : string; text : string; comments : comment list; span : span }
(** One line of the ※ section: "자료 점 = { 가로: Int, 세로: Int }", whitespace collapsed. *)

type appendix = {
  comments : comment list;  (** written just before "※" *)
  declarations : declaration list;
  definitions : definition list;
  span : span;
}

type front_matter = { text : string; span : span }

type document = {
  front_matter : front_matter option;
  volume : plane_slot list;  (** index = z; empty only in a library module *)
  appendix : appendix option;
  trailing_comments : comment list;
}

let plane_span = function Inline p -> p.span | Ref r -> r.span
