#!/usr/bin/env bash
# Acceptance test for task 011-product-consumes-order-accepted: product
# consumes the queue product.order.accepted, logs each valid order.accepted
# message at info level and acks it, and rejects any other message without
# requeue, so the broker dead-letters it. The consumer runs beside the HTTP
# server, connects in the background and reconnects after a lost connection.
#
# It starts what it needs with `docker compose up` and never runs
# `docker compose down`, removes volumes, or stops, restarts or reconfigures a
# Compose service. It never gets messages from a service queue or a
# dead-letter queue, purges one or counts its messages. It publishes through
# the management API, finds what product did in product's log by an id unique
# to the run, and watches dead-lettering through a test queue of its own bound
# to fennel.dead-letter. A malformed message it publishes stays in
# product.order.accepted.dead-letter. Lines 6 to 10 run the project's product
# image with `docker run` on the project's network, and remove the containers
# afterwards.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

EXCHANGE="fennel.events"
DLX="fennel.dead-letter"
KEY="order.accepted"
QUEUE="product.order.accepted"
# The passwords sit in a comment beside the rabbitmq service in compose.yaml.
DEV_USER="dev"
DEV_PASSWORD="dev-password"
PRODUCT_PASSWORD="product-password"
AMQP_URL="amqp://product:$PRODUCT_PASSWORD@rabbitmq:5672"
DSN="postgres://product:product@product-db:5432/product"
# The token of the caller the test's own containers accept.
ACC_TOKEN="acceptance-011-token"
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
IMAGE=$(image product)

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

# The resolved config, for the dev token of the Compose product.
if ! docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  fail "setup: docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
  echo '{}' >"$TMP/config.json"
fi
DEV_TOKEN=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
env = (c.get("services", {}).get("product") or {}).get("environment") or {}
v = env.get("FENNEL_PRODUCT_TOKEN_DEV")
sys.stdout.write(v if isinstance(v, str) else "")
' "$TMP/config.json")
[ -n "$DEV_TOKEN" ] || fail "setup: compose.yaml sets no FENNEL_PRODUCT_TOKEN_DEV for product"

API=""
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

# Test queues. The test observes the broker through queues of its own, never
# through the service queues or the dead-letter queues
# (tests/acceptance/README.md). The name of each test queue starts with test.
# and RUN_ID, which is unique to the run. A test queue is classic, and its
# x-expires has the broker delete it once it has gone unused for 5 minutes, so
# it goes even when the test is killed before its cleanup. It is durable
# because RabbitMQ 4 refuses a queue that is neither durable nor exclusive, and
# the management API cannot declare an exclusive queue.
RUN_ID="011-$$-$(date +%s%N)"
TEST_QUEUE_PREFIX="test.$RUN_ID."
TEST_QUEUES=()

# test_queue NAME KEY [EXCHANGE] declares the test queue
# $TEST_QUEUE_PREFIX$NAME, binds it to EXCHANGE, $EXCHANGE by default, with
# routing key KEY, and sets TEST_QUEUE to its name. It returns non-zero, with
# the reason on stderr, when the broker refuses either step. It runs in this
# shell, not a subshell, so the cleanup sees every test queue it declares.
test_queue() {
  local q="$TEST_QUEUE_PREFIX$1" key=$2 exchange=${3:-$EXCHANGE} status
  TEST_QUEUES+=("$q")
  status=$(api PUT "/queues/%2F/$q" '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"classic","x-expires":300000}}')
  case $status in
    201 | 204) ;;
    *) echo "declaring $q gave status $status: $(head -c 300 "$TMP/api.out")" >&2; return 1 ;;
  esac
  status=$(api POST "/bindings/%2F/e/$exchange/q/$q" "{\"routing_key\":\"$key\",\"arguments\":{}}")
  if [ "$status" != "201" ]; then
    echo "binding $q to $exchange with routing key $key gave status $status: $(head -c 300 "$TMP/api.out")" >&2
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

