(* The observable behaviour of a scenario, written as text (SPEC-flow-realisation
   §4 and §8.1): the serialization of the graph, the result of loading it, its
   cost figures and drawings, and for each traversal the events, the states
   handed to the checkpoint, the outcome and the trail.

   Captured once at commit c64eb51 (the witnesses) and recomputed at every lot
   (the observations); [compare] tells them apart, ignoring only the
   differences SPEC-flow-realisation §6.2 admits.

   Like scripted.ml, this file must compile at commit c64eb51: it uses no
   function that did not exist there with the same signature. *)

type case = { id : string; graph_json : string; cut_at : int; price : int; context : Yojson.Safe.t }

let case_of_json id json =
  let open Yojson.Safe.Util in
  {
    id;
    graph_json = Yojson.Safe.to_string (member "graph" json);
    cut_at = to_int (member "cut_at" json);
    price = to_int (member "price" json);
    context = member "context" json;
  }

let case_of_file path =
  let id = Filename.remove_extension (Filename.basename path) in
  case_of_json id (Yojson.Safe.from_file path)

let level = function `Info -> "info" | `Warning -> "warning" | `Error -> "error"

(* ---- what the definition alone says, identical at both commits ---- *)

let open_shaped (g : Wkf.Graph.t) name =
  match Wkf.Graph.node g name with
  | None -> false
  | Some n ->
      (not n.terminal) && Wkf.Graph.successor g name = None && Wkf.Graph.routes_from g name = []

let declared_successors (g : Wkf.Graph.t) name =
  match Wkf.Graph.node g name with
  | None -> []
  | Some n ->
      Option.to_list (Wkf.Graph.successor g name)
      @ (match (n.on_failure, n.failure_target) with `Divert, Some t -> [ t ] | _ -> [])
      @ List.filter_map (fun (r : Wkf.Graph.route) -> r.to_node) (Wkf.Graph.routes_from g name)

let reaches_open g name =
  let seen = Hashtbl.create 16 in
  let rec go n =
    if Hashtbl.mem seen n then false
    else (
      Hashtbl.replace seen n ();
      open_shaped g n || List.exists go (declared_successors g n))
  in
  go name

(* How a cost figure of the witness constrains the observation of a later lot
   (EXG-COMP-006): [exact] when nothing open is reachable and the longest path
   fits in the node budget, [lower] when something open is reachable but the
   longest declared path fits (the new bound is at least the old one), [free]
   otherwise (the old figure ignored the budget, the new one does not). *)
let cost_class g ~budget ~steps name =
  match steps with
  | Some s when s <= budget -> if reaches_open g name then "lower" else "exact"
  | _ -> "free"

(* ---- the observation ---- *)

let observe (c : case) =
  let b = Buffer.create 8192 in
  let line fmt =
    Printf.ksprintf
      (fun s ->
        Buffer.add_string b s;
        Buffer.add_char b '\n')
      fmt
  in
  let section name = line "== %s" name in
  section "serialization";
  (match Wkf.Graph.of_json_string c.graph_json with
  | Error e -> line "refused: %s" e
  | Ok g -> (
      line "%s" (Wkf.Graph.to_json_string g);
      section "load";
      match Wkf.Loaded.of_graph ~registry:Scripted.registry g with
      | Error errors -> List.iter (fun e -> line "error: %s" (Wkf.Loaded.string_of_error e)) errors
      | Ok (loaded, warnings) ->
          List.iter (fun w -> line "warning: %s" (Wkf.Loaded.string_of_warning w)) warnings;
          section "cost";
          let budget = g.node_budget and start = Wkf.Loaded.start loaded in
          let steps n = Wkf.Cost.steps_from loaded n in
          let start_class = cost_class g ~budget ~steps:(steps start) start in
          line "open_nodes: %s" (String.concat "," (Wkf.Cost.open_nodes loaded));
          line "from_start: %d [%s]" (Wkf.Cost.from_start loaded) start_class;
          List.iter
            (fun (n, v) -> line "of_node %s: %d [%s]" n v (cost_class g ~budget ~steps:(steps n) n))
            (Wkf.Cost.table loaded);
          List.iter
            (fun n ->
              let s = steps n in
              line "steps_from %s: %s [%s]" n
                (match s with None -> "none" | Some s -> string_of_int s)
                (cost_class g ~budget ~steps:s n))
            (Wkf.Loaded.node_names loaded);
          line "verdict: %s [%s]"
            (Wkf.Cost.string_of_verdict (Wkf.Cost.check_price loaded ~price:c.price))
            start_class;
          (* a drawing does not end with a line break, and the next section
             header must start a line *)
          let text s = Buffer.add_string b s; if s <> "" && s.[String.length s - 1] <> '\n' then Buffer.add_char b '\n' in
          section "dot";
          text (Wkf.Dot.of_loaded loaded);
          section "dot annotated";
          text
            (Wkf.Dot.of_loaded
               ~annotate:(fun n -> [ n.handler ^ " here"; "a \"quoted\" line" ])
               ~name:(c.id ^ " drawn") loaded);
          let scenario name cut =
            section ("scenario " ^ name);
            let writes = ref 0 and last = ref None and cut_done = ref false in
            let checkpoint (st : Wkf.State.t) =
              incr writes;
              match cut with
              | Some k when (not !cut_done) && !writes = k ->
                  cut_done := true;
                  line "state(refused): %s" (Wkf.State.to_json_string st);
                  Lwt.return (Error "the service was cut")
              | _ ->
                  line "state: %s" (Wkf.State.to_json_string st);
                  last := Some st;
                  Lwt.return (Ok ())
            in
            let on_event e = line "event: %s %s" (level (Wkf.Event.level e)) (Wkf.Event.to_string e) in
            let report o =
              line "outcome: %s" (Wkf.Engine.string_of_outcome o);
              line "trail: %s" (Yojson.Safe.to_string (Wkf.Trail.to_json (Wkf.Engine.trail o)))
            in
            report (Lwt_main.run (Wkf.Engine.run ~on_event ~checkpoint loaded ~context:c.context));
            (* What a host would do next: resume from the last state written down
               while it is still resumable -- after a cut, and after a
               suspension. *)
            let rec again n =
              match !last with
              | Some st when n < 6 && Wkf.State.is_resumable st -> (
                  line "resume %d from %s" n (Wkf.State.string_of_status st.status);
                  last := None;
                  match Lwt_main.run (Wkf.Engine.resume ~on_event ~checkpoint loaded st) with
                  | Error m -> line "resume refused: %s" (Wkf.State.string_of_mismatch m)
                  | Ok o ->
                      report o;
                      again (n + 1))
              | _ -> ()
            in
            again 1
          in
          scenario "full" None;
          scenario (Printf.sprintf "cut %d" c.cut_at) (Some c.cut_at)));
  Buffer.contents b

