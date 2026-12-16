(* generate.exe <corpus dir>: writes the corpus of the witnesses
   (SPEC-flow-realisation §8.1), once. The files are versioned; this program is
   kept so that the corpus can be read for what it is and regenerated with the
   same seed.

   - hand-*: the graphs of the two example programs, one graph per refusal and
     per warning of Loaded at commit c64eb51, one per case of the declared
     routes table (SPEC-workflow §2.2 bis);
   - rand-*: 500 acyclic graphs drawn from a fixed seed, 1 to 20 nodes, node
     budget 1 to 30, mixing edges, routes, fallback branches, continue,
     terminal and open nodes, with scripts that route, post prices, suspend,
     fail, raise and break reserved fields. *)

let seed = 20261216

let script node items = `Assoc [ ("node", `String node); ("script", `List items) ]
let ret fields = `Assoc [ ("return", `Assoc fields) ]

let node ?(handler = "scripted") ?(items = [ ret [] ]) ?(max_cost = 0) ?on_failure ?failure_target
    ?on_resume ?(start = false) ?(terminal = false) name =
  `Assoc
    ([ ("name", `String name); ("handler", `String handler); ("config", script name items) ]
    @ (if max_cost <> 0 then [ ("max_cost", `Int max_cost) ] else [])
    @ (match on_failure with Some p -> [ ("on_failure", `String p) ] | None -> [])
    @ (match failure_target with Some t -> [ ("failure_target", `String t) ] | None -> [])
    @ (match on_resume with Some p -> [ ("on_resume", `String p) ] | None -> [])
    @ (if start then [ ("start", `Bool true) ] else [])
    @ if terminal then [ ("terminal", `Bool true) ] else [])

let graph ?(name = "g") ?(budget = 20) ?(edges = []) ?(routes = []) nodes =
  `Assoc
    [
      ("name", `String name);
      ("node_budget", `Int budget);
      ("nodes", `List nodes);
      ("edges", `List (List.map (fun (f, t) -> `Assoc [ ("from", `String f); ("to", `String t) ]) edges));
      ( "routes",
        `List
          (List.map
             (fun (f, t) ->
               `Assoc ([ ("from", `String f) ] @ match t with Some t -> [ ("to", `String t) ] | None -> []))
             routes) );
    ]

