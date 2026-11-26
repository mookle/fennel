#!/usr/bin/env bash
# Writes and reads the current task's log.md. Agents write to the log only
# through this script; docs/agent-team-workflow-spec.md describes the entries.
#
# Write an entry, with prose fields as "Field: value" lines on stdin:
#   scripts/log.sh <type> --role <role> [--refs <ids>] [--where <file:line>] [--verdict <verdict>] <<'EOF'
#   What: ...
#   EOF
# It prints the new entry's id, or exits non-zero with what is wrong. When the
# options give every required field, it reads nothing from stdin.
#
# Read:
#   scripts/log.sh open             the blockers, and the decisions without a ruling
#   scripts/log.sh show <id>        one entry, every entry that refers to it, and every revision that names it
#   scripts/log.sh list <type>      every entry of one type
#   scripts/log.sh stage-diff <id>  the diff of the stage that wrote the entry
set -uo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

die() { echo "$1" >&2; exit 1; }

[ -n "$TASK_DIR" ] && [ -d "$TASK_DIR" ] || die "No current task. Run this on the task's branch, task/<name>."

# Required "Field:" lines for each type, beyond the header.
required() {
  case "$1" in
    observation) echo "What Evidence" ;;
    decision)    echo "Refs Where What Why Alternatives" ;;
    none)        echo "Refs" ;;
    question)    echo "Question Options Recommendation Evidence" ;;
    ruling)      echo "Refs Verdict" ;;
    *) return 1 ;;
  esac
}

# Which roles may write each type.
may_write() {
  local type="$1" role="$2"
  case "$type" in
    observation|question) return 0 ;;
    decision|none)        [ "$role" = engineer ] || [ "$role" = technical-writer ] || [ "$role" = test-engineer ] ;;
    ruling)               [ "$role" = reviewer ] ;;
  esac
}

field() { sed -n "s/^$1:[[:space:]]*//p" <<<"$2" | head -n 1; }

entry_type() { log_tsv | awk -F'\t' -v i="$1" '$1 == i { print $2 }'; }

cmd="${1:-}"
[ -n "$cmd" ] || die "Usage: scripts/log.sh <type> --role <role> ... | open | show <id> | list <type> | stage-diff <id>"
shift

case "$cmd" in
  open)
    state="$(log_state)"
    show_group() {
      local title="$1" kind="$2" ids
      ids="$(awk -v k="$kind" '$1 == k { print $2 }' <<<"$state")"
      [ -n "$ids" ] || return 0
      printf '# %s\n\n' "$title"
      for i in $ids; do log_entry "$i"; echo; done
    }
    show_group "Questions no revision answers" open-question
    show_group "Decisions the reviewer escalated, which no revision answers" escalated
    show_group "Decisions without a ruling from the reviewer" unruled
    [ -n "$state" ] || echo "Nothing is open."
    exit 0 ;;
  show)
    id="${1:?usage: scripts/log.sh show <id>}"
    [ -n "$(entry_type "$id")" ] || die "No entry $id in $LOG."
    log_entry "$id"
    for r in $(log_tsv | awk -F'\t' -v i="$id" '(" " $4 " ") ~ (" " i " ") { print $1 }'); do
      echo; log_entry "$r"
    done
    for r in $(plan_revisions | awk -F'\t' -v i="$id" '(" " $2 " ") ~ (" " i " ") { print $1 }'); do
      echo; echo "Named by revision $r in $PLAN."
    done
    exit 0 ;;
  stage-diff)
    id="${1:?usage: scripts/log.sh stage-diff <id>}"
    [ -n "$(entry_type "$id")" ] || die "No entry $id in $LOG."
    n="$(grep -n "^## $id · " "$LOG" | head -n 1 | cut -d: -f1)"
    c="$(git blame --porcelain -L "$n,$n" -- "$LOG" | head -n 1 | cut -d' ' -f1)"
    if [[ "$c" =~ ^0+$ ]]; then
      # Not committed yet: the entry belongs to the stage now running.
      git --no-pager diff "$(stage_start)" -- . ':(exclude).tasks'
      exit 0
    fi
    s="$(added_between "$TRANSITIONS" "$c^" "$c" | latest_stage | jq -r '.start_sha // empty' 2>/dev/null)"
    [ -n "$s" ] || die "$id was not recorded in an agent's stage, so it has no stage diff."
    git --no-pager diff "$s" "$c" -- . ':(exclude).tasks'
    exit 0 ;;
  list)
    t="${1:?usage: scripts/log.sh list <type>}"
    for i in $(log_tsv | awk -F'\t' -v t="$t" '$2 == t { print $1 }'); do log_entry "$i"; echo; done
    exit 0 ;;