(* ---- comparing a witness with an observation ---- *)

let sections text =
  let lines = String.split_on_char '\n' text in
  let rec go acc current name = function
    | [] -> List.rev (match name with None -> acc | Some n -> (n, List.rev current) :: acc)
    | l :: rest when String.length l > 3 && String.sub l 0 3 = "== " ->
        let acc = match name with None -> acc | Some n -> (n, List.rev current) :: acc in
        go acc [] (Some (String.sub l 3 (String.length l - 3))) rest
    | l :: rest -> go acc (l :: current) name rest
  in
  go [] [] None lines

let component l = match String.index_opt l ':' with Some i -> String.sub l 0 i | None -> l

(* The one admitted difference in a state: [graph_digest] (lot F0). *)
let without_digest l =
  let strip prefix =
    let n = String.length prefix in
    if String.length l > n && String.sub l 0 n = prefix then
      match Yojson.Safe.from_string (String.sub l n (String.length l - n)) with
      | `Assoc fields ->
          Some (prefix ^ Yojson.Safe.to_string (`Assoc (List.remove_assoc "graph_digest" fields)))
      | _ -> None
      | exception _ -> None
    else None
  in
  match strip "state: " with Some s -> s | None -> ( match strip "state(refused): " with Some s -> s | None -> l)

(* "of_node a: 12 [exact]" -> ("of_node a", 12, "exact") *)
let cost_figure l =
  match String.rindex_opt l '[' with
  | None -> None
  | Some i -> (
      let cls = String.sub l (i + 1) (String.length l - i - 2) in
      let head = String.trim (String.sub l 0 i) in
      match String.rindex_opt head ':' with
      | None -> None
      | Some j -> (
          let key = String.sub head 0 j and v = String.trim (String.sub head (j + 1) (String.length head - j - 1)) in
          match int_of_string_opt v with Some v -> Some (key, v, cls) | None -> Some (key, -1, cls)))

let compare_cost ~case expected observed =
  let rec go = function
    | [], [] -> Ok ()
    | e :: es, o :: os -> (
        let fail () =
          Error (Printf.sprintf "%s, section cost, component %s: expected %S, observed %S" case (component e) e o)
        in
        let is_verdict l = String.length l >= 8 && String.sub l 0 8 = "verdict:" in
        let was_unbounded l =
          String.starts_with ~prefix:"verdict: the declared graph costs at least" l
        in
        if String.equal e o then go (es, os)
        else if is_verdict e && is_verdict o then
          (* The verdict is compared only when the start is exact; and an
             Unbounded verdict of c64eb51 becomes Within or Over at lot F2
             (§6.2, third row), its figure being compared through from_start. *)
          if Filename.check_suffix e "[exact]" && not (was_unbounded e) then fail () else go (es, os)
        else
          match (cost_figure e, cost_figure o) with
          | Some (ke, ve, "lower"), Some (ko, vo, _) when String.equal ke ko && vo >= ve -> go (es, os)
          | Some (ke, _, "free"), Some (ko, _, _) when String.equal ke ko -> go (es, os)
          | _ -> fail ())
    | e :: _, [] -> Error (Printf.sprintf "%s, section cost: the line %S is missing" case e)
    | [], o :: _ -> Error (Printf.sprintf "%s, section cost: an extra line %S" case o)
  in
  go (expected, observed)

let compare ~case ~expected ~observed =
  let es = sections expected and os = sections observed in
  let rec go = function
    | [], [] -> Ok ()
    | (en, el) :: es, (on, ol) :: os ->
        if not (String.equal en on) then
          Error (Printf.sprintf "%s: section %S expected, section %S observed" case en on)
        else if String.equal en "cost" then
          match compare_cost ~case el ol with Ok () -> go (es, os) | Error _ as e -> e
        else
          let rec lines i = function
            | [], [] -> go (es, os)
            | e :: el, o :: ol ->
                let e' = without_digest e and o' = without_digest o in
                if String.equal e' o' then lines (i + 1) (el, ol)
                else
                  Error
                    (Printf.sprintf "%s, section %S, component %s, line %d:\n  expected %s\n  observed %s"
                       case en (component e) i e' o')
            | e :: _, [] ->
                Error (Printf.sprintf "%s, section %S, component %s, line %d: missing %s" case en (component e) i e)
            | [], o :: _ ->
                Error (Printf.sprintf "%s, section %S, component %s, line %d: extra %s" case en (component o) i o)
          in
          lines 1 (el, ol)
    | (en, _) :: _, [] -> Error (Printf.sprintf "%s: section %S is missing" case en)
    | [], (on, _) :: _ -> Error (Printf.sprintf "%s: extra section %S" case on)
  in
  go (es, os)
