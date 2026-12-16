(* read_state.exe: reads states, one JSON per line on stdin, with the reader of
   this lot and with the reader of commit c64eb51; exits 1 at the first state
   either refuses, naming it (SPEC-flow-realisation EXG-COMP-007 and 009). *)

let () =
  let n = ref 0 in
  (try
     while true do
       let line = input_line stdin in
       if String.trim line <> "" then (
         incr n;
         (match Wkf.State.of_json_string line with
         | Ok _ -> ()
         | Error e ->
             Printf.eprintf "state %d refused by the reader of this lot: %s\n%s\n" !n e line;
             exit 1);
         match Old_reader.State_c64eb51_j.state_of_string line with
         | _ -> ()
         | exception e ->
             Printf.eprintf "state %d refused by the reader of c64eb51: %s\n%s\n" !n (Printexc.to_string e) line;
             exit 1)
     done
   with End_of_file -> ());
  Printf.printf "%d state(s) read by both readers\n" !n