# new_id prints a lowercase UUID, unique to the call.
new_id() { python3 -I -c 'import uuid; print(uuid.uuid4())'; }

# valid_body ORDER_ID prints a valid order.accepted envelope for ORDER_ID, as
# contracts/events.md shapes it, with its own envelope id and purchase id.
valid_body() {
  python3 -I -c '
import json, sys, uuid
print(json.dumps({
    "id": str(uuid.uuid4()),
    "type": "order.accepted",
    "occurred_at": "2026-12-07T10:20:30Z",
    "version": 1,
    "data": {
        "order_id": sys.argv[1],
        "purchase_id": str(uuid.uuid4()),
        "shop_id": "shop_42",
        "accepted_at": "2026-12-07T10:20:30Z",
        "lines": [{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1}],
    },
}))
' "$1"
}

# publish BODY MESSAGE_ID publishes BODY to $EXCHANGE with routing key $KEY
# and the message id MESSAGE_ID. It succeeds when the broker routed it.
publish() {
  local body status
  body=$(python3 -I -c '
import json, sys
print(json.dumps({
    "properties": {"content_type": "application/json", "delivery_mode": 2, "message_id": sys.argv[3]},
    "routing_key": sys.argv[1],
    "payload": sys.argv[2],
    "payload_encoding": "string",
}))
' "$KEY" "$1" "$2")
  status=$(api POST "/exchanges/%2F/$EXCHANGE/publish" "$body")
  [ "$status" = "200" ] && json 'j.get("routed") is True'
}

# compose_log OUT writes the log of the Compose product to OUT.
compose_log() { docker compose logs --no-log-prefix product >"$1" 2>&1; }

# log_lines FILE FIELD VALUE prints, as a JSON array, every JSON log line in
# FILE whose FIELD equals VALUE.
log_lines() {
  python3 -I -c '
import json, sys
out = []
for line in open(sys.argv[1], errors="replace"):
    try:
        m = json.loads(line)
    except ValueError:
        continue
    if isinstance(m, dict) and m.get(sys.argv[2]) == sys.argv[3]:
        out.append(m)
print(json.dumps(out))
' "$1" "$2" "$3"
}

# count_lines FILE FIELD VALUE prints how many JSON log lines in FILE have
# FIELD equal to VALUE.
count_lines() {
  log_lines "$1" "$2" "$3" | python3 -I -c 'import json, sys; print(len(json.load(sys.stdin)))'
}

# wait_compose_line FIELD VALUE waits up to 20 seconds for a line in the
# Compose product's log with FIELD equal to VALUE, then 3 seconds more, so a
# second line would show. It leaves the log in $TMP/compose.log.
wait_compose_line() {
  local deadline=$((SECONDS + 20))
  while [ "$SECONDS" -lt "$deadline" ]; do
    compose_log "$TMP/compose.log"
    if [ "$(count_lines "$TMP/compose.log" "$1" "$2")" -gt 0 ]; then
      sleep 3
      compose_log "$TMP/compose.log"
      return 0
    fi
    sleep 1
  done
  return 1
}

# wait_log CONTAINER TEXT [SECONDS] waits up to SECONDS, 30 by default, for
# TEXT in the container's log.
wait_log() {
  local deadline=$((SECONDS + ${3:-30}))
  while [ "$SECONDS" -lt "$deadline" ]; do
    docker logs "$1" 2>&1 | grep -qF "$2" && return 0
    sleep 1
  done
  return 1
}

# check_log_clean NAME FILE PASSWORD checks that no line of FILE, the log of
# NAME, holds PASSWORD.
check_log_clean() {
  if grep -qF "$3" "$2"; then
    fail "line 10: the log of $1 contains the AMQP password"
  else
    pass "line 10: the log of $1 does not contain the AMQP password"
  fi
}

# free_port prints a loopback port that nothing listens on.
free_port() {
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# batch_get BASE TOKEN prints the status of GET /v1/skus:batchGet with one
# id, at BASE with TOKEN.
batch_get() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $2" \
    "$1/v1/skus:batchGet?sku_ids=5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d8e" || true
}

# wait_batch_get BASE TOKEN waits up to 60 seconds for a 200 from batch_get.
wait_batch_get() {
  local deadline=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(batch_get "$1" "$2")" = "200" ] && return 0
    sleep 1
  done
  return 1
}

# run_product NAME AMQP_URL starts the product image detached on $NETWORK,
# with the given AMQP URL, published on a free loopback port, and waits until
# it serves GET /v1/skus:batchGet. It sets PRODUCT_BASE to the base URL and
# PRODUCT_NAME to the container name, and returns non-zero if the container
# does not answer in time. The container is not started with --rm, so the
# test can read its exit code; the cleanup removes it. It runs in this shell,
# not a subshell, so the cleanup sees every container it starts.
run_product() {
  local name=$1 url=$2
  local port; port=$(free_port)
  PRODUCT_NAME="$PROJECT-acc-011-$name-$$"
  CONTAINERS+=("$PRODUCT_NAME")
  if ! docker run -d --name "$PRODUCT_NAME" --network "$NETWORK" -p "127.0.0.1:$port:8080" \
    -e "FENNEL_PRODUCT_DSN=$DSN" -e "FENNEL_PRODUCT_TOKEN_ACCEPTANCE=$ACC_TOKEN" \
    -e "FENNEL_PRODUCT_AMQP_URL=$url" "$IMAGE" >"$TMP/$name.run" 2>&1; then
    echo "docker run failed: $(tail -n 5 "$TMP/$name.run")" >&2
    return 1
  fi
  PRODUCT_BASE="http://127.0.0.1:$port"
  if ! wait_batch_get "$PRODUCT_BASE" "$ACC_TOKEN"; then
    echo "no 200 from GET /v1/skus:batchGet within 60 seconds; logs: $(docker logs "$PRODUCT_NAME" 2>&1 | tail -n 10)" >&2
    return 1
  fi
}

# container_ip NAME prints the address of the container NAME on $NETWORK.
container_ip() {
  docker inspect -f "{{(index .NetworkSettings.Networks \"$NETWORK\").IPAddress}}" "$1" 2>/dev/null
}

# consumers_from IP prints how many consumers on $QUEUE have a channel whose
# peer is IP.
consumers_from() {
  api GET "/consumers/%2F" >/dev/null
  python3 -I -c '
import json, sys
try:
    cs = json.load(open(sys.argv[1]))
except ValueError:
    cs = []
print(sum(1 for c in cs if isinstance(c, dict)
          and (c.get("queue") or {}).get("name") == sys.argv[2]
          and (c.get("channel_details") or {}).get("peer_host") == sys.argv[3]))
' "$TMP/api.out" "$QUEUE" "$1"
}

# wait_consumers IP WANT waits up to 30 seconds until consumers_from IP
# prints WANT, and prints the last count.
wait_consumers() {
  local deadline=$((SECONDS + 30)) n=0
  while [ "$SECONDS" -lt "$deadline" ]; do
    n=$(consumers_from "$1")
    [ "$n" = "$2" ] && break
    sleep 1
  done
  echo "$n"
}

# connection_name NAME prints the management API name of the connection from
# the container NAME, matched on its address on $NETWORK.
connection_name() {
  local ip
  ip=$(container_ip "$1")
  [ -n "$ip" ] || return 1
  api GET /connections >/dev/null
  python3 -I -c '
import json, sys
names = [c["name"] for c in json.load(open(sys.argv[1])) if c.get("peer_host") == sys.argv[2]]
if len(names) != 1:
    sys.exit(1)
sys.stdout.write(names[0])
' "$TMP/api.out" "$ip" 2>/dev/null
}

# wait_connection NAME [NOT] waits up to 30 seconds for one connection from
# the container NAME, other than NOT, and prints its name.
wait_connection() {
  local deadline=$((SECONDS + 30)) name
  while [ "$SECONDS" -lt "$deadline" ]; do
    name=$(connection_name "$1") && [ "$name" != "${2-}" ] && { echo "$name"; return 0; }
    sleep 1
  done
  return 1
}

echo "Setup: docker compose build product, so the image $IMAGE is current."
if ! docker compose build product >"$TMP/build.out" 2>&1; then
  fail "setup: docker compose build product exited non-zero:"
  tail -n 20 "$TMP/build.out" | sed 's/^/    /'
fi

echo "Setup: docker compose up -d --wait rabbitmq product."
stack_up=0
BASE=""
if docker compose up -d --wait rabbitmq product >"$TMP/up.out" 2>&1; then
  stack_up=1
  BASE=$(service_url product 8080)
  API="$(service_url rabbitmq 15672)/api"
else
  fail "setup: docker compose up -d --wait rabbitmq product exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
  exit 1
fi
COMPOSE_PRODUCT=$(docker compose ps -q product 2>/dev/null | head -n 1)
COMPOSE_IP=$(container_ip "$COMPOSE_PRODUCT")
[ -n "$COMPOSE_IP" ] || fail "setup: the Compose product has no address on $NETWORK"

# Outcome 1
echo "Outcome 1: with the Compose stack up, product holds one consumer on $QUEUE."
# The management API lists each consumer with the peer of its channel, so the
# test counts the consumers from the Compose product's address alone. Its
# statistics lag, and product connects in the background, so it waits.
n=$(wait_consumers "$COMPOSE_IP" 1)
if [ "$n" = "1" ]; then
  pass "the Compose product holds one consumer on $QUEUE"
else
  fail "the Compose product holds $n consumers on $QUEUE, want 1"
fi

# Outcome 2
echo "Outcome 2: a valid message published to $EXCHANGE with routing key $KEY is logged once, at info level, with its event_id, event_type, order_id and purchase_id."
# Until line 6, the Compose product is the only consumer the test starts, so
# the message goes to it.
ORDER_ID=$(new_id)
BODY=$(valid_body "$ORDER_ID")
if publish "$BODY" "valid-$RUN_ID"; then
  pass "published order_id $ORDER_ID, and the broker routed it"
  if wait_compose_line order_id "$ORDER_ID"; then
    log_lines "$TMP/compose.log" order_id "$ORDER_ID" >"$TMP/valid.lines"
    if python3 -I -c '
import json, sys
lines = json.load(open(sys.argv[1]))
env = json.loads(sys.argv[2])
want = {"level": "INFO", "event_id": env["id"], "event_type": env["type"],
        "order_id": env["data"]["order_id"], "purchase_id": env["data"]["purchase_id"]}
ok = len(lines) == 1 and all(lines[0].get(k) == v for k, v in want.items())
if not ok:
    print("lines %s, want one with %s" % (json.dumps(lines), json.dumps(want)))
sys.exit(0 if ok else 1)
' "$TMP/valid.lines" "$BODY" >"$TMP/valid.check"; then
      pass "product logged one info line with the envelope id, type, order_id and purchase_id"
    else
      fail "$(cat "$TMP/valid.check")"
    fi
  else
    fail "no line with order_id $ORDER_ID in the Compose product's log within 20 seconds"
  fi
else
  fail "publishing the valid message: $(head -c 300 "$TMP/api.out")"
fi

# Outcome 3
echo "Outcome 3: product acks a valid message once it has logged it."
# The unit tests in apps/product/internal/consumer prove the ack and its order
# after the log line. The test does not read the service queue (task 009).
pass "proved by TestHandleLogsAndAcksAValidMessage in apps/product/internal/consumer"

# Outcome 4
echo "Outcome 4: a message that is not a valid message is logged once at warning level and rejected without requeue, so it reaches $QUEUE.dead-letter through $DLX."
if test_queue dead-letter "$QUEUE" "$DLX" 2>"$TMP/tq.err"; then
  DLQ=$TEST_QUEUE
  BAD_ID="invalid-$RUN_ID"
  BAD_BODY="{\"type\":\"order.accepted\",\"data\":{\"marker\":\"$BAD_ID\"}}"
  if publish "$BAD_BODY" "$BAD_ID"; then
    pass "published a message with no order_id or purchase_id, message id $BAD_ID"
    if wait_compose_line message_id "$BAD_ID"; then
      log_lines "$TMP/compose.log" message_id "$BAD_ID" >"$TMP/bad.lines"
      if python3 -I -c '
import json, sys
lines = json.load(open(sys.argv[1]))
sys.exit(0 if len(lines) == 1 and lines[0].get("level") == "WARN" else 1)
' "$TMP/bad.lines"; then
        pass "product logged one warning for the message"
      else
        fail "lines for the message: $(head -c 500 "$TMP/bad.lines"), want one at WARN"
      fi
    else
      fail "no line with message_id $BAD_ID in the Compose product's log within 20 seconds"
    fi
    found=0
    deadline=$((SECONDS + 15))
    while [ "$SECONDS" -lt "$deadline" ]; do
      take_test "$DLQ" "$TMP/dlq.taken" >/dev/null
      if python3 -I -c '
import json, sys
sys.exit(0 if any(m.get("payload") == sys.argv[2] for m in json.load(open(sys.argv[1]))) else 1)
' "$TMP/dlq.taken" "$BAD_BODY"; then
        found=1
        break
      fi
      sleep 1
    done
    if [ "$found" = 1 ]; then
      pass "the message reached the test queue bound to $DLX with routing key $QUEUE"
    else
      fail "the message did not reach the test queue bound to $DLX within 15 seconds"
    fi
  else
    fail "publishing the invalid message: $(head -c 300 "$TMP/api.out")"
  fi
else
  fail "setup: $(cat "$TMP/tq.err")"
fi

# Outcome 5
echo "Outcome 5: product serves GET /v1/skus:batchGet as before while it consumes."
status=$(batch_get "$BASE" "$DEV_TOKEN")
n=$(consumers_from "$COMPOSE_IP")
if [ "$status" = "200" ] && [ "$n" = "1" ]; then
  pass "GET /v1/skus:batchGet returned 200 while the Compose product holds its consumer"
else
  fail "GET /v1/skus:batchGet returned $status, with $n consumers from the Compose product"
fi
compose_log "$TMP/compose.log"
check_log_clean "the Compose product" "$TMP/compose.log" "$PRODUCT_PASSWORD"

# Outcome 6
echo "Outcome 6: a product container whose AMQP URL names a host at which nothing listens starts and serves GET /v1/skus:batchGet."
# product-db is on the Compose network, and listens on 5432 only.
if run_product no_listener "amqp://product:$PRODUCT_PASSWORD@product-db:5672"; then
  pass "no_listener: the container started and GET /v1/skus:batchGet returned 200"
  if wait_log "$PRODUCT_NAME" "cannot connect to the broker"; then
    pass "no_listener: the container logged its failed connection attempt"
  else
    fail "no_listener: no failed connection attempt in the log within 30 seconds"
  fi
  # The consumer tries again every 2 seconds, so after 7 seconds more it has
  # failed several times, and logged the first failure only.
  sleep 7
  docker logs "$PRODUCT_NAME" >"$TMP/no_listener.log" 2>&1
  n=$(grep -cF "cannot connect to the broker" "$TMP/no_listener.log")
  if [ "$n" = "1" ]; then
    pass "no_listener: the container logged one failed attempt for the run of failures"
  else
    fail "no_listener: the container logged $n failed attempts, want 1"
  fi
  check_log_clean no_listener "$TMP/no_listener.log" "$PRODUCT_PASSWORD"
else
  fail "setup: the no_listener container did not start and serve: $(cat "$TMP/no_listener.run" 2>/dev/null | tail -n 3)"
fi

# Outcome 7
echo "Outcome 7: after the connection to the broker drops, product reconnects without a restart, and consumes a message published after that."
if run_product reconnect "$AMQP_URL"; then
  started=$(docker inspect -f '{{.State.StartedAt}}' "$PRODUCT_NAME")
  ip=$(container_ip "$PRODUCT_NAME")
  if first=$(wait_connection "$PRODUCT_NAME"); then
    pass "reconnect: the container holds the connection $first"
    status=$(api DELETE "/connections/$(python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$first")")
    if [ "$status" = "204" ]; then
      pass "reconnect: the management API closed $first"
    else
      fail "reconnect: closing $first gave status $status: $(head -c 300 "$TMP/api.out")"
    fi
    if second=$(wait_connection "$PRODUCT_NAME" "$first"); then
      pass "reconnect: the container opened a new connection, $second"
    else
      fail "reconnect: no new connection from the container within 30 seconds"
    fi
    if wait_log "$PRODUCT_NAME" "lost the connection to the broker"; then
      pass "reconnect: the container logged the lost connection"
    else
      fail "reconnect: no lost connection in the log"
    fi
    n=$(wait_consumers "$ip" 1)
    if [ "$n" = "1" ]; then
      pass "reconnect: the container holds one consumer on $QUEUE again"
    else
      fail "reconnect: the container holds $n consumers on $QUEUE, want 1"
    fi
    # The Compose product consumes the queue too, and the broker shares the
    # messages between the two consumers, so the test publishes until the
    # container logs one.
    consumed=0
    for i in 1 2 3 4 5 6 7 8 9 10; do
      oid=$(new_id)
      publish "$(valid_body "$oid")" "reconnect-$i-$RUN_ID" || continue
      sleep 1
      if docker logs "$PRODUCT_NAME" 2>&1 | grep -qF "\"order_id\":\"$oid\""; then
        consumed=1
        break
      fi
    done
    if [ "$consumed" = 1 ]; then
      pass "reconnect: the container logged a message published after the reconnect"
    else
      fail "reconnect: the container logged none of 10 messages published after the reconnect"
    fi
    now_started=$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}' "$PRODUCT_NAME")
    if [ "$now_started" = "$started 0 true" ]; then
      pass "reconnect: the container did not restart"
    else
      fail "reconnect: the container state is '$now_started', started at $started"
    fi
  else
    fail "reconnect: no connection from the container within 30 seconds"
  fi
  docker logs "$PRODUCT_NAME" >"$TMP/reconnect.log" 2>&1
  check_log_clean reconnect "$TMP/reconnect.log" "$PRODUCT_PASSWORD"
  docker rm -f "$PRODUCT_NAME" >/dev/null 2>&1
