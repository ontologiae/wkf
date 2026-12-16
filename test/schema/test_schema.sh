#!/bin/bash
# The schema of each lot against a database at the schema of commit c64eb51
# (SPEC-flow-realisation §8.3, EXG-NREG-004, EXG-COMP-008 and 009).
#
#   test/schema/test_schema.sh
#
# Connection: WKF_TEST_PG, a libpq connection string to a database the role may
# create databases from ("dbname=postgres" by default). The script creates its
# own throwaway database and drops it on exit, whatever happens.
set -u
cd "$(dirname "$(readlink -f "$0")")/../.."

WKF_TEST_PG="${WKF_TEST_PG:-dbname=postgres}"
DB="wkf_schema_test_$$"
FAILS=0

fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }
ok() { echo "ok: $*"; }

if ! psql "$WKF_TEST_PG" -XAtqc 'select 1' >/dev/null 2>&1; then
  echo "PostgreSQL is not reachable through WKF_TEST_PG=\"$WKF_TEST_PG\"; nothing was tested" >&2
  exit 1
fi

psql "$WKF_TEST_PG" -XAtqc "create database $DB" || { echo "cannot create database $DB through WKF_TEST_PG=\"$WKF_TEST_PG\"" >&2; exit 1; }
trap 'psql "$WKF_TEST_PG" -XAtqc "drop database if exists $DB" >/dev/null 2>&1' EXIT INT TERM
CONN="$WKF_TEST_PG dbname=$DB"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
q() { psql "$CONN" -XAtq -v ON_ERROR_STOP=1 "$@"; }

eval "$(opam env 2>/dev/null)"
dune build ./test/schema/read_state.exe ./test/schema/read_graph.exe 2>&1 || { echo "the readers do not build" >&2; exit 1; }
READ=_build/default/test/schema/read_state.exe
READ_GRAPH=_build/default/test/schema/read_graph.exe
OLD_SQL=$(mktemp); trap 'rm -f "$OLD_SQL"; psql "$WKF_TEST_PG" -XAtqc "drop database if exists $DB" >/dev/null 2>&1' EXIT INT TERM
git show c64eb51:schema/wkf.sql > "$OLD_SQL"

# 1. the schema of c64eb51, three graphs, two traversals
q -f "$OLD_SQL" >/dev/null || { echo "the schema of c64eb51 does not apply" >&2; exit 1; }
q <<'SQL' >/dev/null
insert into wkf_graph (name, node_budget) values ('one_turn', 20), ('g', 50), ('w', 7);
insert into wkf_node (graph_id, name, handler, config, max_cost, on_failure, is_start, is_terminal)
select g.id, v.name, v.handler, v.config::jsonb, v.max_cost, v.on_failure::wkf_on_failure, v.s, v.t
from wkf_graph g, (values
  ('triage', 'triage', '{"long_form": "study", "short_form": "note", "threshold": 40}', 1, 'stop', true, false),
  ('study', 'work', '{"label": "the long answer"}', 25, 'stop', false, false),
  ('note', 'work', '{"label": "the short answer"}', 8, 'stop', false, false),
  ('polish', 'work', '{"label": "the polish", "fails": true}', 4, 'continue', false, false),
  ('done', 'work', '{"label": "handing it over", "reads": "triage"}', 0, 'stop', false, true)
) as v(name, handler, config, max_cost, on_failure, s, t) where g.name = 'one_turn';
insert into wkf_edge (graph_id, from_node, to_node)
select a.graph_id, a.id, b.id from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'one_turn' and (a.name, b.name) in (('study', 'polish'), ('note', 'polish'), ('polish', 'done'));
insert into wkf_route (graph_id, from_node, to_node)
select a.graph_id, a.id, b.id from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'one_turn' and a.name = 'triage' and b.name in ('study', 'note');

insert into wkf_node (graph_id, name, handler, is_start, is_terminal)
select g.id, v.name, 'scripted', v.s, v.t from wkf_graph g, (values ('a', true, false), ('b', false, true), ('c', false, true)) as v(name, s, t)
where g.name = 'g';
insert into wkf_route (graph_id, from_node, to_node)
select a.graph_id, a.id, b.id from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'g' and a.name = 'a' and b.name in ('b', 'c');
insert into wkf_route (graph_id, from_node, to_node)
select a.graph_id, a.id, null from wkf_node a join wkf_graph g on g.id = a.graph_id where g.name = 'g' and a.name = 'a';

