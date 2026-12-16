(* The additions of SPEC-flow to the core, lot by lot: one group per
   requirement. The 68 cases of commit c64eb51 stay in test_wkf.ml, untouched
   but for the syntax retouches SPEC-flow-realisation §7.1 imposes. *)

let contains s sub =
  try
    ignore (Str.search_forward (Str.regexp_string sub) s 0);
    true
  with Not_found -> false

let check_contains what s sub =
  Alcotest.(check bool) (Printf.sprintf "%s mentions %S (%s)" what sub s) true (contains s sub)

(* A handler whose behaviour is an OCaml function, so that a test can make it
   slow, count its calls, emit or wait. Its configuration is passed through. *)
let fn_handler name f =
  (module struct
    let name = name

    type config = Yojson.Safe.t

    let read_config c = c
    let run ~config ~context ~trail = f ~config ~context ~trail
  end : Wkf.Registry.HANDLER)

let registry_with handlers =
  let r = Wkf.Registry.create () in
  Wkf.Registry.register ~registry:r (module Handlers.Echo);
  List.iter (fun h -> Wkf.Registry.register ~registry:r h) handlers;
  r

let graph_of_json json =
  match Wkf.Graph.of_json_string json with Ok g -> g | Error e -> Alcotest.failf "graph refused: %s" e

let load ?(handlers = []) json =
  match Wkf.Loaded.of_graph ~registry:(registry_with handlers) (graph_of_json json) with
  | Ok (l, _) -> l
  | Error es -> Alcotest.failf "graph refused: %s" (String.concat "; " (List.map Wkf.Loaded.string_of_error es))

let run ?on_event ?checkpoint ?control ?(context = `Assoc []) loaded =
  Lwt_main.run (Wkf.Engine.run ?on_event ?checkpoint ?control loaded ~context)

let run_with ?on_event ?sleep ?seed loaded = Lwt_main.run (Wkf.Engine.run ?on_event ?sleep ?seed loaded ~context:`Null)

let resume ?on_event ?checkpoint ?control ?accept_changed loaded state =
  match Lwt_main.run (Wkf.Engine.resume ?on_event ?checkpoint ?control ?accept_changed loaded state) with
  | Ok o -> o
  | Error m -> Alcotest.failf "resume refused: %s" (Wkf.State.string_of_mismatch m)

let visited o = Wkf.Trail.visited (Wkf.Engine.trail o)
let outcome_string = Wkf.Engine.string_of_outcome

(* every state handed to the checkpoint, in order *)
let recorder () =
  let states = ref [] in
  let checkpoint s =
    states := s :: !states;
    Lwt.return (Ok ())
  in
  (checkpoint, fun () -> List.rev !states)

let three_nodes =
  {|{ "name": "three", "nodes": [
      { "name": "a", "handler": "echo", "start": true, "config": { "x": 1, "price": 9 } },
      { "name": "b", "handler": "echo", "config": { "y": [1, 2] } },
      { "name": "c", "handler": "echo", "terminal": true, "config": { "z": "end" } } ],
    "edges": [ { "from": "a", "to": "b" }, { "from": "b", "to": "c" } ] }|}

(* ---- EXG-FON-001 ---- *)

let node_finished_carries_the_output () =
  let loaded = load three_nodes in
  let seen = ref [] in
  let on_event = function
    | Wkf.Event.Node_finished { node; output; _ } -> seen := (node, output) :: !seen
    | _ -> ()
  in
  let o = run ~on_event loaded in
  let expected = List.map (fun (s : Wkf.Trail.step) -> (s.node, s.output)) (Wkf.Engine.trail o) in
  Alcotest.(check int) "as many outputs as steps" (List.length expected) (List.length !seen);
  List.iter2
    (fun (n, out) (n', out') ->
      Alcotest.(check string) "node" n n';
      Alcotest.(check string) "output" (Yojson.Safe.to_string out) (Yojson.Safe.to_string out'))
    expected (List.rev !seen)

let node_finished_text_carries_no_output () =
  let e = Wkf.Event.Node_finished { node = "n"; handler = "h"; output = `Assoc [ ("secret", `String "zzz-private") ] } in
  Alcotest.(check bool) "no output in the text" false (contains (Wkf.Event.to_string e) "zzz-private");
  Alcotest.(check string) "the text of c64eb51" "node \"n\" (h) returned" (Wkf.Event.to_string e)

(* ---- EXG-FON-002, 003 and the emission after return ---- *)

let a_thousand_emissions_in_order () =
  let talk =
    fn_handler "talk" (fun ~config:_ ~context:_ ~trail:_ ->
        for i = 1 to 1000 do
          Wkf.Run.emit (`Int i)
        done;
        Lwt.return (Ok (`Assoc [])))
  in
  let loaded =
    load ~handlers:[ talk ]
      {|{ "name": "t", "nodes": [ { "name": "a", "handler": "talk", "start": true, "terminal": true } ] }|}
  in
  let log = ref [] in
  let on_event = function
    | Wkf.Event.Node_emitted { node; visit; attempt; payload } ->
        Alcotest.(check string) "node" "a" node;
        Alcotest.(check int) "visit" 1 visit;
        Alcotest.(check int) "attempt" 1 attempt;
        log := `Emitted payload :: !log
    | Wkf.Event.Node_finished _ -> log := `Finished :: !log
    | _ -> ()
  in
  ignore (run ~on_event loaded);
  let log = List.rev !log in
  Alcotest.(check int) "1000 emissions and one finish" 1001 (List.length log);
  List.iteri
    (fun i e ->
      match e with
      | `Emitted (`Int k) -> Alcotest.(check int) "in order" (i + 1) k
      | `Finished -> Alcotest.(check int) "finished last" 1000 i
      | `Emitted _ -> Alcotest.fail "unexpected payload")
    log

