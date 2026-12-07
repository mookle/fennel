#!/usr/bin/env bash
# Acceptance test for task 006-compose-rabbitmq: compose.yaml runs RabbitMQ as
# one service, rabbitmq, which loads its topology from a definitions file at
# start. It starts rabbitmq with `docker compose up` and never runs
# `docker compose down`, removes volumes, restarts a service or purges a
# queue, because the developer's own stack may be running. It never gets
# messages from a service queue or counts them, because a service may consume
# them. It observes what reaches fennel.events through test queues it
# declares, binds and deletes itself, so it passes whether or not anything
# consumes the service queues. The messages it publishes also reach the
# service queues through their bindings, and it leaves them there.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

# The passwords sit in a comment beside the rabbitmq service in compose.yaml.
DEV_USER="dev"
DEV_PASSWORD="dev-password"
SERVICES="cart order product"
QUEUES="order.purchase.submitted product.order.accepted"
# ROUTES pairs each routing key with the queue its event is bound to.
ROUTES="purchase.submitted:order.purchase.submitted order.accepted:product.order.accepted"
EXCHANGE="fennel.events"
failed=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; failed=1; }

# Each tree runs its own Compose project, named after its folder, and may
# publish on host ports Docker picks, so the test finds the project and each
# URL at run time and never hardcodes them (tests/acceptance/README.md).
PROJECT=$(docker compose config --format json 2>/dev/null | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])')
[ -n "$PROJECT" ] || { fail "setup: docker compose config gives no project name"; exit 1; }
# service_url SERVICE PORT prints the URL at which the host reaches container
# port PORT of SERVICE, or nothing when SERVICE is not running.
service_url() {
  local addr
  addr=$(docker compose port "$1" "$2" 2>/dev/null | tr -d '\r')
  [ -n "$addr" ] && echo "http://$addr"
}
# port_var_unset VAR succeeds when VAR is unset where Compose reads it, in the
# shell and in .env, so its service publishes on its default host port.
port_var_unset() { ! docker compose config --environment 2>/dev/null | grep -q "^$1="; }

TMP=$(mktemp -d)
# cleanup deletes the run's test queues, and fails the test if one remains.
cleanup() {
  local code=$?
  delete_test_queues || code=1
  rm -rf "$TMP"
  exit "$code"
}
trap cleanup EXIT

# A marker unique to this run, so the test knows its own messages.
MARKER="acceptance-006-$$-$(date +%s%N)"

# api METHOD PATH [BODY] calls the management API as dev. It writes the body
# to $TMP/api.out and prints the HTTP status.
api() {
  local method=$1 path=$2 body=${3-}
  if [ -n "$body" ]; then
    curl -s -o "$TMP/api.out" -w '%{http_code}' --max-time 10 -u "$DEV_USER:$DEV_PASSWORD" \
      -X "$method" -H 'Content-Type: application/json' --data-binary "$body" "$API$path" || true
  else
    curl -s -o "$TMP/api.out" -w '%{http_code}' --max-time 10 -u "$DEV_USER:$DEV_PASSWORD" \
      -X "$method" "$API$path" || true
  fi
}

# json EXPR evaluates a Python expression over the JSON in $TMP/api.out,
# bound to j, and prints the result. It exits 1 when the expression is false.
json() {
  python3 -I -c '
import json, sys
j = json.load(open(sys.argv[1]))
r = eval(sys.argv[2])
if r is False:
    sys.exit(1)
if r is not True:
    sys.stdout.write(str(r))
' "$TMP/api.out" "$1"
}

# Test queues. The test observes what reaches $EXCHANGE through queues of its
# own, never through the service queues, because a service may consume those
# (tests/acceptance/README.md). The name of each test queue starts with test.
# and RUN_ID, which is unique to the run. A test queue is classic, and its
# x-expires has the broker delete it once it has gone unused for 5 minutes, so
# it goes even when the test is killed before its cleanup. It is durable
# because RabbitMQ 4 refuses a queue that is neither durable nor exclusive, and
# the management API cannot declare an exclusive queue.
RUN_ID="006-$$-$(date +%s%N)"
TEST_QUEUE_PREFIX="test.$RUN_ID."
TEST_QUEUES=()

