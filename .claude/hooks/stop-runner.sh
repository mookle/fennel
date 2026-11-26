#!/usr/bin/env bash
# Stop hook for the runner (the main session). It may end its turn only when
# scripts/next.sh says the pipeline is waiting for the user: for approval, an
# revision, a halt, or the final review.
source "$(dirname "$0")/lib.sh"
read_input

# A subagent's stop: its own gate handles it.
[ -n "$(jq -r '.agent_id // ""' <<<"$HOOK_INPUT")" ] && exit 0
[ -n "$TASK_DIR" ] && [ -d "$TASK_DIR" ] || exit 0

# A dispatched role is still running in the background. Claude Code wakes this
# session when it finishes. settings.json turns background tasks off, so this
# is a fallback.
if jq -e '[.background_tasks[]? | select(.type == "subagent")] | length > 0' <<<"$HOOK_INPUT" >/dev/null 2>&1; then
  exit 0
fi

next="$(bash scripts/next.sh 2>&1 | head -n 1)"
action="${next%% *}"
case "$action" in
  approve|wait|halt|ready)
    rm -f "$HOOKS_DIR/runner.blocks"
    # Name the role whose stage led here, and the step, which holds the ids
    # or the reason.
    who="$( { latest_stage < "$TRANSITIONS"; } 2>/dev/null | jq -r '.role // empty' 2>/dev/null)"
    "$(dirname "$0")/notify.sh" "${who:-runner}" "$next" || true
    jq -n --arg m "scripts/next.sh: $next" '{systemMessage: $m}'
    exit 0
    ;;
esac

# Count the blocks, so a broken next.sh cannot keep the runner going forever.
mkdir -p "$HOOKS_DIR"
n="$(cat "$HOOKS_DIR/runner.blocks" 2>/dev/null || echo 0)"
n=$((n + 1))
if [ "$n" -gt "$MAX_STOP_BLOCKS" ]; then
  rm -f "$HOOKS_DIR/runner.blocks"
  "$(dirname "$0")/notify.sh" runner "stopped early" || true
  exit 0
fi
echo "$n" > "$HOOKS_DIR/runner.blocks"
block "The pipeline is not waiting for the user. scripts/next.sh says: $next
Act on it. If you cannot, tell the user why and stop. (Attempt $n of $MAX_STOP_BLOCKS.)"
