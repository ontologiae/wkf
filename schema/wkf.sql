-- The schema the engine expects a host to keep its graphs in.
--
-- It ships with the package and is applied by the host: the engine never
-- touches a database, and does not depend on one. What it consumes is a graph
-- that has already been read -- through the JSON of definition.atd, which the
-- wkf_graph_json function at the bottom of this file produces in one query.
--
-- Closed domains are enums rather than text: a closed domain belongs in the
-- type. The counterpart is assumed -- a new value is an ALTER TYPE ... ADD
-- VALUE, that is a migration, where a lookup table would have taken an INSERT.
--
-- The whole file can be applied again on a database that already has it, and
-- that is how a host picks up what a newer version adds: tables are "if not
-- exists", functions and views "or replace". CREATE TYPE has no "if not
-- exists" in PostgreSQL, hence the DO blocks below -- without them a second
-- application stopped at the first type, and a host could only guard the whole
-- file, never receiving a table added later.

do $$ begin
  create type wkf_on_failure as enum ('stop', 'continue', 'divert');
exception when duplicate_object then null;
end $$;

-- What to do with a node that was in flight when the service was cut. The
-- default is the safe one: work that may already have left is not made to
-- leave twice on the engine's own initiative.
do $$ begin
  create type wkf_on_resume as enum ('fail', 'rerun');
exception when duplicate_object then null;
end $$;

-- Where a traversal stands. 'ready' means nothing is in flight and the node
-- named is the one to run next; 'running' means that node was working when the
-- row was last written, which is what a service finds after a cut.
-- 'suspended' means a node asked to go on later: nothing is in flight, the node
-- named is the one to run next, and only the host decides when.
do $$ begin
  create type wkf_traversal_status as enum ('running', 'ready', 'completed', 'interrupted', 'suspended');
exception when duplicate_object then null;
end $$;

-- A database created before 'suspended' existed receives it here. Outside the
-- DO block on purpose: the value may not be used in the transaction that adds
-- it, and psql runs each statement of this file in its own.
alter type wkf_traversal_status add value if not exists 'suspended';

-- A graph is a row with an identity, not a name copied onto every node and
-- every edge. A text column copied around is relational in appearance only: no
-- table declares the graphs, so nothing stops a typo from creating a phantom
-- graph of one node, and the attributes of the whole -- its start, its budget,
-- whether it is live -- have nowhere to live.
create table if not exists wkf_graph (
  id          int generated always as identity primary key,
  name        text not null unique,
  -- The second net: beyond this many visited nodes a traversal stops, whatever
  -- happens. It catches what the acyclicity check missed.
  node_budget int not null default 50,
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  constraint node_budget_is_positive check (node_budget > 0)
);

-- A node: the name of a handler, its configuration, its failure policy.
create table if not exists wkf_node (
  id         int generated always as identity primary key,
  graph_id   int not null references wkf_graph(id) on delete cascade,
  name       text not null,              -- unique WITHIN its graph, not beyond
  -- The name of a handler in the registry. Checked when the graph is loaded;
  -- an unknown one is an operations fault that shouts, never a silent
  -- fallback.
  handler    text not null,
  -- The configuration, validated by the handler's own reader when the graph is
  -- loaded. jsonb gives the flexibility -- a new handler wanting a new
  -- parameter imposes a migration on nobody -- and the reader gives the
  -- validation jsonb has not.
  config     jsonb not null default '{}'::jsonb,
  -- What this node can cost AT WORST, in the host's unit. Feeds the most
  -- expensive path; the engine gives it no other meaning.
  max_cost   int not null default 0,
  on_failure wkf_on_failure not null default 'stop',
  failure_target int,
  on_resume  wkf_on_resume not null default 'fail',
  -- Where a traversal begins. One per graph, and the partial index below makes
  -- it so: two starts would be settled by the order of the execution plan,
  -- that is to say by nothing.
  is_start    boolean not null default false,
  is_terminal boolean not null default false,
  unique (graph_id, name),
  -- Not decorative: this key is what makes the composite foreign key below
  -- possible, and that foreign key is what STOPS a reference from leaving its
  -- graph. Without it a failure_target could name a node of another graph, and
  -- the traversal would change graph halfway.
  unique (graph_id, id),
  foreign key (graph_id, failure_target) references wkf_node (graph_id, id),
  -- "divert" with no destination is a row that lies: refused on write, rather
  -- than discovered the moment the node fails.
  constraint divert_has_a_destination
    check (on_failure <> 'divert' or failure_target is not null)
);

