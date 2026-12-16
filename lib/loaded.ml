type node = {
  definition : Definition.node;
  run : Registry.runner;
  edge : string option;
  routes : string list option;
  may_end : bool;
  policy : Policy.t;
  max_visits : int option;
  cost : int;
}

type t = {
  graph : Definition.t;
  start : string;
  nodes : (string, node) Hashtbl.t;
  dag : Dag.t;
  digest : string;
}

type error =
  | No_start_node
  | Several_start_nodes of string list
  | Duplicate_node of string
  | Unknown_handler of { node : string; handler : string }
  | Bad_config of { node : string; handler : string; message : string }
  | Unknown_edge_endpoint of { from_ : string; to_ : string; missing : string }
  | Several_edges_from of string
  | Unknown_route_endpoint of { from_ : string; to_ : string option; missing : string }
  | Unknown_failure_target of { node : string; target : string }
  | Divert_without_target of string
  | Non_positive_node_budget of int
  | Cycle of string list
  | Retry_without_rerun of string
  | Invalid_policy of { node : string; field : string; message : string }
  | Invalid_max_visits of { node : string; value : int }
  | Unknown_graph_reference of { node : string; graph : string }

type warning =
  | Unreachable_node of string
  | Terminal_with_edge of string
  | Terminal_with_route of string
  | No_way_out of string
  | Loop_without_limit of string list
  | Max_cost_below_bound of { node : string; declared : int; bound : int }

let string_of_error = function
  | No_start_node -> "no node is marked as the start of the graph"
  | Several_start_nodes ns ->
      Printf.sprintf "several nodes are marked as the start: %s" (String.concat ", " ns)
  | Duplicate_node n -> Printf.sprintf "two nodes are named %S" n
  | Unknown_handler { node; handler } ->
      Printf.sprintf "node %S names handler %S, which no handler in the registry answers to" node
        handler
  | Bad_config { node; handler; message } ->
      Printf.sprintf "node %S: handler %S refused its configuration: %s" node handler message
  | Unknown_edge_endpoint { from_; to_; missing } ->
      Printf.sprintf "edge %S -> %S: there is no node named %S" from_ to_ missing
  | Several_edges_from n ->
      Printf.sprintf "node %S has more than one outgoing edge; a node has at most one" n
  | Unknown_route_endpoint { from_; to_; missing } ->
      Printf.sprintf "route %S -> %s: there is no node named %S" from_
        (match to_ with Some t -> Printf.sprintf "%S" t | None -> "(end)")
        missing
  | Unknown_failure_target { node; target } ->
      Printf.sprintf "node %S diverts to %S on failure, and there is no node named %S" node target
        target
  | Divert_without_target n ->
      Printf.sprintf "node %S is set to divert on failure but names no failure_target" n
  | Non_positive_node_budget b ->
      Printf.sprintf "node_budget is %d; a traversal that may visit no node is not a traversal" b
  | Cycle ns -> Printf.sprintf "these nodes form a cycle: %s" (String.concat " -> " ns)
  | Retry_without_rerun n ->
      Printf.sprintf
        "node %S retries a failed attempt and is not declared on_resume: rerun; a failed attempt may have \
         done its work already, and only a node declared rerunnable may be run again"
        n
  | Invalid_policy { node; field; message } ->
      if String.equal node "defaults" then Printf.sprintf "the graph's defaults: %s %s" field message
      else Printf.sprintf "node %S: %s %s" node field message
  | Invalid_max_visits { node; value } ->
      Printf.sprintf "node %S: max_visits is %d, and must be at least 1" node value
  | Unknown_graph_reference { node; graph } ->
      Printf.sprintf
        "node %S plays graph %S, whose bound is not known here: load %S first, or it does not exist" node graph
        graph

