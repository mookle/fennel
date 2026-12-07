#!/usr/bin/env bash
# Acceptance test for task 012-broker-dead-letter-queues: each service queue
# dead-letters the messages a consumer rejects, through the exchange
# fennel.dead-letter, to its own dead-letter queue. The test recreates
# rabbitmq in its own project, so the broker loads the definitions file
# afresh on the volume it already has. It never runs `docker compose down`,
# removes volumes, restarts any other service or purges a queue. It declares,
# binds and deletes its own test queues. A message it publishes to
# fennel.dead-letter, or dead-letters from a service queue, leaves a copy in a
# dead-letter queue, because nothing takes messages off those queues.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

# The passwords sit in a comment beside the rabbitmq service in compose.yaml.
DEV_USER="dev"
DEV_PASSWORD="dev-password"
QUEUES="order.purchase.submitted product.order.accepted"
EVENTS="fennel.events"
DLX="fennel.dead-letter"
# EVENT_KEYS pairs each service queue with the routing key on fennel.events
# that it is bound with.
EVENT_KEYS="order.purchase.submitted:purchase.submitted product.order.accepted:order.accepted"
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

TMP=$(mktemp -d)
API=""
# TEST_QUEUES lists the test queues the test declares, so the trap deletes
# them whether the test passes or fails.
TEST_QUEUES=""
cleanup() {
  local q
  for q in $TEST_QUEUES; do
    curl -s -o /dev/null --max-time 10 -u "$DEV_USER:$DEV_PASSWORD" -X DELETE "$API/queues/%2F/$q" || true
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

# A marker unique to this run, so the test knows its own messages and queues.
MARKER="acceptance-012-$$-$(date +%s%N)"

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

# publish EXCHANGE KEY PAYLOAD publishes PAYLOAD to EXCHANGE with routing key
# KEY. It succeeds when the broker routed the message.
publish() {
  local body status
  body=$(python3 -I -c 'import json, sys; print(json.dumps({"properties": {}, "routing_key": sys.argv[1], "payload": sys.argv[2], "payload_encoding": "string"}))' "$2" "$3")
  status=$(api POST "/exchanges/%2F/$1/publish" "$body")
  [ "$status" = "200" ] && json 'j.get("routed") is True'
}

# test_queue KEY declares a test queue, binds it to fennel.dead-letter with
# routing key KEY and prints its name. Its name starts with the marker, so no
# policy matches it. It runs in a subshell, so the caller adds the name to
# TEST_QUEUES before the call, and the trap deletes it.
test_queue() {
  local name="$MARKER.$1" status
  status=$(api PUT "/queues/%2F/$name" '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"classic"}}')
  case "$status" in 201|204) ;; *) echo "declare $name: status $status: $(head -c 300 "$TMP/api.out")" >&2; return 1 ;; esac
  status=$(api POST "/bindings/%2F/e/$DLX/q/$name" "{\"routing_key\":\"$1\",\"arguments\":{}}")
  case "$status" in 201|204) ;; *) echo "bind $name: status $status: $(head -c 300 "$TMP/api.out")" >&2; return 1 ;; esac
  echo "$name"
}

# take QUEUE takes up to 10 messages off QUEUE, removing them, and writes the
# JSON array to $TMP/api.out. It prints the HTTP status.
take() {
  api POST "/queues/%2F/$1/get" '{"count":10,"ackmode":"ack_requeue_false","encoding":"auto"}'
}

# take_until QUEUE PAYLOAD takes messages off QUEUE for up to 10 seconds,
# until it holds a message with PAYLOAD. Dead-lettering is asynchronous. It
# leaves every message it took in $TMP/taken.json, and succeeds when one of
# them carries PAYLOAD.
take_until() {
  local deadline=$((SECONDS + 10)) status
  echo '[]' >"$TMP/taken.json"
  while [ "$SECONDS" -lt "$deadline" ]; do
    status=$(take "$1")
    if [ "$status" = "200" ]; then
      python3 -I -c '
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
json.dump(a + b, open(sys.argv[1], "w"))
' "$TMP/taken.json" "$TMP/api.out"
      python3 -I -c '
import json, sys
sys.exit(0 if any(m["payload"] == sys.argv[2] for m in json.load(open(sys.argv[1]))) else 1)
' "$TMP/taken.json" "$2" && return 0
    fi
    sleep 0.5
  done
  return 1
}

# queue_stat QUEUE FIELD prints FIELD of QUEUE (messages or consumers), as the
# broker itself counts it, or nothing when the queue is absent. The management
# API's counts lag behind the broker's.
queue_stat() {
  docker compose exec -T rabbitmq rabbitmqctl -q list_queues --no-table-headers name "$2" 2>/dev/null \
    | tr -d '\r' | awk -v q="$1" '$1 == q { print $2 }'
}

