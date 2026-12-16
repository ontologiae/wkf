(** A graph that has been checked, and whose handlers have been resolved.

    This is the gate between {!Wkf.Graph} -- what someone wrote -- and
    {!Wkf.Engine} -- what runs. Everything that can be known before a traversal
    starts is decided here:

    - every node names a handler the registry knows (§ an unknown handler is an
      operations fault, not a runtime one: it means what is written is not what
      runs, and it must shout);
    - every node's configuration has been read by that handler, so a malformed
      one is seen when the graph is posted, not in the middle of a traversal
      someone is waiting for;
    - the graph has no cycle but those it declares (an edge or a route marked
      [loop]), and an undeclared cycle is a refusal that {e names the nodes of
      the cycle} -- "this graph has a cycle" helps nobody fix it;
    - exactly one node starts the traversal;
    - no edge and no fallback branch leaves the graph.

    What cannot be an error is a warning: a node nothing points at is usually a
    forgotten edge, but writing a graph in pieces is legitimate, so the loader
    says it rather than refusing it.

    @canonical Wkf.Loaded *)

type node = private {
  definition : Definition.node;
  run : Registry.runner;  (** the handler, with its configuration already read *)
  edge : string option;  (** the declared successor, if there is one *)
  routes : string list option;
      (** the nodes its handler may name through ["next"], when it declares
          routes; [None] when it declares none, and then it may name any node *)
  may_end : bool;  (** a route without [to] lets it end the traversal *)
  policy : Policy.t;  (** retry and timeout, the graph's defaults applied *)
  max_visits : int option;  (** see {!Definition.node} *)
  cost : int;
      (** what one attempt of the node may cost: its [max_cost], or for a
          {!Registry.BOUNDED} handler the bound of the graphs it plays *)
}

type t

type error =
  | No_start_node
  | Several_start_nodes of string list
  | Duplicate_node of string
  | Unknown_handler of { node : string; handler : string }
  | Bad_config of { node : string; handler : string; message : string }
  | Unknown_edge_endpoint of { from_ : string; to_ : string; missing : string }
  | Several_edges_from of string
      (** One outgoing edge per node. Several would be a condition table by
          another door, and the choice belongs to the handlers. *)
  | Unknown_route_endpoint of { from_ : string; to_ : string option; missing : string }
  | Unknown_failure_target of { node : string; target : string }
  | Divert_without_target of string
  | Non_positive_node_budget of int
  | Cycle of string list  (** the nodes of the cycle, named *)
  | Retry_without_rerun of string
      (** A node that retries -- by its own [retry] or by the graph's
          [defaults], with more than one attempt -- must be declared
          [on_resume: rerun]: a failed attempt may have done its work. *)
  | Invalid_policy of { node : string; field : string; message : string }
      (** A retry or timeout setting out of range; [node] is ["defaults"] for
          the graph's own. *)
  | Invalid_max_visits of { node : string; value : int }
  | Unknown_graph_reference of { node : string; graph : string }
      (** A {!Registry.BOUNDED} node plays a graph whose bound [bound_of] does
          not give: unknown, or not loaded yet. Ordering the loads, and
          refusing a cycle of references between graphs, is a catalogue's
          work, which sees several graphs; this function sees one. *)

type warning =
  | Unreachable_node of string
      (** No edge and no fallback branch leads to it, and it is not the start.
          Only what is written down counts: a handler naming it at run time is
          invisible to any static check, so on a routing graph expect this
          warning on the nodes the entry node routes to, and read it for what
          it is. *)
  | Terminal_with_edge of string
  | Terminal_with_route of string
  | No_way_out of string
      (** A non-terminal node with no outgoing edge and no declared route.
          Legitimate when its handler always names its own successor; a dead
          end otherwise, and the traversal will say so when it gets there.
          Declaring the routes is what silences it. *)
  | Loop_without_limit of string list
      (** The nodes of a declared loop, one of which at least has no
          [max_visits]: only the node budget bounds the loop, and the cost
          bound of the graph is the budget's (see {!Cost}). *)
  | Max_cost_below_bound of { node : string; declared : int; bound : int }
      (** A {!Registry.BOUNDED} node declares less than the bound of the
          graphs it plays; the bound is retained. *)

val string_of_error : error -> string
val string_of_warning : warning -> string

val of_graph :
  ?registry:Registry.t ->
  ?bound_of:(string -> int option) ->
  Definition.t ->
  (t * warning list, error list) result
(** Checks everything at once and reports {e all} the errors, not the first:
    fixing a graph one refusal at a time is how an afternoon goes.

    [bound_of] gives the bound of another graph by its name -- what a
    {!Registry.BOUNDED} node needs; [None] for all by default, which refuses
    any such node that plays a graph. *)

val graph : t -> Definition.t
val start : t -> string
val find : t -> string -> node option
val node_names : t -> string list

val successors : t -> string -> string list
(** The declared edge, the fallback branch and the declared routes, loops
    included, which is what the static checks and {!Wkf.Cost} see. Routing by ["next"] from a node
    that declares no route is invisible to them by construction: such a handler
    may name any node, and the node budget is what stands behind that. *)

val digest : t -> string
(** The graph's digest: MD5, in hexadecimal, of its atdgen writing with every
    configuration's keys sorted. A state carries the digest of the graph it was
    written under, and {!State.check} refuses to resume it under another. *)

(**/**)

val loops : t -> string list list
val components : t -> int * (string -> int)
