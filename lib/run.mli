(** What a handler can know about, and say during, the traversal it runs in.

    The signature of {!Registry.HANDLER.run} does not change for this: the
    engine sets a Lwt key around every execution of a handler, which follows
    the chain of promises and keeps two concurrent traversals apart -- and a
    traversal played inside a handler (a sub-graph) has its own.

    @canonical Wkf.Run *)

type info = {
  graph : string;  (** the graph being walked *)
  node : string;  (** the node whose handler is running *)
  visit : int;  (** which visit of this node this is, from 1 *)
  visited : int;  (** nodes visited so far in the traversal, this one included *)
  budget : int;  (** the graph's node budget: [budget - visited] visits are left *)
  attempt : int;  (** which attempt of this visit, from 1 *)
}

val info : unit -> info option
(** [None] outside the execution of a handler. A node in a loop reads
    [visited] and [budget] to leave it cleanly before the node budget stops
    the traversal. *)

val emit : Yojson.Safe.t -> unit
(** Publishes a value while the node runs, outside its output: the engine turns
    it into {!Event.Node_emitted}, delivered synchronously to [on_event],
    in the order of the calls and before the node's {!Event.Node_finished}.

    @raise Invalid_argument outside a traversal, naming this function; and
    when the node has already returned its output -- from a promise its handler
    left running -- naming the node. An emission lost in silence would look
    like an empty stream. *)

(**/**)

val within : info -> sink:(Yojson.Safe.t -> unit) -> (unit -> 'a Lwt.t) -> 'a Lwt.t
(** Used by the engine: runs a handler with this information and this sink. *)
