#!/usr/bin/env bash
# Run by the user before raising the PR. Checks that the pipeline is ready.
# It changes nothing.
#
# Usage: scripts/finish.sh
set -uo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

die() { echo "$1" >&2; exit 1; }
[ -n "$TASK_DIR" ] && [ -f "$PLAN" ] || die "No current task. Run this on the task's branch, task/<name>."

next="$(bash scripts/next.sh | head -n 1)"
[ "$next" = ready ] || die "The pipeline is not ready. scripts/next.sh says: $next"

echo "The pipeline is ready. Raise the PR from task/$TASK."
