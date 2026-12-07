#!/usr/bin/env bash
# Acceptance test for task 007-cart-publishes-on-checkout: on POST
# /v1/carts/{id}/checkout, cart publishes one fixed purchase.submitted message
# to fennel.events, waits for the broker's confirm, and only then returns 202.
# When the broker does not take the message, checkout returns 502.
#
# It starts what it needs with `docker compose up` and never runs
# `docker compose down`, removes volumes, restarts a service or purges a
# queue, because the developer's own stack may be running. It never gets
# messages from a service queue or counts them, because a service may consume
# them. It reads what its checkouts publish from a test queue it declares,
# binds to fennel.events and deletes itself, so it passes whether or not
# anything consumes the service queues. The messages its checkouts publish
# also reach order.purchase.submitted, and it leaves them there. Lines 12, 13,
# 16 and 17 run the built image with `docker run` on
# free loopback ports, and remove the containers afterwards.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

CART_ID="019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80"
SKU_ID="019df244-fa20-72b6-a1cf-300ff7354d1d"
EXCHANGE="fennel.events"
KEY="purchase.submitted"
# The passwords sit in a comment beside the rabbitmq service in compose.yaml.
DEV_USER="dev"
DEV_PASSWORD="dev-password"
CART_PASSWORD="cart-password"
AMQP_URL="amqp://cart:$CART_PASSWORD@rabbitmq:5672"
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
IMAGE=$(image cart)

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

# The resolved config, for the purchase id and the product token.
if ! docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  fail "setup: docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
  echo '{}' >"$TMP/config.json"
fi
PRODUCT_TOKEN=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
env = (c.get("services", {}).get("cart") or {}).get("environment") or {}
v = env.get("FENNEL_CART_PRODUCT_TOKEN")
sys.stdout.write(v if isinstance(v, str) else "")
' "$TMP/config.json")

# The fixed purchase id, from the PurchaseSubmittedExample in the cart
# contract, which holds the same value as Cart.Router.purchase_id/0.
PURCHASE_ID=$(python3 -I -c '
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r"PurchaseSubmittedExample:.*?purchase_id: \"([0-9a-f-]+)\"", s, re.S)
sys.stdout.write(m.group(1) if m else "")
' contracts/cart.openapi.yaml)
[ -n "$PURCHASE_ID" ] || fail "setup: contracts/cart.openapi.yaml has no PurchaseSubmittedExample purchase_id"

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
RUN_ID="007-$$-$(date +%s%N)"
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

