(* What a node's output means, and what follows from it -- without Lwt, without
   events, without a checkpoint.

   Internal. The walk ({!Engine}) and {!State.patch} both decide here, so that
   "where does the traversal go after this output" is written once: a second
   implementation of routing would drift from the first without anything
   saying so (SPEC-flow EXG-FON-010, SPEC-flow-realisation CC-R02).

   The messages are, word for word, those of the walk at commit c64eb51: hosts
   log them and test them (EXG-COMP-004).

   Each reserved field is read on its own, because the walk acts on them at
   different moments -- "failure" before the node is said to have returned,
   "price" and "suspend" after the step is in the trail, "next" last -- and a
   broken field must interrupt at the same moment, with the same events
   before it, as it always did. {!read} reads them all in that order, for
   whoever wants the first refusal. *)

let field json key = match json with `Assoc fields -> List.assoc_opt key fields | _ -> None

type next = [ `Absent | `End | `Node of string ]

let failure_field output =
  match field output "failure" with
  | None -> Ok None
  | Some (`String message) -> Ok (Some message)
  | Some other ->
      Error
        (Printf.sprintf "reserved field \"failure\" is %s, and a string was expected"
           (Yojson.Safe.to_string other))

let price_field output =
  match field output "price" with
  | None -> Ok None
  | Some (`Int asked) -> Ok (Some asked)
  | Some other ->
      Error
        (Printf.sprintf "reserved field \"price\" is %s, and an integer was expected"
           (Yojson.Safe.to_string other))

let suspend_field output =
  match field output "suspend" with
  | None | Some `Null -> Ok None
  | Some (`String reason) -> Ok (Some reason)
  | Some other ->
      Error
        (Printf.sprintf "reserved field \"suspend\" is %s, and a string (the reason) was expected"
           (Yojson.Safe.to_string other))

let await_field output =
  match field output "await" with
  | None | Some `Null -> Ok None
  | Some (`String reason) -> Ok (Some reason)
  | Some other ->
      Error
        (Printf.sprintf "reserved field \"await\" is %s, and a string (the reason) was expected"
           (Yojson.Safe.to_string other))

let pending_field output = match field output "pending" with None | Some `Null -> None | Some p -> Some p

(* Only [false] counts: a handler alone knows that a refusal is final. *)
let retryable_field output = match field output "retryable" with Some (`Bool false) -> false | _ -> true

let next_field output : (next, string) result =
  match field output "next" with
  | None -> Ok `Absent
  | Some `Null -> Ok `End
  | Some (`String n) -> Ok (`Node n)
  | Some other ->
      Error
        (Printf.sprintf "reserved field \"next\" is %s, and a node name or null was expected"
           (Yojson.Safe.to_string other))

type reading = {
  next : next;
  price : int option;
  failure : string option;
  suspend : string option;
  await : string option;
  pending : Yojson.Safe.t option;
  retryable : bool;
}

let read output =
  let ( let* ) = Result.bind in
  let* failure = failure_field output in
  let* price = price_field output in
  let* suspend = suspend_field output in
  let* await = await_field output in
  let* next = next_field output in
  Ok
    {
      next;
      price;
      failure;
      suspend;
      await;
      pending = pending_field output;
      retryable = retryable_field output;
    }

(* ---- routing ---- *)

type decision =
  | Go of string
  | End
  | Ignored_next of string
      (** a terminal node named a successor: the traversal ends there anyway *)
  | Refused of string

(* A node that declares routes is held to them; one that declares none routes
   freely, as it always did. The declared edge is always allowed: naming it is
   only saying out loud what would have happened anyway. *)
let may_name (node : Loaded.node) next =
  match node.routes with None -> true | Some targets -> List.mem next targets || node.edge = Some next

let declared (node : Loaded.node) =
  let targets = Option.value node.routes ~default:[] in
  String.concat ", " (List.map (Printf.sprintf "%S") targets @ if node.may_end then [ "the end" ] else [])

(* The declared edge, when the output named nothing. *)
let follow (node : Loaded.node) =
  match node.edge with
  | Some next -> Ok next
  | None -> Error "the node is not terminal, has no outgoing edge, and its handler named no successor"

let route (node : Loaded.node) (next : (next, string) result) =
  let terminal = node.definition.terminal in
  match next with
  | Error reason -> Refused reason
  | Ok (`Node next) ->
      if terminal then Ignored_next next
      else if not (may_name node next) then
        Refused
          (Printf.sprintf
             "the node named %S as its successor, which is neither its declared edge nor one of its \
              declared routes (%s)"
             next (declared node))
      else Go next
  | Ok `End when (not terminal) && node.routes <> None && not node.may_end ->
      (* A node that wrote down where it may go, and did not write that it may
         stop: stopping is a route like the others. *)
      Refused
        (Printf.sprintf
           "the node ended the traversal (\"next\": null), which its declared routes (%s) do not allow"
           (declared node))
  | Ok `End -> End
  | Ok `Absent -> (
      if terminal then End else match follow node with Ok n -> Go n | Error reason -> Refused reason)

(* ---- the price ---- *)

type price_change = Unchanged | Set of int | Lowered of int * int | Raise_refused of int * int

(* The price is fixed by the first node that posts one, and a later node may
   only lower it. One may deliver cheaper than promised; one may not deliver
   dearer -- an announced price that could still rise would not be an
   announcement. *)
let price ~current asked =
  match (asked, current) with
  | None, _ -> (current, Unchanged)
  | Some asked, None -> (Some asked, Set asked)
  | Some asked, Some current when asked < current -> (Some asked, Lowered (current, asked))
  | Some asked, Some current when asked > current -> (Some current, Raise_refused (asked, current))
  | Some _, Some _ -> (current, Unchanged)
