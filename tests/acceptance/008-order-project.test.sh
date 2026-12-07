#!/usr/bin/env bash
# Acceptance test for task 008-order-project: order runs as a container in
# Compose on its own Postgres, order-db, migrates it at start, and reports
# through /healthz whether the database answers. It starts what it needs with
# `docker compose up` and never runs `docker compose down`, stops a Compose
# service or removes a Compose volume, because the developer's own stack may
# be running. Lines 7 to 10 run the built image with `docker run`, beside a
# Postgres container of the test's own, and remove both afterwards.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

# Since task 010 the release also requires FENNEL_ORDER_AMQP_URL. The
# containers this test runs get a URL at which nothing listens, so they start
# and serve, and consume nothing from the broker.
AMQP_URL="amqp://order:order-password@127.0.0.1:1"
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
# port_var_unset VAR succeeds when VAR is unset where Compose reads it, in the
# shell and in .env, so its service publishes on its default host port.
port_var_unset() { ! docker compose config --environment 2>/dev/null | grep -q "^$1="; }
IMAGE=$(image order)

TMP=$(mktemp -d)
CONTAINERS=()
cleanup() {
  # -v removes the anonymous volume of the test's own Postgres.
  for c in "${CONTAINERS[@]}"; do docker rm -f -v "$c" >/dev/null 2>&1 || true; done
  rm -rf "$TMP"
}
trap cleanup EXIT

# get BASE_URL NAME requests BASE_URL/healthz with no Authorization header,
# and records the status in $TMP/NAME.status, the headers in
# $TMP/NAME.headers and the body in $TMP/NAME.body.
get() {
  local base=$1 name=$2
  curl -s --max-time 5 -H 'Authorization:' -D "$TMP/$name.headers" -o "$TMP/$name.body" \
    -w '%{http_code}' "$base/healthz" >"$TMP/$name.status" 2>/dev/null || echo 000 >"$TMP/$name.status"
  touch "$TMP/$name.headers" "$TMP/$name.body"
}
status_of() { cat "$TMP/$1.status"; }
body_of() { cat "$TMP/$1.body"; }
ctype_of() { grep -i '^content-type:' "$TMP/$1.headers" | tail -n 1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//'; }

# wait_status BASE_URL NAME WANT polls BASE_URL/healthz for up to 60 seconds,
# until it returns WANT, and leaves the last answer under NAME.
wait_status() {
  local base=$1 name=$2 want=$3 deadline=$((SECONDS + 60))
  while :; do
    get "$base" "$name"
    [ "$(status_of "$name")" = "$want" ] && return 0
    [ "$SECONDS" -ge "$deadline" ] && return 1
    sleep 1
  done
}

# check_answer NAME STATUS BODY checks NAME's answer for the status, an
# application/json Content-Type and the exact body.
check_answer() {
  local name=$1 want_status=$2 want_body=$3
  if [ "$(status_of "$name")" = "$want_status" ]; then
    pass "$name: status $want_status"
  else
    fail "$name: status $(status_of "$name"), want $want_status (body: $(body_of "$name"))"
  fi
  local ctype; ctype=$(ctype_of "$name")
  if printf '%s' "$ctype" | grep -Eiq '^application/json( *;.*)?$'; then
    pass "$name: Content-Type is $ctype"
  else
    fail "$name: Content-Type is '$ctype', want application/json"
  fi
  if [ "$(body_of "$name")" = "$want_body" ]; then
    pass "$name: body is $want_body"
  else
    fail "$name: body is '$(body_of "$name")', want $want_body"
  fi
}

# free_port prints a loopback port that nothing listens on.
free_port() {
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# Outcome 1
echo "Outcome 1: docker compose build order exits 0 from the repository root."
if docker compose build order >"$TMP/build.out" 2>&1; then
  pass "build exited 0"
else
  fail "docker compose build order exited non-zero:"
  tail -n 20 "$TMP/build.out" | sed 's/^/    /'
fi

# The resolved config.
if ! docker compose config --format json >"$TMP/config.json" 2>"$TMP/config.err"; then
  fail "setup: docker compose config --format json exited non-zero: $(head -c 500 "$TMP/config.err")"
  echo '{}' >"$TMP/config.json"
fi

# Outcome 12 is checked with outcome 2, so the set of running services is
# captured before this test starts anything.
before=$(docker compose ps --services --status running 2>/dev/null | sort)

# Outcome 2
echo "Outcome 2: docker compose up -d --wait order exits 0, and order and order-db report healthy."
stack_up=0
BASE=""
if docker compose up -d --wait order >"$TMP/up.out" 2>&1; then
  stack_up=1
  BASE=$(service_url order 4001)
  pass "up -d --wait order exited 0"
else
  fail "docker compose up -d --wait order exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi
for svc in order order-db; do
  health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' \
    "$(docker compose ps -q "$svc" 2>/dev/null)" 2>/dev/null)
  if [ "$health" = "healthy" ]; then
    pass "$svc reports healthy"
  else
    fail "$svc reports '$health', want healthy"
  fi
done

# Outcome 12
echo "Outcome 12: docker compose up -d --wait order starts no service other than order and order-db."
after=$(docker compose ps --services --status running 2>/dev/null | sort)
started=$(comm -13 <(echo "$before") <(echo "$after") | grep -vx -e order -e order-db | tr '\n' ' ')
if [ -z "$started" ]; then
  pass "no other service started"
else
  fail "up -d --wait order started other services: $started"
fi
if python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1])).get("services", {})
deps = lambda n: set((s.get(n) or {}).get("depends_on") or {})
sys.exit(0 if deps("order") == {"order-db"} and deps("order-db") == set() else 1)
' "$TMP/config.json"; then
  pass "order depends only on order-db, and order-db on nothing"
