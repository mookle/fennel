#!/usr/bin/env bash
# Acceptance test for task 005-cart-calls-product-on-add: on POST
# /v1/carts/{id}/items, cart calls GET /v1/skus:batchGet on product with its
# bearer token, returns the echo when product answers 200, and returns 502 when
# the call fails. It starts what it needs with `docker compose up` and never
# runs `docker compose down` or removes volumes, because the developer's own
# stack may be running. Lines 12 to 14 run the built image with `docker run`
# on free loopback ports, so they never stop, restart or reconfigure a Compose
# service.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

COMPOSE_URL="http://product:8080/v1"
# Since task 007 the release refuses to start without a broker URL. These
# containers never check out, so the URL needs no broker behind it.
AMQP_URL="amqp://cart:cart-password@rabbitmq:5672"
SKU_ID="0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
CART_ID="019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80"
ITEM_BODY="{\"sku_id\":\"$SKU_ID\",\"quantity\":2}"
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
cleanup() {
  for c in "${CONTAINERS[@]}"; do docker rm -f "$c" >/dev/null 2>&1 || true; done
  rm -rf "$TMP"
}
trap cleanup EXIT

# The resolved config.
if ! docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  fail "setup: docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
  echo '{}' >"$TMP/config.json"
fi

# The token product accepts from cart, from the resolved config.
TOKEN=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
env = (c.get("services", {}).get("product") or {}).get("environment") or {}
v = env.get("FENNEL_PRODUCT_TOKEN_CART")
sys.stdout.write(v if isinstance(v, str) else "")
' "$TMP/config.json")
[ -n "$TOKEN" ] || fail "setup: product's FENNEL_PRODUCT_TOKEN_CART is absent or empty in the resolved config"

# add NAME BASE_URL sends the add with ITEM_BODY and records the status in
# $TMP/NAME.status, the headers in $TMP/NAME.headers and the body in
# $TMP/NAME.body. The timeout covers Req's retries, about 7 seconds.
add() {
  local name=$1 base=$2
  curl -s --max-time 30 -X POST -H 'Content-Type: application/json' --data-binary "$ITEM_BODY" \
    -D "$TMP/$name.headers" -o "$TMP/$name.body" -w '%{http_code}' \
    "$base/v1/carts/$CART_ID/items" >"$TMP/$name.status" 2>/dev/null || echo 000 >"$TMP/$name.status"
  touch "$TMP/$name.headers" "$TMP/$name.body"
}
status_of() { cat "$TMP/$1.status"; }
body_of() { cat "$TMP/$1.body"; }
ctype_of() { grep -i '^content-type:' "$TMP/$1.headers" | tail -n 1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//'; }

# check_echo NAME checks that NAME's add returned 201 with the echo.
check_echo() {
  local name=$1
  if [ "$(status_of "$name")" = "201" ]; then
    pass "$name: status 201"
  else
    fail "$name: status $(status_of "$name"), want 201 (body: $(body_of "$name"))"
  fi
  if python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d == {"sku_id": sys.argv[2], "quantity": 2} else 1)
' "$TMP/$name.body" "$SKU_ID" 2>/dev/null; then
    pass "$name: body echoes sku_id and quantity"
  else
    fail "$name: body is '$(body_of "$name")', want {\"sku_id\":\"$SKU_ID\",\"quantity\":2}"
  fi
}

