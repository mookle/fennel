#!/usr/bin/env bash
# Stand-in acceptance test runner. It runs every *.test.sh file in this folder
# and fails if any of them fails. Replace it when the project has a real
# acceptance suite; scripts/check.sh runs it.
set -uo pipefail
cd "$(dirname "$0")"

pass=0; failed=0
for t in ./*.test.sh; do
  [ -f "$t" ] || continue
  if bash "$t"; then
    pass=$((pass + 1)); echo "PASS ${t#./}"
  else
    failed=$((failed + 1)); echo "FAIL ${t#./}"
  fi
done

# Every container a test starts with docker run has a name that starts with
# the project name and -acc-, and the test removes it before it exits, so none
# is left now. Other trees' containers carry their own project's name.
project=$(docker compose config --format json 2>/dev/null | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])')
left=$(docker ps -a --format '{{.Names}}' | grep -E "^$project-acc-" || true)
clean=1
if [ -z "$project" ]; then
  clean=0; echo "FAIL docker compose config gives no project name"
elif [ -n "$left" ]; then
  clean=0; echo "FAIL containers left behind: $(echo "$left" | tr '\n' ' ')"
fi

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ] && [ "$clean" = 1 ]