else
  fail "order depends on more than order-db, or order-db depends on a service"
fi

# Outcome 3
echo "Outcome 3: GET /healthz on order returns 200 with {\"status\":\"ok\"} to a request with no Authorization header."
if [ "$stack_up" = 1 ]; then
  get "$BASE" compose
  check_answer compose 200 '{"status":"ok"}'
else
  fail "the stack is not up"
fi

# Outcome 4
echo "Outcome 4: order publishes only 4001 on host 127.0.0.1 and host port 4001, and order-db only 5432 on host 127.0.0.1 and host port 54322, the defaults."
# Since task 013 each host port follows its variable, so the check proves the
# host IP and the container port always, and the host port only when the
# variable is unset and the port is the default.
for spec in "order 4001 4001 FENNEL_ORDER_HOST_PORT" "order-db 5432 54322 FENNEL_ORDER_DB_HOST_PORT"; do
  read -r svc target published var <<<"$spec"
  port_var_unset "$var" || published=""
  if python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1])).get("services", {})
ports = (s.get(sys.argv[2]) or {}).get("ports") or []
want = [{"target": int(sys.argv[3]), "host_ip": "127.0.0.1"}]
got = [{"target": p.get("target"), "host_ip": p.get("host_ip")} for p in ports]
if got != want:
    sys.exit(1)
sys.exit(0 if not sys.argv[4] or str(ports[0].get("published")) == sys.argv[4] else 1)
' "$TMP/config.json" "$svc" "$target" "$published"; then
    pass "$svc publishes only $target on 127.0.0.1:${published:-<port>}"
  else
    fail "$svc does not publish exactly $target on 127.0.0.1:${published:-<port>}"
  fi
done

# Outcome 5
echo "Outcome 5: docker compose exec order id -u prints a user id other than 0."
uid=$(docker compose exec -T order id -u 2>/dev/null | tr -d '\r')
if [[ "$uid" =~ ^[0-9]+$ ]] && [ "$uid" != "0" ]; then
  pass "id -u prints $uid"
else
  fail "id -u prints '$uid', want a non-zero user id"
fi

# Outcome 6
echo "Outcome 6: the order database holds schema_migrations and no other table in public."
tables=$(docker compose exec -T order-db psql -U order -d order -Atc \
  "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename" 2>"$TMP/psql.err" | tr -d '\r')
if [ "$tables" = "schema_migrations" ]; then
  pass "public holds only schema_migrations"
else
  fail "public holds '$(echo "$tables" | tr '\n' ' ')', want only schema_migrations $(head -c 300 "$TMP/psql.err")"
fi

# The test's own Postgres for lines 7 and 8, on the Compose network, so line 7
# can stop it without touching order-db.
DB="$PROJECT-acc-008-db-$$"
ORDER="$PROJECT-acc-008-order-$$"
CONTAINERS+=("$ORDER" "$DB")
own_db=0
if docker run -d --name "$DB" --network "$NETWORK" \
  -e POSTGRES_DB=order -e POSTGRES_USER=order -e POSTGRES_PASSWORD=order \
  postgres:18 >"$TMP/db.run" 2>&1; then
  # The entrypoint's first server listens on the socket only, so a ready TCP
  # connection means the real server is up.
  deadline=$((SECONDS + 60))
  until docker exec "$DB" pg_isready -h 127.0.0.1 -U order -d order >/dev/null 2>&1; do
    [ "$SECONDS" -ge "$deadline" ] && break
    sleep 1
  done
  docker exec "$DB" pg_isready -h 127.0.0.1 -U order -d order >/dev/null 2>&1 && own_db=1
fi
[ "$own_db" = 1 ] || fail "setup: the test's own Postgres did not become ready: $(tail -n 5 "$TMP/db.run")"

port=$(free_port)
OWN_BASE="http://127.0.0.1:$port"
own_order=0
if [ "$own_db" = 1 ] && docker run -d --name "$ORDER" --network "$NETWORK" -p "127.0.0.1:$port:4001" \
  -e "FENNEL_ORDER_DSN=postgres://order:order@$DB:5432/order" -e "FENNEL_ORDER_AMQP_URL=$AMQP_URL" \
  "$IMAGE" >"$TMP/order.run" 2>&1; then
  if wait_status "$OWN_BASE" own_up 200; then
    own_order=1
  else
    fail "setup: the test's order container gave no 200 within 60 seconds; logs: $(docker logs "$ORDER" 2>&1 | tail -n 10)"
  fi