let string_of_warning = function
  | Unreachable_node n ->
      Printf.sprintf
        "nothing points at node %S: no edge and no fallback branch leads to it, and it is not the \
         start -- which is a forgotten edge far more often than it is a node a handler routes to"
        n
  | Terminal_with_edge n ->
      Printf.sprintf "node %S is terminal and has an outgoing edge, which will never be followed" n
  | Terminal_with_route n ->
      Printf.sprintf
        "node %S is terminal and declares routes, which will never be taken: a terminal node's \"next\" \
         is ignored"
        n
  | No_way_out n ->
      Printf.sprintf
        "node %S is not terminal and has no outgoing edge: unless its handler names a successor, a \
         traversal ends there as interrupted"
        n
  | Loop_without_limit ns ->
      Printf.sprintf
        "the declared loop through %s does not give every node a max_visits: only the node budget bounds \
         it, and so does its cost bound"
        (String.concat ", " (List.map (Printf.sprintf "%S") ns))
  | Max_cost_below_bound { node; declared; bound } ->
      Printf.sprintf
        "node %S declares max_cost %d, below the bound of the graphs it plays (%d): the bound is retained"
        node declared bound

(* Duplicates, and the outgoing edges gathered per node. Both are needed before
   anything else: the rest of the checks look nodes and edges up by name. *)
let index_nodes (g : Definition.t) =
  let table = Hashtbl.create 16 in
  let errors =
    List.filter_map
      (fun (n : Definition.node) ->
        if Hashtbl.mem table n.name then Some (Duplicate_node n.name)
        else (
          Hashtbl.replace table n.name n;
          None))
      g.nodes
  in
  (table, errors)

let index_edges (g : Definition.t) known =
  let table = Hashtbl.create 16 in
  let errors =
    List.concat_map
      (fun (e : Definition.edge) ->
        let missing =
          List.filter_map
            (fun v ->
              if Hashtbl.mem known v then None
              else Some (Unknown_edge_endpoint { from_ = e.from_; to_ = e.to_; missing = v }))
            [ e.from_; e.to_ ]
        in
        if missing <> [] then missing
        else if Hashtbl.mem table e.from_ then [ Several_edges_from e.from_ ]
        else (
          Hashtbl.replace table e.from_ e.to_;
          []))
      g.edges
  in
  (table, errors)

(* A route names nodes of this graph, or no node at all for "may end here".
   Several routes out of one node are the point -- unlike edges -- and a route
   repeated is harmless, so neither is refused. *)
let check_routes (g : Definition.t) known =
  List.concat_map
    (fun (r : Definition.route) ->
      let ends = r.from_node :: Option.to_list r.to_node in
      List.filter_map
        (fun v ->
          if Hashtbl.mem known v then None
          else Some (Unknown_route_endpoint { from_ = r.from_node; to_ = r.to_node; missing = v }))
        ends)
    g.routes

(* What the engine holds a node to: [None] when it declares no route (free, as
   before routes existed), otherwise the nodes it may name and whether it may
   end the traversal. *)
let declared_routes (g : Definition.t) name =
  match Definition.routes_from g name with
  | [] -> (None, false)
  | rs ->
      ( Some (List.sort_uniq String.compare (List.filter_map (fun (r : Definition.route) -> r.to_node) rs)),
        List.exists (fun (r : Definition.route) -> r.to_node = None) rs )

let check_start (g : Definition.t) =
  match Definition.start_nodes g with
  | [ n ] -> (Some n.name, [])
  | [] -> (None, [ No_start_node ])
  | several -> (None, [ Several_start_nodes (List.map (fun (n : Definition.node) -> n.name) several) ])

let check_failure_policy known (n : Definition.node) =
  match (n.on_failure, n.failure_target) with
  | `Divert, None -> [ Divert_without_target n.name ]
  | `Divert, Some target when not (Hashtbl.mem known target) ->
      [ Unknown_failure_target { node = n.name; target } ]
  | _ -> []

(* The digest of a graph (SPEC-flow-realisation F0.5, CC-R09): MD5 of the
   atdgen writing, every configuration with its keys sorted recursively. The
   writing fixes the order of the graph's own fields; a configuration is an
   abstract JSON whose key order depends on where it was stored (jsonb sorts,
   a file does not), and two storages of the same graph must agree. *)
