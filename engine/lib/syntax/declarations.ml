(* The ※ section's declarations: type expressions, callable signatures, 자료 type
   declarations and 외부 foreign functions. These are syntax, not prose: types are
   written the conventional way (Int, Option<Text>, [Int; 3], []Int).

     type        = "[" "]" type | "[" type ";" INT "]" | name [ "<" type { "," type } ">" ]
     name        = IDENT [ IDENT ]                         (module alias, then type)
     signature   = "(" [ param { "," param } ] ")" [ arrow results ]
     param       = IDENT ":" type
     results     = type | "(" [ type { "," type } ] ")"
     arrow       = "→" | "->"
     declaration = "자료" IDENT [ "<" IDENT { "," IDENT } ">" ] "=" ( record | sum )
     record      = "{" [ IDENT ":" type { "," IDENT ":" type } ] "}"
     sum         = variant { "|" variant }
     variant     = IDENT [ "(" type { "," type } ")" ]
     foreign     = "외부" IDENT IDENT "(" [ fparam { "," fparam } ] ")" [ arrow type ] "=" IDENT { attr }
     fparam      = IDENT ":" [ "출력" ] type               (출력: an out-buffer)
     attr        = "순수" | "해제"                          (pure; frees its pointer) *)

module U = Y3_text.Unicode

type type_ast =
  | Name of string list * type_ast list  (** [type] or [alias; type], with arguments *)
  | Array of type_ast * int
  | Slice of type_ast

type param = { name : string; type_ : type_ast }
type signature = { params : param list; results : type_ast list  (** empty: Unit *) }
type variant = { variant : string; fields : type_ast list }
type body = Record of param list | Sum of variant list
type type_declaration = { name : string; params : string list; body : body }
type foreign_param = { pname : string; out : bool; ptype : type_ast }

type foreign_declaration = {
  library : string;
  fname : string;
  fparams : foreign_param list;
  result : type_ast option;
  symbol : string;
  pure : bool;
  frees : bool;
}

exception Declaration_error of string

let error m = raise (Declaration_error m)

let tokenize text =
  let tokens = ref [] and i = ref 0 and n = String.length text in
  while !i < n do
    let rest = String.sub text !i (n - !i) in
    let a = U.decode rest in
    if U.is_space a.(0) then i := !i + String.length (U.of_uchar a.(0))
    else
      let word =
        let k = U.name_prefix rest in
        if k > 0 then Some (String.sub rest 0 k)
        else
          let d = ref 0 in
          while !d < String.length rest && rest.[!d] >= '0' && rest.[!d] <= '9' do incr d done;
          if !d > 0 then Some (String.sub rest 0 !d)
          else if String.starts_with ~prefix:"->" rest then Some "->"
          else if String.starts_with ~prefix:"→" rest then Some "→"
          else if String.contains "()[]{}<>,:;|=" rest.[0] then Some (String.make 1 rest.[0])
          else None
      in
      match word with
      | Some w -> tokens := (if w = "->" then "→" else w) :: !tokens; i := !i + String.length w
      | None -> error (Printf.sprintf "unexpected '%s'" (U.of_uchar a.(0)))
  done;
  ref (List.rev !tokens)

let peek ?(offset = 0) t = List.nth_opt !t offset
let found t = match peek t with None -> "the end" | Some f -> Printf.sprintf "'%s'" f
let next t = match !t with x :: r -> t := r; x | [] -> error "unexpected end"
let accept t tok = match !t with x :: r when x = tok -> t := r; true | _ -> false
let expect t tok = if not (accept t tok) then error (Printf.sprintf "expected '%s' but found %s" tok (found t))
let is_ident_token s = U.name_prefix s = String.length s && s <> "" && not (s.[0] >= '0' && s.[0] <= '9')
let is_ident ?(offset = 0) t = match peek ~offset t with Some s -> is_ident_token s | None -> false
let ident t what = if is_ident t then next t else error (Printf.sprintf "expected %s but found %s" what (found t))
let finish t = match peek t with Some f -> error (Printf.sprintf "unexpected '%s' at the end" f) | None -> ()

let list t close item =
  if accept t close then []
  else begin
    let items = ref [ item () ] in
    while accept t "," do items := item () :: !items done;
    expect t close;
    List.rev !items
  end

let rec type_ t =
  if accept t "[" then
    if accept t "]" then Slice (type_ t)
    else begin
      let element = type_ t in
      expect t ";";
      let length = next t in
      if not (U.is_digits length) then error (Printf.sprintf "an array length is a whole number, not '%s'" length);
      expect t "]";
      match int_of_string_opt length with Some n -> Array (element, n) | None -> error (Printf.sprintf "an array length is at most %d, not %s" max_int length)
    end
  else
    let first = ident t "a type" in
    let path = if is_ident t then [ first; ident t "a type" ] else [ first ] in
    let args = if accept t "<" then list t ">" (fun () -> type_ t) else [] in
    Name (path, args)

let whole text parse = let t = tokenize text in let r = parse t in finish t; r
let parse_type text = whole text type_

let parse_signature text =
  whole text (fun t ->
      expect t "(";
      let params = list t ")" (fun () -> let name = ident t "a parameter name" in expect t ":"; { name; type_ = type_ t }) in
      if not (accept t "→") then { params; results = [] }
      else { params; results = (if accept t "(" then list t ")" (fun () -> type_ t) else [ type_ t ]) })

let parse_type_declaration text =
  whole text (fun t ->
      expect t "자료";
      let name = ident t "the type's name" in
      let params = if accept t "<" then list t ">" (fun () -> ident t "a type parameter") else [] in
      expect t "=";
      if accept t "{" then
        let fields = list t "}" (fun () -> let field = ident t "a field name" in expect t ":"; { name = field; type_ = type_ t }) in
        { name; params; body = Record fields }
      else begin
        let variants = ref [] in
        let continue = ref true in
        while !continue do
          let variant = ident t "a variant name" in
          let fields = if accept t "(" then list t ")" (fun () -> type_ t) else [] in
          variants := { variant; fields } :: !variants;
          continue := accept t "|"
        done;
        { name; params; body = Sum (List.rev !variants) }
      end)

let parse_foreign_declaration text =
  whole text (fun t ->
      expect t "외부";
      let library = ident t "the library's alias" in
      let fname = ident t "the function's name" in
      expect t "(";
      let fparams = list t ")" (fun () -> let pname = ident t "a parameter name" in expect t ":"; let out = accept t "출력" in { pname; out; ptype = type_ t }) in
      let result = if accept t "→" then Some (type_ t) else None in
      expect t "=";
      let symbol = ident t "the exported symbol" in
      let pure = ref false and frees = ref false in
      while peek t <> None do
        let attr = next t in
        if attr = "순수" && not !pure then pure := true
        else if attr = "해제" && not !frees then frees := true
        else error (Printf.sprintf "'%s' is not 순수 or 해제, or is written twice" attr)
      done;
      { library; fname; fparams; result; symbol; pure = !pure; frees = !frees })