let emitting_outside_a_traversal () =
  match Wkf.Run.emit (`String "lost") with
  | () -> Alcotest.fail "an emission outside a traversal was accepted"
  | exception Invalid_argument m ->
      check_contains "the message" m "Wkf.Run.emit";
      check_contains "the message" m "no traversal is in progress"

let emitting_after_the_node_returned () =
  let later, wake = Lwt.wait () in
  let caught = ref None in
  let leaky =
    fn_handler "leaky" (fun ~config:_ ~context:_ ~trail:_ ->
        Lwt.async (fun () ->
            let open Lwt.Syntax in
            let* () = later in
            (try Wkf.Run.emit (`String "too late") with Invalid_argument m -> caught := Some m);
            Lwt.return_unit);
        Lwt.return (Ok (`Assoc [])))
  in
  let loaded =
    load ~handlers:[ leaky ]
      {|{ "name": "t", "nodes": [ { "name": "leaky_node", "handler": "leaky", "start": true, "terminal": true } ] }|}
  in
  let emitted = ref 0 in
  ignore (run ~on_event:(function Wkf.Event.Node_emitted _ -> incr emitted | _ -> ()) loaded);
  Lwt.wakeup wake ();
  Alcotest.(check int) "nothing delivered" 0 !emitted;
  match !caught with
  | None -> Alcotest.fail "the late emission was not refused"
  | Some m ->
      check_contains "the message" m "leaky_node";
      check_contains "the message" m "already returned"

(* ---- EXG-FON-004 ---- *)

let a_loop_leaves_before_the_budget () =
  (* A node that names itself, until two visits are left. Without Run.info it
     would run into the node budget and be interrupted. *)
  let looping =
    fn_handler "looping" (fun ~config:_ ~context:_ ~trail:_ ->
        match Wkf.Run.info () with
        | None -> Lwt.return (Error "no run information")
        | Some i ->
            let next = if i.budget - i.visited <= 2 then "out" else "spin" in
            Lwt.return (Ok (`Assoc [ ("next", `String next); ("visit", `Int i.visit) ])))
  in
  let loaded =
    load ~handlers:[ looping ]
      {|{ "name": "loop", "node_budget": 8, "nodes": [
          { "name": "spin", "handler": "looping", "start": true },
          { "name": "out", "handler": "echo", "terminal": true } ] }|}
  in
  let o = run loaded in
  (match o with Wkf.Engine.Completed _ -> () | o -> Alcotest.failf "not completed: %s" (outcome_string o));
  Alcotest.(check int) "spun until two visits were left, then out" 7 (List.length (visited o));
  Alcotest.(check (option int)) "the visit counts from 1" (Some 6)
    (match Wkf.Trail.output (Wkf.Engine.trail o) "spin" with
    | Some (`Assoc f) -> ( match List.assoc_opt "visit" f with Some (`Int v) -> Some v | _ -> None)
    | _ -> None);
  Alcotest.(check bool) "no information outside a handler" true (Wkf.Run.info () = None)

(* ---- EXG-FON-005 ---- *)

let a_drain_waits_for_the_node_in_flight () =
  let control = Wkf.Control.create () in
  let calls = ref 0 in
  let slow =
    fn_handler "slow" (fun ~config:_ ~context:_ ~trail:_ ->
        incr calls;
        let open Lwt.Syntax in
        (* the drain arrives while this node works *)
        Wkf.Control.request_drain control "deploying";
        let* () = Lwt.pause () in
        Lwt.return (Ok (`Assoc [ ("done", `Bool true) ])))
  in
  let loaded =
    load ~handlers:[ slow ]
      {|{ "name": "d", "nodes": [
          { "name": "a", "handler": "slow", "start": true },
          { "name": "b", "handler": "echo", "terminal": true } ],
        "edges": [ { "from": "a", "to": "b" } ] }|}
  in
  let checkpoint, states = recorder () in
  let events = ref [] in
  let o = run ~on_event:(fun e -> events := Wkf.Event.to_string e :: !events) ~checkpoint ~control loaded in
  (match o with
  | Wkf.Engine.Drained { node = "b"; reason = "deploying"; trail; _ } ->
      Alcotest.(check (list string)) "a finished" [ "a" ] (Wkf.Trail.visited trail)
  | o -> Alcotest.failf "not drained before b: %s" (outcome_string o));
  let last = List.nth (states ()) (List.length (states ()) - 1) in
  Alcotest.(check string) "the last state is ready" "ready" (Wkf.State.string_of_status last.status);
  Alcotest.(check (option string)) "at the next node" (Some "b") last.node;
  Alcotest.(check bool) "the request is said" true (List.mem "drain requested: deploying" !events);
  Alcotest.(check bool) "and its effect" true (List.mem "drained before \"b\": deploying" !events);
  let o' = resume loaded last in
  (match o' with Wkf.Engine.Completed _ -> () | o -> Alcotest.failf "resume: %s" (outcome_string o));
  Alcotest.(check (list string)) "a is not run again" [ "a"; "b" ] (visited o');
  Alcotest.(check int) "a ran once" 1 !calls

(* ---- EXG-FON-006 and 007, EXG-COMP-011 ---- *)

let waiting_graph on_resume =
  Printf.sprintf
    {|{ "name": "w", "nodes": [
        { "name": "first", "handler": "echo", "start": true },
        { "name": "wait", "handler": "waiting", "on_resume": %S },
        { "name": "last", "handler": "echo", "terminal": true } ],
      "edges": [ { "from": "first", "to": "wait" }, { "from": "wait", "to": "last" } ] }|}
    on_resume

let an_awaiting_node_is_run_again () =
  let calls = ref 0 in
  let waiting =
    fn_handler "waiting" (fun ~config:_ ~context:_ ~trail:_ ->
        incr calls;
        if !calls = 1 then
          Lwt.return (Ok (`Assoc [ ("await", `String "an answer"); ("pending", `Assoc [ ("question", `String "q?") ]) ]))
        else Lwt.return (Ok (`Assoc [ ("answered", `Bool true) ])))
  in
  let loaded = load ~handlers:[ waiting ] (waiting_graph "rerun") in
  let checkpoint, states = recorder () in
  let o = run ~checkpoint loaded in
  (match o with
  | Wkf.Engine.Suspended { node = "wait"; reason = "an answer"; pending = Some (`Assoc [ ("question", `String "q?") ]); trail; _ } ->
      Alcotest.(check (list string)) "no step for the waiting node" [ "first" ] (Wkf.Trail.visited trail)
  | o -> Alcotest.failf "not awaiting on wait: %s" (outcome_string o));
  let last = List.nth (states ()) (List.length (states ()) - 1) in
  Alcotest.(check string) "suspended" "suspended" (Wkf.State.string_of_status last.status);
  Alcotest.(check (option string)) "on the waiting node" (Some "wait") last.node;
  Alcotest.(check int) "the waiting visit is not counted" 1 last.visited;
  Alcotest.(check bool) "pending is written down" true (last.pending <> None);
  let checkpoint', states' = recorder () in
  let o' = resume ~checkpoint:checkpoint' loaded last in
  (match o' with Wkf.Engine.Completed _ -> () | o -> Alcotest.failf "resume: %s" (outcome_string o));
  Alcotest.(check (list string)) "one step for it" [ "first"; "wait"; "last" ] (visited o');
  let final = List.nth (states' ()) (List.length (states' ()) - 1) in
  Alcotest.(check int) "visited = distinct nodes" 3 final.visited;
  Alcotest.(check int) "run twice" 2 !calls

let awaiting_requires_rerun () =
  let waiting = fn_handler "waiting" (fun ~config:_ ~context:_ ~trail:_ -> Lwt.return (Ok (`Assoc [ ("await", `String "x") ]))) in
  let loaded = load ~handlers:[ waiting ] (waiting_graph "fail") in
  match run loaded with
  | Wkf.Engine.Interrupted { node = "wait"; reason; _ } ->
      check_contains "the reason" reason "\"wait\"";
      check_contains "the reason" reason "await";
      check_contains "the reason" reason "on_resume: rerun"
  | o -> Alcotest.failf "not interrupted: %s" (outcome_string o)

(* A drain that stops what a node waits on (its child, typically): the node
   awaits, and the traversal is drained before it -- ready, not suspended, so
   that a restart which resumes ready traversals finds it. *)