# payloads FILE prints the payloads of the messages in FILE.
payloads() {
  python3 -I -c 'import json, sys; print([m["payload"] for m in json.load(open(sys.argv[1]))])' "$1"
}

echo "Setup: rabbitmq runs, then is recreated, so the broker loads the definitions file on the volume it already holds."
if docker compose up -d --wait rabbitmq >"$TMP/up.out" 2>&1; then
  pass "docker compose up -d --wait rabbitmq exited 0"
else
  fail "docker compose up -d --wait rabbitmq exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
  exit 1
fi
API="$(service_url rabbitmq 15672)/api"
if docker compose up -d --force-recreate --wait rabbitmq >"$TMP/up.out" 2>&1; then
  pass "docker compose up -d --force-recreate --wait rabbitmq exited 0"
else
  fail "docker compose up -d --force-recreate --wait rabbitmq exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
  exit 1
fi
API="$(service_url rabbitmq 15672)/api"
status=000
deadline=$((SECONDS + 30))
while [ "$SECONDS" -lt "$deadline" ]; do
  status=$(api GET /overview)
  [ "$status" = "200" ] && break
  sleep 1
done
[ "$status" = "200" ] || { fail "setup: the management API gives status $status within 30 seconds, want 200"; exit 1; }
# The management API reports a queue's policy from statistics it collects
# every few seconds, so after the restart it may show none for a while.
for q in $QUEUES; do
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(api GET "/queues/%2F/$q")" = "200" ] && json 'j.get("effective_policy_definition") is not None' && break
    sleep 1
  done
done

echo "Outcome 11: after the broker restarts on its existing volume, it has loaded the new definitions, and lines 1 to 8 hold, as checked below."

# Outcome 1
echo "Outcome 1: the vhost holds an exchange $DLX of type direct, durable and not auto_delete."
status=$(api GET "/exchanges/%2F/$DLX")
if [ "$status" = "200" ] && json 'j["type"] == "direct" and j["durable"] is True and j["auto_delete"] is False'; then
  pass "$DLX is a durable direct exchange, not auto_delete"
else
  fail "status $status: $(head -c 500 "$TMP/api.out")"
fi

# Outcomes 2 and 3
n=2
for q in $QUEUES; do
  echo "Outcome $n: the vhost holds a queue $q.dead-letter, durable, with x-queue-type quorum."
  status=$(api GET "/queues/%2F/$q.dead-letter")
  if [ "$status" = "200" ] && json 'j["durable"] is True and j["arguments"].get("x-queue-type") == "quorum"'; then
    pass "$q.dead-letter is a durable quorum queue"
  else
    fail "status $status: $(head -c 500 "$TMP/api.out")"
  fi
  n=$((n + 1))
done

# Outcome 4
echo "Outcome 4: $DLX binds each dead-letter queue with its service queue's name as the only routing key."
for q in $QUEUES; do
  status=$(api GET "/queues/%2F/$q.dead-letter/bindings")
  if [ "$status" = "200" ] && json "[b['routing_key'] for b in j if b['source'] == '$DLX'] == ['$q']"; then
    pass "$DLX binds $q.dead-letter with routing key $q only"
  else
    fail "$q.dead-letter bindings: status $status: $(head -c 500 "$TMP/api.out")"
  fi
done

# Outcomes 5 and 6
n=5
for q in $QUEUES; do
  echo "Outcome $n: the effective policy of $q sets dead-letter-exchange $DLX, dead-letter-routing-key $q, dead-letter-strategy at-least-once, overflow reject-publish and delivery-limit 20."
  status=$(api GET "/queues/%2F/$q")
  want="{'dead-letter-exchange': '$DLX', 'dead-letter-routing-key': '$q', 'dead-letter-strategy': 'at-least-once', 'overflow': 'reject-publish', 'delivery-limit': 20}"
  if [ "$status" = "200" ] && json "all((j.get('effective_policy_definition') or {}).get(k) == v for k, v in $want.items())"; then
    pass "$q has the policy $(json 'j.get("policy")')"
  else
    fail "status $status: effective policy $(json 'j.get("effective_policy_definition")' 2>/dev/null || head -c 500 "$TMP/api.out")"
  fi
  n=$((n + 1))
done

# Outcome 7
echo "Outcome 7: neither dead-letter queue has a policy that sets a dead-letter-exchange."
for q in $QUEUES; do
  status=$(api GET "/queues/%2F/$q.dead-letter")
  if [ "$status" = "200" ] && json '"dead-letter-exchange" not in (j.get("effective_policy_definition") or {})'; then
    pass "$q.dead-letter has no dead-letter-exchange in its effective policy"
  else
    fail "status $status: effective policy $(json 'j.get("effective_policy_definition")' 2>/dev/null || head -c 500 "$TMP/api.out")"
  fi