# check_502 NAME checks that NAME's add returned 502 with a JSON error body
# whose code is product_unavailable, and that the body holds no token.
check_502() {
  local name=$1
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
ok = isinstance(d, dict) and d.get("code") == "product_unavailable" and isinstance(d.get("message"), str)
sys.exit(0 if ok else 1)
' "$TMP/$name.body" 2>/dev/null; then
    pass "$name: body has code product_unavailable and a string message"
  else
    fail "$name: body is '$(body_of "$name")', want code product_unavailable and a string message"
  fi
  if [ -n "$TOKEN" ] && grep -qF "$TOKEN" "$TMP/$name.body"; then
    fail "$name: body contains the token"
  else
    pass "$name: body does not contain the token"
  fi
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

# run_cart NAME URL TOKEN [DOCKER_ARGS...] starts the cart image detached,
# with the given product URL and token, published on a free loopback port,
# and waits for /healthz. It sets CART_BASE to the base URL, and returns
# non-zero if the container does not answer in time. It runs in this shell,
# not a subshell, so the cleanup sees every container it starts.
run_cart() {
  local name=$1 url=$2 token=$3; shift 3
  local port; port=$(free_port)
  local cname="$PROJECT-acc-005-$name-$$"
  CONTAINERS+=("$cname")
  if ! docker run -d --rm --name "$cname" -p "127.0.0.1:$port:4000" \
    -e "FENNEL_CART_PRODUCT_URL=$url" -e "FENNEL_CART_PRODUCT_TOKEN=$token" \
    -e "FENNEL_CART_AMQP_URL=$AMQP_URL" \
    "$@" "$IMAGE" >"$TMP/$name.run" 2>&1; then
    echo "docker run failed: $(tail -n 5 "$TMP/$name.run")" >&2
    return 1
  fi
  if ! wait_healthz "http://127.0.0.1:$port"; then
    echo "no 200 from /healthz within 60 seconds; logs: $(docker logs "$cname" 2>&1 | tail -n 10)" >&2
    return 1
  fi
  CART_BASE="http://127.0.0.1:$port"
}

echo "Setup: docker compose build cart, so the image $IMAGE is current."
if ! docker compose build cart >"$TMP/build.out" 2>&1; then
  fail "setup: docker compose build cart exited non-zero:"
  tail -n 20 "$TMP/build.out" | sed 's/^/    /'
fi

echo "Setup: docker compose up -d --wait product cart."
stack_up=0
BASE=""
if docker compose up -d --wait product cart >"$TMP/up.out" 2>&1; then
  stack_up=1
  BASE=$(service_url cart 4000)
else
  fail "setup: docker compose up -d --wait product cart exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi

# Outcome 11
echo "Outcome 11: with the Compose stack up, add on $BASE with {\"sku_id\":\"<uuid>\",\"quantity\":2} returns 201 with the echo."
if [ "$stack_up" = 1 ]; then
  # product may still be migrating its database once its container runs, so
  # the add gets up to 60 seconds to succeed.
  deadline=$((SECONDS + 60))
  while :; do
    add compose "$BASE"
    [ "$(status_of compose)" = "201" ] && break
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
  check_echo compose
else
  fail "the stack is not up"
fi

# Outcome 12
echo "Outcome 12: a cart container on $NETWORK, with URL $COMPOSE_URL and a token product does not accept, returns 502 on add."
if run_cart bad_token "$COMPOSE_URL" "not-a-product-token" --network "$NETWORK"; then
  add bad_token "$CART_BASE"
  check_502 bad_token
  if grep -qF "not-a-product-token" "$TMP/bad_token.body"; then
    fail "bad_token: body contains the token the container holds"
  else
    pass "bad_token: body does not contain the token the container holds"
  fi
else
  fail "setup: the bad_token container did not start"
fi

# Outcome 13
echo "Outcome 13: a cart container with the token product accepts and a URL at which nothing listens returns 502 on add."
if [ -z "$TOKEN" ]; then
  fail "no token from the resolved config"
elif run_cart no_listener "http://127.0.0.1:1/v1" "$TOKEN" --network "$NETWORK"; then
  add no_listener "$CART_BASE"
  check_502 no_listener
else
  fail "setup: the no_listener container did not start"
fi

# Outcome 14
echo "Outcome 14: cart starts and passes its healthcheck while product is not running."
# The container sits on Docker's default network, where no product runs, so
# the Compose URL of product names no host it can reach. The Compose
# healthcheck of cart runs in it as Compose would run it.
HEALTH=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
t = ((c.get("services", {}).get("cart") or {}).get("healthcheck") or {}).get("test") or []
if not t or t[0] != "CMD":
    sys.exit(1)
# The resolved config keeps the $$ escape, which Compose turns into $ when it
# runs the check.
sys.stdout.write("\0".join(a.replace("$$", "$") for a in t[1:]))
' "$TMP/config.json" | tr '\0' '\n')
if [ -z "$HEALTH" ]; then
  fail "the resolved config has no CMD healthcheck for cart"
elif run_cart no_product "$COMPOSE_URL" "${TOKEN:-acceptance-token}"; then
  pass "no_product: the container started and /healthz returned 200"
  mapfile -t health_cmd <<<"$HEALTH"
  if docker exec "$PROJECT-acc-005-no_product-$$" "${health_cmd[@]}" >"$TMP/health.out" 2>&1; then
    pass "no_product: the Compose healthcheck exits 0"
  else
    fail "no_product: the Compose healthcheck exits non-zero: $(tail -n 5 "$TMP/health.out")"
  fi
  if docker exec "$PROJECT-acc-005-no_product-$$" bash -c 'exec 3<>/dev/tcp/product/8080' >/dev/null 2>&1; then
    fail "no_product: the container reaches product at product:8080, so the check proves nothing"
  else
    pass "no_product: the container cannot reach product at product:8080"
  fi
else
  fail "the no_product container did not start and answer /healthz"
fi

exit "$failed"