insert into wkf_node (graph_id, name, handler, on_resume, is_start, is_terminal)
select g.id, v.name, 'scripted', v.r::wkf_on_resume, v.s, v.t from wkf_graph g, (values ('x', 'rerun', true, false), ('y', 'fail', false, true), ('z', 'fail', false, true)) as v(name, r, s, t)
where g.name = 'w';
update wkf_node set on_failure = 'divert', failure_target = (select id from wkf_node n2 where n2.name = 'z' and n2.graph_id = wkf_node.graph_id)
where name = 'x' and graph_id = (select id from wkf_graph where name = 'w');
insert into wkf_edge (graph_id, from_node, to_node)
select a.graph_id, a.id, b.id from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'w' and a.name = 'x' and b.name = 'y';
SQL
[ $? -eq 0 ] || { echo "the graphs could not be inserted" >&2; exit 1; }

save_witness_states() { # <traversal id> <witness file>: saves the states of the full scenario
  local id=$1 file=$2 n=0
  while IFS= read -r line; do
    n=$((n + 1))
    echo "select wkf_save_state($id, :'s'::jsonb)" | q -v s="${line#state: }" >/dev/null || return 1
  done < <(awk '/^== scenario full/{on=1; next} /^== /{on=0} on && /^state: /' "$file")
  echo "$n"
}
T1=$(q -c "select wkf_traversal_open('one_turn', '{\"case\": 1}')")
T2=$(q -c "select wkf_traversal_open('g', '{\"case\": 2}')")
N1=$(save_witness_states "$T1" test/temoins/attendus/hand-example-demo.txt) || fail "the states of one_turn are refused by the schema of c64eb51"
N2=$(save_witness_states "$T2" test/temoins/attendus/hand-route-declared-taken.txt) || fail "the states of g are refused by the schema of c64eb51"
ok "schema of c64eb51: 3 graphs, traversals $T1 ($N1 states) and $T2 ($N2 states)"

# 2. what the functions and tables say before
snapshot() {
  q -c "select name, wkf_graph_json(name)::text from wkf_graph order by name"
  q -c "select id, wkf_traversal_state(id)::text from wkf_traversal order by id"
  for t in wkf_graph wkf_node wkf_edge wkf_route wkf_traversal wkf_traversal_step; do
    echo "$t $(q -c "select count(*) from $t")"
  done
}
BEFORE=$(snapshot)

# 3. the schema of this lot, twice
q -f schema/wkf.sql >/dev/null 2>&1 || fail "schema/wkf.sql does not apply on the schema of c64eb51"
q -f schema/wkf.sql >/dev/null 2>&1 || fail "schema/wkf.sql does not apply a second time"
ok "schema/wkf.sql applied twice"

# 4. nothing lost, nothing changed (EXG-COMP-008)
AFTER=$(snapshot)
if [ "$BEFORE" = "$AFTER" ]; then ok "graphs, states and row counts identical after the upgrade"
else fail "the upgrade changed something:"; diff <(echo "$BEFORE") <(echo "$AFTER") >&2; fi
for f in wkf_graph_json wkf_traversal_open wkf_save_state wkf_traversal_state; do
  sig=$(q -c "select string_agg(pg_get_function_identity_arguments(oid), ' | ') from pg_proc where proname = '$f'")
  old=$(grep -c "function $f(" "$OLD_SQL")
  [ "$(q -c "select count(*) from pg_proc where proname = '$f'")" = "1" ] && ok "$f has one signature: ($sig)" || fail "$f has several signatures: $sig"
done

# 5. a state without the new fields, then one with them; both readers read what comes back (EXG-COMP-009)
T3=$(q -c "select wkf_traversal_open('w')")
q -c "select wkf_save_state($T3, '{\"graph\":\"w\",\"status\":\"ready\",\"node\":\"x\"}')" >/dev/null || fail "new wkf_save_state refuses a state without the new fields"
q -c "select wkf_traversal_state($T3)" | $READ >/dev/null || fail "the state without the new fields is not read back"
q -c "select wkf_save_state($T3, '{\"graph\":\"w\",\"status\":\"suspended\",\"node\":\"x\",\"visited\":0,\"reason\":\"an answer\",\"graph_digest\":\"0123456789abcdef0123456789abcdef\",\"pending\":{\"q\":\"?\"}}')" >/dev/null || fail "new wkf_save_state refuses a state with the new fields"
BACK=$(q -c "select wkf_traversal_state($T3)")
echo "$BACK" | grep -q '"graph_digest": "0123456789abcdef0123456789abcdef"' && echo "$BACK" | grep -q '"pending": {"q": "?"}' \
  && ok "graph_digest and pending come back" || fail "graph_digest or pending lost: $BACK"
