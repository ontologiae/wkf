(* The graph-theory side of things, delegated to ocamlgraph.

   Internal: nothing here is re-exported by [Wkf]. The rule is not to rewrite
   what a library already does, and ocamlgraph does what we need -- cycle
   detection and strongly connected components (which is what lets a refusal
   NAME the nodes of a cycle rather than return a boolean). What is left to us
   is the dynamic programming of the bounds, in Cost.

   Two graphs are built (SPEC-flow-realisation F2.2): the full one -- declared
   edges, fallback branches, declared routes, loops included -- which is what
   a traversal can follow and what the bounds walk; and the same without the
   edges and routes marked [loop], which must be acyclic: a cycle left there is
   one nobody declared. *)

module G = Graph.Persistent.Digraph.Concrete (String)
module Scc = Graph.Components.Make (G)

type t = { full : G.t; acyclic : G.t }

(* Divert edges are part of the graph, and that matters twice: a fallback
   branch that loops back to an earlier node IS a cycle, and a fallback branch
   is on some traversal's path, so it counts towards the most expensive one.
   Declared routes are here for the same two reasons. What is NOT here is
   routing by [next] from a node that declares no route: a handler can name any
   node, and no static check can see what was never written down. A route
   without [to] (the node may end the traversal) adds no edge. *)
let of_definition (g : Definition.t) =
  let vertices = List.fold_left (fun acc (n : Definition.node) -> G.add_vertex acc n.name) G.empty g.nodes in
  let add ~with_loops acc =
    let acc =
      List.fold_left
        (fun acc (e : Definition.edge) -> if e.loop && not with_loops then acc else G.add_edge acc e.from_ e.to_)
        acc g.edges
    in
    let acc =
      List.fold_left
        (fun acc (n : Definition.node) ->
          match (n.on_failure, n.failure_target) with `Divert, Some target -> G.add_edge acc n.name target | _ -> acc)
        acc g.nodes
    in
    List.fold_left
      (fun acc (r : Definition.route) ->
        match r.to_node with
        | Some target when with_loops || not r.loop -> G.add_edge acc r.from_node target
        | _ -> acc)
      acc g.routes
  in
  { full = add ~with_loops:true vertices; acyclic = add ~with_loops:false vertices }

let successors t v = if G.mem_vertex t.full v then G.succ t.full v else []

let nontrivial g =
  Scc.scc_list g
  |> List.filter (function [] -> false | [ v ] -> G.mem_edge g v v | _ -> true)
  |> List.map (List.sort String.compare)

(* A strongly connected component of more than one vertex IS a cycle, and it
   hands over its own member list. A single vertex is one only if it loops on
   itself. Only the cycles that survive without the [loop] edges count. *)
let cycles t = nontrivial t.acyclic

(* The components of the full graph that are cycles: declared loops. *)
let loops t = nontrivial t.full

(* The strongly connected components of the full graph: how many, and which
   one each vertex belongs to. The condensed graph is a DAG; Cost walks it. *)
let components t = Scc.scc t.full

let vertices t = G.fold_vertex (fun v acc -> v :: acc) t.full []
