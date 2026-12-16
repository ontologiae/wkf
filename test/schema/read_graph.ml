(* read_graph.exe: reads graphs as wkf_graph_json gives them, one per line on
   stdin, with this lot's reader; prints each node's effective policy as
   name=attempts/initial_ms/backoff/max_ms/jitter/timeout_ms, and exits 1 at
   the first graph refused. *)

let () =
  try
    while true do
      let line = input_line stdin in
      if String.trim line <> "" then
        match Wkf.Graph.of_json_string line with
        | Error e ->
            Printf.eprintf "graph refused by the reader: %s\n%s\n" e line;
            exit 1
        | Ok g ->
            let policy (n : Wkf.Graph.node) =
              let p = Wkf.Policy.effective g n in
              let r f = match p.retry with Some r -> f r | None -> "-" in
              Printf.sprintf "%s=%d/%s/%s/%s/%s/%s" n.name p.attempts
                (r (fun r -> string_of_int r.initial_ms))
                (r (fun r -> Printf.sprintf "%g" r.backoff))
                (r (fun r -> string_of_int r.max_ms))
                (r (fun r -> string_of_bool r.jitter))
                (match p.timeout_ms with Some t -> string_of_int t | None -> "-")
            in
            Printf.printf "%s: %s\n" g.name (String.concat " " (List.map policy g.nodes))
    done
  with End_of_file -> ()
