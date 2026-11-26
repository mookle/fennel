#!/usr/bin/env bash
# Run by the user, never by an agent. Clears a stage that hit its retry cap,
# so the pipeline can run on. It records a "cleared" line in
# transitions.jsonl and commits it.
#
# Usage: scripts/clear.sh
#
# Fix the cause first: the halt message from scripts/next.sh gives the gate's
# last reason. Commit or discard any work the failed stage left uncommitted,
# or the next role starts with it.
set -euo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

die() { echo "$1" >&2; exit 1; }
[ -n "$TASK_DIR" ] && [ -f "$PLAN" ] || die "No current task. Run this on the task's branch, task/<name>."

last="$( { latest_stage < "$TRANSITIONS"; } 2>/dev/null )"
[ -n "$last" ] && [ "$(jq -r .outcome <<<"$last")" = failed ] || die "No failed stage to clear on $TASK."
role="$(jq -r .role <<<"$last")"

[ -z "$(git status --porcelain --untracked-files=all -- . ':(exclude).tasks')" ] \
  || echo "Warning: the working tree has uncommitted changes, which the next role will start with." >&2

jq -cn --arg role "$role" --arg start "$(stage_start)" --arg plan "$(plan_hash)" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{role: $role, agent_id: "user", start_sha: $start, outcome: "cleared", plan_hash: $plan, at: $at}' >> "$TRANSITIONS"
git add -- "$TRANSITIONS"
git commit -q --only -m "[$TASK_NUM] Clear the failed $role stage" -- "$TRANSITIONS"
echo "Cleared the failed $role stage. Tell the runner to carry on."
