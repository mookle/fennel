#!/usr/bin/env bash
# Runs scripts/check.sh through the cache the reviewer's stop gate uses, so
# the gate does not run the full suite a second time for the same code. It
# prints the output of the run that decided the result. With uncommitted
# changes outside .tasks/, it runs the suite directly and caches nothing.
#
# Usage: scripts/run-checks.sh
set -uo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

if [ -z "$TASK_DIR" ] || [ -n "$(git status --porcelain --untracked-files=all -- . ':(exclude).tasks')" ]; then
  exec bash scripts/check.sh
fi

if run_checks; then rc=0; else rc=1; fi
cat "$(checks_log)" 2>/dev/null || echo "scripts/check.sh passed earlier for this code."
exit "$rc"
