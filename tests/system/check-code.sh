#!/usr/bin/env bash
# Checks the suite's own Python code in the runner's image: ruff's lint,
# ruff's format check, and the support layer's tests. It runs all three, and
# exits non-zero when any fails. It needs nothing on the host but Docker.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

tree="$(docker compose config --format yaml 2>/dev/null | sed -n 's/^name: //p' | head -n 1)"
[ -n "$tree" ] || { echo "check-code.sh: docker compose config gives no project name" >&2; exit 1; }
image="$tree-system-runner"

echo "==> building the runner's image $image" >&2
docker build --quiet -t "$image" "$root/tests/system" >/dev/null || exit 1

# The suite is mounted read-only, so neither tool writes a cache beside it.
docker run --rm -v "$root/tests/system:/suite:ro" -w /suite -e PYTHONPATH=/suite "$image" sh -c '
  failed=0
  echo "==> ruff check"; ruff check --no-cache . || failed=1
  echo "==> ruff format --check"; ruff format --check --no-cache . || failed=1
  echo "==> pytest support"; python -m pytest -q -p no:cacheprovider support || failed=1
  exit "$failed"
'
