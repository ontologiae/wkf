(* capture.exe <corpus dir> <output dir>: writes the observation of every case
   of the corpus, one file per case. Run once at commit c64eb51, in a git
   worktree, to produce the witnesses (SPEC-flow-realisation EXG-NREG-001). *)

let () =
  match Sys.argv with
  | [| _; corpus; out |] ->
      let files =
        Sys.readdir corpus |> Array.to_list
        |> List.filter (fun f -> Filename.check_suffix f ".json")
        |> List.sort String.compare
      in
      List.iter
        (fun f ->
          let case = Temoins.Observe.case_of_file (Filename.concat corpus f) in
          let oc = open_out_bin (Filename.concat out (case.id ^ ".txt")) in
          output_string oc (Temoins.Observe.observe case);
          close_out oc)
        files;
      Printf.printf "%d case(s) captured into %s\n" (List.length files) out
  | _ ->
      prerr_endline "usage: capture.exe <corpus dir> <output dir>";
      exit 2
