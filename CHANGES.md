# Changes

Every version that breaks a public type or the schema lists the break and what a
host has to do about it (SPEC-flow EXG-EXP-006, SPEC-flow-realisation §7.1). A
host on commit `c64eb51` that uses none of the additions keeps the same
observable behaviour: the witnesses of `test/temoins/` prove it at every lot.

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
