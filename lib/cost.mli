(** The most expensive path, computed before anything runs.

    A traversal's price is fixed once, by the first node that posts one -- in
    practice the entry node -- and the whole point of fixing it early is to be
    able to announce it. Which leaves the graph's author one obligation:

    {b the most expensive path through the graph must cost less than the price
    its entry node announces.}

    Otherwise there exists a path that is sold at a loss, and it will be taken
    eventually -- that is not a hypothesis, it is a path that exists.

    What the number is: the node budget bounds every traversal, with or
    without a cycle, so the most expensive walk of at most [node_budget] nodes
    through what the graph declares is a bound -- exact for the walks the
    declarations admit. A node that routes without declaring its routes counts
    as able to go anywhere: the bound stays finite, it is only coarser, and
    the verdict names the nodes that made it so. When every declared loop gives
    each of its nodes a [max_visits], the longest path of the condensed graph,
    a loop weighing the sum of [max_visits * max_cost] of its nodes, is a
    second bound; the smaller is retained.

    Every attempt of a node may cost: a node counts [max_cost * max_attempts].

    On an acyclic graph with no open node and no path longer than the node
    budget, all of this is the longest path through the DAG.

    @canonical Wkf.Cost *)

val open_nodes : Loaded.t -> string list
(** The nodes that {e must} route at runtime: not terminal, with no declared
    edge and no declared route, and pointed at by something (or the start).
    Nothing static can say where they go, so the bound counts them as able to
    go anywhere. Declaring a node's routes closes it.

    They are not a mistake -- a routing node is the ordinary shape of an entry
    node -- but they are why a bound may be {e coarse}. *)

val steps_from : ?visited:int -> Loaded.t -> string -> int option
(** The most nodes a traversal can still visit from this node, the node itself
    included -- the same bound with every node weighing one, never more than
    [node_budget - visited] ([visited] being 0 by default). What a host shows
    as "step k of at most n" while a traversal runs. [None] for a node the
    graph does not have. *)

val of_node : Loaded.t -> string -> int option
(** [of_node t name] is the bound of a traversal starting at [name], including
    [name]'s own cost. [None] if there is no such node. *)

val from_start : Loaded.t -> int
val table : Loaded.t -> (string * int) list

type verdict =
  | Within of { cost : int; price : int; coarse : string list }
  | Over of { cost : int; price : int; coarse : string list }
      (** [coarse] lists the open nodes on a walk that realises the bound: the
          bound counts them as able to go anywhere, and declaring their routes
          would tighten it. Empty when the bound is exact. *)

val check_price : Loaded.t -> price:int -> verdict
(** Compares the bound from the entry node with the price that node announces.
    An {!Over} verdict is a {e warning}, and the caller decides what to do with
    it: the engine knows neither the host's units nor its margin, so it cannot
    know that an overrun is deliberate. It can, on the other hand, refuse to
    keep quiet about it. *)

val string_of_verdict : verdict -> string
