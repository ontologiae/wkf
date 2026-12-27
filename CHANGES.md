# Changes

Every version that breaks a public type or the schema lists the break and what a
host has to do about it (SPEC-flow EXG-EXP-006, SPEC-flow-realisation §7.1). A
host on commit `c64eb51` that uses none of the additions keeps the same
observable behaviour: the witnesses of `test/temoins/` prove it at every lot.

## 0.2.2 — decorating the drawing

`Wkf.Dot.of_graph`, `of_loaded` and `to_file` take two optional arguments,
`?decorate_node` and `?decorate_arc`, which return a `Dot.decoration` (colour,
font colour, fill colour, pen width, one more label line) for a node or for an
arc, an arc being identified by its kind (`Edge`, `Fallback`, `Route`,
`Loop_edge`, `Loop_route`) and its two ends. Two arcs between the same nodes
can thus be told apart, which the `<title>` of the SVG does not allow. Colours
are integers and labels are escaped here, as every other text of the drawing.

Additions only: with neither argument, the output is byte for byte that of
0.2.1. No type and no schema change. Wanted by the replay of a traversal in
the Patagonia workshop (SPEC-atelier-workflow, CC-03).

## 0.2.1 — an await under a drain is drained

A node that returns `await` while a drain is requested no longer suspends the
traversal: it is drained before that node (`ready`, no step, the visit not
counted), and a resume runs the node again (SPEC-flow EXG-FON-005 bis). A drain
stops the child traversal a composite node waits on; suspended, the root waited
for an answer nobody would give, out of sight of a restart that resumes ready
traversals. Found by the verification of lots F0 to F6 on 0.2.0.

No type and no schema change. A host that never requests a drain, or whose
nodes never return `await`, sees no difference.

## 0.2.0 — the BOUNDED hook (core part of lot F4 of SPEC-flow)

This version closes the 0.2 series: lots F0, F1, F2 and this hook. It is the
first one an extension may require (`"wkf" {>= "0.2.0" & < "0.3.0"}`).

### Additions

- `Registry.BOUNDED`: a handler that plays other graphs says which
  (`references config`) and computes its bound from theirs
  (`bound config ~bound_of`). It is registered with `register_bounded`.
- `Loaded.of_graph ?bound_of`: the bound of another graph by its name. A
  `BOUNDED` node costs the bound it computes, retained in place of its declared
  `max_cost` (`Loaded.node.cost`); `Loaded.Max_cost_below_bound` warns when the
  declared figure is lower.
- `Registry.references`, `Registry.bounded`: what a catalogue loading several
  graphs reads to order them.
- `Cost` reads `Loaded.node.cost` (equal to `max_cost` for every ordinary node).

### Breaks, and what to do

| What | Effect on a host | Gesture |
|---|---|---|
| `Loaded.error` gains `Unknown_graph_reference`; `Loaded.warning` gains `Max_cost_below_bound` | warning 8 on an exhaustive match | go through `string_of_error` and `string_of_warning` |
| `Loaded.of_graph` gains `?bound_of` | none: an optional argument | — |
| `Loaded.node` gains `cost` | none: the type is private | — |

No schema change.

## 0.2.0~f2 — declared loops, max_visits, the bound (lot F2 of SPEC-flow)

### Additions

- An edge or a route may carry `loop: true`. The loader accepts a cycle whose
  every occurrence goes through a marked edge or route, and refuses any other
  with the error `Cycle` of `c64eb51`, unchanged.
- A node may declare `max_visits`. The visit beyond does not run the handler:
  `Event.Visit_limit_reached` is emitted, the node fails with
  `visit limit of N reached`, and its `on_failure` takes over -- a `divert` is
  the clean way out of a loop. The refused visit counts and leaves a step.
- `Loaded.Loop_without_limit` warns of a declared loop one node of which has no
  `max_visits`: only the node budget bounds it.
- `Cost`: the bound is the most expensive walk of at most `node_budget` nodes
  (dynamic programme on node × nodes left); an open node counts as able to go
  anywhere. When every loop limits its nodes, the longest path of the
  condensed graph is a second bound, and the smaller is retained.
  `Cost.steps_from` gains `?visited` and never exceeds `node_budget − visited`.
- `Wkf.Dot` draws loop arrows bold, labelled `loop`, and writes
  `max_visits N` under the node's name.

### Breaks, and what to do

