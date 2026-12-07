#!/usr/bin/env bash
# Acceptance test for task 010-order-consumes-purchase-submitted: order
# consumes purchase.submitted from order.purchase.submitted, and for each
# valid message publishes two fixed order.accepted messages to fennel.events,
# one for each shop of cart's fixed Purchase, each with the incoming
# data.purchase_id. It rejects any other message without requeue, so the
# broker dead-letters it.
#
# It starts what it needs with `docker compose up` and never runs
# `docker compose down`, removes volumes, or stops, restarts or reconfigures a
# Compose service, because the developer's own stack may be running. It never
# gets, counts or purges messages in a service queue or a dead-letter queue.
# It observes the broker through test queues it declares, binds and deletes
# itself (tests/acceptance/README.md). Lines 16 to 18 run the built order
# image with `docker run` on the project's network, and remove the containers
# afterwards. A malformed message it publishes stays in
# order.purchase.submitted.dead-letter, and the order.accepted messages order
# publishes build up in product.order.accepted until a service consumes them.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

CART_ID="019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80"
EXCHANGE="fennel.events"
DLX="fennel.dead-letter"
QUEUE="order.purchase.submitted"
# The passwords sit in a comment beside the rabbitmq service in compose.yaml.
DEV_USER="dev"
DEV_PASSWORD="dev-password"
ORDER_PASSWORD="order-password"
failed=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; failed=1; }

# Each tree runs its own Compose project, named after its folder, and may
# publish on host ports Docker picks, so the test finds the project and each
# URL at run time and never hardcodes them (tests/acceptance/README.md).
PROJECT=$(docker compose config --format json 2>/dev/null | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])')
[ -n "$PROJECT" ] || { fail "setup: docker compose config gives no project name"; exit 1; }
NETWORK="${PROJECT}_default"
# image SERVICE prints the name of the image Compose builds for SERVICE.
image() { echo "$PROJECT-$1"; }
# service_url SERVICE PORT prints the URL at which the host reaches container
# port PORT of SERVICE, or nothing when SERVICE is not running.
service_url() {
  local addr
  addr=$(docker compose port "$1" "$2" 2>/dev/null | tr -d '\r')
  [ -n "$addr" ] && echo "http://$addr"
}
IMAGE=$(image order)

TMP=$(mktemp -d)
CONTAINERS=()
# cleanup removes the containers the test started and deletes the run's test
# queues, and fails the test if a test queue remains.
cleanup() {
  local code=$?
  for c in "${CONTAINERS[@]}"; do docker rm -f "$c" >/dev/null 2>&1 || true; done
  delete_test_queues || code=1
  rm -rf "$TMP"
  exit "$code"
}
trap cleanup EXIT

# The resolved config, for the URLs order uses.
if ! docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  fail "setup: docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
  echo '{}' >"$TMP/config.json"
fi
# order_env NAME prints the value Compose gives order for NAME.
order_env() {
  python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
env = (c.get("services", {}).get("order") or {}).get("environment") or {}
v = env.get(sys.argv[2])
sys.stdout.write(v if isinstance(v, str) else "")
' "$TMP/config.json" "$1"
}
ORDER_DSN=$(order_env FENNEL_ORDER_DSN)
AMQP_URL=$(order_env FENNEL_ORDER_AMQP_URL)
[ -n "$ORDER_DSN" ] || fail "setup: compose.yaml gives order no FENNEL_ORDER_DSN"
[ -n "$AMQP_URL" ] || fail "setup: compose.yaml gives order no FENNEL_ORDER_AMQP_URL"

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

# Test queues. The test observes what reaches $EXCHANGE and $DLX through
# queues of its own, never through the service queues, because a service may
# consume those (tests/acceptance/README.md). The name of each test queue
# starts with test. and RUN_ID, which is unique to the run. A test queue is
# classic, and its x-expires has the broker delete it once it has gone unused
# for 5 minutes, so it goes even when the test is killed before its cleanup.
# It is durable because RabbitMQ 4 refuses a queue that is neither durable nor
# exclusive, and the management API cannot declare an exclusive queue.
RUN_ID="010-$$-$(date +%s%N)"
TEST_QUEUE_PREFIX="test.$RUN_ID."
TEST_QUEUES=()