echo "$BACK" | $READ >/dev/null && ok "read back by both readers" || fail "the state with the new fields is not read by both readers"
q -c "select wkf_save_state($T3, '{\"graph\":\"w\",\"status\":\"ready\",\"node\":\"x\"}')" >/dev/null
BACK=$(q -c "select wkf_traversal_state($T3)")
echo "$BACK" | grep -q 'graph_digest\|pending' && fail "a state without them still carries them: $BACK" || ok "absent again once absent"

# 6. a shortened trail is refused (F0.9)
SHORT=$(q -c "select wkf_save_state($T1, '{\"graph\":\"one_turn\",\"status\":\"ready\",\"node\":\"study\",\"trail\":[{\"node\":\"triage\",\"handler\":\"triage\"}]}')" 2>&1)
if echo "$SHORT" | grep -q "traversal $T1: the state carries 1 step(s) and 4 are already stored"; then ok "a shortened trail is refused: $(echo "$SHORT" | head -1)"
else fail "a shortened trail was not refused as expected: $SHORT"; fi

# 7. the other way round: the functions of c64eb51 on the new schema (going back, §8.5)
q -f "$OLD_SQL" >/dev/null 2>&1 || fail "the schema of c64eb51 does not apply again on top of this lot's"
q -c "select wkf_save_state($T3, '{\"graph\":\"w\",\"status\":\"suspended\",\"node\":\"x\",\"reason\":\"r\",\"graph_digest\":\"ab\",\"pending\":[1]}')" >/dev/null \
  && ok "the wkf_save_state of c64eb51 takes a state with the new fields" || fail "the wkf_save_state of c64eb51 refuses a new state"
q -c "select wkf_traversal_state($T3)" | $READ >/dev/null && ok "and what it gives back is read by both readers" || fail "the old wkf_traversal_state gives back an unreadable state"
q -f schema/wkf.sql >/dev/null 2>&1 || fail "this lot's schema does not apply again after going back"

# 8. lot F1: retry and timeout columns, read back as the engine reads them
ROLLBACK_QUERY=$(awk '/^```sql rollback/{on=1; next} /^```/{on=0} on' CHANGES.md)
[ -n "$ROLLBACK_QUERY" ] && [ -z "$(q -c "$ROLLBACK_QUERY")" ] && ok "the rollback query finds nothing before a graph uses the new settings" \
  || fail "the rollback query is missing, or finds something on old graphs"
q <<'SQL' >/dev/null || fail "the graph with a retry policy could not be inserted"
insert into wkf_graph (name, default_retry_max_attempts, default_retry_initial_ms, default_timeout_ms) values ('r', 3, 10, 900);
insert into wkf_node (graph_id, name, handler, on_resume, is_start, is_terminal, retry_max_attempts, retry_backoff, retry_jitter, timeout_ms)
select g.id, v.name, 'scripted', 'rerun', v.s, v.t, v.m, v.b, v.j, v.tm from wkf_graph g,
  (values ('a', true, false, null::int, null::numeric, null::boolean, null::int), ('b', false, true, 2, 1.5, false, 50)) as v(name, s, t, m, b, j, tm)
where g.name = 'r';
insert into wkf_edge (graph_id, from_node, to_node)
select a.graph_id, a.id, b.id from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'r' and a.name = 'a' and b.name = 'b';
SQL
POL=$(q -c "select wkf_graph_json('r')" | $READ_GRAPH) || fail "wkf_graph_json('r') is not read by the engine"
[ "$POL" = "r: a=3/10/2/128000/true/900 b=2/500/1.5/128000/false/50" ] && ok "policies read back: $POL" || fail "policies read back as: $POL"
for bad in "update wkf_node set retry_max_attempts = 0 where name = 'b'" \
           "update wkf_node set timeout_ms = 0 where name = 'b'" \
           "update wkf_node set retry_backoff = 0.5 where name = 'b'" \
           "update wkf_node set retry_initial_ms = 9000, retry_max_ms = 100 where name = 'b'" \
           "update wkf_node set retry_initial_ms = 10 where name = 'a'" \
           "update wkf_graph set default_retry_max_attempts = null where name = 'r'"; do
  if q -c "$bad" >/dev/null 2>&1; then fail "accepted: $bad"; else ok "refused: $bad"; fi
