#!/usr/bin/env bash
# Run by the user, never by an agent. Approves a task's plan.
#
# First approval, run in the main tree:
#   1. writes the checksum of plan.md to plan.lockfile,
#   2. creates a worktree named after the task folder, on branch task/<name>,
#      cut from the base branch,
#   3. moves the task folder into the worktree and commits it there.
# The pipeline then runs in that worktree.
#
# Re-approval, run inside the task's worktree after you change plan.md:
# writes the new checksum and commits it. The pipeline then starts again on
# the revised plan.
#
# Usage: scripts/approve.sh [--start] [task-name]
#   The task defaults to the one the branch names, task/<name>, or else to
#   .tasks/current.
#   --start: on first approval, start the runner in the new worktree.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

die() { echo "$1" >&2; exit 1; }

start=0
args=()
for a in "$@"; do
  case "$a" in
    --start) start=1 ;;
    -*) die "Unknown option: $a" ;;
    *) args+=("$a") ;;
  esac
done
set -- ${args[@]+"${args[@]}"}

BASE_BRANCH="main"
WORKTREE_ROOT=""
# shellcheck disable=SC1091
[ -f .claude/team.conf ] && source .claude/team.conf
[ -n "$WORKTREE_ROOT" ] || WORKTREE_ROOT="../$(basename "$PWD")-worktrees"

current="$(git branch --show-current)"
if [[ "$current" == task/* ]]; then default="${current#task/}"; else default="$(tr -d '[:space:]' < .tasks/current 2>/dev/null || true)"; fi
name="${1:-$default}"
[ -n "$name" ] || die "No task named, and .tasks/current is missing."
[[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || die "Not a task folder name: $name"
dir=".tasks/$name"
[ -f "$dir/plan.md" ] || die "No plan: $dir/plan.md"
branch="task/$name"
tag="[${name%%-*}]"

if command -v sha256sum >/dev/null 2>&1; then sum="sha256sum"; else sum="shasum -a 256"; fi
lock() { $sum "$1/plan.md" | cut -d' ' -f1 > "$1/plan.lockfile"; }

# Re-approval inside the task's worktree. The revised plan must add at least
# one revision to its Revisions section, and every id a revision names must
# exist in the log or the reviews.
if [ "$current" = "$branch" ]; then
  # shellcheck disable=SC1091
  source .claude/hooks/lib.sh
  git diff --quiet HEAD -- "$dir/plan.md" && die "plan.md has not changed since it was last approved."
  new="$(comm -13 <(git show "HEAD:$dir/plan.md" | plan_revisions - | cut -f1 | sort) <(plan_revisions "$dir/plan.md" | cut -f1 | sort))"
  [ -n "$new" ] || die "The revised plan adds no revision. Add one under ## Revisions: a ### rNNN heading, an optional Refs: line naming the log entries or issues it answers, and what changed."
  for r in $new; do
    [[ "$r" =~ ^r[0-9]{3}$ ]] || die "Revision headings are ### rNNN, such as ### r001, not '$r'."
  done
  dup="$(plan_revisions "$dir/plan.md" | cut -f1 | sort | uniq -d)"
  [ -z "$dup" ] || die "Two revisions share an id: $dup"
  for ref in $(plan_revisions "$dir/plan.md" | awk -F'\t' -v new=" $(echo $new) " 'index(new, " " $1 " ") { print $2 }'); do
    [ "$ref" = - ] && continue
    case "$ref" in
      L-*) log_tsv "$dir/log.md" | cut -f1 | grep -qxF "$ref" || die "A revision names $ref, which is not in the log." ;;
      I-*) [ -f "$dir/review.jsonl" ] && jq -r '.issues[].id' "$dir/review.jsonl" | grep -qxF "$ref" || die "A revision names $ref, which is in no review." ;;
      *) die "A revision names '$ref'. Refs names log entries (L-NNN) or review issues (I-NNN)." ;;
    esac
  done
  lock "$dir"
  git add "$dir/plan.md" "$dir/plan.lockfile"
  git commit -q --only -m "$tag Approve the revised plan for $name" -- "$dir/plan.md" "$dir/plan.lockfile" || true
  echo "Approved the revised plan. Tell the runner to carry on."
  exit 0
fi

# First approval, from the main tree.
git rev-parse -q --verify "refs/heads/$BASE_BRANCH" >/dev/null \
  || die "Base branch '$BASE_BRANCH' does not exist. Set BASE_BRANCH in .claude/team.conf."
git cat-file -e "$BASE_BRANCH:scripts/next.sh" 2>/dev/null \
  || die "The agent team files are not on '$BASE_BRANCH'. Merge them there first: the worktree is cut from '$BASE_BRANCH' and needs the hooks."
git rev-parse -q --verify "refs/heads/$branch" >/dev/null \
  && die "Branch $branch already exists. To re-approve, run this script inside the task's worktree."
wt="$WORKTREE_ROOT/$name"
[ -e "$wt" ] && die "$wt already exists."
# Inside a Claude Code session (for example through !), exec would start a
# session inside that session.
[ "$start" = 1 ] && [ -n "${CLAUDECODE:-}" ] \
  && die "--start does not work inside a Claude Code session. Run it from a terminal, or leave it out."

lock "$dir"
mkdir -p "$WORKTREE_ROOT"
git worktree add -q -b "$branch" "$wt" "$BASE_BRANCH"
wt="$(cd "$wt" && pwd)"

cat > "$wt/.env"<< EOF
FENNEL_PRODUCT_HOST_PORT=
FENNEL_PRODUCT_DB_HOST_PORT=
FENNEL_CART_HOST_PORT=
FENNEL_ORDER_HOST_PORT=
FENNEL_ORDER_DB_HOST_PORT=
FENNEL_RABBITMQ_HOST_PORT=
EOF

mkdir -p "$wt/$dir"
cp "$dir/plan.md" "$dir/plan.lockfile" "$wt/$dir/"
if [ -f "$dir/log.md" ]; then cp "$dir/log.md" "$wt/$dir/"; else cp .claude/templates/log.md "$wt/$dir/"; fi
# Local, untracked permission rules do not follow a checkout. Copy them over.
[ -f .claude/settings.local.json ] && cp .claude/settings.local.json "$wt/.claude/settings.local.json"

git -C "$wt" add "$dir"
git -C "$wt" commit -q -m "$tag Approve task $name"

# The task now lives on its branch. Remove the draft from the main tree.
rm -rf "${dir:?}"
if [ "$(tr -d '[:space:]' < .tasks/current 2>/dev/null || true)" = "$name" ]; then
  rm -f .tasks/current
fi

cat <<MSG
Approved $name.
  Worktree: $wt
  Branch:   $branch (cut from $BASE_BRANCH)

When the task is merged:

1. Shutdown the worktree stack and remove its volumes: cd "$wt" && docker compose down -v
2. Remove the worktree: git worktree remove "$wt"

Accept the trust prompt for the new folder, or the role hooks will not run.
MSG

if [ "$start" = 1 ]; then
  echo "Starting the runner."
  cd "$wt" && exec claude --agent runner
fi

cat <<MSG

Start the pipeline with:
  cd "$wt" && claude --agent runner
MSG
