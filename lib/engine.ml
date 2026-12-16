type outcome =
  | Completed of { trail : Trail.t; price : int option }
  | Interrupted of { trail : Trail.t; node : string; reason : string }
  | Suspended of {
      trail : Trail.t;
      node : string;
      reason : string;
      price : int option;
      pending : Yojson.Safe.t option;
    }
  | Drained of { trail : Trail.t; node : string; reason : string; price : int option }

type checkpoint = State.t -> (unit, string) result Lwt.t

(* [run] and [resume] are the same walk; they differ only in where it starts
   and in what it does with the node that was in flight when a service was
   cut.

   What a node's output means -- its reserved fields, where it routes, what it
   does to the price -- is decided in [Rules], which [State.patch] shares; this
   function owns the order things happen in, the events and the checkpoints. *)
let walk ?(on_event = fun _ -> ()) ?checkpoint ?control ?(sleep = Lwt_unix.sleep) ?seed loaded ~context ~entry ~trail0
    ~price0 ~visited0 =
  let open Lwt.Syntax in
  (* The jitter of retry delays is drawn here, from a state of this traversal's
     own: a seed makes a test reproducible. *)
  let random =
    lazy (match seed with Some s -> Random.State.make [| s |] | None -> Random.State.make_self_init ())
  in
  let graph = Loaded.graph loaded in
  let budget = graph.node_budget in
  let digest = Some (Loaded.digest loaded) in
  let trail = ref (List.rev trail0) (* kept reversed while walking *)
  and price = ref price0
  and visited = ref visited0 in
  (* How many times each node has been visited: rebuilt from the trail on a
     resume, so that it means the same thing on both sides of a cut. *)
  let visits = Hashtbl.create 16 in
  List.iter
    (fun (s : Trail.step) ->
      Hashtbl.replace visits s.node (1 + Option.value (Hashtbl.find_opt visits s.node) ~default:0))
    trail0;
  let visits_of name = Option.value (Hashtbl.find_opt visits name) ~default:0 in
  let push step = trail := step :: !trail in
  let state ?node ?reason ?pending status =
    {
      State.graph = graph.name;
      status;
      node;
      trail = List.rev !trail;
      price = !price;
      visited = !visited;
      context;
      reason;
      graph_digest = digest;
      pending;
    }
  in
  (* A checkpoint that has not landed is not a checkpoint: the walk waits for
     it, and gives up if it was refused. *)
  let save ?node ?reason ?pending status =
    match checkpoint with
    | None -> Lwt.return (Ok ())
    | Some write ->
        Lwt.catch
          (fun () -> write (state ?node ?reason ?pending status))
          (fun exn -> Lwt.return (Error (Printexc.to_string exn)))
  in
  let interrupted node reason =
    on_event (Event.Traversal_interrupted { node; reason });
    (* best effort: if the checkpoint is what failed, this will fail too, and
       there is nothing further to try *)
    let* _ = save ~node ~reason `Interrupted in
    Lwt.return (Interrupted { trail = List.rev !trail; node; reason })
  in
  let refused node message =
    let reason = Printf.sprintf "checkpoint refused: %s" message in
    on_event (Event.Checkpoint_refused { node; message });
    on_event (Event.Traversal_interrupted { node; reason });
    Lwt.return (Interrupted { trail = List.rev !trail; node; reason })
  in
  let completed node =
    on_event (Event.Traversal_completed { price = !price; visited = !visited });
    let* saved = save ~node `Completed in
    match saved with
    | Ok () -> Lwt.return (Completed { trail = List.rev !trail; price = !price })
    | Error message ->
        (* The work is done, and nothing can record that it is. Reporting it as
           completed would have the host bill a traversal its own books do not
           know about. *)
        refused node message
  in
  (* Asked for by the node that just returned, once the next node is known:
     the state is written as [`Suspended] at that next node, with the reason,
     and the walk stops there. A resume starts it as it would a [`Ready] one. *)
  let suspended after next reason =
    let* saved = save ~node:next ~reason `Suspended in
    match saved with
    | Error message -> refused next message
    | Ok () ->
        on_event (Event.Traversal_suspended { after; next; reason });
        Lwt.return (Suspended { trail = List.rev !trail; node = next; reason; price = !price; pending = None })
  in
  let checkpointed ?node status k =
    let* saved = save ?node status in
    match saved with
    | Ok () -> k ()
    | Error message -> refused (Option.value node ~default:"") message
  in
  let apply_price node asked =
    let current, change = Rules.price ~current:!price asked in
    price := current;
    match change with
    | Rules.Unchanged -> ()
    | Set p -> on_event (Event.Price_set { node; price = p })
    | Lowered (before, after) -> on_event (Event.Price_lowered { node; before; after })
    | Raise_refused (asked, kept) -> on_event (Event.Price_raise_refused { node; asked; kept })
  in
  (* Listening for a drain, so that the request is said when it is made, not
     only when it takes effect. *)
  let stop_listening =
    match control with
    | None -> fun () -> ()
    | Some c -> Control.listen c (fun reason -> on_event (Event.Drain_requested { reason }))
  in
  (* Between two nodes, after the [`Ready] checkpoint of the next one: the
     place a drain takes effect. *)
  let at_boundary next k =
    match Option.bind control Control.requested with
    | None -> k ()
    | Some reason ->
        on_event (Event.Traversal_drained { node = next; reason });
        Lwt.return (Drained { trail = List.rev !trail; node = next; reason; price = !price })
  in
  let rec visit name =
    if !visited >= budget then (
      on_event (Event.Budget_exhausted { node = name; budget });
      interrupted name (Printf.sprintf "node budget of %d exhausted" budget))
    else
      match Loaded.find loaded name with
      (* Only reachable through routing: the loader checked every declared edge
         and every fallback branch. A handler, on the other hand, may name
         anything. *)
      | None -> interrupted name (Printf.sprintf "no node named %S in this graph" name)
      | Some node -> (
          incr visited;
          Hashtbl.replace visits name (visits_of name + 1);
          match node.max_visits with
          | Some limit when visits_of name > limit ->
              (* The clean way out of a loop: this visit runs nothing, fails the
                 node, and its on_failure decides -- typically a divert. It
                 counts as a visit and leaves a step, like any failure
                 (SPEC-flow-realisation CC-R05). *)
              on_event (Event.Visit_limit_reached { node = name; limit });
              failed name node ~output:(`Assoc []) (Printf.sprintf "visit limit of %d reached" limit)
          | _ ->
              (* The in-flight marker, written before the work starts. It is the
                 whole difference between "n was interrupted mid-work" and "n had
                 not started". *)
              checkpointed ~node:name `Running (fun () -> execute name node))
  and execute name (node : Loaded.node) =
    let def = node.definition in
    on_event (Event.Node_started { node = name; handler = def.handler });
    let visit = visits_of name in
    let policy = node.policy in
    (* One execution, cancelled when it outlives the node's timeout. *)
    let once () =
      let guarded () =
        Lwt.catch
          (fun () -> node.run ~context ~trail:(List.rev !trail))
          (fun exn -> Lwt.return (Error (Printexc.to_string exn)))
      in
      match policy.timeout_ms with
      | None -> guarded ()
      | Some ms -> (
          let running = guarded () in
          (* A handler that has already answered is not raced: Lwt.pick picks
             at random among promises already resolved. *)
          match Lwt.state running with
          | Lwt.Return _ | Lwt.Fail _ -> running
          | Lwt.Sleep ->
              Lwt.pick
                [
                  running;
                  (let* () = sleep (float ms /. 1000.) in
                   Lwt.return (Error (Printf.sprintf "node %S timed out after %d ms" name ms)));
                ])
    in
    (* The attempts of one visit. Nothing is written down between two of them
       (SPEC-flow-realisation CC-R04): a cut leaves the [`Running] state
       written before the first, and a rerun starts again at attempt 1. Only
       the last attempt leaves a step. *)
    let rec attempt a =
      let info = { Run.graph = graph.name; node = name; visit; visited = !visited; budget; attempt = a } in
      let sink payload = on_event (Event.Node_emitted { node = name; visit; attempt = a; payload }) in
      let* result = Run.within info ~sink once in
      let outcome =
        match result with
        | Error message -> `Failed (message, `Assoc [], true)
        | Ok output -> (
            match Rules.failure_field output with
            | Ok (Some message) -> `Failed (message, output, Rules.retryable_field output)
            | Error reason -> `Broken reason
            | Ok None -> `Returned output)
      in
      match outcome with
      | `Broken reason -> interrupted name reason
      | `Returned output -> succeeded name node ~attempts:a output
      | `Failed (message, output, retryable) ->
          if retryable && a < policy.attempts then (
            let delay_ms =
              match policy.retry with
              | Some r -> Policy.delay_ms r ~attempt:a ~draw:(0.5 +. Random.State.float (Lazy.force random) 0.5)
              | None -> 0
            in
            on_event (Event.Node_retry_scheduled { node = name; attempt = a; of_ = policy.attempts; delay_ms; message });
            let* () = sleep (float delay_ms /. 1000.) in
            attempt (a + 1))
          else failed name node ~attempts:a ~output message
    in
    attempt 1
  and succeeded name (node : Loaded.node) ~attempts output =
    let def = node.definition in
    (* ["await"]: the node has not finished its work -- it waits, typically for
       a child traversal that waits itself. Read before anything is added to
       the trail: the traversal stops ON this node, and a resume runs it again
       from its beginning, which only a node declared rerunnable may be. *)
    match Rules.await_field output with
    | Error reason -> interrupted name reason
    | Ok (Some reason) -> (
        match def.on_resume with
        | `Fail ->
            interrupted name
              (Printf.sprintf
                 "node %S returned \"await\" (%s), which runs it again when the traversal is resumed; that \
                  requires on_resume: rerun, and the node is on_resume: fail"
                 name reason)
        | `Rerun ->
            (* the visit did not happen yet: the resume will count it *)
            decr visited;
            Hashtbl.replace visits name (visits_of name - 1);
            match Option.bind control Control.requested with
            | Some drain ->
                (* A drain was asked while the node waited -- typically the
                   drain stopped the child it waits on. Suspended, the
                   traversal would wait for an answer nobody gives, out of
                   sight of a restart that looks for ready ones: it is drained
                   before this node instead, which a resume runs again, and
                   whatever it waits on is asked again then. *)
                checkpointed ~node:name `Ready (fun () ->
                    on_event (Event.Traversal_drained { node = name; reason = drain });
                    Lwt.return (Drained { trail = List.rev !trail; node = name; reason = drain; price = !price }))
            | None ->
            let pending = Rules.pending_field output in
            let* saved = save ~node:name ~reason ?pending `Suspended in
            (match saved with
            | Error message -> refused name message
            | Ok () ->
                on_event (Event.Traversal_awaiting { node = name; reason });
                Lwt.return
                  (Suspended { trail = List.rev !trail; node = name; reason; price = !price; pending })))
    | Ok None -> (
        on_event (Event.Node_finished { node = name; handler = def.handler; output });
        push { Trail.node = name; handler = def.handler; output; failure = None; attempts };
        (* ["suspend"]: carry on later. Read before routing, applied after it:
           the node that asks still decides where the traversal goes, and the
           route checks still hold -- a suspension is a pause on the way, not a
           way around the declared routes. *)
        let suspend = Rules.suspend_field output in
        let ends () =
          (match suspend with
          | Ok (Some reason) -> on_event (Event.Suspension_ignored { node = name; reason })
          | _ -> ());
          completed name
        in
        let price_read =
          match Rules.price_field output with
          | Ok asked ->
              apply_price name asked;
              Ok ()
          | Error _ as e -> e
        in
        match (price_read, suspend) with
        | Error reason, _ | _, Error reason -> interrupted name reason
        | Ok (), Ok suspend -> (
            (* A node routes when its output names the next one, whatever the
               declared edge says. That is all there is to routing: there is no
               node nature for it. *)
            match Rules.route node (Rules.next_field output) with
            | Rules.Go next -> (
                match suspend with Some reason -> suspended name next reason | None -> go name next)
            | End -> ends ()
            | Ignored_next ignored ->
                on_event (Event.Terminal_named_next { node = name; ignored });
                ends ()
            | Refused reason -> interrupted name reason))
  and failed name (node : Loaded.node) ?(attempts = 1) ~output message =
    let def = node.definition in
    (* Always, whatever the policy: "carry on" means the traversal goes on,
       never that we do not mention it. *)
    on_event (Event.Node_failed { node = name; handler = def.handler; message; policy = def.on_failure });
    push { Trail.node = name; handler = def.handler; output; failure = Some message; attempts };
    match def.on_failure with
    | `Stop -> interrupted name message
    | `Continue -> (
        (* The node is deemed to have returned nothing: no price, no successor
           of its own, just the declared edge. *)
        if def.terminal then completed name
        else match Rules.follow node with Ok next -> go name next | Error reason -> interrupted name reason)
    | `Divert -> (
        match def.failure_target with
        | Some target -> go name target
        | None -> interrupted name "set to divert on failure but names no failure_target")
  (* Between two nodes, nothing is in flight, and that is worth writing down:
     a service that comes back to this point resumes with nothing lost and
     nothing repeated. *)
  and go _from next = checkpointed ~node:next `Ready (fun () -> at_boundary next (fun () -> visit next)) in
  let walked =
    match entry with
    | `At name -> checkpointed ~node:name `Ready (fun () -> at_boundary name (fun () -> visit name))
    | `In_flight name -> (
        match Loaded.find loaded name with
        | None -> interrupted name (Printf.sprintf "no node named %S in this graph" name)
        | Some node -> (
            match node.definition.on_resume with
            | `Rerun ->
                on_event (Event.Node_rerun_after_cut { node = name });
                visit name
            | `Fail ->
                (* The work it had started may or may not have reached the
                   outside world; nothing here can know. Deeming it failed is the
                   choice that does not make an effect happen twice, and the
                   node's own policy takes it from there. *)
                failed name node ~output:(`Assoc []) "the node was in flight when the traversal was cut"))
  in
  Lwt.finalize (fun () -> walked) (fun () -> stop_listening (); Lwt.return_unit)

let run ?on_event ?checkpoint ?control ?sleep ?seed loaded ~context =
  let start = Loaded.start loaded in
  (match on_event with
  | Some f -> f (Event.Traversal_started { graph = (Loaded.graph loaded).name; node = start })
  | None -> ());
  walk ?on_event ?checkpoint ?control ?sleep ?seed loaded ~context ~entry:(`At start) ~trail0:[] ~price0:None
    ~visited0:0

let resume ?on_event ?checkpoint ?control ?accept_changed ?sleep ?seed ?context loaded (state : State.t) =
  match State.check ?accept_changed loaded state with
  | Error mismatch -> Lwt.return (Error mismatch)
  | Ok node ->
      let open Lwt.Syntax in
      let context = Option.value context ~default:state.context in
      let in_flight = state.status = `Running in
      (match on_event with
      | Some f ->
          f (Event.Traversal_resumed { graph = state.graph; node; in_flight });
          if state.graph_digest = None then f (Event.Resumed_without_digest { graph = state.graph; node })
      | None -> ());
      let entry = if in_flight then `In_flight node else `At node in
      let* outcome =
        walk ?on_event ?checkpoint ?control ?sleep ?seed loaded ~context ~entry ~trail0:state.trail ~price0:state.price
          ~visited0:state.visited
      in
      Lwt.return (Ok outcome)

let trail = function
  | Completed { trail; _ } | Interrupted { trail; _ } | Suspended { trail; _ } | Drained { trail; _ } -> trail

let string_of_outcome = function
  | Completed { trail; price } ->
      Printf.sprintf "completed through %s, price %s"
        (String.concat " -> " (Trail.visited trail))
        (match price with None -> "unset" | Some p -> string_of_int p)
  | Interrupted { trail; node; reason } ->
      Printf.sprintf "interrupted at %S (%s) after %s" node reason (String.concat " -> " (Trail.visited trail))
  | Suspended { trail; node; reason; _ } ->
      Printf.sprintf "suspended before %S (%s) after %s" node reason (String.concat " -> " (Trail.visited trail))
  | Drained { trail; node; reason; _ } ->
      Printf.sprintf "drained before %S (%s) after %s" node reason (String.concat " -> " (Trail.visited trail))