# test_queue NAME KEY declares the test queue $TEST_QUEUE_PREFIX$NAME, binds it
# to $EXCHANGE with routing key KEY, and sets TEST_QUEUE to its name. It
# returns non-zero, with the reason on stderr, when the broker refuses either
# step. It runs in this shell, not a subshell, so the cleanup sees every test
# queue it declares.
test_queue() {
  local q="$TEST_QUEUE_PREFIX$1" key=$2 status
  TEST_QUEUES+=("$q")
  status=$(api PUT "/queues/%2F/$q" '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"classic","x-expires":300000}}')
  case $status in
    201 | 204) ;;
    *) echo "declaring $q gave status $status: $(head -c 300 "$TMP/api.out")" >&2; return 1 ;;
  esac
  status=$(api POST "/bindings/%2F/e/$EXCHANGE/q/$q" "{\"routing_key\":\"$key\",\"arguments\":{}}")
  if [ "$status" != "201" ]; then
    echo "binding $q with routing key $key gave status $status: $(head -c 300 "$TMP/api.out")" >&2
    return 1
  fi
  TEST_QUEUE=$q
}

# take_test QUEUE OUT takes every message off the test queue QUEUE, up to 100,
# removing them, and writes the JSON array to OUT. It prints the HTTP status.
take_test() {
  local status
  status=$(api POST "/queues/%2F/$1/get" '{"count":100,"ackmode":"ack_requeue_false","encoding":"auto"}')
  if [ "$status" = "200" ]; then cp "$TMP/api.out" "$2"; else echo '[]' >"$2"; fi
  echo "$status"
}

# delete_test_queues deletes every test queue the run declared, then lists the
# broker's queues. It returns non-zero, naming them, when a queue whose name
# starts with $TEST_QUEUE_PREFIX remains, or when the broker gives no list.
delete_test_queues() {
  local q status left
  [ "${#TEST_QUEUES[@]}" -gt 0 ] || return 0
  for q in "${TEST_QUEUES[@]}"; do api DELETE "/queues/%2F/$q" >/dev/null; done
  status=$(api GET "/queues/%2F?columns=name")
  if [ "$status" != "200" ]; then
    echo "  FAIL: teardown: listing the queues gave status $status, so the test cannot show its test queues are gone"
    return 1
  fi
  left=$(json "' '.join(q['name'] for q in j if q['name'].startswith('$TEST_QUEUE_PREFIX'))")
  if [ -n "$left" ]; then
    echo "  FAIL: teardown: the test queues $left remain"
    return 1
  fi
  TEST_QUEUES=()
}

# Outcome 1
echo "Outcome 1: docker compose up -d --wait rabbitmq exits 0, and rabbitmq reports healthy."
up=0
API=""
if docker compose up -d --wait rabbitmq >"$TMP/up.out" 2>&1; then
  pass "docker compose up -d --wait rabbitmq exited 0"
  up=1
  API="$(service_url rabbitmq 15672)/api"
else
  fail "docker compose up -d --wait rabbitmq exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi
health=$(docker inspect --format '{{.State.Health.Status}}' "$(docker compose ps -q rabbitmq 2>/dev/null)" 2>/dev/null || true)
if [ "$health" = "healthy" ]; then
  pass "rabbitmq reports healthy"
else
  fail "rabbitmq reports '$health', want healthy"
fi

# Outcome 2
echo "Outcome 2: GET /api/overview on the management API returns 200."
status=000
deadline=$((SECONDS + 30))
while [ "$SECONDS" -lt "$deadline" ]; do
  status=$(api GET /overview)
  [ "$status" = "200" ] && break
  sleep 1
done
if [ "$status" = "200" ]; then
  pass "200"
else
  fail "status $status within 30 seconds, want 200"
fi

# Outcome 3
echo "Outcome 3: the only published port of rabbitmq is container port 15672, on host 127.0.0.1 and host port 15672, the default, and nothing publishes 5672."
# Since task 013 the host port follows FENNEL_RABBITMQ_HOST_PORT, so the check
# proves the host IP and the container port always, and the host port 15672
# only when the variable is unset and the port is the default.
if port_var_unset FENNEL_RABBITMQ_HOST_PORT; then
  want_published=15672
