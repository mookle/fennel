#!/usr/bin/env bash
# PreToolUse guard for Bash. Usage: guard-bash.sh <role>
# Blocks the commands that cannot be undone: anything that leaves the
# repository, deletes data, or discards work or history. Also blocks the
# scripts only the user runs, and, for the runner, any write to the task's
# files or to git. Commands the user types with ! do not pass through here.
source "$(dirname "$0")/lib.sh"

role="${1:?usage: guard-bash.sh <role>}"
input="$(cat)"
agent="$(jq -r '.agent_type // ""' <<<"$input")"
[ -n "$agent" ] && [ "$agent" != "$role" ] && exit 0
cmd="$(jq -r '.tool_input.command // ""' <<<"$input")"

S='(^|[;&|(`[:space:]])'
refuse() {
  deny "$1 If the task needs it, raise a question with scripts/log.sh question and stop."
}
grep -Eq "${S}git[[:space:]]+push" <<<"$cmd" && refuse "Pushing leaves the repository."
grep -Eq "${S}jj[[:space:]]+git[[:space:]]+push" <<<"$cmd" && refuse "Pushing leaves the repository."
grep -Eq "${S}gh[[:space:]]" <<<"$cmd" && refuse "gh acts on GitHub, outside the repository."
grep -Eq "${S}docker[[:space:]]+(image[[:space:]]+)?push" <<<"$cmd" && refuse "Pushing an image leaves the repository."
grep -Eq "${S}docker[[:space:]]+(volume[[:space:]]+(rm|prune)|system[[:space:]]+prune)" <<<"$cmd" && refuse "This deletes data."
grep -Eq "compose[[:space:]].*down([[:space:]].*)?[[:space:]](-v|--volumes)([[:space:]]|$)" <<<"$cmd" && refuse "This deletes the stack's volumes."
grep -Eqi "(drop|truncate)[[:space:]]+(table|database|schema)" <<<"$cmd" && refuse "This deletes data."
grep -Eq "${S}git[[:space:]]+worktree[[:space:]]+(add|remove|prune)" <<<"$cmd" && refuse "The task runs in this worktree only."
grep -Eq "${S}git[[:space:]]+(branch[[:space:]]+-[a-zA-Z]*[dD]|reset[[:space:]]+--hard|clean[[:space:]]+-[a-zA-Z]*f)" <<<"$cmd" && refuse "This discards work or history."

# The user's scripts: approving the plan, and clearing a halt.
grep -Eq "(approve|clear)\.sh" <<<"$cmd" \
  && deny "Only the user runs scripts/approve.sh and scripts/clear.sh. If you need the user to act, say so in your final message."

if [ "$role" = runner ]; then
  grep -Eq "${S}git[[:space:]]+(add|commit|rm|mv|checkout|switch|restore|reset|stash|rebase|cherry-pick|revert|merge|apply|am|tag|update-ref|notes)([[:space:]]|$)" <<<"$cmd" \
    && deny "The runner writes nothing, so it does not change git. Dispatch the role that owns the change."
  grep -Eq "(log\.sh[[:space:]]+(observation|decision|none|question|ruling)|review\.sh[[:space:]]+write)([[:space:]]|$)" <<<"$cmd" \
    && deny "The runner writes nothing, so it records no log entry or review. Dispatch the role that owns it."
  # Writes under .tasks/: a redirect (other than to /dev/null or another
  # descriptor), or a command that changes files.
  if grep -q '\.tasks' <<<"$cmd"; then
    stripped="$(sed -E 's/[0-9]*>>?[[:space:]]*\/dev\/null//g; s/[0-9]*>&[0-9]+//g' <<<"$cmd")"
    if grep -Eq '>|(^|[^[:alnum:]_-])(tee|cp|mv|rm|touch|truncate|ln|install|dd)([[:space:]]|$)|sed[[:space:]]+(-[a-zA-Z]*[[:space:]]+)*-[a-zA-Z]*i|perl[[:space:]]+-[a-zA-Z]*i' <<<"$stripped"; then
      deny "The runner writes nothing under .tasks/. The scripts and hooks write the task's files."
    fi
  fi
fi
exit 0
