(* The one handler the witnesses drive the engine with.

   Its configuration says what to return at each visit of its node: an output,
   an [Error], or an exception. The visit is counted from the trail, never from
   a mutable counter, so that a resumed traversal replays exactly the same
   script and nothing random happens at run time.

   This file must compile against the engine at commit c64eb51 as well as
   against every later lot: it only uses what both have (SPEC-flow-realisation
   §8.1). *)

type item = Return of Yojson.Safe.t | Fail of string | Raise of string

type config = { node : string; script : item list }

let read_item = function
  | `Assoc [ ("return", v) ] -> Return v
  | `Assoc [ ("error", `String m) ] -> Fail m
  | `Assoc [ ("raise", `String m) ] -> Raise m
  | other ->
      failwith
        (Printf.sprintf "script item %s: one of return, error or raise was expected"
           (Yojson.Safe.to_string other))

let read_config = function
  | `Assoc fields -> (
      let node =
        match List.assoc_opt "node" fields with
        | Some (`String n) -> n
        | _ -> failwith "field \"node\" is required and must be a string"
      in
      match List.assoc_opt "script" fields with
      | Some (`List (_ :: _ as items)) -> { node; script = List.map read_item items }
      | _ -> failwith "field \"script\" is required and must be a non-empty list")
  | _ -> failwith "an object was expected"

let visits_so_far node (trail : Wkf.Trail.t) =
  List.length (List.filter (fun (s : Wkf.Trail.step) -> String.equal s.node node) trail)

let pick script visit =
  match List.nth_opt script visit with
  | Some item -> item
  | None -> List.nth script (List.length script - 1)

let run ~config ~context:_ ~trail =
  match pick config.script (visits_so_far config.node trail) with
  | Return v -> Lwt.return (Ok v)
  | Fail m -> Lwt.return (Error m)
  | Raise m -> failwith m

module Make (N : sig
  val name : string
end) =
struct
  let name = N.name

  type nonrec config = config

  let read_config = read_config
  let run = run
end

(* "triage" and "work" are the handler names of the example programs, whose
   graphs are part of the corpus under their own names. *)
let registry =
  let r = Wkf.Registry.create () in
  List.iter
    (fun name ->
      Wkf.Registry.register ~registry:r
        (module Make (struct
          let name = name
        end) : Wkf.Registry.HANDLER))
    [ "scripted"; "triage"; "work" ];
  r