create unique index if not exists wkf_node_one_start
  on wkf_node (graph_id) where is_start;

-- An edge: where the traversal goes when the node did not name its successor
-- itself.
--
-- One outgoing edge per node, hence the primary key on from_node alone. The
-- choice belongs to the handlers, not to a table of conditions: several
-- conditional edges would be an expression language by another door.
--
-- graph_id is copied here for the same reason as above: it is what lets the
-- two composite foreign keys require both ends to belong to the SAME graph. An
-- edge between two graphs is not an error to detect in OCaml, it is a row to
-- refuse.
create table if not exists wkf_edge (
  graph_id  int not null,
  from_node int primary key,
  to_node   int not null,
  foreign key (graph_id, from_node) references wkf_node (graph_id, id) on delete cascade,
  foreign key (graph_id, to_node)   references wkf_node (graph_id, id) on delete cascade
);

-- A route: where a node's handler MAY send the traversal through "next".
-- Unlike an edge it is never taken by default, and a node may declare several
-- -- that is the point. A node that declares routes is held to them by the
-- engine; to_node null says the node may end the traversal there.
--
-- Same two composite foreign keys as wkf_edge, for the same reason: a route
-- between two graphs is a row to refuse. With a null to_node the second one
-- is not checked (MATCH SIMPLE), which is what "the end" needs.
create table if not exists wkf_route (
  graph_id  int not null,
  from_node int not null,
  to_node   int,
  -- Lot F2 of SPEC-flow: a route that comes back to its own node closes a
  -- cycle, which only a route marked loop may do.
  loop      boolean not null default false,
  foreign key (graph_id, from_node) references wkf_node (graph_id, id) on delete cascade,
  foreign key (graph_id, to_node)   references wkf_node (graph_id, id) on delete cascade,
  constraint a_route_loops_only_when_declared check (loop or to_node is distinct from from_node)
);

-- One row per (node, destination), and one "may end" per node. Two indexes
-- rather than UNIQUE NULLS NOT DISTINCT, which would require PostgreSQL 15.
create unique index if not exists wkf_route_once
  on wkf_route (from_node, to_node) where to_node is not null;
create unique index if not exists wkf_route_end_once
  on wkf_route (from_node) where to_node is null;

-- Lot F1 of SPEC-flow: retrying a node, and its timeout. Typed columns rather
-- than a jsonb, so that a bad value is refused when it is written, not when
-- the service starts (SPEC-flow-realisation CC-R03). All nullable: null is
-- "not declared", and the loader applies the documented defaults
-- (initial_ms 500, backoff 2.0, max_ms 128000, jitter true). On wkf_graph,
-- the same settings prefixed default_ apply to the nodes that declare none.
-- PostgreSQL has no "add constraint if not exists": each constraint is added
-- in a DO block that swallows duplicate_object, so the file stays replayable.
alter table wkf_node add column if not exists retry_max_attempts int;
alter table wkf_node add column if not exists retry_initial_ms int;
alter table wkf_node add column if not exists retry_backoff numeric;
alter table wkf_node add column if not exists retry_max_ms int;
alter table wkf_node add column if not exists retry_jitter boolean;
alter table wkf_node add column if not exists timeout_ms int;
alter table wkf_graph add column if not exists default_retry_max_attempts int;
alter table wkf_graph add column if not exists default_retry_initial_ms int;
alter table wkf_graph add column if not exists default_retry_backoff numeric;
alter table wkf_graph add column if not exists default_retry_max_ms int;
alter table wkf_graph add column if not exists default_retry_jitter boolean;
alter table wkf_graph add column if not exists default_timeout_ms int;

do $$ begin
  alter table wkf_node add constraint retry_settings_are_sane check (
    (retry_max_attempts is null or retry_max_attempts >= 1)
    and (retry_initial_ms is null or retry_initial_ms >= 0)
    and (retry_backoff is null or retry_backoff >= 1)
    and coalesce(retry_max_ms, 128000) >= coalesce(retry_initial_ms, 500)
    and (timeout_ms is null or timeout_ms > 0));
exception when duplicate_object then null;
end $$;

-- A setting without max_attempts would be a retry nobody declared.
do $$ begin
  alter table wkf_node add constraint retry_settings_need_max_attempts check (
    retry_max_attempts is not null
    or (retry_initial_ms is null and retry_backoff is null and retry_max_ms is null and retry_jitter is null));