else
  want_published=""
fi
if docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  if python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
want_published = sys.argv[2]
svcs = c.get("services", {})
svc = svcs.get("rabbitmq")
if svc is None:
    print("service rabbitmq is absent"); sys.exit(1)
ports = svc.get("ports") or []
want = [{"target": 15672, "host_ip": "127.0.0.1"}]
got = [{k: p.get(k) for k in ("target", "host_ip")} for p in ports]
if got != want:
    print("rabbitmq publishes %r, want %r" % (got, want)); sys.exit(1)
if want_published and ports[0].get("published") != want_published:
    print("rabbitmq publishes on host port %r, want %r" % (ports[0].get("published"), want_published)); sys.exit(1)
for name, s in svcs.items():
    for p in s.get("ports") or []:
        if p.get("published") == "5672" or (name == "rabbitmq" and p.get("target") == 5672):
            print("%s publishes %r" % (name, p)); sys.exit(1)
' "$TMP/config.json" "$want_published" >"$TMP/ports.out" 2>&1; then
    pass "only 127.0.0.1:${want_published:-<port>} -> 15672"
  else
    fail "$(cat "$TMP/ports.out")"
  fi
else
  fail "docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
fi

# Outcome 4
echo "Outcome 4: the vhost holds an exchange $EXCHANGE of type topic, durable and not auto_delete."
status=$(api GET "/exchanges/%2F/$EXCHANGE")
if [ "$status" = "200" ] && json 'j["type"] == "topic" and j["durable"] is True and j["auto_delete"] is False'; then
  pass "$EXCHANGE is a durable topic exchange, not auto_delete"
else
  fail "status $status: $(head -c 500 "$TMP/api.out")"
fi

# Outcomes 5 and 6
n=5
for q in $QUEUES; do
  echo "Outcome $n: the vhost holds a queue $q, durable, with x-queue-type quorum."
  status=$(api GET "/queues/%2F/$q")
  if [ "$status" = "200" ] && json 'j["durable"] is True and j["arguments"].get("x-queue-type") == "quorum"'; then
    pass "$q is a durable quorum queue"
  else
    fail "status $status: $(head -c 500 "$TMP/api.out")"
  fi
  n=$((n + 1))
done

