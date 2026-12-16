(** What a traversal says while it runs.

    The engine emits; where events go is none of its business -- that is the
    host's log. The one guarantee it makes is that {b a failure is always
    reported}, whatever the node's policy: [`Continue] means "the traversal
    goes on", never "we don't mention it".

    @canonical Wkf.Event *)

type t =
  | Traversal_started of { graph : string; node : string }
  | Node_started of { node : string; handler : string }
  | Node_finished of { node : string; handler : string; output : Yojson.Safe.t }
      (** [output] is the node's whole output, reserved fields included. It is
          deliberately absent from {!to_string}: an output can weigh hundreds of
          kilobytes and carry what a log has no business receiving. *)
  | Node_failed of {
      node : string;
      handler : string;
      message : string;
      policy : Definition.on_failure;
    }
  | Price_set of { node : string; price : int }
  | Price_lowered of { node : string; before : int; after : int }
  | Price_raise_refused of { node : string; asked : int; kept : int }
      (** A node tried to raise the price. One may deliver cheaper than
          promised; one may not deliver dearer. The engine keeps the promise
          and says that it did. *)
  | Terminal_named_next of { node : string; ignored : string }
  | Budget_exhausted of { node : string; budget : int }
  | Traversal_resumed of { graph : string; node : string; in_flight : bool }
  | Node_rerun_after_cut of { node : string }
  | Checkpoint_refused of { node : string; message : string }
  | Traversal_completed of { price : int option; visited : int }
  | Traversal_interrupted of { node : string; reason : string }
  | Traversal_suspended of { after : string; next : string; reason : string }
      (** [after] asked for it; [next] is where a resume will start. *)
  | Suspension_ignored of { node : string; reason : string }
      (** A node asked to suspend with nothing left to run -- it is terminal,
          or it ended the traversal. The traversal completes: there is no
          "later" to wait for. *)
  | Node_emitted of { node : string; visit : int; attempt : int; payload : Yojson.Safe.t }
      (** A handler published [payload] through {!Run.emit} while it ran. *)
  | Drain_requested of { reason : string }
  | Traversal_drained of { node : string; reason : string }
      (** Stopped by a drain before [node], which a resume runs first. *)
  | Traversal_awaiting of { node : string; reason : string }
      (** [node] returned ["await"]: the traversal stops on it, and a resume
          runs it again from its beginning. *)
  | Resumed_without_digest of { graph : string; node : string }
      (** The state predates the graph digest: nothing could tell whether the
          graph changed since it was written. *)
  | Node_retry_scheduled of { node : string; attempt : int; of_ : int; delay_ms : int; message : string }
      (** Attempt [attempt] of [of_] failed with [message]; the next one
          starts in [delay_ms] milliseconds. *)
  | Visit_limit_reached of { node : string; limit : int }
      (** The visit beyond [limit] does not run the handler: the node fails,
          and its [on_failure] takes it from there. *)

val level : t -> [ `Info | `Warning | `Error ]
val to_string : t -> string
