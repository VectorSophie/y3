(** Stable identities of authored program elements (docs/internals/editor-model.md). The
    editor model creates and keeps them; the compiler and the runtime only carry them,
    from the layout AST into provenance, the debug map, bytecode and traces. *)

type cell = {
  document : string;
  module_ : string;
  plane : string;
  cell : string;
  node : string option;  (** the cell's statement; [None] for a blank cell *)
}
