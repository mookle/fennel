#!/usr/bin/env bash
# Acceptance test for task 013-worktree-isolation: each tree, the main tree
# or a task's worktree, runs its own Compose project, named after its folder,
# and each published host port follows a variable. The acceptance tests find
# the project, the URLs, the network and the image names at run time. It
# starts what it needs with `docker compose up` and never runs
# `docker compose down` or removes volumes, because the developer's own stack
# may be running.
set -uo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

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
trap 'rm -rf "$TMP"' EXIT

# SPECS lists each service that publishes a port, with its port variable, its
# default host port and its container port. The defaults are the host ports
# from before this task.
SPECS="product FENNEL_PRODUCT_HOST_PORT 8080 8080
product-db FENNEL_PRODUCT_DB_HOST_PORT 54321 5432
cart FENNEL_CART_HOST_PORT 4000 4000
order FENNEL_ORDER_HOST_PORT 4001 4001
order-db FENNEL_ORDER_DB_HOST_PORT 54322 5432
rabbitmq FENNEL_RABBITMQ_HOST_PORT 15672 15672"
VARS=$(awk '{ print $2 }' <<<"$SPECS")
UNSET_ARGS=()
for v in $VARS; do UNSET_ARGS+=(-u "$v"); done

# config_in FOLDER [VAR=VALUE...] prints the resolved config, as JSON, of a
# copy of compose.yaml in $TMP/FOLDER. Only the given port variables are set:
# the copy has no .env, and the shell's own port variables are removed.
config_in() {
  local folder=$1; shift
  mkdir -p "$TMP/$folder"
  cp compose.yaml "$TMP/$folder/compose.yaml"
  (cd "$TMP/$folder" && env "${UNSET_ARGS[@]}" "$@" docker compose config --format json)
}

