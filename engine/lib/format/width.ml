(* Terminal display width, so columns of Korean sentences line up. Wide (East Asian W/F)
   characters take two columns; combining marks take none. *)

let wide =
  [ (0x1100, 0x115f); (0x2e80, 0x303e); (0x3041, 0x33ff); (0x3400, 0x4dbf); (0x4e00, 0x9fff); (0xa000, 0xa4cf); (0xa960, 0xa97f);
    (0xac00, 0xd7a3); (0xf900, 0xfaff); (0xfe30, 0xfe4f); (0xff00, 0xff60); (0xffe0, 0xffe6); (0x1f300, 0x1f64f); (0x1f900, 0x1f9ff);
    (0x20000, 0x3fffd) ]

let display_width text =
  Array.fold_left
    (fun w u ->
      let c = Uchar.to_int u in
      if (c >= 0x300 && c <= 0x36f) || c = 0x200d || (c >= 0xfe00 && c <= 0xfe0f) then w
      else w + if List.exists (fun (lo, hi) -> c >= lo && c <= hi) wide then 2 else 1)
    0 (Y3_text.Unicode.decode text)