esac

# Writing an entry.
type="$cmd"
required "$type" >/dev/null || die "Unknown entry type '$type'. Types: observation, decision, none, question, ruling."

role="" refs="" where="" verdict=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --role)     role="${2:-}"; shift 2 ;;
    --refs)     refs="${2:-}"; shift 2 ;;
    --where)    where="${2:-}"; shift 2 ;;
    --verdict)  verdict="${2:-}"; shift 2 ;;
    *) die "Unknown option: $1" ;;
  esac
done

[ -n "$role" ] || die "Name your role with --role."
[[ "$role" =~ ^[a-z-]+$ ]] || die "Not a role: $role"
may_write "$type" "$role" || die "The $role may not write a $type entry."

# Read the prose fields from stdin, unless the options already give every
# required field. A caller with nothing to pipe may leave stdin open, and
# reading it would wait forever. An escalation's Why comes on stdin.
from_opts=1
for f in $(required "$type"); do
  case "$f" in
    Refs) [ -n "$refs" ] ;; Where) [ -n "$where" ] ;; Verdict) [ -n "$verdict" ] ;; *) false ;;
  esac || from_opts=0
done
[ "$type" = ruling ] && [ "$verdict" != accept ] && from_opts=0
body=""
[ -t 0 ] || [ "$from_opts" = 1 ] || body="$(cat)"
# Fields given as options go first, as lines of their own.
head_lines=""
[ -n "$refs" ] && head_lines+="Refs: $refs"$'\n'
[ -n "$where" ] && head_lines+="Where: $where"$'\n'
[ -n "$verdict" ] && head_lines+="Verdict: $verdict"$'\n'
text="$head_lines$body"
text="$(sed -e '/./,$!d' <<<"$text")"   # drop leading blank lines

missing=""
for f in $(required "$type"); do
  grep -Eq "^$f:[[:space:]]*[^[:space:]]" <<<"$text" || missing="$missing $f"
done
[ -z "$missing" ] || die "A $type entry needs these fields:$missing. Give them as options (--refs, --where, --verdict) or as 'Field: value' lines on stdin."

grep -q '^## ' <<<"$text" && die "An entry's fields may not contain a line starting with '## '."

if [ "$type" = ruling ]; then
  # shellcheck disable=SC2046
  set -- $(field Refs "$text" | tr ',' ' ')
  [ "$#" -eq 1 ] || die "A ruling refers to exactly one decision."
  [ "$(entry_type "$1")" = decision ] || die "$1 is not a decision. The reviewer rules only on decisions; an issue goes in the review, through scripts/review.sh."
  v="$(field Verdict "$text")"
  [[ "$v" =~ ^(accept|escalate)$ ]] || die "The verdict on a decision is accept or escalate, not '$v'."
  if [ "$v" = escalate ]; then
    grep -Eq "^Why:[[:space:]]*[^[:space:]]" <<<"$text" || die "An escalation needs a Why: line that says what the user must decide."
  fi
fi

[ -f "$LOG" ] || printf '# Log\n' > "$LOG"
last="$(log_tsv | tail -n 1 | cut -f1)"
if [ -n "$last" ]; then num="$(( 10#${last#L-} + 1 ))"; else num=1; fi
id="$(printf 'L-%03d' "$num")"

printf '\n## %s · %s · %s · %s\n%s\n' "$id" "$type" "$role" "$(date -u +%Y-%m-%dT%H:%MZ)" "$text" >> "$LOG"
echo "$id"
if [ "$type" = question ] || { [ "$type" = ruling ] && [ "$v" = escalate ]; }; then
  echo "Recorded blocker $id. Finish what you can, then stop and report that you are blocked. You will be resumed once the user revises the plan." >&2
fi
