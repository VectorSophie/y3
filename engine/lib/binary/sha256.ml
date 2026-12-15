(* SHA-256 (FIPS 180-4): artifact, library and replay identities, the same in every build. *)

let k =
  [| 0x428a2f98; 0x71374491; 0xb5c0fbcf; 0xe9b5dba5; 0x3956c25b; 0x59f111f1; 0x923f82a4; 0xab1c5ed5; 0xd807aa98; 0x12835b01; 0x243185be; 0x550c7dc3;
     0x72be5d74; 0x80deb1fe; 0x9bdc06a7; 0xc19bf174; 0xe49b69c1; 0xefbe4786; 0x0fc19dc6; 0x240ca1cc; 0x2de92c6f; 0x4a7484aa; 0x5cb0a9dc; 0x76f988da;
     0x983e5152; 0xa831c66d; 0xb00327c8; 0xbf597fc7; 0xc6e00bf3; 0xd5a79147; 0x06ca6351; 0x14292967; 0x27b70a85; 0x2e1b2138; 0x4d2c6dfc; 0x53380d13;
     0x650a7354; 0x766a0abb; 0x81c2c92e; 0x92722c85; 0xa2bfe8a1; 0xa81a664b; 0xc24b8b70; 0xc76c51a3; 0xd192e819; 0xd6990624; 0xf40e3585; 0x106aa070;
     0x19a4c116; 0x1e376c08; 0x2748774c; 0x34b0bcb5; 0x391c0cb3; 0x4ed8aa4a; 0x5b9cca4f; 0x682e6ff3; 0x748f82ee; 0x78a5636f; 0x84c87814; 0x8cc70208;
     0x90befffa; 0xa4506ceb; 0xbef9a3f7; 0xc67178f2 |]

let mask = 0xffffffff
let rotr x n = ((x lsr n) lor (x lsl (32 - n))) land mask

(* The digest of a byte string, as lowercase hex. *)
let hex (input : string) =
  let len = String.length input in
  let total = ((len + 9 + 63) lsr 6) lsl 6 in
  let b = Bytes.make total '\000' in
  Bytes.blit_string input 0 b 0 len;
  Bytes.set b len '\x80';
  Bytes.set_int64_be b (total - 8) (Int64.mul (Int64.of_int len) 8L);
  let h = [| 0x6a09e667; 0xbb67ae85; 0x3c6ef372; 0xa54ff53a; 0x510e527f; 0x9b05688c; 0x1f83d9ab; 0x5be0cd19 |] in
  let w = Array.make 64 0 in
  for block = 0 to (total / 64) - 1 do
    for i = 0 to 15 do w.(i) <- Int32.to_int (Bytes.get_int32_be b ((block * 64) + (i * 4))) land mask done;
    for i = 16 to 63 do
      let a = w.(i - 15) and c = w.(i - 2) in
      w.(i) <- (w.(i - 16) + (rotr a 7 lxor rotr a 18 lxor (a lsr 3)) + w.(i - 7) + (rotr c 17 lxor rotr c 19 lxor (c lsr 10))) land mask
    done;
    let a = ref h.(0) and bb = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
    for i = 0 to 63 do
      let t1 = (!hh + (rotr !e 6 lxor rotr !e 11 lxor rotr !e 25) + ((!e land !f) lxor (lnot !e land mask land !g)) + k.(i) + w.(i)) land mask in
      let t2 = ((rotr !a 2 lxor rotr !a 13 lxor rotr !a 22) + ((!a land !bb) lxor (!a land !c) lxor (!bb land !c))) land mask in
      hh := !g; g := !f; f := !e; e := (!d + t1) land mask; d := !c; c := !bb; bb := !a; a := (t1 + t2) land mask
    done;
    List.iteri (fun i v -> h.(i) <- (h.(i) + v) land mask) [ !a; !bb; !c; !d; !e; !f; !g; !hh ]
  done;
  String.concat "" (Array.to_list (Array.map (Printf.sprintf "%08x") h))