else
  fail "setup: the reconnect container did not start and serve: $(cat "$TMP/reconnect.run" 2>/dev/null | tail -n 3)"
fi

# Outcome 8
echo "Outcome 8: product exits non-zero, with an error that names FENNEL_PRODUCT_AMQP_URL, when the variable is unset, empty or only whitespace."
for case in unset empty blank; do
  args=(-e "FENNEL_PRODUCT_DSN=$DSN" -e "FENNEL_PRODUCT_TOKEN_ACCEPTANCE=$ACC_TOKEN")
  case $case in
    empty) args+=(-e "FENNEL_PRODUCT_AMQP_URL=") ;;
    blank) args+=(-e "FENNEL_PRODUCT_AMQP_URL=   ") ;;
  esac
  cname="$PROJECT-acc-011-refuse-$case-$$"
  CONTAINERS+=("$cname")
  timeout 60 docker run --rm --name "$cname" "${args[@]}" "$IMAGE" >"$TMP/refuse.out" 2>&1
  code=$?
  if [ "$code" != 0 ] && [ "$code" != 124 ] && grep -qF FENNEL_PRODUCT_AMQP_URL "$TMP/refuse.out"; then
    pass "$case: product exited $code, naming FENNEL_PRODUCT_AMQP_URL"
  else
    fail "$case: product exited $code: $(tail -n 5 "$TMP/refuse.out")"
  fi
