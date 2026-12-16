type status = State_t.status

type t = State_t.state = {
  graph : string;
  status : status;
  node : string option;
  trail : Trail.t;
  price : int option;
  visited : int;
  context : Yojson.Safe.t;
  reason : string option;
  graph_digest : string option;
  pending : Yojson.Safe.t option;
}

let of_json_string s =
  match State_j.state_of_string s with
  | state -> Ok state
  | exception Atdgen_runtime.Oj_run.Error msg -> Error msg
  | exception Yojson.Json_error msg -> Error msg
  | exception Failure msg -> Error msg

let to_json_string ?(pretty = false) t =
  let s = State_j.string_of_state t in
  if pretty then Yojson.Safe.prettify s else s

let string_of_status = function
  | `Running -> "running"
  | `Ready -> "ready"
  | `Completed -> "completed"
  | `Interrupted -> "interrupted"
  | `Suspended -> "suspended"

let is_resumable t = match t.status with `Running | `Ready | `Suspended -> true | _ -> false

type mismatch =
  | Other_graph of { state : string; graph : string }
  | Unknown_node of string
  | Nothing_to_resume of status
  | No_node
  | Graph_changed of { node : string; expected : string; found : string }

let string_of_mismatch = function
  | Other_graph { state; graph } ->
      Printf.sprintf "this state belongs to graph %S and was handed to graph %S" state graph
  | Unknown_node n ->
      Printf.sprintf "the state stopped at node %S, which this graph does not have -- the graph \
                      has changed under the traversal"
        n
  | Nothing_to_resume s ->
      Printf.sprintf "this traversal is already %s; picking it up again would run its nodes a \
                      second time"
        (string_of_status s)
  | No_node -> "this state names no node, so there is nowhere to resume from"
  | Graph_changed { node; expected; found } ->
      Printf.sprintf
        "the graph has changed since this state was written (digest %s then, %s now): resuming at node \
         %S would walk the new graph with a trail made under the old one; pass ~accept_changed:true to \
         do it anyway"
        found expected node

let check ?(accept_changed = false) loaded t =
  let graph = (Loaded.graph loaded).name in
  if not (String.equal t.graph graph) then Error (Other_graph { state = t.graph; graph })
  else if not (is_resumable t) then Error (Nothing_to_resume t.status)
  else
    match t.node with
    | None -> Error No_node
    | Some n -> (
        if Option.is_none (Loaded.find loaded n) then Error (Unknown_node n)
        else
          match t.graph_digest with
          | Some found when (not accept_changed) && not (String.equal found (Loaded.digest loaded)) ->
              Error (Graph_changed { node = n; expected = Loaded.digest loaded; found })
          | _ -> Ok n)

(* ---- rewinding and patching ---- *)

let price_of_trail (trail : Trail.t) =
  List.fold_left
    (fun current (s : Trail.step) ->
      match s.failure with
      | Some _ -> current
      | None -> (
          match Rules.price_field s.output with
          | Ok asked -> fst (Rules.price ~current asked)
          | Error _ -> current))
    None trail

let rewind t ~step =
  let n = List.length t.trail in
  if step < 0 || step >= n then
    invalid_arg
      (Printf.sprintf "Wkf.State.rewind: step %d of a trail of %d step(s) of graph %S; steps count from 0"
         step n t.graph)
  else
    let kept = List.filteri (fun i _ -> i < step) t.trail in
    let at = (List.nth t.trail step).node in
    {
      t with
      status = `Ready;
      node = Some at;
      trail = kept;
      price = price_of_trail kept;
      visited = List.length kept;
      reason = None;
      pending = None;
    }

let patch loaded t ~as_node ~output =
  match Loaded.find loaded as_node with
  | None ->
      Error (Printf.sprintf "Wkf.State.patch: the graph %S has no node named %S" (Loaded.graph loaded).name as_node)
  | Some node -> (
      match Rules.read output with
      | Error reason -> Error reason
      | Ok { failure = Some message; _ } ->
          Error
            (Printf.sprintf "Wkf.State.patch: the output for node %S reports a failure (%s); a patch adds a \
                             step that succeeded"
               as_node message)
      | Ok { await = Some reason; _ } ->
          Error
            (Printf.sprintf "Wkf.State.patch: the output for node %S asks to wait (%s); a patch adds a step \
                             that returned"
               as_node reason)
      | Ok reading -> (
          let step = { Trail.node = as_node; handler = node.definition.handler; output; failure = None; attempts = 1 } in
          let trail = t.trail @ [ step ] in
          let price = fst (Rules.price ~current:t.price reading.price) in
          let base =
            {
              t with
              trail;
              price;
              visited = t.visited + 1;
              reason = None;
              pending = None;
              graph_digest = Some (Loaded.digest loaded);
            }
          in
          match Rules.route node (Ok reading.next) with
          | Refused reason -> Error reason
          | End | Ignored_next _ -> Ok { base with status = `Completed; node = Some as_node }
          | Go next -> (
              match reading.suspend with
              | Some reason -> Ok { base with status = `Suspended; node = Some next; reason = Some reason }
              | None -> Ok { base with status = `Ready; node = Some next })))
