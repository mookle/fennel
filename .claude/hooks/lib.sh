#!/usr/bin/env bash
# Shared helpers, sourced by every hook and by the scripts in scripts/.
# docs/agent-team-workflow-spec.md describes the pipeline these implement.

PROJECT="${PROJECT:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
cd "$PROJECT" || exit 0

BASE_BRANCH="main"
WORKTREE_ROOT=""
DOC_PATH_DENY=()
MAX_STOP_BLOCKS=3
MAX_ROUNDS=3
# shellcheck disable=SC1091
[ -f .claude/team.conf ] && source .claude/team.conf

# The task is named by the branch it runs on, task/<name>. Outside a task
# branch, the planner's draft is named by the untracked .tasks/current.
TASK=""
_branch="$(git branch --show-current 2>/dev/null || true)"
if [[ "$_branch" == task/* ]]; then
  TASK="${_branch#task/}"
elif [ -f .tasks/current ]; then
  TASK="$(tr -d '[:space:]' < .tasks/current)"
fi
unset _branch
TASK_DIR=""
[ -n "$TASK" ] && TASK_DIR=".tasks/$TASK"
TASK_NUM="${TASK%%-*}"
PLAN="$TASK_DIR/plan.md"
LOCKFILE="$TASK_DIR/plan.lockfile"
LOG="$TASK_DIR/log.md"
REVIEW="$TASK_DIR/review.jsonl"
TRANSITIONS="$TASK_DIR/transitions.jsonl"
HOOKS_DIR="$TASK_DIR/.hooks"

# Pathspecs that leave out task files and docs: what is left is code.
DOC_EXCLUDES=(':(exclude).tasks' ':(exclude,glob)**/docs/**' ':(exclude,glob)**/README.md')

# Path relative to the project root. Paths outside the project stay absolute.
rel() {
  local p="$1"
  p="${p#"$PROJECT"/}"
  p="${p#./}"
  printf '%s' "$p"
}

# in_dir <path> <dir-or-file>: true if path is that entry or inside it.
in_dir() {
  [[ "$1" == "$2" || "$1" == "$2"/* ]]
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi
}

plan_hash() {
  [ -f "$PLAN" ] && sha256 "$PLAN"
}

# True if plan.lockfile holds the checksum of plan.md as it is now.
approved() {
  [ -f "$LOCKFILE" ] && [ -f "$PLAN" ] && [ "$(tr -d '[:space:]' < "$LOCKFILE")" = "$(plan_hash)" ]
}

# added_between <path> <from> [<to>]: what the file gained from commit <from>
# to commit <to>, or to the working tree when <to> is left out. Fails if the
# file lost or changed anything it held at <from>.
added_between() {
  local f="$1" a="$2" z="${3:-}" old new n
  old="$(mktemp)"; new="$(mktemp)"
  git show "$a:$f" > "$old" 2>/dev/null || : > "$old"
  if [ -n "$z" ]; then
    git show "$z:$f" > "$new" 2>/dev/null || : > "$new"
  elif [ -f "$f" ]; then
    cat "$f" > "$new"
  else
    : > "$new"
  fi
  n="$(wc -c < "$old" | tr -d ' ')"
  if head -c "$n" "$new" | cmp -s - "$old"; then
    tail -c +"$((n + 1))" "$new"
    rm -f "$old" "$new"
    return 0
  fi
  rm -f "$old" "$new"
  return 1
}

# ---------------------------------------------------------------------------
# The log. log_tsv is the only parser of log.md: everything else reads its
# output.

# log_tsv [file|-]: one line per entry, tab-separated:
#   id, type, role, refs, verdict, severity, owner, criterion
# A missing field prints as "-". Refs are space-separated.
log_tsv() {
  local f="${1:-$LOG}"
  [ "$f" = - ] || [ -f "$f" ] || return 0
  awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function val(s) { return s == "" ? "-" : s }
    function flush() {
      if (id != "") print id "\t" type "\t" role "\t" val(refs) "\t" val(verdict) "\t" val(sev) "\t" val(owner) "\t" val(crit)
    }
    /^## L-[0-9]+ · / {
      flush()
      split($0, a, " · ")
      id = trim(substr(a[1], 4)); type = trim(a[2]); role = trim(a[3])
      refs = verdict = sev = owner = crit = ""
      next
    }
    id == "" { next }
    /^Refs:/     { refs = trim(substr($0, 6)); gsub(/,/, " ", refs); gsub(/ +/, " ", refs) }
    /^Verdict:/  { verdict = trim(substr($0, 9)) }
    /^Severity:/ { sev = trim(substr($0, 10)) }
    /^Owner:/    { owner = trim(substr($0, 7)) }
    /^Criterion:/ { crit = trim(substr($0, 11)) }
    END { flush() }' "$f"
}

# plan_revisions [file|-]: one line per revision in the plan's Revisions
# section, tab-separated: id, refs ("-" if none). Refs are space-separated.
plan_revisions() {
  local f="${1:-$PLAN}"
  [ "$f" = - ] || [ -f "$f" ] || return 0
  awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function flush() { if (id != "") print id "\t" (refs == "" ? "-" : refs) }
    /^## / { flush(); id = ""; inrev = ($0 ~ /^## Revisions[ \t]*$/); next }
    !inrev { next }
    /^### / { flush(); id = trim(substr($0, 5)); refs = ""; next }
    id != "" && /^Refs:/ { refs = trim(substr($0, 6)); gsub(/,/, " ", refs); gsub(/ +/, " ", refs) }
    END { flush() }' "$f"
}

# plan_refs [file|-]: every id the plan's revisions name, space-separated.
plan_refs() {
  plan_revisions "${1:-$PLAN}" | awk -F'\t' '$2 != "-" { printf "%s ", $2 }'
}

# log_state [logfile] [planfile]: the entries that still need a response, one per line:
#   open-question <id> <author>    a question no revision names
#   unruled <id> <author>          a decision the reviewer has not ruled on
#   escalated <id> <author>        a decision whose latest ruling is escalate, and
#                                  which no revision names, by its id or the ruling's
# An open question and an escalated decision are blockers. The latest ruling
# on a decision wins.
log_state() {
  local refs
  refs="$(plan_refs "${2:-$PLAN}")"
  log_tsv "${1:-$LOG}" | awk -F'\t' -v refs="$refs" '
    BEGIN { k = split(refs, a, " "); for (i = 1; i <= k; i++) named[a[i]] = 1 }
    { n++; ids[n] = $1; ty[$1] = $2; ro[$1] = $3; rf[$1] = $4; vd[$1] = $5 }
    END {
      for (i = 1; i <= n; i++) {
        e = ids[i]
        if (ty[e] == "ruling") { rev[rf[e]] = vd[e]; revid[rf[e]] = e }
      }
      for (i = 1; i <= n; i++) {
        e = ids[i]
        if (ty[e] == "question" && !(e in named)) print "open-question", e, ro[e]
        if (ty[e] == "decision") {
          if (!(e in rev)) print "unruled", e, ro[e]
          else if (rev[e] == "escalate" && !(e in named) && !(revid[e] in named)) print "escalated", e, ro[e]
        }
      }
    }'
}

# blockers [logfile] [planfile]: the ids of the open blockers, space-separated.
blockers() {
  log_state "$@" | awk '$1 == "open-question" || $1 == "escalated" { printf "%s ", $2 }'
}

# log_entry <id> [file]: the full text of one entry.
log_entry() {
  awk -v id="$1" '/^## L-[0-9]+ · / { p = ($2 == id) } p' "${2:-$LOG}"
}

# new_log_part <start>: what the log gained since the commit <start>. Fails
# if the log lost or changed anything that was already there.
new_log_part() {
  added_between "$LOG" "$1"
}

# ---------------------------------------------------------------------------
# Reviews. review.jsonl holds one line per review; the last is the current one.

# review_current [file|-]: the current review, or nothing.
review_current() {
  local f="${1:-$REVIEW}"
  if [ "$f" = - ]; then jq -cs 'last // empty' 2>/dev/null; return; fi
  [ -f "$f" ] || return 0
  jq -cs 'last // empty' "$f" 2>/dev/null
}

# review_open [review-json] [severity]: the review's open issues, one
# "<id> <severity> <owner>" per line, optionally of one severity only.
review_open() {
  local r="${1:-$(review_current)}"
  [ -n "$r" ] || return 0
  jq -r --arg s "${2:-}" '.issues[] | select(.state == "open" and ($s == "" or .severity == $s)) | "\(.id) \(.severity) \(.owner)"' <<<"$r"
}

# ---------------------------------------------------------------------------
# Stages and commits.

# is_approval <commit>: true if the commit approved the plan: it changes only
# plan.md and plan.lockfile (and adds log.md on the first approval), and the
# lockfile holds the plan's checksum.
is_approval() {
  local c="$1" paths
  paths="$(git diff --name-only --no-renames "$c^" "$c" 2>/dev/null)" || return 1
  grep -qxF "$LOCKFILE" <<<"$paths" || return 1
  grep -vxF -e "$PLAN" -e "$LOCKFILE" -e "$LOG" <<<"$paths" | grep -q . && return 1
  if grep -qxF "$LOG" <<<"$paths" && git cat-file -e "$c^:$LOG" 2>/dev/null; then return 1; fi
  [ "$(git show "$c:$LOCKFILE" 2>/dev/null | tr -d '[:space:]')" = "$(git show "$c:$PLAN" 2>/dev/null | sha256_stdin)" ]
}

# branch_commits: the branch's own commits, oldest first.
branch_commits() {
  local base
  base="$(git merge-base HEAD "$BASE_BRANCH" 2>/dev/null)" || return 0
  git rev-list --reverse --first-parent "$base..HEAD" 2>/dev/null
}

# approvals: the commits that approved the plan, oldest first.
approvals() {
  local c
  while IFS= read -r c; do
    [ -n "$c" ] && is_approval "$c" && echo "$c"
  done < <(branch_commits)
}

# at_or_after <a> <b>: true if commit b is commit a or comes after it.
at_or_after() {
  git merge-base --is-ancestor "$1" "$2" 2>/dev/null
}

# is_boundary <commit> <boundary>: true if the commit ends what came before
# it, given <boundary>, the boundary before it. A boundary is recognised by
# its content, not its message:
#   approval  see is_approval
#   stage     appends to transitions.jsonl, and the last line it appends
#             records a stage that started at <boundary>
is_boundary() {
  local c="$1" b="$2" paths part last
  is_approval "$c" && return 0
  paths="$(git diff --name-only --no-renames "$c^" "$c" 2>/dev/null)" || return 1
  if grep -qxF "$TRANSITIONS" <<<"$paths"; then
    part="$(added_between "$TRANSITIONS" "$c^" "$c")" || return 1
    last="$(jq -cs 'map(select(.outcome)) | last // empty' <<<"$part" 2>/dev/null)"
    [ -n "$last" ] && [ -n "$b" ] && [ "$(jq -r '.start_sha // ""' <<<"$last")" = "$b" ] && return 0
  fi
  return 1
}

# stage_start: the commit where the current stage began. That is the latest
# commit on the branch that recorded a stage or approved the plan. Everything
# after it belongs to the stage now running. A commit that only looks like one of these, such as an agent's
# commit that touches transitions.jsonl, is not a boundary, so its changes
# stay in the stage's diff, where the path gate sees them.
stage_start() {
  local c b=""
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if is_boundary "$c" "$b"; then b="$c"; fi
  done < <(branch_commits)
  printf '%s' "$b"
}

# tree_without_tasks <commit>: the id of the commit's tree with .tasks/ left
# out. Two commits with the same id hold the same code and docs.
tree_without_tasks() {
  git ls-tree "$1" | awk -F'\t' '$2 != ".tasks"' | git mktree
}

# checks_key: names a run of scripts/check.sh. Commits that change only docs
# or task files keep the key, and so do not need the checks run again.
checks_key() {
  local c
  c="$(git log -1 --format=%H HEAD -- . "${DOC_EXCLUDES[@]}")"
  tree_without_tasks "$c"
}

# checks_log: the output of the run of scripts/check.sh for this code.
checks_log() {
  printf '%s' "$HOOKS_DIR/checks/$(checks_key).log"
}

# run_checks: run scripts/check.sh unless it already passed for this code.
# The output of the run is in $(checks_log).
run_checks() {
  local key
  mkdir -p "$HOOKS_DIR/checks"
  key="$(checks_key)"
  [ -f "$HOOKS_DIR/checks/$key.pass" ] && return 0
  if bash scripts/check.sh > "$HOOKS_DIR/checks/$key.log" 2>&1; then
    touch "$HOOKS_DIR/checks/$key.pass"
    return 0
  fi
  return 1
}

# latest_stage: the last line on stdin that records a stage, not a gate.
latest_stage() {
  jq -cs 'map(select(.outcome)) | last // empty' 2>/dev/null
}

# ---------------------------------------------------------------------------
# Path ownership. The Writes list of each role in the spec.

# path_allowed <role> <path>
path_allowed() {
  local role="$1" p="$2" d
  # The log is checked entry by entry, not by path.
  [ "$p" = "$LOG" ] && return 0
  case "$p" in
    .claude/*|scripts/*|CLAUDE.md|.tasks/*/plan.md|.tasks/*/plan.lockfile|.tasks/*/transitions.jsonl) return 1 ;;
  esac
  for d in "${DOC_PATH_DENY[@]}"; do in_dir "$p" "$d" && return 1; done
  case "$role" in
    engineer)
      case "$p" in
        apps/*|tests/*|contracts/*|rabbitmq/*) return 0 ;;
        .*) return 1 ;;  # a dotfile at the root, such as .gitignore
        */*) return 1 ;;
        *) return 0 ;;   # a file at the repository root
      esac ;;
    technical-writer)
      case "$p" in
        .tasks/*) return 1 ;;
        docs/*|*/docs/*|README.md|*/README.md) return 0 ;;
        *) return 1 ;;
      esac ;;
    reviewer) [ "$p" = "$REVIEW" ] ;;
    *) return 1 ;;
  esac
}