let rec canonical (j : Yojson.Safe.t) : Yojson.Safe.t =
  match j with
  | `Assoc fields ->
      `Assoc (List.sort (fun (a, _) (b, _) -> String.compare a b) (List.map (fun (k, v) -> (k, canonical v)) fields))
  | `List l -> `List (List.map canonical l)
  | other -> other

let digest_of (g : Definition.t) =
  let g = { g with nodes = List.map (fun (n : Definition.node) -> { n with config = canonical n.config }) g.nodes } in
  Digest.to_hex (Digest.string (Definition_j.string_of_graph g))

(* What a retry and a timeout must look like (SPEC-flow-realisation F1.3). *)
let check_retry_settings who (r : Definition.retry option) timeout =
  let bad field message = Invalid_policy { node = who; field; message } in
  (match r with
  | None -> []
  | Some r ->
      (if r.max_attempts < 1 then [ bad "retry.max_attempts" (Printf.sprintf "is %d, and must be at least 1" r.max_attempts) ] else [])
      @ (if r.initial_ms < 0 then [ bad "retry.initial_ms" (Printf.sprintf "is %d, and must not be negative" r.initial_ms) ] else [])
      @ (if r.backoff < 1.0 then [ bad "retry.backoff" (Printf.sprintf "is %g, and must be at least 1" r.backoff) ] else [])
      @ if r.max_ms < r.initial_ms then
          [ bad "retry.max_ms" (Printf.sprintf "is %d, below initial_ms (%d)" r.max_ms r.initial_ms) ]
        else [])
  @ match timeout with Some t when t <= 0 -> [ bad "timeout_ms" (Printf.sprintf "is %d, and must be positive" t) ] | _ -> []

