#!/usr/bin/env bash
# Prints the pipeline's next step for the current task. It works the state
# out from the task's committed artefacts, as in the State section of
# docs/agent-team-workflow-spec.md; nothing stores the stage.
#
# The first line is the step. Its first word is one of:
#   approve                           the plan is not approved; the user runs scripts/approve.sh
#   wait <ids>                        blockers are open; the user revises the plan to answer them
#   resume <role> <agent_id> <ids>    a revision answers the blockers <ids>; resume the agent that raised them
#   dispatch <role> [ids]             dispatch the role, with the ids it must address
#   halt <reason>                     the pipeline cannot go on without the user
#   ready                             every test passes; the task is ready for the user's review
# A second line, when present, says why.
set -uo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

say() {
  printf '%s\n' "$1"
  [ -n "${2:-}" ] && printf '%s\n' "$2"
  exit 0
}
trim() { sed 's/ *$//' <<<"$1"; }

[ -n "$TASK_DIR" ] && [ -f "$PLAN" ] \
  || say "halt No current task with a plan.md." "Run this on the task's branch, task/<name>."
approved \
  || say "approve" "The plan is not approved, or has changed since approval. The user runs: scripts/approve.sh"
[ "$(git branch --show-current)" = "task/$TASK" ] \
  || say "halt Wrong branch." "The task runs in its own worktree, on branch task/$TASK."

T="$(cat "$TRANSITIONS" 2>/dev/null)"
state="$(log_state)"
latest="$(latest_stage <<<"$T")"

# A stage that hit its retry cap halts the pipeline until the user clears it.
if [ -n "$latest" ] && [ "$(jq -r .outcome <<<"$latest")" = failed ]; then
  say "halt The $(jq -r .role <<<"$latest") hit its retry cap." \
    "$(jq -r '.reason // ""' <<<"$latest") Once the cause is fixed, the user runs: scripts/clear.sh"
fi

# unblocked
b="$(blockers)"
[ -z "$b" ] || say "wait ${b% }" "The user revises the plan, adds a revision whose Refs names each of these, and runs scripts/approve.sh."

# resumed: the blockers the stage raised are its questions and escalations.
if [ -n "$latest" ] && [ "$(jq -r .outcome <<<"$latest")" = blocked ]; then
  role="$(jq -r .role <<<"$latest")"
  ids="$(added_between "$LOG" "$(jq -r .start_sha <<<"$latest")" HEAD | log_tsv - | awk -F'\t' -v r="$role" '
    $3 == r && $2 == "question" { printf "%s ", $1 }
    $3 == r && $2 == "ruling" && $5 == "escalate" { printf "%s ", $4 }')"
  say "$(trim "resume $role $(jq -r .agent_id <<<"$latest") $ids")" "A revision to the plan answers its blockers."
fi

# stage_since <role> <commit>: true if a stage of the role, done or blocked,
# started at the commit or after it.
stage_since() {
  local s
  for s in $(jq -r --arg r "$1" 'select(.role == $r and (.outcome == "done" or .outcome == "blocked")) | .start_sha' <<<"$T" 2>/dev/null); do
    at_or_after "$2" "$s" && return 0
  done
  return 1
}