# adr_status_only <start> <path>: true unless the path is an ADR that existed
# at <start> and changed beyond its Status line. The substance of an ADR is
# immutable (docs/decisions/README.md).
adr_status_only() {
  local start="$1" p="$2"
  [[ "$p" =~ ^docs/decisions/[0-9]{4}-.*\.md$ ]] || return 0
  git cat-file -e "$start:$p" 2>/dev/null || return 0
  [ -f "$p" ] || return 1
  ! git diff -U0 "$start" -- "$p" | grep -E '^[-+]' | grep -vE '^(\+\+\+|---) ' | grep -vqE '^[-+]Status:'
}

# ---------------------------------------------------------------------------
# Hook plumbing.

deny() {
  printf 'BLOCKED: %s\n' "$1" >&2
  exit 2
}

HOOK_INPUT=""
read_input() {
  HOOK_INPUT="$(cat)"
}

hook_agent_id() {
  jq -r '.agent_id // .session_id // ""' <<<"$HOOK_INPUT" 2>/dev/null
}

# block <reason>: keep the agent working, with the reason as its instruction.
# Through JSON on stdout, not exit 2: Claude Code treats an exit 2 whose
# stderr mentions a missing file as a non-blocking error.
block() {
  jq -n --arg r "$1" '{decision: "block", reason: $r}'
  exit 0
}

