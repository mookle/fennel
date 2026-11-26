#!/usr/bin/env bash
# PreToolUse guard for Edit and Write. Usage: guard.sh <role>
# It prevents only what a stop gate could not put right afterwards: writes to
# the files that hold the pipeline's record, and to the rules and scripts the
# gates themselves run. Path ownership is checked at stop, from the diff.
# Roles: any (every session in the repo), planner, runner, and the roles the
# runner dispatches.
source "$(dirname "$0")/lib.sh"

role="${1:-any}"
input="$(cat)"
raw="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // ""' <<<"$input")"
# A main session's frontmatter hooks also fire for its subagents' tool calls,
# with agent_type naming the subagent. The subagent's own hook guards it.
agent="$(jq -r '.agent_type // ""' <<<"$input")"
[ "$role" != any ] && [ -n "$agent" ] && [ "$agent" != "$role" ] && exit 0
path="$(rel "$raw")"

case "$path" in
  .tasks/*/log.md)
    deny "Write to the log only through scripts/log.sh." ;;
  .tasks/*/transitions.jsonl)
    deny "Only the stop hooks write transitions.jsonl." ;;
  .tasks/*/plan.lockfile)
    deny "Only scripts/approve.sh, run by the user, writes plan.lockfile." ;;
  .tasks/*/review.jsonl)
    deny "Write the review only through scripts/review.sh." ;;
  .tasks/*/plan.md)
    # The user revises the plan, by hand or with the planner, and re-approves it.
    case "$role" in
      any|planner) ;;
      *) deny "Only the user and the planner change plan.md. If it must change, raise a question with scripts/log.sh question and stop." ;;
    esac ;;
esac

case "$role" in
  any) ;;
  planner)
    [[ "$path" == .tasks/*/plan.md ]] || deny "The planner writes only .tasks/<task>/plan.md." ;;
  runner)
    deny "The runner writes nothing. Dispatch the role that owns this file." ;;
  *)
    case "$path" in
      .claude/*|scripts/*|CLAUDE.md)
        deny "Agents do not change the team's rules or scripts ($path). Record an observation with scripts/log.sh instead." ;;
    esac ;;
esac
exit 0