else
  fail "setup: the test's order container did not start: $(tail -n 5 "$TMP/order.run" 2>/dev/null)"
fi
started_at=$(docker inspect -f '{{.State.StartedAt}}' "$ORDER" 2>/dev/null)

# The Compose healthcheck of order, as the resolved config holds it.
HEALTH=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
t = ((c.get("services", {}).get("order") or {}).get("healthcheck") or {}).get("test") or []
if not t or t[0] != "CMD":
    sys.exit(1)
# The resolved config keeps the $$ escape, which Compose turns into $ when it
# runs the check.
sys.stdout.write("\0".join(a.replace("$$", "$") for a in t[1:]))
' "$TMP/config.json" | tr '\0' '\n')
[ -n "$HEALTH" ] || fail "the resolved config has no CMD healthcheck for order"
mapfile -t health_cmd <<<"$HEALTH"

# Outcome 7
echo "Outcome 7: while the database is unreachable, /healthz returns 503 with {\"status\":\"unavailable\"}, and the Compose healthcheck fails."
if [ "$own_order" = 1 ]; then
  if docker stop "$DB" >/dev/null 2>&1; then
    wait_status "$OWN_BASE" db_down 503
    check_answer db_down 503 '{"status":"unavailable"}'
    if [ -z "$HEALTH" ]; then
      fail "no healthcheck to run"
    elif docker exec "$ORDER" "${health_cmd[@]}" >"$TMP/health.out" 2>&1; then
      fail "the Compose healthcheck exits 0 while the database is down"
    else
      pass "the Compose healthcheck exits non-zero while the database is down"
    fi
  else
    fail "setup: could not stop the test's own Postgres"
  fi
else
  fail "the test's order container is not up"
fi

# Outcome 8
echo "Outcome 8: when the database is reachable again, /healthz returns 200 without a restart of order."
if [ "$own_order" = 1 ] && docker start "$DB" >/dev/null 2>&1; then
  wait_status "$OWN_BASE" db_back 200
  check_answer db_back 200 '{"status":"ok"}'
  if [ "$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$ORDER" 2>/dev/null)" = "$started_at 0" ]; then
    pass "the order container did not restart"
  else
    fail "the order container restarted"
  fi
  if [ -n "$HEALTH" ] && docker exec "$ORDER" "${health_cmd[@]}" >"$TMP/health.out" 2>&1; then
    pass "the Compose healthcheck exits 0 again"
  else
    fail "the Compose healthcheck still fails once the database is back"
  fi
else
  fail "the test's order container is not up, or its Postgres did not start again"
fi

# run_release NAME [DOCKER_ARGS...] runs the order image in the foreground for
# up to 90 seconds, and records its exit code in $TMP/NAME.exit and its output
# in $TMP/NAME.out.
run_release() {
  local name=$1; shift
  timeout 90 docker run --rm --name "$PROJECT-acc-008-$name-$$" -e "FENNEL_ORDER_AMQP_URL=$AMQP_URL" "$@" \
    "$IMAGE" >"$TMP/$name.out" 2>&1
  echo $? >"$TMP/$name.exit"
}

# Outcome 9
echo "Outcome 9: the release exits non-zero, saying it cannot reach the database, when the database is unreachable at start."
CONTAINERS+=("$PROJECT-acc-008-no_db-$$")
run_release no_db -e "FENNEL_ORDER_DSN=postgres://order:order@127.0.0.1:1/order"
code=$(cat "$TMP/no_db.exit")
if [ "$code" != 0 ] && [ "$code" != 124 ]; then
  pass "no_db: exited $code"
else
  fail "no_db: exit code $code, want non-zero within 90 seconds"
fi
if grep -q 'cannot reach the database' "$TMP/no_db.out"; then
  pass "no_db: the error says it cannot reach the database"
else
  fail "no_db: no error that says it cannot reach the database: $(tail -n 5 "$TMP/no_db.out")"
fi

# Outcome 10
echo "Outcome 10: the release refuses to start with FENNEL_ORDER_DSN unset, empty or only whitespace, and names the variable."
for case in unset empty spaces tab; do
  case $case in
    unset) args=() ;;
    empty) args=(-e "FENNEL_ORDER_DSN=") ;;
    spaces) args=(-e "FENNEL_ORDER_DSN=   ") ;;
    tab) args=(-e "FENNEL_ORDER_DSN=$(printf '\t')") ;;
  esac
  CONTAINERS+=("$PROJECT-acc-008-dsn_$case-$$")
  run_release "dsn_$case" "${args[@]}"
  code=$(cat "$TMP/dsn_$case.exit")
  if [ "$code" != 0 ] && [ "$code" != 124 ] && grep -q 'FENNEL_ORDER_DSN' "$TMP/dsn_$case.out"; then
    pass "dsn_$case: exited $code, and the error names FENNEL_ORDER_DSN"
  else
    fail "dsn_$case: exit code $code, output: $(tail -n 3 "$TMP/dsn_$case.out")"
  fi
done

exit "$failed"
