#!/usr/bin/env bash
# SubagentStop gate for an authoring role or the reviewer. Usage: stop-role.sh <role>
# Runs the stop gates in docs/agent-team-workflow-spec.md (Enforcement), then
# records the stage in transitions.jsonl and commits that line.
source "$(dirname "$0")/lib.sh"
read_input

role="${1:?usage: stop-role.sh <role>}"
# A main session's frontmatter hooks also fire for its subagents. Each role's
# gate applies only to that role.
agent="$(jq -r '.agent_type // ""' <<<"$HOOK_INPUT")"
[ -n "$agent" ] && [ "$agent" != "$role" ] && exit 0
# No approved task in this tree: nothing to enforce.
[ -n "$TASK_DIR" ] && [ -f "$LOCKFILE" ] || exit 0

start="$(stage_start)"
[ -n "$start" ] || exit 0

# A resumed agent carries on the stage it blocked, so what it recorded before
# its blocker counts towards this stage.
rstart="$start"
prev="$( { latest_stage < "$TRANSITIONS"; } 2>/dev/null )"
if [ -n "$prev" ] && [ "$(jq -r .outcome <<<"$prev")" = blocked ] \
   && [ "$(jq -r .agent_id <<<"$prev")" = "$(hook_agent_id)" ]; then
  rstart="$(jq -r .start_sha <<<"$prev")"
fi

msg="$(gate_history "$start")" || stop_block "$role" "$start" history "$msg"
msg="$(gate_paths "$role" "$start")" || stop_block "$role" "$start" paths "$msg"
msg="$(gate_log "$role" "$start")" || stop_block "$role" "$start" log "$msg"

# A stage that stops on a blocker, a question or an escalated decision, is
# blocked. Its work in progress stays uncommitted, and the rest of the gates
# wait for the resumed agent.
if [ -n "$(blockers)" ]; then
  stop_pass "$role" blocked "$start"
fi

case "$role" in
  engineer|technical-writer)
    msg="$(gate_recorded "$rstart")" || stop_block "$role" "$start" recorded "$msg" ;;
esac
msg="$(gate_clean)" || stop_block "$role" "$start" clean "$msg"
if [ "$role" = reviewer ]; then
  msg="$(gate_review "$start")" || stop_block "$role" "$start" review "$msg"
  msg="$(gate_suite)" || stop_block "$role" "$start" suite "$msg"
fi

stop_pass "$role" done "$start"