# check_ports NAME CONFIG_FILE MODE checks the ports of every service in the
# resolved config against SPECS. Every port is on 127.0.0.1, and each service
# publishes exactly its container port from SPECS. MODE says which host port
# each publishes: default (the default from SPECS), set:OFFSET (OFFSET plus
# the line number in SPECS), empty (none, so Docker picks one) or any.
check_ports() {
  local out
  if out=$(python3 -I -c '
import json, sys
name, path, mode, specs = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
services = json.load(open(path)).get("services", {})
want = {}
for i, line in enumerate(specs.splitlines()):
    svc, var, default, target = line.split()
    if mode == "default":
        published = default
    elif mode.startswith("set:"):
        published = str(int(mode[4:]) + i)
    elif mode == "empty":
        published = None
    else:
        published = "any"
    want[svc] = (int(target), published)
problems = []
for svc, s in services.items():
    for p in s.get("ports") or []:
        if p.get("host_ip") != "127.0.0.1":
            problems.append("%s publishes %r on host IP %r" % (svc, p.get("target"), p.get("host_ip")))
got = {svc: [p.get("target") for p in s.get("ports") or []] for svc, s in services.items() if s.get("ports")}
want_targets = {svc: [t] for svc, (t, _) in want.items()}
if got != want_targets:
    problems.append("the published container ports are %r, want %r" % (got, want_targets))
for svc, (target, published) in want.items():
    for p in (services.get(svc) or {}).get("ports") or []:
        if published != "any" and p.get("published") != published:
            problems.append("%s publishes %s on host port %r, want %r" % (svc, target, p.get("published"), published))
if problems:
    print("; ".join(problems)); sys.exit(1)
' "$1" "$2" "$3" "$SPECS" 2>&1); then
    pass "$1"
  else
    fail "$1: $out"
  fi
}

# Outcome 1
echo "Outcome 1: compose.yaml has no top-level name, and the project takes the name of the tree's folder."
if grep -qE '^name:' compose.yaml; then
  fail "compose.yaml has a top-level name"
else
  pass "compose.yaml has no top-level name"
fi
for folder in fennel 013-worktree-isolation; do
  name=$(config_in "$folder" | python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("name", ""))' 2>/dev/null)
  if [ "$name" = "$folder" ]; then
    pass "in a folder named $folder, the project is $name"
  else
    fail "in a folder named $folder, the project is '$name'"
  fi
done
tree=$(basename "$PWD")
if [ "$PROJECT" = "$tree" ]; then
  pass "this tree's folder is $tree, and so is its project"
else
  fail "this tree's folder is $tree, and its project is '$PROJECT'"
fi

# Outcome 2
echo "Outcome 2: with default ports, each service publishes its host port from before this task on 127.0.0.1."
if config_in defaults >"$TMP/defaults.json" 2>"$TMP/defaults.err"; then
  check_ports "default ports" "$TMP/defaults.json" default
else
  fail "docker compose config exited non-zero: $(head -c 500 "$TMP/defaults.err")"
fi

# Outcome 3
echo "Outcome 3: with each port variable set to a port number, its service publishes its container port on 127.0.0.1 at that number."
OFFSET=20001
set_args=()
i=0
for v in $VARS; do set_args+=("$v=$((OFFSET + i))"); i=$((i + 1)); done
if config_in set "${set_args[@]}" >"$TMP/set.json" 2>"$TMP/set.err"; then
  check_ports "ports set to $OFFSET and up" "$TMP/set.json" "set:$OFFSET"
else
  fail "docker compose config exited non-zero: $(head -c 500 "$TMP/set.err")"
fi

# Outcome 4, from the config
echo "Outcome 4: with empty ports, each service publishes its container port on 127.0.0.1 at a port Docker picks."
empty_args=()
for v in $VARS; do empty_args+=("$v="); done
if config_in empty "${empty_args[@]}" >"$TMP/empty.json" 2>"$TMP/empty.err"; then
  check_ports "empty ports leave the host port to Docker" "$TMP/empty.json" empty
else
  fail "docker compose config exited non-zero: $(head -c 500 "$TMP/empty.err")"
fi

# Outcome 4, from the running project. Where this tree's port variable is
# unset or set, the port Docker reports is the one the config names. Where it
# is empty, as in a worktree, it is the port Docker picked.
echo "Setup: docker compose up -d --build --wait, so every service of this tree's project runs."
stack_up=0
if docker compose up -d --build --wait >"$TMP/up.out" 2>&1; then
  stack_up=1
else
  fail "setup: docker compose up -d --build --wait exited non-zero:"
  tail -n 20 "$TMP/up.out" | sed 's/^/    /'
fi
echo "Outcome 4: docker compose port <service> <container port> prints the address on 127.0.0.1 at which each service publishes."
docker compose config --format json >"$TMP/tree.json" 2>/dev/null || echo '{}' >"$TMP/tree.json"
while read -r svc var default target; do
  [ "$stack_up" = 1 ] || { fail "the stack is not up"; break; }
  addr=$(docker compose port "$svc" "$target" 2>/dev/null | tr -d '\r')
  published=$(python3 -I -c '
import json, sys
ports = (json.load(open(sys.argv[1])).get("services", {}).get(sys.argv[2]) or {}).get("ports") or [{}]
print(ports[0].get("published") or "")
' "$TMP/tree.json" "$svc")
  if ! [[ "$addr" =~ ^127\.0\.0\.1:[0-9]+$ ]]; then
    fail "$svc: docker compose port prints '$addr', want 127.0.0.1 and a port"
  elif [ -n "$published" ] && [ "${addr##*:}" != "$published" ]; then
    fail "$svc: docker compose port prints '$addr', and $var asks for $published"
  elif [ -z "$published" ]; then
    pass "$svc: $var is empty, and Docker picked $addr for $target"
  else
    pass "$svc: $var gives $published, and $target is on $addr"
  fi
  if port_var_unset "$var" && [ "${addr##*:}" != "$default" ]; then
    fail "$svc: $var is unset, and the host port is '${addr##*:}', want $default"
  fi
done <<<"$SPECS"

# Outcome 5
echo "Outcome 5: no service publishes on a host IP other than 127.0.0.1, or a container port it did not publish before this task."
# check_ports checked both for the default, set and empty ports above. This
# checks them for the ports this tree runs with.
check_ports "this tree's ports" "$TMP/tree.json" any

# Outcome 6
echo "Outcome 6: no file under tests/acceptance/ names the default network, a host address with a literal port, or an image or container name with the old project prefix."
# The patterns are built in pieces, so this file does not match them. A URL
# at 127.0.0.1:1, inside a container where nothing listens, is not a host port.
if out=$(python3 -I -c '
import pathlib, re, sys
old = "fen" + "nel"
patterns = [re.compile(re.escape(old + "_default")), re.compile(re.escape(old + "-")),
            re.compile(r"(?:127\.0\.0\.1|localhost):(\d+)")]
found = []
for f in sorted(pathlib.Path("tests/acceptance").iterdir()):
    if not f.is_file():
        continue
    for n, line in enumerate(f.read_text().splitlines(), 1):
        for p in patterns:
            for m in p.finditer(line):
                if m.groups() and m.group(1) == "1":
                    continue
                found.append("%s:%d: %s" % (f, n, line.strip()))
print("\n".join(found))
sys.exit(1 if found else 0)
'); then
  pass "no file matches"
else
  fail "these lines match:"
  printf '%s\n' "$out" | sed 's/^/    /'
fi

# Outcome 7
echo "Outcome 7: every acceptance test finds the project from docker compose config, each URL with docker compose port, the network and each image from the project name."
for f in tests/acceptance/*.test.sh; do
  problems=()
  grep -qF 'PROJECT=$(docker compose config --format json' "$f" || problems+=("it does not find the project from docker compose config")
  if grep -qE '^[^#]*curl ' "$f" && ! grep -qF 'addr=$(docker compose port "$1" "$2"' "$f"; then
    problems+=("it calls curl, and finds no URL with docker compose port")
  fi
  if grep -qE '^[^#]*--network ' "$f" && ! grep -qxF 'NETWORK="${PROJECT}_default"' "$f"; then
    problems+=("it names a network that it does not take from the project name")
  fi
  if grep -qE '^[^#]*docker run -' "$f" && grep -qF '"$IMAGE"' "$f" && ! grep -qE '^IMAGE=\$\(image [a-z-]+\)$' "$f"; then
    problems+=("it runs an image whose name it does not take from the project name")
  fi
  if [ "${#problems[@]}" = 0 ]; then
    pass "$(basename "$f")"
  else
    fail "$(basename "$f"): $(printf '%s; ' "${problems[@]}")"
  fi
done

# Outcome 8. run.sh also fails when a container whose name starts with the
# project name and -acc- is left once every test has run.
echo "Outcome 8: every container a test starts with docker run has a name that includes the project name, and the test removes it on exit."
for f in tests/acceptance/*.test.sh; do
  problems=()
  if grep -E '^[^#]*docker run -' "$f" | grep -vqF -- '--name "$'; then
    problems+=("a docker run has no --name")
  fi
  # Every container name in the file starts with the project name.
  if grep -oE '"[^"]*-acc-[0-9]{3}-' "$f" | grep -vqF '"$PROJECT-acc-'; then
    problems+=("a container name does not start with the project name")
  fi
  if grep -qE '^[^#]*docker run -' "$f" && ! { grep -qF 'trap cleanup EXIT' "$f" && grep -qF 'docker rm -f' "$f"; }; then
    problems+=("it has no cleanup on exit that removes its containers")
  fi
  if [ "${#problems[@]}" = 0 ]; then
    pass "$(basename "$f")"
  else
    fail "$(basename "$f"): $(printf '%s; ' "${problems[@]}")"
  fi
done

# Outcome 12
echo "Outcome 12: mix test in apps/order reaches the database at FENNEL_ORDER_TEST_DSN when it is set, and at the default URL when it is not."
# The default URL names the default host port of order-db, from SPECS.
DEFAULT_DSN="postgres://order:order@127.0.0.1:$(awk '$1 == "order-db" { print $3 }' <<<"$SPECS")/order"
db_addr=$(docker compose port order-db 5432 2>/dev/null | tr -d '\r')
if (cd apps/order && mix deps.get >"$TMP/deps.out" 2>&1); then
  got=$(cd apps/order && env -u FENNEL_ORDER_TEST_DSN MIX_ENV=test mix run --no-start -e 'IO.puts(Application.fetch_env!(:order, Order.Repo)[:url])' 2>"$TMP/run.err" | tail -n 1)
  if [ "$got" = "$DEFAULT_DSN" ]; then
    pass "unset, the test repo's URL is $got"
  else
    fail "unset, the test repo's URL is '$got', want $DEFAULT_DSN $(tail -n 5 "$TMP/run.err")"
  fi
  if [ -z "$db_addr" ]; then
    fail "order-db is not running"
  elif (cd apps/order && FENNEL_ORDER_TEST_DSN="postgres://order:order@$db_addr/order" mix test >"$TMP/mix_ok.out" 2>&1); then
    pass "set to order-db at $db_addr, mix test passes"
  else
    fail "set to order-db at $db_addr, mix test fails: $(tail -n 10 "$TMP/mix_ok.out")"
  fi
  # Nothing listens on port 1, so the tests that reach the database fail.
  if (cd apps/order && FENNEL_ORDER_TEST_DSN="postgres://order:order@127.0.0.1:1/order" mix test >"$TMP/mix_bad.out" 2>&1); then
    fail "set to a URL at which nothing listens, mix test passes, so it does not use the variable"
  else
    pass "set to a URL at which nothing listens, mix test fails"
  fi
else
  fail "setup: mix deps.get in apps/order exited non-zero: $(tail -n 5 "$TMP/deps.out")"
fi

exit "$failed"