exception when duplicate_object then null;
end $$;

do $$ begin
  alter table wkf_graph add constraint default_retry_settings_are_sane check (
    (default_retry_max_attempts is null or default_retry_max_attempts >= 1)
    and (default_retry_initial_ms is null or default_retry_initial_ms >= 0)
    and (default_retry_backoff is null or default_retry_backoff >= 1)
    and coalesce(default_retry_max_ms, 128000) >= coalesce(default_retry_initial_ms, 500)
    and (default_timeout_ms is null or default_timeout_ms > 0));
exception when duplicate_object then null;
end $$;

do $$ begin
  alter table wkf_graph add constraint default_retry_settings_need_max_attempts check (
    default_retry_max_attempts is not null
    or (default_retry_initial_ms is null and default_retry_backoff is null
        and default_retry_max_ms is null and default_retry_jitter is null));
exception when duplicate_object then null;
end $$;

-- Lot F2 of SPEC-flow: cycles that are declared. An edge or a route marked
-- loop may close a cycle; the loader refuses any other (EXG-FON-018), the
-- schema only refuses the route back to its own node that does not say so.
-- max_visits bounds the visits of a node in one traversal; the visit that
-- would exceed it is a failure of the node, handled by its on_failure.
alter table wkf_edge add column if not exists loop boolean not null default false;
alter table wkf_route add column if not exists loop boolean not null default false;
alter table wkf_node add column if not exists max_visits int;
alter table wkf_route drop constraint if exists a_route_is_not_a_loop;

do $$ begin
  alter table wkf_route add constraint a_route_loops_only_when_declared
    check (loop or to_node is distinct from from_node);
exception when duplicate_object then null;
end $$;

do $$ begin
  alter table wkf_node add constraint max_visits_is_positive check (max_visits is null or max_visits >= 1);
exception when duplicate_object then null;
end $$;

-- What the schema cannot say:
--
--   * acyclicity is not expressible as a constraint. It is checked when the
--     graph is loaded, and that is where the refusal names the nodes of the
--     cycle;
--   * neither is reachability: nothing here stops an orphan node. That is not
--     a fault -- one writes a graph in pieces -- but it is a warning the
--     loading gives, because an unreachable node is nearly always a forgotten
--     edge.

-- The bridge to the engine: the graph as the JSON of definition.atd.
--
-- Note what it does with failure_target: the table holds a node id, the JSON
-- wants a node name, and the field is left out entirely when there is none --
-- an explicit null is not the same thing as an absent field to a typed reader.
-- The same goes for a route's "to", absent when the route is "may end here".
create or replace function wkf_graph_json(p_graph text) returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'name',        g.name,
    'node_budget', g.node_budget,
    'nodes', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'name',       n.name,
          'handler',    n.handler,
          'config',     n.config,
          'max_cost',   n.max_cost,
          'on_failure', n.on_failure::text,
          'on_resume',  n.on_resume::text,
          'start',      n.is_start,
          'terminal',   n.is_terminal)
        || case when t.name is null then '{}'::jsonb
                else jsonb_build_object('failure_target', t.name) end
        -- lot F1: only what is declared, so that an older graph reads as before
        || case when n.retry_max_attempts is null then '{}'::jsonb
                else jsonb_build_object('retry', jsonb_strip_nulls(jsonb_build_object(
                  'max_attempts', n.retry_max_attempts, 'initial_ms', n.retry_initial_ms,
                  'backoff', n.retry_backoff, 'max_ms', n.retry_max_ms, 'jitter', n.retry_jitter))) end
        || case when n.timeout_ms is null then '{}'::jsonb
                else jsonb_build_object('timeout_ms', n.timeout_ms) end
        -- lot F2, same rule
        || case when n.max_visits is null then '{}'::jsonb
                else jsonb_build_object('max_visits', n.max_visits) end
        order by n.id)
      from wkf_node n
      left join wkf_node t on t.id = n.failure_target
      where n.graph_id = g.id), '[]'::jsonb),
    'edges', coalesce((
      select jsonb_agg(
        jsonb_build_object('from', a.name, 'to', b.name)
        || case when e.loop then jsonb_build_object('loop', true) else '{}'::jsonb end
        order by a.id)
      from wkf_edge e
      join wkf_node a on a.id = e.from_node
      join wkf_node b on b.id = e.to_node
      where e.graph_id = g.id), '[]'::jsonb),
    'routes', coalesce((
      select jsonb_agg(
        jsonb_build_object('from', a.name)
        || case when b.name is null then '{}'::jsonb else jsonb_build_object('to', b.name) end
        || case when r.loop then jsonb_build_object('loop', true) else '{}'::jsonb end
        order by a.id, b.id nulls last)
      from wkf_route r
      join wkf_node a on a.id = r.from_node
      left join wkf_node b on b.id = r.to_node
      where r.graph_id = g.id), '[]'::jsonb))
    || case when g.default_retry_max_attempts is null and g.default_timeout_ms is null then '{}'::jsonb
            else jsonb_build_object('defaults', jsonb_strip_nulls(jsonb_build_object(
              'retry', case when g.default_retry_max_attempts is null then null
                            else jsonb_strip_nulls(jsonb_build_object(
                              'max_attempts', g.default_retry_max_attempts, 'initial_ms', g.default_retry_initial_ms,
                              'backoff', g.default_retry_backoff, 'max_ms', g.default_retry_max_ms,
                              'jitter', g.default_retry_jitter)) end,
              'timeout_ms', g.default_timeout_ms))) end
  from wkf_graph g
  where g.name = p_graph and g.active;