# checkout NAME BASE_URL sends a checkout and records the status in
# $TMP/NAME.status, the headers in $TMP/NAME.headers, the body in
# $TMP/NAME.body, and the UTC time just before the request, in seconds since
# the epoch, in $TMP/NAME.start.
checkout() {
  local name=$1 base=$2
  python3 -I -c 'import time; print(repr(time.time()))' >"$TMP/$name.start"
  curl -s --max-time 30 -X POST -D "$TMP/$name.headers" -o "$TMP/$name.body" -w '%{http_code}' \
    "$base/v1/carts/$CART_ID/checkout" >"$TMP/$name.status" 2>/dev/null || echo 000 >"$TMP/$name.status"
  touch "$TMP/$name.headers" "$TMP/$name.body"
}
status_of() { cat "$TMP/$1.status"; }
body_of() { cat "$TMP/$1.body"; }
ctype_of() { grep -i '^content-type:' "$TMP/$1.headers" | tail -n 1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//'; }

# check_202 NAME checks that NAME's checkout returned 202 with the fixed
# purchase id.
check_202() {
  local name=$1
  if [ "$(status_of "$name")" = "202" ]; then
    pass "$name: status 202"
  else
    fail "$name: status $(status_of "$name"), want 202 (body: $(body_of "$name"))"
  fi
  if python3 -I -c '
import json, sys
sys.exit(0 if json.load(open(sys.argv[1])) == {"purchase_id": sys.argv[2]} else 1)
' "$TMP/$name.body" "$PURCHASE_ID" 2>/dev/null; then
    pass "$name: body is {\"purchase_id\": \"$PURCHASE_ID\"}"
  else
    fail "$name: body is '$(body_of "$name")', want {\"purchase_id\": \"$PURCHASE_ID\"}"
  fi
}

# check_502 NAME PASSWORD checks that NAME's checkout returned 502 with a JSON
# error body whose code is broker_unavailable, without PASSWORD in it.
check_502() {
  local name=$1 password=$2
  if [ "$(status_of "$name")" = "502" ]; then
    pass "$name: status 502"
  else
    fail "$name: status $(status_of "$name"), want 502 (body: $(body_of "$name"))"
  fi
  local ctype; ctype=$(ctype_of "$name")
  if printf '%s' "$ctype" | grep -Eiq '^application/json( *;.*)?$'; then
    pass "$name: Content-Type is $ctype"
  else
    fail "$name: Content-Type is '$ctype', want application/json"
  fi
  if python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
ok = isinstance(d, dict) and d.get("code") == "broker_unavailable" and isinstance(d.get("message"), str)
sys.exit(0 if ok else 1)
' "$TMP/$name.body" 2>/dev/null; then
    pass "$name: body has code broker_unavailable and a string message"
  else
    fail "$name: body is '$(body_of "$name")', want code broker_unavailable and a string message"
  fi
  if grep -qF "$password" "$TMP/$name.body"; then
    fail "$name: body contains the AMQP password"
  else
    pass "$name: body does not contain the AMQP password"
  fi
}

# check_message NAME checks the one message in $TMP/NAME.taken against lines
# 3 to 10, with the checkout's start time from $TMP/NAME.start.
check_message() {
  local name=$1
  python3 -I - "$TMP/$name.taken" "$(cat "$TMP/$name.start")" "$PURCHASE_ID" "contracts/product.openapi.yaml" <<'PY'
import json, re, sys
from datetime import datetime, timezone

taken, start, purchase_id, product_contract = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4]
failed = False

def check(outcome, ok, what):
    global failed
    print(("  ok: " if ok else "  FAIL: ") + "line %s: %s" % (outcome, what))
    failed = failed or not ok

messages = json.load(open(taken))
if len(messages) != 1:
    check(2, False, "took %d messages, want 1: %s" % (len(messages), json.dumps(messages)[:500]))
    sys.exit(1)
m = messages[0]

check(3, m.get("exchange") == "fennel.events", "exchange is %r, want fennel.events" % m.get("exchange"))
check(3, m.get("routing_key") == "purchase.submitted", "routing key is %r, want purchase.submitted" % m.get("routing_key"))

try:
    envelope = json.loads(m.get("payload", ""))
except ValueError:
    check(5, False, "payload is not JSON: %r" % m.get("payload", "")[:300])
    sys.exit(1)

p = m.get("properties", {})
check(4, p.get("delivery_mode") == 2, "delivery_mode is %r, want 2" % p.get("delivery_mode"))
check(4, p.get("content_type") == "application/json", "content_type is %r, want application/json" % p.get("content_type"))
check(4, p.get("type") == "purchase.submitted", "type is %r, want purchase.submitted" % p.get("type"))
check(4, p.get("message_id") == envelope.get("id"), "message_id is %r, envelope id is %r" % (p.get("message_id"), envelope.get("id")))

check(5, isinstance(envelope, dict) and sorted(envelope) == ["data", "id", "occurred_at", "type", "version"],
      "envelope fields are %r" % (sorted(envelope) if isinstance(envelope, dict) else envelope))
uuidv7 = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
check(5, isinstance(envelope.get("id"), str) and bool(uuidv7.match(envelope["id"])), "id %r is a lowercase UUIDv7" % envelope.get("id"))
check(5, envelope.get("type") == "purchase.submitted", "type is %r" % envelope.get("type"))
check(5, envelope.get("version") == 1 and type(envelope.get("version")) is int, "version is %r, want 1" % envelope.get("version"))
occurred = envelope.get("occurred_at")
rfc3339_utc = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$")
if isinstance(occurred, str) and rfc3339_utc.match(occurred):
    frac = re.search(r"\.(\d+)Z$", occurred)
    base = datetime.strptime(occurred[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp()
    t = base + (float("0." + frac.group(1)) if frac else 0.0)
    check(5, t >= start, "occurred_at %s is no earlier than the request start %.6f" % (occurred, start))
else:
    check(5, False, "occurred_at %r is an RFC 3339 UTC timestamp" % occurred)

data = envelope.get("data") or {}
check(7, data.get("purchase_id") == purchase_id, "data.purchase_id is %r, want %r" % (data.get("purchase_id"), purchase_id))

# The SkuBatch and ShippingQuote examples. The host has no YAML library, so
# the test reads the few fields it needs from the example text.
text = open(product_contract).read()
batch = text[text.index("    SkuBatch:"):text.index("    ShippingQuote:")]
quote = text[text.index("    ShippingQuote:"):]
quote = quote[:quote.index("\n  responses:")]
skus = []
for block in re.split(r"\n          - sku_id: ", batch)[1:]:
    def field(name):
        f = re.search(r'\n            %s: "([^"]*)"' % name, block)
        return f.group(1) if f else None
    price = re.search(r'price: \{ amount: "([^"]+)", currency: "([^"]+)" \}', block)
    skus.append({
        "sku_id": block.split('"')[1],
        "shop_id": field("shop_id"),
        "sku_code": field("sku_code"),
        "name": field("name"),
        "description": field("description"),
        "unit_price": price.group(1),
        "currency": price.group(2),
    })
costs = re.findall(r'- sku_id: "([^"]+)"\n\s+cost: \{ amount: "([^"]+)", currency: "([^"]+)" \}', quote)
total = re.search(r'total: \{ amount: "([^"]+)", currency: "([^"]+)" \}', quote)

lines = data.get("lines") or []
check(8, [l.get("sku_id") for l in lines] == ["019df244-fa20-72b6-a1cf-300ff7354d1d", "019dfdbc-4f70-7952-bc65-165ee40433e7"],
      "line sku_ids are %r" % [l.get("sku_id") for l in lines])
check(8, [l.get("shop_id") for l in lines] == ["shop_42", "shop_7"], "line shop_ids are %r" % [l.get("shop_id") for l in lines])
by_id = {s["sku_id"]: s for s in skus}
for line in lines:
    sku = by_id.get(line.get("sku_id"), {})
    for key in ("sku_code", "name", "unit_price", "currency", "shop_id"):
        check(8, sku.get(key) is not None and line.get(key) == sku.get(key),
              "%s %s is %r, the SkuBatch example has %r" % (line.get("sku_id"), key, line.get(key), sku.get(key)))
if lines:
    want = by_id.get(lines[0].get("sku_id"), {}).get("description")
    check(8, want is not None and lines[0].get("description") == want, "the first line's description is %r, want %r" % (lines[0].get("description"), want))

shipping = data.get("shipping") or {}
check(9, shipping.get("currency") == "GBP", "shipping currency is %r, want GBP" % shipping.get("currency"))
check(9, shipping.get("total") == "3.9500" and total and total.group(1) == "3.9500", "shipping total is %r, want 3.9500" % shipping.get("total"))
want_lines = [{"sku_id": s, "cost": a} for s, a, _ in costs]
check(9, len(want_lines) == 2 and shipping.get("lines") == want_lines,
      "shipping lines are %r, want %r" % (shipping.get("lines"), want_lines))

amounts = [shipping.get("total")] + [l.get("cost") for l in shipping.get("lines") or []] + [l.get("unit_price") for l in lines]
check(10, len(amounts) == 5 and all(isinstance(a, str) and re.match(r"^-?\d+\.\d{4}$", a) for a in amounts),
      "every amount is a string with four decimal places: %r" % amounts)

sys.exit(1 if failed else 0)
PY
  [ $? -eq 0 ] || failed=1
}

# free_port prints a loopback port that nothing listens on.
free_port() {
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# wait_healthz BASE_URL waits up to 60 seconds for a 200 from BASE_URL/healthz.
wait_healthz() {
  local status=000 deadline=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$1/healthz" || true)
    [ "$status" = "200" ] && return 0
    sleep 1
  done
  return 1
}

# run_cart NAME AMQP_URL starts the cart image detached on $NETWORK, with the
# given AMQP URL, published on a free loopback port, and waits for /healthz.
# It sets CART_BASE to the base URL and CART_NAME to the container name, and
# returns non-zero if the container does not answer in time. It runs in this
# shell, not a subshell, so the cleanup sees every container it starts.
run_cart() {
  local name=$1 url=$2
  local port; port=$(free_port)
  CART_NAME="$PROJECT-acc-007-$name-$$"
  CONTAINERS+=("$CART_NAME")
  if ! docker run -d --rm --name "$CART_NAME" --network "$NETWORK" -p "127.0.0.1:$port:4000" \
    -e "FENNEL_CART_PRODUCT_URL=http://product:8080/v1" -e "FENNEL_CART_PRODUCT_TOKEN=${PRODUCT_TOKEN:-acceptance-token}" \
    -e "FENNEL_CART_AMQP_URL=$url" "$IMAGE" >"$TMP/$name.run" 2>&1; then
    echo "docker run failed: $(tail -n 5 "$TMP/$name.run")" >&2
    return 1
  fi
  if ! wait_healthz "http://127.0.0.1:$port"; then
    echo "no 200 from /healthz within 60 seconds; logs: $(docker logs "$CART_NAME" 2>&1 | tail -n 10)" >&2
    return 1
  fi
  CART_BASE="http://127.0.0.1:$port"
}

# wait_log CONTAINER TEXT waits up to 30 seconds for TEXT in the container's
# log.
wait_log() {
  local deadline=$((SECONDS + 30))
  while [ "$SECONDS" -lt "$deadline" ]; do
    docker logs "$1" 2>&1 | grep -qF "$2" && return 0
    sleep 1
  done
  return 1
}

# check_log_clean CONTAINER PASSWORD checks that no line of the container's
# log holds PASSWORD.
check_log_clean() {
  if docker logs "$1" 2>&1 | grep -qF "$2"; then
    fail "the log of $1 contains the AMQP password"
  else
    pass "the log of $1 does not contain the AMQP password"
  fi
}

echo "Setup: docker compose build cart, so the image $IMAGE is current."
if ! docker compose build cart >"$TMP/build.out" 2>&1; then
  fail "setup: docker compose build cart exited non-zero:"
  tail -n 20 "$TMP/build.out" | sed 's/^/    /'
fi

echo "Setup: docker compose up -d --wait rabbitmq product cart."
stack_up=0
BASE=""
API=""
if docker compose up -d --wait rabbitmq product cart >"$TMP/up.out" 2>&1; then
  stack_up=1
  BASE=$(service_url cart 4000)
  API="$(service_url rabbitmq 15672)/api"
else
  fail "setup: docker compose up -d --wait rabbitmq product cart exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi

echo "Setup: declare a test queue bound to $EXCHANGE with routing key $KEY, so the test reads every message its checkouts publish."
queue_ok=0
if [ "$stack_up" != 1 ]; then
  fail "setup: the stack is not up, so the test declares no test queue"
elif test_queue submitted "$KEY" 2>"$TMP/tq.err"; then
  TQ=$TEST_QUEUE
  queue_ok=1
else
  fail "setup: $(cat "$TMP/tq.err")"
fi

# cart may still be connecting to rabbitmq once its container reports
# healthy, so the first checkout gets up to 30 seconds to succeed. A 502
# publishes nothing.
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  deadline=$((SECONDS + 30))
  while :; do
    checkout compose "$BASE"
    [ "$(status_of compose)" = "202" ] && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
fi

# Outcome 1
echo "Outcome 1: with the Compose stack up, checkout on $BASE returns 202 with {\"purchase_id\": <the fixed purchase id>}."
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  check_202 compose
else
  fail "the stack is not up, or the test queue was not declared"
fi

# Outcome 2
echo "Outcome 2: after that checkout, the queue holds exactly one more message than before it, and product.order.accepted holds no more than before."
# The test never counts a service queue, which a service may consume. It
# proves the line as task 009 restates it: the checkout delivers exactly one
# message to the test queue, which was empty before it. cart waits for the
# broker's confirm before it returns 202, and the broker confirms once the
# message is in every queue it routes to, so the test queue holds the message
# when the test takes it. The second half of the line goes: once order
# publishes order.accepted for each Purchase, a message with that key no
# longer shows that cart published it. Outcome 3 checks the routing key of the
# message itself.
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  status=$(take_test "$TQ" "$TMP/compose.taken")
  if [ "$status" = "200" ] && python3 -I -c 'import json, sys; sys.exit(0 if len(json.load(open(sys.argv[1]))) == 1 else 1)' "$TMP/compose.taken"; then
    pass "the checkout delivered exactly one message to the test queue"
  else
    fail "taking from the test queue: status $status: $(head -c 500 "$TMP/compose.taken")"
  fi
else
  fail "the stack is not up, or the test queue was not declared"
  echo '[]' >"$TMP/compose.taken"
fi

# Outcomes 3 to 10
echo "Outcomes 3 to 10: the message's exchange, routing key, properties, envelope and data."
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  check_message compose
else
  fail "the stack is not up, or the test queue was not declared"
fi

# Outcome 11
echo "Outcome 11: checkout returns 202 only after the broker confirmed the message, so the message is in the queue when the 202 arrives."
# A checkout returns 202, and the test takes the message off the test queue
# straight after it.
# The unit tests in apps/cart cover the order of the confirm and the 202, the
# nack and the 5-second bound, which the running broker cannot be made to
# give.
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  checkout confirmed "$BASE"
  check_202 confirmed
  status=$(take_test "$TQ" "$TMP/confirmed.taken")
  if [ "$status" = "200" ] && python3 -I -c 'import json, sys; sys.exit(0 if len(json.load(open(sys.argv[1]))) == 1 else 1)' "$TMP/confirmed.taken"; then
    pass "the message was in the test queue as soon as checkout returned 202"
  else
    fail "straight after the 202, taking from the test queue gave status $status: $(head -c 500 "$TMP/confirmed.taken")"
  fi
else
  fail "the stack is not up, or the test queue was not declared"
fi

# Outcome 12
echo "Outcome 12: a cart container whose AMQP URL names a host at which nothing listens starts, reports healthy and returns 502 on checkout."
# product is on the Compose network, and listens on 8080 only.
if run_cart no_listener "amqp://cart:$CART_PASSWORD@product:5672"; then
  pass "no_listener: the container started and /healthz returned 200"
  if wait_log "$CART_NAME" "cannot connect to the broker"; then
    pass "no_listener: the container logged its failed connection attempt"
  else
    fail "no_listener: no failed connection attempt in the log within 30 seconds"
  fi
  checkout no_listener "$CART_BASE"
  check_502 no_listener "$CART_PASSWORD"
  check_log_clean "$CART_NAME" "$CART_PASSWORD"
else
  fail "setup: the no_listener container did not start and answer /healthz"
fi

# Outcome 13
echo "Outcome 13: a cart container whose AMQP URL holds the cart user with a wrong password returns 502 on checkout."
WRONG_PASSWORD="wrong-password-$$"
if run_cart wrong_password "amqp://cart:$WRONG_PASSWORD@rabbitmq:5672"; then
  if wait_log "$CART_NAME" "cannot connect to the broker"; then
    pass "wrong_password: the container logged its failed connection attempt"
  else
    fail "wrong_password: no failed connection attempt in the log within 30 seconds"
  fi
  checkout wrong_password "$CART_BASE"
  check_502 wrong_password "$WRONG_PASSWORD"
  check_log_clean "$CART_NAME" "$WRONG_PASSWORD"
else
  fail "setup: the wrong_password container did not start and answer /healthz"
fi

# Outcomes 14 and 15
echo "Outcomes 14 and 15: every 502 above has Content-Type application/json, code broker_unavailable and no AMQP password."
# check_502 checked both for each 502 above. This line fails if none ran.
if [ -f "$TMP/no_listener.status" ] && [ -f "$TMP/wrong_password.status" ]; then
  pass "both 502 responses were checked"
else
  fail "a 502 response was not checked"
fi

# Outcome 16
echo "Outcome 16: after the connection to the broker drops, cart reconnects without a restart, and a later checkout returns 202 and publishes the message."
# connection_name NAME prints the management API name of the connection from
# the container NAME, matched on its address on $NETWORK.
connection_name() {
  local ip
  ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NETWORK\").IPAddress}}" "$1" 2>/dev/null)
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
if [ "$queue_ok" != 1 ]; then
  fail "the test queue was not declared, so nothing is published"
elif run_cart reconnect "$AMQP_URL"; then
  started=$(docker inspect -f '{{.State.StartedAt}}' "$CART_NAME")
  if first=$(wait_connection "$CART_NAME"); then
    pass "reconnect: the container holds the connection $first"
    status=$(api DELETE "/connections/$(python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$first")")
    if [ "$status" = "204" ]; then
      pass "reconnect: the management API closed $first"
    else
      fail "reconnect: closing $first gave status $status: $(head -c 300 "$TMP/api.out")"
    fi
    if second=$(wait_connection "$CART_NAME" "$first"); then
      pass "reconnect: the container opened a new connection, $second"
    else
      fail "reconnect: no new connection from the container within 30 seconds"
    fi
    if wait_log "$CART_NAME" "lost the connection to the broker"; then
      pass "reconnect: the container logged the lost connection"
    else
      fail "reconnect: no lost connection in the log"
    fi
    deadline=$((SECONDS + 30))
    while :; do
      checkout reconnect "$CART_BASE"
      [ "$(status_of reconnect)" = "202" ] && break
      [ "$SECONDS" -ge "$deadline" ] && break
      sleep 1
    done
    check_202 reconnect
    status=$(take_test "$TQ" "$TMP/reconnect.taken")
    if [ "$status" = "200" ] && python3 -I -c '
import json, sys
m = json.load(open(sys.argv[1]))
sys.exit(0 if len(m) == 1 and json.loads(m[0]["payload"])["data"]["purchase_id"] == sys.argv[2] else 1)
' "$TMP/reconnect.taken" "$PURCHASE_ID" 2>/dev/null; then
      pass "reconnect: the test queue held one message, purchase.submitted for the fixed purchase id"
    else
      fail "reconnect: took status $status: $(head -c 500 "$TMP/reconnect.taken")"
    fi
    now_started=$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}' "$CART_NAME")
    if [ "$now_started" = "$started 0 true" ]; then
      pass "reconnect: the container did not restart"
    else
      fail "reconnect: the container state is '$now_started', started at $started"
    fi
    check_log_clean "$CART_NAME" "$CART_PASSWORD"
  else
    fail "reconnect: no connection from the container within 30 seconds"
  fi
else
  fail "setup: the reconnect container did not start and answer /healthz"
fi

# Outcome 17
echo "Outcome 17: the release refuses to start when FENNEL_CART_AMQP_URL is unset, empty or only whitespace, and its error names the variable."
for case in unset empty blank; do
  args=(-e "FENNEL_CART_PRODUCT_URL=http://product:8080/v1" -e "FENNEL_CART_PRODUCT_TOKEN=acceptance-token")
  case $case in
    empty) args+=(-e "FENNEL_CART_AMQP_URL=") ;;
    blank) args+=(-e "FENNEL_CART_AMQP_URL=   ") ;;
  esac
  cname="$PROJECT-acc-007-refuse-$case-$$"
  CONTAINERS+=("$cname")
  timeout 60 docker run --rm --name "$cname" "${args[@]}" "$IMAGE" >"$TMP/refuse.out" 2>&1
  code=$?
  if [ "$code" != 0 ] && [ "$code" != 124 ] && grep -qF FENNEL_CART_AMQP_URL "$TMP/refuse.out"; then
    pass "$case: the release exited $code, naming FENNEL_CART_AMQP_URL"
  else
    fail "$case: the release exited $code: $(tail -n 5 "$TMP/refuse.out")"
  fi