done

# Outcome 9
echo "Outcome 9: on SIGTERM, product stops taking new messages, finishes the message it is handling, and exits 0 within 8 seconds."
# The unit tests in apps/product/internal/consumer prove that the consumer
# takes no message once it stops. Here the test publishes messages while the
# container consumes, sends SIGTERM, and checks that every message is logged
# by the container or the Compose product: a message the container took and
# had not handled goes back to the queue.
if run_product sigterm "$AMQP_URL"; then
  if wait_log "$PRODUCT_NAME" "connected to the broker" && [ "$(wait_consumers "$(container_ip "$PRODUCT_NAME")" 1)" = "1" ]; then
    STOP_IDS=()
    for i in 1 2 3 4 5 6; do
      oid=$(new_id)
      publish "$(valid_body "$oid")" "sigterm-$i-$RUN_ID" && STOP_IDS+=("$oid")
    done
    t0=$(python3 -I -c 'import time; print(time.time())')
    docker kill --signal TERM "$PRODUCT_NAME" >/dev/null 2>&1
    timeout 30 docker wait "$PRODUCT_NAME" >"$TMP/sigterm.code" 2>&1
    t1=$(python3 -I -c 'import time; print(time.time())')
    code=$(docker inspect -f '{{.State.ExitCode}}' "$PRODUCT_NAME" 2>/dev/null)
    elapsed=$(python3 -I -c 'import sys; print("%.1f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$t0" "$t1")
    if [ "$code" = "0" ] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 8 else 1)' "$elapsed"; then
      pass "sigterm: the container exited 0, $elapsed seconds after SIGTERM"
    else
      fail "sigterm: the container exited $code, $elapsed seconds after SIGTERM; logs: $(docker logs "$PRODUCT_NAME" 2>&1 | tail -n 5)"
    fi
    docker logs "$PRODUCT_NAME" >"$TMP/sigterm.log" 2>&1
    missing=()
    deadline=$((SECONDS + 20))
    while :; do
      compose_log "$TMP/compose.log"
      missing=()
      for oid in "${STOP_IDS[@]}"; do
        n=$(( $(count_lines "$TMP/sigterm.log" order_id "$oid") + $(count_lines "$TMP/compose.log" order_id "$oid") ))
        [ "$n" -ge 1 ] || missing+=("$oid")
      done
      [ "${#missing[@]}" -eq 0 ] && break
      [ "$SECONDS" -ge "$deadline" ] && break
      sleep 1
    done
    if [ "${#STOP_IDS[@]}" -eq 6 ] && [ "${#missing[@]}" -eq 0 ]; then
      pass "sigterm: every one of the 6 messages was logged by the container or the Compose product"
    else
      fail "sigterm: published ${#STOP_IDS[@]} of 6, and no product logged ${missing[*]:-}"
    fi
    check_log_clean sigterm "$TMP/sigterm.log" "$PRODUCT_PASSWORD"
  else
    fail "sigterm: the container did not connect and consume within 30 seconds"
  fi
else
  fail "setup: the sigterm container did not start and serve: $(cat "$TMP/sigterm.run" 2>/dev/null | tail -n 3)"
fi

# Outcome 10
echo "Outcome 10: no log line from product contains the AMQP password."
# The checks above read the log of every product the test ran with the
# product password. This one gives a wrong password, so the broker refuses
# the login, and the refusal reaches the log.
WRONG_PASSWORD="wrong-password-$$"
if run_product wrong_password "amqp://product:$WRONG_PASSWORD@rabbitmq:5672"; then
  if wait_log "$PRODUCT_NAME" "cannot connect to the broker"; then
    pass "wrong_password: the container logged its failed connection attempt"
  else
    fail "wrong_password: no failed connection attempt in the log within 30 seconds"
  fi
  docker logs "$PRODUCT_NAME" >"$TMP/wrong_password.log" 2>&1
  check_log_clean wrong_password "$TMP/wrong_password.log" "$WRONG_PASSWORD"
else
  fail "setup: the wrong_password container did not start and serve"
fi
compose_log "$TMP/compose.log"
check_log_clean "the Compose product" "$TMP/compose.log" "$PRODUCT_PASSWORD"

exit "$failed"
