type info = { graph : string; node : string; visit : int; visited : int; budget : int; attempt : int }

(* What the walk sets around one execution of a handler. [closed] turns true
   once the handler's promise has resolved: an emission after that would
   arrive after the node's Node_finished. *)
type frame = { info : info; sink : Yojson.Safe.t -> unit; mutable closed : bool }

let key : frame Lwt.key = Lwt.new_key ()

let info () = match Lwt.get key with Some f -> Some f.info | None -> None

let emit payload =
  match Lwt.get key with
  | None ->
      invalid_arg
        "Wkf.Run.emit: no traversal is in progress here; emit is meant to be called by a handler, while \
         its node runs"
  | Some f when f.closed ->
      invalid_arg
        (Printf.sprintf
           "Wkf.Run.emit: node %S has already returned its output; an emission now would arrive after \
            the node was reported finished"
           f.info.node)
  | Some f -> f.sink payload

let within info ~sink f =
  let frame = { info; sink; closed = false } in
  let p = Lwt.with_value key (Some frame) f in
  Lwt.on_termination p (fun () -> frame.closed <- true);
  p