let case ?(cut_at = 3) ?(price = 30) id g =
  (id, `Assoc [ ("graph", g); ("cut_at", `Int cut_at); ("price", `Int price); ("context", `Assoc [ ("case", `String id) ]) ])

let hand =
  [
    (* the example programs, with scripted handlers under their names *)
    case "hand-example-demo" ~price:30
      (graph ~name:"one_turn" ~budget:20
         ~edges:[ ("study", "polish"); ("note", "polish"); ("polish", "done") ]
         ~routes:[ ("triage", Some "study"); ("triage", Some "note") ]
         [
           node ~handler:"triage" ~start:true ~max_cost:1
             ~items:[ ret [ ("next", `String "study"); ("price", `Int 30); ("asked_characters", `Int 52) ] ]
             "triage";
           node ~handler:"work" ~max_cost:25 ~items:[ ret [ ("wrote", `String "the long answer") ] ] "study";
           node ~handler:"work" ~max_cost:8 ~items:[ ret [ ("wrote", `String "the short answer") ] ] "note";
           node ~handler:"work" ~max_cost:4 ~on_failure:"continue"
             ~items:[ `Assoc [ ("error", `String "the polish failed") ] ]
             "polish";
           node ~handler:"work" ~terminal:true ~items:[ ret [ ("read", `String "study") ] ] "done";
         ]);
    case "hand-example-cut" ~cut_at:4 ~price:40
      (graph ~name:"one_turn" ~budget:20
         ~edges:[ ("triage", "study"); ("study", "done") ]
         [
           node ~handler:"work" ~start:true ~max_cost:1 ~items:[ ret [ ("price", `Int 40) ] ] "triage";
           node ~handler:"work" ~max_cost:25 ~on_resume:"rerun" ~items:[ ret [ ("wrote", `String "x") ] ] "study";
           node ~handler:"work" ~terminal:true "done";
         ]);
    (* the twelve refusals *)
    case "hand-error-no-start" (graph [ node ~terminal:true "a" ]);
    case "hand-error-two-starts" (graph ~edges:[ ("a", "b") ] [ node ~start:true "a"; node ~start:true ~terminal:true "b" ]);
    case "hand-error-duplicate" (graph [ node ~start:true ~terminal:true "a"; node ~terminal:true "a" ]);
    case "hand-error-unknown-handler" (graph [ node ~handler:"nowhere" ~start:true ~terminal:true "a" ]);
    case "hand-error-bad-config"
      (graph
         [ `Assoc [ ("name", `String "a"); ("handler", `String "scripted"); ("start", `Bool true); ("terminal", `Bool true) ] ]);
    case "hand-error-unknown-edge-endpoint" (graph ~edges:[ ("a", "ghost") ] [ node ~start:true "a" ]);
    case "hand-error-several-edges"
      (graph ~edges:[ ("a", "b"); ("a", "c") ] [ node ~start:true "a"; node ~terminal:true "b"; node ~terminal:true "c" ]);
    case "hand-error-unknown-route-endpoint" (graph ~routes:[ ("a", Some "ghost") ] [ node ~start:true "a" ]);
    case "hand-error-unknown-failure-target"
      (graph [ node ~start:true ~terminal:true ~on_failure:"divert" ~failure_target:"ghost" "a" ]);
    case "hand-error-divert-without-target" (graph [ node ~start:true ~terminal:true ~on_failure:"divert" "a" ]);
    case "hand-error-budget" (graph ~budget:0 [ node ~start:true ~terminal:true "a" ]);
    case "hand-error-cycle"
      (graph ~edges:[ ("a", "b"); ("b", "c"); ("c", "b") ]
         [ node ~start:true "a"; node "b"; node "c"; node ~terminal:true "out" ]);
    case "hand-error-route-cycle"
      (graph ~edges:[ ("a", "b") ] ~routes:[ ("b", Some "a") ] [ node ~start:true "a"; node ~terminal:true "b" ]);
    (* the four warnings *)
    case "hand-warning-unreachable"
      (graph [ node ~start:true ~terminal:true "a"; node ~terminal:true "orphan" ]);
    case "hand-warning-terminal-with-edge"
      (graph ~edges:[ ("a", "b") ] [ node ~start:true ~terminal:true "a"; node ~terminal:true "b" ]);
    case "hand-warning-terminal-with-route"
      (graph ~routes:[ ("a", Some "b") ] [ node ~start:true ~terminal:true "a"; node ~terminal:true "b" ]);
    case "hand-warning-no-way-out" (graph [ node ~start:true "a" ]);
    (* the declared routes table, SPEC-workflow §2.2 bis *)
    case "hand-route-none-free"
      (graph [ node ~start:true ~items:[ ret [ ("next", `String "b") ] ] "a"; node ~terminal:true "b" ]);
    case "hand-route-declared-taken"
      (graph ~routes:[ ("a", Some "b"); ("a", Some "c") ]
         [ node ~start:true ~items:[ ret [ ("next", `String "b") ] ] "a"; node ~terminal:true "b"; node ~terminal:true "c" ]);
    case "hand-route-undeclared"
      (graph ~routes:[ ("a", Some "b"); ("a", Some "c") ]
         [ node ~start:true ~items:[ ret [ ("next", `String "d") ] ] "a"; node ~terminal:true "b"; node ~terminal:true "c"; node ~terminal:true "d" ]);
    case "hand-route-end-undeclared"
      (graph ~routes:[ ("a", Some "b"); ("a", Some "c") ]
         [ node ~start:true ~items:[ ret [ ("next", `Null) ] ] "a"; node ~terminal:true "b"; node ~terminal:true "c" ]);
    case "hand-route-end-declared"
      (graph ~routes:[ ("a", Some "b"); ("a", None) ]
         [ node ~start:true ~items:[ ret [ ("next", `Null) ] ] "a"; node ~terminal:true "b" ]);
    case "hand-route-edge-followed"
      (graph ~edges:[ ("a", "c") ] ~routes:[ ("a", Some "b") ]
         [ node ~start:true "a"; node ~terminal:true "b"; node ~terminal:true "c" ]);
  ]

(* ---- the random part ---- *)

let rand_graph rs i =
  let pick l = List.nth l (Random.State.int rs (List.length l)) in
  let chance p = Random.State.float rs 1.0 < p in
  let n = 1 + Random.State.int rs 20 in
  let budget = 1 + Random.State.int rs 30 in
  let name k = Printf.sprintf "n%d" k in
  let later k = List.init (n - k - 1) (fun j -> name (k + j + 1)) in
  let edges = ref [] and routes = ref [] in
  let nodes =
    List.init n (fun k ->
        let later = later k in
        let terminal = later = [] || chance 0.15 in
        if (not terminal) && chance 0.7 then edges := (name k, pick later) :: !edges;
        let declared =
          if (not terminal) && later <> [] && chance 0.25 then (
            let targets = List.sort_uniq compare (List.init (1 + Random.State.int rs 3) (fun _ -> pick later)) in
            List.iter (fun t -> routes := (name k, Some t) :: !routes) targets;
            if chance 0.3 then routes := (name k, None) :: !routes;
            targets)
          else []
        in
        let on_failure, failure_target =
          let r = Random.State.float rs 1.0 in
          if r < 0.6 then (None, None)
          else if r < 0.8 then (Some "continue", None)
          else if later <> [] then (Some "divert", Some (pick later))
          else (None, None)
        in
        let on_resume = if chance 0.4 then Some "rerun" else None in
        let item () =
          let r = Random.State.float rs 1.0 in
          if r < 0.08 then `Assoc [ ("error", `String (Printf.sprintf "%s failed" (name k))) ]
          else if r < 0.12 then `Assoc [ ("raise", `String (Printf.sprintf "%s raised" (name k))) ]
          else
            let fields = ref [ ("v", `Int k) ] in
            if chance 0.35 then (
              let next =
                let r = Random.State.float rs 1.0 in
                if declared <> [] && r < 0.5 then `String (pick declared)
                else if later <> [] && r < 0.75 then `String (pick later)
                else if r < 0.82 then `String (name (Random.State.int rs (k + 1)))
                else if r < 0.88 then `String "ghost"
                else if r < 0.92 then `Int 3
                else `Null
              in
              fields := ("next", next) :: !fields);
            if chance 0.25 then fields := ("price", if chance 0.05 then `String "x" else `Int (Random.State.int rs 60)) :: !fields;
            if chance 0.08 then fields := ("suspend", if chance 0.1 then `Int 1 else `String "pause") :: !fields;
            if chance 0.04 then fields := ("failure", if chance 0.2 then `Int 2 else `String "reported") :: !fields;
            `Assoc [ ("return", `Assoc (List.rev !fields)) ]
        in
        let items = List.init (1 + Random.State.int rs 3) (fun _ -> item ()) in
        node ~items ~max_cost:(Random.State.int rs 21) ?on_failure ?failure_target ?on_resume ~start:(k = 0)
          ~terminal (name k))
  in
  case
    (Printf.sprintf "rand-%03d" i)
    ~cut_at:(1 + Random.State.int rs ((2 * n) + 2))
    ~price:(Random.State.int rs 101)
    (graph ~name:(Printf.sprintf "rand%d" i) ~budget ~edges:(List.rev !edges) ~routes:(List.rev !routes) nodes)

let () =
  match Sys.argv with
  | [| _; dir |] ->
      let rs = Random.State.make [| seed |] in
      let cases = hand @ List.init 500 (rand_graph rs) in
      List.iter
        (fun (id, json) ->
          let oc = open_out_bin (Filename.concat dir (id ^ ".json")) in
          output_string oc (Yojson.Safe.pretty_to_string json);
          output_char oc '\n';
          close_out oc)
        cases;
      Printf.printf "%d case(s) written into %s (seed %d)\n" (List.length cases) dir seed
  | _ ->
      prerr_endline "usage: generate.exe <corpus dir>";
      exit 2