done
T4=$(q -c "select wkf_traversal_open('r')")
q -c "select wkf_save_state($T4, '{\"graph\":\"r\",\"status\":\"ready\",\"node\":\"b\",\"visited\":1,\"trail\":[{\"node\":\"a\",\"handler\":\"scripted\",\"attempts\":3}]}')" >/dev/null || fail "a step with attempts is refused"
BACK=$(q -c "select wkf_traversal_state($T4)")
echo "$BACK" | grep -q '"attempts": 3' && ok "attempts come back" || fail "attempts lost: $BACK"
echo "$BACK" | $READ >/dev/null && ok "read back by both readers" || fail "a state with attempts is not read by both readers"
GOOD=$(q -c "select wkf_traversal_state($T1)")
echo "$GOOD" | grep -q attempts && fail "attempts written where it is 1: $GOOD" || ok "attempts left out where it is 1"

# 9. going back is still lossless? The query of CHANGES.md (EXG-NREG-005)
if [ -z "$ROLLBACK_QUERY" ]; then fail "CHANGES.md carries no rollback query"
else
  LOSSY=$(q -c "$ROLLBACK_QUERY" | tr '\n' ' ')
  [ "$LOSSY" = "r " ] && ok "the rollback query names the graph that uses the new settings: $LOSSY" || fail "the rollback query says: '$LOSSY'"
fi

# 10. lot F2: loops and max_visits
q <<'SQL' >/dev/null || fail "the graph with a loop could not be inserted"
insert into wkf_graph (name) values ('l');
insert into wkf_node (graph_id, name, handler, is_start, is_terminal, max_visits)
select g.id, v.name, 'scripted', v.s, v.t, v.m from wkf_graph g,
  (values ('a', true, false, 3), ('b', false, false, null::int), ('c', false, true, null::int)) as v(name, s, t, m)
where g.name = 'l';
insert into wkf_edge (graph_id, from_node, to_node, loop)
select a.graph_id, a.id, b.id, false from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id
where g.name = 'l' and a.name = 'a' and b.name = 'b';
insert into wkf_route (graph_id, from_node, to_node, loop)
select a.graph_id, a.id, b.id, v.l from wkf_node a join wkf_node b using (graph_id) join wkf_graph g on g.id = a.graph_id,
  (values ('b', 'a', true), ('b', 'b', true), ('b', 'c', false)) as v(f, t, l)
where g.name = 'l' and a.name = v.f and b.name = v.t;
SQL
LJSON=$(q -c "select wkf_graph_json('l')")
echo "$LJSON" | grep -q '"max_visits": 3' && ok "max_visits comes back" || fail "max_visits lost: $LJSON"
[ "$(echo "$LJSON" | grep -o '"loop": true' | wc -l)" = 2 ] && ok "the two loop routes come back marked, the others unmarked" || fail "loop marks: $LJSON"
echo "$LJSON" | $READ_GRAPH >/dev/null && ok "the graph with loops is read by the engine" || fail "wkf_graph_json('l') is not read by the engine"
q -c "select wkf_graph_json('r')" | grep -q 'loop\|max_visits' && fail "loop or max_visits written on a graph that has none" || ok "nothing written where nothing is declared"
for bad in "update wkf_route set loop = false where from_node = to_node" \
           "update wkf_node set max_visits = 0 where name = 'a' and graph_id = (select id from wkf_graph where name = 'l')"; do
  if q -c "$bad" >/dev/null 2>&1; then fail "accepted: $bad"; else ok "refused: $bad"; fi
done
LOSSY=$(q -c "$ROLLBACK_QUERY" | tr '\n' ' ')
[ "$LOSSY" = "l r " ] && ok "the rollback query names both graphs: $LOSSY" || fail "the rollback query says, after lot F2: '$LOSSY'"

if [ "$FAILS" -gt 0 ]; then echo "$FAILS failure(s)" >&2; exit 1; fi
echo "schema: all checks passed"
