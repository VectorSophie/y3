(lang dune 3.17)
(name y3)
(generate_opam_files true)

(license MIT)
(authors "VectorSophie")
(maintainers "https://github.com/VectorSophie")
(source (github VectorSophie/y3))
(homepage "https://github.com/VectorSophie/y3")
(documentation "https://github.com/VectorSophie/y3/tree/main/docs")

(package
 (name y3)
 (synopsis "A programming language of Korean sentences, run as a building and solved through time")
 (description
  "Y3 (이삼) is an experimental programming language written in Korean sentences. Each sentence is a cell in a 3D grid, and a pointer walks through it running sentences in the present tense. Sentences in the past or future tense are equations over values that may not be known yet; the whole run is solved, so a later sentence can decide what an earlier one printed. This package is the y3 command: run, trace, check, format, test, and compile to bytecode or WebAssembly.")
 (tags (language korean esolang interpreter compiler webassembly))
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
