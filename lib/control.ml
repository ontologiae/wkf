type t = { mutable drain : string option; mutable listeners : (int * (string -> unit)) list; mutable next_id : int }

let create () = { drain = None; listeners = []; next_id = 0 }

let request_drain t reason =
  match t.drain with
  | Some _ -> ()
  | None ->
      t.drain <- Some reason;
      List.iter (fun (_, f) -> f reason) t.listeners

let requested t = t.drain

let listen t f =
  let id = t.next_id in
  t.next_id <- id + 1;
  t.listeners <- (id, f) :: t.listeners;
  (* already requested before the traversal started: say it now *)
  (match t.drain with Some reason -> f reason | None -> ());
  fun () -> t.listeners <- List.filter (fun (i, _) -> i <> id) t.listeners
