(* The standard library: every built-in callable, by namespace. *)

open Value
module U = Y3_text.Unicode
module C = Callable

let t_ = Types.Param "T"
let k_ = Types.Param "K"
let v_ = Types.Param "V"
let e_ = Types.Param "E"
let option t = Types.named "Option" [ t ]
let result t e = Types.named "Result" [ t; e ]
let list_of t = Types.named "List" [ t ]
let data type_ variant fields = Data { type_; variant = Some variant; fields }
let some v = data "Option" "Some" [ v ]
let none = data "Option" "None" []
let ok v = data "Result" "Ok" [ v ]
let err v = data "Result" "Err" [ v ]
let as_text = function Text s -> s | _ -> Fault.broken "a Text"
let as_int = function Int z -> z | _ -> Fault.broken "an integer"
let as_float = function Float (f, _) -> f | _ -> Fault.broken "a float"
let as_list = function List l -> l | _ -> Fault.broken "a List"
let int n = Int (Z.of_int n)

(* A checked position for an element (below [length]) or a bound (up to [length]). *)
let position value length what =
  let limit = if what = `Element then length - 1 else length in
  if Z.sign value < 0 || Z.gt value (Z.of_int limit) then
    Fault.fault "%s %s is out of range for %d element%s" (if what = `Element then "index" else "bound") (Z.to_string value) length (if length = 1 then "" else "s");
  Z.to_int value

let sig_ ?(type_params = []) ?(bounds = []) ?rest params result : C.signature = { type_params; bounds; params; rest; result }
let pure ?type_params ?bounds ?rest params result apply = (sig_ ?type_params ?bounds ?rest params result, C.Pure apply)
let effectful ?(redact = false) ?denied capability params result perform = (sig_ params result, C.Effect { perform; capability; denied; redact })

(* The callables of one namespace: id "<prefix>.<key>", spelled "<korean> <name>". *)
let namespace prefix korean entries =
  List.map (fun (key, name, ((signature : C.signature), body)) -> { C.id = prefix ^ "." ^ key; namespace = korean; name; signature; body }) entries

(* ---- std/io (표준). 말한다 lowers to 줄출력. Input is grounded: a read value is concrete. *)

(* The pieces of a 형식 template: text between "{}" holes; "{{" and "}}" are braces. *)
let template_parts template =
  let n = String.length template in
  let rec go i current parts =
    if i >= n then Some (List.rev (Buffer.contents current :: parts))
    else
      let two = if i + 1 < n then String.sub template i 2 else "" in
      if two = "{{" || two = "}}" then (Buffer.add_char current two.[0]; go (i + 2) current parts)
      else if two = "{}" then (let p = Buffer.contents current in go (i + 2) (Buffer.create 16) (p :: parts))
      else if template.[i] = '{' || template.[i] = '}' then None
      else (Buffer.add_char current template.[i]; go (i + 1) current parts)
  in
  go 0 (Buffer.create 16) []

let format = function
  | template :: values ->
      let tpl = as_text template in
      let parts = match template_parts tpl with Some p -> p | None -> Fault.fault "'%s' is not a template: a lone '{' or '}' must be doubled" tpl in
      let n = List.length values in
      if List.length parts - 1 <> n then Fault.fault "the template has %d '{}' for %d value%s" (List.length parts - 1) n (if n = 1 then "" else "s");
      Text (String.concat "" (List.mapi (fun i p -> p ^ match List.nth_opt values i with Some v -> render v | None -> "") parts))
  | [] -> Fault.broken "a template"

