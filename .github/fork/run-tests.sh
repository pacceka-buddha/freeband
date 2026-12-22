#!/bin/bash
# run-tests.sh PART PARTS: runs every PARTS-th test command from the Tests section of the branch's
# own AGENTS.md, side by side, so a branch that changes a command is tested with its version.
set -uo pipefail
part=$1 parts=$2
section=$(awk '/^## /{on = ($0 ~ /^## Tests/)} on' AGENTS.md | tr -d '\r')
commands=()
while IFS= read -r line; do commands+=("$line"); done < <(grep '^cd ios/tests/' <<< "$section")
# Six on 2026-12-23. Fewer means the section was rewritten and tests would be skipped unnoticed.
[ "${#commands[@]}" -ge 6 ] || { echo "Found only ${#commands[@]} test commands in AGENTS.md"; exit 1; }
out=$(mktemp -d) mine=() pids=()
for i in "${!commands[@]}"; do
  [ $((i % parts)) -eq "$part" ] || continue
  bash -o pipefail -c "${commands[$i]}" > "$out/$i" 2>&1 &
  mine+=("$i") pids+=("$!")
done
bad=0
for n in "${!mine[@]}"; do
  i=${mine[$n]}
  if wait "${pids[$n]}"; then result=PASSED; lines=4; else result=FAILED; lines=60; bad=1; fi
  echo "== $result: $(cut -d' ' -f2 <<< "${commands[$i]}")"
  [ "$result" = PASSED ] || grep -iE "error:|fail|✗" "$out/$i" | head -20
  tail -"$lines" "$out/$i"
done
exit "$bad"