let a_drain_turns_an_await_into_a_drained_node () =
  let control = Wkf.Control.create () in
  let calls = ref 0 in
  let waiting =
    fn_handler "waiting" (fun ~config:_ ~context:_ ~trail:_ ->
        incr calls;
        if !calls = 1 then (
          Wkf.Control.request_drain control "deploying";
          Lwt.return (Ok (`Assoc [ ("await", `String "the child was drained"); ("pending", `List []) ])))
        else Lwt.return (Ok (`Assoc [ ("answered", `Bool true) ])))
  in
  let loaded = load ~handlers:[ waiting ] (waiting_graph "rerun") in
  let checkpoint, states = recorder () in
  let o = run ~checkpoint ~control loaded in
  (match o with
  | Wkf.Engine.Drained { node = "wait"; reason = "deploying"; trail; _ } ->
      Alcotest.(check (list string)) "no step for the waiting node" [ "first" ] (Wkf.Trail.visited trail)
  | o -> Alcotest.failf "not drained before wait: %s" (outcome_string o));
  let last = List.nth (states ()) (List.length (states ()) - 1) in
  Alcotest.(check string) "ready" "ready" (Wkf.State.string_of_status last.status);
  Alcotest.(check (option string)) "on the waiting node" (Some "wait") last.node;
  Alcotest.(check int) "the waiting visit is not counted" 1 last.visited;
  let o' = resume loaded last in
  (match o' with Wkf.Engine.Completed _ -> () | o -> Alcotest.failf "resume: %s" (outcome_string o));
  Alcotest.(check (list string)) "one step for it" [ "first"; "wait"; "last" ] (visited o');
  Alcotest.(check int) "run twice" 2 !calls

let an_old_graph_returning_await_breaks_loudly () =
  (* EXG-COMP-011: a handler of an existing host that happened to return
     "await" in a graph that knows nothing of it (on_resume defaults to fail). *)
  let loaded =
    load
      {|{ "name": "old", "nodes": [
          { "name": "a", "handler": "echo", "start": true, "config": { "await": "x" } },
          { "name": "b", "handler": "echo", "terminal": true } ],
        "edges": [ { "from": "a", "to": "b" } ] }|}
  in
  match run loaded with
  | Wkf.Engine.Interrupted { reason; _ } ->
      check_contains "the reason" reason "await";
      check_contains "the reason" reason "on_resume: rerun"
  | o -> Alcotest.failf "not interrupted: %s" (outcome_string o)

(* ---- EXG-FON-008 ---- *)

let configured c =
  Printf.sprintf
    {|{ "name": "dg", "nodes": [
        { "name": "a", "handler": "echo", "start": true, "config": { "suspend": "later", "k": %d } },
        { "name": "b", "handler": "echo", "terminal": true } ],
      "edges": [ { "from": "a", "to": "b" } ] }|}
    c

let a_changed_graph_is_refused_by_default () =
  let loaded = load (configured 1) in
  let checkpoint, states = recorder () in
  ignore (run ~checkpoint loaded);
  let last = List.nth (states ()) (List.length (states ()) - 1) in
  Alcotest.(check (option string)) "the digest is written" (Some (Wkf.Loaded.digest loaded)) last.graph_digest;
  let changed = load (configured 2) in
  (match Lwt_main.run (Wkf.Engine.resume changed last) with
  | Error (Wkf.State.Graph_changed { node; expected; found }) ->
      Alcotest.(check string) "names the node" "b" node;
      Alcotest.(check string) "the graph now" (Wkf.Loaded.digest changed) expected;
      Alcotest.(check string) "the state's" (Wkf.Loaded.digest loaded) found;
      check_contains "the text" (Wkf.State.string_of_mismatch (Graph_changed { node; expected; found })) "accept_changed"
  | Error m -> Alcotest.failf "another refusal: %s" (Wkf.State.string_of_mismatch m)
  | Ok _ -> Alcotest.fail "a changed graph was resumed");
  (match resume ~accept_changed:true changed last with
  | Wkf.Engine.Completed _ -> ()
  | o -> Alcotest.failf "accepted resume: %s" (outcome_string o));
  (* a state written before the digest existed *)
  let events = ref [] in
  (match resume ~on_event:(fun e -> events := e :: !events) changed { last with graph_digest = None } with
  | Wkf.Engine.Completed _ -> ()
  | o -> Alcotest.failf "resume without digest: %s" (outcome_string o));
  Alcotest.(check bool) "and it is said" true
    (List.exists (function Wkf.Event.Resumed_without_digest { node = "b"; graph = "dg" } -> true | _ -> false) !events)

let the_digest_ignores_key_order () =
  let a = load {|{ "name": "k", "nodes": [ { "name": "a", "handler": "echo", "start": true, "terminal": true, "config": { "x": 1, "y": { "p": 1, "q": 2 } } } ] }|}
  and b = load {|{ "name": "k", "nodes": [ { "name": "a", "handler": "echo", "start": true, "terminal": true, "config": { "y": { "q": 2, "p": 1 }, "x": 1 } } ] }|}
  and c = load {|{ "name": "k", "nodes": [ { "name": "a", "handler": "echo", "start": true, "terminal": true, "config": { "y": { "q": 3, "p": 1 }, "x": 1 } } ] }|} in
  Alcotest.(check string) "same graph, keys in another order" (Wkf.Loaded.digest a) (Wkf.Loaded.digest b);
  Alcotest.(check bool) "another configuration" false (String.equal (Wkf.Loaded.digest a) (Wkf.Loaded.digest c))

(* ---- EXG-FON-009 ---- *)

let four_nodes =
  {|{ "name": "four", "nodes": [
      { "name": "n0", "handler": "count", "start": true, "config": { "price": 40 } },
      { "name": "n1", "handler": "count", "config": { "price": 30 } },
      { "name": "n2", "handler": "count", "config": { "price": 35 } },
      { "name": "n3", "handler": "count", "terminal": true, "config": { "price": 20 } } ],
    "edges": [ { "from": "n0", "to": "n1" }, { "from": "n1", "to": "n2" }, { "from": "n2", "to": "n3" } ] }|}

let rewinding_replays_from_a_step () =
  let ran = ref [] in
  let count =
    fn_handler "count" (fun ~config ~context:_ ~trail ->
        ran := List.length trail :: !ran;
        Lwt.return (Ok config))
  in
  let loaded = load ~handlers:[ count ] four_nodes in
  let checkpoint, states = recorder () in
  let full = run ~checkpoint loaded in
  let final_price = match full with Wkf.Engine.Completed { price; _ } -> price | o -> Alcotest.failf "%s" (outcome_string o) in
  let completed = List.nth (states ()) (List.length (states ()) - 1) in
  Alcotest.(check int) "four steps" 4 (List.length completed.trail);
  let rewound = Wkf.State.rewind completed ~step:2 in
  Alcotest.(check (option string)) "ready at the third node" (Some "n2") rewound.node;
  Alcotest.(check int) "two steps kept" 2 (List.length rewound.trail);
  Alcotest.(check int) "visited recomputed" 2 rewound.visited;
  Alcotest.(check (option int)) "price recomputed" (Some 30) rewound.price;
  ran := [];
  let o = resume loaded rewound in
  Alcotest.(check (list int)) "exactly the nodes of steps 2 and 3 run again" [ 2; 3 ] (List.rev !ran);
  (match o with
  | Wkf.Engine.Completed { price; _ } -> Alcotest.(check (option int)) "the price of a full traversal" final_price price
  | o -> Alcotest.failf "%s" (outcome_string o));
  match Wkf.State.rewind completed ~step:4 with
  | _ -> Alcotest.fail "a step beyond the trail was accepted"
  | exception Invalid_argument m -> check_contains "the message" m "step 4"

(* ---- EXG-FON-010 ---- *)

(* The table of SPEC-workflow §2.2 bis, plus a terminal and a broken field:
   for each, the walk and [State.patch] must pick the same successor, or
   refuse with the same message. *)
let route_cases =
  [
    ("no routes, free", [], None, false, `Assoc [ ("next", `String "b") ]);
    ("declared, taken", [ ("a", Some "b"); ("a", Some "c") ], None, false, `Assoc [ ("next", `String "b") ]);
    ("undeclared", [ ("a", Some "b"); ("a", Some "c") ], None, false, `Assoc [ ("next", `String "d") ]);
    ("end, undeclared", [ ("a", Some "b"); ("a", Some "c") ], None, false, `Assoc [ ("next", `Null) ]);
    ("end, declared", [ ("a", Some "b"); ("a", None) ], None, false, `Assoc [ ("next", `Null) ]);
    ("the edge", [ ("a", Some "b") ], Some "c", false, `Assoc []);
    ("the edge, suspending", [], Some "c", false, `Assoc [ ("suspend", `String "later") ]);
    ("terminal naming a next", [], None, true, `Assoc [ ("next", `String "b") ]);
    ("a broken next", [], Some "c", false, `Assoc [ ("next", `Int 3) ]);
    ("a dead end", [], None, false, `Assoc []);
    ("a price", [], Some "c", false, `Assoc [ ("price", `Int 12) ]);
  ]

let patch_and_walk_agree () =
  List.iter
    (fun (label, routes, edge, terminal, output) ->
      let json =
        `Assoc
          [
            ("name", `String "p");
            ( "nodes",
              `List
                ([ `Assoc
                     ([ ("name", `String "a"); ("handler", `String "echo"); ("start", `Bool true); ("config", output) ]
                     @ if terminal then [ ("terminal", `Bool true) ] else []) ]
                @ List.map
                    (fun n -> `Assoc [ ("name", `String n); ("handler", `String "echo"); ("terminal", `Bool true) ])
                    [ "b"; "c"; "d" ]) );
            ( "edges",
              `List (match edge with Some t -> [ `Assoc [ ("from", `String "a"); ("to", `String t) ] ] | None -> []) );
            ( "routes",
              `List
                (List.map
                   (fun (f, t) ->
                     `Assoc ([ ("from", `String f) ] @ match t with Some t -> [ ("to", `String t) ] | None -> []))
                   routes) );
          ]
      in
      let loaded = load (Yojson.Safe.to_string json) in
      let checkpoint, states = recorder () in
      let o = run ~checkpoint loaded in
      (* the walk's decision: the first state written after "a" returned *)
      let after_a =
        List.find_opt (fun (s : Wkf.State.t) -> List.length s.trail = 1) (states ())
      in
      let start = { (List.hd (states ())) with trail = []; visited = 0 } in
      match (Wkf.State.patch loaded start ~as_node:"a" ~output, o) with
      | Error m, Wkf.Engine.Interrupted { reason; _ } -> Alcotest.(check string) (label ^ ": same refusal") reason m
      | Error m, o -> Alcotest.failf "%s: patch refused (%s), the walk did %s" label m (outcome_string o)
      | Ok p, _ -> (
          match after_a with
          | None -> Alcotest.failf "%s: the walk wrote nothing after a" label
          | Some w ->
              let w =
                (* the walk ends on completion with the node that ended it *)
                if w.status = `Interrupted then Alcotest.failf "%s: the walk was interrupted, the patch was not" label
                else w
              in
              Alcotest.(check string) (label ^ ": status") (Wkf.State.string_of_status w.status) (Wkf.State.string_of_status p.status);
              Alcotest.(check (option string)) (label ^ ": node") w.node p.node;
              Alcotest.(check (option int)) (label ^ ": price") w.price p.price;
              Alcotest.(check int) (label ^ ": visited") w.visited p.visited))
    route_cases

(* ---- EXG-COMP-007 ---- *)

let read_by_c64eb51 json =
  match Old_reader.State_c64eb51_j.state_of_string json with
  | _ -> Ok ()
  | exception e -> Error (Printexc.to_string e)

let states_cross_the_two_commits () =
  (* new states, written by this lot, read by the reader of c64eb51 *)
  let waiting =
    fn_handler "waiting" (fun ~config:_ ~context:_ ~trail:_ ->
        Lwt.return (Ok (`Assoc [ ("await", `String "x"); ("pending", `List [ `Int 1 ]) ])))
  in
  let loaded = load ~handlers:[ waiting ] (waiting_graph "rerun") in
  let checkpoint, states = recorder () in
  ignore (run ~checkpoint loaded);
  List.iter
    (fun s ->
      match read_by_c64eb51 (Wkf.State.to_json_string s) with
      | Ok () -> ()
      | Error e -> Alcotest.failf "the reader of c64eb51 refused %s: %s" (Wkf.State.to_json_string s) e)
    (states ());
  (* old states, from the witnesses, read by this lot *)
  let dir = "temoins/attendus" in
  let n = ref 0 in
  Array.iter
    (fun f ->
      In_channel.with_open_bin (Filename.concat dir f) In_channel.input_all
      |> String.split_on_char '\n'
      |> List.iter (fun l ->
             let prefix = "state: " in
             let k = String.length prefix in
             if String.length l > k && String.sub l 0 k = prefix then (
               incr n;
               match Wkf.State.of_json_string (String.sub l k (String.length l - k)) with
               | Ok _ -> ()
               | Error e -> Alcotest.failf "%s: a state of c64eb51 was refused: %s" f e)))
    (Sys.readdir dir);
  Alcotest.(check bool) (Printf.sprintf "%d states of c64eb51 read" !n) true (!n > 1000)


(* ==== lot F1 ==== *)

(* A clock that does not wait: it records what it was asked to wait. *)
let fake_clock () =
  let waits = ref [] in
  let sleep d =
    waits := d :: !waits;
    Lwt.return_unit
  in
  (sleep, fun () -> List.rev_map (fun d -> int_of_float (Float.round (d *. 1000.))) !waits)

(* Fails [n] times, then returns; counts its calls. *)
let flaky ?(final = `Assoc [ ("ok", `Bool true) ]) ?(how = `Error) n =
  let calls = ref 0 in
  let h =
    fn_handler "flaky" (fun ~config:_ ~context:_ ~trail:_ ->
        incr calls;
        if !calls <= n then
          match how with
          | `Error -> Lwt.return (Error (Printf.sprintf "call %d failed" !calls))
          | `Raise -> failwith (Printf.sprintf "call %d raised" !calls)
          | `Field r -> Lwt.return (Ok (`Assoc ([ ("failure", `String "refused") ] @ r)))
        else Lwt.return (Ok final))
  in
  (h, calls)

let one_node ?(extra = "") ?(on_resume = "rerun") ?(defaults = "") handler =
  Printf.sprintf
    {|{ "name": "r", %s "nodes": [ { "name": "a", "handler": %S, "start": true, "terminal": true, "on_resume": %S %s } ] }|}
    (if defaults = "" then "" else Printf.sprintf {|"defaults": %s,|} defaults)
    handler on_resume
    (if extra = "" then "" else ", " ^ extra)

let retry_delays_follow_the_formula () =
  let h, calls = flaky 3 in
  let loaded = load ~handlers:[ h ] (one_node ~extra:{|"retry": { "max_attempts": 4, "jitter": false }|} "flaky") in
  let sleep, waits = fake_clock () in
  (match run_with ~sleep loaded with
  | Wkf.Engine.Completed _ -> ()
  | o -> Alcotest.failf "%s" (outcome_string o));
  Alcotest.(check (list int)) "500, 1000, 2000 ms" [ 500; 1000; 2000 ] (waits ());
  Alcotest.(check int) "four calls" 4 !calls;
  (* the cap, and the pure function *)
  let r = { Wkf.Graph.max_attempts = 10; initial_ms = 500; backoff = 2.0; max_ms = 3000; jitter = false } in
  Alcotest.(check (list int)) "capped at max_ms" [ 500; 1000; 2000; 3000; 3000 ]
    (List.map (fun a -> Wkf.Policy.delay_ms r ~attempt:a ~draw:0.7) [ 1; 2; 3; 4; 5 ]);
  Alcotest.(check int) "the jitter scales" 350 (Wkf.Policy.delay_ms { r with jitter = true } ~attempt:1 ~draw:0.7)

let jitter_is_drawn_from_the_seed () =
  let delays seed =
    let h, _ = flaky 3 in
    let loaded = load ~handlers:[ h ] (one_node ~extra:{|"retry": { "max_attempts": 4 }|} "flaky") in
    let sleep, waits = fake_clock () in
    ignore (run_with ~sleep ~seed loaded);
    waits ()
  in
  let d = delays 7 in
  Alcotest.(check (list int)) "same seed, same delays" d (delays 7);
  List.iteri
    (fun i ms ->
      let base = 500 * (1 lsl i) in
      Alcotest.(check bool) (Printf.sprintf "%d within [%d, %d]" ms (base / 2) base) true (ms >= base / 2 && ms <= base))
    d

let retry_requires_rerun () =
  let refused json =
    match Wkf.Loaded.of_graph ~registry:(registry_with [ fst (flaky 0) ]) (graph_of_json json) with
    | Ok _ -> Alcotest.fail "accepted"
    | Error es -> List.map Wkf.Loaded.string_of_error es
  in
  (match refused (one_node ~on_resume:"fail" ~extra:{|"retry": { "max_attempts": 3 }|} "flaky") with
  | [ m ] ->
      check_contains "the refusal" m "\"a\"";
      check_contains "the refusal" m "on_resume: rerun"
  | ms -> Alcotest.failf "unexpected: %s" (String.concat "; " ms));
  (* through the graph's defaults as well *)
  (match refused (one_node ~on_resume:"fail" ~defaults:{|{ "retry": { "max_attempts": 2 } }|} "flaky") with
  | [ m ] -> check_contains "the refusal" m "\"a\""
  | ms -> Alcotest.failf "unexpected: %s" (String.concat "; " ms));
  match
    refused
      {|{ "name": "r", "defaults": { "retry": { "max_attempts": 0 }, "timeout_ms": 0 }, "nodes": [
          { "name": "a", "handler": "flaky", "start": true, "terminal": true, "on_resume": "rerun",
            "retry": { "max_attempts": 2, "initial_ms": 100, "max_ms": 50, "backoff": 0.5 } } ] }|}
  with
  | ms ->
      Alcotest.(check (list string)) "every bad setting, named"
        [
          "the graph's defaults: retry.max_attempts is 0, and must be at least 1";
          "the graph's defaults: timeout_ms is 0, and must be positive";
          "node \"a\": retry.backoff is 0.5, and must be at least 1";
          "node \"a\": retry.max_ms is 50, below initial_ms (100)";
        ]
        ms

let failures_are_retried_and_counted () =
  List.iter
    (fun how ->
      let h, calls = flaky ~how 2 in
      let loaded = load ~handlers:[ h ] (one_node ~extra:{|"retry": { "max_attempts": 5 }|} "flaky") in
      let sleep, _ = fake_clock () in
      let retries = ref [] in
      let on_event = function
        | Wkf.Event.Node_retry_scheduled { attempt; message; _ } as e ->
            retries := (attempt, message) :: !retries;
            Alcotest.(check string) "a warning" "warning"
              (match Wkf.Event.level e with `Warning -> "warning" | `Info -> "info" | `Error -> "error")
        | _ -> ()
      in
      match run_with ~on_event ~sleep loaded with
      | Wkf.Engine.Completed { trail = [ step ]; _ } ->
          Alcotest.(check int) "attempts in the step" 3 step.attempts;
          Alcotest.(check int) "three calls" 3 !calls;
          Alcotest.(check (list int)) "two retries" [ 1; 2 ] (List.rev_map fst !retries)
      | o -> Alcotest.failf "%s" (outcome_string o))
    [ `Error; `Raise; `Field [] ];
  (* "retryable": false is final *)
  let h, calls = flaky ~how:(`Field [ ("retryable", `Bool false) ]) 2 in
  let loaded = load ~handlers:[ h ] (one_node ~extra:{|"retry": { "max_attempts": 5 }|} "flaky") in
  let sleep, waits = fake_clock () in
  (match run_with ~sleep loaded with
  | Wkf.Engine.Interrupted { trail = [ step ]; _ } -> Alcotest.(check int) "one attempt" 1 step.attempts
  | o -> Alcotest.failf "%s" (outcome_string o));
  Alcotest.(check int) "called once" 1 !calls;
  Alcotest.(check (list int)) "no wait" [] (waits ());
  (* and the last failure is the one reported, once *)
  let h, _ = flaky 9 in
  let loaded = load ~handlers:[ h ] (one_node ~extra:{|"retry": { "max_attempts": 3 }|} "flaky") in
  let sleep, _ = fake_clock () in
  let failed = ref 0 in
  match run_with ~sleep ~on_event:(function Wkf.Event.Node_failed _ -> incr failed | _ -> ()) loaded with
  | Wkf.Engine.Interrupted { reason = "call 3 failed"; trail = [ step ]; _ } ->
      Alcotest.(check int) "attempts" 3 step.attempts;
      Alcotest.(check int) "one Node_failed" 1 !failed
  | o -> Alcotest.failf "%s" (outcome_string o)

let a_timeout_cancels_the_handler () =
  let cancelled = ref false in
  let stuck =
    fn_handler "stuck" (fun ~config:_ ~context:_ ~trail:_ ->
        let p, _ = Lwt.task () in
        Lwt.on_cancel p (fun () -> cancelled := true);
        p)
  in
  let loaded = load ~handlers:[ stuck ] (one_node ~on_resume:"fail" ~extra:{|"timeout_ms": 250|} "stuck") in
  let sleep, waits = fake_clock () in
  (match run_with ~sleep loaded with
  | Wkf.Engine.Interrupted { reason; _ } ->
      check_contains "the reason" reason "\"a\"";
      check_contains "the reason" reason "250 ms"
  | o -> Alcotest.failf "%s" (outcome_string o));
  Alcotest.(check bool) "cancelled" true !cancelled;
  Alcotest.(check (list int)) "waited for the timeout" [ 250 ] (waits ());
  (* a timeout is retried like any failure *)
  let calls = ref 0 in
  let slow_then_fast =
    fn_handler "stf" (fun ~config:_ ~context:_ ~trail:_ ->
        incr calls;
        if !calls = 1 then fst (Lwt.task ()) else Lwt.return (Ok (`Assoc [])))
  in
  let loaded =
    load ~handlers:[ slow_then_fast ] (one_node ~extra:{|"timeout_ms": 100, "retry": { "max_attempts": 2, "jitter": false }|} "stf")
  in
  let sleep, waits = fake_clock () in
  match run_with ~sleep loaded with
  | Wkf.Engine.Completed { trail = [ step ]; _ } ->
      Alcotest.(check int) "second attempt" 2 step.attempts;
      Alcotest.(check (list int)) "the timeout, then the delay; the second attempt answered at once" [ 100; 500 ] (waits ())
  | o -> Alcotest.failf "%s" (outcome_string o)

let defaults_apply_where_nodes_are_silent () =
  let loaded =
    load
      {|{ "name": "d", "defaults": { "retry": { "max_attempts": 3, "initial_ms": 10 }, "timeout_ms": 900 }, "nodes": [
          { "name": "a", "handler": "echo", "start": true, "on_resume": "rerun" },
          { "name": "b", "handler": "echo", "on_resume": "rerun", "timeout_ms": 50, "retry": { "max_attempts": 2 } },
          { "name": "c", "handler": "echo", "terminal": true, "retry": { "max_attempts": 1 } } ],
        "edges": [ { "from": "a", "to": "b" }, { "from": "b", "to": "c" } ] }|}
  in
  let policy n = (Option.get (Wkf.Loaded.find loaded n)).policy in
  let show (p : Wkf.Policy.t) =
    Printf.sprintf "%d/%s/%s" p.attempts
      (match p.retry with Some r -> string_of_int r.initial_ms | None -> "-")
      (match p.timeout_ms with Some t -> string_of_int t | None -> "-")
  in
  Alcotest.(check string) "a: the defaults" "3/10/900" (show (policy "a"));
  Alcotest.(check string) "b: its own" "2/500/50" (show (policy "b"));
  Alcotest.(check string) "c: one attempt, needs no rerun" "1/500/900" (show (policy "c"))

let cost_counts_every_attempt () =
  let loaded = load (one_node ~extra:{|"max_cost": 10, "retry": { "max_attempts": 3 }|} "echo") in
  Alcotest.(check int) "10 x 3" 30 (Wkf.Cost.from_start loaded)

let the_lot_needs_no_real_clock () =
  let t0 = Unix.gettimeofday () in
  retry_delays_follow_the_formula ();
  failures_are_retried_and_counted ();
  a_timeout_cancels_the_handler ();
  let dt = Unix.gettimeofday () -. t0 in
  Alcotest.(check bool) (Printf.sprintf "%.3f s, under one second" dt) true (dt < 1.0)


(* ---- lot F2: declared loops, max_visits, the bound ---- *)

let load_result ?(handlers = []) json = Wkf.Loaded.of_graph ~registry:(registry_with handlers) (graph_of_json json)

let errors_of json =
  match load_result json with
  | Ok _ -> Alcotest.failf "graph accepted, a refusal was expected: %s" json
  | Error es -> List.map Wkf.Loaded.string_of_error es

let warnings_of json =
  match load_result json with
  | Ok (_, ws) -> List.map Wkf.Loaded.string_of_warning ws
  | Error es -> Alcotest.failf "graph refused: %s" (String.concat "; " (List.map Wkf.Loaded.string_of_error es))

(* a -> b by an edge, b -> a by a route, marked or not; costs 3 and 5 *)
let two_cycle ?(loop = true) ?(budget = 8) ?(visits = "") () =
  Printf.sprintf
    {|{ "name": "cyc", "node_budget": %d, "nodes": [
        { "name": "a", "handler": "echo", "start": true, "max_cost": 3 %s },
        { "name": "b", "handler": "echo", "max_cost": 5 %s } ],
      "edges": [ { "from": "a", "to": "b" } ],
      "routes": [ { "from": "b", "to": "a", "loop": %b } ] }|}
    budget visits visits loop

let declared_loops_are_accepted () =
  ignore (load (two_cycle ()));
  let errs = String.concat "; " (errors_of (two_cycle ~loop:false ())) in
  check_contains "unmarked cycle" errs "cycle";
  Alcotest.(check bool) ("names both nodes: " ^ errs) true (contains errs "a" && contains errs "b");
  (* b -> a is marked, but b -> c -> b passes through no marked edge *)
  let other =
    {|{ "name": "two", "nodes": [
        { "name": "a", "handler": "echo", "start": true },
        { "name": "b", "handler": "echo" },
        { "name": "c", "handler": "echo" } ],
      "edges": [ { "from": "a", "to": "b" } ],
      "routes": [ { "from": "b", "to": "a", "loop": true }, { "from": "b", "to": "c" }, { "from": "c", "to": "b" } ] }|}
  in
  let errs = String.concat "; " (errors_of other) in
  check_contains "the other cycle" errs "cycle";
  Alcotest.(check bool) ("names b and c, not a: " ^ errs) true (contains errs "cycle: b -> c" || contains errs "cycle: c -> b")

let visits_are_limited () =
  let calls = ref 0 in
  let again = fn_handler "again" (fun ~config:_ ~context:_ ~trail:_ -> incr calls; Lwt.return (Ok (`Assoc []))) in
  let loaded =
    load ~handlers:[ again ]
      {|{ "name": "v", "nodes": [
          { "name": "a", "handler": "again", "start": true, "max_visits": 3, "on_failure": "divert", "failure_target": "out" },
          { "name": "out", "handler": "echo", "terminal": true } ],
        "edges": [ { "from": "a", "to": "a", "loop": true } ] }|}
  in
  let limits = ref [] in
  let on_event = function Wkf.Event.Visit_limit_reached { node; limit } -> limits := (node, limit) :: !limits | _ -> () in
  let o = run ~on_event loaded in
  (match o with Wkf.Engine.Completed _ -> () | o -> Alcotest.failf "not completed: %s" (outcome_string o));
  Alcotest.(check int) "the handler ran three times" 3 !calls;
  Alcotest.(check (list (pair string int))) "one event" [ ("a", 3) ] !limits;
  let trail = Wkf.Engine.trail o in
  Alcotest.(check (list string)) "the path" [ "a"; "a"; "a"; "a"; "out" ] (List.map (fun (s : Wkf.Trail.step) -> s.node) trail);
  (match List.nth trail 3 with
  | { failure = Some f; _ } -> Alcotest.(check string) "its failure" "visit limit of 3 reached" f
  | _ -> Alcotest.fail "the fourth step carries no failure");
  let errs = String.concat "; " (errors_of {|{ "name": "z", "nodes": [ { "name": "a", "handler": "echo", "start": true, "terminal": true, "max_visits": 0 } ] }|}) in
  check_contains "max_visits 0" errs "max_visits"

let loops_without_limit_are_named () =
  let ws = String.concat "; " (warnings_of (two_cycle ())) in
  check_contains "unlimited loop" ws "max_visits";
  let ws = warnings_of (two_cycle ~visits:{|, "max_visits": 2|} ()) in
  Alcotest.(check bool) ("no loop warning once limited: " ^ String.concat "; " ws) false
    (List.exists (fun w -> contains w "max_visits") ws)

let the_walk_bound () =
  Alcotest.(check int) "3/5 cycle, budget 8" 32 (Wkf.Cost.from_start (load (two_cycle ())));
  let open_entry =
    {|{ "name": "o", "nodes": [
        { "name": "e", "handler": "echo", "start": true },
        { "name": "x", "handler": "echo", "terminal": true, "max_cost": 100 } ] }|}
  in
  Alcotest.(check int) "an open node gives a finite bound" 100 (Wkf.Cost.from_start (load open_entry))

let the_component_bound () =
  Alcotest.(check int) "max_visits 2 each, budget 50" 16
    (Wkf.Cost.from_start (load (two_cycle ~budget:50 ~visits:{|, "max_visits": 2|} ())));
  Alcotest.(check int) "unlimited, budget 50: the walk" 200 (Wkf.Cost.from_start (load (two_cycle ~budget:50 ())))

let the_verdict_names_open_nodes () =
  let open_entry =
    {|{ "name": "o", "nodes": [
        { "name": "e", "handler": "echo", "start": true },
        { "name": "x", "handler": "echo", "terminal": true, "max_cost": 100 } ] }|}
  in
  (match Wkf.Cost.check_price (load open_entry) ~price:50 with
  | Wkf.Cost.Over { cost = 100; price = 50; coarse = [ "e" ] } as v -> check_contains "the text" (Wkf.Cost.string_of_verdict v) "\"e\""
  | v -> Alcotest.failf "unexpected verdict: %s" (Wkf.Cost.string_of_verdict v));
  match Wkf.Cost.check_price (load (two_cycle ())) ~price:40 with
  | Wkf.Cost.Within { cost = 32; price = 40; coarse = [] } -> ()
  | v -> Alcotest.failf "unexpected verdict: %s" (Wkf.Cost.string_of_verdict v)

let steps_follow_the_same_rules () =
  let l = load (two_cycle ()) in
  Alcotest.(check (option int)) "from the start" (Some 8) (Wkf.Cost.steps_from l "a");
  Alcotest.(check (option int)) "5 visited" (Some 3) (Wkf.Cost.steps_from ~visited:5 l "b");
  Alcotest.(check (option int)) "all visited" (Some 0) (Wkf.Cost.steps_from ~visited:8 l "b");
  Alcotest.(check (option int)) "limited loop" (Some 4)
    (Wkf.Cost.steps_from (load (two_cycle ~budget:50 ~visits:{|, "max_visits": 2|} ())) "a")

let loops_are_drawn () =
  let dot = Wkf.Dot.of_loaded (load (two_cycle ~visits:{|, "max_visits": 2|} ())) in
  check_contains "dot" dot "max_visits 2";
  let line_of arrow = List.find_opt (fun l -> contains l arrow) (String.split_on_char '\n' dot) in
  (match line_of "\"b\" -> \"a\"" with
  | Some l -> Alcotest.(check bool) ("the loop route, bold and labelled: " ^ l) true (contains l "style=\"bold\"" && contains l "label=\"loop")
  | None -> Alcotest.failf "no arrow b -> a: %s" dot);
  (match line_of "\"a\" -> \"b\"" with
  | Some l -> Alcotest.(check bool) ("the edge a -> b is plain: " ^ l) false (contains l "bold" || contains l "loop")
  | None -> Alcotest.failf "no arrow a -> b: %s" dot);
  let dot =
    Wkf.Dot.of_loaded
      (load
         {|{ "name": "self", "nodes": [
             { "name": "a", "handler": "echo", "start": true, "max_visits": 3, "on_failure": "divert", "failure_target": "out" },
             { "name": "out", "handler": "echo", "terminal": true } ],
           "edges": [ { "from": "a", "to": "a", "loop": true } ] }|})
  in
  match List.find_opt (fun l -> contains l "\"a\" -> \"a\"") (String.split_on_char '\n' dot) with
  | Some l -> Alcotest.(check bool) ("the loop edge, bold and labelled: " ^ l) true (contains l "style=\"bold\"" && contains l "label=\"loop")
  | None -> Alcotest.failf "no arrow a -> a: %s" dot

(* EXG-PERF-001: 200 nodes, 400 routes and a chain of edges, budget 50 *)
let the_bound_is_cheap () =
  let n = 200 in
  let name i = Printf.sprintf "n%03d" i in
  let nodes =
    List.init n (fun i ->
        Printf.sprintf {|{ "name": "%s", "handler": "echo", "max_cost": %d %s %s }|} (name i) ((i * 7) mod 13)
          (if i = 0 then {|, "start": true|} else "")
          (if i = n - 1 then {|, "terminal": true|} else {|, "max_visits": 3|}))
  in
  let edges = List.init (n - 1) (fun i -> Printf.sprintf {|{ "from": "%s", "to": "%s" }|} (name i) (name (i + 1))) in
  let routes =
    List.concat
      (List.init (n - 1) (fun i ->
           let fwd = min (n - 1) (i + 2) and back = max 0 (i - 5) in
           [ Printf.sprintf {|{ "from": "%s", "to": "%s" }|} (name i) (name fwd);
             Printf.sprintf {|{ "from": "%s", "to": "%s", "loop": true }|} (name i) (name back) ]))
  in
  let json =
    Printf.sprintf {|{ "name": "big", "node_budget": 50, "nodes": [ %s ], "edges": [ %s ], "routes": [ %s ] }|}
      (String.concat ", " nodes) (String.concat ", " edges) (String.concat ", " routes)
  in
  let l = load json in
  let times =
    List.init 100 (fun _ ->
        let t0 = Unix.gettimeofday () in
        ignore (Wkf.Cost.check_price l ~price:100);
        Unix.gettimeofday () -. t0)
    |> List.sort compare
  in
  let median = List.nth times 50 *. 1000. in
  Printf.printf "EXG-PERF-001: %d routes, check_price median %.3f ms, max %.3f ms over 100 runs\n" (List.length routes) median
    (List.nth times 99 *. 1000.);
  Alcotest.(check bool) (Printf.sprintf "median %.3f ms under 10 ms" median) true (median < 10.)


(* ---- the BOUNDED hook (core of lot F4, EXG-FON-206) ---- *)

(* plays [graph] [branches] times; its bound is theirs *)
module Plays = struct
  let name = "plays"

  type config = { graph : string; branches : int }

  let read_config = function
    | `Assoc l -> (
        match (List.assoc_opt "graph" l, List.assoc_opt "branches" l) with
        | Some (`String graph), Some (`Int branches) -> { graph; branches }
        | _ -> failwith "plays: graph (string) and branches (int) expected")
    | _ -> failwith "plays: an object expected"

  let run ~config:_ ~context:_ ~trail:_ = Lwt.return (Ok (`Assoc []))
  let references c = [ c.graph ]
  let bound c ~bound_of = c.branches * bound_of c.graph
end

let composite ?(max_cost = 0) ?(attempts = 1) () =
  Printf.sprintf
    {|{ "name": "parent", "nodes": [
        { "name": "fan", "handler": "plays", "start": true, "terminal": true, "max_cost": %d, "on_resume": "rerun",
          "retry": { "max_attempts": %d }, "config": { "graph": "child", "branches": 3 } } ] }|}
    max_cost attempts

let bounded_registry () =
  let r = registry_with [] in
  Wkf.Registry.register_bounded ~registry:r (module Plays);
  r

let of_graph ?bound_of json = Wkf.Loaded.of_graph ~registry:(bounded_registry ()) ?bound_of (graph_of_json json)

let a_composite_takes_the_bound_of_its_graphs () =
  let child = function "child" -> Some 40 | _ -> None in
  (match of_graph ~bound_of:child (composite ~max_cost:10 ()) with
  | Ok (l, ws) ->
      Alcotest.(check int) "3 x 40, not the declared 10" 120 (Wkf.Cost.from_start l);
      let ws = String.concat "; " (List.map Wkf.Loaded.string_of_warning ws) in
      check_contains "the warning" ws "max_cost 10";
      check_contains "the warning" ws "(120)"
  | Error es -> Alcotest.failf "refused: %s" (String.concat "; " (List.map Wkf.Loaded.string_of_error es)));
  (match of_graph ~bound_of:child (composite ~max_cost:500 ()) with
  | Ok (l, ws) ->
      Alcotest.(check int) "the computed bound is retained" 120 (Wkf.Cost.from_start l);
      Alcotest.(check (list string)) "no warning above the bound" [] (List.map Wkf.Loaded.string_of_warning ws)
  | Error _ -> Alcotest.fail "refused");
  (match of_graph ~bound_of:child (composite ~attempts:2 ()) with
  | Ok (l, _) -> Alcotest.(check int) "every attempt may play the graphs" 240 (Wkf.Cost.from_start l)
  | Error _ -> Alcotest.fail "refused");
  Alcotest.(check (result (list string) string)) "references read through the registry" (Ok [ "child" ])
    (Wkf.Registry.references ~registry:(bounded_registry ()) "plays" (`Assoc [ ("graph", `String "child"); ("branches", `Int 1) ]));
  Alcotest.(check (result (list string) string)) "none for an ordinary handler" (Ok [])
    (Wkf.Registry.references ~registry:(bounded_registry ()) "echo" (`Assoc []))

let an_unknown_reference_is_refused () =
  List.iter
    (fun bound_of ->
      match of_graph ?bound_of (composite ()) with
      | Ok _ -> Alcotest.fail "a composite playing an unknown graph was accepted"
      | Error es ->
          let es = String.concat "; " (List.map Wkf.Loaded.string_of_error es) in
          check_contains "the error" es "\"fan\" plays graph \"child\"")
    [ None; Some (fun _ -> None) ]

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "wkf-flow, the core"
    [
      ( "EXG-FON-001 the output in Node_finished",
        [ case "every output, in order" node_finished_carries_the_output; case "never in the text" node_finished_text_carries_no_output ] );
      ( "EXG-FON-002/003 emission",
        [
          case "a thousand values, in order, before the finish" a_thousand_emissions_in_order;
          case "outside a traversal" emitting_outside_a_traversal;
          case "after the node returned" emitting_after_the_node_returned;
        ] );
      ("EXG-FON-004 run information", [ case "a loop leaves before the budget" a_loop_leaves_before_the_budget ]);
      ("EXG-FON-005 drain", [ case "the node in flight finishes, the next is ready" a_drain_waits_for_the_node_in_flight ]);
      ( "EXG-FON-006/007 await",
        [
          case "the node is run again, one step" an_awaiting_node_is_run_again;
          case "only on a rerun node" awaiting_requires_rerun;
          case "EXG-FON-005 under a drain, drained before the node" a_drain_turns_an_await_into_a_drained_node;
          case "EXG-COMP-011 an old graph breaks loudly" an_old_graph_returning_await_breaks_loudly;
        ] );
      ( "EXG-FON-008 graph digest",
        [ case "a changed graph is refused, unless accepted" a_changed_graph_is_refused_by_default; case "key order does not matter" the_digest_ignores_key_order ] );
      ("EXG-FON-009 rewind", [ case "replays from a step" rewinding_replays_from_a_step ]);
      ("EXG-FON-010 patch", [ case "the walk and the patch agree, case by case" patch_and_walk_agree ]);
      ("EXG-COMP-007 states", [ case "read across c64eb51 and this lot" states_cross_the_two_commits ]);
      ( "EXG-FON-011 retry delays",
        [ case "500, 1000, 2000, capped" retry_delays_follow_the_formula; case "jitter from the seed" jitter_is_drawn_from_the_seed ] );
      ("EXG-FON-012 retry needs rerun", [ case "refused at load, and bad settings named" retry_requires_rerun ]);
      ("EXG-FON-013 what is retried", [ case "errors, exceptions, failure fields; one step" failures_are_retried_and_counted ]);
      ("EXG-FON-014 timeout", [ case "cancels, names the delay, is retried" a_timeout_cancels_the_handler ]);
      ("EXG-FON-015 defaults", [ case "the node wins" defaults_apply_where_nodes_are_silent ]);
      ("EXG-FON-016 injected clock", [ case "the lot runs in under a second" the_lot_needs_no_real_clock ]);
      ("EXG-FON-017 cost", [ case "max_cost x max_attempts" cost_counts_every_attempt ]);
      ("EXG-FON-018 declared loops", [ case "marked accepted, unmarked refused, the other cycle refused" declared_loops_are_accepted ]);
      ( "EXG-FON-019 max_visits",
        [ case "the fourth visit diverts" visits_are_limited; case "a loop without a limit is named" loops_without_limit_are_named ] );
      ("EXG-FON-020 walk bound", [ case "32 on the 3/5 cycle, finite on an open entry" the_walk_bound ]);
      ("EXG-FON-021 component bound", [ case "16 with max_visits 2" the_component_bound ]);
      ("EXG-FON-022 verdict", [ case "Over with coarse = [entry]" the_verdict_names_open_nodes ]);
      ("EXG-FON-023 steps", [ case "8 on the cycle, capped by what is left" steps_follow_the_same_rules ]);
      ("EXG-FON-024 drawing", [ case "loop arrows bold, max_visits written" loops_are_drawn ]);
      ("EXG-PERF-001 bound", [ case "200 nodes, budget 50, under 10 ms" the_bound_is_cheap ]);
      ( "EXG-FON-206 BOUNDED hook",
        [ case "a composite costs the bound of its graphs" a_composite_takes_the_bound_of_its_graphs; case "an unknown reference is refused" an_unknown_reference_is_refused ] );
    ]
