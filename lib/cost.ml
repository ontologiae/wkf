(* The bound of a graph (SPEC-flow EXG-FON-020 to 023, SPEC-flow-realisation
   F2.5).

   The node budget bounds every traversal, with or without a cycle: the most
   expensive walk of at most [node_budget] nodes is therefore a bound, and a
   dynamic programme over (node, nodes left) computes it exactly for the walks
   the declarations admit -- [walk_bound]. A node that routes without
   declaring its routes may go anywhere, and counts so: the bound stays finite,
   only coarser, and [coarse] says which nodes made it so.

   When every declared loop says how often each of its nodes may be visited,
   a second bound exists -- [component_bound]: the longest path of the
   condensed graph, a loop weighing the sum of max_visits times cost of its
   nodes. The bound retained is the smaller of the two.

   On a graph of commit c64eb51 (acyclic, closed) whose longest path fits in
   the node budget, both are the longest path, which is what this module
   computed then (EXG-COMP-006). *)

(* What a node costs at worst: every attempt may cost (EXG-FON-017). *)
let own t name =
  match Loaded.find t name with Some n -> n.definition.Definition.max_cost * n.policy.attempts | None -> 0

(* The graph as arrays, read once: the dynamic programme below visits every
   node and successor [node_budget] times, and a list scan per visit made it
   cost 35 ms on the graph of EXG-PERF-001. *)
type shape = {
  names : string array;
  index : (string, int) Hashtbl.t;
  succ : int array array;
  open_ : bool array;
  costs : int array;
  budget : int;
}

let shape t ~cost =
  let names = Array.of_list (Loaded.node_names t) in
  let index = Hashtbl.create (Array.length names) in
  Array.iteri (fun i n -> Hashtbl.replace index n i) names;
  let g = Loaded.graph t in
  let opens = Hashtbl.create 8 in
  List.iter
    (fun (n : Definition.node) -> if not n.terminal then Hashtbl.replace opens n.name ())
    g.nodes;
  List.iter (fun (e : Definition.edge) -> Hashtbl.remove opens e.from_) g.edges;
  List.iter (fun (r : Definition.route) -> Hashtbl.remove opens r.from_node) g.routes;
  {
    names;
    index;
    succ =
      Array.map
        (fun n -> Array.of_list (List.filter_map (Hashtbl.find_opt index) (Loaded.successors t n)))
        names;
    open_ = Array.map (Hashtbl.mem opens) names;
    costs = Array.map cost names;
    budget = g.node_budget;
  }

