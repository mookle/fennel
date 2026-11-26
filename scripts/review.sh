#!/usr/bin/env bash
# Writes and reads the current task's review.jsonl, one line per review. The
# last line is the current review. The reviewer writes it only through this
# script; docs/agent-team-workflow-spec.md describes the format.
#
# Write the review, with its issues as a JSON array on stdin:
#   scripts/review.sh write --sha <commit> --status pass|fail|blocked <<'EOF'
#   [{"id": "I-003", "state": "fixed"},
#    {"severity": "must-fix", "owner": "engineer", "criterion": "plan#outcome-2",
#     "evidence": "...", "reproduce": "..."}]
#   EOF
# An issue carried forward gives its id and its state, fixed or open, and may
# update any other field. A new issue gives every field but id, and the script
# assigns the next I-NNN. Every issue the previous review left open must be
# carried forward. A second write in the same stage replaces the uncommitted
# line. It prints the ids of the review's open issues.
#
# Read:
#   scripts/review.sh current      the current review
#   scripts/review.sh open         the current review's open issues
#   scripts/review.sh show <id>    one issue, in every review that holds it
set -uo pipefail
PROJECT="$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source "$PROJECT/.claude/hooks/lib.sh"

die() { echo "$1" >&2; exit 1; }
[ -n "$TASK_DIR" ] && [ -d "$TASK_DIR" ] || die "No current task. Run this on the task's branch, task/<name>."

cmd="${1:-}"
[ -n "$cmd" ] || die "Usage: scripts/review.sh write --sha <commit> --status <status> | current | open | show <id>"
shift

case "$cmd" in
  current)
    review_current | jq .
    exit 0 ;;
  open)
    review_current | jq -r '.issues[]? | select(.state == "open") | "\(.id) · \(.severity) · \(.owner)\nCriterion: \(.criterion)\nEvidence: \(.evidence)\nReproduce: \(.reproduce)\n"'
    exit 0 ;;
  show)
    id="${1:?usage: scripts/review.sh show <id>}"
    [ -f "$REVIEW" ] || die "No reviews yet."
    out="$(jq -c --arg i "$id" '. as $r | .issues[] | select(.id == $i) | {review_sha: $r.sha, review_at: $r.at} + .' "$REVIEW")"
    [ -n "$out" ] || die "No issue $id in $REVIEW."
    jq . <<<"$out"
    exit 0 ;;
  write) ;;
  *) die "Unknown command '$cmd'." ;;
esac

sha="" status=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --sha)    sha="${2:-}"; shift 2 ;;
    --status) status="${2:-}"; shift 2 ;;
    *) die "Unknown option: $1" ;;
  esac
done
[ -n "$sha" ] && [ -n "$status" ] || die "Give --sha and --status."
sha="$(git rev-parse -q --verify "$sha^{commit}" 2>/dev/null)" || die "--sha names no commit."

input="[]"
[ -t 0 ] || input="$(cat)"
[ -n "$(tr -d '[:space:]' <<<"$input")" ] || input="[]"
jq -e 'type == "array" and all(.[]; type == "object")' <<<"$input" >/dev/null 2>&1 \
  || die "The issues on stdin must be a JSON array of objects."

# Lines this stage has not committed yet are replaced, not added to.
committed="$(mktemp)"
trap 'rm -f "$committed"' EXIT
git show "HEAD:$REVIEW" > "$committed" 2>/dev/null || : > "$committed"
if [ -f "$REVIEW" ] && ! added_between "$REVIEW" HEAD >/dev/null; then
  die "$REVIEW has lost or changed committed lines. Restore it with: git checkout HEAD -- $REVIEW"
fi
prev="$(review_current "$committed")"

# The next issue id, after every id in every review.
max="$(jq -rs '[.[].issues[]?.id | ltrimstr("I-") | tonumber] | max // 0' "$committed")"

cur="$(jq -cn --argjson in "$input" --argjson prev "${prev:-null}" --argjson max "$max" \
  --arg sha "$sha" --arg status "$status" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
  ($prev // {issues: []}).issues as $old
  | reduce $in[] as $i ({n: $max, out: [], err: []};
      if $i.id then
        ([$old[] | select(.id == $i.id)] | first) as $o
        | if $o == null then .err += ["\($i.id) is not in the previous review. A new issue has no id."]
          else .out += [$o + $i] end
      else
        .n += 1 | .out += [{id: ("I-" + (.n | tostring | if length < 3 then ("00" + .)[-3:] else . end)), state: "open"} + $i]
      end)
  | if (.err | length) > 0 then {err: .err} else {review: {sha: $sha, status: $status, at: $at, issues: .out}} end')"

err="$(jq -r '.err[]? // empty' <<<"$cur")"
[ -z "$err" ] || die "$err"
cur="$(jq -c .review <<<"$cur")"

problem="$(review_problems "$cur" "$prev")"
[ -z "$problem" ] || die "$problem"

cp "$committed" "$REVIEW"
printf '%s\n' "$cur" >> "$REVIEW"
open="$(jq -r '[.issues[] | select(.state == "open") | .id] | join(" ")' <<<"$cur")"
echo "Recorded the review: $status.${open:+ Open issues: $open.}"
