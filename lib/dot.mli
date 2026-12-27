(** Drawing the graph.

    A graph written in a database and never looked at is a graph whose shape
    nobody checks. This emits DOT, which [dot -Tsvg] turns into something one
    can read: the start node, the terminals, the declared edges, the fallback
    branches as dashed arrows, and the declared routes as dotted ones -- with a
    small "end" vertex when a route says a node may end the traversal. Routing
    by ["next"] from a node that declares no route cannot be drawn: it is
    written down nowhere.

    Every text that goes into a label (the title, node names, handler names,
    annotations) is escaped here: Graphviz labels take a double quote as the end
    of the label, and dot does not complain -- it draws something else.

    @canonical Wkf.Dot *)

type decoration = {
  color : int option;  (** 0xRRGGBB: the outline of a node, the line of an arc *)
  fontcolor : int option;
  fillcolor : int option;  (** a node only: filled with this colour *)
  penwidth : float option;
  label : string option;  (** one more line in the label, escaped here *)
}
(** What a host adds to the drawing of a node or an arc: its traversal counts,
    its colours. Nothing here is free text but [label], and that is escaped:
    a colour is an integer, never a string a double quote could close. *)

val plain : decoration
(** Adds nothing. *)

type arc_kind = Edge | Fallback | Route | Loop_edge | Loop_route

type arc = { kind : arc_kind; from_ : string; to_ : string option }
(** An arc as the drawing has it. [to_ = None] is a route that ends the
    traversal, drawn towards the "end" vertex. Two arcs between the same nodes
    differ by [kind] (an edge and a route from [confirmer] to [evaluer]), which
    is what the SVG's [<title>] does not tell apart. A route to the node the
    declared edge already leads to is not drawn (it adds nothing to read), so
    a host that counts passages puts them on the [Edge]. *)

val of_graph :
  ?name:string ->
  ?annotate:(Definition.node -> string list) ->
  ?decorate_node:(Definition.node -> decoration) ->
  ?decorate_arc:(arc -> decoration) ->
  Definition.t ->
  string
(** [name] is the title, the graph's name by default. [annotate] adds lines to
    a node's label under its name, handler and [max_cost] -- typically what its
    configuration says, which only the host knows how to read. [decorate_node]
    and [decorate_arc] colour and caption: a [label] comes after the
    annotations for a node, after the kind ("route", "loop"...) for an arc.
    With none of the three, the output is byte for byte the one of 0.2.1. *)

val of_loaded :
  ?name:string ->
  ?annotate:(Definition.node -> string list) ->
  ?decorate_node:(Definition.node -> decoration) ->
  ?decorate_arc:(arc -> decoration) ->
  Loaded.t ->
  string

val to_file :
  ?name:string ->
  ?annotate:(Definition.node -> string list) ->
  ?decorate_node:(Definition.node -> decoration) ->
  ?decorate_arc:(arc -> decoration) ->
  string ->
  Definition.t ->
  unit