# usage_json: the agent's token usage since its previous recorded stop, summed
# from its transcript, as a JSON object. Prints {} if there is no transcript.
usage_json() {
  local id tr off dir resume
  id="$(jq -r '.agent_id // ""' <<<"$HOOK_INPUT")"
  if [ -n "$id" ]; then
    tr="$(jq -r '.agent_transcript_path // ""' <<<"$HOOK_INPUT")"
    [ -n "$tr" ] || tr="$(jq -r '.transcript_path // "" | sub("\\.jsonl$"; "")' <<<"$HOOK_INPUT")/subagents/agent-$id.jsonl"
  else
    id="$(jq -r '.session_id // ""' <<<"$HOOK_INPUT")"
    tr="$(jq -r '.transcript_path // ""' <<<"$HOOK_INPUT")"
  fi
  if [ -z "$id" ] || [ ! -f "$tr" ]; then echo '{}'; return 0; fi
  dir="$HOOKS_DIR/usage"
  mkdir -p "$dir"
  off="$(cat "$dir/$id" 2>/dev/null || echo 0)"
  if [ "$off" -gt 0 ]; then resume=true; else resume=false; fi
  wc -l < "$tr" | tr -d ' ' > "$dir/$id"
  tail -n +"$((off + 1))" "$tr" | jq -cs --argjson resume "$resume" '
    def ms: (.[0:19] + "Z" | fromdateiso8601) * 1000 + ((.[20:23] // "0") | tonumber? // 0);
    [.[] | select(.type == "assistant" and .message.usage != null)] as $a
    | ($a | group_by(.message.id) | map(max_by(.message.usage.output_tokens // 0)) | sort_by(.timestamp)) as $c
    | [.[] | .timestamp | strings] as $ts
    | def sum(f): $c | map(.message.usage | f // 0) | add;
    if ($c | length) == 0 then {resume: $resume} else
    { resume: $resume,
      model: $c[0].message.model,
      calls: ($c | length),
      tools: ([$a[] | .message.content[]? | select(.type == "tool_use")] | length),
      in: sum(.input_tokens),
      out: sum(.output_tokens),
      cache_read: sum(.cache_read_input_tokens),
      cache_write: sum(.cache_creation_input_tokens),
      first_call_ctx: ($c[0].message.usage | (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)),
      ms: (if ($ts | length) > 1 then ($ts[-1] | ms) - ($ts[0] | ms) else 0 end) }
    end' 2>/dev/null || echo '{}'
}

# finish_stage <role> <outcome> <start> [reason]: append the stage's gate
# rejections and its line to transitions.jsonl, and commit them. The lines are
# amended into the role's own commit, or committed alone if the stage
# committed nothing. A blocked stage also commits the log, so its question is
# on record, and a blocked reviewer also commits review.jsonl. Other work in
# progress stays uncommitted for the resumed agent.
finish_stage() {
  local role="$1" outcome="$2" start="$3" reason="${4:-}" id usage extra line cur gates
  id="$(hook_agent_id)"
  usage="$(usage_json)"
  [ -n "$usage" ] || usage='{}'
  extra='{}'
  if [ "$role" = reviewer ] && [ "$outcome" = done ]; then
    cur="$(review_current)"
    [ -n "$cur" ] && extra="$(jq -c '{review: .status, must_fix: ([.issues[] | select(.state == "open" and .severity == "must-fix")] | length)}' <<<"$cur")"
  fi
  [ -n "$reason" ] && extra="$(jq -c --arg r "$reason" '. + {reason: $r}' <<<"$extra")"
  gates="$HOOKS_DIR/$role.gates"
  if [ -f "$gates" ]; then
    jq -c --arg id "$id" 'select(.agent_id == $id)' "$gates" >> "$TRANSITIONS" 2>/dev/null || true
    rm -f "$gates"
  fi
  line="$(jq -cn --arg role "$role" --arg id "$id" --arg start "$start" --arg outcome "$outcome" \
    --arg plan "$(plan_hash)" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson x "$extra" --argjson u "$usage" \
    '{role: $role, agent_id: $id, start_sha: $start, outcome: $outcome, plan_hash: $plan, at: $at} + $x + $u')"
  printf '%s\n' "$line" >> "$TRANSITIONS"
  local paths=("$TRANSITIONS")
  if [ "$outcome" = blocked ]; then
    [ -f "$LOG" ] && paths+=("$LOG")
    [ "$role" = reviewer ] && [ -f "$REVIEW" ] && paths+=("$REVIEW")
  fi
  git add -- "${paths[@]}"
  if [ "$(git rev-parse HEAD)" != "$start" ]; then
    git commit -q --amend --no-edit --only -- "${paths[@]}"
  else
    git commit -q --only -m "[$TASK_NUM] Record the $role stage: $outcome" -- "${paths[@]}"
  fi
}

# stop_block <role> <start> <gate> <message>: send the agent back to work, up
# to MAX_STOP_BLOCKS times per dispatch. Each rejection is kept, and written to
# transitions.jsonl when the stage ends. After the last, let the agent stop
# and record the stage as failed, which halts the pipeline.
stop_block() {
  local role="$1" start="$2" gate="$3" msg="$4" dir="$HOOKS_DIR" n id prev_id prev_n
  mkdir -p "$dir"
  id="$(hook_agent_id)"
  { read -r prev_id prev_n < "$dir/$role.blocks"; } 2>/dev/null || true
  if [ "${prev_id:-}" = "$id" ]; then n=$(( ${prev_n:-0} + 1 )); else n=1; fi
  echo "$id $n" > "$dir/$role.blocks"
  jq -cn --arg g "$gate" --arg role "$role" --arg id "$id" --arg p "$(plan_hash)" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{gate: $g, role: $role, agent_id: $id, plan_hash: $p, at: $at}' >> "$dir/$role.gates"
  if [ "$n" -gt "$MAX_STOP_BLOCKS" ]; then
    rm -f "$dir/$role.blocks"
    finish_stage "$role" failed "$start" "$(head -c 600 <<<"$msg")"
    exit 0
  fi
  block "$(printf '%s\n(Attempt %s of %s. If you cannot fix this, raise a question with scripts/log.sh question and stop.)' \
    "$msg" "$n" "$MAX_STOP_BLOCKS")"
}

stop_pass() {
  local role="$1" outcome="$2" start="$3"
  rm -f "$HOOKS_DIR/$role.blocks"
  finish_stage "$role" "$outcome" "$start"
  exit 0
}

# ---------------------------------------------------------------------------
# Stop gates. Each prints why it failed and returns 1.

changed_paths() {
  { git diff --name-only --no-renames "$1"; git ls-files --others --exclude-standard; } | sort -u
}

gate_history() {
  git merge-base --is-ancestor "$1" HEAD && return 0
  echo "Commit $1, where this stage started, is no longer in the branch's history. Do not rewrite commits from earlier stages."
  return 1
}

gate_paths() {
  local role="$1" start="$2" bad="" adr="" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    path_allowed "$role" "$p" || bad="$bad
  $p"
    adr_status_only "$start" "$p" || adr="$adr
  $p"
  done < <(changed_paths "$start")
  if [ -n "$bad" ]; then
    echo "Since this stage started you changed files the $role may not write. Undo each change (git checkout $start -- <path>, or delete a file you added):$bad"
    return 1
  fi
  if [ -n "$adr" ]; then
    echo "The substance of an ADR is immutable: change only its Status line, and write a new ADR for a changed decision (docs/decisions/README.md). Undo the other changes to:$adr"
    return 1
  fi
  return 0
}

gate_log() {
  local role="$1" start="$2" part others
  if ! part="$(new_log_part "$start")"; then
    echo "$LOG has lost or changed entries since this stage started, but it only grows. Restore it with: git checkout $start -- $LOG, then record your entries again with scripts/log.sh."
    return 1
  fi
  others="$(log_tsv - <<<"$part" | awk -F'\t' -v r="$role" '$3 != r { printf "%s (%s) ", $1, $3 }')"
  [ -z "$others" ] && return 0
  echo "New log entries must carry your role, $role. These do not: ${others% }. Restore the log (git checkout $start -- $LOG) and record them again with scripts/log.sh --role $role."
  return 1
}

gate_recorded() {
  local start="$1"
  new_log_part "$start" | log_tsv - | awk -F'\t' '$2 == "decision" || $2 == "none" { f = 1 } END { exit !f }' && return 0
  echo "Record what you chose before you stop: a decision for each choice the plan does not settle, or a none entry naming the plan lines every change traces to. Use scripts/log.sh."
  return 1
}

gate_clean() {
  local s
  s="$(git status --porcelain --untracked-files=all)"
  [ -z "$s" ] && return 0
  echo "Commit your work before you stop (git add -A && git commit). Uncommitted:
$(head -n 20 <<<"$s")"
  return 1
}

# gate_suite: the full suite passes, or the review fails on it: the status is
# fail, and an open must-fix issue has the criterion scripts/check.sh,
# whatever other issues are open. Run after gate_review, which has checked the
# review.
gate_suite() {
  run_checks && return 0
  review_current | jq -e '.status == "fail" and any(.issues[]; .state == "open" and .severity == "must-fix" and .criterion == "scripts/check.sh")' >/dev/null 2>&1 \
    && return 0
  echo "scripts/check.sh fails. Raise a must-fix issue owned by the engineer, with the criterion scripts/check.sh and the failure as evidence, and set the status to fail. Last 30 lines of its output:
$(tail -n 30 "$(checks_log)")"
  return 1
}

# review_problems <review-json> <previous-review-json|"">: why the review is
# not valid, or nothing. scripts/review.sh and the stop gate both use it.
review_problems() {
  local cur="$1" prev="$2" sha status missing must
  jq -e '(.sha | type == "string" and test("^[0-9a-f]{7,40}$"))
         and (.status | IN("pass", "fail", "blocked"))
         and (.issues | type == "array" and all(.[];
               (.id | type == "string" and test("^I-[0-9]+$"))
               and (.state | IN("open", "fixed"))
               and (.severity | IN("must-fix", "minor"))
               and (.owner | IN("engineer", "technical-writer"))
               and all(.criterion, .evidence, .reproduce; type == "string" and length > 0)))' <<<"$cur" >/dev/null 2>&1 \
    || { echo "The review does not match the schema: {sha, status: pass|fail|blocked, issues: [{id: I-NNN, state: open|fixed, severity: must-fix|minor, owner: engineer|technical-writer, criterion, evidence, reproduce}]}."; return; }
  sha="$(jq -r .sha <<<"$cur")"
  status="$(jq -r .status <<<"$cur")"
  git rev-parse -q --verify "$sha^{commit}" >/dev/null \
    || { echo "The sha $sha is not a commit."; return; }
  [ "$(tree_without_tasks "$sha")" = "$(tree_without_tasks HEAD)" ] \
    || { echo "The code at HEAD differs from $sha. Review HEAD and record its sha."; return; }
  if [ -n "$prev" ]; then
    missing="$(jq -rn --argjson p "$prev" --argjson c "$cur" '[$p.issues[] | select(.state == "open") | .id] - [$c.issues[].id] | join(" ")')"
    [ -z "$missing" ] || { echo "The previous review left these issues open, and this review drops them: $missing. Carry each forward as fixed or open."; return; }
  fi
  must="$(jq -r '[.issues[] | select(.state == "open" and .severity == "must-fix") | .id] | join(" ")' <<<"$cur")"
  case "$status" in
    blocked) [ -n "$(blockers)" ] || echo "The status is blocked, but no blocker is open. Raise a question, or escalate a decision, with scripts/log.sh." ;;
    pass) [ -z "$must" ] || echo "The status is pass, but these must-fix issues are open: $must. The status is fail while any is open." ;;
    fail) [ -n "$must" ] || echo "The status is fail, but no must-fix issue is open. Minor issues alone are a pass." ;;
  esac
}

gate_review() {
  local start="$1" part n cur prev problem item
  [ -f "$REVIEW" ] || { echo "Record your review with scripts/review.sh write before you stop."; return 1; }
  if ! part="$(added_between "$REVIEW" "$start")"; then
    echo "$REVIEW has lost or changed lines since this stage started, but it only grows. Restore it with: git checkout $start -- $REVIEW, then record your review again with scripts/review.sh."
    return 1
  fi
  n="$(grep -c . <<<"$part")"
  [ "$n" -eq 1 ] || { echo "This stage must record exactly one review with scripts/review.sh, and it recorded $n."; return 1; }
  cur="$(review_current)"
  prev="$(git show "$start:$REVIEW" 2>/dev/null | review_current -)"
  problem="$(review_problems "$cur" "$prev")"
  [ -z "$problem" ] || { echo "$problem"; return 1; }
  item="$(log_state | awk '$1 == "unruled" { printf "%s ", $2 }')"
  [ -z "$item" ] || { echo "Rule on every decision before you stop. Not yet ruled: ${item% }"; return 1; }
  return 0
}