# revised: each approval after the first adds revisions. Those that answer no
# blocker open at the time go to the engineer, unless it has run since.
mapfile -t A < <(approvals)
pending=""
tmp_log="$(mktemp)"; tmp_plan="$(mktemp)"
trap 'rm -f "$tmp_log" "$tmp_plan"' EXIT
for ((i = 1; i < ${#A[@]}; i++)); do
  a="${A[$i]}"
  stage_since engineer "$a" && continue
  git show "$a:$LOG" > "$tmp_log" 2>/dev/null || : > "$tmp_log"
  git show "$a^:$PLAN" > "$tmp_plan" 2>/dev/null || : > "$tmp_plan"
  open_then=" $(blockers "$tmp_log" "$tmp_plan") "
  old=" $(plan_revisions "$tmp_plan" | cut -f1 | tr '\n' ' ') "
  while IFS=$'\t' read -r rid refs; do
    [ -n "$rid" ] || continue
    [[ "$old" == *" $rid "* ]] && continue
    answers=0
    for ref in $refs; do [[ "$open_then" == *" $ref "* ]] && answers=1; done
    [ "$answers" = 1 ] || pending="$pending$rid "
  done < <(git show "$a:$PLAN" | plan_revisions -)
done
[ -z "$pending" ] || say "dispatch engineer ${pending% }" "The plan has revisions the engineer has not worked on."

done_count() { jq -s --arg r "$1" '[.[] | select(.role == $r and .outcome == "done")] | length' <<<"$T"; }
last_start() { jq -rs --arg r "$1" '[.[] | select(.role == $r and .outcome == "done")] | last | .start_sha // empty' <<<"$T"; }
cur="$(review_current)"
# owner_ids <role>: the open must-fix issues the role owns.
owner_ids() { review_open "$cur" must-fix | awk -v r="$1" '$3 == r { printf "%s ", $1 }'; }
unruled="$(awk '$1 == "unruled" { printf "%s ", $2 }' <<<"$state")"

# implemented
[ "$(done_count engineer)" -gt 0 ] || say "dispatch engineer" "No engineer stage has run."

# documented
ws="$(last_start technical-writer)"
if [ -z "$ws" ] || [ -n "$(git log --format=%H "$ws..HEAD" -- . "${DOC_EXCLUDES[@]}")" ]; then
  say "$(trim "dispatch technical-writer $(owner_ids technical-writer)")" "The code has changed since the technical-writer last ran."
fi

# reviewed
latest_approval="${A[${#A[@]}-1]:-}"
if ! { [ -n "$latest_approval" ] && stage_since reviewer "$latest_approval"; } || [ -z "$cur" ] \
   || [ "$(tree_without_tasks "$(jq -r .sha <<<"$cur")" 2>/dev/null)" != "$(tree_without_tasks HEAD)" ]; then
  say "$(trim "dispatch reviewer $unruled")" "The current code has not been reviewed against the current plan."
fi

# passed
must="$(review_open "$cur" must-fix)"
if [ "$(jq -r .status <<<"$cur")" = pass ] && [ -z "$must" ] && [ -z "$unruled" ]; then
  minor="$(review_open "$cur" minor | awk '{ printf "%s ", $1 }')"
  say "ready" "Write the PR summary, listing each decision with its Where.${minor:+ Minor issues still open: ${minor% }.}"
fi

if [ -n "$must" ]; then
  rounds=0
  for s in $(jq -r 'select(.role == "reviewer" and .outcome == "done" and (.must_fix // 0) > 0) | .start_sha' <<<"$T"); do
    at_or_after "$latest_approval" "$s" && rounds=$((rounds + 1))
  done
  [ "$rounds" -lt "$MAX_ROUNDS" ] \
    || say "halt $rounds review rounds have failed since the plan was last approved." \
      "Must-fix issues remain open: $(awk '{ printf "%s ", $1 }' <<<"$must" | sed "s/ $//"). The user revises the plan to settle them, and runs scripts/approve.sh."
fi

# Dispatch each owner of an open must-fix issue that has not run since the
# last review.
ran="$(jq -rs '(to_entries | map(select(.value.role == "reviewer" and .value.outcome == "done")) | last | .key) as $k
               | .[($k + 1):] | map(select(.outcome == "done") | .role) | unique | .[]' <<<"$T")"
for role in engineer technical-writer; do
  ids="$(owner_ids "$role")"
  [ -n "$ids" ] || continue
  grep -qx "$role" <<<"$ran" && continue
  say "dispatch $role ${ids% }" "Fix these, then the pipeline runs on."
done

say "$(trim "dispatch reviewer $unruled")" "Every owner has run since the last review."
