#!/usr/bin/env bash
# Runs the behave suite on a throwaway stack. It builds the tree's images,
# starts a Compose project of its own from them, runs behave in a container on
# that project's network, and removes the project with its volumes when it
# exits, whether the run passed, failed or was interrupted. Every argument
# goes to behave, for example `tests/system/run.sh features/cart-api.feature`
# or `tests/system/run.sh --tags=@007-outcome-2`. It needs nothing on the host
# but Docker with the Compose plugin.
#
# Only this script names the run's project, its network and the images. It
# passes them to the runner in its environment (tests/system/compose.yaml).
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

# The tree's project, which Compose names after the checkout's folder
# (ADR-0035). `docker compose config` prints its name on its first line.
tree="$(docker compose config --format yaml 2>/dev/null | sed -n 's/^name: //p' | head -n 1)"
[ -n "$tree" ] || { echo "run.sh: docker compose config gives no project name" >&2; exit 1; }

# The run's project. Its name differs from the tree's project, and the time
# and this shell's pid make it unique to the run, because cleanup removes
# everything that carries it.
run="$tree-system-$(date +%s)-$$"

export FENNEL_REPO_DIR="$root"
export FENNEL_RUN_PROJECT="$run"
export FENNEL_RUN_NETWORK="${run}_default"
export FENNEL_PRODUCT_IMAGE="$tree-product"
export FENNEL_CART_IMAGE="$tree-cart"
export FENNEL_ORDER_IMAGE="$tree-order"
export FENNEL_RUNNER_IMAGE="$tree-system-runner"
# Empty, so Docker picks each host port of the run's project, and the run never
# contends with the tree's project for a port (compose.yaml).
for v in PRODUCT PRODUCT_DB CART ORDER ORDER_DB RABBITMQ; do
  export "FENNEL_${v}_HOST_PORT="
done

compose() {
  docker compose -p "$run" --project-directory "$root" \
    -f "$root/compose.yaml" -f "$root/tests/system/compose.yaml" "$@"
}

# cleanup removes everything of the run's project: its containers, the
# runner's among them, its network and its volumes, and every container a
# scenario started with docker run, which carries the run's label.
cleanup() {
  trap '' INT TERM
  echo "==> removing the run's project $run" >&2
  compose down -v --remove-orphans --timeout 5 >/dev/null 2>&1
  local ids
  ids="$(docker ps -aq --filter "label=fennel.system.run=$run"; docker ps -aq --filter "label=com.docker.compose.project=$run")"
  [ -z "$ids" ] || docker rm -f -v $ids >/dev/null 2>&1
  ids="$(docker network ls -q --filter "label=com.docker.compose.project=$run")"
  [ -z "$ids" ] || docker network rm $ids >/dev/null 2>&1
  ids="$(docker volume ls -q --filter "label=com.docker.compose.project=$run")"
  [ -z "$ids" ] || docker volume rm -f $ids >/dev/null 2>&1
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "==> building the tree's images" >&2
docker compose build --quiet || exit 1
echo "==> building the runner's image $FENNEL_RUNNER_IMAGE" >&2
docker build --quiet -t "$FENNEL_RUNNER_IMAGE" "$root/tests/system" >/dev/null || exit 1

echo "==> starting the run's project $run" >&2
if ! out="$(compose up -d --wait --no-build 2>&1)"; then
  echo "run.sh: the run's project did not start healthy:" >&2
  echo "$out" | tail -n 20 >&2
  exit 1
fi

compose run --rm --no-deps -T runner "$@"