| What | Effect on a host | Gesture |
|---|---|---|
| `Cost.verdict`: `Unbounded` is gone; `Within` and `Over` gain `coarse : string list` | a match on `Unbounded` no longer compiles; warning 9 on a pattern without `; _` | an `Unbounded` becomes `Over` or `Within` with `coarse` non-empty: match on `coarse <> []` where the host warned of an unbounded graph |
| the bound of a graph with an open node reachable from the start is the budget's walk, no longer the declared path alone | the figure of `from_start`, `of_node`, `table` grows on such graphs only | none; the price check becomes a real one |
| `Definition.edge` and `route` gain `loop`; `node` gains `max_visits` | a record built literally no longer compiles | add `loop = false`, `max_visits = None`, or build from JSON |
| `Loaded.error` gains `Invalid_max_visits`; `Loaded.warning` gains `Loop_without_limit`; `Event.t` gains `Visit_limit_reached` | warning 8 on an exhaustive match | go through `string_of_error`, `string_of_warning`, `Event.level` and `Event.to_string` |
| `Loaded.node` gains `max_visits` | none: the type is private | — |

The text of `string_of_verdict` is the one of `c64eb51` when `coarse` is empty
(EXG-COMP-006); on the 525 witnesses, the 77 graphs whose verdict was
`Unbounded` (an open node somewhere, none reached from the start) now read
`Within` or `Over` with the same figure.

### Schema (`schema/wkf.sql`)

- `wkf_edge.loop` and `wkf_route.loop`, `boolean not null default false`.
- `wkf_node.max_visits int`, constraint `max_visits_is_positive`.
- The constraint `a_route_is_not_a_loop` is replaced by
  `a_route_loops_only_when_declared` (`loop or to_node is distinct from
  from_node`), in the `create table` for a new database and by
  `drop constraint if exists` then a `DO` block for an existing one.
- `wkf_graph_json` writes `loop` only when true and `max_visits` only when set.

### Going back to `c64eb51`, and whether it is still lossless

The functions of `c64eb51` read neither `loop` nor `max_visits` nor the retry
settings: a graph that declares one is loaded without it -- and a graph with a
marked loop is then refused as cyclic. Going back is lossless while this query
returns no row (EXG-NREG-005); it covers lots F1 and F2:

```sql rollback
select distinct g.name from wkf_graph g
where g.default_retry_max_attempts is not null or g.default_timeout_ms is not null
   or exists (select 1 from wkf_node n
              where n.graph_id = g.id
                and (n.retry_max_attempts is not null or n.timeout_ms is not null or n.max_visits is not null))
   or exists (select 1 from wkf_edge e where e.graph_id = g.id and e.loop)
   or exists (select 1 from wkf_route r where r.graph_id = g.id and r.loop)
order by g.name;
```

Going back does not restore `a_route_is_not_a_loop`: `create table if not
exists` leaves an existing table alone, and the new constraint stays. A
self-loop route marked `loop` is among the rows the query names.

## 0.2.0~f1 — retry, timeout, defaults (lot F1 of SPEC-flow)

### Additions

- A node may declare `retry: { max_attempts; initial_ms; backoff; max_ms;
  jitter }` (defaults 500, 2.0, 128 000, true) and `timeout_ms`; a graph may
  declare `defaults: { retry; timeout_ms }` for the nodes that declare neither.
  The delay before attempt n + 1 is `min(initial_ms × backoff^(n−1), max_ms)`,
  times a uniform draw in [0.5, 1] with jitter.
- Every failure is retried -- `Error`, exception, `failure` field, timeout --
  except an output that carries `"retryable": false`. The attempts leave one
  step, which carries `attempts`; `Event.Node_retry_scheduled` says each wait.
- A node that retries (more than one attempt) must be `on_resume: rerun`: the
  loader refuses it otherwise (`Loaded.Retry_without_rerun`), its own policy
  or the graph's defaults alike.
- `Engine.run` and `resume` take `?sleep` (default `Lwt_unix.sleep`) and
  `?seed` (the draws of the jitter).
- `Cost` counts `max_cost × max_attempts` per node.
- `Wkf.Policy`: the effective policy of a node, and the delay formula.

### Breaks, and what to do

| What | Effect on a host | Gesture |
|---|---|---|
| `Trail.step` gains `attempts` | a step built literally no longer compiles | add `attempts = 1` |
| `Definition.node` gains `retry`, `timeout_ms`; `Definition.graph` gains `defaults` | a record built literally no longer compiles | add `retry = None; timeout_ms = None` (node), `defaults = None` (graph), or build from JSON |
| `Loaded.error` gains `Retry_without_rerun`, `Invalid_policy` | warning 8 if matched | go through `Loaded.string_of_error` |
| `Loaded.node` gains `policy` | none: the type is private | — |
| `Event.t` gains `Node_retry_scheduled` | warning 8 on an exhaustive match | handle it, or go through `level` and `to_string` |
| the library `wkf` now links `lwt.unix` | none: it belongs to the opam package `lwt`, already a dependency | — |

### Reserved field a host may already be returning

- `retryable` is only read on a failure of a node whose policy retries, which
  no graph of an older version declares.

### What to watch before declaring a timeout or a retry

- A timeout cancels the handler's promise; a call that cannot be cancelled
  (blocking, outside Lwt) runs on. Do not declare `timeout_ms` on a node that
  uses the connection its traversal's checkpoints share: the cancelled
  request may still be running when the checkpoint writes (caqti refuses
  "Invalid concurrent usage").