# test_queue NAME KEY [SOURCE] declares the test queue $TEST_QUEUE_PREFIX$NAME,
# binds it to the exchange SOURCE, $EXCHANGE by default, with routing key KEY,
# and sets TEST_QUEUE to its name. It returns non-zero, with the reason on
# stderr, when the broker refuses either step. It runs in this shell, not a
# subshell, so the cleanup sees every test queue it declares.
test_queue() {
  local q="$TEST_QUEUE_PREFIX$1" key=$2 source=${3:-$EXCHANGE} status
  TEST_QUEUES+=("$q")
  status=$(api PUT "/queues/%2F/$q" '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"classic","x-expires":300000}}')
  case $status in
    201 | 204) ;;
    *) echo "declaring $q gave status $status: $(head -c 300 "$TMP/api.out")" >&2; return 1 ;;
  esac
  status=$(api POST "/bindings/%2F/e/$source/q/$q" "{\"routing_key\":\"$key\",\"arguments\":{}}")
  if [ "$status" != "201" ]; then
    echo "binding $q to $source with routing key $key gave status $status: $(head -c 300 "$TMP/api.out")" >&2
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

# uuidv7 prints a fresh lowercase UUIDv7.
uuidv7() {
  python3 -I -c '
import os, time
b = bytearray(int(time.time() * 1000).to_bytes(6, "big") + os.urandom(10))
b[6] = (b[6] & 0x0F) | 0x70
b[8] = (b[8] & 0x3F) | 0x80
h = b.hex()
print("%s-%s-%s-%s-%s" % (h[:8], h[8:12], h[12:16], h[16:20], h[20:]))
'
}