# Outcomes 7 and 8
# The test proves each line in two parts, and never reads the service queue,
# which a service may consume. The first part shows that $EXCHANGE binds the
# service queue with the routing key and with no other key. The second shows
# that a message published with that key reaches a test queue bound with the
# key, and not a test queue bound with the other key. Together they show that
# the message reaches the service queue, and not the other one. Another
# publisher may route messages to a test queue too, so the test looks for its
# own message by its marker.
n=7
for route in $ROUTES; do
  key=${route%%:*}
  queue=${route#*:}
  other=$(for q in $QUEUES; do [ "$q" != "$queue" ] && echo "$q"; done)
  other_key=$(for r in $ROUTES; do [ "${r%%:*}" != "$key" ] && echo "${r%%:*}"; done)
  echo "Outcome $n: a message published to $EXCHANGE with routing key $key arrives in $queue, and not in $other."
  status=$(api GET "/queues/%2F/$queue/bindings")
  if [ "$status" = "200" ] && json "[b['routing_key'] for b in j if b['source'] == '$EXCHANGE'] == ['$key']"; then
    pass "$EXCHANGE binds $queue with routing key $key and no other key"
  else
    fail "bindings of $queue: status $status: $(head -c 500 "$TMP/api.out")"
  fi
  if ! test_queue "outcome-$n.match" "$key" 2>"$TMP/tq.err"; then
    fail "setup: $(cat "$TMP/tq.err")"
    n=$((n + 1))
    continue
  fi
  match=$TEST_QUEUE
  if ! test_queue "outcome-$n.other" "$other_key" 2>"$TMP/tq.err"; then
    fail "setup: $(cat "$TMP/tq.err")"
    n=$((n + 1))
    continue
  fi
  nomatch=$TEST_QUEUE
  n=$((n + 1))
  body=$(python3 -I -c 'import json, sys; print(json.dumps({"properties": {}, "routing_key": sys.argv[1], "payload": sys.argv[2], "payload_encoding": "string"}))' "$key" "$MARKER-$key")
  status=$(api POST "/exchanges/%2F/$EXCHANGE/publish" "$body")
  if [ "$status" = "200" ] && json 'j.get("routed") is True'; then
    pass "published with routing key $key, and the broker routed it"
  else
    fail "publish: status $status: $(head -c 500 "$TMP/api.out")"
  fi
  status=$(take_test "$match" "$TMP/match.taken")
  if [ "$status" = "200" ] && json "[m['payload'] for m in j].count('$MARKER-$key') == 1"; then
    pass "the test queue bound with $key holds the message once"
  else
    fail "the test queue bound with $key: status $status: $(head -c 500 "$TMP/match.taken")"
  fi
  status=$(take_test "$nomatch" "$TMP/nomatch.taken")
  if [ "$status" = "200" ] && json "'$MARKER-$key' not in [m['payload'] for m in j]"; then
    pass "the test queue bound with $other_key does not hold the message"
  else
    fail "the test queue bound with $other_key: status $status: $(head -c 500 "$TMP/nomatch.taken")"
  fi
done

# Outcome 9
echo "Outcome 9: the broker's users are exactly cart, order, product and dev, with no guest."
status=$(api GET /users)
if [ "$status" = "200" ] && got=$(json 'sorted(u["name"] for u in j) == ["cart", "dev", "order", "product"]'); then
  pass "users are cart, dev, order and product"
else
  fail "status $status: users are $(json 'sorted(u["name"] for u in j)' 2>/dev/null || head -c 500 "$TMP/api.out")"
fi

# authenticates USER PASSWORD checks that rabbitmqctl authenticate_user
# succeeds in the container.
authenticates() {
  if docker compose exec -T rabbitmq rabbitmqctl -q authenticate_user "$1" "$2" >"$TMP/auth.out" 2>&1; then
    pass "$1 authenticates"
  else
    fail "$1 does not authenticate: $(tr -d '\r' <"$TMP/auth.out" | head -c 500)"
  fi
}

# Outcome 10
echo "Outcome 10: each of cart, order and product authenticates with its password."
for u in $SERVICES; do
  authenticates "$u" "$u-password"
done

# Outcome 11
echo "Outcome 11: each of cart, order and product has configure, write and read .* on the vhost, and no tags."
for u in $SERVICES; do
  status=$(api GET "/permissions/%2F/$u")
  if [ "$status" = "200" ] && json 'j["configure"] == ".*" and j["write"] == ".*" and j["read"] == ".*"'; then
    pass "$u has .* for configure, write and read"
  else
    fail "$u permissions: status $status: $(head -c 500 "$TMP/api.out")"
  fi
  status=$(api GET "/users/$u")
  if [ "$status" = "200" ] && json 'j["tags"] in ([], "")'; then
    pass "$u has no tags"
  else
    fail "$u: status $status: $(head -c 500 "$TMP/api.out")"
  fi
done

# Outcome 12
echo "Outcome 12: dev has the administrator tag, and authenticates with its password."
status=$(api GET "/users/$DEV_USER")
if [ "$status" = "200" ] && json '"administrator" in j["tags"]'; then
  pass "dev has the administrator tag"
else
  fail "dev: status $status: $(head -c 500 "$TMP/api.out")"
fi
authenticates "$DEV_USER" "$DEV_PASSWORD"

# Outcome 13
echo "Outcome 13: neither queue holds a message that the test published."
# The test never takes from a service queue, so it cannot take back the
# messages it publishes there, and a service may consume them first. It proves
# the line for the queues it reads, its test queues: it deletes them, and shows
# that the broker holds none of them. The cleanup does the same on every exit.
if [ "$up" = 1 ]; then
  if delete_test_queues; then
    pass "no test queue from the run remains"
  else
    failed=1
  fi
else
  fail "rabbitmq is not up"
fi

exit "$failed"
