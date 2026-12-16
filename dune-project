(lang dune 3.5)

(name wkf)

; The number the packages of this host's dependants constrain on (SPEC-flow-realisation.md §7.6).
; Raised, and tagged v<number> in git, whenever the public contract of the core changes.
(version 0.2.1)

(generate_opam_files true)

(source
 (github ontologiae/wkf))

(authors "Pierre-Alexandre Voye")
(maintainers "Pierre-Alexandre Voye")
(license MIT)

(package
 (name wkf)
 (synopsis "A flat workflow engine whose nodes are registered handlers")
 (description
  "wkf executes a flat graph of nodes, whose cycles are declared and bounded. A \
   node is a call to a handler registered by the host; a node routes when its \
   output names the next one. \
   The engine owns no storage, no billing, no logging and no domain type: it \
   consumes a graph that has already been read, carries an opaque context, and \
   returns the trail of what it visited -- for a completed traversal as well as \
   for an interrupted one. A cycle not marked as a loop is refused when the \
   graph is loaded, naming its nodes, and the cost of a traversal is bounded \
   before anything runs.")
 (depends
  (ocaml (>= 4.14))
  (dune (>= 3.5))
  lwt
  yojson
  atdgen-runtime
  (atdgen
   (and
    (>= 2.0)
    :build))
  (ocamlgraph (>= 2.0))
  (alcotest :with-test)))
