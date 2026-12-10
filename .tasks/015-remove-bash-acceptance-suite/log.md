# Log

## L-001 · decision · engineer · 2026-12-10T12:32Z
Refs: plan#judged-criteria
Where: tests/system/run.sh:21
What: Keep the run's project name as `<tree>-system-<seconds>-<pid>`, and replace the comment about the `-acc-` prefix with one that states why the name is unique.
Why: Each part still carries a constraint from Facts. The tree prefix keeps runs in different trees apart and differs from the tree's project, the pid keeps simultaneous runs on one host apart, and the seconds guard against a pid reused by a later run or repeated in another PID namespace sharing the Docker daemon, where cleanup would force-remove the other run's stack.
Alternatives: `<tree>-system-<pid>`, simpler but open to a clash on pid reuse across PID namespaces; a random suffix from /dev/urandom, no simpler than the current name.

## L-002 · decision · engineer · 2026-12-10T12:32Z
Refs: plan#facts
Where: compose.yaml:19
What: The comment now says a tool that needs a host port finds it with docker compose port, and names scripts/check.sh finding order-db's port as the example, rather than naming the system tests.
Why: Facts say the system tests do not use the tree's host ports and that scripts/check.sh does find order-db's port at run time, so the comment names the one real caller.
Alternatives: delete the clause, which leaves the empty-value mode without a reader.

## L-003 · none · technical-writer · 2026-12-10T12:36Z
Refs: plan#judged-criteria, L-001, L-002

## L-004 · ruling · reviewer · 2026-12-10T12:41Z
Refs: L-001
Verdict: accept

## L-005 · ruling · reviewer · 2026-12-10T12:41Z
Refs: L-002
Verdict: accept