done

# Outcome 18
echo "Outcome 18: POST /v1/carts and add publish no message, and keep their status codes and bodies."
if [ "$stack_up" = 1 ] && [ "$queue_ok" = 1 ]; then
  create=$(curl -s --max-time 10 -X POST -o "$TMP/create.body" -w '%{http_code}' "$BASE/v1/carts" || echo 000)
  if [ "$create" = "201" ] && python3 -I -c '
import json, sys
sys.exit(0 if json.load(open(sys.argv[1])) == {"id": sys.argv[2]} else 1)
' "$TMP/create.body" "$CART_ID" 2>/dev/null; then
    pass "POST /v1/carts: 201 with the fixed cart id"
  else
    fail "POST /v1/carts: status $create, body $(cat "$TMP/create.body")"
  fi
  add=$(curl -s --max-time 30 -X POST -H 'Content-Type: application/json' \
    --data-binary "{\"sku_id\":\"$SKU_ID\",\"quantity\":2}" -o "$TMP/add.body" -w '%{http_code}' \
    "$BASE/v1/carts/$CART_ID/items" || echo 000)
  if [ "$add" = "201" ] && python3 -I -c '
import json, sys
sys.exit(0 if json.load(open(sys.argv[1])) == {"sku_id": sys.argv[2], "quantity": 2} else 1)
' "$TMP/add.body" "$SKU_ID" 2>/dev/null; then
    pass "add: 201 with the echo"
  else
    fail "add: status $add, body $(cat "$TMP/add.body")"
  fi
  # Every earlier message was taken off the test queue, so it is empty unless
  # create or add published one with routing key $KEY, as the service queue
  # order.purchase.submitted would hold it.
  status=$(take_test "$TQ" "$TMP/create_add.taken")
  if [ "$status" = "200" ] && python3 -I -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1])) == [] else 1)' "$TMP/create_add.taken"; then
    pass "the test queue holds no message"
  else
    fail "the test queue: status $status: $(head -c 500 "$TMP/create_add.taken")"
  fi
else
  fail "the stack is not up, or the test queue was not declared"
fi

exit "$failed"