$$;


-- ---------------------------------------------------------------------------
-- What a traversal leaves behind while it runs.
--
-- The engine writes none of this: it builds a state at every node boundary and
-- hands it to a checkpoint function the host provided. These tables are where
-- that function puts it, and wkf_save_state below is the whole of it -- one
-- call per checkpoint.
--
-- The reason any of this exists: a service cut in the middle of a traversal
-- leaves work half done. Without a state written down, all that is left is a
-- row saying a traversal started and nothing saying how far it got, which
-- means paying a second time for everything already paid for. Side effects
-- that have already left cannot be given back (the engine says so plainly);
-- the next best thing is not to do them twice.

create table if not exists wkf_traversal (
  id         bigint generated always as identity primary key,
  graph_id   int not null references wkf_graph(id),
  status     wkf_traversal_status not null default 'ready',
  -- In flight, next to run, or where it ended, depending on the status.
  node       text,
  price      int,
  -- Carried across a resume, so that the graph's node budget means the same
  -- thing on both sides of the cut.
  visited    int not null default 0,
  -- What the traversal was given to work with. Drop it before writing if it
  -- holds what you would rather not keep -- the engine will take it as an
  -- argument on resume instead.
  context    jsonb not null default 'null'::jsonb,
  reason     text,
  started_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- One row per visited node, appended and never updated. The trail could have
-- been a jsonb column on the row above, and it is one inside the state the
-- engine hands over; here it is rows, because a handler's output is free and
-- kept, and that is only worth anything if it can be queried.
create table if not exists wkf_traversal_step (
  traversal_id bigint not null references wkf_traversal(id) on delete cascade,
  seq          int not null,
  node         text not null,
  handler      text not null,
  output       jsonb not null default '{}'::jsonb,
  failure      text,
  at           timestamptz not null default now(),
  primary key (traversal_id, seq)
);

-- Lot F1: how many attempts the node took. 1 for every step written before.
alter table wkf_traversal_step add column if not exists attempts int not null default 1;

-- Added by lot F0 of SPEC-flow, for a database created before: the digest of
-- the graph a state was written under (a resume under a changed graph is
-- refused unless accepted), and what a node that returned "await" waits for.
-- Nullable: a state written before either existed has neither.
alter table wkf_traversal add column if not exists graph_digest text;
alter table wkf_traversal add column if not exists pending jsonb;

create index if not exists wkf_traversal_unfinished
  on wkf_traversal (graph_id, updated_at)
  where status in ('running', 'ready');

-- What a service reads when it comes back up: the traversals its own tables
-- still call live. Those in 'running' were cut mid-node; what becomes of that
-- node is written in wkf_node.on_resume, and the engine applies it.
-- 'suspended' is left out deliberately: a cut is not a decision, a suspension
-- is one, and a restart must not take it back. The host finds its suspended
-- traversals itself (status = 'suspended') when what they wait for has come.
create or replace view wkf_resumable as
  select t.id, g.name as graph, t.status, t.node, t.visited, t.price, t.updated_at
  from wkf_traversal t join wkf_graph g on g.id = t.graph_id
  where t.status in ('running', 'ready')
  order by t.updated_at;

-- Opening a traversal. The host keys it: the engine's state carries no
-- identity of its own, so that it owes nothing to how you name things.
create or replace function wkf_traversal_open(p_graph text, p_context jsonb default 'null'::jsonb)
returns bigint
language sql as $$
  insert into wkf_traversal (graph_id, status, context)
  select id, 'ready', p_context from wkf_graph where name = p_graph and active
  returning id;
$$;

-- The checkpoint, host side: takes the state the engine handed over and makes
-- the tables say the same thing. Steps are appended, never rewritten -- a
-- trail that could be edited would not be a trail.
--
-- Which is also why a state whose trail is SHORTER than what is stored is
-- refused: it comes from a rewind (Wkf.State.rewind), and saving it here would
-- leave rows the state no longer carries, or erase what happened. A replay
-- goes on a new traversal -- a fork -- and the original keeps its trail.
create or replace function wkf_save_state(p_traversal bigint, p_state jsonb)
returns void
language plpgsql as $$
declare
  v_graph text;
  v_known int;
  v_carried int;
begin
  select g.name into v_graph
  from wkf_traversal t join wkf_graph g on g.id = t.graph_id
  where t.id = p_traversal;

  if v_graph is null then
    raise exception 'no traversal %', p_traversal;
  end if;
  -- A state saved against the wrong traversal would be a trail of somewhere
  -- else, and nothing downstream would notice.
  if v_graph <> (p_state ->> 'graph') then
    raise exception 'traversal % belongs to graph %, and this state to %',
      p_traversal, v_graph, p_state ->> 'graph';
  end if;

  select count(*) into v_known from wkf_traversal_step where traversal_id = p_traversal;
  v_carried := jsonb_array_length(coalesce(p_state -> 'trail', '[]'::jsonb));
  if v_carried < v_known then
    raise exception 'traversal %: the state carries % step(s) and % are already stored; a trail is never shortened -- replay a rewound state on a new traversal (a fork)',
      p_traversal, v_carried, v_known;
  end if;

  update wkf_traversal set
    status       = (p_state ->> 'status')::wkf_traversal_status,
    node         = p_state ->> 'node',
    price        = (p_state ->> 'price')::int,
    visited      = coalesce((p_state ->> 'visited')::int, 0),
    context      = coalesce(p_state -> 'context', 'null'::jsonb),
    reason       = p_state ->> 'reason',
    graph_digest = p_state ->> 'graph_digest',
    pending      = p_state -> 'pending',
    updated_at   = now()
  where id = p_traversal;

  insert into wkf_traversal_step (traversal_id, seq, node, handler, output, failure, attempts)
  select p_traversal, s.ord::int,
         s.step ->> 'node', s.step ->> 'handler',
         coalesce(s.step -> 'output', '{}'::jsonb), s.step ->> 'failure',
         coalesce((s.step ->> 'attempts')::int, 1)
  from jsonb_array_elements(coalesce(p_state -> 'trail', '[]'::jsonb))
       with ordinality as s(step, ord)
  where s.ord > v_known;
end;
$$;

-- The other direction: the state as the engine's reader expects it, rebuilt
-- from the rows. This is what a service feeds to Wkf.Engine.resume.
--
-- Note what is left out rather than written as null: a typed reader is not the
-- same thing as jsonb, and an absent field is not a null one.
create or replace function wkf_traversal_state(p_traversal bigint) returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'graph',   g.name,
    'status',  t.status::text,
    'visited', t.visited,
    'context', t.context,
    'trail', coalesce((
      select jsonb_agg(
        jsonb_build_object('node', s.node, 'handler', s.handler, 'output', s.output)
        || case when s.failure is null then '{}'::jsonb
                else jsonb_build_object('failure', s.failure) end
        || case when s.attempts = 1 then '{}'::jsonb
                else jsonb_build_object('attempts', s.attempts) end
        order by s.seq)
      from wkf_traversal_step s where s.traversal_id = t.id), '[]'::jsonb))
    || case when t.node   is null then '{}'::jsonb else jsonb_build_object('node', t.node) end
    || case when t.price  is null then '{}'::jsonb else jsonb_build_object('price', t.price) end
    || case when t.reason is null then '{}'::jsonb else jsonb_build_object('reason', t.reason) end
    || case when t.graph_digest is null then '{}'::jsonb else jsonb_build_object('graph_digest', t.graph_digest) end
    || case when t.pending is null then '{}'::jsonb else jsonb_build_object('pending', t.pending) end
  from wkf_traversal t join wkf_graph g on g.id = t.graph_id
  where t.id = p_traversal;
$$;
