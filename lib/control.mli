(** Asking running traversals to stop cleanly.

    A service that stops for a deployment should not leave a node in flight:
    resuming it would be a failure by default ([on_resume: fail]). A drain
    takes effect at the next node boundary: the node in flight finishes, the
    [`Ready] checkpoint of the next node is written, and the traversal returns
    {!Engine.Drained} -- resumable, with nothing lost and nothing repeated.

    One control may be handed to any number of traversals; a request reaches
    them all.

    @canonical Wkf.Control *)

type t

val create : unit -> t

val request_drain : t -> string -> unit
(** [request_drain c reason]. Only the first request counts; a node in flight
    is never interrupted by it. *)

(**/**)

val requested : t -> string option
val listen : t -> (string -> unit) -> unit -> unit