let check_policies (g : Definition.t) =
  let defaults =
    match g.defaults with None -> [] | Some d -> check_retry_settings "defaults" d.retry d.timeout_ms
  in
  defaults
  @ List.concat_map
      (fun (n : Definition.node) ->
        check_retry_settings n.name n.retry n.timeout_ms
        @
        let p = Policy.effective g n in
        if p.attempts > 1 && n.on_resume <> `Rerun then [ Retry_without_rerun n.name ] else [])
      g.nodes

let of_graph ?(registry = Registry.default) ?(bound_of = fun _ -> None) (g : Definition.t) =
  let known, duplicate_errors = index_nodes g in
  let edges, edge_errors = index_edges g known in
  let start, start_errors = check_start g in
  let budget_errors =
    if g.node_budget <= 0 then [ Non_positive_node_budget g.node_budget ] else []
  in
  let policy_errors = List.concat_map (check_failure_policy known) g.nodes in
  let route_errors = check_routes g known in
  (* Resolving the handler and reading the configuration happen here, once, and
     never again: that is the whole point of § "the validation happens when the
     graph is loaded, not during a traversal". *)
  let prepared = Hashtbl.create 16 in
  let handler_errors =
    List.filter_map
      (fun (n : Definition.node) ->
        match Registry.prepare ~registry n.handler n.config with
        | Ok run ->
            let routes, may_end = declared_routes g n.name in
            Hashtbl.replace prepared n.name
              {
                cost = n.max_cost;
                definition = n;
                run;
                edge = Hashtbl.find_opt edges n.name;
                routes;
                may_end;
                policy = Policy.effective g n;
                max_visits = n.max_visits;
              };
            None
        | Error message ->
            if Registry.mem ~registry n.handler then
              Some (Bad_config { node = n.name; handler = n.handler; message })
            else Some (Unknown_handler { node = n.name; handler = n.handler }))
      g.nodes
  in
  (* A composite node: its cost is the bound of the graphs it plays, never the
     figure written next to it (EXG-FON-206). *)
  let reference_errors, bound_warnings =
    List.fold_left
      (fun (errors, warnings) (n : Definition.node) ->
        match (Hashtbl.find_opt prepared n.name, Registry.bounded ~registry n.handler n.config) with
        | Some node, Some (Ok b) -> (
            let unknown = List.filter (fun r -> bound_of r = None) b.references in
            match unknown with
            | _ :: _ -> (errors @ List.map (fun graph -> Unknown_graph_reference { node = n.name; graph }) unknown, warnings)
            | [] ->
                let bound = b.bound ~bound_of:(fun r -> Option.value (bound_of r) ~default:0) in
                Hashtbl.replace prepared n.name { node with cost = bound };
                let w = if n.max_cost < bound then [ Max_cost_below_bound { node = n.name; declared = n.max_cost; bound } ] else [] in
                (errors, warnings @ w))
        | _ -> (errors, warnings))
      ([], []) g.nodes
  in
  let handler_errors = handler_errors @ reference_errors in
  let visit_errors =
    List.filter_map
      (fun (n : Definition.node) ->
        match n.max_visits with Some v when v < 1 -> Some (Invalid_max_visits { node = n.name; value = v }) | _ -> None)
      g.nodes
  in
  let structural =
    duplicate_errors @ edge_errors @ route_errors @ start_errors @ budget_errors @ policy_errors
    @ check_policies g @ visit_errors
  in
  match (structural, start) with
  | [], Some start ->
      (* The graph holds together; only now do cycles and reachability mean
         anything. *)
      let dag = Dag.of_definition g in
      let cycle_errors = List.map (fun c -> Cycle c) (Dag.cycles dag) in
      let errors = cycle_errors @ handler_errors in
      if errors <> [] then Error errors
      else
        (* "Nothing points at it" rather than "the start cannot reach it": on a
           graph whose entry node routes -- the ordinary shape -- the start
           reaches nothing through declared edges, and a reachability warning
           would name every node in the graph and mean nothing. A node with no
           incoming edge is the real symptom, and in a DAG every piece that
           hangs loose has at least one. *)
        let points_at name =
          List.exists (fun (e : Definition.edge) -> String.equal e.to_ name) g.edges
          || List.exists
               (fun (n : Definition.node) ->
                 n.on_failure = `Divert && n.failure_target = Some name)
               g.nodes
          || List.exists (fun (r : Definition.route) -> r.to_node = Some name) g.routes
        in
        let warnings =
          List.filter_map
            (fun (n : Definition.node) ->
              if String.equal n.name start || points_at n.name then None
              else Some (Unreachable_node n.name))
            g.nodes
          @ List.filter_map
              (fun (n : Definition.node) ->
                match (n.terminal, Hashtbl.find_opt edges n.name) with
                | true, Some _ -> Some (Terminal_with_edge n.name)
                (* A node whose routes are declared has a way out written down. *)
                | false, None when Definition.routes_from g n.name = [] -> Some (No_way_out n.name)
                | _ -> None)
              g.nodes
          @ List.filter_map
              (fun (n : Definition.node) ->
                if n.terminal && Definition.routes_from g n.name <> [] then
                  Some (Terminal_with_route n.name)
                else None)
              g.nodes
        in
        (* A declared loop is bounded by the node budget alone unless every node
           of it says how often it may be visited. *)
        let loop_warnings =
          List.filter_map
            (fun component ->
              let unlimited =
                List.filter
                  (fun name -> match Definition.node g name with Some n -> n.max_visits = None | None -> false)
                  component
              in
              if unlimited = [] then None else Some (Loop_without_limit component))
            (Dag.loops dag)
        in
        Ok ({ graph = g; start; nodes = prepared; dag; digest = digest_of g }, warnings @ loop_warnings @ bound_warnings)
  | _ -> Error (structural @ handler_errors)

let graph t = t.graph
let start t = t.start
let find t name = Hashtbl.find_opt t.nodes name
let node_names t = Definition.node_names t.graph
let successors t name = Dag.successors t.dag name
let digest t = t.digest
let loops t = Dag.loops t.dag
let components t = Dag.components t.dag
