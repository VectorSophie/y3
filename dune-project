(lang dune 3.17)
(name y3)
(using menhir 3.0)
(generate_opam_files true)

(license MIT)
(authors "VectorSophie")
(source (github VectorSophie/y3))

(package
 (name y3)
 (synopsis "Y3: a programming language of Korean sentences, executed in space and constrained in time")
 (depends
  (ocaml (>= 5.4))
  (dune (>= 3.17))
  (cmdliner (>= 1.3))
  (zarith (>= 1.14))
  (sedlex (>= 3.8))
  (yojson (>= 3.0))
  (uucp (>= 16.0))
  (uuseg (>= 16.0))
  (otoml (= 2.0.0))
  (wasm (= 2.0.2))))