# publish KEY PAYLOAD publishes PAYLOAD to $EXCHANGE with routing key KEY, as
# persistent JSON, through the management API. It succeeds when the broker
# routed the message.
publish() {
  local body status
  body=$(python3 -I -c '
import json, sys
print(json.dumps({
    "properties": {"delivery_mode": 2, "content_type": "application/json"},
    "routing_key": sys.argv[1],
    "payload": sys.argv[2],
    "payload_encoding": "string",
}))' "$1" "$2")
  status=$(api POST "/exchanges/%2F/$EXCHANGE/publish" "$body")
  [ "$status" = "200" ] && json 'j.get("routed") is True'
}

# valid_message ID PURCHASE_ID prints a valid purchase.submitted envelope.
valid_message() {
  python3 -I -c '
import json, sys
from datetime import datetime, timezone
print(json.dumps({
    "id": sys.argv[1],
    "type": "purchase.submitted",
    "occurred_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "version": 1,
    "data": {"purchase_id": sys.argv[2], "lines": []},
}))' "$1" "$2"
}

# The order.accepted messages the run has taken off its test queue, all in one
# file, since each take removes them.
ACCEPTED="$TMP/accepted.json"
echo '[]' >"$ACCEPTED"

# take_accepted takes every message off the order.accepted test queue and
# adds them to $ACCEPTED.
take_accepted() {
  local status
  status=$(take_test "$TQ_ACCEPTED" "$TMP/accepted.take")
  [ "$status" = "200" ] || { echo "taking from $TQ_ACCEPTED gave status $status" >&2; return 1; }
  python3 -I -c '
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
json.dump(a + b, open(sys.argv[1], "w"))
' "$ACCEPTED" "$TMP/accepted.take"
}

# accepted_for PURCHASE_ID OUT writes the order.accepted messages taken so far
# whose data.purchase_id is PURCHASE_ID to OUT, and prints how many there are.
accepted_for() {
  python3 -I -c '
import json, sys
def pid(m):
    try:
        return json.loads(m["payload"])["data"]["purchase_id"]
    except Exception:
        return None
ms = [m for m in json.load(open(sys.argv[1])) if pid(m) == sys.argv[2]]
json.dump(ms, open(sys.argv[3], "w"))
print(len(ms))
' "$ACCEPTED" "$1" "$2"
}

# wait_accepted PURCHASE_ID WANT OUT takes from the order.accepted test queue
# for up to 30 seconds, until WANT messages for PURCHASE_ID have arrived, and
# leaves them in OUT. It succeeds when they arrive.
wait_accepted() {
  local deadline=$((SECONDS + 30)) n
  while :; do
    take_accepted || true
    n=$(accepted_for "$1" "$3")
    [ "$n" -ge "$2" ] && return 0
    [ "$SECONDS" -ge "$deadline" ] && return 1
    sleep 0.5
  done
}

# container_ip NAME prints the address of the container NAME on $NETWORK.
container_ip() {
  docker inspect -f "{{(index .NetworkSettings.Networks \"$NETWORK\").IPAddress}}" "$1" 2>/dev/null
}

# connections_from IP prints the names of the broker connections from IP, one
# per line.
connections_from() {
  api GET /connections >/dev/null
  python3 -I -c '
import json, sys
for c in json.load(open(sys.argv[1])):
    if c.get("peer_host") == sys.argv[2]:
        print(c["name"])
' "$TMP/api.out" "$1" 2>/dev/null
}

# order_consumers IP prints how many consumers on $QUEUE the broker lists for
# channels from IP.
order_consumers() {
  api GET /consumers/%2F >/dev/null
  python3 -I -c '
import json, sys
print(sum(1 for c in json.load(open(sys.argv[1]))
          if (c.get("queue") or {}).get("name") == sys.argv[2]
          and (c.get("channel_details") or {}).get("peer_host") == sys.argv[3]))
' "$TMP/api.out" "$QUEUE" "$1" 2>/dev/null || echo 0
}

# free_port prints a loopback port that nothing listens on.
free_port() {
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# wait_healthz BASE_URL waits up to 60 seconds for a 200 from BASE_URL/healthz.
wait_healthz() {
  local status=000 deadline=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$1/healthz" || true)
    [ "$status" = "200" ] && return 0
    sleep 1
  done
  return 1
}

# run_order NAME AMQP_URL starts the order image detached on $NETWORK, with
# order-db as its database and the given AMQP URL, published on a free
# loopback port, and waits for /healthz. It sets ORDER_NAME to the container
# name, and returns non-zero if the container does not answer in time. It runs
# in this shell, not a subshell, so the cleanup sees every container it
# starts.
run_order() {
  local name=$1 url=$2
  local port; port=$(free_port)
  ORDER_NAME="$PROJECT-acc-010-$name-$$"
  CONTAINERS+=("$ORDER_NAME")
  if ! docker run -d --name "$ORDER_NAME" --network "$NETWORK" -p "127.0.0.1:$port:4001" \
    -e "FENNEL_ORDER_DSN=$ORDER_DSN" -e "FENNEL_ORDER_AMQP_URL=$url" "$IMAGE" >"$TMP/$name.run" 2>&1; then
    echo "docker run failed: $(tail -n 5 "$TMP/$name.run")" >&2
    return 1
  fi
  if ! wait_healthz "http://127.0.0.1:$port"; then
    echo "no 200 from /healthz within 60 seconds; logs: $(docker logs "$ORDER_NAME" 2>&1 | tail -n 10)" >&2
    return 1
  fi
}

# count_log TEXT... prints how many lines of the log on stdin hold every TEXT.
count_log() {
  python3 -I -c '
import sys
print(sum(1 for l in sys.stdin if all(t in l for t in sys.argv[1:])))
' "$@"
}

echo "Setup: docker compose build cart order, so the images are current."
if ! docker compose build cart order >"$TMP/build.out" 2>&1; then
  fail "setup: docker compose build cart order exited non-zero:"
  tail -n 20 "$TMP/build.out" | sed 's/^/    /'
fi

# Outcome 1
echo "Outcome 1: with docker compose up -d --wait rabbitmq order, order holds one consumer on $QUEUE."
stack_up=0
API=""
if docker compose up -d --wait rabbitmq order >"$TMP/up.out" 2>&1; then
  stack_up=1
  API="$(service_url rabbitmq 15672)/api"
  pass "docker compose up -d --wait rabbitmq order exited 0"
else
  fail "setup: docker compose up -d --wait rabbitmq order exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi
ORDER_CONTAINER=$(docker compose ps -q order 2>/dev/null)
ORDER_IP=$(container_ip "$ORDER_CONTAINER")
if [ "$stack_up" = 1 ] && [ -n "$ORDER_IP" ]; then
  # order connects in the background, and the management API lists a
  # consumer a few seconds after it subscribes.
  deadline=$((SECONDS + 30))
  while :; do
    consumers=$(order_consumers "$ORDER_IP")
    [ "$consumers" = "1" ] && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
  if [ "$consumers" = "1" ]; then
    pass "the broker lists one consumer on $QUEUE from order ($ORDER_IP)"
  else
    fail "the broker lists $consumers consumers on $QUEUE from order ($ORDER_IP) after 30 seconds, want 1"
  fi
else
  fail "the stack is not up, or order has no address on $NETWORK"
fi

echo "Setup: declare a test queue bound to $EXCHANGE with routing key order.accepted, and one bound to $DLX with routing key $QUEUE."
queues_ok=0
if [ "$stack_up" != 1 ]; then
  fail "setup: the stack is not up, so the test declares no test queue"
elif test_queue accepted order.accepted 2>"$TMP/tq.err" && TQ_ACCEPTED=$TEST_QUEUE \
  && test_queue dead "$QUEUE" "$DLX" 2>>"$TMP/tq.err" && TQ_DEAD=$TEST_QUEUE; then
  queues_ok=1
else
  fail "setup: $(cat "$TMP/tq.err")"
fi

# Outcomes 2 to 10
PURCHASE_ID=$(uuidv7)
EVENT_ID=$(uuidv7)
echo "Outcome 2: a valid message published to $EXCHANGE with routing key purchase.submitted leads to exactly two order.accepted messages with its purchase_id ($PURCHASE_ID)."
published=0
if [ "$queues_ok" = 1 ]; then
  python3 -I -c 'import time; print(repr(time.time()))' >"$TMP/valid.start"
  if publish purchase.submitted "$(valid_message "$EVENT_ID" "$PURCHASE_ID")"; then
    published=1
    if wait_accepted "$PURCHASE_ID" 2 "$TMP/valid.taken"; then
      # Any third message would come with the two, since order publishes both
      # before the broker confirms either; the test still waits a little.
      sleep 2
      take_accepted || true
      n=$(accepted_for "$PURCHASE_ID" "$TMP/valid.taken")
      if [ "$n" = "2" ]; then
        pass "the test queue received exactly two order.accepted messages with the purchase_id"
      else
        fail "the test queue received $n order.accepted messages with the purchase_id, want 2"
      fi
    else
      fail "the test queue received $(accepted_for "$PURCHASE_ID" "$TMP/valid.taken") order.accepted messages with the purchase_id within 30 seconds, want 2"
    fi
  else
    fail "publish of the valid message: $(head -c 300 "$TMP/api.out")"
  fi
else
  fail "the stack is not up, or the test queues were not declared"
fi
[ -f "$TMP/valid.taken" ] || echo '[]' >"$TMP/valid.taken"

echo "Outcomes 3 to 10: the two messages' shops, purchase_id, order_ids, lines, envelopes, properties, exchange and routing key."
# Line 7 is checked against the schema in contracts/events.md by the unit
# tests in apps/order; the host has no JSON Schema library, so this test
# checks the fields the schema requires.
python3 -I - "$TMP/valid.taken" "$(cat "$TMP/valid.start" 2>/dev/null || echo 0)" "$PURCHASE_ID" <<'PY'
import json, re, sys
from datetime import datetime, timezone

taken, start, purchase_id = sys.argv[1], float(sys.argv[2]), sys.argv[3]
failed = False

def check(outcome, ok, what):
    global failed
    print(("  ok: " if ok else "  FAIL: ") + "line %s: %s" % (outcome, what))
    failed = failed or not ok

messages = json.load(open(taken))
if len(messages) != 2:
    check("3-10", False, "have %d messages to check, want 2" % len(messages))
    sys.exit(1)

uuidv7 = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
rfc3339_utc = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$")

def seconds(value):
    # Whole seconds, so a timestamp order writes in whole seconds still
    # compares as no earlier than the start.
    return datetime.strptime(value[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp()

envelopes = []
for m in messages:
    try:
        envelopes.append(json.loads(m.get("payload", "")))
    except ValueError:
        check(8, False, "payload is not JSON: %r" % m.get("payload", "")[:300])
        sys.exit(1)

datas = [e.get("data") or {} for e in envelopes]
by_shop = {d.get("shop_id"): d for d in datas}
check(3, sorted(by_shop) == ["shop_42", "shop_7"], "the shops are %r, want shop_42 and shop_7" % sorted(map(str, by_shop)))
for d in datas:
    check(4, d.get("purchase_id") == purchase_id, "data.purchase_id is %r, want %r" % (d.get("purchase_id"), purchase_id))
order_ids = [d.get("order_id") for d in datas]
check(5, len(set(order_ids)) == 2, "the order_ids %r differ" % order_ids)
for oid in order_ids:
    check(5, isinstance(oid, str) and bool(uuidv7.match(oid)), "order_id %r is a lowercase UUIDv7" % oid)
check(6, (by_shop.get("shop_42") or {}).get("lines") == [{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1}],
      "shop_42 lines are %r" % (by_shop.get("shop_42") or {}).get("lines"))
check(6, (by_shop.get("shop_7") or {}).get("lines") == [{"sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7", "quantity": 2}],
      "shop_7 lines are %r" % (by_shop.get("shop_7") or {}).get("lines"))
for d in datas:
    want = ["accepted_at", "lines", "order_id", "purchase_id", "shop_id"]
    check(7, all(k in d for k in want) and isinstance(d.get("shop_id"), str) and len(d.get("lines") or []) >= 1
          and all(isinstance(l.get("quantity"), int) and l.get("quantity") >= 1 for l in d.get("lines") or []),
          "data holds the fields the order.accepted schema requires: %r" % sorted(d))

for e in envelopes:
    check(8, isinstance(e, dict) and sorted(e) == ["data", "id", "occurred_at", "type", "version"], "envelope fields are %r" % sorted(e))
    check(8, isinstance(e.get("id"), str) and bool(uuidv7.match(e["id"])), "id %r is a lowercase UUIDv7" % e.get("id"))
    check(8, e.get("type") == "order.accepted", "type is %r" % e.get("type"))
    check(8, e.get("version") == 1 and type(e.get("version")) is int, "version is %r, want 1" % e.get("version"))
    occurred = e.get("occurred_at")
    check(8, isinstance(occurred, str) and bool(rfc3339_utc.match(occurred)), "occurred_at %r is an RFC 3339 UTC timestamp" % occurred)
    accepted = (e.get("data") or {}).get("accepted_at")
    if isinstance(accepted, str) and rfc3339_utc.match(accepted):
        check(8, seconds(accepted) >= int(start), "accepted_at %s is no earlier than the publish at %.3f" % (accepted, start))
    else:
        check(8, False, "accepted_at %r is an RFC 3339 UTC timestamp" % accepted)
ids = [e.get("id") for e in envelopes]
check(8, len(set(ids)) == 2, "the envelope ids %r differ" % ids)

for m, e in zip(messages, envelopes):
    p = m.get("properties", {})
    check(9, p.get("delivery_mode") == 2, "delivery_mode is %r, want 2" % p.get("delivery_mode"))
    check(9, p.get("content_type") == "application/json", "content_type is %r" % p.get("content_type"))
    check(9, p.get("type") == "order.accepted", "type property is %r" % p.get("type"))
    check(9, p.get("message_id") == e.get("id"), "message_id is %r, envelope id is %r" % (p.get("message_id"), e.get("id")))
    check(10, m.get("exchange") == "fennel.events", "exchange is %r" % m.get("exchange"))
    check(10, m.get("routing_key") == "order.accepted", "routing key is %r" % m.get("routing_key"))

sys.exit(1 if failed else 0)
PY
[ $? -eq 0 ] || failed=1

echo "Outcome 11: order acks a valid message once the broker has confirmed both order.accepted messages."
echo "  (proved by the unit tests in apps/order, test/order/consumer_test.exs; the running broker cannot be made to hold a confirm)"

# Outcome 12
echo "Outcome 12: order logs the valid message once, at info level, with its id, type and purchase_id."
if [ "$published" = 1 ]; then
  n=$(docker compose logs --no-log-prefix order 2>&1 | count_log "$PURCHASE_ID")
  m=$(docker compose logs --no-log-prefix order 2>&1 | count_log "[info]" "$EVENT_ID" "purchase.submitted" "$PURCHASE_ID")
  if [ "$n" = "1" ] && [ "$m" = "1" ]; then
    pass "one log line names the purchase_id, and it is at info level with the id and type"
  else
    fail "$n log lines name the purchase_id, $m of them at info level with the id and type; want 1 and 1"
  fi
else
  fail "the valid message was not published"
fi

# Outcome 13
echo "Outcome 13: a message that is not valid is logged once as a warning, publishes nothing, and reaches a test queue bound to $DLX with routing key $QUEUE."
if [ "$queues_ok" = 1 ]; then
  NOT_JSON="not json $RUN_ID"
  OTHER_PURCHASE_ID=$(uuidv7)
  OTHER_TYPE="{\"id\":\"$(uuidv7)\",\"type\":\"purchase.cancelled\",\"version\":1,\"data\":{\"purchase_id\":\"$OTHER_PURCHASE_ID\"}}"
  for payload in "$NOT_JSON" "$OTHER_TYPE"; do
    publish purchase.submitted "$payload" || fail "publish of $payload: $(head -c 300 "$TMP/api.out")"
  done
  echo '[]' >"$TMP/dead.all"
  deadline=$((SECONDS + 30))
  while :; do
    take_test "$TQ_DEAD" "$TMP/dead.take" >/dev/null
    python3 -I -c '
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
json.dump(a + b, open(sys.argv[1], "w"))
' "$TMP/dead.all" "$TMP/dead.take"
    python3 -I -c '
import json, sys
got = [m["payload"] for m in json.load(open(sys.argv[1]))]
sys.exit(0 if all(p in got for p in sys.argv[2:]) else 1)
' "$TMP/dead.all" "$NOT_JSON" "$OTHER_TYPE" && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 0.5
  done
  for payload in "$NOT_JSON" "$OTHER_TYPE"; do
    if python3 -I -c '
import json, sys
got = [m for m in json.load(open(sys.argv[1])) if m["payload"] == sys.argv[2]]
sys.exit(0 if len(got) == 1 and got[0].get("routing_key") == sys.argv[3] else 1)
' "$TMP/dead.all" "$payload" "$QUEUE"; then
      pass "the dead-letter test queue holds ${payload:0:40}..., dead-lettered with routing key $QUEUE"
    else
      fail "the dead-letter test queue holds $(head -c 500 "$TMP/dead.all") within 30 seconds, want ${payload:0:40}..."
    fi
  done
  # order publishes before it rejects, so anything it published for the
  # message reached the test queue before the message was dead-lettered.
  take_accepted || true
  n=$(accepted_for "$OTHER_PURCHASE_ID" "$TMP/other.taken")
  if [ "$n" = "0" ]; then
    pass "no order.accepted carries the purchase_id of the message of another type"
  else
    fail "$n order.accepted messages carry the purchase_id of the message of another type"
  fi
  for marker in "$RUN_ID" "$OTHER_PURCHASE_ID"; do
    n=$(docker compose logs --no-log-prefix order 2>&1 | count_log "$marker")
    m=$(docker compose logs --no-log-prefix order 2>&1 | count_log "[warning]" "$marker")
    if [ "$n" = "1" ] && [ "$m" = "1" ]; then
      pass "order logged the message holding $marker once, at warning level"
    else
      fail "$n log lines hold $marker, $m of them at warning level; want 1 and 1"
    fi
  done
else
  fail "the stack is not up, or the test queues were not declared"
fi

echo "Outcome 14: order requeues a message whose publish is nacked or gets no confirm within 5 seconds."
echo "  (proved by the unit tests in apps/order, test/order/consumer_test.exs; the running broker cannot be made to nack or hold a confirm)"

# Outcome 15
echo "Outcome 15: a checkout on cart, with rabbitmq, cart and order up, leads to an order.accepted for each shop with the purchase_id checkout returned."
if [ "$queues_ok" = 1 ] && docker compose up -d --wait rabbitmq cart order >"$TMP/up15.out" 2>&1; then
  CART=$(service_url cart 4000)
  # cart may still be connecting to rabbitmq once its container reports
  # healthy, so the checkout gets up to 30 seconds to succeed.
  deadline=$((SECONDS + 30))
  while :; do
    status=$(curl -s --max-time 30 -X POST -o "$TMP/checkout.body" -w '%{http_code}' "$CART/v1/carts/$CART_ID/checkout" || echo 000)
    [ "$status" = "202" ] && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
  CHECKOUT_ID=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["purchase_id"])' "$TMP/checkout.body" 2>/dev/null)
  if [ "$status" = "202" ] && [ -n "$CHECKOUT_ID" ]; then
    pass "checkout returned 202 with purchase_id $CHECKOUT_ID"
    # cart's purchase_id is fixed, so other order.accepted messages may carry
    # it too; the line asks for at least one per shop.
    deadline=$((SECONDS + 30))
    while :; do
      take_accepted || true
      accepted_for "$CHECKOUT_ID" "$TMP/checkout.taken" >/dev/null
      python3 -I -c '
import json, sys
shops = {json.loads(m["payload"])["data"]["shop_id"] for m in json.load(open(sys.argv[1]))}
sys.exit(0 if {"shop_42", "shop_7"} <= shops else 1)
' "$TMP/checkout.taken" && break
      [ "$SECONDS" -ge "$deadline" ] && break
      sleep 0.5
    done
    for shop in shop_42 shop_7; do
      if python3 -I -c '
import json, sys
sys.exit(0 if any(json.loads(m["payload"])["data"]["shop_id"] == sys.argv[2] for m in json.load(open(sys.argv[1]))) else 1)
' "$TMP/checkout.taken" "$shop"; then
        pass "an order.accepted for $shop carries the checkout's purchase_id"
      else
        fail "no order.accepted for $shop carries the checkout's purchase_id within 30 seconds"
      fi
    done
  else
    fail "checkout returned $status: $(head -c 300 "$TMP/checkout.body")"
  fi
else
  fail "the test queues were not declared, or docker compose up -d --wait rabbitmq cart order exited non-zero: $(tail -n 5 "$TMP/up15.out" 2>/dev/null)"
fi

# Outcome 16
echo "Outcome 16: an order container whose AMQP URL names a host at which nothing listens starts and reports healthy on /healthz."
# order-db is on the Compose network, and listens on 5432 only.
if [ -z "$ORDER_DSN" ]; then
  fail "no database URL for the container"
elif run_order no_listener "amqp://order:$ORDER_PASSWORD@order-db:5672"; then
  pass "no_listener: the container started and /healthz returned 200"
  # A few attempts later, each side has logged its failure once.
  sleep 12
  docker logs "$ORDER_NAME" >"$TMP/no_listener.log" 2>&1
  for side in consumer publisher; do
    n=$(count_log "$side cannot connect to the broker" <"$TMP/no_listener.log")
    if [ "$n" = "1" ]; then
      pass "no_listener: the $side logged its failed connection once, over several attempts"
    else
      fail "no_listener: the $side logged $n failed connections, want 1"
    fi
  done
  if [ "$(docker inspect -f '{{.State.Running}} {{.RestartCount}}' "$ORDER_NAME" 2>/dev/null)" = "true 0" ]; then
    pass "no_listener: the container still runs"
  else
    fail "no_listener: the container stopped or restarted"
  fi
  docker rm -f "$ORDER_NAME" >/dev/null 2>&1
else
  fail "setup: the no_listener container did not start and answer /healthz"
fi

# Outcome 17
echo "Outcome 17: after every connection order holds to the broker drops, order reconnects without a restart, and publishes two order.accepted for a valid message published after that."
if [ "$queues_ok" != 1 ] || [ -z "$AMQP_URL" ]; then
  fail "the test queues were not declared, or there is no AMQP URL"
elif run_order reconnect "$AMQP_URL"; then
  started=$(docker inspect -f '{{.State.StartedAt}}' "$ORDER_NAME")
  ip=$(container_ip "$ORDER_NAME")
  deadline=$((SECONDS + 30))
  while :; do
    connections_from "$ip" >"$TMP/first.conns"
    [ "$(wc -l <"$TMP/first.conns")" = "2" ] && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
  if [ "$(wc -l <"$TMP/first.conns")" = "2" ]; then
    pass "reconnect: the container holds two connections"
    while read -r conn; do
      status=$(api DELETE "/connections/$(python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$conn")")
      if [ "$status" = "204" ]; then
        pass "reconnect: the management API closed $conn"
      else
        fail "reconnect: closing $conn gave status $status: $(head -c 300 "$TMP/api.out")"
      fi
    done <"$TMP/first.conns"
    deadline=$((SECONDS + 30))
    while :; do
      connections_from "$ip" | grep -vxF -f "$TMP/first.conns" >"$TMP/second.conns"
      [ "$(wc -l <"$TMP/second.conns")" = "2" ] && break
      [ "$SECONDS" -ge "$deadline" ] && break
      sleep 1
    done
    if [ "$(wc -l <"$TMP/second.conns")" = "2" ]; then
      pass "reconnect: the container opened two new connections"
    else
      fail "reconnect: the container holds $(wc -l <"$TMP/second.conns") new connections after 30 seconds, want 2"
    fi
    # The container and the Compose order both consume the queue, and the
    # broker hands its messages to them in turn, so the test publishes
    # several and follows the ones the container logs.
    : >"$TMP/reconnect.ids"
    for _ in 1 2 3 4 5 6; do
      pid=$(uuidv7)
      echo "$pid" >>"$TMP/reconnect.ids"
      publish purchase.submitted "$(valid_message "$(uuidv7)" "$pid")" || fail "reconnect: publish: $(head -c 300 "$TMP/api.out")"
    done
    while read -r pid; do
      wait_accepted "$pid" 2 "$TMP/reconnect.taken" >/dev/null || true
    done <"$TMP/reconnect.ids"
    docker logs "$ORDER_NAME" >"$TMP/reconnect.log" 2>&1
    handled=0
    while read -r pid; do
      [ "$(count_log "[info]" "$pid" <"$TMP/reconnect.log")" = "1" ] || continue
      handled=$((handled + 1))
      n=$(accepted_for "$pid" "$TMP/reconnect.taken")
      if [ "$n" = "2" ]; then
        pass "reconnect: the container consumed $pid, and two order.accepted carry it"
      else
        fail "reconnect: the container consumed $pid, and $n order.accepted carry it, want 2"
      fi
    done <"$TMP/reconnect.ids"
    if [ "$handled" -ge 1 ]; then
      pass "reconnect: the container consumed $handled of the 6 messages"
    else
      fail "reconnect: the container consumed none of the 6 messages"
    fi
    now_started=$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}' "$ORDER_NAME")
    if [ "$now_started" = "$started 0 true" ]; then
      pass "reconnect: the container did not restart"
    else
      fail "reconnect: the container state is '$now_started', started at $started"
    fi
  else
    fail "reconnect: the container holds $(wc -l <"$TMP/first.conns") connections after 30 seconds, want 2"
  fi
  # So it consumes nothing more from the queue.
  docker rm -f "$ORDER_NAME" >/dev/null 2>&1
else
  fail "setup: the reconnect container did not start and answer /healthz"
fi

# Outcome 18
echo "Outcome 18: the release refuses to start when FENNEL_ORDER_AMQP_URL is unset, empty or only whitespace, and its error names the variable."
for case in unset empty blank; do
  args=(-e "FENNEL_ORDER_DSN=$ORDER_DSN")
  case $case in
    empty) args+=(-e "FENNEL_ORDER_AMQP_URL=") ;;
    blank) args+=(-e "FENNEL_ORDER_AMQP_URL=   ") ;;
  esac
  cname="$PROJECT-acc-010-refuse-$case-$$"
  CONTAINERS+=("$cname")
  timeout 60 docker run --rm --name "$cname" --network "$NETWORK" "${args[@]}" "$IMAGE" >"$TMP/refuse.out" 2>&1
  code=$?
  if [ "$code" != 0 ] && [ "$code" != 124 ] && grep -qF FENNEL_ORDER_AMQP_URL "$TMP/refuse.out"; then
    pass "$case: the release exited $code, naming FENNEL_ORDER_AMQP_URL"
  else
    fail "$case: the release exited $code: $(tail -n 5 "$TMP/refuse.out")"
  fi
done

# Outcome 19
echo "Outcome 19: no log line from order contains the AMQP password."
for log in "$TMP/no_listener.log" "$TMP/reconnect.log"; do
  [ -f "$log" ] || { fail "no log at $log to check"; continue; }
  if grep -qF "$ORDER_PASSWORD" "$log"; then
    fail "$(basename "$log" .log): the container log contains the AMQP password"
  else
    pass "$(basename "$log" .log): the container log does not contain the AMQP password"
  fi
done
if docker compose logs order 2>&1 | grep -qF "$ORDER_PASSWORD"; then
  fail "the log of the Compose order contains the AMQP password"
else
  pass "the log of the Compose order does not contain the AMQP password"
fi

exit "$failed"