done

# Outcome 8
echo "Outcome 8: the arguments of each service queue are x-queue-type quorum and nothing else."
for q in $QUEUES; do
  status=$(api GET "/queues/%2F/$q")
  if [ "$status" = "200" ] && json 'j["arguments"] == {"x-queue-type": "quorum"}'; then
    pass "$q has the arguments {x-queue-type: quorum}"
  else
    fail "status $status: arguments $(json 'j.get("arguments")' 2>/dev/null || head -c 500 "$TMP/api.out")"
  fi
done

# Outcome 9
echo "Outcome 9: a message published to $DLX with a service queue's name as the routing key reaches a test queue bound with that key, and not one bound with the other key."
TEST_QUEUES="$MARKER.order.purchase.submitted $MARKER.product.order.accepted"
tq_order=$(test_queue order.purchase.submitted)
tq_product=$(test_queue product.order.accepted)
if [ -z "$tq_order" ] || [ -z "$tq_product" ]; then
  fail "setup: the test queues could not be declared and bound"
else
  for q in $QUEUES; do
    if [ "$q" = "order.purchase.submitted" ]; then mine=$tq_order; other=$tq_product; else mine=$tq_product; other=$tq_order; fi
    payload="$MARKER-direct-$q"
    if publish "$DLX" "$q" "$payload"; then
      pass "published to $DLX with routing key $q, and the broker routed it"
    else
      fail "publish to $DLX with routing key $q: $(head -c 500 "$TMP/api.out")"
      continue
    fi
    status=$(take "$mine")
    if [ "$status" = "200" ] && json "[m['payload'] for m in j] == ['$payload']"; then
      pass "the test queue bound with $q holds exactly the message"
    else
      fail "the test queue bound with $q: status $status: $(head -c 500 "$TMP/api.out")"
    fi
    status=$(take "$other")
    if [ "$status" = "200" ] && json 'j == []'; then
      pass "the test queue bound with the other key holds nothing"
    else
      fail "the test queue bound with the other key: status $status: $(head -c 500 "$TMP/api.out")"
    fi
  done
fi

# Outcome 10
echo "Outcome 10: a message rejected without requeue from a service queue reaches a test queue bound to $DLX with that queue's name as the routing key."
for pair in $EVENT_KEYS; do
  q=${pair%%:*}
  key=${pair#*:}
  if [ "$q" = "order.purchase.submitted" ]; then mine=$tq_order; else mine=$tq_product; fi
  [ -n "$mine" ] || { fail "$q: no test queue to watch"; continue; }
  consumers=$(queue_stat "$q" consumers)
  if [ -z "$consumers" ]; then
    fail "$q: rabbitmqctl does not list the queue"
    continue
  fi
  if [ "$consumers" != "0" ]; then
    # Once a service consumes the queue, the test does not take its messages
    # (task 009), and that service's own task proves dead-lettering.
    echo "  skip: $q has $consumers consumers, so the test does not take a message from it; the consumer's task proves dead-lettering"
    continue
  fi
  messages=$(queue_stat "$q" messages)
  if [ "$messages" != "0" ]; then
    # The test does not purge a service queue, nor reject a message it did
    # not publish, so it cannot reach its own message behind others. Since
    # task 010, order publishes order.accepted, which builds up in
    # product.order.accepted until a service consumes it.
    echo "  skip: $q holds $messages messages the test did not publish, so the test cannot reject its own message from it without taking theirs"
    continue
  fi
  payload="$MARKER-rejected-$q"
  if publish "$EVENTS" "$key" "$payload"; then
    pass "published to $EVENTS with routing key $key, and the broker routed it"
  else
    fail "publish to $EVENTS with routing key $key: $(head -c 500 "$TMP/api.out")"
    continue
  fi
  status=$(api POST "/queues/%2F/$q/get" '{"count":1,"ackmode":"reject_requeue_false","encoding":"auto"}')
  if [ "$status" = "200" ] && json "[m['payload'] for m in j] == ['$payload']"; then
    pass "rejected the message from $q without requeue"
  else
    fail "reject from $q: status $status: $(head -c 500 "$TMP/api.out")"
    continue
  fi
  if take_until "$mine" "$payload"; then
    pass "the test queue bound with $q holds the dead-lettered message"
  else
    fail "the test queue bound with $q holds $(payloads "$TMP/taken.json") within 10 seconds, want '$payload'"
  fi
done

exit "$failed"