let io =
  namespace "std.io" "표준"
    [ ("print", "출력", (sig_ ~type_params:[ "T" ] [ t_ ] Types.unit, C.Output false));
      ("println", "줄출력", (sig_ ~type_params:[ "T" ] [ t_ ] Types.unit, C.Output true));
      ("format", "형식", pure ~rest:`Any [ Types.text ] Types.text (fun args _ -> format args));
      ("readLine", "줄읽기", effectful Host.Stdin [] (option Types.text) (fun _ ctx _ -> match ctx.host.read_line () with Some l -> some (Text l) | None -> none));
      ("readToken", "낱말읽기", effectful Host.Stdin [] (option Types.text) (fun _ ctx _ -> match ctx.host.read_token () with Some t -> some (Text t) | None -> none)) ]

(* ---- std/text (글). Text is a sequence of Unicode scalar values, stored as UTF-8:
   길이 counts scalars, 바이트길이 UTF-8 bytes, 글자수 grapheme clusters (UAX #29). *)

let scalars s = Array.to_list (Array.map U.of_uchar (U.decode s))
let parse_error kind m = err (data "ParseError" kind [ Text m ])

let parse_integer source =
  let digits = match source with "" -> "" | s when s.[0] = '+' || s.[0] = '-' -> String.sub s 1 (String.length s - 1) | s -> s in
  if not (U.is_digits digits) then parse_error "Invalid" (Printf.sprintf "'%s' is not an integer" source)
  else
    let v = Z.of_string (if source.[0] = '+' then digits else source) in
    match Types.integer_range "i64" with
    | Some (lo, hi) when Z.lt v lo || Z.gt v hi -> parse_error "OutOfRange" (source ^ " does not fit in i64")
    | _ -> ok (Int v)

(* A sign, digits with an optional point and fraction (or a point and digits), and an
   optional exponent. *)
let is_decimal s =
  let n = String.length s and i = ref 0 in
  let digits () = let st = !i in while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done; !i - st in
  if !i < n && (s.[!i] = '+' || s.[!i] = '-') then incr i;
  let whole = digits () in
  let ok_mantissa =
    if whole > 0 then (if !i < n && s.[!i] = '.' then (incr i; ignore (digits ())); true)
    else if !i < n && s.[!i] = '.' then (incr i; digits () > 0)
    else false
  in
  ok_mantissa
  && ((!i >= n)
     || ((s.[!i] = 'e' || s.[!i] = 'E')
        && (incr i; if !i < n && (s.[!i] = '+' || s.[!i] = '-') then incr i; digits () > 0 && !i >= n)))

let parse_float source =
  match source with
  | "NaN" -> ok (Float (Float.nan, 64))
  | "+Inf" | "Inf" -> ok (Float (Float.infinity, 64))
  | "-Inf" -> ok (Float (Float.neg_infinity, 64))
  | s when is_decimal s -> ok (Float (float_of_string s, 64))
  | s -> parse_error "Invalid" (Printf.sprintf "'%s' is not a number" s)

let graphemes s = Uuseg_string.fold_utf_8 `Grapheme_cluster (fun n _ -> n + 1) 0 s
let text_ = Types.text

let text_library =
  namespace "std.text" "글"
    [ ("length", "길이", pure [ text_ ] Types.i64 (fun a _ -> int (U.length (as_text (List.hd a)))));
      ("byteLength", "바이트길이", pure [ text_ ] Types.i64 (fun a _ -> int (String.length (as_text (List.hd a)))));
      ("graphemes", "글자수", pure [ text_ ] Types.i64 (fun a _ -> int (graphemes (as_text (List.hd a)))));
      ("contains", "포함", pure [ text_; text_ ] Types.bool (fun a _ -> match a with [ s; x ] -> Bool (U.contains ~sub:(as_text x) (as_text s)) | _ -> Fault.broken "two Texts"));
      ("startsWith", "시작함", pure [ text_; text_ ] Types.bool (fun a _ -> match a with [ s; x ] -> Bool (String.starts_with ~prefix:(as_text x) (as_text s)) | _ -> Fault.broken "two Texts"));
      ("endsWith", "끝남", pure [ text_; text_ ] Types.bool (fun a _ -> match a with [ s; x ] -> Bool (String.ends_with ~suffix:(as_text x) (as_text s)) | _ -> Fault.broken "two Texts"));
      ( "slice",
        "자르기",
        pure [ text_; Types.i64; Types.i64 ] text_ (fun args _ ->
            match args with
            | [ s; from; to_ ] ->
                let all = U.decode (as_text s) in
                let n = Array.length all in
                let a = position (as_int from) n `Bound in
                let b = position (as_int to_) n `Bound in
                if a > b then Fault.fault "a subtext cannot start at %d and end at %d" a b;
                Text (U.encode all a b)
            | _ -> Fault.broken "a Text and two bounds") );
      ( "split",
        "나누기",
        (* An empty separator splits between runes. *)
        pure [ text_; text_ ] (list_of text_) (fun args _ ->
            match args with
            | [ s; sep ] -> List (List.map (fun x -> Text x) (if as_text sep = "" then scalars (as_text s) else U.split_on ~sep:(as_text sep) (as_text s)))
            | _ -> Fault.broken "two Texts") );
      ("join", "잇기", pure [ list_of text_; text_ ] text_ (fun args _ -> match args with [ xs; sep ] -> Text (String.concat (as_text sep) (List.map as_text (as_list xs))) | _ -> Fault.broken "a List and a Text"));
      ("runes", "문자들", pure [ text_ ] (list_of Types.rune) (fun a _ -> List (Array.to_list (Array.map (fun u -> Rune (Uchar.to_int u)) (U.decode (as_text (List.hd a)))))));
      ("fromRunes", "모으기", pure [ list_of Types.rune ] text_ (fun a _ -> Text (String.concat "" (List.map (function Rune r -> rune_text r | _ -> rune_text 0) (as_list (List.hd a))))));
      ( "rune",
        "문자",
        (* A scalar value: U+0000–U+10FFFF without the surrogates. *)
        pure [ Types.Prim "u32" ] (option Types.rune) (fun a _ ->
            let v = Z.to_int (as_int (List.hd a)) in
            if v > 0x10ffff || (v >= 0xd800 && v <= 0xdfff) then none else some (Rune v)) );
      ("parseInt", "정수로", pure [ text_ ] (result Types.i64 (Types.named "ParseError" [])) (fun a _ -> parse_integer (as_text (List.hd a))));
      ("parseFloat", "실수로", pure [ text_ ] (result Types.f64 (Types.named "ParseError" [])) (fun a _ -> parse_float (as_text (List.hd a))));
      ("show", "글로", pure ~type_params:[ "T" ] [ t_ ] text_ (fun a _ -> Text (render (List.hd a)))) ]

(* ---- std/math (수학): generic over one numeric type at a time; integers stay checked. *)

let width = function Float (_, w) -> w | _ -> 64
let float_op f = fun a _ -> let x = List.hd a in float ~width:(width x) (f (as_float x))

(* Half away from zero, like Go's math.Round and Rust's f64::round. *)
let round_half_away x = if not (Float.is_finite x) then x else let t = Float.trunc x in if Float.abs (x -. t) >= 0.5 then t +. Float.copy_sign 1. x else t

let pick op = fun args _ ->
  match args with
  | [ a; b ] -> (
      match (a, b) with
      | Float (x, w), _ when Float.is_nan x || (match b with Float (y, _) -> Float.is_nan y | _ -> false) -> float ~width:w Float.nan
      | _ -> if Numeric.order op a b then a else b)
  | _ -> Fault.broken "two numbers"

let number_text = function Int z -> Z.to_string z | Float (f, _) -> Y3_text.Number_text.to_string f | _ -> "?"
let num ?(params = 1) ?(bound = Types.Number) f = pure ~type_params:[ "T" ] ~bounds:[ ("T", C.Kind bound) ] (List.init params (fun _ -> t_)) t_ f

let math =
  namespace "std.math" "수학"
    [ ( "abs",
        "절댓값",
        num (fun a (types : C.types) ->
            match List.hd a with
            | Float (v, w) -> float ~width:w (Float.abs v)
            | v ->
                let n = match v with Int n -> n | _ -> Z.zero in
                Numeric.fit (Numeric.numeric_type types.result_type) (Z.abs n) (fun () -> "|" ^ Z.to_string n ^ "|")) );
      ("min", "최솟값", num ~params:2 (pick Numeric.Lt));
      ("max", "최댓값", num ~params:2 (pick Numeric.Gt));
      ( "clamp",
        "범위",
        num ~params:3 (fun args _ ->
            match args with
            | [ v; a; b ] ->
                if Numeric.order Gt a b then Fault.fault "a range cannot run from %s down to %s" (number_text a) (number_text b);
                if Numeric.order Lt v a then a else if Numeric.order Gt v b then b else v
            | _ -> Fault.broken "three numbers") );
      ("rem", "나머지", num ~params:2 ~bound:Integer (fun args types -> match args with [ a; b ] -> Numeric.arith Rem (Numeric.numeric_type types.result_type) a b | _ -> Fault.broken "two integers"));
      ("sqrt", "제곱근", num ~bound:Float (float_op Float.sqrt));
      ("floor", "내림", num ~bound:Float (float_op Float.floor));
      ("ceil", "올림", num ~bound:Float (float_op Float.ceil));
      ("round", "반올림", num ~bound:Float (float_op round_half_away)) ]

(* ---- 변환: the only way a number changes type (docs/spec/runtime-model.md §1.3). *)
let convert =
  namespace "std.convert" "변환"
    (List.map
       (fun target -> (target, target, pure ~type_params:[ "T" ] ~bounds:[ ("T", C.Kind Number) ] [ t_ ] (Types.Prim target) (fun a _ -> Numeric.convert target (List.hd a))))
       (Types.integer_types @ Types.float_types))

(* ---- Collections: values too; adding to a list makes a new list.
   ponytail: every update copies (O(n)); persistent structures if programs grow large. *)

let map_t = Types.named "Map" [ k_; v_ ]
let set_t = Types.named "Set" [ t_ ]
let list_t = list_of t_
let as_map = function Map m -> m | _ -> failwith "a Map was expected; the type checker should have caught this"
let as_set = function Set s -> s | _ -> failwith "a Set was expected; the type checker should have caught this"
let tk = [ "K"; "V" ]
let kb = [ ("K", C.Key) ]
let tb = [ ("T", C.Key) ]

let lists =
  namespace "std.collections.list" "목록"
    [ ("new", "새", pure ~type_params:[ "T" ] [] list_t (fun _ _ -> List []));
      ("of", "만들기", pure ~type_params:[ "T" ] ~rest:`Same [] list_t (fun xs _ -> List xs));
      ("push", "추가", pure ~type_params:[ "T" ] [ list_t; t_ ] list_t (fun a _ -> match a with [ xs; x ] -> List (as_list xs @ [ x ]) | _ -> Fault.broken "a List"));
      ("length", "길이", pure ~type_params:[ "T" ] [ list_t ] Types.i64 (fun a _ -> int (List.length (as_list (List.hd a)))));
      ( "get",
        "가져오기",
        pure ~type_params:[ "T" ] [ list_t; Types.i64 ] (option t_) (fun a _ ->
            match a with
            | [ xs; i ] -> let l = as_list xs and n = as_int i in if Z.sign n >= 0 && Z.lt n (Z.of_int (List.length l)) then some (List.nth l (Z.to_int n)) else none
            | _ -> Fault.broken "a List") );
      ( "set",
        "바꾸기",
        pure ~type_params:[ "T" ] [ list_t; Types.i64; t_ ] list_t (fun a _ ->
            match a with
            | [ xs; i; x ] -> let l = as_list xs in let p = position (as_int i) (List.length l) `Element in List (List.mapi (fun j y -> if j = p then x else y) l)
            | _ -> Fault.broken "a List") ) ]

let maps =
  namespace "std.collections.map" "사전"
    [ ("new", "새", pure ~type_params:tk ~bounds:kb [] map_t (fun _ _ -> Map []));
      ("insert", "넣기", pure ~type_params:tk ~bounds:kb [ map_t; k_; v_ ] map_t (fun a _ -> match a with [ m; k; v ] -> Map (assoc_set (key k) (k, v) (as_map m)) | _ -> Fault.broken "a Map"));
      ("get", "찾기", pure ~type_params:tk ~bounds:kb [ map_t; k_ ] (option v_) (fun a _ -> match a with [ m; k ] -> (match List.assoc_opt (key k) (as_map m) with Some (_, v) -> some v | None -> none) | _ -> Fault.broken "a Map"));
      ("remove", "빼기", pure ~type_params:tk ~bounds:kb [ map_t; k_ ] map_t (fun a _ -> match a with [ m; k ] -> Map (List.remove_assoc (key k) (as_map m)) | _ -> Fault.broken "a Map"));
      ("has", "포함", pure ~type_params:tk ~bounds:kb [ map_t; k_ ] Types.bool (fun a _ -> match a with [ m; k ] -> Bool (List.mem_assoc (key k) (as_map m)) | _ -> Fault.broken "a Map"));
      ("length", "길이", pure ~type_params:tk ~bounds:kb [ map_t ] Types.i64 (fun a _ -> int (List.length (as_map (List.hd a)))));
      ("keys", "열쇠들", pure ~type_params:tk ~bounds:kb [ map_t ] (list_of k_) (fun a _ -> List (List.map (fun (_, (k, _)) -> k) (as_map (List.hd a))))) ]

let sets =
  namespace "std.collections.set" "집합"
    [ ("new", "새", pure ~type_params:[ "T" ] ~bounds:tb [] set_t (fun _ _ -> Set []));
      ("insert", "넣기", pure ~type_params:[ "T" ] ~bounds:tb [ set_t; t_ ] set_t (fun a _ -> match a with [ s; x ] -> Set (assoc_set (key x) x (as_set s)) | _ -> Fault.broken "a Set"));
      ("has", "포함", pure ~type_params:[ "T" ] ~bounds:tb [ set_t; t_ ] Types.bool (fun a _ -> match a with [ s; x ] -> Bool (List.mem_assoc (key x) (as_set s)) | _ -> Fault.broken "a Set"));
      ("remove", "빼기", pure ~type_params:[ "T" ] ~bounds:tb [ set_t; t_ ] set_t (fun a _ -> match a with [ s; x ] -> Set (List.remove_assoc (key x) (as_set s)) | _ -> Fault.broken "a Set"));
      ("length", "길이", pure ~type_params:[ "T" ] ~bounds:tb [ set_t ] Types.i64 (fun a _ -> int (List.length (as_set (List.hd a)))));
      ("elements", "원소들", pure ~type_params:[ "T" ] ~bounds:tb [ set_t ] (list_of t_) (fun a _ -> List (List.map snd (as_set (List.hd a))))) ]

(* ---- std/fs (파일): synchronous files. Every failure the outside world can cause is an
   ordinary FsError in a Result, never a FAULT. Text is UTF-8. *)

let fs_error = Types.named "FsError" []
let file_t = Types.named "File" []
let failure kind m = err (data "FsError" kind [ Text m ])
let wrap r value = match r with Ok v -> ok (value v) | Error (e : Host.fs_error) -> failure e.kind e.message
let denied () = failure "PermissionDenied" "the host denies filesystem access"

(* As a fatal UTF-8 TextDecoder reads: invalid bytes are an error; a leading BOM is dropped. *)
let decode bytes =
  if not (String.is_valid_utf_8 bytes) then failure "Other" "the file is not valid UTF-8"
  else ok (Text (if String.starts_with ~prefix:"\xef\xbb\xbf" bytes then String.sub bytes 3 (String.length bytes - 3) else bytes))

(* An open file is a handle on a path; the runtime keeps the table. *)
let handle (ctx : C.context) = function
  | Resource { id; _ } -> (
      match Hashtbl.find_opt ctx.files id with
      | Some f -> if f.open_ then Ok f else Error (failure "Closed" (f.path ^ " is closed"))
      | None -> failwith "a File was expected; the type checker should have caught this")
  | _ -> failwith "a File was expected; the type checker should have caught this"

let open_ (ctx : C.context) path =
  let id = Hashtbl.length ctx.files + 1 in
  Hashtbl.replace ctx.files id { path; open_ = true };
  ok (Resource { resource = File; id })

let fs_effect ?redact params result perform = effectful ?redact ~denied Host.Filesystem params result perform

let fs =
  namespace "std.fs" "파일"
    [ ("read", "읽기", fs_effect ~redact:true [ text_ ] (result text_ fs_error) (fun a ctx _ -> match ctx.host.read_file (as_text (List.hd a)) with Ok b -> decode b | Error e -> failure e.kind e.message));
      ("write", "쓰기", fs_effect [ text_; text_ ] (result Types.unit fs_error) (fun a ctx _ -> match a with [ p; body ] -> wrap (ctx.host.write_file (as_text p) (as_text body)) (fun () -> Unit) | _ -> Fault.broken "a path"));
      ("exists", "존재", effectful Host.Filesystem [ text_ ] Types.bool (fun a ctx _ -> Bool (Result.is_ok (ctx.host.stat (as_text (List.hd a))))));
      ( "metadata",
        "정보",
        fs_effect [ text_ ] (result (Types.named "FileInfo" []) fs_error) (fun a ctx _ ->
            wrap (ctx.host.stat (as_text (List.hd a))) (fun (size, directory) -> Data { type_ = "FileInfo"; variant = None; fields = [ Int size; Bool directory ] })) );
      ( "open",
        "열기",
        (* An existing file, for reading and appending. *)
        fs_effect [ text_ ] (result file_t fs_error) (fun a ctx _ ->
            let path = as_text (List.hd a) in
            match ctx.host.stat path with Error e -> failure e.kind e.message | Ok (_, true) -> failure "IsDirectory" (path ^ " is a directory") | Ok _ -> open_ ctx path) );
      ( "create",
        "만들기",
        (* A new, empty file (an existing one is emptied). *)
        fs_effect [ text_ ] (result file_t fs_error) (fun a ctx _ ->
            let path = as_text (List.hd a) in
            match ctx.host.write_file path "" with Ok () -> open_ ctx path | Error e -> failure e.kind e.message) );
      ( "readHandle",
        "내용",
        fs_effect ~redact:true [ file_t ] (result text_ fs_error) (fun a ctx _ ->
            match handle ctx (List.hd a) with Error e -> e | Ok h -> ( match ctx.host.read_file h.path with Ok b -> decode b | Error e -> failure e.kind e.message)) );
      ( "append",
        "덧쓰기",
        fs_effect [ file_t; text_ ] (result Types.unit fs_error) (fun a ctx _ ->
            match a with [ f; body ] -> ( match handle ctx f with Error e -> e | Ok h -> wrap (ctx.host.append_file h.path (as_text body)) (fun () -> Unit)) | _ -> Fault.broken "a File") );
      ("close", "닫기", fs_effect [ file_t ] (result Types.unit fs_error) (fun a ctx _ -> match handle ctx (List.hd a) with Error e -> e | Ok h -> h.open_ <- false; ok Unit));
      ( "join",
        "경로잇기",
        (* POSIX-style: a second absolute path replaces the first; one '/' between parts. *)
        pure [ text_; text_ ] text_ (fun a _ ->
            match a with
            | [ x; y ] ->
                let x = as_text x and y = as_text y in
                let rec strip s = if String.ends_with ~suffix:"/" s then strip (String.sub s 0 (String.length s - 1)) else s in
                Text (if String.starts_with ~prefix:"/" y || x = "" then y else strip x ^ "/" ^ y)
            | _ -> Fault.broken "two paths") ) ]

(* ---- std/clock (시계): a reading is a grounded event, an i64, never a temporal symbol. *)
let clock =
  namespace "std.clock" "시계"
    [ ("now", "지금", effectful Host.Clock [] Types.i64 (fun _ ctx _ -> Int (ctx.host.now_millis ())));
      ("monotonic", "단조", effectful Host.Clock [] Types.i64 (fun _ ctx _ -> Int (ctx.host.monotonic_nanos ()))) ]

(* ---- 선택 and 결과: 아니면 supplies a default; 꺼내기 asserts there is a value. *)
let choice =
  let payload variant = function Data { variant = Some v; fields = x :: _; _ } when v = variant -> Some x | _ -> None in
  namespace "std.option" "선택"
    [ ("unwrap", "꺼내기", pure ~type_params:[ "T" ] [ option t_ ] t_ (fun a _ -> match payload "Some" (List.hd a) with Some x -> x | None -> Fault.fault "'선택 꺼내기' found None"));
      ("unwrapOr", "아니면", pure ~type_params:[ "T" ] [ option t_; t_ ] t_ (fun a _ -> match a with [ o; d ] -> Option.value (payload "Some" o) ~default:d | _ -> Fault.broken "an Option")) ]
  @ namespace "std.result" "결과"
      [ ( "unwrap",
          "꺼내기",
          pure ~type_params:[ "T"; "E" ] [ result t_ e_ ] t_ (fun a _ ->
              match payload "Ok" (List.hd a) with Some x -> x | None -> Fault.fault "'결과 꺼내기' found %s" (match List.hd a with Data _ as d -> show d | _ -> "?")) );
        ("unwrapOr", "아니면", pure ~type_params:[ "T"; "E" ] [ result t_ e_; t_ ] t_ (fun a _ -> match a with [ r; d ] -> Option.value (payload "Ok" r) ~default:d | _ -> Fault.broken "a Result")) ]

let all = io @ text_library @ math @ convert @ lists @ maps @ sets @ fs @ clock @ choice
let println = "std.io.println"
let by_id = Hashtbl.create 128
let () = List.iter (fun (c : C.t) -> Hashtbl.replace by_id c.id c) all
let find id = match Hashtbl.find_opt by_id id with Some c -> c | None -> failwith ("unknown callable " ^ id)

type resolution = Found of C.t | No_namespace of string list | No_name of string list

(* Resolves "namespace name" as written. *)
let resolve namespace name =
  match List.filter (fun (c : C.t) -> c.namespace = namespace) all with
  | [] -> No_namespace (List.fold_left (fun acc (c : C.t) -> if List.mem c.namespace acc then acc else acc @ [ c.namespace ]) [] all)
  | inside -> ( match List.find_opt (fun (c : C.t) -> c.name = name) inside with Some c -> Found c | None -> No_name (List.map (fun (c : C.t) -> c.name) inside))