- Retrying suits a handler whose failure does not leave a shared transaction
  aborted: PostgreSQL would refuse every later attempt with the same message.

### Schema (`schema/wkf.sql`)

- `wkf_node`: `retry_max_attempts`, `retry_initial_ms`, `retry_backoff`,
  `retry_max_ms`, `retry_jitter`, `timeout_ms`, nullable, with constraints
  (`retry_settings_are_sane`, `retry_settings_need_max_attempts`).
- `wkf_graph`: the same, prefixed `default_`, with the same constraints.
- `wkf_traversal_step.attempts int not null default 1`.
- `wkf_graph_json` writes `retry`, `timeout_ms` and `defaults` only when set;
  `wkf_save_state` writes `attempts`; `wkf_traversal_state` gives it back
  only when it is not 1.

### Going back to `c64eb51`, and whether it is still lossless

The functions of `c64eb51` do not read the new columns: a graph that declares a
retry is loaded without it, and nothing says so. This query lists the graphs
that would lose something; going back is lossless while it returns no row
(EXG-NREG-005):

```sql
select distinct g.name from wkf_graph g
where g.default_retry_max_attempts is not null or g.default_timeout_ms is not null
   or exists (select 1 from wkf_node n
              where n.graph_id = g.id and (n.retry_max_attempts is not null or n.timeout_ms is not null))
order by g.name;
```

## 0.2.0~f0 — observe, stop, replay (lot F0 of SPEC-flow)

### Additions

- `Event.Node_finished` carries the node's whole `output` (it stays out of
  `Event.to_string`: an output can be large and private).
- `Wkf.Run.emit`: a handler publishes values while it runs, delivered as
  `Event.Node_emitted`, in order, before the node's `Node_finished`.
  `Wkf.Run.info`: graph, node, visit, visited, budget, attempt.
- `Wkf.Control`: `request_drain` stops a traversal at the next node boundary;
  the outcome is `Engine.Drained`, resumable with nothing lost.
- Reserved fields `await` (a reason) and `pending` (what is awaited): the
  traversal stops ON the node, which a resume runs again. Only on a node
  declared `on_resume: rerun`.
- `State.t` carries `graph_digest`; a resume under a changed graph is refused
  (`State.Graph_changed`) unless `~accept_changed:true`.
- `State.rewind ~step` (steps count from 0) and `State.patch ~as_node ~output`,
  which routes with the very code of the walk.

### Breaks, and what to do

| What | Effect on a host | Gesture |
|---|---|---|
| `Event.Node_finished` gains `output` | a pattern listing its fields without `; _` triggers warning 9 | add `; _` |
| `Event.t` gains `Node_emitted`, `Drain_requested`, `Traversal_drained`, `Traversal_awaiting`, `Resumed_without_digest` | an exhaustive match without a catch-all triggers warning 8 | handle them, or go through `Event.level` and `Event.to_string` |
| `Engine.outcome` gains `Drained`; `Suspended` gains `pending` | warning 8 on an exhaustive match; warning 9 on a `Suspended` pattern without `; _` | handle `Drained` (it is resumable, like a `ready` state); add `; _` |
| `State.t` gains `graph_digest` and `pending` | a record built literally no longer compiles | build it with `State.of_json_string`, or add both fields (`None`) |
| `State.mismatch` gains `Graph_changed` | warning 8 | handle it: the graph changed under the traversal |
| `Engine.run` gains `?control`; `Engine.resume` gains `?control` and `?accept_changed` | none: optional arguments | — |

### Reserved fields a host may already be returning

The loader does not see outputs; only a traversal does. A handler that already
returned one of these fields for its own purposes now breaks **loudly**, never
silently:

- `await` on a node at `on_resume: fail` (the default) interrupts the traversal,
  and the reason names `await` and `on_resume: rerun`;
- `pending` is only read alongside `await`.

Check before upgrading: `grep -rn '"await"\|"pending"' <your handlers>`.

### Schema (`schema/wkf.sql`)

- `wkf_traversal` gains `graph_digest text` and `pending jsonb`, nullable.
- `wkf_save_state` writes them, and refuses a state whose trail is shorter than
  what is stored (a rewound state): a replay goes on a new traversal.
- `wkf_traversal_state` gives them back when they are not null.
- The four functions keep their signatures. The file applies twice on a
  database at the schema of `c64eb51` without losing a row, and the functions of
  `c64eb51` still work on the new tables (`test/schema/test_schema.sh`).

### Going back to `c64eb51`

Pin `c64eb51` again and apply its `schema/wkf.sql`: `create or replace
function` restores the four functions, the new columns stay and are ignored,
and the states written by this version are read by the reader of `c64eb51`
(test `EXG-COMP-007`).