(* at.(k).(i): the best walk of at most k nodes from node i.
   f(n, 1) = c(n); f(n, k) = c(n) + max(0, max over successors s of f(s, k-1));
   an open node's successors are all the nodes. *)
let walk_table sh =
  let v = Array.length sh.names in
  let at = Array.make (sh.budget + 1) [||] in
  at.(0) <- Array.make v 0;
  for k = 1 to sh.budget do
    let prev = at.(k - 1) in
    let best_anywhere = Array.fold_left max 0 prev in
    at.(k) <-
      Array.init v (fun i ->
          let next =
            if k = 1 then 0
            else if sh.open_.(i) then best_anywhere
            else Array.fold_left (fun acc s -> max acc prev.(s)) 0 sh.succ.(i)
          in
          sh.costs.(i) + next)
  done;
  at

(* The longest path of the condensed graph, when every declared loop limits
   every one of its nodes; [None] otherwise, or when an open node exists (it
   may go anywhere, which no component can bound). *)
let component_table t sh =
  let limited =
    List.for_all
      (List.for_all (fun n -> match Loaded.find t n with Some node -> node.max_visits <> None | None -> false))
      (Loaded.loops t)
  in
  if (not limited) || Array.exists Fun.id sh.open_ then None
  else
    let count, component = Loaded.components t in
    let comp = Array.map component sh.names in
    let members = Array.make count [] in
    Array.iteri (fun i c -> members.(c) <- i :: members.(c)) comp;
    let looping = Array.make count false in
    List.iter (fun l -> List.iter (fun n -> looping.(component n) <- true) l) (Loaded.loops t);
    let weight c =
      List.fold_left
        (fun acc i ->
          let visits =
            if looping.(c) then
              match Loaded.find t sh.names.(i) with Some node -> Option.value node.max_visits ~default:1 | None -> 1
            else 1
          in
          acc + (visits * sh.costs.(i)))
        0 members.(c)
    in
    let memo = Array.make count (-1) in
    let rec best c =
      if memo.(c) >= 0 then memo.(c)
      else
        let next =
          List.fold_left
            (fun acc i -> Array.fold_left (fun acc s -> if comp.(s) = c then acc else max acc (best comp.(s))) acc sh.succ.(i))
            0 members.(c)
        in
        let v = weight c + next in
        memo.(c) <- v;
        v
    in
    Some (Array.map best comp)

(* Both bounds for every node, with at most [left] nodes to go. *)
let bounds t ~cost ?left () =
  let sh = shape t ~cost in
  let walks = walk_table sh in
  let left = match left with Some l -> max 0 (min l sh.budget) | None -> sh.budget in
  let walk = walks.(left) in
  let retained = match component_table t sh with Some c -> Array.mapi (fun i w -> min w c.(i)) walk | None -> walk in
  (sh, walks, retained)

let bound_from t ~cost ?left name =
  match Loaded.find t name with
  | None -> None
  | Some _ ->
      let sh, _, retained = bounds t ~cost ?left () in
      Some retained.(Hashtbl.find sh.index name)

let of_node t name = bound_from t ~cost:(own t) name
let from_start t = Option.value (of_node t (Loaded.start t)) ~default:0

let table t =
  let sh, _, retained = bounds t ~cost:(own t) () in
  Array.to_list (Array.mapi (fun i n -> (n, retained.(i))) sh.names)
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

(* A walk of at most [budget - visited] nodes, each weighing one, cannot count
   more than that: the cap of EXG-FON-023 holds by construction. *)
let steps_from ?(visited = 0) t name =
  bound_from t ~cost:(fun _ -> 1) ~left:((Loaded.graph t).node_budget - visited) name

(* A node with no declared edge, no declared route and no terminal flag has to
   be routed by its handler: nothing written down says where it goes. A node
   that declares its routes is not open -- the engine holds it to them. Any
   node may in fact route -- a handler can name a successor whether or not an
   edge exists -- but this is the case the graph itself makes unavoidable, and
   it is the one worth naming. *)
let open_nodes t =
  let g = Loaded.graph t in
  let reachable name =
    (* an unreachable node cannot make a traversal's bound worse *)
    String.equal name (Loaded.start t)
    || List.exists (fun (e : Definition.edge) -> String.equal e.to_ name) g.edges
    || List.exists (fun (n : Definition.node) -> n.failure_target = Some name) g.nodes
    || List.exists (fun (r : Definition.route) -> r.to_node = Some name) g.routes
  in
  List.filter_map
    (fun (n : Definition.node) ->
      if
        (not n.terminal)
        && Definition.successor g n.name = None
        && Definition.routes_from g n.name = []
        && reachable n.name
      then Some n.name
      else None)
    g.nodes

(* The open nodes on one walk that realises the bound from the start: what made
   the bound coarse. Empty when the component bound is the one retained (it
   exists only without open nodes) or when no open node is on the way. *)
let coarse_of sh walks retained start =
  let budget = sh.budget in
  if retained.(start) < walks.(budget).(start) then []
  else
    (* down one walk that realises the bound, as long as what is left to
       realise is more than nothing *)
    let rec follow k i acc =
      let acc = if sh.open_.(i) && not (List.mem i acc) then i :: acc else acc in
      let target = walks.(k).(i) - sh.costs.(i) in
      if k <= 1 || target <= 0 then acc
      else
        let candidates = if sh.open_.(i) then Array.init (Array.length sh.names) Fun.id else sh.succ.(i) in
        match Array.find_opt (fun s -> walks.(k - 1).(s) = target) candidates with
        | Some s -> follow (k - 1) s acc
        | None -> acc
    in
    List.rev_map (fun i -> sh.names.(i)) (follow budget start [])

type verdict =
  | Within of { cost : int; price : int; coarse : string list }
  | Over of { cost : int; price : int; coarse : string list }

let check_price t ~price =
  let sh, walks, retained = bounds t ~cost:(own t) () in
  let start = Hashtbl.find sh.index (Loaded.start t) in
  let cost = retained.(start) and coarse = coarse_of sh walks retained start in
  if cost > price then Over { cost; price; coarse } else Within { cost; price; coarse }

let string_of_verdict = function
  | Within { cost; price; coarse = [] } ->
      Printf.sprintf "most expensive path costs %d, announced price is %d" cost price
  | Over { cost; price; coarse = [] } ->
      Printf.sprintf
        "most expensive path costs %d, which is more than the announced price of %d: at least one \
         traversal is sold at a loss"
        cost price
  | (Within { cost; price; coarse } | Over { cost; price; coarse }) as v ->
      let named = String.concat ", " (List.map (Printf.sprintf "%S") coarse) in
      Printf.sprintf
        "the bound is %d against an announced price of %d%s, and it is coarse: %s at run time without \
         declaring where, and counts as able to go anywhere within the node budget -- declaring the routes, \
         or max_visits on a loop, tightens it"
        cost price
        (match v with Over _ -> ", which it exceeds" | Within _ -> "")
        (match coarse with [ _ ] -> Printf.sprintf "node %s routes" named | _ -> Printf.sprintf "nodes %s route" named)
