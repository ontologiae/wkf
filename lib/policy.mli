(** The retry and timeout policy a node runs under, once the graph's
    [defaults] are applied (SPEC-flow EXG-FON-011 to 015).

    @canonical Wkf.Policy *)

type t = {
  attempts : int;  (** the most executions of one visit: 1 without retry *)
  retry : Definition.retry option;
  timeout_ms : int option;
}

val effective : Definition.t -> Definition.node -> t
(** The node's own [retry] and [timeout_ms], each falling back on the graph's
    [defaults] when the node does not declare it. *)

val delay_ms : Definition.retry -> attempt:int -> draw:float -> int
(** The wait after failed attempt [attempt] (from 1), before the next one:
    [min (initial_ms * backoff ** (attempt - 1)) max_ms], times [draw] when
    [jitter] -- [draw] being uniform in [\[0.5, 1\]], drawn by the caller so
    that this stays a function. *)
