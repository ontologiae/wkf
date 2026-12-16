type runner = context:Yojson.Safe.t -> trail:Trail.t -> (Yojson.Safe.t, string) result Lwt.t

module type HANDLER = sig
  val name : string

  type config

  val read_config : Yojson.Safe.t -> config

  val run :
    config:config ->
    context:Yojson.Safe.t ->
    trail:Trail.t ->
    (Yojson.Safe.t, string) result Lwt.t
end

(* A handler is stored with its configuration type already erased: what the
   registry keeps is the function that turns a node's JSON into a runner. It is
   the only shape that lets handlers with different configuration types live in
   the same table. *)
module type BOUNDED = sig
  include HANDLER

  val references : config -> string list
  val bound : config -> bound_of:(string -> int) -> int
end

(* What a composite node says of itself once its configuration is read: the
   graphs it plays, and its bound given theirs. *)
type bounded = { references : string list; bound : bound_of:(string -> int) -> int }

type entry = {
  name : string;
  prepare : Yojson.Safe.t -> (runner, string) result;
  bounded : (Yojson.Safe.t -> (bounded, string) result) option;
}

type t = (string, entry) Hashtbl.t

let create () : t = Hashtbl.create 16
let default = create ()

exception Duplicate of string

let read read_config config =
  match read_config config with
  | config -> Ok config
  | exception Failure msg -> Error msg
  | exception Atdgen_runtime.Oj_run.Error msg -> Error msg
  | exception Yojson.Json_error msg -> Error msg
  | exception exn -> Error (Printexc.to_string exn)

let entry_of_module (module H : HANDLER) =
  let prepare config = Result.map (fun config ~context ~trail -> H.run ~config ~context ~trail) (read H.read_config config) in
  { name = H.name; prepare; bounded = None }

let entry_of_bounded (module H : BOUNDED) =
  let e = entry_of_module (module H) in
  let bounded config =
    Result.map (fun config -> { references = H.references config; bound = H.bound config }) (read H.read_config config)
  in
  { e with bounded = Some bounded }

let add registry e =
  if Hashtbl.mem registry e.name then raise (Duplicate e.name);
  Hashtbl.replace registry e.name e

let register ?(registry = default) h = add registry (entry_of_module h)
let register_bounded ?(registry = default) h = add registry (entry_of_bounded h)

let replace ?(registry = default) h =
  let e = entry_of_module h in
  Hashtbl.replace registry e.name e

let mem ?(registry = default) name = Hashtbl.mem registry name

let names ?(registry = default) () =
  Hashtbl.fold (fun k _ acc -> k :: acc) registry [] |> List.sort String.compare

let prepare ?(registry = default) name config =
  match Hashtbl.find_opt registry name with
  | None -> Error (Printf.sprintf "no handler named %S in the registry" name)
  | Some e -> e.prepare config

let bounded ?(registry = default) name config =
  match Hashtbl.find_opt registry name with
  | Some { bounded = Some b; _ } -> Some (b config)
  | _ -> None

let references ?registry name config =
  match bounded ?registry name config with Some (Ok b) -> Ok b.references | Some (Error e) -> Error e | None -> Ok []

let of_string_reader read json = read (Yojson.Safe.to_string json)
