(* bench.exe: EXG-COMP-013 of SPEC-flow-realisation. 10 000 traversals of a
   graph of eight nodes whose handlers return at once, without a checkpoint;
   prints the median duration per node, in microseconds. Compiles at commit
   c64eb51 as well, where the reference figure is taken. *)

module Instant = struct
  let name = "instant"

  type config = unit

  let read_config _ = ()
  let run ~config:_ ~context:_ ~trail:_ = Lwt.return (Ok (`Assoc [ ("ok", `Bool true) ]))
end

let () =
  let registry = Wkf.Registry.create () in
  Wkf.Registry.register ~registry (module Instant);
  let names = List.init 8 (Printf.sprintf "n%d") in
  let json =
    `Assoc
      [
        ("name", `String "bench");
        ( "nodes",
          `List
            (List.mapi
               (fun i n ->
                 `Assoc
                   ([ ("name", `String n); ("handler", `String "instant") ]
                   @ (if i = 0 then [ ("start", `Bool true) ] else [])
                   @ if i = 7 then [ ("terminal", `Bool true) ] else []))
               names) );
        ( "edges",
          `List (List.init 7 (fun i -> `Assoc [ ("from", `String (List.nth names i)); ("to", `String (List.nth names (i + 1))) ])) );
      ]
  in
  let graph = Result.get_ok (Wkf.Graph.of_json_string (Yojson.Safe.to_string json)) in
  let loaded = fst (Result.get_ok (Wkf.Loaded.of_graph ~registry graph)) in
  (* the clock ticks in microseconds, a traversal lasts about one: samples of
     100 traversals, 100 samples *)
  let samples = 100 and per = 100 in
  let times =
    Array.init samples (fun _ ->
        let t0 = Unix.gettimeofday () in
        for _ = 1 to per do
          ignore (Lwt_main.run (Wkf.Engine.run loaded ~context:`Null))
        done;
        (Unix.gettimeofday () -. t0) /. float per)
  in
  Array.sort compare times;
  let median = times.(samples / 2) in
  Printf.printf "traversals %d (%d samples of %d), nodes 8, median per traversal %.3f us, median per node %.3f us, p90 per node %.3f us\n"
    (samples * per) samples per (median *. 1e6) (median *. 1e6 /. 8.) (times.(samples * 9 / 10) *. 1e6 /. 8.)
